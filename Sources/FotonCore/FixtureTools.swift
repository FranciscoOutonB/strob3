import Foundation

/// What `Show.clone` copies from each source fixture to its destination.
public struct CloneOptions: Hashable, Sendable {
    public var cues = true
    public var presets = true
    public var groups = true
    public var phasers = true
    /// The fixture's default look (what it shows when nothing plays).
    public var defaultLook = true
    /// Replace what the destination already has; otherwise only fill where it has nothing.
    public var overwrite = true

    public init() {}
}

extension Show {
    /// grandMA-style clone: each destination gets the programming of the source at the same position
    /// (sources repeat if there are fewer). Returns how many cues and presets changed.
    @discardableResult
    public mutating func clone(from sources: [UUID], to destinations: [UUID], options: CloneOptions = CloneOptions()) -> Int {
        guard !sources.isEmpty, !destinations.isEmpty else { return 0 }
        let pairs = destinations.enumerated().map { (sources[$0.offset % sources.count], $0.element) }
            .filter { $0.0 != $0.1 }
        var changed = 0
        func copy(_ values: inout [UUID: FixtureValues]) -> Bool {
            var touched = false
            for (src, dst) in pairs {
                guard let v = values[src], options.overwrite || values[dst] == nil else { continue }
                values[dst] = v
                touched = true
            }
            return touched
        }
        func insertAfter(_ list: inout [UUID]) {
            for (src, dst) in pairs where list.contains(src) && !list.contains(dst) {
                list.insert(dst, at: (list.lastIndex(of: src) ?? list.count - 1) + 1)
            }
        }
        if options.cues {
            for l in cueLists.indices {
                for c in cueLists[l].cues.indices {
                    if copy(&cueLists[l].cues[c].values) {
                        changed += 1
                        insertAfter(&cueLists[l].cues[c].order)
                    }
                }
            }
        }
        if options.presets {
            for p in presets.indices where copy(&presets[p].values) { changed += 1 }
        }
        if options.groups {
            for g in groups.indices { insertAfter(&groups[g].fixtureIDs) }
        }
        if options.phasers {
            for p in phasers.indices { insertAfter(&phasers[p].fixtureIDs) }
        }
        if options.defaultLook {
            for (src, dst) in pairs {
                guard let s = fixtures.first(where: { $0.id == src }), let i = fixtures.firstIndex(where: { $0.id == dst }) else { continue }
                fixtures[i].state.values = s.state.values
                fixtures[i].state.pan = s.state.pan
                fixtures[i].state.tilt = s.state.tilt
                fixtures[i].follow = s.follow
            }
        }
        return changed
    }

    /// Changes the fixture type (profile and mode) of `ids`, keeping position, patch and programming.
    /// With `repatch`, fixtures whose new footprint no longer fits are patched forward again.
    public mutating func replaceType(_ ids: [UUID], profile: FixtureProfile, modeIndex: Int, repatch: Bool) {
        let mode = min(max(modeIndex, 0), max(profile.modes.count - 1, 0))
        for i in fixtures.indices where ids.contains(fixtures[i].id) {
            fixtures[i].profile = profile
            fixtures[i].modeIndex = mode
            // Raw channel values belong to the old fixture's channels.
            fixtures[i].state.raw = [:]
        }
        if !library.contains(where: { $0.id == profile.id }), !BuiltInLibrary.profiles.contains(profile) {
            library.append(profile)
        }
        guard repatch else { return }
        let conflicting = addressConflicts().intersection(ids)
        let moving = fixtures.filter { conflicting.contains($0.id) || ($0.isPatched && ids.contains($0.id) && $0.lastAddress > 512) }
        guard let first = moving.first else { return }
        var probe = self
        probe.fixtures.removeAll { f in moving.contains { $0.id == f.id } }
        let slots = probe.forwardPatch(footprints: moving.map(\.footprint), from: first.universe)
        for (f, slot) in zip(moving, slots) {
            guard let i = fixtures.firstIndex(where: { $0.id == f.id }) else { continue }
            fixtures[i].universe = slot.universe
            fixtures[i].address = slot.address
        }
    }
}

/// Linked fixtures copy their leader's output (by function), after cues, programmer and effects.
public enum FixtureLinks {
    public static func apply(_ fixtures: inout [Fixture]) {
        guard fixtures.contains(where: { $0.linkedTo != nil }) else { return }
        let leaders = Dictionary(fixtures.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in fixtures.indices {
            guard let id = fixtures[i].linkedTo, id != fixtures[i].id, let leader = leaders[id] else { continue }
            var state = fixtures[i].state
            for (kind, value) in leader.state.values { state.values[kind] = value }
            // Physical angles, so a follower with inverted pan/tilt still points the same way.
            let angles = fixtures[i].logicalAngles(physicalPan: leader.physicalPan, physicalTilt: leader.physicalTilt)
            state.pan = angles.pan
            state.tilt = angles.tilt
            // Raw channels only when they mean the same (same channel names).
            for (name, value) in leader.state.raw where fixtures[i].mode.channels.contains(where: { $0.name == name }) {
                state.raw[name] = value
            }
            fixtures[i].state = state
        }
    }
}
