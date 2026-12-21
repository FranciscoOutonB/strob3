import Testing
@testable import FotonCore

@Suite struct RenderParityTests {
    @Test func dimmerLayoutUpdatesWhenChannelsChange() {
        let dimmer = ChannelDefinition(name: "Dimmer", kind: .intensity)
        var mode = FixtureMode(name: "Editable", channels: [dimmer])
        #expect(mode.hasMasterDimmer && !mode.hasCellDimmer)
        mode.channels.append(dimmer)
        #expect(!mode.hasMasterDimmer && mode.hasCellDimmer)
        mode.channels.removeAll()
        #expect(!mode.hasMasterDimmer && !mode.hasCellDimmer)
    }

    /// A receiver sees the last write to each channel, including overlaps and extra patches.
    @Test func sharedUniversesMatchIndividualWrites() {
        let profiles = [BuiltInLibrary.dimmer, .init(manufacturer: "Test", name: "Empty",
                        modes: [FixtureMode(name: "Empty", channels: [])]), BuiltInLibrary.rgbPar,
                        BuiltInLibrary.tiltBar12, BuiltInLibrary.movingSpot]
        var fixtures: [Fixture] = []
        for index in 0..<100 {
            var fixture = Fixture(name: "Test", profile: profiles[index % profiles.count],
                                  universe: index % 7, address: 1 + index * 23 % 512)
            fixture.state[.intensity] = Double(index) / 100
            fixture.state[.red] = 1
            fixture.state.pan = Double(index)
            fixture.extraPatches = [PatchAddress(universe: 8, address: index + 1),
                                    PatchAddress(universe: 0, address: 1)]
            fixtures.append(fixture)
        }
        for master in [0.0, 0.6, 1.0] {
            var reference: [Int: [UInt8]] = [:]
            for fixture in fixtures {
                let primary = PatchAddress(universe: fixture.universe, address: fixture.address)
                for patch in [primary] + fixture.extraPatches where patch.universe > 0 {
                    var copy = fixture
                    copy.address = patch.address
                    copy.universe = patch.universe
                    var frame = reference[patch.universe] ?? Array(repeating: UInt8(0), count: 512)
                    DMXRenderer.write(copy, into: &frame, master: master)
                    reference[patch.universe] = frame
                }
            }
            #expect(DMXRenderer.render(fixtures, grandMaster: master) == reference)
        }
    }
}
