import Foundation

/// Layout design operations on a show, driven by JSON (the MCP server, the `foton-design` CLI and
/// Foton's local design API all speak this). Each call is `{"op": "...", ...arguments}`.
public enum DesignOps {
    public struct Failure: LocalizedError {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    /// Operations that only read.
    public static let readOnly: Set<String> = ["summary", "profiles"]

    /// Applies `request` to `show`. `library` is every profile available (built-in + show library).
    public static func apply(_ request: [String: Any], to show: inout Show, library: [FixtureProfile]) throws -> [String: Any] {
        guard let op = request["op"] as? String else { throw Failure("Falta \"op\"") }
        switch op {
        case "summary": return summary(show)
        case "profiles": return ["profiles": library.map(describe)]
        case "add_fixtures": return try addFixtures(request, &show, library)
        case "arrange": return try arrange(request, &show)
        case "transform": return try transform(request, &show)
        case "delete_fixtures":
            let ids = Set(try select(request["fixtures"], in: show))
            show.fixtures.removeAll { ids.contains($0.id) }
            for i in show.groups.indices { show.groups[i].fixtureIDs.removeAll { ids.contains($0) } }
            return ["deleted": ids.count]
        case "patch": return try patch(request, &show)
        case "group": return try group(request, &show)
        case "venue": return try venue(request, &show)
        case "marker": return try marker(request, &show)
        case "import_library": return try importLibrary(request, &show)
        case "replace_type": return try replaceType(request, &show, library)
        case "cue_list": return try cueList(request, &show)
        default: throw Failure("Operación desconocida: \(op)")
        }
    }

    // MARK: - Reading

    public static func summary(_ show: Show) -> [String: Any] {
        let v = show.venue
        return [
            "venue": ["name": v.name, "width": v.width, "depth": v.depth, "height": v.height,
                      "areas": v.areas.map { ["name": $0.name, "kind": $0.kind.rawValue, "x": $0.x, "z": $0.z,
                                              "width": $0.width, "depth": $0.depth, "elevation": $0.elevation,
                                              "rotation": $0.rotation] }],
            "fixtures": show.fixtures.sorted { $0.number < $1.number }.map { f in
                ["number": f.number, "name": f.name, "profile": f.profile.id, "mode": f.mode.name,
                 "universe": f.universe, "address": f.address, "channels": f.footprint, "cells": f.mode.cellCount,
                 "position": vec(f.position), "rotation": vec(f.rotation)] as [String: Any]
            },
            "groups": show.groups.map { g in
                ["name": g.name, "fixtures": g.fixtureIDs.compactMap { id in show.fixtures.first { $0.id == id }?.number }]
            },
            "markers": show.markers.map { ["name": $0.name, "position": vec($0.spatial.center)] },
            "conventions": "Metros. x: izquierda→derecha, y: altura, z: +z hacia el público (−z fondo del escenario). "
                + "rotation [x, y, z] en grados; y = giro visto desde arriba; z = 180 cabeza en el piso apuntando arriba.",
        ]
    }

    static func describe(_ p: FixtureProfile) -> [String: Any] {
        ["id": p.id, "manufacturer": p.manufacturer, "name": p.name, "pan": p.panRange, "tilt": p.tiltRange,
         "modes": p.modes.enumerated().map { i, m in
             ["index": i, "name": m.name, "channels": m.channels.count, "cells": m.cellCount] as [String: Any]
         }]
    }

    // MARK: - Fixtures

