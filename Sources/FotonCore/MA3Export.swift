import Foundation

/// Foton's programming as a grandMA3 Lua script (run with `LuaFile "…/foton.lua"`): groups, presets, one
/// sequence per Foton cue list (on executors) and one sequence per phaser. It assumes the rig is already
/// in the show from Foton's MVR: same fixture IDs (MA3 FixtureID = Foton number) and the attribute names
/// of the GDTFs Foton writes, so every value maps to a known attribute.
///
/// What doesn't exist in grandMA3 is left out and listed in the script header: follow effects, pixel
/// patterns, audio links, marker moves and target circles.
public enum MA3Export {
    public struct Options: Sendable {
        /// First pool numbers to write into (so an existing show isn't overwritten).
        public var firstGroup = 1
        public var firstPreset = 1
        public var firstSequence = 1
        public var page = 1
        /// Video file name of each pixel pattern (as written next to the script), for the bitmap instructions.
        public var patternVideos: [UUID: String] = [:]

        public init() {}
    }

    /// grandMA3 preset pool for each Foton feature.
    static func pool(_ f: FeatureGroup) -> Int {
        switch f {
        case .dimmer: 1
        case .position: 2
        case .gobo: 3
        case .color: 4
        case .beam: 5
        case .control: 7
        }
    }

    public static func lua(_ show: Show, name: String, options: Options = Options()) -> String {
        var w = Writer(show: show)
        let skipped = [
            show.follows.isEmpty ? nil : "\(show.follows.count) seguimiento(s)",
            show.audioLinks.isEmpty ? nil : "\(show.audioLinks.count) enlace(s) de audio",
            show.phasers.contains { $0.attribute == .targetCircle } ? "phasers de círculo en objetivo" : nil,
        ].compactMap { $0 }
        w.line("-- STROB3 → grandMA3: \(name)")
        w.line("-- Ejecuta en la línea de comandos de MA3:  LuaFile \"<ruta>/\(name).lua\"")
        w.line("-- Antes importa el rig con el MVR de STROB3 (mismos números de luminaria).")
        if !skipped.isEmpty { w.line("-- No existen en grandMA3 y no se exportan: \(skipped.joined(separator: ", ")).") }
        w.line("local function C(s) Cmd(s) end")
        w.line("local function step(n, total) Printf('STROB3: ' .. n .. ' / ' .. total) end")
        w.line("C('ClearAll')")

        // Groups.
        var groupNumber: [UUID: Int] = [:]
        for (i, g) in show.groups.enumerated() {
            let n = options.firstGroup + i
            groupNumber[g.id] = n
            guard let list = w.selection(g.fixtureIDs) else { continue }
            w.line("C('ClearAll') C('\(list)') C('Store Group \(n) /Overwrite') C('Label Group \(n) \(q(g.name))')")
        }

        // Presets: numbered per pool in show order.
        var presetAddress: [UUID: String] = [:]
        var perPool: [Int: Int] = [:]
        for p in show.presets {
            let pool = pool(p.feature)
            let index = (perPool[pool] ?? (options.firstPreset - 1)) + 1
            perPool[pool] = index
            let address = "\(pool).\(index)"
            presetAddress[p.id] = address
            w.line("C('ClearAll')")
            w.values(p.values, presets: [:])
            w.line("C('Store Preset \(address) /Overwrite') C('Label Preset \(address) \(q(p.name))')")
        }

        // Cue lists → sequences on executors.
        var sequence = options.firstSequence
        for list in show.cueLists {
            w.line("step('\(escapeLua(list.name))', \(show.cueLists.count))")
            for cue in list.cues {
                w.line("C('ClearAll')")
                w.values(cue.values, presets: presetAddress)
                let number = MVR.fmt(cue.number)
                w.line("C('Store Sequence \(sequence) Cue \(number) /Overwrite') C('Label Sequence \(sequence) Cue \(number) \(q(cue.name))')")
                w.line("C('Sequence \(sequence) Cue \(number) CueFade \(MVR.fmt(cue.fade))')")
                if cue.delay > 0 { w.line("C('Sequence \(sequence) Cue \(number) CueDelay \(MVR.fmt(cue.delay))')") }
            }
            w.line("C('Label Sequence \(sequence) \(q(list.name))')")
            w.assign(sequence: sequence, page: options.page)
            sequence += 1
        }

        // Phasers → one sequence each, so they toggle on an executor like in Foton.
        for phaser in show.phasers where phaser.attribute != .targetCircle {
            guard let selection = w.phaserSelection(phaser) else { continue }
            w.line("C('ClearAll') C('\(selection)')")
            w.phaser(phaser)
            w.line("C('Store Sequence \(sequence) Cue 1 /Overwrite') C('Label Sequence \(sequence) \(q("FX " + phaser.name))')")
            w.assign(sequence: sequence, page: options.page)
            sequence += 1
        }

        // Pixel patterns → a group with every pixel (cell) at its place in the selection grid, the same place it
        // has in the pattern's video; a grandMA3 bitmap with that video on that group plays it back 1 to 1.
        var group = options.firstGroup + show.groups.count
        for pattern in show.patterns {
            let layout = PatternExport.layout(pattern, fixtures: show.fixtures)
            guard !layout.cells.isEmpty else { continue }
            let video = options.patternVideos[pattern.id] ?? "(sin video)"
            w.line("-- Patrón \(pattern.name): \(layout.columns)×\(layout.rows) celdas, video \(video)")
            w.line("C('ClearAll')")
            for cell in layout.cells.sorted(by: { ($0.y, $0.x) < ($1.y, $1.x) }) {
                guard let f = w.byID[cell.pixel.fixtureID] else { continue }
                let fixture = cell.pixel.cell.map { "\(f.number).\($0)" } ?? "\(f.number)"
                w.line("C('Grid \(cell.x)/\(cell.y)/0') C('Fixture \(fixture)')")
            }
            w.line("C('Store Group \(group) /Overwrite') C('Label Group \(group) \(q("Patrón " + pattern.name))')")
            w.line("Printf('STROB3: patrón \(escapeLua(pattern.name)) → Group \(group). Crea un Bitmap con el video \(escapeLua(video)) (Content Mode: Clip, \(layout.columns)×\(layout.rows)) y aplícalo a ese grupo: At Bitmap')")
            group += 1
        }

        w.line("C('ClearAll')")
        w.line("Printf('STROB3: listo')")
        return w.out
    }

