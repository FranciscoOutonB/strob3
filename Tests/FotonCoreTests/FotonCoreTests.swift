import Foundation
import Testing
import simd
@testable import FotonCore

@Suite struct RendererTests {
    @Test func movingHeadCenterAndSixteenBit() {
        var f = Fixture(name: "Spot", profile: BuiltInLibrary.movingSpot, address: 10)
        f.state[.intensity] = 1
        let frame = DMXRenderer.render([f])[1]!
        // Pan/tilt centered → 0x80 0x00 coarse/fine (≈ half of 16-bit range)
        #expect(frame[9] == 0x80)
        #expect(frame[11] == 0x80)
        #expect(frame[14] == 255) // dimmer
        #expect(frame[15] == 255) // shutter default open
    }

    @Test func virtualDimmerScalesRGB() {
        var f = Fixture(name: "Par", profile: BuiltInLibrary.rgbPar)
        f.state[.intensity] = 0.5
        f.state[.red] = 1
        f.state[.green] = 0
        let frame = DMXRenderer.render([f])[1]!
        #expect(frame[0] == 127 || frame[0] == 128)
        #expect(frame[1] == 0)
    }

    @Test func blackoutZerosIntensity() {
        var f = Fixture(name: "Dim", profile: BuiltInLibrary.dimmer)
        f.state[.intensity] = 1
        #expect(DMXRenderer.render([f], blackout: true)[1]![0] == 0)
    }
}

@Suite struct SpatialTests {
    @Test func aimStraightDown() {
        var f = Fixture(name: "Spot", profile: BuiltInLibrary.movingSpot, position: Vec3(0, 5, 0))
        f.state.pan = 30
        let aim = Spatial.aim(f, at: Vec3(0, 0, 0))!
        #expect(abs(aim.tilt) < 1e-6)
        #expect(aim.pan == 30) // keeps current pan when pointing straight down
    }

    @Test func aimRoundTrip() {
        let f = Fixture(name: "Spot", profile: BuiltInLibrary.movingSpot, position: Vec3(1, 6, -2), rotation: Vec3(0, 35, 0))
        for target in [Vec3(3, 0, 2), Vec3(-4, 1, 0), Vec3(1, 0, -5), Vec3(0, 3, 4)] {
            var aimed = f
            let aim = Spatial.aim(f, at: target)!
            aimed.state.pan = aim.pan
            aimed.state.tilt = aim.tilt
            let dir = Spatial.beamDirection(of: aimed)
            let expected = simd_normalize(target.simd - f.position.simd)
            #expect(simd_distance(dir, expected) < 1e-9)
            #expect(abs(aim.pan) <= 270 && abs(aim.tilt) <= 135)
        }
    }

    @Test func floorStandingFixtureAimsUp() {
        let f = Fixture(name: "Spot", profile: BuiltInLibrary.movingSpot, position: Vec3(0, 0, 0), rotation: Vec3(0, 0, 180))
        let aim = Spatial.aim(f, at: Vec3(0, 8, 0))!
        #expect(abs(aim.tilt) < 1e-6)
    }
}

@Suite struct PacketTests {
    @Test func artDmxHeader() {
        let p = DMXPacket.artDmx(universe: 0x0123, sequence: 7, data: [UInt8](repeating: 1, count: 512))
        #expect(Array(p[0..<8]) == Array("Art-Net".utf8) + [0])
        #expect(p[8] == 0x00 && p[9] == 0x50)
        #expect(p[14] == 0x23 && p[15] == 0x01)
        #expect(p[16] == 0x02 && p[17] == 0x00)
        #expect(p.count == 18 + 512)
    }

    @Test func sacnLayout() {
        let p = DMXPacket.sacn(universe: 3, sequence: 1, priority: 100, cid: [UInt8](repeating: 9, count: 16),
                               sourceName: "Foton", data: [UInt8](repeating: 5, count: 512))
        #expect(p.count == 638)
        #expect(p[113] == 0 && p[114] == 3) // universe
        #expect(p[125] == 0)                // start code
        #expect(p[126] == 5)
        #expect(DMXPacket.sacnMulticastAddress(universe: 300) == "239.255.1.44")
    }
}

@Suite struct LibraryTests {
    static let oflJSON = """
    {
      "name": "Test Beam",
      "physical": { "focus": { "panMax": 540, "tiltMax": 270 }, "lens": { "degreesMinMax": [4, 4] } },
      "wheels": { "Gobo Wheel": { "slots": [ { "type": "Open" }, { "type": "Gobo", "name": "Dots" } ] } },
      "availableChannels": {
        "Pan": { "fineChannelAliases": ["Pan fine"], "capability": { "type": "Pan", "angleStart": "0deg", "angleEnd": "540deg" } },
        "Tilt": { "capability": { "type": "Tilt", "angleStart": "0deg", "angleEnd": "270deg" } },
        "Dimmer": { "capability": { "type": "Intensity" } },
        "Shutter": { "capabilities": [
          { "dmxRange": [0, 9], "type": "ShutterStrobe", "shutterEffect": "Closed" },
          { "dmxRange": [10, 255], "type": "ShutterStrobe", "shutterEffect": "Open" } ] },
        "Gobo Wheel": { "capabilities": [
          { "dmxRange": [0, 127], "type": "WheelSlot", "slotNumber": 1 },
          { "dmxRange": [128, 255], "type": "WheelSlot", "slotNumber": 2 } ] },
        "Red": { "capability": { "type": "ColorIntensity", "color": "Red" } }
      },
      "modes": [
        { "name": "Basic", "channels": ["Pan", "Pan fine", "Tilt", "Dimmer", "Shutter", "Gobo Wheel", null, "Red"] },
        { "name": "Matrix", "channels": ["Dimmer", { "insert": "matrixChannels" }] }
      ]
    }
    """

    @Test func parsesOFL() throws {
        let p = try OFLImporter.parse(data: Data(Self.oflJSON.utf8), manufacturerHint: "Acme")
        #expect(p.manufacturer == "Acme")
        #expect(p.panRange == 540 && p.tiltRange == 270)
        #expect(p.modes.count == 1) // matrix mode skipped
        let ch = p.modes[0].channels
        #expect(ch.map(\.kind) == [.pan, .pan, .tilt, .intensity, .shutter, .gobo, .generic, .red])
        #expect(ch[1].fineLevel == 1)
        #expect(ch[4].defaultValue == 10)
        #expect(ch[5].ranges.map(\.label) == ["Open", "Dots"])
    }

    @Test func nextFreeAddress() {
        var show = Show()
        show.fixtures = [Fixture(name: "A", profile: BuiltInLibrary.movingSpot, address: 1)]
        #expect(show.nextFreeAddress(universe: 1, footprint: 3) == 17)
        #expect(show.nextFreeAddress(universe: 2, footprint: 3) == 1)
        show.fixtures.append(Fixture(name: "B", profile: BuiltInLibrary.rgbPar, address: 16))
        #expect(show.addressConflicts().count == 2)
    }

    @Test func showRoundTrip() throws {
        var show = Show()
        show.fixtures = [Fixture(name: "A", profile: BuiltInLibrary.movingWash)]
        show.fixtures[0].state[.red] = 0.25
        let data = try JSONEncoder().encode(show)
        let back = try JSONDecoder().decode(Show.self, from: data)
        #expect(back.fixtures[0].state[.red] == 0.25)
    }
}

@Suite struct CueTests {
    @Test func stateInterpolation() {
        var a = FixtureState(), b = FixtureState()
        a[.intensity] = 0; b[.intensity] = 1
        a.pan = -90; b.pan = 90
        b.raw["Gobo"] = 32
        let mid = a.interpolated(to: b, 0.5)
        #expect(mid[.intensity] == 0.5)
        #expect(mid.pan == 0)
        #expect(mid.raw["Gobo"] == 32)          // raw snaps at fade start
        #expect(a.interpolated(to: b, 0).raw["Gobo"] == nil)
    }

    @Test func spatialFade() {
        let a = SpatialSnapshot(center: Vec3(0, 0, 0), effect: .none, radius: 1, speed: 0.1)
        let b = SpatialSnapshot(center: Vec3(4, 2, 0), effect: .circle, radius: 3, speed: 0.3)
        let mid = a.interpolated(to: b, 0.5)
        #expect(mid.center == Vec3(2, 1, 0))
        #expect(mid.effect == .circle && mid.radius == 2)
    }

    @Test func oldShowFilesStillDecode() throws {
        let json = #"{"fixtures": [], "stageWidth": 20}"#
        let show = try JSONDecoder().decode(Show.self, from: Data(json.utf8))
        #expect(show.stageWidth == 20 && show.cueLists.count == 1 && show.cueLists[0].cues.isEmpty)
    }
}

@Suite struct ProgrammerTests {
    @Test func programmerOverridesOnlyTouchedValues() {
        var base = Fixture(name: "W", profile: BuiltInLibrary.movingWash)
        base.state[.intensity] = 0.4
        base.state[.red] = 1
        var programmer = Programmer()
        programmer[base.id].values[.intensity] = 1
        let out = programmer.applied(to: base)
        #expect(out.state[.intensity] == 1)
        #expect(out.state[.red] == 1)
        programmer.clear()
        #expect(programmer.isEmpty && programmer.applied(to: base).state[.intensity] == 0.4)
    }

    @Test func emptyEntriesAreDropped() {
        var programmer = Programmer()
        let id = UUID()
        programmer[id].pan = 10
        programmer[id].pan = nil
        #expect(programmer.isEmpty)
    }

    @Test func programmerFollowOverridesPlayback() {
        var base = Fixture(name: "S", profile: BuiltInLibrary.movingSpot, position: Vec3(0, 5, 0))
        base.follow = .none
        var programmer = Programmer()
        programmer[base.id].follow = .marker(Marker.mainID)
        let out = Composer.compose(base: [base], programmer: programmer, phasers: [], markers: [Marker.mainID: Vec3(3, 0, 0)], time: 0)[0]
        let dir = Spatial.beamDirection(of: out)
        #expect(simd_distance(dir, simd_normalize(SIMD3(3, -5, 0))) < 1e-9)
    }
}

@Suite struct PhaserTests {
    @Test func spreadDistributesPhase() {
        let p = Phaser(name: "P", fixtureIDs: [], attribute: .dimmer, spread: 360)
        #expect(p.phaseOffset(index: 0, count: 4) == 0)
        #expect(p.phaseOffset(index: 2, count: 4) == 0.5)
        var together = p
        together.spread = 0
        #expect(together.phaseOffset(index: 3, count: 4) == 0)
    }

    @Test func wingsMirror() {
        let p = Phaser(name: "P", fixtureIDs: [], attribute: .dimmer, spread: 360, wings: 2)
        // 4 fixtures, 2 wings: 0 1 | 1 0
        #expect(p.phaseOffset(index: 0, count: 4) == p.phaseOffset(index: 3, count: 4))
        #expect(p.phaseOffset(index: 1, count: 4) == p.phaseOffset(index: 2, count: 4))
    }

    @Test func waveForms() {
        #expect(PhaserForm.sine.value(0) == 0)
        #expect(abs(PhaserForm.sine.value(0.5) - 1) < 1e-12)
        #expect(PhaserForm.triangle.value(0.25) == 0.5)
        #expect(PhaserForm.square.value(0.75) == 0)
        #expect(PhaserForm.rampDown.value(1.25) == 0.75)
    }

