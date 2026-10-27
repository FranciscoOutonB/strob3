import Foundation

/// Everything saved in a show file.
public struct Show: Codable, Sendable {
    public var fixtures: [Fixture] = []
    public var library: [FixtureProfile] = []
    public var output = OutputSettings()
    public var target = Vec3(0, 1.2, 0)
    public var effect: TargetEffect = .none
    public var effectRadius = 2.0
    public var effectSpeed = 0.2
    /// Stage size in meters (width X, depth Z) for the plan view.
    public var stageWidth = 12.0
    public var stageDepth = 8.0
    public var cues: [Cue] = []
    public var groups: [FixtureGroup] = []
    public var phasers: [Phaser] = []

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case fixtures, library, output, target, effect, effectRadius, effectSpeed, stageWidth, stageDepth, cues, groups, phasers
    }

    /// Missing keys fall back to defaults so older show files keep opening.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Show()
        fixtures = try c.decodeIfPresent([Fixture].self, forKey: .fixtures) ?? d.fixtures
        library = try c.decodeIfPresent([FixtureProfile].self, forKey: .library) ?? d.library
        output = try c.decodeIfPresent(OutputSettings.self, forKey: .output) ?? d.output
        target = try c.decodeIfPresent(Vec3.self, forKey: .target) ?? d.target
        effect = try c.decodeIfPresent(TargetEffect.self, forKey: .effect) ?? d.effect
        effectRadius = try c.decodeIfPresent(Double.self, forKey: .effectRadius) ?? d.effectRadius
        effectSpeed = try c.decodeIfPresent(Double.self, forKey: .effectSpeed) ?? d.effectSpeed
        stageWidth = try c.decodeIfPresent(Double.self, forKey: .stageWidth) ?? d.stageWidth
        stageDepth = try c.decodeIfPresent(Double.self, forKey: .stageDepth) ?? d.stageDepth
        cues = try c.decodeIfPresent([Cue].self, forKey: .cues) ?? d.cues
        groups = try c.decodeIfPresent([FixtureGroup].self, forKey: .groups) ?? d.groups
        phasers = try c.decodeIfPresent([Phaser].self, forKey: .phasers) ?? d.phasers
    }

    /// First address in `universe` with `footprint` free consecutive channels.
    public func nextFreeAddress(universe: Int, footprint: Int) -> Int? {
        var used = [Bool](repeating: false, count: 513)
        for f in fixtures where f.universe == universe {
            for a in f.address...min(f.lastAddress, 512) { used[a] = true }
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

    /// Fixtures whose channel ranges overlap another fixture in the same universe.
    public func addressConflicts() -> Set<UUID> {
        var result = Set<UUID>()
        for (i, a) in fixtures.enumerated() {
            for b in fixtures[(i + 1)...] where a.universe == b.universe {
                if a.address <= b.lastAddress && b.address <= a.lastAddress {
                    result.insert(a.id)
                    result.insert(b.id)
                }
            }
        }
        return result
    }
}
