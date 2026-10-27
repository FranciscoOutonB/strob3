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

    @Test func fadeOnlyTouchesRecordedFixtures() {
        var fixtures = [Fixture(name: "A", profile: BuiltInLibrary.movingWash),
                        Fixture(name: "B", profile: BuiltInLibrary.movingWash)]
        fixtures[0].state[.intensity] = 1
        fixtures[1].state[.intensity] = 1
        let preset = Cue.record(name: "P", fadeTime: 2, fixtures: fixtures, only: [fixtures[0].id], spatial: nil)
        fixtures[0].state[.intensity] = 0
        fixtures[1].state[.intensity] = 0.3
        let spatial = SpatialSnapshot(center: .zero, effect: .none, radius: 1, speed: 1)
        let fade = CueFade(cue: preset, fixtures: fixtures, spatial: spatial)
        #expect(fade.progress(elapsed: 1) == 0.5)
        #expect(fade.apply(progress: 0.5, to: &fixtures) == nil)
        #expect(fixtures[0].state[.intensity] == 0.5)
        #expect(fixtures[1].state[.intensity] == 0.3)
        #expect(preset.isPreset)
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
        #expect(show.stageWidth == 20 && show.cues.isEmpty)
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
        base.followsTarget = false
        var programmer = Programmer()
        programmer[base.id].followsTarget = true
        let out = Composer.compose(base: [base], programmer: programmer, phasers: [], target: Vec3(3, 0, 0), time: 0)[0]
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
        let on = Composer.compose(base: [f], programmer: Programmer(), phasers: [p], target: .zero, time: 0.25)[0]
        let off = Composer.compose(base: [f], programmer: Programmer(), phasers: [p], target: .zero, time: 0.75)[0]
        #expect(on.state[.intensity] == 0.8)
        #expect(off.state[.intensity] == 0)
    }

    @Test func sizeAboveFullClipsDimmer() {
        var f = Fixture(name: "D", profile: BuiltInLibrary.dimmer)
        f.state[.intensity] = 1
        let p = Phaser(name: "P", fixtureIDs: [f.id], attribute: .dimmer, form: .triangle, speed: 1, size: 2)
        func level(_ t: Double) -> Double {
            Composer.compose(base: [f], programmer: Programmer(), phasers: [p], target: .zero, time: t)[0].state[.intensity]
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
        #expect(Composer.compose(base: [f], programmer: Programmer(), phasers: [p], target: .zero, time: 0.25)[0].state[.intensity] == 0)
        #expect(Composer.compose(base: [f], programmer: Programmer(), phasers: [p], target: .zero, time: 0.75)[0].state[.intensity] == 1)
    }

    @Test func invertReversesTargetCircle() {
        let head = Fixture(name: "S", profile: BuiltInLibrary.movingSpot, position: Vec3(0, 6, 0))
        var p = Phaser(name: "C", fixtureIDs: [head.id], attribute: .targetCircle, speed: 1, size: 2, spread: 0)
        let normal = Composer.compose(base: [head], programmer: Programmer(), phasers: [p], target: .zero, time: 0.25)[0]
        p.invert = true
        let inverted = Composer.compose(base: [head], programmer: Programmer(), phasers: [p], target: .zero, time: 0.25)[0]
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
        let out = Composer.compose(base: heads, programmer: Programmer(), phasers: [p], target: Vec3(0, 0, 0), time: 0)
        // Fixture 0 aims at (2,0,0), fixture 1 at (-2,0,0)
        #expect(abs(Spatial.floorHit(of: out[0])!.x - 2) < 1e-6)
        #expect(abs(Spatial.floorHit(of: out[1])!.x + 2) < 1e-6)
    }

    @Test func oldCuesDecodeWithoutPhasers() throws {
        let cue = Cue(name: "C", entries: [])
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(cue)) as! [String: Any]
        json["phasers"] = nil
        let back = try JSONDecoder().decode(Cue.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(back.phasers == nil)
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
            f.followsTarget = true
            return f
        }
        let out = Composer.compose(base: base, programmer: Programmer(), phasers: [], target: target, time: 0)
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
        let out = Composer.compose(base: [left, right], programmer: Programmer(), phasers: [p], target: .zero, time: 0.75)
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