    @Test func dimmerPhaserScalesCurrentLevel() {
        var f = Fixture(name: "D", profile: BuiltInLibrary.dimmer)
        f.state[.intensity] = 0.8
        let p = Phaser(name: "P", fixtureIDs: [f.id], attribute: .dimmer, form: .square, speed: 1, size: 1)
        let on = Composer.compose(base: [f], programmer: Programmer(), phasers: [p], markers: [Marker.mainID: .zero], time: 0.25)[0]
        let off = Composer.compose(base: [f], programmer: Programmer(), phasers: [p], markers: [Marker.mainID: .zero], time: 0.75)[0]
        #expect(on.state[.intensity] == 0.8)
        #expect(off.state[.intensity] == 0)
    }

    @Test func rangeKeepsAFloor() {
        var f = Fixture(name: "D", profile: BuiltInLibrary.dimmer)
        f.state[.intensity] = 1
        let p = Phaser(name: "P", fixtureIDs: [f.id], attribute: .dimmer, form: .sine, speed: 1, range: 0.3...0.9)
        let levels = stride(from: 0.0, to: 1, by: 0.05).map {
            Composer.compose(base: [f], programmer: Programmer(), phasers: [p], markers: [:], time: $0)[0].state[.intensity]
        }
        #expect(abs(levels.min()! - 0.3) < 1e-9 && abs(levels.max()! - 0.9) < 1e-9)
    }

    @Test func hueRangeStaysInBand() {
        var f = Fixture(name: "W", profile: BuiltInLibrary.movingWash)
        f.state[.intensity] = 1
        let p = Phaser(name: "H", fixtureIDs: [f.id], attribute: .hue, form: .rampUp, speed: 1, range: (2.0 / 3)...(2.0 / 3))
        let out = Composer.compose(base: [f], programmer: Programmer(), phasers: [p], markers: [:], time: 0.4)[0]
        #expect(abs(out.state[.blue] - 1) < 1e-9 && out.state[.red] < 1e-9) // pure blue
    }

    @Test func legacySizeBecomesRange() throws {
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            Phaser(name: "P", fixtureIDs: [], attribute: .pan))) as! [String: Any]
        json["low"] = nil
        json["high"] = nil
        json["size"] = 45
        let back = try JSONDecoder().decode(Phaser.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(back.low == -45 && back.high == 45)
    }

    @Test func sizeAboveFullClipsDimmer() {
        var f = Fixture(name: "D", profile: BuiltInLibrary.dimmer)
        f.state[.intensity] = 1
        let p = Phaser(name: "P", fixtureIDs: [f.id], attribute: .dimmer, form: .triangle, speed: 1, size: 2)
        func level(_ t: Double) -> Double {
            Composer.compose(base: [f], programmer: Programmer(), phasers: [p], markers: [Marker.mainID: .zero], time: t)[0].state[.intensity]
        }
        #expect(level(0.25) == 0)      // triangle at 0.5 → off at 200% (would be 50% at 100%)
        #expect(level(0.5) == 1)       // peak still reaches full
        #expect(level(0.375) == 0.5)   // steeper ramp
        #expect(level(0.1) == 0)       // clipped, never negative
    }

    @Test func invertFlipsTheWave() {
        var f = Fixture(name: "D", profile: BuiltInLibrary.dimmer)
        f.state[.intensity] = 1
        var p = Phaser(name: "P", fixtureIDs: [f.id], attribute: .dimmer, form: .square, speed: 1, size: 1)
        p.invert = true
        #expect(Composer.compose(base: [f], programmer: Programmer(), phasers: [p], markers: [Marker.mainID: .zero], time: 0.25)[0].state[.intensity] == 0)
        #expect(Composer.compose(base: [f], programmer: Programmer(), phasers: [p], markers: [Marker.mainID: .zero], time: 0.75)[0].state[.intensity] == 1)
    }

    @Test func invertReversesTargetCircle() {
        let head = Fixture(name: "S", profile: BuiltInLibrary.movingSpot, position: Vec3(0, 6, 0))
        var p = Phaser(name: "C", fixtureIDs: [head.id], attribute: .targetCircle, speed: 1, size: 2, spread: 0)
        let normal = Composer.compose(base: [head], programmer: Programmer(), phasers: [p], markers: [Marker.mainID: .zero], time: 0.25)[0]
        p.invert = true
        let inverted = Composer.compose(base: [head], programmer: Programmer(), phasers: [p], markers: [Marker.mainID: .zero], time: 0.25)[0]
        #expect(abs(Spatial.floorHit(of: normal)!.z - 2) < 1e-6)
        #expect(abs(Spatial.floorHit(of: inverted)!.z + 2) < 1e-6)
    }

    @Test func phasersWithoutInvertStillDecode() throws {
        let p = Phaser(name: "P", fixtureIDs: [], attribute: .pan)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any]
        #expect(json["invert"] as? Bool == false)
        json["invert"] = nil
        let back = try JSONDecoder().decode(Phaser.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(back.invert == false && back.attribute == .pan)
    }

    @Test func hueIsSaturated() {
        let (r, g, b) = Composer.hueToRGB(0)
        #expect(r == 1 && g == 0 && b == 0)
        let (r2, g2, b2) = Composer.hueToRGB(1.0 / 3)
        #expect(abs(r2) < 1e-9 && abs(g2 - 1) < 1e-9 && abs(b2) < 1e-9)
    }

    @Test func targetCircleSpreadsAimPoints() {
        let heads = (0..<2).map { Fixture(name: "S\($0)", profile: BuiltInLibrary.movingSpot, position: Vec3(Double($0), 6, 0)) }
        let p = Phaser(name: "C", fixtureIDs: heads.map(\.id), attribute: .targetCircle, speed: 0, size: 2, spread: 360)
        let out = Composer.compose(base: heads, programmer: Programmer(), phasers: [p], markers: [Marker.mainID: Vec3(0, 0, 0)], time: 0)
        // Fixture 0 aims at (2,0,0), fixture 1 at (-2,0,0)
        #expect(abs(Spatial.floorHit(of: out[0])!.x - 2) < 1e-6)
        #expect(abs(Spatial.floorHit(of: out[1])!.x + 2) < 1e-6)
    }

}

@Suite struct OrderAndInvertTests {
    static func fixtures(_ positions: [(String, Vec3)]) -> [Fixture] {
        positions.map { Fixture(name: $0.0, profile: BuiltInLibrary.movingSpot, position: $0.1) }
    }

    static func names(_ ids: [UUID], _ fixtures: [Fixture]) -> [String] {
        ids.map { id in fixtures.first { $0.id == id }!.name }
    }

    @Test func invertPanTiltMirrorsMovement() {
        var f = Fixture(name: "S", profile: BuiltInLibrary.movingSpot)
        f.state.pan = 135    // 3/4 of the 540° range
        f.state.tilt = -67.5 // 1/4 of the 270° range
        var frame = DMXRenderer.render([f])[1]!
        #expect(frame[0] == 191 && frame[2] == 64)
        f.invertPan = true
        f.invertTilt = true
        frame = DMXRenderer.render([f])[1]!
        #expect(frame[0] == 64 && frame[2] == 191)
        // The visualizer follows the DMX: the beam is drawn mirrored.
        #expect(Spatial.beamDirection(of: f) == Spatial.localDirection(pan: -135, tilt: 67.5))
    }

    @Test func invertedHeadStillLandsOnTarget() {
        let normal = Fixture(name: "N", profile: BuiltInLibrary.movingSpot, position: Vec3(1, 6, -2), rotation: Vec3(0, 20, 0))
        var inverted = normal
        inverted.invertPan = true
        inverted.invertTilt = true
        let target = Vec3(-3, 0, 2)
        let base = [normal, inverted].map { f -> Fixture in
            var f = f
            f.follow = .marker(Marker.mainID)
            return f
        }
        let out = Composer.compose(base: base, programmer: Programmer(), phasers: [], markers: [Marker.mainID: target], time: 0)
        let expected = simd_normalize(target.simd - normal.position.simd)
        for f in out { #expect(simd_distance(Spatial.beamDirection(of: f), expected) < 1e-9) }
        // Stored values are mirrored, but the head physically points the same way, so the DMX matches.
        #expect(out[1].state.pan == -out[0].state.pan)
        #expect(DMXRenderer.render([out[0]])[1]! == DMXRenderer.render([out[1]])[1]!)
    }

    @Test func panPhaserMirrorsOnInvertedHeads() {
        var left = Fixture(name: "L", profile: BuiltInLibrary.movingSpot)
        left.invertPan = true
        let right = Fixture(name: "R", profile: BuiltInLibrary.movingSpot)
        let p = Phaser(name: "P", fixtureIDs: [left.id, right.id], attribute: .pan, form: .rampUp, speed: 1, size: 30, spread: 0)
        let out = Composer.compose(base: [left, right], programmer: Programmer(), phasers: [p], markers: [Marker.mainID: .zero], time: 0.75)
        #expect(out[0].physicalPan == -out[1].physicalPan && out[1].physicalPan != 0)
    }

    @Test func oldFixturesDecodeWithoutInvert() throws {
        let f = Fixture(name: "S", profile: BuiltInLibrary.movingSpot)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(f)) as! [String: Any]
        json["invertPan"] = nil
        json["invertTilt"] = nil
        let back = try JSONDecoder().decode(Fixture.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(!back.invertPan && !back.invertTilt && back.id == f.id)
    }

    @Test func positionalOrders() {
        let fx = Self.fixtures([("C", Vec3(0, 6, 0)), ("R", Vec3(3, 6, 0)), ("L", Vec3(-3, 6, 0)), ("F", Vec3(0, 0, 3))])
        #expect(Self.names(FixtureOrder.leftToRight.apply(to: fx), fx) == ["L", "C", "F", "R"]) // C and F tie on X: keep order
        #expect(Self.names(FixtureOrder.frontToBack.apply(to: fx), fx).first == "F")
        #expect(Self.names(FixtureOrder.bottomToTop.apply(to: fx), fx).first == "F")
        #expect(Self.names(FixtureOrder.reversed.apply(to: fx), fx) == ["F", "L", "R", "C"])
    }

    @Test func clockwiseStartsUpstage() {
        let fx = Self.fixtures([("left", Vec3(-2, 5, 0)), ("front", Vec3(0, 5, 2)), ("back", Vec3(0, 5, -2)), ("right", Vec3(2, 5, 0))])
        #expect(Self.names(FixtureOrder.clockwise.apply(to: fx), fx) == ["back", "right", "front", "left"])
        let withMid = fx + Self.fixtures([("mid", Vec3(0, 5, 0))])
        #expect(Self.names(FixtureOrder.centerOut.apply(to: withMid), withMid).first == "mid")
        #expect(Self.names(FixtureOrder.outsideIn.apply(to: withMid), withMid).last == "mid")
    }

    @Test func viewerFromTheSide() {
        let fx = Self.fixtures([("back", Vec3(0, 5, -2)), ("front", Vec3(0, 5, 2))])
        let side = ViewerFrame.looking(from: SIMD3(20, 5, 0), at: SIMD3(0, 5, 0))
        // From stage right looking across the stage, downstage is on the viewer's left.
        #expect(Self.names(FixtureOrder.viewerLeftToRight.apply(to: fx, viewer: side), fx) == ["front", "back"])
        // From the audience both share X; tie keeps the original order.
        #expect(Self.names(FixtureOrder.viewerLeftToRight.apply(to: fx), fx) == ["back", "front"])
    }
}

@Suite struct PlaybackEngineTests {
    static let wash = BuiltInLibrary.movingWash
    static func fixture(_ name: String) -> Fixture { Fixture(name: name, profile: wash) }

    static func dim(_ v: Double) -> FixtureValues {
        var x = FixtureValues()
        x.values[.intensity] = v
        return x
    }

    static func color(_ r: Double, _ g: Double, _ b: Double) -> FixtureValues {
        var x = FixtureValues()
        x.values[.red] = r
        x.values[.green] = g
        x.values[.blue] = b
        return x
    }