    static func addFixtures(_ r: [String: Any], _ show: inout Show, _ library: [FixtureProfile]) throws -> [String: Any] {
        guard let query = r["profile"] as? String else { throw Failure("Falta \"profile\"") }
        let profile = try findProfile(query, in: library)
        let modeIndex = try findMode(r["mode"], in: profile)
        let count = int(r["count"]) ?? 1
        guard count >= 1, count <= 512 else { throw Failure("\"count\" debe ser 1…512") }
        let footprint = profile.modes[modeIndex].channels.count
        let universe = int(r["universe"]) ?? 1
        let slots: [(universe: Int, address: Int)]
        if let start = int(r["address"]) {
            var u = universe, a = start
            slots = (0..<count).map { _ in
                if a + footprint - 1 > 512 { u += 1; a = 1 }
                defer { a += footprint }
                return (u, a)
            }
        } else {
            slots = show.forwardPatch(footprints: [Int](repeating: footprint, count: count), from: universe)
        }
        let prefix = r["name"] as? String ?? profile.name
        let existing = show.fixtures.filter { $0.profile.id == profile.id }.count
        var added: [Fixture] = []
        for n in 0..<count {
            var f = Fixture(name: "\(prefix) \(existing + n + 1)", profile: profile, modeIndex: modeIndex,
                            universe: slots[n].universe, address: slots[n].address,
                            position: Vec3(Double(n) - Double(count - 1) / 2, 6, 0))
            f.number = (show.fixtures.map(\.number).max() ?? 0) + 1 + n
            if let start = int(r["number"]) { f.number = start + n }
            added.append(f)
        }
        if let layout = r["layout"] as? [String: Any] {
            place(&added, try arrayLayout(layout))
        }
        show.fixtures += added
        if let name = r["group"] as? String { setGroup(name, ids: added.map(\.id), in: &show) }
        return ["added": added.map { ["number": $0.number, "name": $0.name, "universe": $0.universe,
                                      "address": $0.address, "position": vec($0.position)] as [String: Any] }]
    }

    // MARK: - Library

