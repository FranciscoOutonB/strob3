import Foundation
import Testing
import simd
import AVFoundation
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

    @Test func calibrationOffsetShiftsOnlyTheDMX() throws {
        var f = Fixture(name: "S", profile: BuiltInLibrary.movingSpot)
        f.panOffset = 135     // +1/4 of the 540° range
        f.tiltOffset = -67.5  // -1/4 of the 270° range
        let frame = DMXRenderer.render([f])[1]!
        #expect(frame[0] == 191 && frame[2] == 64)
        // The model still aims at the ideal point.
        #expect(Spatial.beamDirection(of: f) == Spatial.localDirection(pan: 0, tilt: 0))
        // The offset is added after invert: it corrects the real head, not the stored value.
        f.invertPan = true
        f.state.pan = 10
        #expect(DMXRenderer.render([f])[1]![0] == DMXRenderer.byte(of: (-10 + 135 + 270) / 540, level: 0))
        let back = try JSONDecoder().decode(Fixture.self, from: JSONEncoder().encode(f))
        #expect(back.panOffset == 135 && back.tiltOffset == -67.5)
        // Uncalibrated fixtures don't write the keys, and old files decode to zero.
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Fixture(name: "P", profile: BuiltInLibrary.movingSpot))) as! [String: Any]
        #expect(plain["panOffset"] == nil)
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

    /// The iPad remote builds its messages with `oscMessage`; Foton must read back the same action.
    @Test func remoteMessagesRoundTrip() {
        let actions: [RemoteAction] = [
            .go(list: nil), .go(list: 3), .back(list: 2), .off(list: nil), .gotoCue(1.5, list: 2), .gotoCue(4, list: nil),
            .clear, .tap, .setBPM(128), .blackout(nil), .blackout(true), .blackout(false), .highlight(true),
            .master(0.5), .master(1), .level(list: 4, 0.25), .preset(feature: 4, number: 2), .group(3),
            .command("1 thru 4 at 50"), .flash(list: 1, true), .flash(list: 1, false), .swap(list: 2, true),
            .strobe(.sixteenth), .strobe(nil), .blinder(true), .blinder(false), .blinder(nil), .chase(.eighth), .chase(nil),
            .fxOff, .speed(1.5), .speed(0), .subscribe, .ping, .fixtureLevel(number: 101, 0.5),
            .selectFixture(number: 7, add: false), .selectFixture(number: 7, add: true), .selectNone,
            .param("k:red", 0.5), .param("raw:Gobo 1", 1), .param("pan", 0),
            .nudge(pan: 2.5, tilt: -1.25), .position(pan: 90, tilt: -45), .mirror(pan: true, tilt: false),
            .color(r: 1, g: 0.5, b: 0, useWhite: true), .color(r: 0, g: 0, b: 0.25, useWhite: false), .storePreset(feature: 4),
        ]
        for action in actions {
            let message = action.oscMessage
            #expect(OSC.parse(OSC.encode(message)) == [message])
            #expect(OSC.action(for: message) == action, "\(message.address)")
        }
        #expect(OSC.action(for: OSCMessage("/foton/speed", [.float(5)])) == .speed(2)) // clamped
        #expect(OSC.action(for: OSCMessage("/foton/fixture/7/level", [.float(80)])) == .fixtureLevel(number: 7, 0.8))
        #expect(OSC.action(for: OSCMessage("/foton/fixture/7")) == nil)
        #expect(OSC.action(for: OSCMessage("/foton/fixture/7/select")) == .selectFixture(number: 7, add: false))
        #expect(OSC.action(for: OSCMessage("/foton/param", [.string("k:zoom"), .float(3)])) == .param("k:zoom", 1))
        #expect(OSC.action(for: OSCMessage("/foton/param", [.float(3)])) == nil)
    }

    /// The remote rebuilds Foton's state from the feedback messages.
    @Test func remoteStateFromFeedback() {
        var s = RemoteStatus()
        s.show = "Gira"; s.timecode = "01:00:00:00"; s.bpm = 126; s.master = 0.75; // exact in Float32 s.speed = 1.25
        s.blackout = true; s.programmer = 3; s.strobe = 16; s.chase = 8; s.blinder = true; s.selectedList = 2
        s.executors = [
            RemoteStatus.Executor(name: "Principal", cueNumber: "1", cueName: "Abre", level: 1, active: true),
            RemoteStatus.Executor(name: "Baile", cueNumber: "", cueName: "", level: 0.5, active: false, flash: true),
        ]
        s.groups = [RemoteStatus.Item(name: "Cabezas", active: true), RemoteStatus.Item(name: "Pars")]
        s.presets[3] = [RemoteStatus.Item(name: "Rojo"), RemoteStatus.Item(name: "Azul", active: true)]
        s.fixtures = [RemoteStatus.Fixture(number: 101, name: "Spot 1", level: 0.25, programmed: true,
                                           x: -2.5, z: 1.25, selected: true, color: 0xFF8000),
                      RemoteStatus.Fixture(number: 102, name: "Spot 2", level: 1)]
        s.venue = [0, -1, 12, 8]
        s.selectionCount = 1
        s.selectionTitle = "Spot 1"
        s.mirrorPan = true
        s.selectionColor = [1, 0.5, 0.25]
        s.panSpan = 540
        s.tiltSpan = 270
        s.heads = [RemoteStatus.Head(x: -0.5, y: 0.25, mirrored: true), RemoteStatus.Head(x: 0.5, y: 0.25)]
        s.params = [
            RemoteStatus.Param(id: "k:intensity", label: "Dimmer", group: "Luz", value: 0.25, display: "25%", programmed: true),
            RemoteStatus.Param(id: "raw:Gobo", label: "Gobo", group: "Gobo", value: 0, display: "Abierto",
                               steps: [RemoteStatus.Step(dmx: 0, label: "Abierto"), RemoteStatus.Step(dmx: 16, label: "Gobo 1: estrella")]),
            RemoteStatus.Param(id: "raw:Color1", label: "Color1", group: "Color1", value: 0, display: "Open",
                               steps: [RemoteStatus.Step(dmx: 0, label: "Open", color: "#FFFFFF"),
                                       RemoteStatus.Step(dmx: 3, label: "open/red"),
                                       RemoteStatus.Step(dmx: 5, label: "Deep red", color: "#FF0000")],
                               kind: "colorWheel"),
        ]

        var client = RemoteStatus()
        for m in s.messages() {
            let applied = client.apply(OSC.parse(OSC.encode(m))[0])
            #expect(applied)
        }
        #expect(client == s)

        // Lists shrink with their count and survive a lost count message.
        var t = s
        t.groups.removeLast()
        t.executors[1].level = 0.75
        for m in t.changes(since: s) { client.apply(m) }
        #expect(client == t)
        client.apply(OSCMessage("/foton/state/preset/2/3/name", [.string("Centro")]))
        #expect(client.presets[1].map(\.name) == ["", "", "Centro"])
        let pong = client.apply(OSCMessage("/foton/pong"))
        #expect(!pong)
        let bad = client.apply(OSCMessage("/foton/state/preset/9/1/name", [.string("x")])) // ignored feature
        #expect(bad)
        #expect(client.presets.count == RemoteStatus.featureCount)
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
                                      pitch: 0, bpm: 120, beat: 9, beatInBar: 1, beatsToCue: nil)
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
                                   pitch: 0, bpm: 128, beat: 1, beatInBar: 1, beatsToCue: nil)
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

    /// A color wheel is one function whose ChannelSets point at the wheel's slots: each slot becomes a step
    /// with its color (CIE → RGB); split positions get no color; the spin function stays one step.
    @Test func colorWheelSlotsBecomeSteps() throws {
        let xml = """
        <GDTF DataVersion="1.1"><FixtureType Name="Beam" Manufacturer="Acme">
        <Wheels><Wheel Name="Colour Wheel">
          <Slot Name="Open" Color="0.312730,0.329020,100.000010"/>
          <Slot Name="Red" Color="0.593700,0.330400,20.500005"/>
          <Slot Name="Blue" Color="0.150000,0.060000,10.000000"/>
        </Wheel></Wheels>
        <DMXModes><DMXMode Name="Std"><DMXChannels>
          <DMXChannel Offset="1"><LogicalChannel Attribute="Color1">
            <ChannelFunction Name="" DMXFrom="0/1" Wheel="Colour Wheel">
              <ChannelSet Name="open" DMXFrom="0/1" WheelSlotIndex="1"/>
              <ChannelSet Name="open/red" DMXFrom="3/1" WheelSlotIndex="1"/>
              <ChannelSet Name="red" DMXFrom="5/1" WheelSlotIndex="2"/>
              <ChannelSet Name="" DMXFrom="9/1" WheelSlotIndex="3"/>
            </ChannelFunction>
            <ChannelFunction Name="Color1WheelSpin" DMXFrom="128/1" Wheel="Colour Wheel">
              <ChannelSet Name="slow" DMXFrom="128/1" WheelSlotIndex="1"/>
              <ChannelSet Name="fast" DMXFrom="190/1" WheelSlotIndex="1"/>
            </ChannelFunction>
          </LogicalChannel></DMXChannel>
        </DMXChannels></DMXMode></DMXModes></FixtureType></GDTF>
        """
        let wheel = try GDTFImporter.parse(xml: Data(xml.utf8)).modes[0].channels[0]
        #expect(wheel.kind == .colorWheel)
        #expect(wheel.ranges.map(\.label) == ["open", "open/red", "red", "Blue", "Color1WheelSpin"])
        #expect(wheel.ranges.map(\.start) == [0, 3, 5, 9, 128])
        #expect(wheel.ranges[0].color == "#FFFFFF")
        #expect(wheel.ranges[1].color == nil)
        let red = try #require(wheel.ranges[2].color.flatMap(RGB.init(hex:)))
        #expect(red.r == 1 && red.g < 0.3 && red.b < 0.3)
        let blue = try #require(wheel.ranges[3].color.flatMap(RGB.init(hex:)))
        #expect(blue.b == 1 && blue.r < 0.5)
        #expect(ColorSwatch.guess("Deep Blue")?.b == 1)
        #expect(ColorSwatch.guess("Gobo 3") == nil)
    }

    /// Robe's GDTFs put Closed (0) and Open (32) as ChannelSets of one "Open/Closed" function; the
    /// picker's step must not start at 0 (closed) for "open", or the head never gives light.
    @Test func splitsShutterFunctionIntoNamedChannelSets() throws {
        let xml = """
        <GDTF DataVersion="1.1"><FixtureType Name="Forte" Manufacturer="Robe"><DMXModes><DMXMode Name="M1"><DMXChannels>
          <DMXChannel Offset="1"><LogicalChannel Attribute="Shutter1">
            <ChannelFunction Attribute="Shutter1" DMXFrom="0/1" Default="32/1" Name="Open/Closed">
              <ChannelSet DMXFrom="0/1" Name="Closed"/><ChannelSet DMXFrom="32/1" Name="Open"/>
            </ChannelFunction>
            <ChannelFunction Attribute="Shutter1Strobe" DMXFrom="64/1" Name="Strobe">
              <ChannelSet DMXFrom="64/1" Name="Slow to fast 1/12"/><ChannelSet DMXFrom="68/1" Name=""/>
            </ChannelFunction>
            <ChannelFunction Attribute="Shutter1" DMXFrom="96/1" Name="Open"/>
          </LogicalChannel></DMXChannel>
        </DMXChannels></DMXMode></DMXModes></FixtureType></GDTF>
        """
        let shutter = try GDTFImporter.parse(xml: Data(xml.utf8)).modes[0].channels[0]
        #expect(shutter.kind == .shutter && shutter.defaultValue == 32)
        #expect(shutter.ranges.map(\.label) == ["Closed", "Open", "Strobe", "Open"])
        #expect(shutter.ranges.map(\.start) == [0, 32, 64, 96])
        #expect(shutter.ranges[0].end == 31)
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

@Suite struct FotonDecksTests {
    @Test func encodedPacketsParseBack() throws {
        let status = DJLink.Status(device: 2, name: "Foton Deck", trackSourcePlayer: 2, trackSlot: 3, trackType: 1,
                                   rekordboxID: 4242, playState: 3, isPlaying: true, isMaster: true, isSynced: false,
                                   isOnAir: true, pitch: 2.5, bpm: 126.5, beat: 77, beatInBar: 1, beatsToCue: 12)
        guard case .status(let s)? = DJLink.parse(DJLink.encode(.status(status))) else { Issue.record("status"); return }
        #expect(s.device == 2 && s.rekordboxID == 4242 && s.isPlaying && s.isMaster && !s.isSynced && s.isOnAir)
        #expect(abs(s.pitch - 2.5) < 0.001 && s.bpm == 126.5 && s.beat == 77 && s.beatsToCue == 12 && s.barsToCue == 3 && s.name == "Foton Deck")

        let beat = DJLink.Beat(device: 1, bpm: 128, pitch: -1.5, beatInBar: 3, nextBeatMs: 465)
        guard case .beat(let b)? = DJLink.parse(DJLink.encode(.beat(beat))) else { Issue.record("beat"); return }
        #expect(b.device == 1 && b.bpm == 128 && abs(b.pitch + 1.5) < 0.001 && b.beatInBar == 3 && b.nextBeatMs == 465)

        let position = DJLink.Position(device: 3, trackLengthSeconds: 360, positionMs: 61_234, pitch: 4.2, effectiveBPM: 133.4)
        guard case .position(let p)? = DJLink.parse(DJLink.encode(.position(position))) else { Issue.record("position"); return }
        #expect(p.positionMs == 61_234 && p.trackLengthSeconds == 360 && abs(p.pitch - 4.2) < 0.001 && p.effectiveBPM == 133.4)

        let hello = DJLink.Announcement(name: "Foton Deck", number: 4, ip: "10.0.0.7")
        #expect(DJLink.parse(DJLink.encode(.announcement(hello))) == .announcement(hello))
    }

    /// CDJ-3000 status fields at the offsets Beat Link / dysentery read them from.
    @Test func cdj3000StatusFields() throws {
        var status = DJLink.Status(device: 3, name: "Foton Deck", trackSourcePlayer: 3, trackSlot: 3, trackType: 1,
                                   rekordboxID: 99, playState: 4, isPlaying: true, isMaster: true, isSynced: true,
                                   isOnAir: true, pitch: 1.5, bpm: 128, beat: 33, beatInBar: 1, beatsToCue: nil)
        status.syncNumber = 7
        status.masterHandoffTo = 5
        status.isBpmOnlySynced = true
        status.faderPitch = -2
        status.isSlipping = true
        status.masterTempo = true
        status.key = DJKey(name: "F#m")
        status.keyShiftCents = -100
        status.loopStartMs = 60_000
        status.loopEndMs = 61_875
        status.loopBeats = 4
        let b = DJLink.encode(.status(status))
        #expect(b.count == 0x200)
        #expect(DJLink.u(b, 0x84, 4) == 7)                      // Sync_n
        #expect(b[0x89] == 0x84 | 0x40 | 0x20 | 0x10 | 0x08 | 0x02) // play, master, sync, on air, BPM sync
        #expect(b[0x8B] == 0xFA)                                // P2 moving
        #expect(DJLink.u(b, 0x8D, 3) == DJLink.pitchRaw(1.5))   // Beat Link reads pitch here
        #expect(DJLink.u(b, 0x98, 4) == DJLink.pitchRaw(-2))    // Pitch2: fader
        #expect(DJLink.u(b, 0x90, 2) == 0x8000)                 // Mv: rekordbox track
        #expect(b[0x9D] == 0x0B)                                // P3: slipping
        #expect(b[0x9E] == 1 && b[0x9F] == 5)                   // Mm, Mh
        #expect(DJLink.u(b, 0xA4, 2) == 0x1FF)                  // no cue countdown
        #expect(b[0xCC] == 0x1F)
        #expect(b[0x158] == 1)                                  // master tempo
        #expect(Array(b[0x15C..<0x15F]) == [0x09, 0x00, 0x01])   // F♯m
        #expect(Array(b[0x164..<0x16C]) == [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x9C]) // −1 semitone
        // Loop ends as Beat Link computes them: raw × 65536 / 1000.
        #expect(abs(DJLink.u(b, 0x1B6, 4) * 65_536 / 1000 - 60_000) < 66)
        #expect(abs(DJLink.u(b, 0x1BE, 4) * 65_536 / 1000 - 61_875) < 66)
        #expect(DJLink.u(b, 0x1C8, 2) == 4)

        guard case .status(let s)? = DJLink.parse(b) else { Issue.record("status"); return }
        #expect(s.syncNumber == 7 && s.masterHandoffTo == 5 && s.isBpmOnlySynced && s.isSlipping && s.isVinyl)
        #expect(s.masterTempo && s.key == DJKey(tonic: 6, isMajor: false) && s.keyShiftCents == -100)
        #expect(s.isLooping && s.loopBeats == 4 && abs((s.loopEndMs ?? 0) - 61_875) < 66)

        // Jog held while playing: P1 still playing, P2 stopped, fader pitches frozen at −100 %.
        status.isJogHeld = true
        status.isSlipping = false
        status.isVinyl = false
        status.masterHandoffTo = nil
        status.loopEndMs = nil
        let held = DJLink.encode(.status(status))
        #expect(held[0x8B] == 0xFE && held[0x9F] == 0xFF && DJLink.u(held, 0x98, 4) == 0 && DJLink.u(held, 0xC4, 4) == 0)
        #expect(held[0x9D] == 0x0D)                             // forward, CDJ jog mode
        #expect(DJLink.u(held, 0x1BE, 4) == 0)                  // no loop
        guard case .status(let h)? = DJLink.parse(held) else { Issue.record("held"); return }
        #expect(h.isJogHeld && !h.isVinyl && !h.isLooping && h.masterHandoffTo == nil)

        // Reverse, and a master whose track has no beat grid (Mm = 2).
        status.isJogHeld = false
        status.isReverse = true
        status.beat = nil
        let reverse = DJLink.encode(.status(status))
        #expect(reverse[0x9D] == 0x01 && reverse[0x9E] == 2 && DJLink.u(reverse, 0xA0, 4) == 0xFFFF_FFFF)
    }

    @Test func keys() {
        #expect(DJKey(name: "Am") == DJKey(tonic: 9, isMajor: false))
        #expect(DJKey(name: "8A") == DJKey(tonic: 9, isMajor: false))
        #expect(DJKey(name: "8B") == DJKey(tonic: 0, isMajor: true))
        #expect(DJKey(name: "1A") == DJKey(name: "Abm"))
        #expect(DJKey(name: "B♭ minor") == DJKey(tonic: 10, isMajor: false))
        #expect(DJKey(name: "C major") == DJKey(tonic: 0, isMajor: true))
        #expect(DJKey(name: "Db")?.name == "D♭")
        #expect(DJKey(name: "Gbm")?.name == "F♯m")
        #expect(DJKey(name: "") == nil && DJKey(name: "13A") == nil && DJKey(name: "H") == nil)
        for n in 1...12 {
            for letter in ["A", "B"] { #expect(DJKey(name: "\(n)\(letter)")?.camelot == "\(n)\(letter)") }
        }
        // The dysentery key table, both ways.
        let table: [(String, [UInt8])] = [("Am", [0, 0, 0]), ("B♭m", [1, 0, 0xFF]), ("C♯m", [4, 0, 1]), ("A♭m", [11, 0, 0xFF]),
                                          ("C", [0, 1, 0]), ("D♭", [1, 1, 0xFF]), ("F♯", [6, 1, 1]), ("B", [11, 1, 0])]
        for (name, bytes) in table {
            #expect(DJKey(name: name)?.bytes == bytes)
            #expect(DJKey(bytes: bytes)?.name == name)
        }
        // +6 % without master tempo ≈ one semitone up; +3 % lands between keys.
        let am = DJKey(name: "Am")!
        #expect(am.atTempo(pitch: 5.95, masterTempo: false) == DJKey(tonic: 10, isMajor: false))
        #expect(am.atTempo(pitch: 3, masterTempo: false).offKey)
        #expect(am.atTempo(pitch: 3, masterTempo: true) == am)
        #expect(am.atTempo(pitch: 3, masterTempo: false).bytes[2] == 0x64)
        // Key sync: to the same signature (a relative key counts), by the shortest way.
        #expect(am.keySyncShift(to: DJKey(name: "Bm")!) == 2)
        #expect(am.keySyncShift(to: DJKey(name: "C")!) == 0)
        #expect(am.keySyncShift(to: DJKey(name: "Gm")!) == -2)
    }

    /// Sync control and master handoff packets, byte for byte as Beat Link's VirtualCdj builds them.
    @Test func controlPackets() {
        let request = DJLink.encode(.masterHandoffRequest(from: 5), name: "pegadito")
        #expect(request.count == 0x28 && request[0x0A] == 0x26)
        #expect(Array(request[0x1F...]) == [0x01, 0x00, 5, 0x00, 0x04, 0, 0, 0, 5])
        let response = DJLink.encode(.masterHandoffResponse(from: 2, yielded: true), name: "Foton Deck")
        #expect(response.count == 0x2C && response[0x0A] == 0x27)
        #expect(Array(response[0x1F...]) == [0x01, 0x00, 2, 0x00, 0x08, 0, 0, 0, 2, 0, 0, 0, 1])
        let sync = DJLink.encode(.syncMode(from: 4, on: true), name: "X")
        #expect(sync[0x0A] == 0x2A && Array(sync[0x1F...]) == [0x01, 0x00, 4, 0x00, 0x08, 0, 0, 0, 4, 0, 0, 0, 0x10])
        for c: DJLinkControl in [.syncMode(from: 1, on: true), .syncMode(from: 2, on: false), .becomeMaster(from: 3),
                                 .masterHandoffRequest(from: 4), .masterHandoffResponse(from: 5, yielded: true),
                                 .masterHandoffResponse(from: 6, yielded: false)] {
            #expect(DJLink.parseControl(DJLink.encode(c, name: "Foton Deck")) == c)
        }
        #expect(DJLink.parseControl(DJLink.encode(.beat(DJLink.Beat(device: 1, bpm: 120, pitch: 0, beatInBar: 1, nextBeatMs: 500)))) == nil)
    }

    @Test func tempoMasterHandoff() {
        let ours: Set<Int> = [1, 2]
        // Someone asks our master for the role: we agree, name it in M_h, and let go once it asserts itself.
        var m = TempoMasterState(localMaster: 1)
        #expect(m.receiveRequest(from: 5) == [.response(from: 1, to: 5)])
        #expect(m.localMaster == 1 && m.yieldingTo == 5)
        m.receiveStatus(device: 5, isMaster: false, handoffTo: nil, syncNumber: 3, ours: ours)
        #expect(m.localMaster == 1)
        m.receiveStatus(device: 5, isMaster: true, handoffTo: nil, syncNumber: 3, ours: ours)
        #expect(m.localMaster == nil && m.remoteMaster == 5 && m.yieldingTo == nil && m.syncNumber == 4)

        // Our deck 2 asks the network's master (5) for it.
        #expect(m.request(2) == [.request(from: 2, to: 5)])
        m.receiveResponse(from: 5, yielded: true)
        #expect(m.yieldedFrom?.deck == 2 && m.localMaster == nil)
        m.receiveStatus(device: 5, isMaster: true, handoffTo: 2, syncNumber: 4, ours: ours)
        #expect(m.localMaster == 2 && m.remoteMaster == nil && m.yieldedFrom == nil)
        m.receiveStatus(device: 5, isMaster: false, handoffTo: nil, syncNumber: 4, ours: ours)
        #expect(m.localMaster == 2)

        // Between our own decks the role moves at once.
        #expect(m.request(1) == [])
        #expect(m.localMaster == 1)

        // Unsolicited: a stopped remote master names our synced, playing deck.
        var u = TempoMasterState()
        u.receiveStatus(device: 3, isMaster: true, handoffTo: nil, syncNumber: 1, ours: ours)
        u.receiveStatus(device: 3, isMaster: true, handoffTo: 2, syncNumber: 1, ours: ours)
        #expect(u.localMaster == 2)

        // Without the other side's status: take over on the "yes", or hand over after the timeout.
        var w = TempoMasterState(localMaster: 1)
        _ = w.receiveRequest(from: 6)
        w.handedOver(to: 6)
        #expect(w.localMaster == nil && w.remoteMaster == 6 && w.syncNumber == 2)
        #expect(w.request(2) == [.request(from: 2, to: 6)])
        w.receiveResponse(from: 6, yielded: true)
        w.takeOver(2)
        #expect(w.localMaster == 2 && w.remoteMaster == nil)
        w.receiveStatus(device: 6, isMaster: true, handoffTo: 2, syncNumber: 1, ours: ours)
        #expect(w.localMaster == 2 && w.remoteMaster == nil)

        // Requests reaching a non-master are ignored; a master that vanishes is forgotten.
        #expect(u.receiveRequest(from: 2) == [])
        var v = TempoMasterState()
        v.receiveStatus(device: 4, isMaster: true, handoffTo: nil, syncNumber: 1, ours: ours)
        #expect(v.receiveRequest(from: 4) == [] && v.remoteMaster == 4)
        v.forget(4)
        #expect(v.remoteMaster == nil && v.request(1) == [] && v.localMaster == 1)
    }

    @Test func simulatorReportsDeckState() {
        var sim = DJLinkSimulator(time: 0)
        sim.update(2) { $0.synced = true; $0.vinyl = false; $0.keyShift = 2; $0.masterTempo = true }
        sim.setLoop(1, startMs: 0, endMs: 1875, active: true, at: 0) // 4 beats at 128
        let one = sim.status(of: sim.decks[0], at: 1), two = sim.status(of: sim.decks[1], at: 1)
        #expect(one.isMaster && !one.isSynced && one.isLooping && one.loopBeats == 4 && one.playState == 4)
        #expect(two.isSynced && !two.isVinyl && two.keyShiftCents == 200 && two.masterTempo && two.key == DJKey(name: "8A"))
        // A track without a beat grid: no beats on the network, beat number unknown.
        var t = sim.decks[0].track
        t.beatGrid = []
        sim.load(1, track: t, rekordboxID: 7, at: 0)
        sim.setPlaying(1, true, at: 0)
        let packets = (0..<80).flatMap { sim.packets(at: Double($0) / 40) }
        #expect(!packets.contains { if case .beat(let b) = $0, b.device == 1 { return true }; return false })
        #expect(sim.status(of: sim.decks[0], at: 1).beat == nil && sim.status(of: sim.decks[0], at: 1).beatInBar == 0)
    }

    @Test func dbserverServesWhatFotonReads() throws {
        var track = DJLinkSimulator.makeTrack("Test Rave", "Foton", bpm: 130, seconds: 240)
        track.artwork = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
        track.artworkID = 555
        let host = try DBServerHost(device: 1, queryPort: 0, port: 0)
        defer { host.stop() }
        host.setTrack(track, id: 555)
        let key = TrackKey(player: 1, slot: 3, trackType: 1, rekordboxID: 555)
        #expect(try DBServerClient.port(ip: "127.0.0.1", queryPort: host.queryPort) == host.port)
        let got = try DBServerClient.fetch(ip: "127.0.0.1", key: key, device: 3, queryPort: host.queryPort)
        #expect(got.title == "Test Rave" && got.artist == "Foton" && got.bpm == 130 && got.durationSeconds == 240 && got.key == "8A")
        #expect(got.beatGrid == track.beatGrid)
        #expect(got.artworkID == 555 && got.artwork == track.artwork)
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

@Suite struct CueLoopAndPDBTests {
    @Test func loopsWrapThePlayhead() throws {
        let track = DJLinkSimulator.makeTrack("A", "B", bpm: 120, seconds: 60)
        var sim = DJLinkSimulator(decks: [.init(number: 1, rekordboxID: 1, track: track, playing: true, positionMs: 1000)], master: 1)
        sim.setLoop(1, startMs: 1000, endMs: 3000, active: true, at: 0)
        #expect(sim.positionMs(of: 1, at: 1.5) == 2500)
        #expect(sim.positionMs(of: 1, at: 2.5) == 1500)       // 3500 wrapped back into 1000…3000
        #expect(sim.positionMs(of: 1, at: 6.25) == 1250)
        guard case .status(let s)? = sim.packets(at: 1).first else { Issue.record("status"); return }
        #expect(s.playState == 4)
        // Leaving the loop keeps the wrapped position and plays on.
        sim.setLoop(1, startMs: 1000, endMs: 3000, active: false, at: 2.5)
        #expect(sim.positionMs(of: 1, at: 4) == 3000)
        sim.setCues(1, [DJCue(hotCue: 2, isLoop: false, positionMs: 9000), DJCue(hotCue: 0, isLoop: false, positionMs: 500)])
        #expect(sim.decks[0].track.cues.map(\.positionMs) == [500, 9000])
    }

    @Test func deviceSQLStrings() {
        let short: [UInt8] = [UInt8((6 + 1) << 1 | 1)] + Array("Adonis".utf8)
        #expect(RekordboxPDB.string(short, 0) == "Adonis")
        let long: [UInt8] = [0x40, 9, 0, 0] + Array("Hello".utf8)
        #expect(RekordboxPDB.string(long, 0) == "Hello")
        let utf16: [UInt8] = [0x90, 8, 0, 0] + "Ñu".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
        #expect(RekordboxPDB.string(utf16, 0) == "Ñu")
    }

    @Test func pageRowsFollowPresenceFlags() {
        var b = [UInt8](repeating: 0, count: 1024)
        let p = 512
        b[p + 0x18] = 3          // three rows
        b[p + 0x1B] = 0x24       // data page
        let base = p + 512
        b[base - 4] = 0b101      // rows 0 and 2 present
        b[base - 6] = 0x10        // row 0 at heap + 0x10
        b[base - 10] = 0x30       // row 2 at heap + 0x30
        #expect(RekordboxPDB.rows(b, pageSize: 512, first: 1, last: 1) == [p + 0x28 + 0x10, p + 0x28 + 0x30])
    }

    @Test func libraryWithoutDatabaseFallsBackToScan() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nopdb-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let contents = RekordboxLibrary.load(root)
        #expect(!contents.fromDatabase && contents.tracks.isEmpty && contents.playlists.isEmpty)
    }
}

@Suite struct PlayStateTests {
    @Test func pausedAtCueAndEnded() {
        let track = DJLinkSimulator.makeTrack("A", "B", bpm: 120, seconds: 10)
        var sim = DJLinkSimulator(decks: [.init(number: 1, rekordboxID: 1, track: track, positionMs: 2000)], master: 1)
        func state() -> Int? {
            guard case .status(let s)? = sim.packets(at: 0).first else { return nil }
            return s.playState
        }
        #expect(state() == 5)
        sim.setCuePoint(1, 2000)
        #expect(state() == 6)
        sim.seek(1, toMs: 10_000, at: 0)
        #expect(state() == 0x11)
    }
}

@Suite struct MixerPacketTests {
    @Test func channelsOnAirRoundTrip() throws {
        let packet = DJLink.channelsOnAir([true, false, true, false])
        #expect(packet.count == 0x2D && packet[0x0A] == 0x03 && packet[0x21] == 33)
        #expect(DJLink.parseChannelsOnAir(packet) == [true, false, true, false])
        #expect(DJLink.parse(packet) == nil) // not a player packet
    }

    @Test func mixerStatusAndKeepAlive() {
        let status = DJLink.mixerStatus(bpm: 128.5, beatInBar: 3)
        #expect(status.count == 0x38 && status[0x0A] == 0x29)
        #expect(Int(status[0x2E]) << 8 | Int(status[0x2F]) == 12_850)
        #expect(status[0x37] == 3)
        let hello = DJLink.keepAlive(name: "DJM-V10", device: 33, mac: [], ip: [10, 0, 0, 2], deviceType: 2)
        #expect(hello[0x24] == 33 && hello[0x25] == 2)
        // Players ignore it: Foton keeps only devices 1–6.
        var state = DJLinkState()
        if let p = DJLink.parse(hello) { state.apply(p, at: 0) }
        #expect(state.players.isEmpty)
    }
}

@Suite struct OutputPresetTests {
    @Test func presetsRoundTripAndMatch() throws {
        var node = OutputSettings()
        node.enabled = true
        node.interface = "en7"
        node.host = "2.0.0.255"
        node.routes = (1...8).map { UniverseRoute(universe: $0, host: "2.0.0.100") }
        var depence = node
        depence.routes = []
        depence.host = "127.0.0.1"
        let presets = [OutputPreset(name: "Nodo", settings: node), OutputPreset(name: "Depence", settings: depence)]
        let decoded = try JSONDecoder().decode([OutputPreset].self, from: JSONEncoder().encode(presets))
        #expect(decoded == presets)
        #expect(decoded.first { $0.settings == depence }?.name == "Depence")
    }
}

@Suite struct MIDINewTargetsTests {
    @Test func presetGroupBackAndSpeed() throws {
        let map = MIDIMap(mappings: [
            MIDIMapping(.preset(4, 2), MIDITrigger(.note, number: 10)),
            MIDIMapping(.group(3), MIDITrigger(.note, number: 11)),
            MIDIMapping(.execBack(2), MIDITrigger(.note, number: 12)),
            MIDIMapping(.speed, MIDITrigger(.controller, number: 20)),
        ])
        #expect(map.action(for: MIDIEvent(kind: .noteOn, channel: 1, number: 10, value: 127)) == .preset(feature: 4, number: 2))
        #expect(map.action(for: MIDIEvent(kind: .noteOn, channel: 1, number: 11, value: 127)) == .group(3))
        #expect(map.action(for: MIDIEvent(kind: .noteOn, channel: 1, number: 12, value: 127)) == .back(list: 2))
        #expect(map.action(for: MIDIEvent(kind: .controlChange, channel: 1, number: 20, value: 127)) == .speed(2))
        // Old saved maps (without these targets) still decode.
        let data = try JSONEncoder().encode(map)
        #expect(try JSONDecoder().decode(MIDIMap.self, from: data) == map)
    }
}

@Suite struct VenueArrayTests {
    @Test func circleFacesOutwardAndKeepsOrder() {
        var layout = ArrayLayout()
        layout.radius = 5
        layout.center = Vec3(0, 7, 0)
        let p = layout.placements(count: 4)
        #expect(p.count == 4)
        // First upstage (−Z), then clockwise seen from above: +X, +Z, −X.
        #expect(abs(p[0].position.z + 5) < 1e-9 && abs(p[1].position.x - 5) < 1e-9)
        #expect(abs(p[2].position.z - 5) < 1e-9 && abs(p[3].position.x + 5) < 1e-9)
        #expect(p.allSatisfy { $0.position.y == 7 })
        // Outward: each fixture's front points away from the centre.
        for (position, yaw) in p {
            var f = Fixture(name: "PXL", profile: BuiltInLibrary.rgbPar, position: position)
            f.rotation = Vec3(0, yaw, 0)
            let away = simd_normalize(SIMD2(position.x, position.z))
            #expect(simd_dot(f.planFacing, away) > 0.999)
        }
        layout.facing = .inward
        let inward = layout.placements(count: 4)
        var g = Fixture(name: "x", profile: BuiltInLibrary.rgbPar, position: inward[1].position)
        g.rotation = Vec3(0, inward[1].yaw, 0)
        #expect(simd_dot(g.planFacing, SIMD2(-1, 0)) > 0.999)
    }

    @Test func arcLineAndGrid() {
        var layout = ArrayLayout()
        layout.shape = .arc
        layout.sweep = 90
        layout.radius = 2
        let arc = layout.placements(count: 3)
        #expect(abs(arc[2].position.x - 2) < 1e-9 && abs(arc[2].position.z) < 1e-9) // 0° … 90°
        layout.shape = .line
        layout.spacing = 1
        let line = layout.placements(count: 3).map(\.position.x)
        #expect(line == [-1, 0, 1])
        layout.shape = .grid
        layout.columns = 2
        let grid = layout.placements(count: 4).map { [$0.position.x, $0.position.z] }
        #expect(grid == [[-0.5, -0.5], [0.5, -0.5], [-0.5, 0.5], [0.5, 0.5]])
        #expect(ArrayLayout.normalize(270) == -90 && ArrayLayout.normalize(-180) == 180)
    }

    @Test func oldShowsGetAVenueAroundTheirStage() throws {
        let show = try JSONDecoder().decode(Show.self, from: Data(#"{"stageWidth": 10, "stageDepth": 6}"#.utf8))
        #expect(show.venue.stage?.width == 10 && show.venue.stage?.depth == 6)
        let b = show.venue.bounds
        #expect(b.minX < -5 && b.maxX > 5 && b.minZ < -3 && b.maxZ > 3)
        let again = try JSONDecoder().decode(Show.self, from: JSONEncoder().encode(show))
        #expect(again.venue == show.venue)
    }
}

@Suite struct ForwardPatchTests {
    @Test func movesForwardAndSpillsIntoNextUniverse() {
        var show = Show()
        // Universe 1 has a fixture at 1–6 and another at 400–405, with a gap in between.
        show.fixtures = [Fixture(name: "a", profile: BuiltInLibrary.rgbPar, address: 1),
                         Fixture(name: "b", profile: BuiltInLibrary.rgbPar, address: 400)]
        let slots = show.forwardPatch(footprints: [60, 60, 60], from: 1)
        // Never back into the gap: starts right after the last fixture; the next 60 channels don't fit → universe 2.
        let after = show.fixtures[1].lastAddress + 1
        #expect(slots.map(\.universe) == [1, 2, 2])
        #expect(slots.map(\.address) == [after, 1, 61])
    }

    @Test func skipsFullUniversesAndNeverSplitsAFixture() {
        var show = Show()
        var full = Fixture(name: "full", profile: BuiltInLibrary.rgbPar, universe: 2, address: 507) // 507–512
        full.universe = 2
        show.fixtures = [full]
        let slots = show.forwardPatch(footprints: [10, 10], from: 2)
        #expect(slots.map(\.universe) == [3, 3])
        #expect(slots.map(\.address) == [1, 11])
    }
}

@Suite struct MVRTests {
    @Test func crcAndZipRoundTrip() throws {
        #expect(ZipWriter.crc32(Array("123456789".utf8)) == 0xCBF4_3926)
        let zip = ZipWriter.stored(["a.txt": Data("hola".utf8), "dir/b.bin": Data([1, 2, 3])])
        let archive = try #require(ZipArchive(zip))
        #expect(archive.read("a.txt") == Data("hola".utf8) && archive.read("dir/b.bin") == Data([1, 2, 3]))
    }

    @Test func rotationsSurviveTheAxisSwap() {
        for r in [Vec3(0, 30, 0), Vec3(-90, 45, 0), Vec3(0, 0, 180), Vec3(20, -120, 10)] {
            let back = MVR.fotonRotation(MVR.mvrMatrix(r))
            let a = Spatial.orientation(r), b = Spatial.orientation(back)
            // Same orientation (quaternions may differ in sign).
            #expect(abs(abs(simd_dot(a.vector, b.vector)) - 1) < 1e-9)
        }
        // A hanging fixture in MVR points its beam down −Z: identity both ways.
        let identity = MVR.fotonRotation(simd_double3x3(1))
        #expect(identity == Vec3(0, 0, 0))
    }

    @Test func exportThenImport() throws {
        var f = Fixture(name: "PXL Curve 1", profile: BuiltInLibrary.rgbPar, universe: 3, address: 101,
                        position: Vec3(2.5, 7, -1.25), rotation: Vec3(-90, 30, 0))
        f.number = 1101
        let scene = try MVR.load(MVR.export([f]))
        let item = try #require(scene.items.first)
        #expect(item.uuid == f.id && item.name == "PXL Curve 1" && item.number == 1101)
        #expect(item.universe == 3 && item.address == 101)
        #expect(abs(item.position.x - 2.5) < 1e-6 && abs(item.position.y - 7) < 1e-6 && abs(item.position.z + 1.25) < 1e-6)
        #expect(item.gdtfSpec == MVR.specName(f.profile) && item.gdtfMode == f.mode.name)
        let a = Spatial.orientation(f.rotation), b = Spatial.orientation(item.rotation)
        #expect(abs(abs(simd_dot(a.vector, b.vector)) - 1) < 1e-6)
    }

    @Test func nestedGroupTransformsAndDottedAddresses() throws {
        let xml = """
        <GeneralSceneDescription verMajor="1" verMinor="5"><Scene><Layers><Layer name="L" uuid="5E9C1E5B-0000-4000-8000-000000000001">
        <ChildList><GroupObject name="Truss" uuid="5E9C1E5B-0000-4000-8000-000000000002">
        <Matrix>{1,0,0}{0,1,0}{0,0,1}{1000,2000,6000}</Matrix><ChildList>
        <Fixture name="Spot" uuid="5E9C1E5B-0000-4000-8000-000000000003"><Matrix>{1,0,0}{0,1,0}{0,0,1}{500,0,0}</Matrix>
        <GDTFSpec>Acme@Spot.gdtf</GDTFSpec><GDTFMode>Std</GDTFMode><Addresses><Address break="0">2.17</Address></Addresses>
        <FixtureID>7</FixtureID></Fixture></ChildList></GroupObject></ChildList></Layer></Layers></Scene></GeneralSceneDescription>
        """
        let scene = try MVR.load(ZipWriter.stored(["GeneralSceneDescription.xml": Data(xml.utf8)]))
        let item = try #require(scene.items.first)
        // Group at (1, 2, 6) m in MVR + 0.5 m in X → Foton (1.5, 6, −2).
        #expect(abs(item.position.x - 1.5) < 1e-9 && abs(item.position.y - 6) < 1e-9 && abs(item.position.z + 2) < 1e-9)
        #expect(item.universe == 2 && item.address == 17 && item.number == 7)
    }
}

@Suite struct FixtureToolsTests {
    func show() -> Show {
        var s = Show()
        s.fixtures = (1...4).map { n in
            var f = Fixture(name: "P\(n)", profile: BuiltInLibrary.rgbPar, address: 1 + (n - 1) * 10)
            f.number = n
            return f
        }
        return s
    }

    @Test func cloneCopiesCuesPresetsAndGroups() {
        var s = show()
        let ids = s.fixtures.map(\.id)
        var v = FixtureValues()
        v.values[.intensity] = 0.8
        var cue = Cue(name: "A")
        cue.values = [ids[0]: v]
        cue.order = [ids[0]]
        s.cueLists[0].cues = [cue]
        s.presets = [Preset(name: "rojo", feature: .color, values: [ids[0]: v])]
        s.groups = [FixtureGroup(name: "g", fixtureIDs: [ids[0], ids[1]])]
        s.clone(from: [ids[0]], to: [ids[2], ids[3]])
        #expect(s.cueLists[0].cues[0].values[ids[2]] == v && s.cueLists[0].cues[0].values[ids[3]] == v)
        #expect(s.cueLists[0].cues[0].order == [ids[0], ids[3], ids[2]] || s.cueLists[0].cues[0].order.count == 3)
        #expect(s.presets[0].values[ids[3]] == v)
        #expect(s.groups[0].fixtureIDs.contains(ids[2]) && s.groups[0].fixtureIDs.contains(ids[3]))
        // Without overwrite, existing data stays.
        var other = v
        other.values[.intensity] = 0.1
        s.cueLists[0].cues[0].values[ids[1]] = other
        var keep = CloneOptions()
        keep.overwrite = false
        s.clone(from: [ids[0]], to: [ids[1]], options: keep)
        #expect(s.cueLists[0].cues[0].values[ids[1]] == other)
    }

    @Test func replaceTypeKeepsPlacementAndRepatches() {
        var s = show()
        let ids = Array(s.fixtures.map(\.id).prefix(2))
        s.fixtures[0].position = Vec3(1, 2, 3)
        s.replaceType(ids, profile: BuiltInLibrary.movingSpot, modeIndex: 0, repatch: true)
        #expect(s.fixtures[0].profile == BuiltInLibrary.movingSpot && s.fixtures[0].position == Vec3(1, 2, 3))
        #expect(s.addressConflicts().isEmpty)
    }

    @Test func unpatchedDontRenderAndMultipatchCopies() {
        var a = Fixture(name: "a", profile: BuiltInLibrary.dimmer, universe: 1, address: 10)
        a.state[.intensity] = 1
        a.extraPatches = [PatchAddress(universe: 2, address: 5)]
        var b = Fixture(name: "b", profile: BuiltInLibrary.dimmer, universe: 0, address: 0)
        b.state[.intensity] = 1
        let frames = DMXRenderer.render([a, b])
        #expect(frames[1]?[9] == 255 && frames[2]?[4] == 255)
        #expect(frames[0] == nil)
        #expect(!b.isPatched)
        var s = Show()
        s.fixtures = [b, Fixture(name: "c", profile: BuiltInLibrary.dimmer, universe: 0, address: 0)]
        #expect(s.addressConflicts().isEmpty)
    }

    @Test func linkedFixturesCopyTheirLeader() {
        var design = Fixture(name: "design", profile: BuiltInLibrary.movingSpot, universe: 0, address: 0)
        design.state[.intensity] = 0.7
        design.state.pan = 40
        var real = Fixture(name: "real", profile: BuiltInLibrary.movingSpot)
        real.invertPan = true
        real.linkedTo = design.id
        var list = [design, real]
        FixtureLinks.apply(&list)
        #expect(list[1].state[.intensity] == 0.7)
        #expect(list[1].physicalPan == 40) // same physical direction despite the invert
    }

    @Test func cloneCommand() throws {
        #expect(try CommandParser.parse("clone 1 thru 4 at 11 thru 14") == [.clone(from: [1, 2, 3, 4], to: [11, 12, 13, 14])])
        #expect(try CommandParser.parse("clonar 3 en 7 + 9") == [.clone(from: [3], to: [7, 9])])
        #expect(throws: CommandError.self) { try CommandParser.parse("clone 1") }
    }
}

@Suite struct SubfixtureTests {
    /// A 3-cell moving bar: master dimmer, then per cell tilt + RGB.
    static var bar: FixtureProfile {
        var channels = [ChannelDefinition(name: "Dimmer", kind: .intensity)]
        for n in 1...3 {
            channels += [ChannelDefinition(name: "Tilt \(n)", kind: .tilt), ChannelDefinition(name: "Red \(n)", kind: .red),
                         ChannelDefinition(name: "Green \(n)", kind: .green), ChannelDefinition(name: "Blue \(n)", kind: .blue)]
        }
        return FixtureProfile(manufacturer: "Test", name: "Bar 3", tiltRange: 180, modes: [FixtureMode(name: "13ch", channels: channels)])
    }

    @Test func cellsComeFromRepeatedFunctions() {
        let mode = Self.bar.modes[0]
        #expect(mode.cellCount == 3)
        #expect(mode.cells[0] == nil && mode.cells[1] == 1 && mode.cells[5] == 2 && mode.cells[12] == 3)
        #expect(mode.cellKinds == [.tilt, .red, .green, .blue])
        #expect(BuiltInLibrary.rgbPar.modes[0].cellCount == 0)
    }

    @Test func renderUsesCellValuesAndFallsBackToTheFixture() {
        var f = Fixture(name: "b", profile: Self.bar)
        f.state[.intensity] = 1
        f.state.tilt = 0
        f.state[.red] = 0
        var cell = CellValues()
        cell.values[.red] = 1
        cell.tilt = 90
        f.state.cells[2] = cell
        let frame = DMXRenderer.render([f])[1]!
        #expect(frame[0] == 255)                   // master dimmer
        #expect(frame[1] == 128 || frame[1] == 127) // cell 1 tilt = fixture tilt (centre)
        #expect(frame[2] == 0)                     // cell 1 red = fixture red
        #expect(frame[5] == 255)                   // cell 2 tilt +90° of 180 range
        #expect(frame[6] == 255)                   // cell 2 red
    }

    @Test func cueFadesCells() {
        let f = Fixture(name: "b", profile: Self.bar)
        var target = FixtureValues()
        var c = CellValues()
        c.tilt = 60
        target.cells[3] = c
        var cue = Cue(name: "x", fade: 2, values: [f.id: target])
        cue.order = [f.id]
        var p = Playback(listID: UUID())
        p.go(to: 0, cue: cue, target: [f.id: target], visible: [f.id: f.state], modes: [f.id: f.mode], time: 0, priority: 1)
        let half = p.values(at: 1, modes: [f.id: f.mode])[f.id]?.cells[3]?.tilt ?? -1
        #expect(half > 0 && half < 60)
        #expect(p.values(at: 3, modes: [f.id: f.mode])[f.id]?.cells[3]?.tilt == 60)
    }

    @Test func perCellPhaserSpreadsAcrossCells() {
        var f = Fixture(name: "b", profile: Self.bar)
        f.state[.intensity] = 1
        var phaser = Phaser(name: "ola", fixtureIDs: [f.id], attribute: .tilt, form: .sine, size: 30)
        phaser.perCell = true
        phaser.spread = 360
        let out = Composer.compose(base: [f], programmer: Programmer(), phasers: [phaser], markers: [:], time: 0.3)
        let tilts = (1...3).map { out[0].state.cells[$0]?.tilt ?? .nan }
        #expect(tilts.allSatisfy { !$0.isNaN })
        #expect(Set(tilts.map { ($0 * 1000).rounded() }).count == 3) // each cell at its own phase
    }

    @Test func gdtfGeometryReferencesBecomeCells() throws {
        let xml = """
        <GDTF><FixtureType Name="PXL" LongName="PXL Bar 3" Manufacturer="Acme">
        <Geometries><Geometry Name="Base"><GeometryReference Name="Pixel 1" Geometry="Pixel"><Break DMXBreak="1" DMXOffset="2"/></GeometryReference>
        <GeometryReference Name="Pixel 2" Geometry="Pixel"><Break DMXBreak="1" DMXOffset="4"/></GeometryReference>
        <GeometryReference Name="Pixel 3" Geometry="Pixel"><Break DMXBreak="1" DMXOffset="6"/></GeometryReference></Geometry></Geometries>
        <DMXModes><DMXMode Name="7ch"><DMXChannels>
        <DMXChannel Offset="1" Geometry="Base"><LogicalChannel Attribute="Dimmer"><ChannelFunction DMXFrom="0/1"/></LogicalChannel></DMXChannel>
        <DMXChannel Offset="1" Geometry="Pixel"><LogicalChannel Attribute="Tilt"><ChannelFunction DMXFrom="0/1" PhysicalFrom="-90" PhysicalTo="90"/></LogicalChannel></DMXChannel>
        <DMXChannel Offset="2" Geometry="Pixel"><LogicalChannel Attribute="ColorAdd_R"><ChannelFunction DMXFrom="0/1"/></LogicalChannel></DMXChannel>
        </DMXChannels></DMXMode></DMXModes></FixtureType></GDTF>
        """
        let p = try GDTFImporter.parse(xml: Data(xml.utf8))
        let mode = p.modes[0]
        #expect(mode.channels.map(\.name) == ["Dimmer", "Tilt 1", "ColorAdd_R 1", "Tilt 2", "ColorAdd_R 2", "Tilt 3", "ColorAdd_R 3"])
        #expect(mode.cellCount == 3 && mode.cells[0] == nil && mode.cells[3] == 2)
        #expect(p.tiltRange == 180)
    }

    @Test func cellCommandsAndOldStates() throws {
        #expect(try CommandParser.parse("celda 1 thru 6") == [.cells([1, 2, 3, 4, 5, 6], odd: nil)])
        #expect(try CommandParser.parse("cell odd") == [.cells([], odd: true)])
        #expect(try CommandParser.parse("celda todas") == [.cells([], odd: nil)])
        let old = try JSONDecoder().decode(FixtureState.self, from: Data(#"{"values":{"intensity":1},"pan":0,"tilt":0,"raw":{}}"#.utf8))
        #expect(old.cells.isEmpty && old[.intensity] == 1)
        let oldValues = try JSONDecoder().decode(FixtureValues.self, from: Data(#"{"values":{},"raw":{},"presets":{}}"#.utf8))
        #expect(oldValues.cells.isEmpty)
    }
}

@Suite struct AudioReactiveTests {
    @Test func waveformColorsBecomeBands() {
        // Pure red, full height: lows only.
        let red: UInt16 = 7 << 13 | 31 << 2
        let b = AudioBands.fromWaveform([UInt16](repeating: red, count: 300), atMs: 1000)
        #expect(b.low > 0.99)
        #expect(b.mid == 0 && b.high == 0)
        #expect(b.level > 0.99)
        #expect(AudioBands.fromWaveform([], atMs: 0) == AudioBands())
        // Past the end is silence, not a crash.
        #expect(AudioBands.fromWaveform([red], atMs: 60_000) == AudioBands())
    }

    @Test func envelopeAttacksFastAndReleasesSlow() {
        var e = Envelope()
        let up = e.step(1, dt: 0.025, attack: 0, release: 1)
        #expect(up == 1)
        let after = e.step(0, dt: 0.025, attack: 0, release: 1)
        #expect(after > 0.9 && after < 1)
    }

    @Test func onsetsFireOnJumpsWithDeadTime() {
        var d = OnsetDetector()
        var hits = 0
        for i in 0..<40 { if d.step(0.1, time: Double(i) * 0.025) { hits += 1 } }
        #expect(hits == 0)
        let jump = d.step(0.9, time: 1.0)
        let again = d.step(0.95, time: 1.025) // dead time
        #expect(jump)
        #expect(!again)
    }

    @Test func linkMapsThroughThresholdAndRange() {
        var link = AudioLink(source: .low, target: .master)
        link.threshold = 0.2
        link.min = 0.2
        link.max = 1
        #expect(link.map(0.1) == 0.2)
        #expect(abs(link.map(0.6) - 0.6) < 1e-9)
        #expect(link.map(2) == 1)
    }

    @Test func reactorDrivesGroupCellsAndTriggers() {
        let a = UUID(), b = UUID()
        let group = FixtureGroup(name: "Barras", fixtureIDs: [a, b])
        var whole = AudioLink(source: .low, target: .groupDimmer(group.id, cells: []))
        whole.attack = 0
        var cells = AudioLink(source: .high, target: .groupDimmer(group.id, cells: [1, 2]))
        cells.attack = 0
        var kick = AudioLink(source: .kick, target: .blinder)
        kick.attack = 0
        var reactor = AudioReactor()
        var out = AudioReactor.Output()
        for i in 0..<20 {
            out = reactor.step(bands: AudioBands(low: 0.05, high: 0.5), links: [whole, cells, kick], groups: [group], time: Double(i) * 0.025)
        }
        #expect(!out.blinder)
        out = reactor.step(bands: AudioBands(low: 1, high: 0.5), links: [whole, cells, kick], groups: [group], time: 0.5)
        #expect(out.fixtureDimmer[a] == 1)
        #expect(out.cellDimmer[b]?[2] != nil)
        #expect(out.cellDimmer[b]?[3] == nil)
        #expect(out.blinder)
        #expect(reactor.hits.contains(.kick))
    }

    @Test func audioLinksSurviveSaveAndOldShows() throws {
        var show = Show()
        show.audioLinks = [AudioLink(source: .kick, target: .go(UUID()))]
        let data = try JSONEncoder().encode(show)
        #expect(try JSONDecoder().decode(Show.self, from: data).audioLinks == show.audioLinks)
    }
}

@Suite struct FollowEffectTests {
    /// Where a fixture's beam hits the floor plane y = 0.
    private func floorHit(_ f: Fixture) -> SIMD3<Double> {
        let dir = Spatial.beamDirection(of: f)
        let t = -f.position.y / dir.y
        return f.position.simd + dir * t
    }

    private func heads(_ n: Int) -> [Fixture] {
        (0..<n).map { i in
            Fixture(name: "S\(i)", profile: BuiltInLibrary.movingSpot, position: Vec3(Double(i) * 2 - 3, 6, -4))
        }
    }

    @Test func programmerReleaseBeatsAFollowingCue() {
        var base = Fixture(name: "S", profile: BuiltInLibrary.movingSpot, position: Vec3(0, 5, 0))
        base.follow = .marker(Marker.mainID) // the cue follows
        var programmer = Programmer()
        programmer[base.id].follow = Follow.none
        programmer[base.id].tilt = 10
        let out = Composer.compose(base: [base], programmer: programmer, phasers: [], markers: [Marker.mainID: Vec3(3, 0, 0)], time: 0)[0]
        #expect(out.follow == .none)
        #expect(out.state.tilt == 10)
    }

    @Test func flowerSpreadsPetalsEvenly() {
        let fixtures = heads(4)
        var effect = FollowEffect(name: "F", fixtureIDs: fixtures.map(\.id), marker: Marker.mainID, mode: .flower)
        effect.radius = 2
        let out = Composer.compose(base: fixtures, programmer: Programmer(), phasers: [], follows: [effect],
                                   markers: [Marker.mainID: .zero], time: 0)
        let hits = out.map(floorHit)
        for h in hits { #expect(abs(simd_length(SIMD2(h.x, h.z)) - 2) < 1e-6) }
        // Petal 0 at angle 0, petal 1 a quarter turn later.
        #expect(abs(hits[0].x - 2) < 1e-6 && abs(hits[0].z) < 1e-6)
        #expect(abs(hits[1].x) < 1e-6 && abs(hits[1].z - 2) < 1e-6)
        // Closed flower = everyone on the point.
        effect.opening = 0
        let closed = Composer.compose(base: fixtures, programmer: Programmer(), phasers: [], follows: [effect],
                                      markers: [Marker.mainID: .zero], time: 0)
        for f in closed { #expect(simd_length(floorHit(f)) < 1e-6) }
    }

    @Test func avoidLeavesThePointDark() {
        let fixtures = heads(3)
        var effect = FollowEffect(name: "E", fixtureIDs: fixtures.map(\.id), marker: Marker.mainID, mode: .avoid)
        effect.radius = 1.5
        let center = Vec3(1, 0, 2)
        let out = Composer.compose(base: fixtures, programmer: Programmer(), phasers: [], follows: [effect],
                                   markers: [Marker.mainID: center], time: 0)
        for (f, o) in zip(fixtures, out) {
            let hit = floorHit(o)
            #expect(abs(hypot(hit.x - center.x, hit.z - center.z) - 1.5) < 1e-6)
            // On the head's own side of the point.
            let toHead = SIMD2(f.position.x - center.x, f.position.z - center.z)
            #expect(simd_dot(SIMD2(hit.x - center.x, hit.z - center.z), toHead) > 0)
        }
    }

    @Test func stoppedEffectsAndOldShowsDoNothing() throws {
        let fixtures = heads(2)
        var effect = FollowEffect(name: "F", fixtureIDs: fixtures.map(\.id), marker: Marker.mainID, mode: .flower)
        effect.running = false
        let out = Composer.compose(base: fixtures, programmer: Programmer(), phasers: [], follows: [effect],
                                   markers: [Marker.mainID: .zero], time: 0)
        #expect(out.map(\.state) == fixtures.map(\.state))
        var show = Show()
        show.follows = [effect]
        let decoded = try JSONDecoder().decode(Show.self, from: JSONEncoder().encode(show))
        #expect(decoded.follows == [effect])
    }

    @Test func perCellPetalsOnATiltBar() {
        var bar = Fixture(name: "Bar", profile: BuiltInLibrary.tiltBar12, position: Vec3(0, 5, -3))
        bar.state.tilt = 0
        var effect = FollowEffect(name: "F", fixtureIDs: [bar.id], marker: Marker.mainID, mode: .flower)
        effect.perCell = true
        let out = Composer.compose(base: [bar], programmer: Programmer(), phasers: [], follows: [effect],
                                   markers: [Marker.mainID: .zero], time: 0)[0]
        let tilts = (1...bar.mode.cellCount).compactMap { out.state.cells[$0]?.tilt }
        #expect(tilts.count == bar.mode.cellCount)
        #expect(Set(tilts.map { Int($0.rounded()) }).count > 1)
    }
}

@Suite struct RigLibraryTests {
    @Test func footprintsAndCellsMatchTheMAFixtureTypes() {
        let expected: [(FixtureProfile, Int, Int)] = [
            (BuiltInLibrary.parRGBWAUV, 10, 0), (BuiltInLibrary.spotR10, 24, 0),
            (BuiltInLibrary.colorStrikeMovil, 52, 12), (BuiltInLibrary.strobeXtended, 154, 48),
        ]
        for (profile, channels, cells) in expected {
            let mode = profile.modes[0]
            #expect(mode.channels.count == channels, "\(profile.name)")
            #expect(mode.cellCount == cells, "\(profile.name)")
        }
        // The bar tilts as a whole; colors and whites are per cell.
        let strike = BuiltInLibrary.colorStrikeMovil.modes[0]
        #expect(strike.cells[0] == nil && strike.cells[1] == nil)
        #expect(strike.cellKinds == [.red, .green, .blue, .white])
        // Spot: dimmer on 23, shutter on 22, zoom 17/18.
        let spot = BuiltInLibrary.spotR10.modes[0].channels
        #expect(spot[22].kind == .intensity && spot[21].kind == .shutter && spot[16].kind == .zoom && spot[17].fineLevel == 1)
    }

    @Test func spotLightsUpAtFull() {
        var f = Fixture(name: "Spot", profile: BuiltInLibrary.spotR10, address: 1)
        f.state[.intensity] = 1
        let frame = DMXRenderer.render([f])[1]!
        #expect(frame[22] == 255) // dimmer, ch 23
        #expect(frame[21] == 255) // shutter open, ch 22
    }
}

@Suite struct DesignOpsTests {
    /// import_library replaces the show's copy of a fixture and moves its fixtures onto it (mode by name,
    /// patch kept); replace_type changes the type of the chosen fixtures.
    @Test func importLibraryAndReplaceType() throws {
        func profile(_ steps: Int) -> FixtureProfile {
            FixtureProfile(manufacturer: "Acme", name: "Beam", modes: [
                FixtureMode(name: "Basic", channels: [ChannelDefinition(name: "Dimmer", kind: .intensity)]),
                FixtureMode(name: "Std", channels: [
                    ChannelDefinition(name: "Dimmer", kind: .intensity),
                    ChannelDefinition(name: "Color1", kind: .colorWheel,
                                      ranges: (0..<steps).map { ChannelRange(start: $0 * 10, end: $0 * 10 + 9, label: "Slot \($0)") }),
                ]),
            ])
        }
        var show = Show()
        let old = profile(0)
        show.library = [old]
        var f = Fixture(name: "Beam 1", profile: old, modeIndex: 1, universe: 2, address: 101, position: Vec3(0, 6, 0))
        f.number = 7
        show.fixtures = [f]
        let fresh = profile(3)
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode([fresh]))
        let r = try DesignOps.apply(["op": "import_library", "profiles": encoded], to: &show, library: BuiltInLibrary.profiles)
        #expect(show.library.count == 1)
        #expect(show.fixtures[0].mode.name == "Std")
        #expect(show.fixtures[0].mode.channels[1].ranges.count == 3)
        #expect(show.fixtures[0].universe == 2 && show.fixtures[0].address == 101 && show.fixtures[0].number == 7)
        #expect((r["updated"] as? [[String: Any]])?.first?["fixtures"] as? [Int] == [7])

        // Without updating fixtures only the library changes.
        show.fixtures[0].profile = old
        _ = try DesignOps.apply(["op": "import_library", "profiles": encoded, "update_fixtures": false],
                                to: &show, library: BuiltInLibrary.profiles)
        #expect(show.fixtures[0].mode.channels[1].ranges.isEmpty)

        _ = try DesignOps.apply(["op": "replace_type", "fixtures": "7", "profile": "Acme Beam"], to: &show,
                                library: BuiltInLibrary.profiles + show.library)
        #expect(show.fixtures[0].mode.name == "Std" && show.fixtures[0].mode.channels[1].ranges.count == 3)
        _ = try DesignOps.apply(["op": "replace_type", "fixtures": [7], "profile": "Acme/Beam", "mode": "Basic"], to: &show,
                                library: BuiltInLibrary.profiles + show.library)
        #expect(show.fixtures[0].mode.name == "Basic")
        #expect(throws: DesignOps.Failure.self) {
            try DesignOps.apply(["op": "import_library"], to: &show, library: [])
        }
    }

    let library = BuiltInLibrary.profiles

    @Test func addsACircleOfBarsPatchedForwardAndGrouped() throws {
        var show = Show()
        show.fixtures = []
        let r = try DesignOps.apply(["op": "add_fixtures", "profile": "Color Strike Movil", "count": 28,
                                     "layout": ["shape": "circle", "center": [0, 7, 0], "radius": 6, "facing": "outward"],
                                     "group": "Círculo"], to: &show, library: library)
        #expect((r["added"] as? [Any])?.count == 28)
        #expect(show.fixtures.count == 28)
        for f in show.fixtures {
            #expect(abs(hypot(f.position.x, f.position.z) - 6) < 1e-9)
            #expect(f.position.y == 7)
        }
        // 52 ch: 9 per universe, then the next one.
        #expect(show.fixtures[8].universe == 1 && show.fixtures[9].universe == 2 && show.fixtures[9].address == 1)
        #expect(show.groups.first { $0.name == "Círculo" }?.fixtureIDs.count == 28)
        #expect(Set(show.fixtures.map(\.number)).count == 28)
    }

    @Test func selectsByRangesGroupsAndAll() throws {
        var show = Show()
        show.fixtures = []
        _ = try DesignOps.apply(["op": "add_fixtures", "profile": "Par RGBWAUV", "count": 10], to: &show, library: library)
        #expect(try DesignOps.select("1-3, 7", in: show).count == 4)
        #expect(try DesignOps.select([2, 4], in: show).count == 2)
        #expect(try DesignOps.select("all", in: show).count == 10)
        _ = try DesignOps.apply(["op": "group", "name": "Pares", "fixtures": "1-5"], to: &show, library: library)
        #expect(try DesignOps.select("group:pares", in: show).count == 5)
        #expect(throws: DesignOps.Failure.self) { try DesignOps.select("40", in: show) }
    }

    @Test func transformsPatchesVenueAndMarkers() throws {
        var show = Show()
        show.fixtures = []
        _ = try DesignOps.apply(["op": "add_fixtures", "profile": "Spot R10", "count": 4], to: &show, library: library)
        _ = try DesignOps.apply(["op": "transform", "fixtures": "1-2", "offset": [0, 0, -3], "yaw_delta": 90], to: &show, library: library)
        let moved = show.fixtures.filter { $0.number <= 2 }
        #expect(moved.allSatisfy { $0.position.z == -3 && $0.rotation.y == 90 })
        _ = try DesignOps.apply(["op": "patch", "fixtures": "all", "universe": 3, "address": 101], to: &show, library: library)
        #expect(show.fixtures.map(\.address) == [101, 125, 149, 173] && show.fixtures.allSatisfy { $0.universe == 3 })
        _ = try DesignOps.apply(["op": "venue", "width": 30, "depth": 40,
                                 "area": ["name": "Escenario", "kind": "stage", "x": 0, "z": -15, "width": 12, "depth": 8, "elevation": 1.2]],
                                to: &show, library: library)
        #expect(show.venue.width == 30 && show.venue.areas.contains { $0.name == "Escenario" && $0.elevation == 1.2 })
        _ = try DesignOps.apply(["op": "marker", "name": "DJ", "position": [0, 2.5, -14]], to: &show, library: library)
        #expect(show.markers.contains { $0.name == "DJ" && $0.spatial.center.z == -14 })
        #expect(throws: DesignOps.Failure.self) {
            try DesignOps.apply(["op": "add_fixtures", "profile": "Genérico", "count": 1], to: &show, library: library)
        }
    }
}

@Suite struct GradientAndMovementPhaserTests {
    @Test func gradientSpreadsColorsAcrossFixtures() {
        let fixtures = (0..<3).map { Fixture(name: "P\($0)", profile: BuiltInLibrary.rgbPar, position: Vec3(Double($0), 3, 0)) }
        var p = Phaser(name: "G", fixtureIDs: fixtures.map(\.id), attribute: .gradient, speed: 0, spread: 360)
        p.gradient = [GradientStop(0, 1, 0, 0), GradientStop(1, 0, 0, 1)]
        let out = Composer.compose(base: fixtures, programmer: Programmer(), phasers: [p], markers: [:], time: 0)
        // Ramp with spread 360°: phases 0, 1/3, 2/3 (seamless when it scrolls) → red, mix, mostly blue.
        #expect(out[0].state[.red] == 1 && out[0].state[.blue] == 0)
        #expect(abs(out[1].state[.red] - 2.0 / 3) < 1e-9 && abs(out[1].state[.blue] - 1.0 / 3) < 1e-9)
        #expect(out[2].state[.blue] > out[2].state[.red])
    }

    @Test func gradientUsesWhiteForPastels() {
        let f = Fixture(name: "W", profile: BuiltInLibrary.rgbwPar, modeIndex: 1)
        var p = Phaser(name: "G", fixtureIDs: [f.id], attribute: .gradient, speed: 0, spread: 0)
        p.gradient = [GradientStop(0, 1, 0.8, 0.8), GradientStop(1, 1, 0.8, 0.8)]
        let out = Composer.compose(base: [f], programmer: Programmer(), phasers: [p], markers: [:], time: 0)[0]
        #expect(abs(out.state[.white] - 0.8) < 1e-9 && abs(out.state[.red] - 0.2) < 1e-9 && out.state[.green] < 1e-9)
    }

    @Test func gradientRunsPerCell() {
        let bar = Fixture(name: "Bar", profile: BuiltInLibrary.colorStrikeMovil)
        var p = Phaser(name: "G", fixtureIDs: [bar.id], attribute: .gradient, speed: 0, spread: 360)
        p.perCell = true
        p.gradient = [GradientStop(0, 1, 0, 0), GradientStop(1, 0, 0, 1)]
        let out = Composer.compose(base: [bar], programmer: Programmer(), phasers: [p], markers: [:], time: 0)[0]
        #expect(out.state.cells[1]?.values[.red] == 1)
        #expect((out.state.cells[12]?.values[.blue] ?? 0) > 0.9)
    }

    @Test func movementPatternsDrawTheirShapes() {
        let circle = MovementPattern.circle
        #expect(abs(circle.point(0).x - 1) < 1e-9 && abs(circle.point(0.25).y - 1) < 1e-9)
        let square = MovementPattern.square
        #expect(square.point(0) == (-1, -1) && square.point(0.25) == (1, -1) && square.point(0.5) == (1, 1))
        #expect(MovementPattern.tiltSweep.point(0.3).x == 0)
        for pattern in MovementPattern.allCases {
            for i in 0..<50 {
                let pt = pattern.point(Double(i) / 50)
                #expect(abs(pt.x) <= 1 + 1e-9 && abs(pt.y) <= 1 + 1e-9, "\(pattern)")
            }
        }
    }

    @Test func movementMovesPanAndTiltAroundThePosition() {
        var f = Fixture(name: "S", profile: BuiltInLibrary.movingSpot, position: Vec3(0, 6, 0))
        f.state.pan = 10
        f.state.tilt = 20
        var p = Phaser(name: "M", fixtureIDs: [f.id], attribute: .movement, speed: 1, spread: 0)
        p.low = 30
        p.high = 15
        let start = Composer.compose(base: [f], programmer: Programmer(), phasers: [p], markers: [:], time: 0)[0]
        #expect(abs(start.state.pan - 40) < 1e-9 && abs(start.state.tilt - 20) < 1e-9)
        let quarter = Composer.compose(base: [f], programmer: Programmer(), phasers: [p], markers: [:], time: 0.25)[0]
        #expect(abs(quarter.state.pan - 10) < 1e-9 && abs(quarter.state.tilt - 35) < 1e-9)
        // Audio size shrinks both axes.
        let half = p.scaled(size: 0.5)
        #expect(half.low == 15 && half.high == 7.5)
    }

    @Test func switchingAttributeResetsRangesAndKeepsFixtures() throws {
        var p = Phaser(name: "X", fixtureIDs: [UUID()], attribute: .dimmer)
        let id = p.id
        p.change(attribute: .movement)
        #expect(p.id == id && p.fixtureIDs.count == 1 && p.low == 30 && p.high == 18)
        let back = try JSONDecoder().decode(Phaser.self, from: JSONEncoder().encode(p))
        #expect(back.pattern == .circle && back.attribute == .movement)
    }
}

@Suite struct PixelPatternTests {
    private func strobes(_ n: Int) -> [Fixture] {
        (0..<n).map { i in
            var f = Fixture(name: "S\(i)", profile: BuiltInLibrary.strobeXtended, address: 1 + 154 * i,
                            position: Vec3(Double(i) * 1.25, 1.25, -13.6))
            f.rotation = Vec3(-90, 0, 0)
            f.state[.intensity] = 1
            return f
        }
    }

    @Test func mapsRGBPixelsLeftToRight() {
        let fixtures = strobes(2)
        let effect = PixelEffect(name: "B", fixtureIDs: fixtures.map(\.id), pattern: .bars)
        let pixels = effect.pixels(fixtures)
        // 48 RGB pixels each; the 8 white zones don't add positions.
        #expect(pixels.count == 96)
        #expect(zip(pixels, pixels.dropFirst()).allSatisfy { $0.u < $1.u })
        #expect(pixels.allSatisfy { abs($0.v - 0.5) < 1e-9 })
    }

    @Test func gridColumnsMakeMultizonePanels() {
        let bar = Fixture(name: "P", profile: BuiltInLibrary.colorStrikeMovil, position: Vec3(0, 3, 0), rotation: Vec3(-90, 0, 0))
        var effect = PixelEffect(name: "G", fixtureIDs: [bar.id], pattern: .rings)
        effect.columns = 4
        let pixels = effect.pixels([bar])
        #expect(pixels.count == 12)
        #expect(Set(pixels.map { ($0.u * 1000).rounded() }).count == 4)
        #expect(Set(pixels.map { ($0.v * 1000).rounded() }).count == 3)
    }

    @Test func everyPatternStaysInRange() {
        let fixtures = strobes(3)
        for kind in PixelPatternKind.allCases {
            var effect = PixelEffect(name: "X", fixtureIDs: fixtures.map(\.id), pattern: kind)
            effect.density = 0.5
            let pixels = effect.pixels(fixtures)
            for t in stride(from: 0.0, to: 2, by: 0.37) {
                for px in pixels {
                    let v = effect.value(px, count: pixels.count, t: t)
                    #expect(v >= 0 && v <= 1, "\(kind)")
                }
            }
        }
    }

    @Test func barsLightAndDarkenPixelsOnTheWire() {
        let fixtures = strobes(1)
        var effect = PixelEffect(name: "B", fixtureIDs: fixtures.map(\.id), pattern: .bars)
        effect.output = .dimmer
        effect.scale = 1
        effect.width = 0.5
        effect.softness = 0
        effect.speed = 0
        var f = fixtures[0]
        for n in 1...48 { f.state.cells[n] = CellValues(); f.state.cells[n]!.values = [.red: 1, .green: 1, .blue: 1] }
        let out = Composer.compose(base: [f], programmer: Programmer(), phasers: [], patterns: [effect], markers: [:], time: 0)
        let frame = DMXRenderer.render(out)[1]!
        // Red of pixel n is channel 3 + 3(n − 1): pixel 12 is inside the lit half, pixel 36 outside.
        #expect(frame[2 + 11 * 3] == 255)
        #expect(frame[2 + 35 * 3] == 0)
    }

    @Test func colorPatternUsesTheGradientAndOldShowsOpen() throws {
        let fixtures = strobes(1)
        var effect = PixelEffect(name: "C", fixtureIDs: fixtures.map(\.id), pattern: .colorScroll)
        effect.gradient = [GradientStop(0, 1, 0, 0), GradientStop(1, 1, 0, 0)]
        effect.speed = 0
        let out = Composer.compose(base: fixtures, programmer: Programmer(), phasers: [], patterns: [effect], markers: [:], time: 0)[0]
        #expect(out.state.cells[10]?.values[.red] == 1 && out.state.cells[10]?.values[.green] == 0)
        var show = Show()
        show.patterns = [effect]
        let back = try JSONDecoder().decode(Show.self, from: JSONEncoder().encode(show))
        #expect(back.patterns == [effect])
        // A pattern saved with only the first fields still opens.
        let minimal = #"{"id":"\#(UUID().uuidString)","name":"V","fixtureIDs":[],"pattern":"Plasma"}"#
        #expect(try JSONDecoder().decode(PixelEffect.self, from: Data(minimal.utf8)).scale == 2)
    }
}

@Suite struct PixelViewTests {
    /// A strobe stood on its side (rotation z = 90) with its 48 pixels as an 8-column panel.
    private func rolledPanel() -> Fixture {
        Fixture(name: "S", profile: BuiltInLibrary.strobeXtended, position: Vec3(11.25, 3, 17.75), rotation: Vec3(0, 0, 90))
    }

    private func distinct(_ values: [Double]) -> Int { Set(values.map { ($0 * 1000).rounded() }).count }

    @Test func autoShowsTheGridOfARotatedPanel() {
        let f = rolledPanel()
        var effect = PixelEffect(name: "P", fixtureIDs: [f.id], pattern: .plasma)
        effect.columns = 8
        for view in [PixelView.front, .top] {
            effect.view = view
            let px = effect.pixels([f])
            #expect(min(distinct(px.map(\.u)), distinct(px.map(\.v))) == 1, "\(view) sees it edge-on")
        }
        effect.view = .auto
        let px = effect.pixels([f])
        #expect(Set([distinct(px.map(\.u)), distinct(px.map(\.v))]) == [8, 6])
        #expect(px.allSatisfy { $0.u >= -1e-9 && $0.u <= 1 + 1e-9 && $0.v >= -1e-9 && $0.v <= 1 + 1e-9 })
    }

    @Test func autoKeepsAFrontWallUpright() {
        // Two bars hung one above the other, facing the audience: left stays left, top stays top.
        var a = Fixture(name: "A", profile: BuiltInLibrary.colorStrikeMovil, position: Vec3(0, 4, 0), rotation: Vec3(-90, 0, 0))
        var b = Fixture(name: "B", profile: BuiltInLibrary.colorStrikeMovil, position: Vec3(0, 2, 0), rotation: Vec3(-90, 0, 0))
        a.number = 1
        b.number = 2
        let effect = PixelEffect(name: "W", fixtureIDs: [a.id, b.id], pattern: .bars)
        let px = effect.pixels([a, b])
        #expect(px[0].u < px[11].u)          // cell 1 left of cell 12
        #expect(px[0].v > px[12].v)          // the upper bar is higher
    }

    @Test func matrixLaysPixelsInOrder() {
        let fixtures = (0..<3).map { Fixture(name: "\($0)", profile: BuiltInLibrary.colorStrikeMovil, position: Vec3(Double($0) * 5, 3, 0)) }
        var effect = PixelEffect(name: "M", fixtureIDs: fixtures.map(\.id), pattern: .chase)
        effect.view = .matrix
        var px = effect.pixels(fixtures)
        #expect(distinct(px.map(\.u)) == 12 && distinct(px.map(\.v)) == 3) // a row per fixture
        effect.columns = 6
        px = effect.pixels(fixtures)
        #expect(distinct(px.map(\.u)) == 6 && distinct(px.map(\.v)) == 6)
        #expect(px[0].v > px[6].v) // first row on top
    }
}

@Suite struct RequesterNumberTests {
    @Test func usesAFreeNumberFirst() {
        #expect(DJLink.requesterNumber(target: 1, players: [1, 2]) == 4)
    }

    @Test func doesNotPoseUnlessAsked() {
        let full: Set<Int> = [1, 2, 3, 4]
        #expect(DJLink.requesterNumber(target: 2, players: full) == 5)
        #expect(DJLink.requesterNumber(target: 2, players: full, posing: true) == 1)
        #expect(DJLink.requesterNumber(target: 1, players: full, posing: true) == 2)
        #expect(DJLink.requesterNumber(target: 1, players: [1, 2, 3, 4, 5, 6]) == nil)
    }
}

@Suite struct R3NEBandsOSCTests {
    @Test func recognizesBandAddresses() {
        #expect(R3NEBandsOSC.slot(for: "/Band1/value") == 0)
        #expect(R3NEBandsOSC.slot(for: "/Band7/value") == 6)
        #expect(R3NEBandsOSC.slot(for: "/Level/value") == 7)
        #expect(R3NEBandsOSC.slot(for: "/Kick/value") == 8)
        #expect(R3NEBandsOSC.slot(for: "/bands/BAND3") == 2)
        #expect(R3NEBandsOSC.slot(for: "/r3ne/kick") == 8)
        #expect(R3NEBandsOSC.slot(for: "/Band8/value") == nil)
        #expect(R3NEBandsOSC.slot(for: "/foton/go") == nil)
        #expect(R3NEBandsOSC.slot(for: "/foton/executor/1/level") == nil)
    }

    @Test func sevenBandsBecomeThreeByMaximum() {
        let b = R3NEBandsOSC.bands(from: [0.2, 0.9, 0.1, 0.4, 0.3, 0.7, 0.5, 0.6, 0])
        #expect(b == AudioBands(low: Double(Float(0.9)), mid: Double(Float(0.4)),
                                high: Double(Float(0.7)), level: Double(Float(0.6))))
    }

    @Test func goesSilentAfterTimeout() {
        let input = OSCBandsInput()
        input.set(1, 0.8, now: 10)
        #expect(input.read(now: 10.1).bands.low == Double(Float(0.8)))
        #expect(input.read(now: 10.6).bands == AudioBands())
    }

    @Test func kickIsLatchedUntilRead() {
        let input = OSCBandsInput()
        input.set(8, 1, now: 0)
        input.set(8, 0, now: 0.01)   // pulse ended before the engine read
        #expect(input.read(now: 0.02).kick)
        #expect(!input.read(now: 0.03).kick)
        input.set(8, 0.9, now: 0.04)
        input.set(8, 0.95, now: 0.05) // still high: one kick, not two
        #expect(input.read(now: 0.06).kick)
        #expect(!input.read(now: 0.07).kick)
    }

    @Test func externalKickReplacesDetector() {
        var reactor = AudioReactor()
        _ = reactor.step(bands: AudioBands(low: 1), links: [], groups: [], time: 0, externalKick: false)
        #expect(!reactor.hits.contains(.kick))
        _ = reactor.step(bands: AudioBands(), links: [], groups: [], time: 0.025, externalKick: true)
        #expect(reactor.hits.contains(.kick))
    }
}

@Suite struct AbletonLinkSyncTests {
    @Test func aloneTheShowSeedsTheSession() {
        var sync = LinkTempoSync()
        #expect(sync.step(showBPM: 128, linkBPM: 120, hasPeers: false) == .push(128))
        #expect(sync.step(showBPM: 128, linkBPM: 128, hasPeers: false) == .none)
    }

    @Test func joiningASessionFollowsIt() {
        var sync = LinkTempoSync()
        #expect(sync.step(showBPM: 128, linkBPM: 122) == .adopt(122))
        #expect(sync.step(showBPM: 122, linkBPM: 122) == .none)
        #expect(sync.step(showBPM: 122, linkBPM: 124.5) == .adopt(124.5))
    }

    @Test func localChangesGoToTheSession() {
        var sync = LinkTempoSync()
        _ = sync.step(showBPM: 120, linkBPM: 120)
        #expect(sync.step(showBPM: 126, linkBPM: 120) == .push(126))   // tap / DJ Link / fader
        #expect(sync.step(showBPM: 126, linkBPM: 126) == .none)
    }

    @Test func phaseLocksToNearestBar() {
        var clock = EffectClock()
        clock.advance(by: 10, speed: 1, bpm: 60)   // 10 beats
        clock.lock(toBeat: 1.5, quantum: 4)         // phase 1.5 in the bar
        #expect(clock.beats == 9.5)
        clock.lock(toBeat: 1001.75, quantum: 4)     // beat 1001.75 → phase 1.75
        #expect(clock.beats == 9.75)
    }
}

@Suite struct PXLCurveTests {
    let head = BuiltInLibrary.pxlCurve5Head
    let bar = BuiltInLibrary.pxlCurve5Bar

    @Test func modesMatchTheDMXChart() {
        #expect(head.modes.map(\.channels.count) == [39, 24, 31, 39, 71])
        #expect(bar.modes.map(\.channels.count) == [195, 120, 155, 195, 355])
        #expect(head.modes.map(\.cellCount) == [8, 0, 0, 8, 8])
        #expect(bar.modes.map(\.cellCount) == [5, 5, 5, 5, 5])
        let standard = head.modes[0].channels
        #expect(standard[0].kind == .pan && standard[2].kind == .tilt && standard[5].kind == .control)
        #expect(standard[6].kind == .intensity && standard[13].kind == .zoom && standard[15].kind == .shutter)
        #expect(standard[17].kind == .coolWhite && standard[32].kind == .warmWhite)
        let advanced = head.modes[4].channels
        #expect(advanced[21].name == "Blanco frío 1" && advanced[25].name == "CTC celda 1" && advanced[61].name == "Strobe blanco frío")
        // Raw values are stored by name: names must be unique within a mode.
        for mode in head.modes + bar.modes {
            #expect(Set(mode.channels.map(\.name)).count == mode.channels.count, "\(mode.name)")
        }
    }

    @Test func barHeadsAreSubfixturesWithTheirOwnMotion() {
        let mode = bar.modes[0]
        // Head 3 starts at channel 79 (chart: "79 Head 3 Pan").
        #expect(mode.channels[78].name == "C3 Pan" && mode.cells[78] == 3)
        #expect(mode.channels[83].name == "C3 Reservado" && mode.channels[5].kind == .control)
        #expect(mode.cellKinds.isSuperset(of: [.pan, .tilt, .intensity, .red, .white, .zoom, .coolWhite, .warmWhite]))

        var f = Fixture(name: "PXL", profile: bar, address: 1)
        f.state.cells[2] = CellValues()
        f.state.cells[2]!.pan = 30          // full right of 60°
        f.state.cells[2]!.values[.intensity] = 1
        f.state.cells[2]!.values[.coolWhite] = 1
        let frame = DMXRenderer.render([f])[1]!
        #expect(frame[39] == 255 && frame[0] == 128)   // head 2 pan, head 1 still centered
        #expect(frame[45] == 255)                      // head 2 dimmer (ch 46)
        #expect(frame[56] == 255 && frame[57] == 0)    // head 2 cool 1 on, warm 1 off
        #expect(frame[17] == 0)                        // head 1 strobe cells stay dark
        #expect(DMXRenderer.render([f], blackout: true)[1]![56] == 0)
    }

    @Test func strobeSectionsFollowTheHeadDimmerAndMaster() {
        var f = Fixture(name: "PXL", profile: head, address: 1)
        f.state[.intensity] = 1
        f.state[.white] = 1                            // center white doesn't light the strobes
        f.state.cells[1] = CellValues()
        f.state.cells[1]!.values[.coolWhite] = 1
        let lit = DMXRenderer.render([f])[1]!
        #expect(lit[6] == 255 && lit[11] == 255 && lit[17] == 255 && lit[19] == 0)
        #expect(lit[15] == 22)                         // strobe open by default
        #expect(DMXRenderer.render([f], blackout: true)[1]![17] == 0)
        #expect(DMXRenderer.render([f], grandMaster: 0.5)[1]![17] == 128)
        f.state[.intensity] = 0
        #expect(DMXRenderer.render([f])[1]![17] == 0)
    }
}

@Suite struct GamepadMathTests {
    @Test func deadZoneAndCurve() {
        #expect(GamepadMath.shape(0.1) == 0)          // stick drift
        #expect(GamepadMath.shape(-0.15) == 0)
        #expect(GamepadMath.shape(1) == 1)
        #expect(GamepadMath.shape(-1) == -1)
        #expect(GamepadMath.shape(2) == 1)            // clamped
        let half = GamepadMath.shape(0.575)           // halfway past the dead zone → squared
        #expect(abs(half - 0.25) < 1e-9)
        #expect(GamepadMath.shape(-0.575) == -half)
    }

    @Test func deltaScalesByRateAndTime() {
        let d = GamepadMath.delta(x: 1, y: -1, rate: 120, dt: 0.5 / 60 * 2)
        #expect(abs(d.pan - 2) < 1e-9 && abs(d.tilt + 2) < 1e-9)
        // A stalled frame is capped at 0.1 s.
        #expect(GamepadMath.delta(x: 1, y: 0, rate: 120, dt: 5).pan == 12)
    }
}

@Suite struct CalibrationGuideTests {
    static func spot(yaw: Double = 0) -> Fixture {
        var f = Fixture(name: "Spot", profile: BuiltInLibrary.profiles.first { $0.name == "Cabeza móvil Spot" }!,
                        position: Vec3(0, 9, 0), rotation: Vec3(0, yaw, 0))
        f.state.tilt = 45
        return f
    }

    @Test func reversedAxesFlipOnlyTheOutput() {
        var f = Self.spot()
        var frame = [UInt8](repeating: 0, count: 512)
        DMXRenderer.write(f, into: &frame, master: 1)
        #expect(frame[2] == 170) // tilt +45 of ±135
        f.tiltReversed = true
        DMXRenderer.write(f, into: &frame, master: 1)
        #expect(frame[2] == 85)  // the real head gets −45
        // The model (visualizer, aiming) doesn't move.
        #expect(Spatial.beamDirection(of: f).z > 0.7)
        #expect(f.outputAngles(physicalPan: 10, physicalTilt: 45) == (10, -45))
        f.panReversed = true
        f.panOffset = 5
        #expect(f.outputAngles(physicalPan: 10, physicalTilt: 45) == (-5, -45))
        #expect(f.isCalibrated)
    }

    @Test func aimingStillLandsWithReversedHead() {
        var f = Self.spot()
        f.tiltReversed = true
        let angles = Spatial.aim(f, at: Vec3(0, 0, 9))!
        #expect(abs(angles.tilt - 45) < 1e-6) // the model aims normally; the output does the reversing
    }

    @Test func describesWhereTheRealBeamGoes() {
        let hung = Self.spot()
        #expect(CalibrationGuide.expectation(hung, .zero).contains("recto hacia abajo"))
        #expect(CalibrationGuide.expectation(hung, .tilt).contains("hacia el público (+z)"))
        #expect(CalibrationGuide.expectation(hung, .tilt).contains("z 9.0"))
        #expect(CalibrationGuide.expectation(hung, .pan).contains("a la derecha (+x)"))
        let turned = Self.spot(yaw: 180)
        #expect(CalibrationGuide.expectation(turned, .tilt).contains("hacia el fondo (−z)"))
        #expect(CalibrationGuide.expectation(turned, .pan).contains("a la izquierda (−x)"))
        var floor = Self.spot()
        floor.rotation = Vec3(0, 0, 180)
        #expect(CalibrationGuide.expectation(floor, .zero).contains("recto hacia arriba"))
    }
}

@Suite struct SymmetryTests {
    static func head(_ x: Double) -> Fixture {
        Fixture(name: "H\(x)", profile: BuiltInLibrary.movingSpot, position: Vec3(x, 8, 0))
    }

    @Test func leftSideOfTheGroupIsMirrored() {
        let heads = [-6, -2, 0, 2, 6].map(Self.head)
        let mirrored = Symmetry.mirroredSide(heads)
        #expect(mirrored == Set([heads[0].id, heads[1].id])) // the one in the middle isn't
        // The middle is the group's, not the stage's: a group all on stage right still has two sides.
        let right = [4, 8].map(Self.head)
        #expect(Symmetry.mirroredSide(right) == [right[0].id])
        #expect(Symmetry.mirroredSide([Self.head(3), Self.head(3)]).isEmpty)
    }

    @Test func mirrorsOnlyTheChosenAxes() {
        #expect(Symmetry.apply(pan: 10, tilt: 20, mirrored: true, mirrorPan: true, mirrorTilt: false) == (-10, 20))
        #expect(Symmetry.apply(pan: 10, tilt: 20, mirrored: true, mirrorPan: true, mirrorTilt: true) == (-10, -20))
        #expect(Symmetry.apply(pan: 10, tilt: 20, mirrored: false, mirrorPan: true, mirrorTilt: true) == (10, 20))
    }
}

@Suite struct GamepadFineTests {
    @Test func triggerScalesDownToTenTimesFiner() {
        #expect(GamepadMath.fineScale(trigger: 0) == 1)
        #expect(GamepadMath.fineScale(trigger: 0.03) == 1) // resting trigger noise
        #expect(abs(GamepadMath.fineScale(trigger: 1) - 0.1) < 1e-12)
        let half = GamepadMath.fineScale(trigger: 0.525) // half way past the dead zone
        #expect(abs(half - 0.55) < 1e-9)
        #expect(GamepadMath.fineScale(trigger: 2) == GamepadMath.fineScale(trigger: 1))
    }
}

@Suite struct GrandMA3ExportTests {
    @Test func gdtfRoundTripsThroughFotonsImporter() throws {
        for profile in [BuiltInLibrary.spotR10, BuiltInLibrary.pxlCurve5Bar, BuiltInLibrary.strobeXtended] {
            let back = try GDTFImporter.load(data: GDTFExport.gdtf(profile))
            #expect(back.name == profile.name && back.manufacturer == profile.manufacturer)
            #expect(back.modes.map(\.name) == profile.modes.map(\.name), "\(profile.name)")
            #expect(back.modes.map(\.channels.count) == profile.modes.map(\.channels.count), "\(profile.name)")
        }
        // 16-bit pan/tilt become one DMX channel with two offsets.
        let xml = GDTFExport.description(BuiltInLibrary.spotR10)
        #expect(xml.contains("Offset=\"1,2\"") && xml.contains("Attribute=\"Pan\"") && xml.contains("PhysicalFrom=\"-270\""))
        #expect(GDTFExport.typeID(BuiltInLibrary.spotR10) == GDTFExport.typeID(BuiltInLibrary.spotR10))
    }

    @Test func barHeadsGetTheirOwnAxesAndUniqueAttributes() {
        let xml = GDTFExport.description(BuiltInLibrary.pxlCurve5Bar)
        for n in 1...5 { #expect(xml.contains("<Axis Name=\"Yoke \(n)\"") && xml.contains("<Axis Name=\"Head \(n)\"")) }
        // Eight cool-white sections of one head: eight distinct geometries.
        let advanced = GDTFExport.layout(BuiltInLibrary.pxlCurve5Bar).modes[4].1
        let pairs = advanced.map { "\($0.geometry)|\($0.attribute.name)" }
        #expect(Set(pairs).count == pairs.count)
        #expect(advanced.filter { $0.attribute.name == "ColorAdd_CW" && $0.cell == 1 }.count == 8)
    }

    @Test func mvrCarriesTheGDTFs() throws {
        let f = Fixture(name: "SŌL", profile: BuiltInLibrary.spotR10, address: 1)
        let zip = try #require(ZipArchive(MVR.export([f])))
        let spec = MVR.specName(BuiltInLibrary.spotR10)
        let ascii = spec.unicodeScalars.allSatisfy { $0.isASCII }
        #expect(ascii)
        #expect(zip.read(spec) != nil && zip.read("GeneralSceneDescription.xml") != nil)
    }

    @Test func luaRecreatesGroupsCuesAndPhasers() {
        var show = Show()
        let a = Fixture(name: "A", profile: BuiltInLibrary.spotR10, address: 1)
        var b = Fixture(name: "B", profile: BuiltInLibrary.spotR10, address: 25)
        b.number = 2
        var aa = a
        aa.number = 1
        var c = Fixture(name: "C", profile: BuiltInLibrary.spotR10, address: 49)
        c.number = 3
        show.fixtures = [aa, b, c]
        show.groups = [FixtureGroup(name: "Spots", fixtureIDs: [aa.id, b.id, c.id])]
        var values = FixtureValues()
        values.values[.intensity] = 0.75
        values.pan = 20
        values.raw["Shutter"] = 255
        var cue = Cue(name: "Intro", fade: 3, values: [aa.id: values])
        cue.number = 1
        show.cueLists = [CueList(name: "Canción", cues: [cue])]
        show.phasers = [Phaser(name: "Ola", fixtureIDs: [aa.id, b.id, c.id], attribute: .dimmer, form: .sine,
                               speed: 0.5, range: 0...1, spread: 360)]
        let lua = MA3Export.lua(show, name: "prueba")
        #expect(lua.contains("C('Fixture 1 Thru 3') C('Store Group 1 /Overwrite') C('Label Group 1 \"Spots\"')"))
        #expect(lua.contains("C('Attribute \"Dimmer\" At 75')") && lua.contains("C('Attribute \"Pan\" At 20')"))
        #expect(lua.contains("Attribute \"Shutter1\" At Absolute Decimal8 255"))
        #expect(lua.contains("Store Sequence 1 Cue 1 /Overwrite") && lua.contains("Sequence 1 Cue 1 CueFade 3"))
        #expect(lua.contains("Assign Sequence 1 At Page 1.201") && lua.contains("Assign Sequence 2 At Page 1.202"))
        #expect(lua.contains("C('Step 2')") && lua.contains("At Phase 0 Thru 360") && lua.contains("At Speed Hz 0.5"))
        #expect(lua.contains("At Acceleration -100"))
    }
}

@Suite struct PatternExportTests {
    /// Two 12-cell bars, one row each in the matrix view.
    static func rig() -> [Fixture] {
        let bar = BuiltInLibrary.profiles.first { $0.name == "Barra motorizada 12 celdas" }!
        return (0..<2).map { i in
            var f = Fixture(name: "Barra \(i + 1)", profile: bar, modeIndex: 0, universe: 1, address: 1 + i * 62,
                            position: Vec3(0, 6 - Double(i), 0))
            f.number = i + 1
            return f
        }
    }

    @Test func matrixLayoutHasOneCellPerPixel() {
        let rig = Self.rig()
        var e = PixelEffect(name: "Barras", fixtureIDs: rig.map(\.id), pattern: .bars)
        e.view = .matrix
        let layout = PatternExport.layout(e, fixtures: rig)
        #expect(layout.columns == 12 && layout.rows == 2)
        #expect(layout.cells.count == 24)
        #expect(Set(layout.cells.map { $0.y * 100 + $0.x }).count == 24)
        // First fixture on top, cells left to right.
        let first = layout.cells.filter { $0.pixel.fixtureID == rig[0].id }
        #expect(first.allSatisfy { $0.y == 0 })
        #expect(first.map(\.x) == Array(0..<12))
    }

    @Test func framesMatchFotonAndLoop() {
        let rig = Self.rig()
        var e = PixelEffect(name: "Chase", fixtureIDs: rig.map(\.id), pattern: .chase)
        e.view = .matrix
        e.output = .dimmer
        e.bpmSync = true
        e.beatsPerCycle = 4
        let layout = PatternExport.layout(e, fixtures: rig)
        let t = PatternExport.cycles(e, seconds: 0.7, bpm: 128)
        #expect(abs(t - 0.7 / (4 * 60.0 / 128)) < 1e-9)
        let frame = PatternExport.frame(e, layout: layout, cycles: t)
        for cell in layout.cells {
            let expected = e.value(cell.pixel, count: layout.cells.count, t: t)
            #expect(abs(frame[cell.y * layout.columns + cell.x].0 - expected) < 1e-12)
        }
        // A one-cycle pattern loops exactly; the video length is one cycle at the show's tempo.
        let loop = PatternExport.loopCycles(e.pattern)
        let a = PatternExport.frame(e, layout: layout, cycles: 0.3)
        let b = PatternExport.frame(e, layout: layout, cycles: 0.3 + loop)
        #expect(zip(a, b).allSatisfy { abs($0.0 - $1.0) < 1e-9 })
        #expect(abs(PatternExport.duration(e, bpm: 120) - 2) < 1e-9)
        #expect(PatternExport.loopCycles(.plasma) == 10 && !PatternExport.repeatsExactly(.fire))
    }

    /// The grandMA3 script places every cell of a pattern at its grid spot (same as the video) and stores a group.
    @Test func ma3ScriptPlacesPatternCellsInTheGrid() {
        var show = Show()
        show.fixtures = Self.rig()
        var e = PixelEffect(name: "Barras", fixtureIDs: show.fixtures.map(\.id), pattern: .bars)
        e.view = .matrix
        show.patterns = [e]
        var options = MA3Export.Options()
        options.patternVideos[e.id] = "show-Barras.mp4"
        let lua = MA3Export.lua(show, name: "show", options: options)
        #expect(lua.contains("C('Grid 0/0/0') C('Fixture 1.1')"))
        #expect(lua.contains("C('Grid 11/1/0') C('Fixture 2.12')"))
        #expect(lua.contains("C('Store Group 1 /Overwrite') C('Label Group 1 \"Patrón Barras\"')"))
        #expect(lua.contains("show-Barras.mp4"))
        #expect(!lua.contains("patrón(es) de píxeles"))
        #expect(MA3Export.movementSteps(.ballyhoo) == 32 && MA3Export.movementSteps(.square) == 4)
    }

    @Test func writesAVideoWithTheCellColors() throws {
        let rig = Self.rig()
        var e = PixelEffect(name: "Color", fixtureIDs: rig.map(\.id), pattern: .colorScroll)
        e.view = .matrix
        e.output = .color
        e.gradient = [GradientStop(0, 1, 0, 0), GradientStop(1, 1, 0, 0)] // solid red
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("foton-pattern-test.mp4")
        let info = try PatternExport.writeVideo(e, fixtures: rig, bpm: 120, to: url)
        #expect(info.columns == 12 && info.rows == 2 && info.cellSize >= 8)
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try generator.copyCGImage(at: .zero, actualTime: nil)
        #expect(image.width == 12 * info.cellSize && image.height >= 2 * info.cellSize)
        // Center of the first cell is red.
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let half = Double(info.cellSize) / 2
        ctx.draw(image, in: CGRect(x: -half, y: -(Double(image.height) - half), width: Double(image.width), height: Double(image.height)))
        let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
        #expect(px[0] > 200 && px[1] < 40 && px[2] < 40)
        try? FileManager.default.removeItem(at: url)
    }
}