    @Test func trackingCarriesEarlierValues() {
        let f = Self.fixture("A")
        var list = CueList(name: "L")
        list.cues = [Cue(name: "1", values: [f.id: Self.dim(1)]), Cue(name: "2", values: [f.id: Self.color(1, 0, 0)])]
        let tracked = list.tracked(upTo: 1, modes: [f.id: f.mode])[f.id]!
        #expect(tracked.values[.intensity] == 1 && tracked.values[.red] == 1)
        #expect(list.tracked(upTo: 0, modes: [f.id: f.mode])[f.id]!.values[.red] == nil)
    }

    @Test func presetsResolveByReference() {
        let f = Self.fixture("A")
        var preset = Preset(name: "Rojo", feature: .color, values: [f.id: Self.color(1, 0, 0)])
        var v = FixtureValues()
        v.presets[.color] = preset.id
        v.values[.blue] = 0.5 // explicit value on top of the preset
        #expect(v.resolved(fixtureID: f.id, mode: f.mode, presets: [preset.id: preset]).values[.red] == 1)
        #expect(v.resolved(fixtureID: f.id, mode: f.mode, presets: [preset.id: preset]).values[.blue] == 0.5)
        // Updating the preset changes everything that references it.
        preset.values[f.id] = Self.color(0, 1, 0)
        let after = v.resolved(fixtureID: f.id, mode: f.mode, presets: [preset.id: preset])
        #expect(after.values[.red] == 0 && after.values[.green] == 1 && after.presets.isEmpty)
    }

    @Test func newerPresetReplacesExplicitFeatureValues() {
        let f = Self.fixture("A")
        var v = Self.color(1, 1, 1)
        v.values[.intensity] = 1
        var newer = FixtureValues()
        newer.presets[.color] = UUID()
        v.merge(newer, mode: f.mode)
        #expect(v.values[.red] == nil && v.values[.intensity] == 1 && v.presets[.color] != nil)
    }

    @Test func captureTakesOnlyTheFeature() {
        var f = Self.fixture("A")
        f.state.pan = 40
        f.state[.red] = 0.3
        let position = FixtureValues.capture(f, feature: .position)
        #expect(position.pan == 40 && position.values[.red] == nil)
        #expect(FixtureValues.capture(f, feature: .color).values[.red] == 0.3)
    }

    @Test func featureTimingAndSpread() {
        let a = Self.fixture("A"), b = Self.fixture("B")
        let modes = [a.id: a.mode, b.id: b.mode]
        var cue = Cue(name: "1", fade: 2, values: [a.id: Self.dim(1), b.id: Self.dim(1)], order: [a.id, b.id])
        cue.spread = 2               // B starts 2 s after A
        cue.featureTiming[.dimmer] = CueTiming(fade: 0, delay: 1)
        var p = Playback(listID: UUID())
        p.go(to: 0, cue: cue, target: cue.values, visible: [:], modes: modes, time: 0, priority: 1)
        #expect(p.values(at: 0.5, modes: modes)[a.id]!.values[.intensity] == 0) // still in delay
        #expect(p.values(at: 1.0, modes: modes)[a.id]!.values[.intensity] == 1) // snap (fade 0) after delay
        #expect(p.values(at: 2.5, modes: modes)[b.id]!.values[.intensity] == 0) // spread
        #expect(p.values(at: 3.0, modes: modes)[b.id]!.values[.intensity] == 1)
        #expect(p.isFading(at: 2) && !p.isFading(at: 3.1))
    }

    @Test func ltpAttributesFadeFromWhatIsVisible() {
        let a = Self.fixture("A")
        let modes = [a.id: a.mode]
        var shown = FixtureState()
        shown[.red] = 0
        let cue = Cue(name: "1", fade: 2, values: [a.id: Self.color(1, 0, 0)])
        var p = Playback(listID: UUID())
        p.go(to: 0, cue: cue, target: cue.values, visible: [a.id: shown], modes: modes, time: 0, priority: 1)
        #expect(p.values(at: 1, modes: modes)[a.id]!.values[.red] == 0.5)
    }

    @Test func mixerDimmerIsHTPAndScaledByLevel() {
        let a = Self.fixture("A")
        let modes = [a.id: a.mode]
        var one = Playback(listID: UUID()), two = Playback(listID: UUID())
        one.go(to: 0, cue: Cue(name: "x", fade: 0), target: [a.id: Self.dim(0.8)], visible: [:], modes: modes, time: 0, priority: 1)
        var red = Self.dim(0.5)
        red.values[.red] = 1
        two.go(to: 0, cue: Cue(name: "y", fade: 0), target: [a.id: red], visible: [:], modes: modes, time: 0, priority: 2)
        var mixed = Mixer.mix([a], playbacks: [one, two], time: 1)[0]
        #expect(mixed.state[.intensity] == 0.8)            // highest wins
        one.level = 0.5
        mixed = Mixer.mix([a], playbacks: [one, two], time: 1)[0]
        #expect(mixed.state[.intensity] == 0.5)            // 0.8 × 0.5 = 0.4 < 0.5
        #expect(mixed.state[.red] == 1)                    // LTP from the newer playback
    }

    @Test func goingBackFadesOutUntrackedDimmers() {
        let a = Self.fixture("A"), b = Self.fixture("B")
        let modes = [a.id: a.mode, b.id: b.mode]
        var list = CueList(name: "L")
        list.cues = [Cue(name: "1", fade: 0, values: [a.id: Self.dim(1)]), Cue(name: "2", fade: 0, values: [b.id: Self.dim(1)])]
        var p = Playback(listID: list.id)
        p.go(to: 1, cue: list.cues[1], target: list.tracked(upTo: 1, modes: modes), visible: [:], modes: modes, time: 0, priority: 1)
        p.go(to: 0, cue: list.cues[0], target: list.tracked(upTo: 0, modes: modes), visible: [:], modes: modes, time: 1, priority: 2)
        let now = p.values(at: 2, modes: modes)
        #expect(now[a.id]!.values[.intensity] == 1 && now[b.id]!.values[.intensity] == 0)
    }

    @Test func followComesFromPlayback() {
        var a = Fixture(name: "S", profile: BuiltInLibrary.movingSpot, position: Vec3(0, 5, 0))
        a.follow = .none
        let singer = Marker(name: "Cantante", hue: 0.5, spatial: SpatialSnapshot(center: Vec3(2, 0, 0)))
        var v = FixtureValues()
        v.follow = .marker(singer.id)
        var p = Playback(listID: UUID())
        p.go(to: 0, cue: Cue(name: "1", fade: 0), target: [a.id: v], visible: [:], modes: [a.id: a.mode], time: 0, priority: 1)
        let mixed = Mixer.mix([a], playbacks: [p], time: 1)
        let out = Composer.compose(base: mixed, programmer: Programmer(), phasers: [], markers: [singer.id: singer.spatial.center], time: 1)[0]
        #expect(simd_distance(Spatial.beamDirection(of: out), simd_normalize(SIMD3(2, -5, 0))) < 1e-9)
    }

    @Test func legacyShowConverts() throws {
        let id = UUID()
        let json = """
        {"target": {"x": 1, "y": 2, "z": 3}, "effect": "Círculo", "fixtures": [],
         "cues": [
           {"id": "\(UUID())", "name": "C1", "fadeTime": 3, "phasers": [],
            "entries": [{"fixtureID": "\(id)", "followsTarget": true,
                         "state": {"values": {"intensity": 0.5}, "pan": 10, "tilt": 0, "raw": {}}}],
            "spatial": {"center": {"x": 0, "y": 0, "z": 0}, "effect": "Ninguno", "radius": 2, "speed": 0.2}},
           {"id": "\(UUID())", "name": "P1", "fadeTime": 1, "entries": []}
         ]}
        """
        let show = try JSONDecoder().decode(Show.self, from: Data(json.utf8))
        #expect(show.markers.first?.id == Marker.mainID && show.markers[0].spatial.center == Vec3(1, 2, 3))
        #expect(show.markers[0].spatial.effect == .circle)
        #expect(show.cueLists.map(\.name) == ["Principal", "Presets antiguos"])
        let cue = show.cueLists[0].cues[0]
        #expect(cue.fade == 3 && cue.values[id]?.pan == 10 && cue.values[id]?.follow == .marker(Marker.mainID))
        #expect(cue.markers[Marker.mainID] != nil)
    }

    @Test func newShowRoundTrips() throws {
        var show = Show()
        let f = Self.fixture("A")
        show.fixtures = [f]
        show.presets = [Preset(name: "Rojo", feature: .color, values: [f.id: Self.color(1, 0, 0)])]
        var cue = Cue(name: "1", values: [f.id: Self.dim(1)])
        cue.featureTiming[.color] = CueTiming(fade: 5)
        show.cueLists[0].cues = [cue]
        let back = try JSONDecoder().decode(Show.self, from: JSONEncoder().encode(show))
        #expect(back.cueLists[0].cues[0].featureTiming[.color]?.fade == 5)
        #expect(back.presets[0].values[f.id]?.values[.red] == 1)
        #expect(back.fixtures[0].follow == Follow.none)
    }
}

@Suite struct CommandLineTests {
    @Test func selectionAndLevel() throws {
        #expect(try CommandParser.parse("1 thru 4 at 50") == [.select([1, 2, 3, 4], add: false), .at(0.5, relative: false)])
        #expect(try CommandParser.parse("fixture 4 thru 2 + 7 - 3 @ full")
                == [.select([4, 2, 7], add: false), .at(1, relative: false)])
        #expect(try CommandParser.parse("at -10") == [.at(-0.1, relative: true)])
        #expect(try CommandParser.parse("+ 5") == [.select([5], add: true)])
    }

    @Test func spanishAliases() throws {
        #expect(try CommandParser.parse("luminaria 1 hasta 3 en lleno") == [.select([1, 2, 3], add: false), .at(1, relative: false)])
        #expect(try CommandParser.parse("grabar cue 2 lista 3") == [.storeCue(2, list: 3)])
        #expect(try CommandParser.parse("grupo 2 seguir marcador 3") == [.selectGroup(2), .follow(marker: 3)])
    }

    @Test func presetsCuesAndPlayback() throws {
        #expect(try CommandParser.parse("group 1 preset 4.2") == [.selectGroup(1), .applyPreset(feature: 4, number: 2)])
        #expect(try CommandParser.parse("store preset 2") == [.storePreset(feature: 2, number: nil)])
        #expect(try CommandParser.parse("store") == [.storeCue(nil, list: nil)])
        #expect(try CommandParser.parse("goto cue 3 seq 2") == [.goto(cue: 3, list: 2)])
        #expect(try CommandParser.parse("seq 2 go") == [.go(list: 2)])
        #expect(try CommandParser.parse("off") == [.off(list: nil)])
        #expect(try CommandParser.parse("delete preset 4.1") == [.deletePreset(feature: 4, number: 1)])
        #expect(try CommandParser.parse("follow off") == [.follow(marker: 0)])
    }

    @Test func errors() {
        #expect(throws: CommandError.self) { try CommandParser.parse("banana") }
        #expect(throws: CommandError.self) { try CommandParser.parse("preset 9.1") }
        #expect(throws: CommandError.self) { try CommandParser.parse("1 thru") }
    }
}

@Suite struct ColorMathTests {
    @Test func hsbRoundTrip() {
        for c in [RGB(1, 0.5, 0), RGB(0.2, 0.4, 0.9), RGB(1, 1, 1), RGB(0, 0, 0), RGB(0.3, 1, 0.3)] {
            let (h, s, b) = c.hsb
            let back = RGB(hue: h, saturation: s, brightness: b)
            #expect(abs(back.r - c.r) < 1e-9 && abs(back.g - c.g) < 1e-9 && abs(back.b - c.b) < 1e-9)
        }
        #expect(RGB(1, 0, 0).hsb.h == 0)
        #expect(abs(RGB(0, 0, 1).hsb.h - 2.0 / 3) < 1e-9)
    }

