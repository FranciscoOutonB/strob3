import FotonCore
import Testing

@Suite struct DemoShowTests {
    @Test func demoIsCompleteAndPatchedWithoutOverlaps() throws {
        let show = Show.demo()
        #expect(show.fixtures.count == 12)
        #expect(show.cueLists.map(\.cues.count) == [3, 1])
        #expect(Set(show.fixtures.map(\.number)).count == 12)
        // No two fixtures share a DMX channel.
        var used = Set<Int>()
        for f in show.fixtures {
            for ch in 0..<f.profile.modes[f.modeIndex].channels.count {
                #expect(used.insert(f.universe * 1000 + f.address + ch).inserted)
            }
        }
        // It survives a round trip through the show file (the iPad loads it that way too).
        let decoded = try ShowFile.decode(ShowFile.encode(show))
        #expect(decoded.fixtures.count == show.fixtures.count)
    }
}
