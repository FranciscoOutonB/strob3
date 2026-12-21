import CryptoKit
import Foundation

/// Writes a GDTF 1.2 file (a ZIP with description.xml) from a Foton profile, so an MVR carries its
/// fixture types and grandMA3 / Depence / Capture can patch it without a library lookup.
///
/// Geometry: Body → (Yoke → Head when the fixture pans/tilts) → one Beam per cell. Fixtures whose cells
/// pan/tilt on their own (a batten of moving heads) get a Yoke/Head/Beam per cell. A channel lands on the
/// geometry of its cell; whole-fixture channels on the Head (or the Body). Two channels of the same
/// function in one cell (eight cool-white strobe sections of one head) each get their own sub-beam.
/// Attribute names are GDTF's standard ones, as grandMA3 knows them.
public enum GDTFExport {
    public static func gdtf(_ profile: FixtureProfile) -> Data {
        ZipWriter.stored(["description.xml": Data(description(profile).utf8)])
    }

    /// Stable fixture type id for a profile (same profile → same id across exports).
    public static func typeID(_ profile: FixtureProfile) -> String {
        let hash = Array(Insecure.MD5.hash(data: Data(profile.id.utf8)))
        var b = hash
        b[6] = (b[6] & 0x0F) | 0x30   // version 3 (name based)
        b[8] = (b[8] & 0x3F) | 0x80
        let hex = b.map { String(format: "%02X", $0) }.joined()
        let p = Array(hex)
        return "\(String(p[0..<8]))-\(String(p[8..<12]))-\(String(p[12..<16]))-\(String(p[16..<20]))-\(String(p[20..<32]))"
    }

    // MARK: Attributes

    struct AttributeInfo {
        var name: String
        var pretty: String
        var feature: String
        var activation: String?
        var physical: (Double, Double)
    }

    static func attribute(for kind: ChannelKind, profile: FixtureProfile) -> AttributeInfo? {
        switch kind {
        case .intensity: AttributeInfo(name: "Dimmer", pretty: "Dim", feature: "Dimmer.Dimmer", physical: (0, 1))
        case .pan: AttributeInfo(name: "Pan", pretty: "P", feature: "Position.PanTilt", activation: "PanTilt",
                                 physical: (-profile.panRange / 2, profile.panRange / 2))
        case .tilt: AttributeInfo(name: "Tilt", pretty: "T", feature: "Position.PanTilt", activation: "PanTilt",
                                  physical: (-profile.tiltRange / 2, profile.tiltRange / 2))
        case .red: color("R", "R")
        case .green: color("G", "G")
        case .blue: color("B", "B")
        case .white: color("W", "W")
        case .amber: color("RY", "Amber")
        case .lime: color("GY", "Lime")
        case .uv: color("UV", "UV")
        case .coolWhite: color("CW", "CW")
        case .warmWhite: color("WW", "WW")
        case .cyan: AttributeInfo(name: "ColorSub_C", pretty: "C", feature: "Color.RGB", activation: "ColorRGB", physical: (0, 1))
        case .magenta: AttributeInfo(name: "ColorSub_M", pretty: "M", feature: "Color.RGB", activation: "ColorRGB", physical: (0, 1))
        case .yellow: AttributeInfo(name: "ColorSub_Y", pretty: "Y", feature: "Color.RGB", activation: "ColorRGB", physical: (0, 1))
        case .zoom: AttributeInfo(name: "Zoom", pretty: "Zoom", feature: "Focus.Focus",
                                  physical: (profile.beamAngleMin, profile.beamAngleMax))
        case .focus: AttributeInfo(name: "Focus1", pretty: "Focus1", feature: "Focus.Focus", physical: (0, 1))
        case .iris: AttributeInfo(name: "Iris", pretty: "Iris", feature: "Beam.Beam", physical: (0, 1))
        case .shutter: AttributeInfo(name: "Shutter1", pretty: "Sh1", feature: "Beam.Beam", physical: (0, 1))
        case .prism: AttributeInfo(name: "Prism1", pretty: "Prism1", feature: "Beam.Beam", physical: (0, 1))
        case .colorWheel: AttributeInfo(name: "Color1", pretty: "C1", feature: "Color.Color", physical: (0, 1))
        case .gobo: AttributeInfo(name: "Gobo1", pretty: "G1", feature: "Gobo.Gobo", physical: (0, 1))
        case .speed: AttributeInfo(name: "PositionMSpeed", pretty: "Pos MSpeed", feature: "Control.Control", physical: (0, 1))
        case .control, .generic: nil
        }
    }