    @Test func whiteExtraction() {
        let (rgb, white) = RGB(1, 0.8, 0.6).withWhiteExtracted
        #expect(abs(white - 0.6) < 1e-9 && abs(rgb.r - 0.4) < 1e-9 && abs(rgb.g - 0.2) < 1e-9 && rgb.b == 0)
    }

    @Test func hex() {
        #expect(RGB(1, 0.5, 0).hex == "#FF8000")
        #expect(RGB(hex: "#00ff80") == RGB(0, 1, 128.0 / 255))
        #expect(RGB(hex: "zz") == nil)
    }
}

@Suite struct OutputInterfaceTests {
    @Test func enttecProPacket() {
        let p = EnttecProOutput.packet([255, 128])
        #expect(p.count == 518)                       // 4 header + start code + 512 + end
        #expect(Array(p[0..<5]) == [0x7E, 6, 0x01, 0x02, 0x00]) // length 513 = 0x0201
        #expect(p[5] == 255 && p[6] == 128 && p[7] == 0)
        #expect(p.last == 0xE7)
    }

    @Test func interfacesHaveIPv4() {
        for iface in NetworkInterface.list() {
            var addr = in_addr()
            #expect(inet_pton(AF_INET, iface.address, &addr) == 1)
            #expect(iface.name != "lo0")
        }
    }

    @Test func oldOutputSettingsDecode() throws {
        let json = #"{"enabled": true, "proto": "Art-Net", "host": "2.255.255.255", "artNetOffset": 0, "sacnPriority": 100}"#
        let s = try JSONDecoder().decode(OutputSettings.self, from: Data(json.utf8))
        #expect(s.enabled && s.host == "2.255.255.255" && s.interface == nil && !s.usbEnabled && s.usbUniverse == 1)
    }

    @Test func bindingToUnknownInterfaceFails() {
        let udp = UDPSender()!
        #expect(!udp.bind(to: "noexiste9"))
        #expect(udp.bind(to: nil))
    }
}

@Suite struct NumberingTests {
    @Test func legacyCuesGetNumbers() throws {
        var list = CueList(name: "L", cues: [Cue(name: "a"), Cue(name: "b")])
        #expect(list.cues.map(\.number) == [1, 2])
        list.cues[1].number = 0
        let back = try JSONDecoder().decode(CueList.self, from: JSONEncoder().encode(list))
        #expect(back.cues.map(\.number) == [1, 2])
    }

    @Test func numberAfterFindsAGap() {
        var list = CueList(name: "L", cues: [Cue(name: "a"), Cue(name: "b"), Cue(name: "c")]) // 1 2 3
        #expect(list.numberAfter(2) == 4)
        #expect(list.numberAfter(0) == 1.5)       // between 1 and 2
        var half = Cue(name: "x")
        half.number = 1.5
        let i = list.insert(half)
        #expect(i == 1 && list.cues.map(\.number) == [1, 1.5, 2, 3])
        #expect(list.numberAfter(1) == 1.75)
        #expect(list.index(ofNumber: 1.5) == 1)
        list.renumber()
        #expect(list.cues.map(\.number) == [1, 2, 3, 4])
        #expect(Cue.format(1.5) == "1.5" && Cue.format(2) == "2")
    }

    @Test func fixtureNumbersForOldShows() throws {
        var show = Show()
        show.fixtures = (0..<3).map { Fixture(name: "F\($0)", profile: BuiltInLibrary.dimmer) }
        show.fixtures[1].number = 101
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(show)) as! [String: Any]
        var fixtures = json["fixtures"] as! [[String: Any]]
        fixtures[0]["number"] = nil
        fixtures[2]["number"] = nil
        json["fixtures"] = fixtures
        let back = try JSONDecoder().decode(Show.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(back.fixtures.map(\.number) == [1, 101, 2])
        #expect(back.nextFixtureNumber == 102 && back.duplicateFixtureNumbers.isEmpty)
    }

    @Test func decimalCuesInCommands() throws {
        #expect(try CommandParser.parse("goto cue 1.5") == [.goto(cue: 1.5, list: nil)])
        #expect(try CommandParser.parse("store cue 2.25 seq 2") == [.storeCue(2.25, list: 2)])
        #expect(try CommandParser.parse("delete cue 3") == [.deleteCue(3, list: nil)])
    }
}

@Suite struct TempoTests {
    @Test func tapAverages() {
        var tap = TapTempo()
        #expect(tap.tap(at: 0) == nil)
        #expect(tap.tap(at: 0.5) == 120)
        #expect(tap.tap(at: 1.0) == 120)
        #expect(tap.tap(at: 10) == nil) // long pause starts over
        #expect(abs(tap.tap(at: 11)! - 60) < 1e-9)
    }

    @Test func clockAndSyncedPhaser() {
        var clock = EffectClock()
        clock.advance(by: 1, speed: 1, bpm: 120)     // 2 beats
        clock.advance(by: 1, speed: 0.5, bpm: 120)   // +1 beat at half speed
        #expect(clock.seconds == 1.5 && clock.beats == 3)
        var p = Phaser(name: "P", fixtureIDs: [], attribute: .dimmer, spread: 0)
        p.bpmSync = true
        p.beatsPerCycle = 4
        #expect(p.phase(time: 99, beats: clock.beats, index: 0, count: 1) == 0.75)
        clock.advance(by: 0.1, speed: 1, bpm: 120)
        clock.alignBeat()
        #expect(clock.beats == 3)
    }
}

@Suite struct NetworkControlTests {
    @Test func routesPickHostPerUniverse() {
        var s = OutputSettings()
        s.host = "2.255.255.255"
        s.routes = [UniverseRoute(universe: 2, host: "10.0.0.20")]
        #expect(s.host(for: 1) == "2.255.255.255" && s.host(for: 2) == "10.0.0.20")
    }

    @Test func artPollPackets() {
        let poll = ArtNetPoll.packet()
        #expect(poll.count == 14 && poll[8] == 0x00 && poll[9] == 0x20)
        var reply = [UInt8](repeating: 0, count: 239)
        reply.replaceSubrange(0..<8, with: Array("Art-Net".utf8) + [0])
        reply[8] = 0x00; reply[9] = 0x21
        reply.replaceSubrange(10..<14, with: [2, 0, 0, 5])
        reply[18] = 1; reply[19] = 2                      // net 1, subnet 2
        reply.replaceSubrange(26..<30, with: Array("Node".utf8))
        reply[173] = 2                                    // two ports
        reply[174] = 0x80; reply[175] = 0x80              // both output DMX
        reply[190] = 0; reply[191] = 3
        let node = ArtNetPoll.parseReply(reply)!
        #expect(node.ip == "2.0.0.5" && node.shortName == "Node")
        #expect(node.universes == [0x120, 0x123])
        #expect(ArtNetPoll.parseReply(Array(reply.prefix(100))) == nil)
    }

    @Test func oscRoundTripAndBundles() {
        let m = OSCMessage("/foton/exec/2/level", [.float(0.5), .int(3), .string("hola"), .bool(true)])
        #expect(OSC.parse(OSC.encode(m)) == [m])
        let inner = OSC.encode(OSCMessage("/foton/go"))
        var bundle = Array("#bundle".utf8) + [0] + [UInt8](repeating: 0, count: 8)
        bundle += withUnsafeBytes(of: UInt32(inner.count).bigEndian) { Array($0) } + inner
        #expect(OSC.parse(bundle) == [OSCMessage("/foton/go")])
    }

    @Test func oscActions() {
        #expect(OSC.action(for: OSCMessage("/foton/go")) == .go(list: nil))
        #expect(OSC.action(for: OSCMessage("/foton/go", [.float(0)])) == nil) // button release
        #expect(OSC.action(for: OSCMessage("/foton/exec/2/level", [.float(75)])) == .level(list: 2, 0.75))
        #expect(OSC.action(for: OSCMessage("/foton/goto", [.float(1.5), .int(2)])) == .gotoCue(1.5, list: 2))
        #expect(OSC.action(for: OSCMessage("/foton/preset/4/2", [.int(1)])) == .preset(feature: 4, number: 2))
        #expect(OSC.action(for: OSCMessage("/foton/cmd", [.string("1 thru 4 at 50")])) == .command("1 thru 4 at 50"))
        #expect(OSC.action(for: OSCMessage("/foton/blackout")) == .blackout(nil))
        #expect(OSC.action(for: OSCMessage("/otra/cosa")) == nil)
    }

    @Test func statusSendsOnlyChanges() {
        var s = RemoteStatus()
        s.executors = [RemoteStatus.Executor(name: "Principal", cueNumber: "1", cueName: "Abre", level: 1, active: true)]
        var t = s
        t.bpm = 128
        t.executors[0].cueNumber = "2"
        let changed = t.changes(since: s).map(\.address)
        #expect(Set(changed) == ["/foton/state/bpm", "/foton/state/exec/1/cue"])
        #expect(t.changes(since: nil).count == s.messages().count)
    }

    @Test func midiMapping() {
        let map = MIDIMap.standard
        #expect(map.action(for: MIDIEvent(status: 0x90, data1: 60, data2: 100)!) == .go(list: nil))
        #expect(map.action(for: MIDIEvent(status: 0x90, data1: 60, data2: 0)!) == nil)       // note off
        #expect(map.action(for: MIDIEvent(status: 0xB0, data1: 2, data2: 127)!) == .level(list: 2, 1))
        #expect(map.action(for: MIDIEvent(status: 0x90, data1: 37, data2: 90)!) == .go(list: 2))
        #expect(map.action(for: MIDIEvent(status: 0x91, data1: 60, data2: 100)!) == nil)     // other channel
        #expect(MIDIEvent(status: 0xE0, data1: 0, data2: 0) == nil)
    }
}

@Suite struct CompanionCompatibilityTests {
    static func bytes(_ hex: String) -> [UInt8] {
        stride(from: 0, to: hex.count, by: 2).map {
            let i = hex.index(hex.startIndex, offsetBy: $0)
            return UInt8(hex[i..<hex.index(i, offsetBy: 2)], radix: 16)!
        }
    }

    /// Bytes produced by companion-module-foton/src/osc.js (Node).
    @Test func decodesWhatTheModuleSends() {
        let level = OSC.parse(Self.bytes("2f666f746f6e2f657865632f322f6c6576656c002c6600003f400000"))
        #expect(level == [OSCMessage("/foton/exec/2/level", [.float(0.75)])])
        #expect(OSC.action(for: level[0]) == .level(list: 2, 0.75))
        let goto = OSC.parse(Self.bytes("2f666f746f6e2f676f746f002c6669003fc0000000000002"))
        #expect(OSC.action(for: goto[0]) == .gotoCue(1.5, list: 2))
    }

    @Test func encodesWhatTheModuleReads() {
        let state = OSC.encode(OSCMessage("/foton/state/exec/1/cue", [.string("2.5")]))
        #expect(state == Self.bytes("2f666f746f6e2f73746174652f657865632f312f637565002c730000322e3500"))
    }

