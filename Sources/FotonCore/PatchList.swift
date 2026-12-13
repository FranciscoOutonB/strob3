import Foundation

/// The show's patch as a list for the crew: one row per fixture (number, name, type, mode, channels,
/// universe.address, groups, position), as CSV or as a printable HTML page, plus a check of what would
/// go wrong on site (overlapping addresses, unpatched fixtures, universes no node receives…).
public enum PatchList {
    public struct Row: Hashable, Sendable {
        public var number: Int
        public var name: String
        public var manufacturer: String
        public var type: String
        public var mode: String
        public var channels: Int
        /// 0 when unpatched.
        public var universe: Int
        public var address: Int
        /// Multipatch addresses, "U.AAA".
        public var extraPatches: [String]
        public var groups: [String]
        public var position: Vec3
        /// Number of the fixture this one copies, if linked.
        public var linkedTo: Int?

        public var isPatched: Bool { universe >= 1 && address >= 1 }
        public var lastAddress: Int { address + channels - 1 }
        /// "2.101", or "—" when unpatched.
        public var patch: String { isPatched ? "\(universe).\(String(format: "%03d", address))" : "—" }
        public var range: String { isPatched ? "\(address)–\(lastAddress)" : "—" }
    }

    public enum IssueKind: String, Sendable {
        case overlap, unpatched, pastUniverseEnd, duplicateNumber, noNode
    }

    public struct Issue: Hashable, Sendable {
        public var kind: IssueKind
        public var message: String
    }

    /// What one universe carries and where it goes.
    public struct UniverseInfo: Hashable, Sendable {
        public var universe: Int
        public var fixtures: Int
        public var channelsUsed: Int
        /// Art-Net universe on the wire (0-based, with the show's offset) or the sACN universe.
        public var wireUniverse: Int
        /// Node IP, broadcast/multicast, or USB.
        public var destination: String
        /// A node is known to receive it (explicit route, USB, or listed in `nodes`).
        public var hasNode: Bool
    }

    // MARK: - Data

    public static func rows(_ show: Show) -> [Row] {
        let numbers = Dictionary(show.fixtures.map { ($0.id, $0.number) }, uniquingKeysWith: { a, _ in a })
        var groupsOf: [UUID: [String]] = [:]
        for g in show.groups { for id in g.fixtureIDs { groupsOf[id, default: []].append(g.name) } }
        return show.fixtures.map { f in
            Row(number: f.number, name: f.name, manufacturer: f.profile.manufacturer, type: f.profile.name,
                mode: f.mode.name, channels: f.footprint,
                universe: f.isPatched ? f.universe : 0, address: f.isPatched ? f.address : 0,
                extraPatches: f.extraPatches.map { "\($0.universe).\(String(format: "%03d", $0.address))" },
                groups: groupsOf[f.id] ?? [], position: f.position,
                linkedTo: f.linkedTo.flatMap { numbers[$0] })
        }
        .sorted { ($0.number, $0.name) < ($1.number, $1.name) }
    }

    /// Universes in use. `nodes` are the universes the rig's nodes receive (from the user); without it,
    /// only explicit routes and the USB interface count as a node, and that check is skipped when the show
    /// has no routes at all (everything to one host).
    public static func universes(_ show: Show, nodes: Set<Int>? = nil) -> [UniverseInfo] {
        var fixtures: [Int: Int] = [:]
        var channels: [Int: Set<Int>] = [:]
        for f in show.fixtures {
            for p in patches(of: f) {
                fixtures[p.universe, default: 0] += 1
                channels[p.universe, default: []].formUnion(p.address...min(p.address + f.footprint - 1, 512))
            }
        }
        let o = show.output
        return fixtures.keys.sorted().map { u in
            let routed = o.routes.first { $0.universe == u && !$0.host.isEmpty }?.host
            let usb = o.usbEnabled && o.usbUniverse == u
            let destination: String
            if usb {
                destination = "USB DMX"
            } else if let routed {
                destination = routed
            } else if o.proto == .sACN && o.host.isEmpty {
                destination = "multicast \(DMXPacket.sacnMulticastAddress(universe: u))"
            } else {
                destination = o.host.hasSuffix(".255") ? "\(o.host) (broadcast)" : o.host
            }
            let hasNode = nodes.map { $0.contains(u) } ?? (usb || routed != nil || o.routes.isEmpty)
            let wire = o.proto == .artNet ? max(0, u - 1 + o.artNetOffset) : u
            return UniverseInfo(universe: u, fixtures: fixtures[u] ?? 0, channelsUsed: channels[u]?.count ?? 0,
                                wireUniverse: wire, destination: destination, hasNode: hasNode)
        }
    }

