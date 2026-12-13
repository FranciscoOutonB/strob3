import Foundation
import simd

/// My Virtual Rig (.mvr): a ZIP with GeneralSceneDescription.xml and the fixtures' GDTF files.
/// Used to exchange rigs with Depence, grandMA3, Vectorworks, Capture… MVR is right-handed with Z up and
/// millimetres; Foton is Y up, Z towards the audience, metres. A GDTF fixture hangs with its beam along −Z,
/// like Foton's −Y, so the same axis swap works for world and fixture frames.
public enum MVR {
    /// A fixture read from (or written to) an MVR scene.
    public struct Item: Sendable {
        public var uuid: UUID
        public var name: String
        public var number: Int
        public var gdtfSpec: String
        public var gdtfMode: String
        public var universe: Int
        public var address: Int
        public var position: Vec3
        public var rotation: Vec3
    }

    // MARK: Coordinates

    /// Foton → MVR axes: x stays, MVR y = −Foton z (upstage), MVR z = Foton y (up).
    static let swap = simd_double3x3(rows: [SIMD3(1, 0, 0), SIMD3(0, 0, -1), SIMD3(0, 1, 0)])

    /// Foton rotation (degrees) as an MVR rotation matrix.
    public static func mvrMatrix(_ rotation: Vec3) -> simd_double3x3 {
        swap * simd_double3x3(Spatial.orientation(rotation)) * swap.transpose
    }

    /// MVR rotation matrix → Foton rotation in degrees (yaw · pitch · roll).
    public static func fotonRotation(_ m: simd_double3x3) -> Vec3 {
        let r = swap.transpose * m * swap
        // r = Ry(yaw)·Rx(pitch)·Rz(roll); columns are r[c], so element (row, col) = r[col][row].
        func e(_ row: Int, _ col: Int) -> Double { r[col][row] }
        let pitch = asin(max(-1, min(1, -e(1, 2))))
        var yaw = atan2(e(0, 2), e(2, 2))
        var roll = atan2(e(1, 0), e(1, 1))
        if abs(cos(pitch)) < 1e-6 {
            // Facing straight forward or back (gimbal lock): yaw and roll turn the same way; keep it all in yaw.
            roll = 0
            yaw = pitch < 0 ? atan2(-e(0, 1), e(0, 0)) : atan2(e(0, 1), e(0, 0))
        }
        func deg(_ v: Double) -> Double {
            let d = v * 180 / .pi
            return abs(d) < 1e-9 ? 0 : (d * 1e6).rounded() / 1e6
        }
        return Vec3(deg(pitch), deg(yaw), deg(roll))
    }

    // MARK: Export