    static func color(_ suffix: String, _ pretty: String) -> AttributeInfo {
        AttributeInfo(name: "ColorAdd_\(suffix)", pretty: pretty, feature: "Color.RGB", activation: "ColorRGB", physical: (0, 1))
    }

    // MARK: Layout

    /// One DMX channel of a mode: a coarse byte and its fine bytes.
    struct Slot {
        var channel: ChannelDefinition
        var offsets: [Int]
        var cell: Int?
        var attribute: AttributeInfo
        var base = ""
        var geometry = ""
    }

    struct Geometry {
        var name: String
        var kind: String        // Geometry, Axis, Beam
        var model: String
        var x: Double = 0
        var z: Double = 0
        var children: [Geometry] = []
    }

    static let cellPitch = 0.2

    /// Channels per mode with their GDTF attribute and geometry (sub-beams added for a function repeated
    /// in one cell). Shared with the grandMA3 export so both use the same attribute names.
    static func layout(_ profile: FixtureProfile)
        -> (modes: [(FixtureMode, [Slot])], extraBeams: [String: [String]], attributes: [String: AttributeInfo]) {
        let cellCount = profile.modes.map(\.cellCount).max() ?? 0
        let perCellMotion = profile.modes.contains { m in m.cellKinds.contains(.pan) || m.cellKinds.contains(.tilt) }
        let moving = profile.isMovingHead
        var extraBeams: [String: [String]] = [:]   // parent beam → extra beam names
        var modes: [(FixtureMode, [Slot])] = []
        var attributes: [String: AttributeInfo] = [:]
        for mode in profile.modes {
            let cells = mode.cells
            var slots: [Slot] = []
            var offset = 1
            var i = 0
            var genericCount: [String: Int] = [:]
            while i < mode.channels.count {
                let c = mode.channels[i]
                var offsets = [offset]
                var j = i + 1
                while j < mode.channels.count, mode.channels[j].fineLevel > 0, mode.channels[j].kind == c.kind,
                      cells[j] == cells[i], c.fineLevel == 0, c.kind != .generic {
                    offsets.append(offset + (j - i)); j += 1
                }
                let cell = cells[i]
                let base = baseGeometry(kind: c.kind, cell: cell, moving: moving, perCellMotion: perCellMotion, cellCount: cellCount)
                var info: AttributeInfo
                if let known = attribute(for: c.kind, profile: profile) {
                    info = known
                } else {
                    let n = (genericCount[base] ?? 0) + 1
                    genericCount[base] = n
                    info = AttributeInfo(name: "Control\(n)", pretty: "Ctrl\(n)", feature: "Control.Control", physical: (0, 1))
                }
                let taken = slots.filter { $0.base == base && $0.attribute.name == info.name }.count
                if taken > 0, base == "WHOLE" {
                    // Rare: the same function twice on the whole fixture. Keep it as a numbered control.
                    let n = (genericCount[base] ?? 0) + 1
                    genericCount[base] = n
                    info = AttributeInfo(name: "Control\(n)", pretty: "Ctrl\(n)", feature: "Control.Control", physical: (0, 1))
                }
                var slot = Slot(channel: c, offsets: offsets, cell: cell, attribute: info, base: base, geometry: base)
                // A function already used on this cell goes to its own sub-beam.
                if taken > 0, base != "WHOLE" {
                    let sub = "\(base) \(taken + 1)"
                    slot.geometry = sub
                    if !(extraBeams[base]?.contains(sub) ?? false) { extraBeams[base, default: []].append(sub) }
                }
                attributes[info.name] = info
                slots.append(slot)
                offset += offsets.count
                i = j
            }
            modes.append((mode, slots))
        }
        return (modes, extraBeams, attributes)
    }

    /// GDTF attribute of each channel of a mode, by channel name (coarse channels only).
    public static func attributeNames(_ profile: FixtureProfile, modeIndex: Int) -> [String: (attribute: String, cell: Int?)] {
        let modes = layout(profile).modes
        guard modes.indices.contains(modeIndex) else { return [:] }
        var map: [String: (attribute: String, cell: Int?)] = [:]
        for s in modes[modeIndex].1 { map[s.channel.name] = (s.attribute.name, s.cell) }
        return map
    }