    /// Profiles from files (.gdtf, OFL .json, Foton profiles): read here, off any show's thread.
    public static func loadProfiles(paths: [String]) throws -> [FixtureProfile] {
        try paths.flatMap { path -> [FixtureProfile] in
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            do {
                return try LibraryImporter.load(url: url)
            } catch {
                throw Failure("No se pudo importar \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    /// The request's "path"/"paths" as a list.
    public static func paths(_ r: [String: Any]) -> [String] {
        if let list = r["paths"] as? [String] { return list }
        if let one = r["path"] as? String { return [one] }
        return []
    }

    /// Adds profiles to the show's library, replacing older copies of the same fixture (same id), and by default
    /// moves the fixtures that use them onto the new copy (same mode by name, else same index; patch kept).
    /// Profiles come already decoded in "profiles" (the MCP reads the files so Foton's main thread doesn't),
    /// or are read from "path"/"paths".
    static func importLibrary(_ r: [String: Any], _ show: inout Show) throws -> [String: Any] {
        var profiles: [FixtureProfile] = []
        if let encoded = r["profiles"] as? [Any] {
            let data = try JSONSerialization.data(withJSONObject: encoded)
            profiles = try JSONDecoder().decode([FixtureProfile].self, from: data)
        } else {
            let list = paths(r)
            guard !list.isEmpty else { throw Failure("Falta \"path\" o \"paths\" (archivos .gdtf, OFL .json o perfiles de STROB3)") }
            profiles = try loadProfiles(paths: list)
        }
        guard !profiles.isEmpty else { throw Failure("Los archivos no tienen perfiles") }
        let updateFixtures = r["update_fixtures"] as? Bool ?? true
        var updated: [[String: Any]] = []
        var warnings: [String] = []
        for profile in profiles {
            show.library.removeAll { $0.id == profile.id }
            show.library.append(profile)
            guard updateFixtures else { continue }
            let users = show.fixtures.filter { $0.profile.id == profile.id }
            guard !users.isEmpty else { continue }
            // Each fixture keeps its mode: by name, else by position.
            var byMode: [Int: [UUID]] = [:]
            for f in users {
                if let i = profile.modes.firstIndex(where: { $0.name == f.mode.name }) {
                    byMode[i, default: []].append(f.id)
                } else {
                    let i = min(f.modeIndex, max(profile.modes.count - 1, 0))
                    byMode[i, default: []].append(f.id)
                    warnings.append("\(f.name) (#\(f.number)): el modo \"\(f.mode.name)\" no existe en el perfil nuevo; quedó en \"\(profile.modes[i].name)\"")
                }
            }
            for (mode, ids) in byMode { show.replaceType(ids, profile: profile, modeIndex: mode, repatch: false) }
            updated.append(["profile": profile.id, "fixtures": users.map(\.number).sorted()])
        }
        var result: [String: Any] = ["imported": profiles.map(describe), "updated": updated]
        if !warnings.isEmpty { result["warnings"] = warnings }
        return result
    }

    /// Changes the fixtures' type (profile and mode), keeping position, number, patch, cues, presets and groups.
    static func replaceType(_ r: [String: Any], _ show: inout Show, _ library: [FixtureProfile]) throws -> [String: Any] {
        let ids = try select(r["fixtures"], in: show)
        guard !ids.isEmpty else { throw Failure("No hay luminarias seleccionadas") }
        guard let query = r["profile"] as? String else { throw Failure("Falta \"profile\"") }
        // The show's own copy (just imported) wins over an older one with the same id.
        var seen = Set<String>()
        let profile = try findProfile(query, in: (show.library + library).filter { seen.insert($0.id).inserted })
        let repatch = r["repatch"] as? Bool ?? false
        var byMode: [Int: [UUID]] = [:]
        if r["mode"] != nil {
            byMode[try findMode(r["mode"], in: profile)] = ids
        } else {
            // Without a mode, each fixture keeps its mode by name when the new profile has it, else mode 0.
            for id in ids {
                let current = show.fixtures.first { $0.id == id }?.mode.name
                byMode[profile.modes.firstIndex { $0.name == current } ?? 0, default: []].append(id)
            }
        }
        for (mode, group) in byMode { show.replaceType(group, profile: profile, modeIndex: mode, repatch: repatch) }
        let changed = show.fixtures.filter { ids.contains($0.id) }.sorted { $0.number < $1.number }
        return ["profile": profile.id,
                "changed": changed.map { ["number": $0.number, "mode": $0.mode.name, "universe": $0.universe,
                                          "address": $0.address] as [String: Any] }]
    }

    static func arrange(_ r: [String: Any], _ show: inout Show) throws -> [String: Any] {
        let ids = try select(r["fixtures"], in: show)
        guard let layoutArgs = r["layout"] as? [String: Any] else { throw Failure("Falta \"layout\"") }
        let layout = try arrayLayout(layoutArgs)
        var fixtures = ids.compactMap { id in show.fixtures.first { $0.id == id } }
        place(&fixtures, layout)
        for f in fixtures {
            if let i = show.fixtures.firstIndex(where: { $0.id == f.id }) { show.fixtures[i] = f }
        }
        return ["arranged": fixtures.map { ["number": $0.number, "position": vec($0.position), "yaw": $0.rotation.y] as [String: Any] }]
    }

    static func transform(_ r: [String: Any], _ show: inout Show) throws -> [String: Any] {
        let ids = Set(try select(r["fixtures"], in: show))
        let position = try optionalVec(r["position"])
        let offset = try optionalVec(r["offset"])
        let rotation = try optionalVec(r["rotation"])
        let yawDelta = double(r["yaw_delta"])
        for i in show.fixtures.indices where ids.contains(show.fixtures[i].id) {
            if let position { show.fixtures[i].position = position }
            if let offset {
                show.fixtures[i].position.x += offset.x
                show.fixtures[i].position.y += offset.y
                show.fixtures[i].position.z += offset.z
            }
            if let rotation { show.fixtures[i].rotation = rotation }
            if let yawDelta { show.fixtures[i].rotation.y = ArrayLayout.normalize(show.fixtures[i].rotation.y + yawDelta) }
        }
        return ["changed": ids.count]
    }

    static func patch(_ r: [String: Any], _ show: inout Show) throws -> [String: Any] {
        let ids = try select(r["fixtures"], in: show)
        let universe = int(r["universe"]) ?? 1
        // Free their addresses first, so a re-patch can reuse them.
        for i in show.fixtures.indices where ids.contains(show.fixtures[i].id) { show.fixtures[i].universe = 0 }
        let fixtures = ids.compactMap { id in show.fixtures.first { $0.id == id } }
        let slots: [(universe: Int, address: Int)]
        if let start = int(r["address"]) {
            var u = universe, a = start
            slots = fixtures.map { f in
                if a + f.footprint - 1 > 512 { u += 1; a = 1 }
                defer { a += f.footprint }
                return (u, a)
            }
        } else {
            slots = show.forwardPatch(footprints: fixtures.map(\.footprint), from: universe)
        }
        for (f, slot) in zip(fixtures, slots) {
            guard let i = show.fixtures.firstIndex(where: { $0.id == f.id }) else { continue }
            show.fixtures[i].universe = slot.universe
            show.fixtures[i].address = slot.address
        }
        return ["patched": zip(fixtures, slots).map { ["number": $0.number, "universe": $1.universe, "address": $1.address] }]
    }

    static func group(_ r: [String: Any], _ show: inout Show) throws -> [String: Any] {
        guard let name = r["name"] as? String, !name.isEmpty else { throw Failure("Falta \"name\"") }
        if r["delete"] as? Bool == true {
            show.groups.removeAll { $0.name == name }
            return ["deleted": name]
        }
        let ids = try select(r["fixtures"], in: show)
        setGroup(name, ids: ids, in: &show)
        return ["group": name, "count": ids.count]
    }

    // MARK: - Venue and markers

    static func venue(_ r: [String: Any], _ show: inout Show) throws -> [String: Any] {
        if let v = r["name"] as? String { show.venue.name = v }
        if let v = double(r["width"]) { show.venue.width = v }
        if let v = double(r["depth"]) { show.venue.depth = v }
        if let v = double(r["height"]) { show.venue.height = v }
        if r["clear_areas"] as? Bool == true { show.venue.areas = [] }
        if let name = r["remove_area"] as? String { show.venue.areas.removeAll { $0.name == name } }
        if let a = r["area"] as? [String: Any] {
            guard let name = a["name"] as? String else { throw Failure("El área necesita \"name\"") }
            let kind = (a["kind"] as? String).flatMap(VenueAreaKind.init(rawValue:)) ?? .other
            let shape = (a["shape"] as? String).flatMap(VenueArea.Shape.init(rawValue:)) ?? .rectangle
            var area = show.venue.areas.first { $0.name == name }
                ?? VenueArea(name: name, kind: kind, x: 0, z: 0, width: 4, depth: 4)
            area.kind = (a["kind"] as? String).flatMap(VenueAreaKind.init(rawValue:)) ?? area.kind
            area.shape = (a["shape"] as? String) == nil ? area.shape : shape
            if let v = double(a["x"]) { area.x = v }
            if let v = double(a["z"]) { area.z = v }
            if let v = double(a["width"]) { area.width = v }
            if let v = double(a["depth"]) { area.depth = v }
            if let v = double(a["elevation"]) { area.elevation = v }
            if let v = double(a["rotation"]) { area.rotation = v }
            if let i = show.venue.areas.firstIndex(where: { $0.name == name }) {
                show.venue.areas[i] = area
            } else {
                show.venue.areas.append(area)
            }
        }
        return ["venue": summary(show)["venue"] ?? [:]]
    }

    static func marker(_ r: [String: Any], _ show: inout Show) throws -> [String: Any] {
        guard let name = r["name"] as? String else { throw Failure("Falta \"name\"") }
        let position = try optionalVec(r["position"]) ?? Vec3(0, 1.5, 0)
        if let i = show.markers.firstIndex(where: { $0.name == name }) {
            show.markers[i].spatial.center = position
        } else {
            let n = show.markers.count + 1
            show.markers.append(Marker(name: name, hue: Double(n) * 0.17, spatial: SpatialSnapshot(center: position)))
        }
        return ["marker": name, "position": vec(position)]
    }

    /// Creates a cue list (an executor), or replaces the cues of the one with that name.
    /// `cues`: [{name, number?, fade?, looks: [{fixtures, dimmer 0…1, rgb [r,g,b] 0…255 or colors [[r,g,b], …]
    /// cycled across the fixtures, white 0…255}]}]. Emitters the look doesn't name (amber, UV…) go to 0.
    static func cueList(_ r: [String: Any], _ show: inout Show) throws -> [String: Any] {
        guard let name = r["name"] as? String else { throw Failure("Falta \"name\"") }
        guard let specs = r["cues"] as? [[String: Any]] else { throw Failure("Falta \"cues\"") }
        let byID = Dictionary(show.fixtures.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var cues: [Cue] = []
        for (n, spec) in specs.enumerated() {
            var cue = Cue(name: spec["name"] as? String ?? "Cue \(n + 1)", fade: double(spec["fade"]) ?? 2)
            cue.number = double(spec["number"]) ?? Double(n + 1)
            cue.phasers = []
            for look in spec["looks"] as? [[String: Any]] ?? [] {
                let ids = try select(look["fixtures"], in: show)
                var colors: [[Double]] = []
                if let list = look["colors"] as? [[Any]] { colors = list.map { $0.compactMap(double) } }
                else if let one = look["rgb"] as? [Any] { colors = [one.compactMap(double)] }
                guard colors.allSatisfy({ $0.count == 3 }) else { throw Failure("Cada color son 3 números (r, g, b de 0 a 255)") }
                let white = (double(look["white"]) ?? 0) / 255
                for (i, id) in ids.enumerated() {
                    guard let f = byID[id] else { continue }
                    var v = cue.values[id] ?? FixtureValues()
                    if let dimmer = double(look["dimmer"]) { v.values[.intensity] = min(max(dimmer, 0), 1) }
                    if !colors.isEmpty {
                        let c = colors[i % colors.count]
                        for kind in [ChannelKind.red, .green, .blue, .white, .amber, .uv, .lime, .coolWhite, .warmWhite,
                                     .cyan, .magenta, .yellow] where f.mode.has(kind) {
                            switch kind {
                            case .red: v.values[kind] = c[0] / 255
                            case .green: v.values[kind] = c[1] / 255
                            case .blue: v.values[kind] = c[2] / 255
                            case .white: v.values[kind] = white
                            default: v.values[kind] = 0
                            }
                        }
                    }
                    cue.values[id] = v
                    if !cue.order.contains(id) { cue.order.append(id) }
                }
            }
            cues.append(cue)
        }
        if let i = show.cueLists.firstIndex(where: { $0.name.lowercased() == name.lowercased() }) {
            show.cueLists[i].cues = cues
            show.cueLists[i].normalizeNumbers()
        } else {
            show.cueLists.append(CueList(name: name, cues: cues))
        }
        return ["list": name, "executor": (show.cueLists.firstIndex { $0.name.lowercased() == name.lowercased() } ?? 0) + 1,
                "cues": cues.map { ["number": $0.number, "name": $0.name, "fixtures": $0.values.count] as [String: Any] }]
    }

    // MARK: - Helpers

    /// "1-6, 9", [1, 2, 3], "all" or "group:Name".
    public static func select(_ value: Any?, in show: Show) throws -> [UUID] {
        let byNumber = Dictionary(show.fixtures.map { ($0.number, $0.id) }, uniquingKeysWith: { a, _ in a })
        var numbers: [Int] = []
        switch value {
        case let list as [Any]:
            numbers = list.compactMap(int)
        case let text as String:
            let t = text.trimmingCharacters(in: .whitespaces)
            if t.lowercased() == "all" || t.lowercased() == "todas" {
                return show.fixtures.sorted { $0.number < $1.number }.map(\.id)
            }
            if t.lowercased().hasPrefix("group:") {
                let name = String(t.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                guard let g = show.groups.first(where: { $0.name.lowercased() == name.lowercased() }) else {
                    throw Failure("No existe el grupo \(name)")
                }
                return g.fixtureIDs
            }
            for part in t.split(whereSeparator: { $0 == "," || $0 == " " }) {
                let bounds = part.split(separator: "-").compactMap { Int($0) }
                if bounds.count == 2, bounds[0] <= bounds[1] { numbers += Array(bounds[0]...bounds[1]) }
                else if bounds.count == 1 { numbers += bounds }
            }
        default:
            throw Failure("Falta \"fixtures\" (\"1-6, 9\", [1,2], \"all\" o \"group:Nombre\")")
        }
        let missing = numbers.filter { byNumber[$0] == nil }
        if !missing.isEmpty { throw Failure("No existen las luminarias \(missing.map(String.init).joined(separator: ", "))") }
        return numbers.compactMap { byNumber[$0] }
    }

    static func findProfile(_ query: String, in library: [FixtureProfile]) throws -> FixtureProfile {
        let q = query.lowercased()
        if let exact = library.first(where: { $0.id.lowercased() == q || $0.name.lowercased() == q }) { return exact }
        let matches = library.filter { "\($0.manufacturer) \($0.name)".lowercased().contains(q) }
        if matches.count == 1 { return matches[0] }
        if matches.isEmpty { throw Failure("No hay perfil que coincida con \"\(query)\". Usa la operación profiles.") }
        throw Failure("\"\(query)\" coincide con varios: \(matches.map(\.id).joined(separator: ", "))")
    }

    static func findMode(_ value: Any?, in profile: FixtureProfile) throws -> Int {
        if let i = int(value) {
            guard profile.modes.indices.contains(i) else { throw Failure("\(profile.name) no tiene modo \(i)") }
            return i
        }
        if let name = value as? String {
            guard let i = profile.modes.firstIndex(where: { $0.name.lowercased() == name.lowercased() }) else {
                throw Failure("\(profile.name) no tiene el modo \"\(name)\": \(profile.modes.map(\.name).joined(separator: ", "))")
            }
            return i
        }
        return 0
    }

    static func arrayLayout(_ a: [String: Any]) throws -> ArrayLayout {
        var l = ArrayLayout()
        if let s = a["shape"] as? String {
            guard let shape = ArrayShape(rawValue: s) else { throw Failure("shape: circle, arc, line o grid") }
            l.shape = shape
            if shape == .line || shape == .grid { l.facing = .fixed }
        }
        if let c = try optionalVec(a["center"]) { l.center = c }
        if let v = double(a["radius"]) { l.radius = v }
        if let v = double(a["start_angle"]) { l.startAngle = v }
        if let v = double(a["sweep"]) { l.sweep = v }
        if let v = double(a["spacing"]) { l.spacing = v }
        if let v = int(a["columns"]) { l.columns = v }
        if let v = double(a["line_angle"]) { l.lineAngle = v }
        if let f = a["facing"] as? String {
            guard let facing = ArrayFacing(rawValue: f) else { throw Failure("facing: outward, inward, radial o fixed") }
            l.facing = facing
        }
        if let v = double(a["yaw"]) { l.yaw = v }
        if let v = double(a["yaw_offset"]) { l.yawOffset = v }
        if let v = a["clockwise"] as? Bool { l.clockwise = v }
        return l
    }

    static func place(_ fixtures: inout [Fixture], _ layout: ArrayLayout) {
        for (i, p) in layout.placements(count: fixtures.count).enumerated() {
            fixtures[i].position = p.position
            fixtures[i].rotation.y = p.yaw
        }
    }

    static func setGroup(_ name: String, ids: [UUID], in show: inout Show) {
        if let i = show.groups.firstIndex(where: { $0.name == name }) {
            show.groups[i].fixtureIDs = ids
        } else {
            show.groups.append(FixtureGroup(name: name, fixtureIDs: ids))
        }
    }

    static func vec(_ v: Vec3) -> [Double] { [v.x, v.y, v.z] }

    static func optionalVec(_ value: Any?) throws -> Vec3? {
        guard let value else { return nil }
        guard let list = value as? [Any], list.count == 3, let x = double(list[0]), let y = double(list[1]), let z = double(list[2]) else {
            throw Failure("Se esperaba [x, y, z]")
        }
        return Vec3(x, y, z)
    }

    static func int(_ value: Any?) -> Int? {
        switch value {
        case let n as Int: n
        case let n as Double: Int(n)
        case let n as NSNumber: n.intValue
        case let s as String: Int(s)
        default: nil
        }
    }

    static func double(_ value: Any?) -> Double? {
        switch value {
        case let n as Double: n
        case let n as Int: Double(n)
        case let n as NSNumber: n.doubleValue
        case let s as String: Double(s)
        default: nil
        }
    }
}

extension ConsoleCommand {
    /// Design requests run on a copy. The Mac and the file-based CLI commit
    /// only successful edits. Queries never create undo entries or rewrite files.
    public struct Design {
        private let request: [String: Any]

        public init(_ request: [String: Any]) { self.request = request }

        public func apply(to show: Show, library: [FixtureProfile]) throws
            -> (response: [String: Any], edited: Show?) {
            var copy = show
            let response = try DesignOps.apply(request, to: &copy, library: library)
            let readOnly = DesignOps.readOnly.contains(request["op"] as? String ?? "")
            return (response, readOnly ? nil : copy)
        }
    }
}
