import Compression
import Foundation

/// Reads files out of a ZIP archive (stored or deflated), enough for GDTF fixture files.
public struct ZipArchive {
    public struct Entry {
        public var name: String
        var method: UInt16
        var compressedSize: Int
        var size: Int
        var localOffset: Int
    }

    public let entries: [Entry]
    private let data: [UInt8]

    public init?(_ data: Data) {
        let b = [UInt8](data)
        self.data = b
        func u16(_ o: Int) -> Int { o + 2 <= b.count ? Int(b[o]) | Int(b[o + 1]) << 8 : 0 }
        func u32(_ o: Int) -> Int { o + 4 <= b.count ? u16(o) | u16(o + 2) << 16 : 0 }
        // End of central directory: search backwards for its signature.
        guard b.count >= 22, let end = stride(from: b.count - 22, through: max(0, b.count - 65_557), by: -1)
            .first(where: { u32($0) == 0x0605_4B50 }) else { return nil }
        let count = u16(end + 10)
        var o = u32(end + 16)
        var entries: [Entry] = []
        for _ in 0..<count {
            guard u32(o) == 0x0201_4B50 else { break }
            let nameLength = u16(o + 28), extra = u16(o + 30), comment = u16(o + 32)
            guard o + 46 + nameLength <= b.count else { break }
            let name = String(decoding: b[o + 46..<o + 46 + nameLength], as: UTF8.self)
            entries.append(Entry(name: name, method: UInt16(u16(o + 10)), compressedSize: u32(o + 20),
                                 size: u32(o + 24), localOffset: u32(o + 42)))
            o += 46 + nameLength + extra + comment
        }
        self.entries = entries
    }

    public func read(_ name: String) -> Data? {
        guard let e = entries.first(where: { $0.name == name }) else { return nil }
        let b = data
        func u16(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
        let o = e.localOffset
        guard o + 30 <= b.count else { return nil }
        let start = o + 30 + u16(o + 26) + u16(o + 28)
        guard start + e.compressedSize <= b.count else { return nil }
        let raw = Array(b[start..<start + e.compressedSize])
        switch e.method {
        case 0: return Data(raw)
        case 8: return Self.inflate(raw, size: e.size)
        default: return nil
        }
    }

    /// Raw deflate (COMPRESSION_ZLIB in Apple's Compression is raw deflate, no zlib header).
    static func inflate(_ input: [UInt8], size: Int) -> Data? {
        guard size > 0 else { return Data() }
        var out = [UInt8](repeating: 0, count: size)
        let n = compression_decode_buffer(&out, size, input, input.count, nil, COMPRESSION_ZLIB)
        return n == size ? Data(out) : nil
    }
}

/// Loads GDTF fixture types (gdtf-share.com, manufacturers' downloads) into Foton profiles.
public enum GDTFImporter {
    public static func load(data: Data) throws -> FixtureProfile {
        guard let zip = ZipArchive(data), let xml = zip.read("description.xml") else {
            throw LibraryImportError.notGDTF
        }
        return try parse(xml: xml)
    }

    public static func parse(xml: Data) throws -> FixtureProfile {
        let reader = Reader()
        let parser = XMLParser(data: xml)
        parser.delegate = reader
        guard parser.parse() else { throw LibraryImportError.notGDTF }
        let name = reader.fixtureName.isEmpty ? "Sin nombre" : reader.fixtureName
        let modes = reader.modes.compactMap { mode -> FixtureMode? in
            let channels = mode.channels(defaults: reader.defaults)
            return channels.isEmpty ? nil : FixtureMode(name: mode.name, channels: channels)
        }
        guard !modes.isEmpty else { throw LibraryImportError.noModes(name) }
        return FixtureProfile(manufacturer: reader.manufacturer.isEmpty ? "Desconocido" : reader.manufacturer,
                              name: name, panRange: reader.panRange, tiltRange: reader.tiltRange,
                              beamAngleMin: reader.beamMin ?? 25, beamAngleMax: reader.beamMax ?? reader.beamMin ?? 25,
                              modes: modes)
    }

    /// GDTF attribute name → Foton channel kind.
    static func kind(for attribute: String) -> ChannelKind {
        let a = attribute.lowercased()
        switch a {
        case "dimmer": return .intensity
        case "pan": return .pan
        case "tilt": return .tilt
        case "coloradd_r", "colorrgb_red": return .red
        case "coloradd_g", "colorrgb_green": return .green
        case "coloradd_b", "colorrgb_blue": return .blue
        case "coloradd_w", "colorrgb_white": return .white
        case "coloradd_a", "colorrgb_amber": return .amber
        case "coloradd_uv": return .uv
        case "coloradd_ly", "coloradd_lime": return .lime
        case "coloradd_c", "colorsub_c", "colorrgb_cyan": return .cyan
        case "coloradd_m", "colorsub_m", "colorrgb_magenta": return .magenta
        case "coloradd_y", "colorsub_y", "colorrgb_yellow": return .yellow
        case "zoom": return .zoom
        case "iris": return .iris
        default: break
        }
        if a.hasPrefix("focus") { return .focus }
        if a.hasPrefix("shutter") || a.hasPrefix("strobe") { return .shutter }
        if a.hasPrefix("color") && a.dropFirst(5).first?.isNumber == true { return .colorWheel }
        if a.hasPrefix("gobo") { return .gobo }
        if a.hasPrefix("prism") { return .prism }
        if a.contains("speed") || a.contains("time") { return .speed }
        if a.hasPrefix("control") || a.hasPrefix("reset") || a.hasPrefix("lamp") || a.hasPrefix("fan") { return .control }
        return .generic
    }