    @Test func serverRepliesToTheSender() throws {
        let replied = DispatchSemaphore(value: 0)
        let received = ManagedBox<[OSCMessage]>([])
        var server: OSCServer?
        server = try OSCServer(port: 0) { messages, sender in
            received.value += messages
            server?.send(OSC.encode(OSCMessage("/foton/state/bpm", [.float(128)])), to: sender)
            replied.signal()
        }
        let port = server!.port
        #expect(port != 0)

        // A client socket, like Companion's: sends from an ephemeral port and listens for the answer there.
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        defer { close(fd) }
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = port.bigEndian
        inet_pton(AF_INET, "127.0.0.1", &dest.sin_addr)
        let packet = OSC.encode(OSCMessage("/foton/subscribe"))
        _ = packet.withUnsafeBytes { buf in
            withUnsafePointer(to: &dest) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, buf.baseAddress, buf.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            } }
        }
        #expect(replied.wait(timeout: .now() + 2) == .success)
        #expect(received.value == [OSCMessage("/foton/subscribe")])
        var buffer = [UInt8](repeating: 0, count: 512)
        let n = recv(fd, &buffer, buffer.count, 0)
        #expect(n > 0)
        #expect(OSC.parse(Array(buffer[0..<max(n, 0)])) == [OSCMessage("/foton/state/bpm", [.float(128)])])
        server = nil
    }
}

/// Mutable box shared with a callback in tests.
final class ManagedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ value: T) { _value = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}

@Suite struct DJLinkTests {
    static func header(_ type: UInt8, _ length: Int, device: UInt8, name: String = "CDJ-3000") -> [UInt8] {
        var b = [UInt8](repeating: 0, count: length)
        b.replaceSubrange(0..<10, with: DJLink.magic)
        b[0x0A] = type
        let n = Array(name.utf8)
        b.replaceSubrange(0x0B..<0x0B + n.count, with: n)
        b[0x21] = device
        return b
    }

    static func put(_ b: inout [UInt8], _ offset: Int, _ value: Int, _ size: Int) {
        for i in 0..<size { b[offset + i] = UInt8((value >> (8 * (size - 1 - i))) & 0xFF) }
    }

    @Test func beatPacket() {
        var b = Self.header(0x28, 0x60, device: 2)
        Self.put(&b, 0x24, 469, 4)            // next beat in ms
        Self.put(&b, 0x54, 0x100000 + 0x8000, 4) // +3.125 %
        Self.put(&b, 0x5A, 12800, 2)          // 128.00 BPM
        b[0x5C] = 3
        guard case .beat(let beat)? = DJLink.parse(b) else { Issue.record("no es beat"); return }
        #expect(beat.device == 2 && beat.bpm == 128 && beat.beatInBar == 3 && beat.nextBeatMs == 469)
        #expect(abs(beat.pitch - 3.125) < 1e-9)
        #expect(abs(beat.effectiveBPM - 132) < 1e-9)
    }

    @Test func statusPacket() {
        var b = Self.header(0x0A, 0x200, device: 1)
        b[0x28] = 1; b[0x29] = 3; b[0x2A] = 1
        Self.put(&b, 0x2C, 4242, 4)
        b[0x7B] = 3
        b[0x89] = 0x40 | 0x20 | 0x08          // playing, master, on air
        Self.put(&b, 0x8C, 0x100000, 4)
        Self.put(&b, 0x92, 12400, 2)
        Self.put(&b, 0xA0, 65, 4)
        Self.put(&b, 0xA4, 0x01FF, 2)
        b[0xA6] = 1
        guard case .status(let s)? = DJLink.parse(b) else { Issue.record("no es status"); return }
        #expect(s.device == 1 && s.name == "CDJ-3000" && s.rekordboxID == 4242 && s.trackSlot == 3)
        #expect(s.isPlaying && s.isMaster && s.isOnAir && !s.isSynced)
        #expect(s.bpm == 124 && s.beat == 65 && s.beatInBar == 1 && s.barsToCue == nil && s.pitch == 0)
    }

    @Test func precisePositionAndKeepAlive() {
        var b = Self.header(0x0B, 0x3C, device: 3)
        Self.put(&b, 0x24, 300, 4)
        Self.put(&b, 0x28, 61_250, 4)
        Self.put(&b, 0x2C, 0x1_0000_0000 - 250, 4) // −2.50 %
        Self.put(&b, 0x38, 1250, 4)                // 125.0 BPM
        guard case .position(let p)? = DJLink.parse(b) else { Issue.record("no es posición"); return }
        #expect(p.positionMs == 61_250 && p.trackLengthSeconds == 300 && p.pitch == -2.5 && p.effectiveBPM == 125)

        let ka = DJLink.keepAlive(name: "Foton", device: 7, mac: [1, 2, 3, 4, 5, 6], ip: [192, 168, 1, 50])
        #expect(ka.count == 0x36 && ka[0x0A] == 0x06 && ka[0x24] == 7 && Array(ka[0x26..<0x2C]) == [1, 2, 3, 4, 5, 6])
        guard case .announcement(let a)? = DJLink.parse(ka) else { Issue.record("no es anuncio"); return }
        #expect(a.name == "Foton" && a.number == 7 && a.ip == "192.168.1.50")
        #expect(DJLink.parse([1, 2, 3]) == nil)
    }

    @Test func playerPositionSources() {
        var player = DJPlayer(number: 1)
        player.status = DJLink.Status(device: 1, name: "", trackSourcePlayer: 1, trackSlot: 3, trackType: 1, rekordboxID: 9,
                                      playState: 3, isPlaying: true, isMaster: true, isSynced: false, isOnAir: true,
                                      pitch: 0, bpm: 120, beat: 9, beatInBar: 1, barsToCue: nil)
        #expect(player.positionMs(at: 10) == 4000)                // beat 9 at 120 BPM, no grid
        var meta = TrackMetadata()
        meta.beatGrid = (0..<16).map { BeatGridEntry(beatInBar: $0 % 4 + 1, bpm: 120, timeMs: 100 + $0 * 500) }
        player.metadata = meta
        #expect(player.positionMs(at: 10) == 4100)                // grid offset wins
        player.precise = DJLink.Position(device: 1, trackLengthSeconds: 60, positionMs: 5000, pitch: 0, effectiveBPM: 120)
        player.preciseAt = 10
        #expect(player.positionMs(at: 10.25) == 5250)             // precise + interpolation
        #expect(player.positionMs(at: 11) == 4100)                // stale precise falls back
    }

    @Test func stateDetectsTrackChanges() {
        var state = DJLinkState()
        var status = DJLink.Status(device: 2, name: "CDJ", trackSourcePlayer: 2, trackSlot: 3, trackType: 1, rekordboxID: 5,
                                   playState: 3, isPlaying: true, isMaster: false, isSynced: false, isOnAir: false,
                                   pitch: 0, bpm: 128, beat: 1, beatInBar: 1, barsToCue: nil)
        #expect(state.apply(.status(status), at: 0) == [2])
        #expect(state.apply(.status(status), at: 0.2) == [])
        status.rekordboxID = 6
        #expect(state.apply(.status(status), at: 0.4) == [2])
        state.expire(at: 10)
        #expect(state.players.isEmpty)
    }

    @Test func timecodeFormatting() {
        #expect(TimecodeRate.fps25.format(3_723_480) == "01:02:03:12")
        #expect(TimecodeRate.fps30.format(1_500) == "00:00:01:15")
        #expect(TimecodeRate.fps24.format(-5) == "00:00:00:00")
    }

    @Test func triggersFireOnceAndIgnoreSeeks() {
        var track = ShowTrack(title: "A", artist: "")
        track.triggers = [TrackTrigger(name: "Drop", timeMs: 10_000, command: "go"),
                          TrackTrigger(name: "Break", timeMs: 20_000, command: "go seq 2")]
        var tracker = TriggerTracker()
        #expect(tracker.update(track: track, positionMs: 9_900).isEmpty)       // first sample only arms
        #expect(tracker.update(track: track, positionMs: 10_000).map(\.name) == ["Drop"])
        #expect(tracker.update(track: track, positionMs: 10_025).isEmpty)       // already passed
        #expect(tracker.update(track: track, positionMs: 25_000).isEmpty)       // seek over Break: no fire
        #expect(tracker.update(track: track, positionMs: 9_000).isEmpty)        // backwards
        #expect(tracker.update(track: track, positionMs: 10_010).map(\.name) == ["Drop"]) // plays through again
        var other = track
        other.id = UUID()
        #expect(tracker.update(track: other, positionMs: 10_020).isEmpty)       // new track re-arms
    }

    @Test func showlistMatchingAndOffsets() {
        var list = Showlist()
        list.tracks = [ShowTrack(title: "Sim Acid Loop", artist: "Foton", offsetMs: 0),
                       ShowTrack(title: "", artist: "", rekordboxID: 77, offsetMs: 3_600_000)]
        var meta = TrackMetadata()
        meta.title = "sim acid loop"
        meta.artist = "FOTON"
        #expect(list.track(for: meta, rekordboxID: 1)?.offsetMs == 0)
        #expect(list.track(for: nil, rekordboxID: 77)?.offsetMs == 3_600_000)
        #expect(list.track(for: nil, rekordboxID: 78) == nil)
        #expect(list.nextOffsetMs == 7_200_000)
        #expect(Showlist().nextOffsetMs == 0)
    }

    @Test func beatClockAlignsToTheBar() {
        var clock = EffectClock()
        clock.advance(by: 4.9, speed: 1, bpm: 60)   // 4.9 beats
        clock.align(toBeatInBar: 1)                 // nearest downbeat: 4
        #expect(clock.beats == 4)
        clock.advance(by: 0.6, speed: 1, bpm: 60)   // 4.6
        clock.align(toBeatInBar: 2)                 // nearest "beat 2": 5
        #expect(clock.beats == 5)
    }

    @Test func simulatorEmitsBeatsAndMetadata() {
        var sim = DJLinkSimulator(time: 0)
        var state = DJLinkState()
        var beats = 0
        for i in 0..<200 {                          // 5 s at 40 Hz
            for p in sim.packets(at: Double(i) / 40) {
                state.apply(p, at: Double(i) / 40)
                if case .beat(let b) = p, b.device == 1 { beats += 1 }
            }
        }
        #expect((10...12).contains(beats))          // 128 BPM ≈ 10.7 beats in 5 s
        let deck = state.players[1]!
        #expect(deck.isMaster && deck.isPlaying && !state.players[2]!.isPlaying)
        let key = deck.trackKey!
        #expect(sim.metadata(for: key)?.title == "Sim Acid Loop")
        #expect(sim.metadata(for: key)!.cues.contains { $0.hotCue == 2 && $0.name == "Drop" })
        #expect(sim.metadata(for: key)!.waveformPreview.count == 400)
    }
}

@Suite struct DBServerTests {
    @Test func messageRoundTrip() throws {
        let m = DBMessage(transaction: 7, type: 0x4101, arguments: [
            .number4(1), .number4(12800), .number4(10), .string("Título ñ"), .number4(0), .binary([]), .number4(0x0D),
        ])
        var bytes = m.encoded()
        let decoded = try DBMessage.read { n in
            defer { bytes.removeFirst(n) }
            guard bytes.count >= n else { throw DBServerError.connection("eof") }
            return Array(bytes.prefix(n))
        }
        #expect(decoded == m)
        #expect(bytes.isEmpty)
    }

    @Test func greetingAndSetupBytes() {
        #expect(DBField.number4(1).encoded() == [0x11, 0, 0, 0, 1])
        let setup = DBMessage(transaction: 0xFFFF_FFFE, type: 0, arguments: [.number4(3)]).encoded()
        #expect(Array(setup.prefix(5)) == [0x11, 0x87, 0x23, 0x49, 0xAE])
        #expect(Array(setup[10..<13]) == [0x10, 0, 0] && Array(setup[13..<15]) == [0x0F, 1])
        #expect(Array(setup[15..<20]) == [0x14, 0, 0, 0, 12] && setup[20] == 0x06)
        #expect(Array(setup.suffix(5)) == [0x11, 0, 0, 0, 3])
        #expect(DBField.string("A").encoded() == [0x26, 0, 0, 0, 2, 0, 0x41, 0, 0])
    }