    public static func description(_ profile: FixtureProfile) -> String {
        let cellCount = profile.modes.map(\.cellCount).max() ?? 0
        let perCellMotion = profile.modes.contains { m in m.cellKinds.contains(.pan) || m.cellKinds.contains(.tilt) }
        let moving = profile.isMovingHead
        let length = max(Double(max(cellCount, 1)) * cellPitch, 0.3)
        func cellX(_ n: Int) -> Double { -length / 2 + (Double(n) - 0.5) * length / Double(max(cellCount, 1)) }

        var (modes, extraBeams, attributes) = layout(profile)

        // Geometry tree.
        func beams(cell: Int?) -> [Geometry] {
            let name = cell.map { "Beam \($0)" } ?? "Beam"
            var beam = Geometry(name: name, kind: "Beam", model: "Beam", x: cell.map(cellX) ?? 0, z: -0.05)
            beam.children = (extraBeams[name] ?? []).map { Geometry(name: $0, kind: "Beam", model: "Beam", z: -0.001) }
            return [beam]
        }
        let cellList: [Int?] = cellCount > 0 ? (1...cellCount).map { Optional($0) } : [nil]
        var body = Geometry(name: "Body", kind: "Geometry", model: "Body")
        if moving && perCellMotion {
            body.children = cellList.map { cell in
                var head = Geometry(name: "Head \(cell ?? 1)", kind: "Axis", model: "Head", z: -0.1)
                head.children = beams(cell: cell).map { var b = $0; b.x = 0; return b }
                var yoke = Geometry(name: "Yoke \(cell ?? 1)", kind: "Axis", model: "Yoke", x: cell.map(cellX) ?? 0, z: -0.05)
                yoke.children = [head]
                return yoke
            }
        } else if moving {
            var head = Geometry(name: "Head", kind: "Axis", model: "Head", z: -0.1)
            head.children = cellList.flatMap(beams)
            var yoke = Geometry(name: "Yoke", kind: "Axis", model: "Yoke", z: -0.05)
            yoke.children = [head]
            body.children = [yoke]
        } else {
            body.children = cellList.flatMap(beams)
        }
        // Single-beam fixtures: whole-fixture channels sit on the beam itself.
        let topName = moving && !perCellMotion ? "Head" : (cellCount == 0 ? "Beam" : "Body")
        for m in modes.indices {
            for s in modes[m].1.indices where modes[m].1[s].geometry == "WHOLE" {
                modes[m].1[s].geometry = topName
            }
        }

        // XML.
        let e = MVR.escape
        var x = """
        <?xml version="1.0" encoding="UTF-8" standalone="no" ?>
        <GDTF DataVersion="1.2">
          <FixtureType Name="\(e(profile.name))" ShortName="\(e(String(profile.name.prefix(16))))" LongName="\(e(profile.name))" Manufacturer="\(e(profile.manufacturer))" Description="Exportado desde Foton" FixtureTypeID="\(typeID(profile))" Thumbnail="" RefFT="" CanHaveChildren="Yes">
            <AttributeDefinitions>
              <ActivationGroups>
                <ActivationGroup Name="PanTilt"/>
                <ActivationGroup Name="ColorRGB"/>
              </ActivationGroups>
              <FeatureGroups>
                <FeatureGroup Name="Dimmer" Pretty="Dimmer"><Feature Name="Dimmer"/></FeatureGroup>
                <FeatureGroup Name="Position" Pretty="Position"><Feature Name="PanTilt"/></FeatureGroup>
                <FeatureGroup Name="Gobo" Pretty="Gobo"><Feature Name="Gobo"/></FeatureGroup>
                <FeatureGroup Name="Color" Pretty="Color"><Feature Name="RGB"/><Feature Name="Color"/></FeatureGroup>
                <FeatureGroup Name="Beam" Pretty="Beam"><Feature Name="Beam"/></FeatureGroup>
                <FeatureGroup Name="Focus" Pretty="Focus"><Feature Name="Focus"/></FeatureGroup>
                <FeatureGroup Name="Control" Pretty="Control"><Feature Name="Control"/></FeatureGroup>
              </FeatureGroups>
              <Attributes>

        """
        for a in attributes.values.sorted(by: { $0.name < $1.name }) {
            let group = a.activation.map { " ActivationGroup=\"\($0)\"" } ?? ""
            x += "        <Attribute Name=\"\(a.name)\" Pretty=\"\(e(a.pretty))\"\(group) Feature=\"\(a.feature)\" PhysicalUnit=\"\(unit(a.name))\"/>\n"
        }
        x += """
              </Attributes>
            </AttributeDefinitions>
            <Wheels/>
            <PhysicalDescriptions/>
            <Models>
              <Model Name="Body" Length="\(MVR.fmt(length))" Width="0.15" Height="0.12" PrimitiveType="Cube"/>
              <Model Name="Yoke" Length="0.12" Width="0.08" Height="0.12" PrimitiveType="Yoke"/>
              <Model Name="Head" Length="0.12" Width="0.12" Height="0.12" PrimitiveType="Head"/>
              <Model Name="Beam" Length="0.05" Width="0.05" Height="0.01" PrimitiveType="Cylinder"/>
            </Models>
            <Geometries>

        """
        func write(_ g: Geometry, indent: String) {
            let pos = "{1,0,0,\(MVR.fmt(g.x))}{0,1,0,0}{0,0,1,\(MVR.fmt(g.z))}{0,0,0,1}"
            if g.kind == "Beam" {
                let angle = MVR.fmt((profile.beamAngleMin + profile.beamAngleMax) / 2)
                x += "\(indent)<Beam Name=\"\(e(g.name))\" Position=\"\(pos)\" Model=\"\(g.model)\" LampType=\"LED\" PowerConsumption=\"100\" LuminousFlux=\"5000\" ColorTemperature=\"6000\" BeamAngle=\"\(angle)\" FieldAngle=\"\(angle)\" BeamRadius=\"0.025\" BeamType=\"Wash\" ColorRenderingIndex=\"90\""
            } else {
                x += "\(indent)<\(g.kind) Name=\"\(e(g.name))\" Position=\"\(pos)\" Model=\"\(g.model)\""
            }
            if g.children.isEmpty {
                x += "/>\n"
            } else {
                x += ">\n"
                for c in g.children { write(c, indent: indent + "  ") }
                x += "\(indent)</\(g.kind)>\n"
            }
        }
        write(body, indent: "      ")
        x += """
            </Geometries>
            <DMXModes>

        """
        for (mode, slots) in modes {
            x += "      <DMXMode Name=\"\(e(mode.name))\" Geometry=\"Body\">\n        <DMXChannels>\n"
            for s in slots {
                let bytes = s.offsets.count
                let maxValue = (1 << (8 * bytes)) - 1
                let def = min(s.channel.defaultValue << (8 * (bytes - 1)), maxValue)
                let attr = s.attribute.name
                let fn = "\(attr) 1"
                let offsets = s.offsets.map(String.init).joined(separator: ",")
                x += "          <DMXChannel DMXBreak=\"1\" Offset=\"\(offsets)\" Highlight=\"None\" Geometry=\"\(e(s.geometry))\" InitialFunction=\"\(e(s.geometry))_\(attr).\(attr).\(fn)\">\n"
                x += "            <LogicalChannel Attribute=\"\(attr)\" Snap=\"No\" Master=\"None\" MibFade=\"0\" DMXChangeTimeLimit=\"0\">\n"
                x += "              <ChannelFunction Name=\"\(fn)\" Attribute=\"\(attr)\" OriginalAttribute=\"\(e(s.channel.name))\" DMXFrom=\"0/\(bytes)\" Default=\"\(def)/\(bytes)\" PhysicalFrom=\"\(MVR.fmt(s.attribute.physical.0))\" PhysicalTo=\"\(MVR.fmt(s.attribute.physical.1))\" RealFade=\"0\" RealAcceleration=\"0\" CustomName=\"\(e(s.channel.name))\""
                if s.channel.ranges.isEmpty {
                    x += "/>\n"
                } else {
                    x += ">\n"
                    for r in s.channel.ranges.sorted(by: { $0.start < $1.start }) {
                        let from = r.start << (8 * (bytes - 1))
                        x += "                <ChannelSet Name=\"\(e(r.label))\" DMXFrom=\"\(from)/\(bytes)\"/>\n"
                    }
                    x += "              </ChannelFunction>\n"
                }
                x += "            </LogicalChannel>\n          </DMXChannel>\n"
            }
            x += "        </DMXChannels>\n        <Relations/>\n        <FTMacros/>\n      </DMXMode>\n"
        }
        x += """
            </DMXModes>
            <Revisions>
              <Revision Text="STROB3" Date="\(ISO8601DateFormatter().string(from: Date()))" UserID="0"/>
            </Revisions>
            <FTPresets/>
            <Protocols/>
          </FixtureType>
        </GDTF>

        """
        return x
    }

    static func unit(_ attribute: String) -> String {
        switch attribute {
        case "Pan", "Tilt", "Zoom": "Angle"
        default: "None"
        }
    }

    /// Geometry a channel belongs to ("WHOLE" = the fixture's top geometry, resolved later).
    static func baseGeometry(kind: ChannelKind, cell: Int?, moving: Bool, perCellMotion: Bool, cellCount: Int) -> String {
        if perCellMotion, let cell {
            switch kind {
            case .pan: return "Yoke \(cell)"
            case .tilt: return "Head \(cell)"
            default: return "Beam \(cell)"
            }
        }
        if moving {
            switch kind {
            case .pan: return "Yoke"
            case .tilt: return "Head"
            default: break
            }
        }
        if let cell { return "Beam \(cell)" }
        return "WHOLE"
    }
}