    /// Everything that would fail on site.
    public static func issues(_ show: Show, nodes: Set<Int>? = nil) -> [Issue] {
        var result: [Issue] = []
        let label = { (f: Fixture) in "\(f.number) «\(f.name)»" }

        for n in show.duplicateFixtureNumbers.sorted() {
            let names = show.fixtures.filter { $0.number == n }.map { "«\($0.name)»" }.joined(separator: ", ")
            result.append(Issue(kind: .duplicateNumber, message: "El número \(n) se repite: \(names)"))
        }
        for f in show.fixtures.sorted(by: { $0.number < $1.number }) where !f.isPatched {
            result.append(Issue(kind: .unpatched, message: "\(label(f)) no tiene patch (no sale por DMX)"))
        }
        // Every patch, multipatch included.
        let spans = show.fixtures.flatMap { f in patches(of: f).map { (f, $0) } }
        for (f, p) in spans where p.address + f.footprint - 1 > 512 {
            result.append(Issue(kind: .pastUniverseEnd,
                                message: "\(label(f)) en \(p.universe).\(p.address) ocupa \(f.footprint) canales y se pasa del 512"))
        }
        for i in spans.indices {
            for j in spans.indices where j > i {
                let (a, pa) = spans[i], (b, pb) = spans[j]
                guard pa.universe == pb.universe, a.id != b.id || pa != pb else { continue }
                let aEnd = pa.address + a.footprint - 1, bEnd = pb.address + b.footprint - 1
                guard pa.address <= bEnd && pb.address <= aEnd else { continue }
                let from = max(pa.address, pb.address), to = min(aEnd, bEnd)
                result.append(Issue(kind: .overlap,
                                    message: "Choque en universo \(pa.universe), canales \(from)–\(to): \(label(a)) (\(pa.address)–\(aEnd)) y \(label(b)) (\(pb.address)–\(bEnd))"))
            }
        }
        for u in universes(show, nodes: nodes) where !u.hasNode {
            result.append(Issue(kind: .noNode,
                                message: "Ningún nodo recibe el universo \(u.universe) (\(u.fixtures) luminaria(s)); sale a \(u.destination)"))
        }
        return result
    }

    private static func patches(of f: Fixture) -> [PatchAddress] {
        guard f.isPatched else { return [] }
        return [PatchAddress(universe: f.universe, address: f.address)]
            + f.extraPatches.filter { $0.universe >= 1 && $0.address >= 1 }
    }

    // MARK: - CSV