    @Test func metadataItems() {
        func item(_ type: UInt32, value: UInt32 = 0, label: String = "") -> DBMessage {
            DBMessage(transaction: 1, type: 0x4101, arguments: [.number4(0), .number4(value), .number4(0), .string(label),
                                                                 .number4(0), .string(""), .number4(type)])
        }
        var t = TrackMetadata()
        DBParse.metadata(from: [item(0x0004, label: "Acid"), item(0x0007, label: "DJ X"), item(0x000B, value: 360),
                                item(0x000D, value: 12800), item(0x000F, label: "8A")], into: &t)
        #expect(t.title == "Acid" && t.artist == "DJ X" && t.durationSeconds == 360 && t.bpm == 128 && t.key == "8A")
    }

    @Test func blobs() {
        var grid = [UInt8](repeating: 0, count: 20)
        grid += [1, 0, 0x00, 0x32, 0x2C, 0x01, 0, 0] + [UInt8](repeating: 0, count: 8)   // beat 1, 128.00, 300 ms
        let entries = DBParse.beatGrid(grid)
        #expect(entries == [BeatGridEntry(beatInBar: 1, bpm: 128, timeMs: 300)])

        var cue = [UInt8](repeating: 0, count: 36)
        cue[1] = 1; cue[2] = 2
        cue[12] = 150                                   // 150 half-frames = 1 s
        #expect(DBParse.cues(original: cue) == [DJCue(hotCue: 2, isLoop: false, positionMs: 1000)])

        var ext = [UInt8](repeating: 0, count: 0x60)
        ext[0] = 0x60; ext[4] = 1; ext[6] = 0
        ext[12] = 0xE8; ext[13] = 0x03                  // 1000 ms
        ext[0x48] = 6                                   // comment: 6 bytes = "Hi" + terminator
        ext[0x4A] = 0x48; ext[0x4C] = 0x69
        ext[0x4E + 6 + 1] = 255                         // red
        let parsed = DBParse.cues(extended: ext, count: 1)
        #expect(parsed.count == 1 && parsed[0].hotCue == 1 && parsed[0].positionMs == 1000 && parsed[0].name == "Hi")
        #expect(parsed[0].color == [255, 0, 0])

        #expect(DBParse.waveformDetail([UInt8](repeating: 9, count: 19) + [0xE5]) == [0xE5])
        #expect(DBParse.waveformPreview([UInt8](repeating: 0xFF, count: 900)).count == 400)
    }
}

@Suite struct SongStructureTests {
    /// A PSSI tagged section with (beat, kind, fill beat) entries.
    static func pssi(mood: Int, end: Int, entries: [(Int, Int, Int?)], masked: Bool) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 0x20 + entries.count * 0x18)
        func put(_ o: Int, _ v: Int, _ n: Int) { for i in 0..<n { b[o + i] = UInt8((v >> (8 * (n - 1 - i))) & 0xFF) } }
        b.replaceSubrange(0..<4, with: Array("PSSI".utf8))
        put(4, 0x20, 4); put(8, b.count, 4); put(0x0C, 0x18, 4); put(0x10, entries.count, 2)
        put(0x12, mood, 2); put(0x1A, end, 2)
        for (i, e) in entries.enumerated() {
            let o = 0x20 + i * 0x18
            put(o, i + 1, 2); put(o + 2, e.0, 2); put(o + 4, e.1, 2)
            if let fill = e.2 { b[o + 0x15] = 1; put(o + 0x16, fill, 2) }
        }
        if masked {
            for o in 0x12..<b.count { b[o] ^= SongStructure.maskBase[(o - 0x12) % 19] &+ UInt8(entries.count) }
        }
        return b
    }

    static let grid = (0..<600).map { BeatGridEntry(beatInBar: $0 % 4 + 1, bpm: 120, timeMs: 1000 + $0 * 500) }

    @Test func parsesPlainAndMasked() {
        let entries = [(1, 1, nil), (33, 2, Optional(57)), (65, 5, nil), (129, 3, nil), (161, 6, nil)]
        for masked in [false, true] {
            let s = SongStructure.parse(Self.pssi(mood: 1, end: 193, entries: entries, masked: masked), beatGrid: Self.grid)
            #expect(s?.mood == .high)
            #expect(s?.phrases.map(\.kind) == [.intro, .up, .chorus, .down, .outro])
            #expect(s?.phrases[1].startMs == 1000 + 32 * 500 && s?.phrases[1].endBeat == 65)
            #expect(s?.phrases[1].fillBeat == 57 && s?.phrases[1].fillMs == 1000 + 56 * 500)
            #expect(s?.phrases.last?.endBeat == 193 && s?.phrases[2].bars == 16)
            #expect(s?.phrase(at: 1000 + 70 * 500)?.kind == .chorus)
        }
        #expect(SongStructure.parse(Array("PWV5".utf8) + [UInt8](repeating: 0, count: 40), beatGrid: []) == nil)
    }

    @Test func midMoodNames() {
        let s = SongStructure.parse(Self.pssi(mood: 2, end: 100, entries: [(1, 1, nil), (17, 3, nil), (49, 8, nil), (81, 9, nil)],
                                              masked: false), beatGrid: Self.grid)
        #expect(s?.phrases.map(\.name) == ["Intro", "Verse 2", "Bridge", "Chorus"])
    }

    @Test func colorWaveformAndTagNumbers() {
        var tag = Array("PWV5".utf8) + [0, 0, 0, 0x18] + [0, 0, 0, 0x1C] + [0, 0, 0, 2] + [0, 0, 0, 2] + [0, 0, 0, 0]
        tag += [0xFF, 0x7C, 0x00, 0x04]
        #expect(DBParse.colorWaveform(tag) == [0xFF7C, 0x0004])
        #expect(DBParse.tagNumber("PWV4") == 878_073_680)
        #expect(DBParse.tagNumber("EXT") == 5_527_621)
    }

    @Test func blocksFireRulesAssignmentsAndFills() {
        let s = SongStructure.parse(Self.pssi(mood: 1, end: 193, entries: [(1, 1, nil), (33, 2, 57), (65, 5, nil)], masked: true),
                                    beatGrid: Self.grid)
        let key = TrackKey(player: 1, slot: 3, trackType: 1, rekordboxID: 9)
        var rules = PhraseKind.allCases.map { PhraseRule(kind: $0) }
        rules[rules.firstIndex { $0.kind == .chorus }!].command = "goto cue 3"
        rules[rules.firstIndex { $0.kind == .fill }!].command = "group 2 at full"
        var tracker = PhraseTracker()
        func step(_ ms: Int, _ assignments: [Int: String] = [:]) -> [String] {
            tracker.update(key: key, structure: s, positionMs: ms, rules: rules, assignments: assignments).map(\.command)
        }
        #expect(step(28_000).isEmpty)                         // arms
        #expect(step(29_100) == ["group 2 at full"])          // fill of the Up block at beat 57 = 29 000 ms
        #expect(step(32_990).isEmpty)
        #expect(step(33_010) == ["goto cue 3"])               // Chorus at beat 65 = 33 000 ms
        _ = step(10_000)                                      // seek back
        #expect(step(10_500).isEmpty)
        _ = tracker.update(key: key, structure: s, positionMs: 32_900, rules: rules, assignments: [:])
        #expect(step(33_000, [3: "goto cue 7"]) == ["goto cue 7"]) // per-track assignment wins
    }

    @Test func oldShowlistsDecode() throws {
        let json = #"{"tracks": [{"title": "A", "artist": "", "offsetMs": 0, "triggers": []}], "rate": "25"}"#
        let list = try JSONDecoder().decode(Showlist.self, from: Data(json.utf8))
        #expect(list.tracks[0].blockAssignments.isEmpty && list.rate == .fps25 && list.blocksEnabled)
        #expect(list.phraseRules.count == PhraseKind.allCases.count)
        var edited = list
        edited.tracks[0].blockAssignments[2] = "go"
        let back = try JSONDecoder().decode(Showlist.self, from: JSONEncoder().encode(edited))
        #expect(back.tracks[0].blockAssignments[2] == "go")
    }

    @Test func simulatedTracksHaveStructure() {
        let t = DJLinkSimulator.makeTrack("X", "Y", bpm: 128, seconds: 360)
        #expect(t.structure?.phrases.map(\.kind).prefix(3) == [.intro, .up, .chorus])
        #expect(t.colorWaveform.count == t.waveformDetail.count)
    }
}

@Suite struct LiveFXTests {
    @Test func strobeGateFollowsDivisionAndDuty() {
        #expect(LiveFX.gate(beats: 0.0, division: .sixteenth, duty: 0.35) == 1)
        #expect(LiveFX.gate(beats: 0.1, division: .sixteenth, duty: 0.35) == 0) // 0.4 of a 1/16 step
        #expect(LiveFX.gate(beats: 0.25, division: .sixteenth, duty: 0.35) == 1)
        #expect(LiveFX.gate(beats: 0.5, division: .quarter, duty: 0.35) == 0)
    }

    @Test func chaseLightsOneFixtureAtATime() {
        var fixtures = (0..<3).map { Fixture(name: "D\($0)", profile: BuiltInLibrary.dimmer) }
        var fx = LiveFX()
        fx.chase = .eighth
        fx.apply(to: &fixtures, beats: 0.5) { $0.state } // second eighth → second fixture
        #expect(fixtures.map { $0.state[.intensity] } == [0, 1, 0])
        #expect(LiveFX.chaseStep(beats: 1.5, division: .eighth, count: 3) == 0)
    }

    @Test func blinderThenStrobe() {
        var fixtures = [Fixture(name: "D", profile: BuiltInLibrary.dimmer)]
        var fx = LiveFX()
        fx.blinder = true
        fx.strobe = .quarter
        fx.apply(to: &fixtures, beats: 0.6) { f in
            var s = f.state
            s[.intensity] = 1
            return s
        }
        #expect(fixtures[0].state[.intensity] == 0) // blinder lit it, strobe gap darkens it
    }

    @Test func buildUpSpeedsUp() {
        #expect(LiveFX.buildUpDivision(progress: 0.2) == nil)
        #expect(LiveFX.buildUpDivision(progress: 0.6) == .quarter)
        #expect(LiveFX.buildUpDivision(progress: 0.9) == .sixteenth)
        #expect(LiveFX.buildUpDivision(progress: 0.99) == .thirtySecond)
    }

    @Test func fxCommands() throws {
        #expect(try CommandParser.parse("strobe 16") == [.strobe(.sixteenth)])
        #expect(try CommandParser.parse("estrobo 1/8") == [.strobe(.eighth)])
        #expect(try CommandParser.parse("strobe off") == [.strobe(nil)])
        #expect(try CommandParser.parse("chase") == [.chase(.eighth)])
        #expect(try CommandParser.parse("blinder") == [.blinder(nil)])
        #expect(try CommandParser.parse("blinder off") == [.blinder(false)])
        #expect(try CommandParser.parse("fx off") == [.fxOff])
        #expect(throws: CommandError.self) { try CommandParser.parse("strobe 3") }
        // Regular commands still parse.
        #expect(try CommandParser.parse("go") == [.go(list: nil)])
    }

    @Test func remoteFlashAndFXActions() {
        #expect(OSC.action(for: OSCMessage("/foton/exec/2/flash", [.int(1)])) == .flash(list: 2, true))
        #expect(OSC.action(for: OSCMessage("/foton/exec/2/flash", [.int(0)])) == .flash(list: 2, false))
        #expect(OSC.action(for: OSCMessage("/foton/strobe", [.float(16)])) == .strobe(.sixteenth))
        #expect(OSC.action(for: OSCMessage("/foton/strobe", [.int(0)])) == .strobe(nil))
        #expect(OSC.action(for: OSCMessage("/foton/blinder", [.int(1)])) == .blinder(true))
    }