    /// Phaser steps for a movement pattern.
    public static func movementSteps(_ pattern: MovementPattern) -> Int {
        switch pattern {
        case .panSweep, .tiltSweep: 2
        case .triangle: 3
        case .square, .diamond: 4
        case .circle: 8
        case .figure8, .wave: 16
        case .lissajous: 24
        case .ballyhoo: 32
        }
    }

    /// Lua single-quoted string holding an MA3 double-quoted name.
    static func q(_ s: String) -> String {
        "\"" + escapeLua(s.replacingOccurrences(of: "\"", with: "'")) + "\""
    }

    static func escapeLua(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: " ")
    }

    // MARK: Writer

    struct Writer {
        let show: Show
        var out = ""
        let byID: [UUID: Fixture]
        var attributeCache: [String: [String: (attribute: String, cell: Int?)]] = [:]
        var executor = 0

        init(show: Show) {
            self.show = show
            byID = Dictionary(show.fixtures.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        }

        mutating func line(_ s: String) { out += s + "\n" }

        /// "Fixture 1 Thru 4 + 7" for the fixtures' numbers, in order (ranges kept when consecutive).
        func selection(_ ids: [UUID]) -> String? {
            let numbers = ids.compactMap { byID[$0]?.number }
            guard !numbers.isEmpty else { return nil }
            var parts: [String] = []
            var i = 0
            while i < numbers.count {
                var j = i
                while j + 1 < numbers.count, numbers[j + 1] == numbers[j] + 1 { j += 1 }
                parts.append(j > i ? "\(numbers[i]) Thru \(numbers[j])" : "\(numbers[i])")
                i = j + 1
            }
            return "Fixture " + parts.joined(separator: " + ")
        }

        func phaserSelection(_ p: Phaser) -> String? {
            guard p.perCell else { return selection(p.fixtureIDs) }
            let items = p.fixtureIDs.compactMap { byID[$0] }.flatMap { f -> [String] in
                let n = f.mode.cellCount
                return n > 0 ? (1...n).map { "\(f.number).\($0)" } : ["\(f.number)"]
            }
            return items.isEmpty ? nil : "Fixture " + items.joined(separator: " + ")
        }

        mutating func assign(sequence: Int, page: Int) {
            executor += 1
            // Faders 201–215 first, then the row above (101–115).
            let slot: Int? = executor <= 15 ? 200 + executor : (executor <= 30 ? 100 + executor - 15 : nil)
            if let slot { line("C('Assign Sequence \(sequence) At Page \(page).\(slot)')") }
        }

        mutating func attributes(_ f: Fixture) -> [String: (attribute: String, cell: Int?)] {
            let key = "\(f.profile.id)#\(f.modeIndex)"
            if let cached = attributeCache[key] { return cached }
            let map = GDTFExport.attributeNames(f.profile, modeIndex: f.modeIndex)
            attributeCache[key] = map
            return map
        }

        /// Programmer commands for a set of fixture values (cue or preset).
        mutating func values(_ values: [UUID: FixtureValues], presets: [UUID: String]) {
            for (id, v) in values.sorted(by: { (byID[$0.key]?.number ?? 0) < (byID[$1.key]?.number ?? 0) }) {
                guard let f = byID[id] else { continue }
                var commands = attributeCommands(f, values: v.values, pan: v.pan, tilt: v.tilt)
                for (feature, presetID) in v.presets.sorted(by: { $0.key.number < $1.key.number }) {
                    if let address = presets[presetID] { commands.append("At Preset \(address)") }
                    _ = feature
                }
                let map = attributes(f)
                var cellRaw: [Int: [String]] = [:]
                for (name, value) in v.raw.sorted(by: { $0.key < $1.key }) {
                    guard let a = map[name] else { continue }
                    let cmd = "Attribute \"\(a.attribute)\" At Absolute Decimal8 \(value)"
                    if let cell = a.cell { cellRaw[cell, default: []].append(cmd) } else { commands.append(cmd) }
                }
                if !commands.isEmpty { emit("Fixture \(f.number)", commands) }
                var cells = Set(v.cells.keys)
                cells.formUnion(cellRaw.keys)
                for cell in cells.sorted() {
                    let c = v.cells[cell]
                    var cmds = attributeCommands(f, values: c?.values ?? [:], pan: c?.pan, tilt: c?.tilt)
                    cmds += cellRaw[cell] ?? []
                    if !cmds.isEmpty { emit("Fixture \(f.number).\(cell)", cmds) }
                }
            }
        }

        mutating func emit(_ selection: String, _ commands: [String]) {
            let body = commands.map { "C('\(escapeLua($0))')" }.joined(separator: " ")
            line("C('ClearSelection') C('\(selection)') \(body)")
        }

        func attributeCommands(_ f: Fixture, values: [ChannelKind: Double], pan: Double?, tilt: Double?) -> [String] {
            var commands: [String] = []
            for (kind, v) in values.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                guard f.mode.has(kind) || f.mode.cellKinds.contains(kind),
                      let a = GDTFExport.attribute(for: kind, profile: f.profile) else { continue }
                commands.append("Attribute \"\(a.name)\" At \(MVR.fmt(physical(kind, v, f)))")
            }
            func deg(_ v: Double) -> String { MVR.fmt((v * 100).rounded() / 100) }
            if let pan, f.mode.has(.pan) || f.mode.cellKinds.contains(.pan) { commands.append("Attribute \"Pan\" At \(deg(f.invertPan ? -pan : pan))") }
            if let tilt, f.mode.has(.tilt) || f.mode.cellKinds.contains(.tilt) { commands.append("Attribute \"Tilt\" At \(deg(f.invertTilt ? -tilt : tilt))") }
            return commands
        }

        /// MA3 value of a Foton normalized value: percent, or degrees for zoom.
        func physical(_ kind: ChannelKind, _ v: Double, _ f: Fixture) -> Double {
            switch kind {
            case .zoom: ((f.profile.beamAngleMin + v * (f.profile.beamAngleMax - f.profile.beamAngleMin)) * 10).rounded() / 10
            default: (v * 1000).rounded() / 10
            }
        }

        // MARK: Phasers

        /// Writes the phaser's steps for the current selection: values per step, then form, phase and speed.
        mutating func phaser(_ p: Phaser) {
            let hz = p.bpmSync ? show.bpm / 60 / max(p.beatsPerCycle, 0.25) : p.speed
            var steps: [[String]] = []
            var layers: [String] = []
            switch p.attribute {
            case .dimmer:
                let lo = p.invert ? p.high : p.low, hi = p.invert ? p.low : p.high
                steps = [["Attribute \"Dimmer\" At \(MVR.fmt((lo * 1000).rounded() / 10))"], ["Attribute \"Dimmer\" At \(MVR.fmt((hi * 1000).rounded() / 10))"]]
            case .zoom:
                let span = p.fixtureIDs.compactMap { byID[$0] }.first.map { $0.profile.beamAngleMax - $0.profile.beamAngleMin } ?? 30
                steps = [["Attribute \"Zoom\" At Relative \(MVR.fmt(p.low * span))"], ["Attribute \"Zoom\" At Relative \(MVR.fmt(p.high * span))"]]
            case .pan, .tilt:
                let attr = p.attribute == .pan ? "Pan" : "Tilt"
                steps = [["Attribute \"\(attr)\" At Relative \(MVR.fmt(p.low))"], ["Attribute \"\(attr)\" At Relative \(MVR.fmt(p.high))"]]
            case .hue:
                let hues: [(Double, Double, Double)] = [(100, 0, 0), (100, 100, 0), (0, 100, 0), (0, 100, 100), (0, 0, 100), (100, 0, 100)]
                steps = hues.map { rgb($0) }
            case .gradient:
                steps = p.gradient.map { rgb(($0.red * 100, $0.green * 100, $0.blue * 100)) }
                if steps.count < 2 { steps.append(steps.first ?? rgb((100, 100, 100))) }
            case .movement:
                // Points of the pattern as offsets from the current position: enough of them that grandMA3's
                // interpolation between steps draws the same figure (corners for polygons, more for curves).
                let n = MA3Export.movementSteps(p.pattern)
                steps = (0..<n).map { k in
                    let pt = p.pattern.point(Double(k) / Double(n))
                    return ["Attribute \"Pan\" At Relative \(MVR.fmt((pt.x * p.low * 10).rounded() / 10))",
                            "Attribute \"Tilt\" At Relative \(MVR.fmt((pt.y * p.high * 10).rounded() / 10))"]
                }
            case .targetCircle:
                return
            }
            for (i, s) in steps.enumerated() {
                if i > 0 { line("C('Step \(i + 1)')") }
                line(s.map { "C('\(escapeLua($0))')" }.joined(separator: " "))
            }
            // Form on every step, then phase spread and speed.
            line("C('Step 1 Thru \(steps.count)')")
            switch p.form {
            case .sine: layers += ["At Acceleration -100", "At Deceleration -100"]
            case .triangle: break
            case .square: layers += ["At Transition 0"]
            case .rampUp, .rampDown: break
            }
            let spread = p.wings > 1 ? p.spread / Double(p.wings) : p.spread
            if spread != 0 { layers.append("At Phase 0 Thru \(MVR.fmt(spread.rounded()))") }
            layers.append("At Speed Hz \(MVR.fmt((hz * 1000).rounded() / 1000))")
            line(layers.map { "C('\(escapeLua($0))')" }.joined(separator: " "))
        }

        func rgb(_ c: (Double, Double, Double)) -> [String] {
            ["Attribute \"ColorRGB_R\" At \(MVR.fmt(c.0.rounded()))", "Attribute \"ColorRGB_G\" At \(MVR.fmt(c.1.rounded()))",
             "Attribute \"ColorRGB_B\" At \(MVR.fmt(c.2.rounded()))"]
        }
    }
}
