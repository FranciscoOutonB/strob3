import Foundation
import Testing
import simd
@testable import FotonCore

@Suite struct LEDStripTests {
    /// An L: 3 m along X, then 1 m towards the audience, at 2 m high.
    let corner = [Vec3(0, 2, 0), Vec3(3, 2, 0), Vec3(3, 2, 1)]

    @Test func profileHasOneCellPerPixelInWireOrder() {
        let p = LEDStrip.profile(type: .grbw, pixels: 3)
        let mode = p.modes[0]
        #expect(mode.channels.count == 12)
        #expect(mode.cellCount == 3)
        #expect(mode.channels.prefix(4).map(\.kind) == [.green, .red, .blue, .white])
        #expect(mode.cells == [1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3])
    }

    @Test func pixelsSpreadEvenlyAlongTheLine() {
        let points = LEDStrip.pixelPoints(corner, count: 4) // 1 m pitch over 4 m
        #expect(points.map(\.x) == [0.5, 1.5, 2.5, 3])
        #expect(abs(points[3].z - 0.5) < 1e-9)
        #expect(points.allSatisfy { $0.y == 2 })
        #expect(LEDStrip.length(LEDStrip.resized(corner, to: 8)) == 8)
    }

    @Test func longStripSplitsIntoUniverseRuns() {
        // 400 RGB pixels from 1.500: 4 px fill universe 1 (500…511), then 170 + 170 + 56.
        let spec = LEDStripSpec(name: "Tira 1", points: corner, pixels: 400, type: .rgb, universe: 1, address: 500)
        let runs = spec.runs
        #expect(runs.map(\.count) == [4, 170, 170, 56])
        #expect(runs.map(\.universe) == [1, 2, 3, 4])
        #expect(runs.map(\.address) == [500, 1, 1, 1])
        #expect(runs.map(\.count).reduce(0, +) == 400)

        let fixtures = LEDStrip.make(spec, firstNumber: 10)
        #expect(fixtures.map(\.name) == ["Tira 1.1", "Tira 1.2", "Tira 1.3", "Tira 1.4"])
        #expect(fixtures.map(\.number) == [10, 11, 12, 13])
        #expect(fixtures.allSatisfy { $0.lastAddress <= 512 && $0.isStrip })
        // The pieces keep the real pixel spots: every pixel of every run, in world space, is where the whole
        // line would put it.
        let expected = LEDStrip.pixelPoints(corner, count: 400)
        let actual = fixtures.flatMap { f in
            f.cellLocalPoints(barLength: 0.9).map { f.position.simd + Spatial.orientation(f.rotation).act($0) }
        }
        #expect(actual.count == 400)
        #expect(zip(actual, expected).allSatisfy { simd_distance($0, $1.simd) < 1e-9 })
    }

    @Test func addressTooHighStartsOnNextUniverse() {
        let spec = LEDStripSpec(name: "T", points: corner, pixels: 10, type: .rgbw, universe: 3, address: 510)
        #expect(spec.runs.map(\.universe) == [4])
        #expect(spec.runs.map(\.address) == [1])
        let unpatched = LEDStripSpec(name: "T", points: corner, pixels: 300, type: .rgb, universe: 0, address: 0)
        let fixtures = LEDStrip.make(unpatched, firstNumber: 1)
        #expect(fixtures.count == 2)
        #expect(fixtures.allSatisfy { !$0.isPatched })
    }

    @Test func dmxOutputFollowsPixelsAndChannelOrder() {
        let spec = LEDStripSpec(name: "T", points: corner, pixels: 3, type: .grb, universe: 1, address: 10)
        var f = LEDStrip.make(spec, firstNumber: 1)[0]
        f.state[.red] = 1 // whole strip red (fixtures start white)…
        f.state[.green] = 0
        f.state[.blue] = 0
        var two = CellValues()
        two.values[.blue] = 1
        two.values[.red] = 0
        f.state.cells[2] = two // …pixel 2 blue
        var three = CellValues()
        three.values[.intensity] = 0.5
        f.state.cells[3] = three // pixel 3 at half
        let frame = DMXRenderer.render([f])[1]!
        #expect(Array(frame[9..<18]) == [0, 255, 0, 0, 0, 255, 0, 128, 0])
        #expect(DMXRenderer.render([f], grandMaster: 0)[1]![10] == 0)
    }

    @Test func pixelPatternUsesTheDrawnShape() {
        let spec = LEDStripSpec(name: "T", points: [Vec3(0, 0, 0), Vec3(10, 0, 0)], pixels: 5, type: .rgb, universe: 1, address: 1)
        let f = LEDStrip.make(spec, firstNumber: 1)[0]
        let effect = PixelEffect(name: "Barrido", fixtureIDs: [f.id], pattern: .wipe)
        var e = effect
        e.view = .top
        let pixels = e.pixels([f])
        #expect(pixels.count == 5)
        #expect(pixels.map(\.cell) == [1, 2, 3, 4, 5])
        // 10 m line, pixels at 1, 3, 5, 7, 9 m → u spaced evenly across the whole map.
        let us = pixels.map(\.u)
        #expect(us.first! < 0.01 && us.last! > 0.99)
        #expect(abs((us[1] - us[0]) - 0.25) < 1e-9)
    }

    @Test func stripSurvivesShowFileRoundTrip() throws {
        var show = Show()
        let spec = LEDStripSpec(name: "Tira 1", points: corner, pixels: 200, type: .rgbcw, universe: 2, address: 1)
        var fixtures = LEDStrip.make(spec, firstNumber: 1)
        fixtures[0].rotation = Vec3(0, 30, 0)
        show.fixtures = fixtures
        let decoded = try ShowFile.decode(ShowFile.encode(show))
        #expect(decoded.fixtures == show.fixtures)
        #expect(decoded.fixtures.map(\.stripPath) == fixtures.map(\.stripPath))
        #expect(decoded.fixtures[0].mode.cellCount == 102)
        // Older fixtures don't write the key at all.
        var plain = Show()
        plain.fixtures = [Fixture(name: "Par", profile: BuiltInLibrary.rgbPar)]
        let json = String(decoding: try ShowFile.encode(plain), as: UTF8.self)
        #expect(!json.contains("stripPath"))
        #expect(try ShowFile.decode(ShowFile.encode(plain)).fixtures[0].stripPath == nil)
    }
}