    public static func export(_ fixtures: [Fixture], layerName: String = "Foton") -> Data {
        var xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="no" ?>
        <GeneralSceneDescription verMajor="1" verMinor="6" provider="STROB3" providerVersion="1">
          <UserData/>
          <Scene>
            <Layers>
              <Layer name="\(escape(layerName))" uuid="\(UUID().uuidString)">
                <ChildList>

        """
        for f in fixtures {
            let m = mvrMatrix(f.rotation)
            let o = SIMD3(f.position.x, -f.position.z, f.position.y) * 1000
            func vec(_ v: SIMD3<Double>) -> String { "{\(fmt(v.x)),\(fmt(v.y)),\(fmt(v.z))}" }
            let absolute = (f.universe - 1) * 512 + f.address
            xml += """
                      <Fixture name="\(escape(f.name))" uuid="\(f.id.uuidString)">
                        <Matrix>\(vec(m.columns.0))\(vec(m.columns.1))\(vec(m.columns.2))\(vec(o))</Matrix>
                        <GDTFSpec>\(escape(specName(f.profile)))</GDTFSpec>
                        <GDTFMode>\(escape(f.mode.name))</GDTFMode>
                        <Addresses><Address break="0">\(absolute)</Address></Addresses>
                        <FixtureID>\(f.number)</FixtureID>
                        <UnitNumber>0</UnitNumber>
                        <CustomId>0</CustomId>
                      </Fixture>

            """
        }
        xml += """
                </ChildList>
              </Layer>
            </Layers>
          </Scene>
        </GeneralSceneDescription>

        """
        // Each fixture type travels inside the MVR as a GDTF named like its <GDTFSpec>.
        var files = ["GeneralSceneDescription.xml": Data(xml.utf8)]
        for profile in fixtures.map(\.profile) where files[specName(profile)] == nil {
            files[specName(profile)] = GDTFExport.gdtf(profile)
        }
        return ZipWriter.stored(files)
    }

    /// GDTF file name for a profile: "Manufacturer@Fixture.gdtf", the convention of gdtf-share.
    public static func specName(_ p: FixtureProfile) -> String {
        // ASCII only (SŌL → SOL): consoles and unzip tools mangle other characters in ZIP entry names.
        let raw = "\(p.manufacturer)@\(p.name)".applyingTransform(.toLatin, reverse: false)?
            .applyingTransform(.stripDiacritics, reverse: false) ?? "\(p.manufacturer)@\(p.name)"
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 @._()+-")
        return String(raw.map { allowed.contains($0) ? $0 : "_" }) + ".gdtf"
    }

    static func fmt(_ v: Double) -> String {
        let r = (v * 1e6).rounded() / 1e6
        return r == r.rounded() ? String(Int(r)) : String(r)
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: Import

    public struct Scene: Sendable {
        public var items: [Item]
        /// GDTF files inside the MVR, by file name.
        public var gdtf: [String: Data]
    }

    public static func load(_ data: Data) throws -> Scene {
        guard let zip = ZipArchive(data), let xml = zip.read("GeneralSceneDescription.xml") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let reader = SceneReader()
        let parser = XMLParser(data: xml)
        parser.delegate = reader
        guard parser.parse() else { throw CocoaError(.fileReadCorruptFile) }
        var gdtf: [String: Data] = [:]
        for entry in zip.entries where entry.name.lowercased().hasSuffix(".gdtf") {
            if let d = zip.read(entry.name) { gdtf[(entry.name as NSString).lastPathComponent] = d }
        }
        return Scene(items: reader.items, gdtf: gdtf)
    }

    /// "{u}{v}{w}{o}" → rotation matrix (columns u, v, w) and offset in mm.
    static func parseMatrix(_ s: String) -> (simd_double3x3, SIMD3<Double>)? {
        let groups = s.split(separator: "}").map { $0.replacingOccurrences(of: "{", with: "") }
            .map { $0.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) } }
            .filter { $0.count == 3 }
        guard groups.count == 4 else { return nil }
        let m = simd_double3x3(columns: (SIMD3(groups[0][0], groups[0][1], groups[0][2]),
                                          SIMD3(groups[1][0], groups[1][1], groups[1][2]),
                                          SIMD3(groups[2][0], groups[2][1], groups[2][2])))
        return (m, SIMD3(groups[3][0], groups[3][1], groups[3][2]))
    }

    /// "513" (absolute) or "2.1" (universe.address).
    static func parseAddress(_ s: String) -> (universe: Int, address: Int)? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.contains("."), let dot = t.firstIndex(of: "."), let u = Int(t[..<dot]), let a = Int(t[t.index(after: dot)...]) {
            return (max(u, 1), max(a, 1))
        }
        guard let absolute = Int(t), absolute > 0 else { return nil }
        return ((absolute - 1) / 512 + 1, (absolute - 1) % 512 + 1)
    }

    /// Walks the scene, composing group / truss transforms down to each fixture.
    final class SceneReader: NSObject, XMLParserDelegate {
        struct Node {
            var element: String
            var local = simd_double4x4(1)
            var world = simd_double4x4(1)
            var item: Item?
        }
        var items: [Item] = []
        private var stack: [Node] = []
        private var text = ""
        private let containers: Set<String> = ["Layer", "Group", "GroupObject", "Truss", "SceneObject", "Support",
                                               "VideoScreen", "Projector", "Fixture"]

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes a: [String: String] = [:]) {
            text = ""
            guard containers.contains(element) else { return }
            var node = Node(element: element)
            node.world = stack.last?.world ?? simd_double4x4(1)
            if element == "Fixture" {
                node.item = Item(uuid: a["uuid"].flatMap(UUID.init(uuidString:)) ?? UUID(), name: a["name"] ?? "Fixture",
                                 number: 0, gdtfSpec: "", gdtfMode: "", universe: 1, address: 1, position: .zero, rotation: .zero)
            }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            defer { text = "" }
            guard !stack.isEmpty else { return }
            switch element {
            case "Matrix":
                guard let (m, o) = MVR.parseMatrix(value) else { return }
                var local = simd_double4x4(1)
                local.columns.0 = SIMD4(m.columns.0, 0)
                local.columns.1 = SIMD4(m.columns.1, 0)
                local.columns.2 = SIMD4(m.columns.2, 0)
                local.columns.3 = SIMD4(o, 1)
                let parent = stack.count > 1 ? stack[stack.count - 2].world : simd_double4x4(1)
                stack[stack.count - 1].local = local
                stack[stack.count - 1].world = parent * local
            case "GDTFSpec": stack[stack.count - 1].item?.gdtfSpec = value
            case "GDTFMode": stack[stack.count - 1].item?.gdtfMode = value
            case "FixtureID": stack[stack.count - 1].item?.number = Int(value) ?? 0
            case "Address":
                if let a = MVR.parseAddress(value), stack[stack.count - 1].item != nil {
                    stack[stack.count - 1].item?.universe = a.universe
                    stack[stack.count - 1].item?.address = a.address
                }
            default:
                guard containers.contains(element), let node = stack.popLast() else { return }
                guard element == "Fixture", var item = node.item else { return }
                let w = node.world
                let rotation = simd_double3x3(columns: (SIMD3(w.columns.0.x, w.columns.0.y, w.columns.0.z),
                                                        SIMD3(w.columns.1.x, w.columns.1.y, w.columns.1.z),
                                                        SIMD3(w.columns.2.x, w.columns.2.y, w.columns.2.z)))
                let o = SIMD3(w.columns.3.x, w.columns.3.y, w.columns.3.z) / 1000
                item.position = Vec3(o.x, o.z, -o.y)
                item.rotation = MVR.fotonRotation(rotation)
                items.append(item)
            }
        }
    }
}

/// Writes a ZIP with stored (uncompressed) entries.
public enum ZipWriter {
    public static func stored(_ files: [String: Data]) -> Data {
        var out = [UInt8](), central = [UInt8]()
        func u16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
        func u32(_ v: Int) -> [UInt8] { u16(v & 0xFFFF) + u16(v >> 16 & 0xFFFF) }
        for (name, data) in files.sorted(by: { $0.key < $1.key }) {
            let n = Array(name.utf8), body = [UInt8](data), crc = Int(crc32(body))
            let offset = out.count
            out += u32(0x0403_4B50) + u16(20) + u16(0x0800) + u16(0) + u16(0) + u16(0x21)
                + u32(crc) + u32(body.count) + u32(body.count) + u16(n.count) + u16(0) + n + body
            central += u32(0x0201_4B50) + u16(20) + u16(20) + u16(0x0800) + u16(0) + u16(0) + u16(0x21)
                + u32(crc) + u32(body.count) + u32(body.count) + u16(n.count) + u16(0) + u16(0) + u16(0) + u16(0)
                + u32(0) + u32(offset) + n
        }
        let centralOffset = out.count
        out += central
        out += u32(0x0605_4B50) + u16(0) + u16(0) + u16(files.count) + u16(files.count)
            + u32(central.count) + u32(centralOffset) + u16(0)
        return Data(out)
    }

    static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in bytes { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}
