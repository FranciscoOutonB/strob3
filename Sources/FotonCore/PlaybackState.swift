import Foundation

/// Cue and sync overrides. The document stays authoritative for all other fields.
/// Arrays are cached so rendering and UI reads can share them via copy-on-write.
struct PlaybackState {
    var markers: [Marker]?
    var phasers: [Phaser]?
    var tempo: Double?

    func applying(to document: Show) -> Show {
        var live = document
        if let markers { live.markers = markers }
        if let phasers { live.phasers = phasers }
        if let tempo { live.bpm = tempo }
        return live
    }

    /// Editing starts from live values. Undo starts from document values.
    /// In both directions transfer only the fields that actually changed.
    private static func merge(before: Show, after: Show, into base: Show, fade: inout MarkerFade?) -> Show {
        var next = after
        if before.bpm == after.bpm { next.bpm = base.bpm }
        if before.phasers == after.phasers {
            next.phasers = base.phasers
        } else if before.phasers != base.phasers {
            let previous = Dictionary(before.phasers.map { ($0.id, $0.running) }, uniquingKeysWith: { a, _ in a })
            let saved = Dictionary(base.phasers.map { ($0.id, $0.running) }, uniquingKeysWith: { a, _ in a })
            for (i, p) in after.phasers.enumerated() where previous[p.id] == p.running {
                if let value = saved[p.id] { next.phasers[i].running = value }
            }
        }
        if before.markers == after.markers {
            next.markers = base.markers
        } else if fade != nil || before.markers != base.markers {
            let previous = Dictionary(before.markers.map { ($0.id, $0.spatial) }, uniquingKeysWith: { a, _ in a })
            let saved = Dictionary(base.markers.map { ($0.id, $0.spatial) }, uniquingKeysWith: { a, _ in a })
            for (i, m) in after.markers.enumerated() {
                guard let old = previous[m.id], let original = saved[m.id] else { continue }
                var spatial = m.spatial
                if spatial.center == old.center { spatial.center = original.center }
                if spatial.effect == old.effect { spatial.effect = original.effect }
                if spatial.radius == old.radius { spatial.radius = original.radius }
                if spatial.speed == old.speed { spatial.speed = original.speed }
                next.markers[i].spatial = spatial
            }
            // A manual move takes over just that marker, leaving the others in motion.
            if var active = fade {
                let unchanged = Set(after.markers.filter { previous[$0.id] == $0.spatial }.map(\.id))
                active.to = active.to.filter { unchanged.contains($0.key) }
                fade = active.to.isEmpty ? nil : active
            }
        }
        return next
    }

    mutating func commit(_ edited: Show, to document: inout Show, fade: inout MarkerFade?) {
        guard markers != nil || phasers != nil || tempo != nil else {
            document = edited
            return
        }
        let before = applying(to: document)
        document = Self.merge(before: before, after: edited, into: document, fade: &fade)
        if before.markers != edited.markers { markers = edited.markers }
        if before.phasers != edited.phasers { phasers = edited.phasers }
        if before.bpm != edited.bpm { tempo = nil }
    }

    mutating func restore(from old: Show, to new: Show, fade: inout MarkerFade?) {
        let live = Self.merge(before: old, after: new, into: applying(to: old), fade: &fade)
        markers = fade != nil || live.markers != new.markers ? live.markers : nil
        phasers = live.phasers != new.phasers ? live.phasers : nil
        if old.bpm != new.bpm { tempo = nil }
    }
}
