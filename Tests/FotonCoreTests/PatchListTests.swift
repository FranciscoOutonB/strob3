import Foundation
import Testing
@testable import FotonCore

/// The printable patch list and its on-site check.
@Suite struct PatchListTests {
    private func profile(_ name: String, channels: Int) -> FixtureProfile {
        FixtureProfile(manufacturer: "Test", name: name, modes: [
            FixtureMode(name: "\(channels)ch", channels: (1...channels).map { ChannelDefinition(name: "Ch \($0)", kind: .generic) }),
        ])
    }

    private func show() -> Show {
        var s = Show()
        let beam = profile("Beam, \"24\"", channels: 24)
        let par = profile("Par", channels: 12)
        var a = Fixture(name: "Beam 1", profile: beam, universe: 2, address: 120)
        a.number = 1
        var b = Fixture(name: "Beam 2", profile: beam, universe: 2, address: 144)
        b.number = 2
        var c = Fixture(name: "Par 1", profile: par, universe: 1, address: 1)
        c.number = 3
        c.extraPatches = [PatchAddress(universe: 1, address: 13)]
        s.fixtures = [b, a, c]
        s.groups = [FixtureGroup(name: "Beams", fixtureIDs: [a.id, b.id])]
        return s
    }

    @Test func rowsAreSortedWithPatchAndGroups() {
        let rows = PatchList.rows(show())
        #expect(rows.map(\.number) == [1, 2, 3])
        #expect(rows[0].patch == "2.120" && rows[0].range == "120–143" && rows[0].groups == ["Beams"])
        #expect(rows[2].extraPatches == ["1.013"])
    }

    @Test func cleanPatchHasNoIssues() {
        #expect(PatchList.issues(show()).isEmpty)
    }

    @Test func findsOverlapsUnpatchedDuplicatesAndOverflow() {
        var s = show()
        s.fixtures[0].address = 130 // Beam 2 now on top of Beam 1 (120–143)
        var lost = Fixture(name: "Suelta", profile: profile("Par", channels: 12), universe: 0, address: 0)
        lost.number = 3 // also a repeated number
        var last = Fixture(name: "Final", profile: profile("Par", channels: 12), universe: 1, address: 505)
        last.number = 9
        s.fixtures += [lost, last]
        let kinds = PatchList.issues(s).map(\.kind)
        #expect(kinds.contains(.overlap))
        #expect(kinds.contains(.unpatched))
        #expect(kinds.contains(.duplicateNumber))
        #expect(kinds.contains(.pastUniverseEnd))
        let overlap = PatchList.issues(s).first { $0.kind == .overlap }?.message ?? ""
        #expect(overlap.contains("canales 130–143"))
    }

    @Test func multipatchOverlapsCount() {
        var s = show()
        s.fixtures[2].extraPatches = [PatchAddress(universe: 2, address: 150)] // lands on Beam 2
        #expect(PatchList.issues(s).contains { $0.kind == .overlap })
    }

    @Test func universesWithoutANode() {
        var s = show()
        // No routes: everything goes to one host, nothing to check unless the nodes are given.
        #expect(!PatchList.issues(s).contains { $0.kind == .noNode })
        #expect(PatchList.issues(s, nodes: [1]).filter { $0.kind == .noNode }.count == 1)
        s.output.routes = [UniverseRoute(universe: 1, host: "2.0.0.10")]
        let unis = PatchList.universes(s)
        #expect(unis.map(\.universe) == [1, 2])
        #expect(unis[0].destination == "2.0.0.10" && unis[0].hasNode && unis[0].wireUniverse == 0)
        #expect(!unis[1].hasNode && unis[1].channelsUsed == 48)
    }

    @Test func csvQuotesAndHtmlEscapes() throws {
        let s = show()
        let csv = PatchList.csv(s)
        let lines = csv.components(separatedBy: "\r\n")
        #expect(lines[0].hasPrefix("Número,Nombre,Fabricante,Tipo"))
        #expect(lines[1].contains("\"Beam, \"\"24\"\"\""))
        #expect(lines[1].contains(",2.120,120–143,"))
        let html = PatchList.html(s, title: "CCE <Nueva Red>", notes: ["Universo 1: 1–191 reservado"])
        #expect(html.contains("<li>Universo 1: 1–191 reservado</li>"))
        #expect(html.contains("CCE &lt;Nueva Red&gt;"))
        #expect(html.contains("Universo 2") && html.contains("Sin choques"))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("foton-patchlist-test")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let urls = try PatchList.write(s, title: "Show", to: folder)
        #expect(FileManager.default.fileExists(atPath: urls.csv.path) && FileManager.default.fileExists(atPath: urls.html.path))
        try? FileManager.default.removeItem(at: folder)
    }
}