    @Test func midiMomentaryButtonsActOnRelease() {
        let map = MIDIMap.apcMiniMk2
        let press = MIDIEvent(kind: .noteOn, channel: 1, number: 8, value: 127)   // flash 1
        let release = MIDIEvent(kind: .noteOff, channel: 1, number: 8, value: 0)
        #expect(map.action(for: press) == .flash(list: 1, true))
        #expect(map.action(for: release) == .flash(list: 1, false))
        #expect(map.action(for: MIDIEvent(kind: .controlChange, channel: 1, number: 48, value: 127)) == .level(list: 1, 1))
        // GO is not momentary: release does nothing.
        #expect(map.action(for: MIDIEvent(kind: .noteOff, channel: 1, number: 112, value: 0)) == nil)
    }

    @Test func midiFeedbackMessages() throws {
        let map = MIDIMap.apcMiniMk2
        let go1 = try #require(map.mappings.first { $0.target == .execGo(1) })
        #expect(map.feedbackMessage(for: go1, lit: true) == [0x96, 0, 21])
        #expect(map.feedbackMessage(for: go1, lit: false) == [0x96, 0, 0])
        let fader = try #require(map.mappings.first { $0.target == .master })
        #expect(map.feedbackMessage(for: fader, lit: true) == nil)
    }

    @Test func oldMIDIMapsStillDecode() throws {
        let json = #"{"mappings":[]}"#
        let map = try JSONDecoder().decode(MIDIMap.self, from: Data(json.utf8))
        #expect(map.feedback && map.feedbackOn == 127 && map.name == "Estándar")
    }

    @Test func showlistFXFlagsDefaultOff() throws {
        let list = try JSONDecoder().decode(Showlist.self, from: Data("{}".utf8))
        #expect(!list.autoBuildUp && !list.autoDrop)
    }
}

@Suite struct TimecodeOutTests {
    @Test func artTimeCodePacket() {
        let p = ArtTimeCode.packet(Timecode(hours: 1, minutes: 2, seconds: 3, frames: 4), rate: .fps25)
        #expect(p.count == 19)
        #expect(Array(p[0..<8]) == Array("Art-Net".utf8) + [0])
        #expect(p[8] == 0x00 && p[9] == 0x97)
        #expect(Array(p[14...]) == [4, 3, 2, 1, 1])
    }

    @Test func mtcQuarterFramesRoundTrip() {
        let tc = Timecode(hours: 13, minutes: 45, seconds: 59, frames: 28)
        let pieces = (0..<8).map { MTC.quarterFrame($0, tc, rate: .fps30)[1] }
        #expect(MTC.decode(pieces) == tc)
        #expect(pieces[7] >> 4 == 7)
        #expect(pieces[7] & 0x06 == 3 << 1) // rate code 30 fps
        #expect(MTC.fullFrame(tc, rate: .fps30) == [0xF0, 0x7F, 0x7F, 0x01, 0x01, 0x60 | 13, 45, 59, 28, 0xF7])
    }

    @Test func timecodeFromMs() {
        let tc = Timecode(ms: 3_723_500, rate: .fps25) // 1:02:03 + 0.5 s
        #expect(tc == Timecode(hours: 1, minutes: 2, seconds: 3, frames: 12))
        #expect(Timecode(frame: tc.frameNumber(rate: .fps25), rate: .fps25) == tc)
    }

    @Test func ltcFrameHasSyncWordAndEvenZeros() {
        let bits = LTCEncoder.frameBits(Timecode(hours: 10, minutes: 20, seconds: 30, frames: 15), rate: .fps30)
        #expect(bits.count == 80)
        let sync = bits[64...].map { $0 ? "1" : "0" }.joined()
        #expect(sync == "0011111111111101")
        #expect(bits.filter { !$0 }.count % 2 == 0)
        // Frame units 5 → bits 0…3 = 1,0,1,0 (LSB first)
        #expect(Array(bits[0..<4]) == [true, false, true, false])
    }

    @Test func ltcAudioHasOneFramePerFrameTime() {
        var encoder = LTCEncoder(sampleRate: 48_000, rate: .fps25)
        var frames = 0
        var samples = [Float](repeating: 0, count: 48_000)
        samples.withUnsafeMutableBufferPointer { buf in
            encoder.render(into: buf.baseAddress!, count: buf.count) {
                frames += 1
                return Timecode(frame: frames, rate: .fps25)
            }
        }
        #expect(frames == 25 || frames == 26)
        #expect(samples.contains { $0 > 0 } && samples.contains { $0 < 0 })
    }

    @Test func umpConversion() {
        #expect(UMP.words([0xF8]) == [0x10F8_0000])
        #expect(UMP.words([0xF1, 0x23]) == [0x10F1_2300])
        #expect(UMP.words([0x96, 0, 21]) == [0x2096_0015])
        let sysex = UMP.words(MTC.fullFrame(Timecode(hours: 1, minutes: 2, seconds: 3, frames: 4), rate: .fps25))
        #expect(sysex.count == 4) // 8 payload bytes → start packet (6) + end packet (2)
        #expect(sysex[0] >> 20 == 0x301 && (sysex[0] >> 16) & 0xF == 6)
        #expect(sysex[2] >> 20 == 0x303 && (sysex[2] >> 16) & 0xF == 2)
    }

    @Test func midiClockFollowerFindsTempo() {
        var f = MIDIClockFollower()
        f.start()
        var bpm: Double?
        let interval = 60.0 / 128 / 24
        for i in 0..<48 { bpm = f.pulse(at: Double(i) * interval) ?? bpm }
        #expect(abs((bpm ?? 0) - 128) < 0.01)
        #expect(MIDIClockFollower().isOnBeat == false)
    }

    @Test func timecodeClockAdvancesAndDetectsJumps() {
        let clock = TimecodeClock()
        clock.update(ms: 1000, running: true, rate: .fps25, at: 10)
        #expect(clock.takeJump())
        #expect(abs((clock.now(at: 10.5)?.ms ?? 0) - 1500) < 0.001)
        clock.update(ms: 1500, running: true, rate: .fps25, at: 10.5)
        #expect(!clock.takeJump())
        clock.update(ms: 90_000, running: true, rate: .fps25, at: 10.6)
        #expect(clock.takeJump())
    }
}

@Suite struct RDMTests {
    @Test func packetRoundTripWithChecksum() throws {
        let uid = RDMUID(manufacturer: 0x4C55, device: 0x0102_0304)
        let m = RDMMessage(destination: uid, transaction: 7, commandClass: .set, parameter: .dmxStartAddress, data: [0, 42])
        let bytes = m.bytes
        #expect(bytes[0] == 0xCC && bytes[2] == 26)
        #expect(bytes.count == 28)
        let parsed = try #require(RDMMessage.parse(bytes))
        #expect(parsed == m)
        var broken = bytes
        broken[25] ^= 1
        #expect(RDMMessage.parse(broken) == nil)
        #expect(uid.description == "4C55:01020304")
    }

    @Test func artNetTodData() throws {
        var b = Array("Art-Net".utf8) + [0, 0x00, 0x81, 0, 14, 1, 1] + [UInt8](repeating: 0, count: 6)
        b += [0, 0, 0, 0x05, 0, 2, 0, 2] // bind, net 0, response, address 5, total 2, block 0, count 2
        b += RDMUID(manufacturer: 1, device: 2).bytes + RDMUID(manufacturer: 3, device: 4).bytes
        let tod = try #require(ArtRDM.parseTodData(b))
        #expect(tod.portAddress == 5)
        #expect(tod.uids == [RDMUID(manufacturer: 1, device: 2), RDMUID(manufacturer: 3, device: 4)])
    }

    @Test func artRdmWrapsWithoutStartCode() throws {
        let m = RDMMessage(destination: RDMUID(manufacturer: 1, device: 1), transaction: 1,
                           commandClass: .get, parameter: .deviceInfo)
        let packet = ArtRDM.rdmPacket(m, portAddress: 0x0103)
        #expect(packet[9] == 0x83 && packet[21] == 1 && packet[23] == 3)
        #expect(packet[24] == 0x01) // sub-start code: the 0xCC is dropped
        #expect(ArtRDM.parseRdmPacket(packet) == m)
        #expect(ArtRDM.todRequest(portAddresses: [0x0103]).count == 56)
    }

    @Test func deviceInfo() throws {
        let data: [UInt8] = [1, 0, 0x12, 0x34, 1, 1, 0, 0, 0, 1, 0, 16, 2, 5, 0, 101, 0, 0, 0]
        let info = try #require(RDMDeviceInfo(data))
        #expect(info.model == 0x1234 && info.footprint == 16 && info.personality == 2 && info.startAddress == 101)
    }
}