    struct Function {
        var name: String
        var from: Int
    }

    struct Channel {
        var offsets: [Int] = []
        var attribute = ""
        var defaultValue = 0
        var functions: [Function] = []
        var highlight: Int?
    }

    struct Mode {
        var name: String
        var channels: [Channel] = []

        func channels(defaults: [String: Int]) -> [ChannelDefinition] {
            var slots: [(offset: Int, def: ChannelDefinition)] = []
            for c in channels where !c.offsets.isEmpty {
                let kind = GDTFImporter.kind(for: c.attribute)
                // Ranges come from the channel functions; values are in the coarse byte's scale.
                let bytes = c.offsets.count
                let scale = Int(pow(256.0, Double(bytes - 1)))
                let starts = c.functions.map { $0.from / scale }
                let ranges = c.functions.count > 1 ? c.functions.enumerated().map { i, f in
                    ChannelRange(start: starts[i], end: i + 1 < starts.count ? max(starts[i], starts[i + 1] - 1) : 255, label: f.name)
                } : []
                let name = c.attribute.isEmpty ? "Canal \(c.offsets[0])" : c.attribute
                for (level, offset) in c.offsets.enumerated() {
                    let def = ChannelDefinition(name: level == 0 ? name : "\(name) fine\(level > 1 ? " \(level)" : "")",
                                                kind: kind, fineLevel: level,
                                                defaultValue: level == 0 ? c.defaultValue / scale : 0,
                                                ranges: level == 0 ? ranges : [])
                    slots.append((offset, def))
                }
            }
            // Channels by DMX offset; gaps (unused offsets) become generic placeholders.
            guard let last = slots.map(\.offset).max() else { return [] }
            let byOffset = Dictionary(slots.map { ($0.offset, $0.def) }, uniquingKeysWith: { a, _ in a })
            return (1...last).map { byOffset[$0] ?? ChannelDefinition(name: "Sin uso \($0)", kind: .generic) }
        }
    }

    final class Reader: NSObject, XMLParserDelegate {
        var fixtureName = ""
        var manufacturer = ""
        var modes: [Mode] = []
        var defaults: [String: Int] = [:]
        var panRange = 0.0
        var tiltRange = 0.0
        var beamMin: Double?
        var beamMax: Double?
        private var channel: Channel?
        private var inLogical = false

        /// "128/1" or "32768/2" → value in the channel's full resolution.
        static func dmxValue(_ s: String?, bytes: Int) -> Int {
            guard let s else { return 0 }
            let parts = s.split(separator: "/")
            guard let v = Int(parts.first ?? ""), let size = parts.count > 1 ? Int(parts[1]) : 1 else { return 0 }
            let shift = max(bytes - size, 0) * 8
            return v << shift
        }

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes a: [String: String] = [:]) {
            switch element {
            case "FixtureType":
                fixtureName = a["LongName"].flatMap { $0.isEmpty ? nil : $0 } ?? a["Name"] ?? ""
                manufacturer = a["Manufacturer"] ?? ""
            case "Beam":
                if let angle = a["BeamAngle"].flatMap(Double.init) {
                    beamMin = min(beamMin ?? angle, angle)
                    beamMax = max(beamMax ?? angle, angle)
                }
            case "DMXMode":
                modes.append(Mode(name: a["Name"] ?? "Modo \(modes.count + 1)"))
            case "DMXChannel":
                var c = Channel()
                c.offsets = (a["Offset"] ?? "").split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                c.highlight = a["Highlight"].map { Self.dmxValue($0, bytes: max(c.offsets.count, 1)) }
                // GDTF 1.0 keeps the default on the channel; later versions on the first function.
                c.defaultValue = Self.dmxValue(a["Default"], bytes: max(c.offsets.count, 1))
                channel = c
            case "LogicalChannel":
                inLogical = true
                if channel?.attribute.isEmpty == true { channel?.attribute = a["Attribute"] ?? "" }
            case "ChannelFunction":
                guard var c = channel else { return }
                let bytes = max(c.offsets.count, 1)
                let from = Self.dmxValue(a["DMXFrom"], bytes: bytes)
                if c.functions.isEmpty, let d = a["Default"] { c.defaultValue = Self.dmxValue(d, bytes: bytes) }
                c.functions.append(Function(name: a["Name"] ?? a["Attribute"] ?? "", from: from))
                // Physical range of pan/tilt, in degrees.
                let attribute = (a["Attribute"] ?? c.attribute).lowercased()
                if let lo = a["PhysicalFrom"].flatMap(Double.init), let hi = a["PhysicalTo"].flatMap(Double.init) {
                    if attribute == "pan" { panRange = max(panRange, abs(hi - lo)) }
                    if attribute == "tilt" { tiltRange = max(tiltRange, abs(hi - lo)) }
                }
                channel = c
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            switch element {
            case "DMXChannel":
                if let c = channel, !modes.isEmpty { modes[modes.count - 1].channels.append(c) }
                channel = nil
            case "LogicalChannel":
                inLogical = false
            default:
                break
            }
        }
    }
}
