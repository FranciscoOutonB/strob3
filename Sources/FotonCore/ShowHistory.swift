/// Undo includes the programmer, but only authored edits change the saved revision.
/// Live cue positions, tempo sync and executor state stay outside history.
public struct ShowHistory {
    public struct Snapshot {
        public let show: Show
        public let programmer: Programmer
        fileprivate let revision: UInt64
    }

    private var past: [Snapshot] = []
    private var future: [Snapshot] = []
    private var lastEdit: Double?
    private var revision: UInt64 = 0
    private var newest: UInt64 = 0
    private var saved: UInt64?

    public init(recovering: Bool = false) {
        saved = recovering ? nil : 0
    }

    public var hasUnsavedChanges: Bool { revision != saved }
    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }

    public mutating func markSaved() {
        saved = revision
        lastEdit = nil
    }

    /// Group continuous input while preserving an undo boundary at every save.
    public mutating func record(show: Show, programmer: Programmer, affectsShow: Bool, time: Double) {
        if lastEdit.map({ time - $0 > 0.5 }) ?? true {
            past.append(Snapshot(show: show, programmer: programmer, revision: revision))
            if past.count > 200 { past.removeFirst() }
            future.removeAll()
        }
        lastEdit = time
        if affectsShow {
            newest &+= 1
            revision = newest
        }
    }

    public mutating func undo(show: Show, programmer: Programmer) -> Snapshot? {
        guard let previous = past.popLast() else { return nil }
        future.append(Snapshot(show: show, programmer: programmer, revision: revision))
        revision = previous.revision
        lastEdit = nil
        return previous
    }

    public mutating func redo(show: Show, programmer: Programmer) -> Snapshot? {
        guard let next = future.popLast() else { return nil }
        past.append(Snapshot(show: show, programmer: programmer, revision: revision))
        revision = next.revision
        lastEdit = nil
        return next
    }
}