@Suite struct GDTFTests {
    static let xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <GDTF DataVersion="1.2">
      <FixtureType Name="Beam" LongName="Test Beam 7R" Manufacturer="Acme">
        <Geometries><Beam Name="Beam" BeamAngle="3.5"/></Geometries>
        <DMXModes>
          <DMXMode Name="Standard">
            <DMXChannels>
              <DMXChannel Offset="1,2" Default="32768/2">
                <LogicalChannel Attribute="Pan">
                  <ChannelFunction Attribute="Pan" DMXFrom="0/2" PhysicalFrom="-270" PhysicalTo="270"/>
                </LogicalChannel>
              </DMXChannel>
              <DMXChannel Offset="3">
                <LogicalChannel Attribute="Tilt">
                  <ChannelFunction Attribute="Tilt" DMXFrom="0/1" PhysicalFrom="-135" PhysicalTo="135"/>
                </LogicalChannel>
              </DMXChannel>
              <DMXChannel Offset="5">
                <LogicalChannel Attribute="Dimmer"><ChannelFunction Attribute="Dimmer" DMXFrom="0/1"/></LogicalChannel>
              </DMXChannel>
              <DMXChannel Offset="6">
                <LogicalChannel Attribute="Gobo1">
                  <ChannelFunction Name="Open" DMXFrom="0/1"/>
                  <ChannelFunction Name="Gobo 1" DMXFrom="10/1"/>
                </LogicalChannel>
              </DMXChannel>
            </DMXChannels>
          </DMXMode>
        </DMXModes>
      </FixtureType>
    </GDTF>
    """

    @Test func parsesModesChannelsAndRanges() throws {
        let p = try GDTFImporter.parse(xml: Data(Self.xml.utf8))
        #expect(p.manufacturer == "Acme" && p.name == "Test Beam 7R")
        #expect(p.panRange == 540 && p.tiltRange == 270)
        #expect(p.beamAngleMin == 3.5)
        let channels = p.modes[0].channels
        #expect(channels.map(\.kind) == [.pan, .pan, .tilt, .generic, .intensity, .gobo])
        #expect(channels[1].fineLevel == 1)
        #expect(channels[0].defaultValue == 128)
        #expect(channels[5].ranges.map(\.start) == [0, 10])
        #expect(channels[5].ranges.first?.end == 9)
    }

    @Test func readsDescriptionFromStoredZip() throws {
        let zip = Self.storedZip(name: "description.xml", contents: Data(Self.xml.utf8))
        let p = try GDTFImporter.load(data: zip)
        #expect(p.modes.count == 1)
    }

    @Test func inflatesDeflatedEntries() throws {
        // "hello hello hello" deflated (raw deflate).
        let deflated: [UInt8] = [0xCB, 0x48, 0xCD, 0xC9, 0xC9, 0x57, 0xC8, 0x40, 0x90, 0x00]
        let out = try #require(ZipArchive.inflate(deflated, size: 17))
        #expect(String(decoding: out, as: UTF8.self) == "hello hello hello")
    }

    /// A one-file ZIP with no compression.
    static func storedZip(name: String, contents: Data) -> Data {
        func u16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
        func u32(_ v: Int) -> [UInt8] { u16(v & 0xFFFF) + u16(v >> 16) }
        let n = Array(name.utf8), body = [UInt8](contents)
        let local = u32(0x0403_4B50) + u16(20) + u16(0) + u16(0) + u32(0) + u32(0) + u32(body.count) + u32(body.count)
            + u16(n.count) + u16(0) + n + body
        let central = u32(0x0201_4B50) + u16(20) + u16(20) + u16(0) + u16(0) + u32(0) + u32(0) + u32(body.count)
            + u32(body.count) + u16(n.count) + u16(0) + u16(0) + u16(0) + u16(0) + u32(0) + u32(0) + n
        let end = u32(0x0605_4B50) + u16(0) + u16(0) + u16(1) + u16(1) + u32(central.count) + u32(local.count) + u16(0)
        return Data(local + central + end)
    }
}

@Suite struct VirtualCDJTests {
    @Test func encodedPacketsParseBack() throws {
        let status = DJLink.Status(device: 2, name: "CDJ-3000", trackSourcePlayer: 2, trackSlot: 3, trackType: 1,
                                   rekordboxID: 4242, playState: 3, isPlaying: true, isMaster: true, isSynced: false,
                                   isOnAir: true, pitch: 2.5, bpm: 126.5, beat: 77, beatInBar: 1, barsToCue: 12)
        guard case .status(let s)? = DJLink.parse(DJLink.encode(.status(status))) else { Issue.record("status"); return }
        #expect(s.device == 2 && s.rekordboxID == 4242 && s.isPlaying && s.isMaster && !s.isSynced && s.isOnAir)
        #expect(abs(s.pitch - 2.5) < 0.001 && s.bpm == 126.5 && s.beat == 77 && s.barsToCue == 12 && s.name == "CDJ-3000")

        let beat = DJLink.Beat(device: 1, bpm: 128, pitch: -1.5, beatInBar: 3, nextBeatMs: 465)
        guard case .beat(let b)? = DJLink.parse(DJLink.encode(.beat(beat))) else { Issue.record("beat"); return }
        #expect(b.device == 1 && b.bpm == 128 && abs(b.pitch + 1.5) < 0.001 && b.beatInBar == 3 && b.nextBeatMs == 465)

        let position = DJLink.Position(device: 3, trackLengthSeconds: 360, positionMs: 61_234, pitch: 4.2, effectiveBPM: 133.4)
        guard case .position(let p)? = DJLink.parse(DJLink.encode(.position(position))) else { Issue.record("position"); return }
        #expect(p.positionMs == 61_234 && p.trackLengthSeconds == 360 && abs(p.pitch - 4.2) < 0.001 && p.effectiveBPM == 133.4)

        let hello = DJLink.Announcement(name: "CDJ-3000", number: 4, ip: "10.0.0.7")
        #expect(DJLink.parse(DJLink.encode(.announcement(hello))) == .announcement(hello))
    }

    @Test func dbserverServesWhatFotonReads() throws {
        let track = DJLinkSimulator.makeTrack("Test Rave", "Foton", bpm: 130, seconds: 240)
        let host = try DBServerHost(device: 1, queryPort: 0, port: 0)
        defer { host.stop() }
        host.setTrack(track, id: 555)
        let key = TrackKey(player: 1, slot: 3, trackType: 1, rekordboxID: 555)
        #expect(try DBServerClient.port(ip: "127.0.0.1", queryPort: host.queryPort) == host.port)
        let got = try DBServerClient.fetch(ip: "127.0.0.1", key: key, device: 3, queryPort: host.queryPort)
        #expect(got.title == "Test Rave" && got.artist == "Foton" && got.bpm == 130 && got.durationSeconds == 240 && got.key == "8A")
        #expect(got.beatGrid == track.beatGrid)
        #expect(got.cues == track.cues)
        #expect(got.waveformPreview == track.waveformPreview)
        #expect(got.waveformDetail == track.waveformDetail)
        #expect(got.colorWaveform == track.colorWaveform)
        let phrases = try #require(got.structure?.phrases)
        #expect(phrases.map(\.kind) == track.structure?.phrases.map(\.kind))
        #expect(phrases.map(\.startMs) == track.structure?.phrases.map(\.startMs))
        #expect(phrases.map(\.fillBeat) == track.structure?.phrases.map(\.fillBeat))

        // Unknown tracks are reported as missing.
        #expect(throws: DBServerError.notFound) {
            _ = try DBServerClient.fetch(ip: "127.0.0.1", key: TrackKey(player: 1, slot: 3, trackType: 1, rekordboxID: 9),
                                         device: 3, queryPort: host.queryPort)
        }
    }

    @Test func simulatorPitchKeepsPlayhead() {
        let track = DJLinkSimulator.makeTrack("A", "B", bpm: 120, seconds: 60)
        var sim = DJLinkSimulator(decks: [.init(number: 1, rekordboxID: 1, track: track, playing: true)], master: 1)
        sim.setPitch(1, 10, at: 2)
        #expect(sim.positionMs(of: 1, at: 2) == 2000)
        #expect(abs((sim.positionMs(of: 1, at: 3) ?? 0) - 3100) < 0.001)
        sim.load(1, track: track, rekordboxID: 2, at: 3)
        #expect(sim.positionMs(of: 1, at: 10) == 0)
    }
}

@Suite struct RekordboxANLZTests {
    static func be(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).reversed().map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }
    static func utf16(_ s: String) -> [UInt8] { (Array(s.utf16) + [0]).flatMap { be(Int($0), 2) } }

    /// A tagged section: fourcc, header length, total length, the rest of the header, then the body.
    static func section(_ tag: String, header: [UInt8], body: [UInt8]) -> [UInt8] {
        let lh = 12 + header.count
        return Array(tag.utf8) + be(lh, 4) + be(lh + body.count, 4) + header + body
    }

    static func file(_ sections: [[UInt8]]) -> [UInt8] {
        let body = sections.flatMap { $0 }
        return Array("PMAI".utf8) + be(0x1C, 4) + be(0x1C + body.count, 4) + [UInt8](repeating: 0, count: 0x10) + body
    }

    static func dat(path: String) -> [UInt8] {
        let path16 = utf16(path)
        let grid = (0..<8).flatMap { i in be(i % 4 + 1, 2) + be(12_800, 2) + be(i * 469, 4) }
        let pcpt = Array("PCPT".utf8) + be(0x1C, 4) + be(0x38, 4) + be(1, 4) + be(4, 4) + be(0x10000, 4)
            + be(0xFFFF, 2) + be(0xFFFF, 2) + [1, 0] + be(1000, 2) + be(1876, 4) + be(0xFFFF_FFFF, 4) + [UInt8](repeating: 0, count: 16)
        return file([
            section("PPTH", header: be(path16.count, 4), body: path16),
            section("PQTZ", header: be(0, 4) + be(0x80000, 4) + be(8, 4), body: grid),
            section("PCOB", header: be(1, 4) + be(0, 2) + be(1, 2) + be(0xFFFF_FFFF, 4), body: pcpt),
            section("PWAV", header: be(400, 4) + be(0x10000, 4), body: (0..<400).map { UInt8(0xA0 | ($0 % 32)) }),
        ])
    }

    static func ext(structure: SongStructure) -> [UInt8] {
        let comment = utf16("Drop")
        let pcp2 = Array("PCP2".utf8) + be(0x10, 4) + be(44 + comment.count + 4, 4) + be(2, 4) + [1, 0, 0, 0]
            + be(3752, 4) + be(0xFFFF_FFFF, 4) + [0x2A] + [UInt8](repeating: 0, count: 7) + be(0, 2) + be(0, 2)
            + be(comment.count, 4) + comment + [0x16, 255, 40, 40]
        return file([
            section("PWV3", header: be(1, 4) + be(6, 4) + be(0x960000, 4), body: [1, 2, 3, 4, 5, 6]),
            section("PCO2", header: be(1, 4) + be(1, 2) + be(0, 2), body: pcp2),
            DBEncode.colorWaveformTag([0xE07C, 0x1F80]),
            DBEncode.structureTag(structure),
        ])
    }

    @Test func readsDatAndExt() throws {
        let structure = SongStructure(mood: .high, phrases: [
            SongPhrase(index: 1, kind: .intro, name: "Intro", startBeat: 1, endBeat: 5, fillBeat: nil, startMs: 0, endMs: 1876),
            SongPhrase(index: 2, kind: .chorus, name: "Chorus", startBeat: 5, endBeat: 9, fillBeat: nil, startMs: 1876, endMs: 3752),
        ])
        var t = TrackMetadata()
        ANLZ.load(dat: Self.dat(path: "/Contents/Artist/song.mp3"), ext: Self.ext(structure: structure), into: &t)
        #expect(t.beatGrid.count == 8 && t.beatGrid[1] == BeatGridEntry(beatInBar: 2, bpm: 128, timeMs: 469))
        #expect(t.bpm == 128)
        #expect(t.waveformPreview.count == 400 && t.waveformPreview[3] == 3)
        #expect(t.waveformDetail == [1, 2, 3, 4, 5, 6])
        #expect(t.colorWaveform == [0xE07C, 0x1F80])
        // Extended cues (with names and colors) win over the plain list.
        #expect(t.cues == [DJCue(hotCue: 2, isLoop: false, positionMs: 3752, name: "Drop", color: [255, 40, 40])])
        #expect(t.structure?.phrases.map(\.kind) == [.intro, .chorus])
        #expect(t.structure?.phrases.last?.startMs == 1876)

        var plain = TrackMetadata()
        ANLZ.load(dat: Self.dat(path: "/x.mp3"), ext: nil, into: &plain)
        #expect(plain.cues == [DJCue(hotCue: 1, isLoop: false, positionMs: 1876)])
        let ppth = try #require(ANLZ.sections(Self.dat(path: "/Contents/Ñandú.mp3")).first { $0.tag == "PPTH" })
        #expect(ANLZ.path(ppth.bytes) == "/Contents/Ñandú.mp3")
    }

    @Test func scansUSBExport() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("anlz-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let anlz = root.appendingPathComponent("PIONEER/USBANLZ/P016/0000A1B2")
        let music = root.appendingPathComponent("Contents/Artist")
        try FileManager.default.createDirectory(at: anlz, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        try Data([0]).write(to: music.appendingPathComponent("song.mp3"))
        try Data(Self.dat(path: "/Contents/Artist/song.mp3")).write(to: anlz.appendingPathComponent("ANLZ0000.DAT"))
        try Data(Self.ext(structure: SongStructure(mood: .high, phrases: []))).write(to: anlz.appendingPathComponent("ANLZ0000.EXT"))
        // A track whose audio is missing is skipped.
        let other = root.appendingPathComponent("PIONEER/USBANLZ/P016/0000FFFF")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data(Self.dat(path: "/Contents/missing.mp3")).write(to: other.appendingPathComponent("ANLZ0000.DAT"))

        let tracks = RekordboxLibrary.scan(root)
        #expect(tracks.count == 1)
        let track = try #require(tracks.first)
        #expect(track.audio.lastPathComponent == "song.mp3" && track.ext != nil)
        #expect(track.metadata().beatGrid.count == 8)
        #expect(track.rekordboxID > 0 && track.rekordboxID == AnalyzedTrack(audio: track.audio, dat: track.dat).rekordboxID)
    }
}
