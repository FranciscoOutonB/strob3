import Foundation

public enum LibraryImportError: LocalizedError {
    case notJSON
    case noModes(String)
    case notGDTF

    public var errorDescription: String? {
        switch self {
        case .notJSON: "El archivo no es JSON válido."
        case .noModes(let name): "\(name): no tiene modos compatibles."
        case .notGDTF: "El archivo no es un GDTF válido (description.xml no encontrado o ilegible)."
        }
    }
}

/// Loads fixture profiles from Open Fixture Library JSON (open-fixture-library.org) or Foton's own profile JSON.
public enum LibraryImporter {
    public static func load(url: URL) throws -> [FixtureProfile] {
        let data = try Data(contentsOf: url)
        if url.pathExtension.lowercased() == "gdtf" { return [try GDTFImporter.load(data: data)] }
        // Foton's own format: a single profile or an array of profiles.
        if let profiles = try? JSONDecoder().decode([FixtureProfile].self, from: data) { return profiles }
        if let profile = try? JSONDecoder().decode(FixtureProfile.self, from: data) { return [profile] }
        // OFL files don't contain the manufacturer; it's the parent folder name in the OFL repo layout.
        let folder = url.deletingLastPathComponent().lastPathComponent
        return [try OFLImporter.parse(data: data, manufacturerHint: prettify(folder))]
    }

    public static func prettify(_ key: String) -> String {
        key.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}

public enum OFLImporter {
    public static func parse(data: Data, manufacturerHint: String = "Desconocido") throws -> FixtureProfile {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw LibraryImportError.notJSON }
        let name = root["name"] as? String ?? "Sin nombre"
        let manufacturer = (root["manufacturer"] as? String) ?? (root["manufacturerName"] as? String) ?? manufacturerHint

        let physical = root["physical"] as? [String: Any]
        let focus = physical?["focus"] as? [String: Any]
        let lens = physical?["lens"] as? [String: Any]
        let panMax = degrees(focus?["panMax"]) ?? 0
        let tiltMax = degrees(focus?["tiltMax"]) ?? 0
        let beam = (lens?["degreesMinMax"] as? [Double]) ?? [25, 25]

        let wheels = root["wheels"] as? [String: [String: Any]] ?? [:]
        let available = root["availableChannels"] as? [String: [String: Any]] ?? [:]

        // Index every channel name and fine alias to its definition.
        var lookup: [String: ChannelDefinition] = [:]
        var detectedPan = false, detectedTilt = false
        for (channelName, json) in available {
            let caps = capabilities(of: json)
            let kind = kindFor(channelName: channelName, caps: caps)
            detectedPan = detectedPan || kind == .pan
            detectedTilt = detectedTilt || kind == .tilt
            let aliases = json["fineChannelAliases"] as? [String] ?? []
            let ranges = caps.compactMap { range(from: $0, channelName: channelName, wheels: wheels, fineCount: aliases.count) }
            lookup[channelName] = ChannelDefinition(name: channelName, kind: kind, fineLevel: 0,
                                                    defaultValue: defaultValue(json, caps: caps, fineCount: aliases.count),
                                                    ranges: ranges)
            for (i, alias) in aliases.enumerated() {
                lookup[alias] = ChannelDefinition(name: alias, kind: kind, fineLevel: i + 1)
            }
        }

        var modes: [FixtureMode] = []
        for modeJSON in root["modes"] as? [[String: Any]] ?? [] {
            let modeName = modeJSON["name"] as? String ?? "Modo"
            var channels: [ChannelDefinition] = []
            var supported = true
            for entry in modeJSON["channels"] as? [Any] ?? [] {
                if let channelName = entry as? String {
                    channels.append(lookup[channelName] ?? ChannelDefinition(name: channelName, kind: .generic))
                } else if entry is NSNull {
                    channels.append(ChannelDefinition(name: "Sin uso \(channels.count + 1)", kind: .generic))
                } else {
                    supported = false // matrix inserts need pixel expansion; not supported yet
                    break
                }
            }
            if supported, !channels.isEmpty { modes.append(FixtureMode(name: modeName, channels: channels)) }
        }
        guard !modes.isEmpty else { throw LibraryImportError.noModes(name) }