    public static func csv(_ show: Show) -> String {
        let header = ["Número", "Nombre", "Fabricante", "Tipo", "Modo", "Canales", "Universo", "Dirección",
                      "Patch", "Rango", "Multipatch", "Grupos", "X (m)", "Altura (m)", "Z (m)", "Enlazada a"]
        var lines = [header.map(field).joined(separator: ",")]
        for r in rows(show) {
            let cells: [String] = [
                "\(r.number)", r.name, r.manufacturer, r.type, r.mode, "\(r.channels)",
                r.isPatched ? "\(r.universe)" : "", r.isPatched ? "\(r.address)" : "",
                r.isPatched ? r.patch : "sin patch", r.isPatched ? r.range : "",
                r.extraPatches.joined(separator: " "), r.groups.joined(separator: " / "),
                meters(r.position.x), meters(r.position.y), meters(r.position.z),
                r.linkedTo.map(String.init) ?? "",
            ]
            lines.append(cells.map(field).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    private static func field(_ s: String) -> String {
        guard s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return s }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func meters(_ v: Double) -> String { String(format: "%.2f", v) }

    // MARK: - HTML

    /// A printable page: issues first, then universes (with their node), then the list by universe.
    public static func html(_ show: Show, title: String, nodes: Set<Int>? = nil, notes: [String] = [], date: Date = Date()) -> String {
        let all = rows(show)
        let problems = issues(show, nodes: nodes)
        let unis = universes(show, nodes: nodes)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "es_MX")
        formatter.dateFormat = "d 'de' MMMM yyyy, HH:mm"
        let proto = show.output.proto.rawValue

        var h = """
        <!DOCTYPE html>
        <html lang="es"><head><meta charset="utf-8">
        <title>Patch list · \(esc(title))</title>
        <style>
        body{font:12px -apple-system,Helvetica,Arial,sans-serif;color:#111;margin:24px}
        h1{font-size:20px;margin:0}h2{font-size:14px;margin:18px 0 6px}
        .meta{color:#555;margin:4px 0 12px}
        table{border-collapse:collapse;width:100%;margin-bottom:8px}
        th,td{border-bottom:1px solid #ddd;padding:3px 6px;text-align:left;vertical-align:top}
        th{background:#f2f2f2;font-weight:600}
        td.n,th.n{text-align:right;font-variant-numeric:tabular-nums}
        td.p{font-weight:700;font-variant-numeric:tabular-nums;white-space:nowrap}
        tr.u th{background:#222;color:#fff;font-size:13px}
        .ok{color:#196c2e}.bad{color:#b00020}
        ul.issues{margin:0;padding-left:18px}ul.issues li{color:#b00020;margin:2px 0}
        @media print{body{margin:10mm}tr{page-break-inside:avoid}.u{page-break-after:avoid}}
        </style></head><body>
        <h1>Patch list · \(esc(title))</h1>
        <div class="meta">\(all.count) luminarias · \(unis.count) universo(s) · \(esc(proto)) · \(esc(formatter.string(from: date)))</div>
        """

        if !notes.isEmpty {
            h += "<h2>Notas</h2><ul>" + notes.map { "<li>\(esc($0))</li>" }.joined() + "</ul>"
        }
        h += "<h2>Revisión</h2>"
        if problems.isEmpty {
            h += "<p class=\"ok\">Sin choques de direcciones, sin luminarias sin patch y todos los universos con nodo.</p>"
        } else {
            h += "<ul class=\"issues\">" + problems.map { "<li>\(esc($0.message))</li>" }.joined() + "</ul>"
        }

        h += "<h2>Universos</h2><table><tr><th class=\"n\">Universo</th><th class=\"n\">\(show.output.proto == .artNet ? "Art-Net" : "sACN")</th><th>Destino</th><th class=\"n\">Luminarias</th><th class=\"n\">Canales usados</th><th>Nodo</th></tr>"
        for u in unis {
            h += "<tr><td class=\"n\">\(u.universe)</td><td class=\"n\">\(u.wireUniverse)</td><td>\(esc(u.destination))</td><td class=\"n\">\(u.fixtures)</td><td class=\"n\">\(u.channelsUsed) / 512</td><td class=\"\(u.hasNode ? "ok" : "bad")\">\(u.hasNode ? "sí" : "falta")</td></tr>"
        }
        h += "</table>"

        h += "<h2>Luminarias</h2><table><tr><th class=\"n\">#</th><th>Nombre</th><th>Tipo</th><th>Modo</th><th class=\"n\">Can.</th><th>Patch</th><th>Rango</th><th>Grupos</th><th>Posición (x, altura, z)</th></tr>"
        let byUniverse = Dictionary(grouping: all, by: \.universe)
        for u in byUniverse.keys.sorted(by: { ($0 == 0 ? Int.max : $0) < ($1 == 0 ? Int.max : $1) }) {
            let list = (byUniverse[u] ?? []).sorted { ($0.address, $0.number) < ($1.address, $1.number) }
            h += "<tr class=\"u\"><th colspan=\"9\">\(u == 0 ? "Sin patch" : "Universo \(u)")</th></tr>"
            for r in list {
                var patch = esc(r.patch)
                if !r.extraPatches.isEmpty { patch += "<br><small>+ \(esc(r.extraPatches.joined(separator: ", ")))</small>" }
                var name = esc(r.name)
                if let l = r.linkedTo { name += "<br><small>enlazada a \(l)</small>" }
                h += "<tr><td class=\"n\">\(r.number)</td><td>\(name)</td><td>\(esc(r.manufacturer)) \(esc(r.type))</td><td>\(esc(r.mode))</td><td class=\"n\">\(r.channels)</td><td class=\"p\">\(patch)</td><td>\(esc(r.range))</td><td>\(esc(r.groups.joined(separator: ", ")))</td><td>\(meters(r.position.x)), \(meters(r.position.y)), \(meters(r.position.z))</td></tr>"
            }
        }
        h += "</table></body></html>\n"
        return h
    }

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Writes `<base>-patch.csv` and `<base>-patch.html` into `folder`. Returns both URLs.
    @discardableResult
    public static func write(_ show: Show, title: String, to folder: URL, nodes: Set<Int>? = nil, notes: [String] = []) throws -> (csv: URL, html: URL) {
        let base = title.replacingOccurrences(of: "/", with: "-")
        let csvURL = folder.appendingPathComponent("\(base) - patch list.csv")
        let htmlURL = folder.appendingPathComponent("\(base) - patch list.html")
        // BOM so Excel opens the accents right.
        try Data("\u{FEFF}\(csv(show))".utf8).write(to: csvURL, options: .atomic)
        try Data(html(show, title: title, nodes: nodes, notes: notes).utf8).write(to: htmlURL, options: .atomic)
        return (csvURL, htmlURL)
    }
}
