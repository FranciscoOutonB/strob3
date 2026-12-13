import Foundation

/// Everything saved in a show file.
public struct Show: Codable, Sendable {
    public var fixtures: [Fixture] = []
    public var library: [FixtureProfile] = []
    public var output = OutputSettings()
    /// Stage size in meters (width X, depth Z) for the plan view.
    public var stageWidth = 12.0
    public var stageDepth = 8.0
    /// The whole room: size and zones (stage, audience, booth, trusses…). Shows from before get one built around the stage.
    public var venue = Venue.around(stageWidth: 12, stageDepth: 8)
    /// Named points heads can follow. The first one is always the main marker.
    public var markers: [Marker] = [.main()]
    public var cueLists: [CueList] = [CueList(name: "Principal")]
    public var presets: [Preset] = []
    public var groups: [FixtureGroup] = []
    public var phasers: [Phaser] = []
    /// Follow effects: groups of heads following, avoiding or opening around markers.
    public var follows: [FollowEffect] = []
    /// Pixel patterns: parametric animations over the cells of panels and bars.
    public var patterns: [PixelEffect] = []
    /// Tempo for phasers synced to the beat.
    public var bpm = 120.0
    /// Pro DJ Link time engine: tracks with timecode offsets and triggers.
    public var showlist = Showlist()
    /// Audio-reactive rules: music bands driving dimmers, executors, phasers…
    public var audioLinks: [AudioLink] = []

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case fixtures, library, output, stageWidth, stageDepth, venue, markers, cueLists, presets, groups, phasers, follows, patterns, bpm, showlist, audioLinks
    }

    /// Keys from shows saved before markers and cue lists.
    private enum LegacyKeys: String, CodingKey {
        case target, effect, effectRadius, effectSpeed, cues
    }

    /// Missing keys fall back to defaults so older show files keep opening.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        let d = Show()
        fixtures = try c.decodeIfPresent([Fixture].self, forKey: .fixtures) ?? d.fixtures
        library = try c.decodeIfPresent([FixtureProfile].self, forKey: .library) ?? d.library
        output = try c.decodeIfPresent(OutputSettings.self, forKey: .output) ?? d.output
        stageWidth = try c.decodeIfPresent(Double.self, forKey: .stageWidth) ?? d.stageWidth
        stageDepth = try c.decodeIfPresent(Double.self, forKey: .stageDepth) ?? d.stageDepth
        venue = try c.decodeIfPresent(Venue.self, forKey: .venue) ?? Venue.around(stageWidth: stageWidth, stageDepth: stageDepth)
        presets = try c.decodeIfPresent([Preset].self, forKey: .presets) ?? d.presets
        groups = try c.decodeIfPresent([FixtureGroup].self, forKey: .groups) ?? d.groups
        phasers = try c.decodeIfPresent([Phaser].self, forKey: .phasers) ?? d.phasers
        follows = try c.decodeIfPresent([FollowEffect].self, forKey: .follows) ?? []
        patterns = try c.decodeIfPresent([PixelEffect].self, forKey: .patterns) ?? []
        bpm = try c.decodeIfPresent(Double.self, forKey: .bpm) ?? d.bpm
        showlist = try c.decodeIfPresent(Showlist.self, forKey: .showlist) ?? d.showlist
        audioLinks = try c.decodeIfPresent([AudioLink].self, forKey: .audioLinks) ?? []

        if let markers = try c.decodeIfPresent([Marker].self, forKey: .markers), !markers.isEmpty {
            self.markers = markers
        } else {
            var main = Marker.main(at: try legacy.decodeIfPresent(Vec3.self, forKey: .target) ?? Vec3(0, 1.2, 0))
            main.spatial.effect = try legacy.decodeIfPresent(TargetEffect.self, forKey: .effect) ?? .none
            main.spatial.radius = try legacy.decodeIfPresent(Double.self, forKey: .effectRadius) ?? 2
            main.spatial.speed = try legacy.decodeIfPresent(Double.self, forKey: .effectSpeed) ?? 0.2
            markers = [main]
        }

        if let lists = try c.decodeIfPresent([CueList].self, forKey: .cueLists), !lists.isEmpty {
            cueLists = lists
        } else if let old = try legacy.decodeIfPresent([LegacyCue].self, forKey: .cues), !old.isEmpty {
            cueLists = [CueList(name: "Principal", cues: old.filter { !$0.wasPreset }.map(\.converted))]
            let presets = old.filter(\.wasPreset).map(\.converted)
            if !presets.isEmpty { cueLists.append(CueList(name: "Presets antiguos", cues: presets)) }
        }
        assignFixtureNumbers()
    }

    /// Gives every fixture without a number the next free one (older shows: patch order).
    public mutating func assignFixtureNumbers() {
        var used = Set(fixtures.map(\.number).filter { $0 > 0 })
        var next = 1
        for i in fixtures.indices where fixtures[i].number <= 0 {
            while used.contains(next) { next += 1 }
            fixtures[i].number = next
            used.insert(next)
        }
    }

    /// Moves a cue list (its executor) to `index` (0-based, clamped). Executors are numbered by position, so
    /// this renumbers them; cues, playbacks and links that use the list's id are unaffected.
    @discardableResult
    public mutating func moveCueList(_ id: UUID, to index: Int) -> Bool {
        guard let from = cueLists.firstIndex(where: { $0.id == id }) else { return false }
        let to = min(max(index, 0), cueLists.count - 1)
        guard from != to else { return false }
        let list = cueLists.remove(at: from)
        cueLists.insert(list, at: to)
        return true
    }

    public var nextFixtureNumber: Int { (fixtures.map(\.number).max() ?? 0) + 1 }

    /// Fixture numbers used more than once.
    public var duplicateFixtureNumbers: Set<Int> {
        var seen = Set<Int>(), dup = Set<Int>()
        for n in fixtures.map(\.number) where !seen.insert(n).inserted { dup.insert(n) }
        return dup
    }

    public var modes: [UUID: FixtureMode] {
        Dictionary(fixtures.map { ($0.id, $0.mode) }, uniquingKeysWith: { a, _ in a })
    }

    public var presetPool: [UUID: Preset] {
        Dictionary(presets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Presets of one feature, in pool order (their number is the 1-based position).
    public func presets(for feature: FeatureGroup) -> [Preset] {
        presets.filter { $0.feature == feature }
    }

    /// First address in `universe` with `footprint` free consecutive channels.
    public func nextFreeAddress(universe: Int, footprint: Int) -> Int? {
        var used = [Bool](repeating: false, count: 513)
        for f in fixtures where f.universe == universe && f.isPatched && (1...512).contains(f.address) {
            for a in f.address...max(f.address, min(f.lastAddress, 512)) { used[a] = true }
        }
        var start = 1
        while start + footprint - 1 <= 512 {
            if let clash = (start..<(start + footprint)).first(where: { used[$0] }) {
                start = clash + 1
            } else {
                return start
            }
        }
        return nil
    }

    /// Addresses for fixtures patched one after another, only ever moving forward: each starts after the
    /// highest address used in its universe, and when one doesn't fit whole it goes to the next universe
    /// (never back to gaps lower down, never split across universes).
    public func forwardPatch(footprints: [Int], from universe: Int) -> [(universe: Int, address: Int)] {
        var u = max(universe, 1)
        func nextAfterUsed(_ universe: Int) -> Int {
            (fixtures.filter { $0.universe == universe }.map(\.lastAddress).max() ?? 0) + 1
        }
        var address = nextAfterUsed(u)
        var result: [(Int, Int)] = []
        for footprint in footprints {
            let fp = min(max(footprint, 1), 512)
            if address + fp - 1 > 512 {
                u += 1
                address = nextAfterUsed(u)
                // A universe already filled up to the end: keep going up.
                while address + fp - 1 > 512 {
                    u += 1
                    address = nextAfterUsed(u)
                }
            }
            result.append((u, address))
            address += fp
        }
        return result
    }

    /// Fixtures whose channel ranges overlap another fixture in the same universe.
    public func addressConflicts() -> Set<UUID> {
        var result = Set<UUID>()
        for (i, a) in fixtures.enumerated() {
            for b in fixtures[(i + 1)...] where a.isPatched && b.isPatched && a.universe == b.universe {
                if a.address <= b.lastAddress && b.address <= a.lastAddress {
                    result.insert(a.id)
                    result.insert(b.id)
                }
            }
        }
        return result
    }
}

/// Reading and writing show files (.json / .foton), the same bytes on the Mac and the iPad.
public enum ShowFile {
    public static func decode(_ data: Data) throws -> Show {
        try JSONDecoder().decode(Show.self, from: data)
    }

    public static func encode(_ show: Show) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(show)
    }
}