        return FixtureProfile(manufacturer: manufacturer, name: name,
                              panRange: panMax > 0 ? panMax : (detectedPan ? 540 : 0),
                              tiltRange: tiltMax > 0 ? tiltMax : (detectedTilt ? 270 : 0),
                              beamAngleMin: beam.first ?? 25, beamAngleMax: beam.last ?? 25,
                              modes: modes)
    }

    static func capabilities(of json: [String: Any]) -> [[String: Any]] {
        if let single = json["capability"] as? [String: Any] { return [single] }
        return json["capabilities"] as? [[String: Any]] ?? []
    }

    static func kindFor(channelName: String, caps: [[String: Any]]) -> ChannelKind {
        let lower = channelName.lowercased()
        let types = caps.compactMap { $0["type"] as? String }
        let main = types.first { $0 != "NoFunction" } ?? types.first ?? ""
        switch main {
        case "Intensity": return .intensity
        case "ColorIntensity":
            switch (caps.first?["color"] as? String ?? "").lowercased() {
            case "red": return .red
            case "green": return .green
            case "blue": return .blue
            case "white", "warm white", "cold white": return .white
            case "amber": return .amber
            case "uv": return .uv
            case "cyan": return .cyan
            case "magenta": return .magenta
            case "yellow": return .yellow
            case "lime": return .lime
            default: return .generic
            }
        case "Pan": return .pan
        case "Tilt": return .tilt
        case "ShutterStrobe", "StrobeSpeed", "StrobeDuration": return .shutter
        case "Zoom": return .zoom
        case "Focus": return .focus
        case "Iris": return .iris
        case "Prism", "PrismRotation": return .prism
        case "PanTiltSpeed", "Speed", "EffectSpeed": return .speed
        case "Maintenance": return .control
        case "WheelSlot", "WheelShake", "WheelRotation", "WheelSlotRotation":
            if lower.contains("gobo") { return .gobo }
            if lower.contains("color") || lower.contains("colour") { return .colorWheel }
            return .generic
        default:
            return .generic
        }
    }

    static func range(from cap: [String: Any], channelName: String, wheels: [String: [String: Any]], fineCount: Int) -> ChannelRange? {
        guard let dmx = cap["dmxRange"] as? [Int], dmx.count == 2 else { return nil }
        let shift = 8 * fineCount // ranges are given in the channel's full resolution
        var label = cap["comment"] as? String
        if label == nil, let slot = cap["slotNumber"] as? Double {
            let wheelName = cap["wheel"] as? String ?? channelName
            let slots = wheels[wheelName]?["slots"] as? [[String: Any]] ?? []
            let index = Int(slot) - 1
            if slots.indices.contains(index) {
                let s = slots[index]
                label = (s["name"] as? String) ?? (s["type"] as? String)
            }
        }
        if label == nil, let effect = cap["shutterEffect"] as? String { label = effect }
        if label == nil, let color = cap["color"] as? String { label = color }
        return ChannelRange(start: dmx[0] >> shift, end: dmx[1] >> shift, label: label ?? (cap["type"] as? String ?? "?"))
    }

    static func defaultValue(_ json: [String: Any], caps: [[String: Any]], fineCount: Int) -> Int {
        let maxValue = (1 << (8 * (fineCount + 1))) - 1
        if let v = json["defaultValue"] as? Int { return v >> (8 * fineCount) }
        if let s = json["defaultValue"] as? String, s.hasSuffix("%"), let pct = Double(s.dropLast()) {
            return Int(Double(maxValue) * pct / 100) >> (8 * fineCount)
        }
        // A shutter with no default should rest open, otherwise moving heads stay dark.
        if let open = caps.first(where: { ($0["shutterEffect"] as? String) == "Open" }),
           let dmx = open["dmxRange"] as? [Int], let start = dmx.first {
            return start >> (8 * fineCount)
        }
        return 0
    }

    static func degrees(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let s = value as? String, s == "infinite" { return 360 }
        return nil
    }
}
