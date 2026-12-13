import AppKit
import FotonCore
import Observation
import UniformTypeIdentifiers

/// App state: the show, the selection, playbacks and the DMX output loop.
@MainActor @Observable
final class ShowController {
    /// The show lives in unobserved storage so the 40 Hz engine doesn't redraw the whole UI.
    /// Edits made through `show` bump `structureRevision` (everything that reads `show` updates);
    /// the engine writes `storage` directly and bumps `liveRevision` at `uiRate`, which only the
    /// views that animate (plan, faders, executors) observe.
    @ObservationIgnored private var storage = Show()
    private(set) var structureRevision = 0
    private(set) var liveRevision = 0
    /// Bumped (at `uiRate`) only when the playback mix changes, e.g. during a fade. Phasers alone don't touch it,
    /// so the faders and color panel stay still while effects run.
    private(set) var mixRevision = 0
    /// Views of the whole programmer (cue chips, Clear buttons) catch up with drags here, at `uiRate`.
    /// It used to be `structureRevision`, which redrew every view that reads `show` while a fader moved.
    private(set) var programmerViewRevision = 0
    @ObservationIgnored private var mixChanged = false
    /// Bumped on every programmer / executor-level change, so the control being dragged follows the mouse
    /// at once; everything else that reads `show` catches up at `uiRate` (see `fastEdited()`).
    private(set) var programmerRevision = 0
    private(set) var levelRevision = 0
    @ObservationIgnored private var liveTicks = 0

    var show: Show {
        get {
            _ = structureRevision
            return storage
        }
        set {
            willEdit()
            storage = newValue
            structureRevision &+= 1
        }
    }

    // MARK: - Undo

    private struct Snapshot {
        var show: Show
        var programmer: Programmer
    }

    @ObservationIgnored private var undoStack: [Snapshot] = []
    @ObservationIgnored private var redoStack: [Snapshot] = []
    @ObservationIgnored private var lastCheckpoint = Date.distantPast
    @ObservationIgnored private var restoring = false
    /// Show edited since it was opened or saved.
    private(set) var hasUnsavedChanges = false
    private(set) var canUndo = false
    private(set) var canRedo = false

    static let undoLimit = 200

    /// Records the state before an edit. Edits closer than half a second (a drag, a slider) form one step.
    private func willEdit(affectsShow: Bool = true) {
        guard !restoring else { return }
        if affectsShow && !hasUnsavedChanges { hasUnsavedChanges = true }
        let now = Date()
        defer { lastCheckpoint = now }
        guard now.timeIntervalSince(lastCheckpoint) > 0.5 else { return }
        undoStack.append(Snapshot(show: storage, programmer: programmerStorage))
        if undoStack.count > Self.undoLimit { undoStack.removeFirst() }
        redoStack.removeAll()
        updateUndoFlags()
    }

    @ObservationIgnored private var pendingLiveEdit = false

    /// For continuous edits (sliders, dragging the target): the output sees the change on the next
    /// frame, while the views that read `show` refresh at `uiRate` instead of on every mouse event.
    func liveEdit(_ change: (inout Show) -> Void) {
        willEdit()
        change(&storage)
        pendingLiveEdit = true
    }

    /// A continuous edit outside the show (programmer, executor level): the views reading `show` are
    /// refreshed by the engine at `uiRate`, not on every mouse event, so dragging never stalls the engine.
    private func fastEdited() {
        pendingFastEdit = true
    }

    @ObservationIgnored private var pendingFastEdit = false
    @ObservationIgnored private var lastFastFlush = 0.0
    /// While a programmer fader or an executor level is dragged, the rest of the UI (patch list, cue bar…)
    /// catches up this often; the dragged control, the plan and the output follow every frame.
    static let fastEditFlush = 0.3

    private func updateUndoFlags() {
        if canUndo != !undoStack.isEmpty { canUndo = !undoStack.isEmpty }
        if canRedo != !redoStack.isEmpty { canRedo = !redoStack.isEmpty }
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(Snapshot(show: storage, programmer: programmerStorage))
        restore(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(Snapshot(show: storage, programmer: programmerStorage))
        restore(next)
    }

    private func restore(_ snapshot: Snapshot) {
        restoring = true
        defer { restoring = false }
        storage = snapshot.show
        programmerStorage = snapshot.programmer
        lastCheckpoint = .distantPast // the next edit always starts a new step
        let ids = Set(storage.fixtures.map(\.id))
        selection = selection.filter(ids.contains)
        hasUnsavedChanges = true
        structureRevision &+= 1
        updateUndoFlags()
    }

    private func resetUndo() {
        undoStack.removeAll()
        redoStack.removeAll()
        lastCheckpoint = .distantPast
        updateUndoFlags()
    }

    var selection: Set<UUID> = [] {
        didSet { syncSelectionOrder() }
    }
    /// Selection in the order fixtures were picked; drives phaser spread, groups and cue spread.
    private(set) var selectionOrder: [UUID] = []

    /// Operator edits on top of playback, until Clear.
    @ObservationIgnored private var programmerStorage = Programmer()
    var programmer: Programmer {
        _ = structureRevision
        _ = programmerViewRevision
        return programmerStorage
    }

    /// One fixture's programmer values, refreshed on every edit (for the control being dragged).
    func programmerValues(_ id: UUID) -> ProgrammerValues {
        _ = structureRevision
        _ = programmerRevision
        return programmerStorage[id]
    }

    /// One playback per cue list (executor).
    @ObservationIgnored private var playbacks: [UUID: Playback] = [:]
    @ObservationIgnored private var nextPriority = 1
    /// Cue list that GO, Store and the cue bar act on.
    var selectedListID: UUID?
    /// Marker moved by the plan view and the spatial bar.
    var activeMarkerID: UUID = Marker.mainID

    @ObservationIgnored private var markerFade: (from: [UUID: SpatialSnapshot], to: [UUID: SpatialSnapshot],
                                                 start: Double, fade: Double, delay: Double)?
    @ObservationIgnored private(set) var markerPositions: [UUID: Vec3] = [:]
    @ObservationIgnored private var fadingLists = Set<UUID>()

    /// What goes out: playbacks → programmer → aiming → phasers. Recomputed every engine frame.
    @ObservationIgnored private(set) var outputFixtures: [Fixture] = []
    @ObservationIgnored private var mixedFixtures: [Fixture] = []
    @ObservationIgnored private var lastStructureRevision = 0
    /// Last camera of the 3D view, for "as seen from the viewer" ordering. Starts at the default camera.
    @ObservationIgnored var viewer = ViewerFrame.looking(from: SIMD3(0, 6, 16), at: SIMD3(0, 2, 0))

    /// `outputFixtures` for SwiftUI views that animate.
    var liveFixtures: [Fixture] {
        _ = liveRevision
        return outputFixtures
    }

    var liveMarkerPositions: [UUID: Vec3] {
        _ = liveRevision
        return markerPositions
    }

    var grandMaster = 1.0
    /// Workspace drawers (rows), each split into cells. Remembered between launches.
    /// Each work mode keeps its own (like a console's stored views).
    private(set) var layout: [LayoutRow] = ShowController.loadLayout(for: ShowController.savedWorkMode) {
        didSet {
            if let data = try? JSONEncoder().encode(layout) { UserDefaults.standard.set(data, forKey: workMode.layoutKey) }
        }
    }

    /// Diseño shows everything; Show hides the patch list and the side drawer and switches to its own,
    /// lighter layout, so nothing off to the side redraws while the show runs.
    private(set) var workMode: WorkMode = ShowController.savedWorkMode

    private static var savedWorkMode: WorkMode {
        WorkMode(rawValue: UserDefaults.standard.string(forKey: "workMode") ?? "") ?? .design
    }

    func setWorkMode(_ mode: WorkMode) {
        guard mode != workMode else { return }
        workMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "workMode")
        layout = Self.loadLayout(for: mode)
        if mode == .show { sideDrawer = nil }
    }

    func toggleWorkMode() {
        setWorkMode(workMode == .show ? .design : .show)
    }

    /// Keeps the first drawer fixed on top while the rest scroll under it.
    var pinFirstRow = UserDefaults.standard.bool(forKey: "pinFirstRow") {
        didSet { UserDefaults.standard.set(pinFirstRow, forKey: "pinFirstRow") }
    }

    static let defaultLayout = [LayoutRow([.plan]), LayoutRow([.faders])]
    static let defaultShowLayout = [LayoutRow([.executors, .fx], height: 320), LayoutRow([.groups, .plan])]

    private static func loadLayout(for mode: WorkMode) -> [LayoutRow] {
        if let data = UserDefaults.standard.data(forKey: mode.layoutKey),
           let saved = try? JSONDecoder().decode([LayoutRow].self, from: data) {
            return saved
        }
        if mode == .show { return defaultShowLayout }
        // Earlier versions: the stage on top and the stacked panels below.
        let panels = (UserDefaults.standard.stringArray(forKey: "openPanels") ?? ["faders"]).compactMap(PaneKind.init)
        return [LayoutRow([.plan])] + panels.map { LayoutRow([$0]) }
    }

    func isVisible(_ kind: PaneKind) -> Bool {
        layout.contains { $0.cells.contains { $0.kind == kind } }
    }

    /// The stage view shown first in the workspace (what the toolbar picker switches).
    var primaryStage: PaneKind? {
        layout.lazy.flatMap(\.cells).first { $0.kind.isStage }?.kind
    }

    /// Switches the first stage cell to `kind`, or adds a drawer on top for it.
    func setStage(_ kind: PaneKind) {
        for r in layout.indices {
            if let c = layout[r].cells.firstIndex(where: { $0.kind.isStage }) {
                layout[r].cells[c].kind = kind
                return
            }
        }
        layout.insert(LayoutRow([kind]), at: 0)
    }

    /// Toolbar toggle: shows the panel in a new drawer at the bottom, or removes it.
    /// With ⌥ it leaves only that panel (stage views stay).
    func togglePane(_ kind: PaneKind) {
        if NSEvent.modifierFlags.contains(.option) {
            updateLayout { rows in
                for r in rows.indices { rows[r].cells.removeAll { !$0.kind.isStage } }
            }
            showPane(kind)
        } else if isVisible(kind) {
            updateLayout { rows in
                for r in rows.indices { rows[r].cells.removeAll { $0.kind == kind } }
            }
        } else {
            showPane(kind)
        }
    }

    /// Makes sure a view is somewhere in the workspace, adding a drawer at the bottom if needed.
    func showPane(_ kind: PaneKind) {
        guard !isVisible(kind) else { return }
        layout.append(LayoutRow([kind]))
    }

    func setKind(_ cellID: UUID, _ kind: PaneKind) {
        guard let (r, c) = cellIndex(cellID) else { return }
        layout[r].cells[c].kind = kind
    }

    /// Adds a cell to the right of `cellID`, showing a panel that isn't visible yet.
    func splitColumn(after cellID: UUID) {
        guard let (r, c) = cellIndex(cellID) else { return }
        layout[r].cells.insert(LayoutCell(kind: unusedPanel()), at: c + 1)
    }

    func addRow(after rowID: UUID) {
        let index = layout.firstIndex { $0.id == rowID }.map { $0 + 1 } ?? layout.count
        layout.insert(LayoutRow([unusedPanel()]), at: index)
    }

    func closeCell(_ cellID: UUID) {
        guard let (r, c) = cellIndex(cellID) else { return }
        updateLayout { $0[r].cells.remove(at: c) }
    }

    /// Moves a cell within its drawer, or into the drawer above/below (creating one past the edges).
    func moveCell(_ cellID: UUID, _ direction: MoveDirection) {
        guard let (r, c) = cellIndex(cellID) else { return }
        updateLayout { rows in
            switch direction {
            case .left where c > 0: rows[r].cells.swapAt(c, c - 1)
            case .right where c < rows[r].cells.count - 1: rows[r].cells.swapAt(c, c + 1)
            case .up, .down:
                let cell = rows[r].cells[c]
                if rows[r].cells.count == 1 && (direction == .up ? r == 0 : r == rows.count - 1) { return }
                rows[r].cells.remove(at: c)
                let target = direction == .up ? r - 1 : r + 1
                if rows.indices.contains(target) {
                    rows[target].cells.insert(cell, at: min(c, rows[target].cells.count))
                } else {
                    var row = LayoutRow([cell.kind])
                    row.cells = [cell]
                    rows.insert(row, at: direction == .up ? 0 : rows.count)
                }
            default: break
            }
        }
    }

    func setRowHeight(_ rowID: UUID, _ height: Double) {
        guard let r = layout.firstIndex(where: { $0.id == rowID }) else { return }
        layout[r].height = max(LayoutRow.minHeight, height.rounded())
    }

    func resetLayout() {
        layout = workMode == .show ? Self.defaultShowLayout : Self.defaultLayout
    }

    /// Edits the layout in one change and drops drawers left empty.
    private func updateLayout(_ edit: (inout [LayoutRow]) -> Void) {
        var rows = layout
        edit(&rows)
        rows.removeAll { $0.cells.isEmpty }
        layout = rows
    }

    private func cellIndex(_ cellID: UUID) -> (Int, Int)? {
        for (r, row) in layout.enumerated() {
            if let c = row.cells.firstIndex(where: { $0.id == cellID }) { return (r, c) }
        }
        return nil
    }

    private func unusedPanel() -> PaneKind {
        PaneKind.panels.first { !isVisible($0) } ?? .faders
    }
    /// Right-hand drawer, if open.
    var sideDrawer: SideDrawer?

    func toggleDrawer(_ drawer: SideDrawer) {
        sideDrawer = sideDrawer == drawer ? nil : drawer
    }
    /// Scales every phaser and marker movement (1 = normal).
    var speedMaster = 1.0
    @ObservationIgnored private var clock = EffectClock()
    @ObservationIgnored private var tapTempo = TapTempo()
    @ObservationIgnored private var lastTick: Double?

    /// Show tempo for displays that refresh with the engine (it may follow the DJ's master player).
    var liveBPM: Double { shownBPM }
    /// `storage.bpm` as views see it: written by the engine only when it changes, so the BPM field and
    /// labels don't redraw at UI rate.
    private(set) var shownBPM = 120.0

    /// Beat position for a blinking tempo light.
    var beatPhase: Double {
        _ = liveRevision
        return clock.beats - clock.beats.rounded(.down)
    }

    /// Registers a tap; two or more set the BPM and line effects up with the beat.
    func tap() {
        if let bpm = tapTempo.tap(at: now) {
            storage.bpm = (bpm * 10).rounded() / 10
            structureRevision &+= 1
        }
        clock.alignBeat()
    }

    func setBPM(_ bpm: Double) {
        guard bpm.isFinite else { return }
        storage.bpm = min(max(bpm, TapTempo.range.lowerBound), TapTempo.range.upperBound)
        structureRevision &+= 1
    }
    var blackout = false
    var defaultFadeTime = 2.0
    /// Last rendered frames, for the DMX monitor.
    private(set) var frames: [Int: [UInt8]] = [:]
    /// Open DMX monitors; with none, `frames` isn't refreshed (copying every universe at UI rate redraws for nothing).
    @ObservationIgnored var frameViewers = 0
    private var wantsFrames: Bool { frameViewers > 0 }
    private(set) var outputError: String?
    var fileURL: URL?
    /// Result of the last command line entry.
    private(set) var commandFeedback: (text: String, isError: Bool)?
    private(set) var commandHistory: [String] = []

    /// DMX goes out from its own thread at a fixed rate; the engine only hands it the latest frame.
    @ObservationIgnored private let pump = OutputPump()
    /// Computes every frame on its own thread from what the main thread last published.
    @ObservationIgnored private lazy var engine = LightEngine(pump: pump, startTime: startTime)
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let startTime = Date()

    static let frameRate = 40.0
    /// How often animating views refresh while the engine is moving things.
    static let uiRate = 20.0

    @ObservationIgnored private var autosaveTimer: Timer?
    @ObservationIgnored private var launched = false

    /// OSC / MIDI / Companion control.
    @ObservationIgnored let remote = RemoteControl()
    /// Xbox / extended gamepad on the XY pads and the calibration.
    let gamepad = GamepadInput()
    /// Timecode out (ArtTimeCode, MTC, LTC) and MIDI clock.
    @ObservationIgnored let sync = SyncService()
    @ObservationIgnored let abletonLink = AbletonLinkService()
    @ObservationIgnored private var linkTempo = LinkTempoSync()
    /// When the DJ Link master last set the beat (while it drives, Link only gets the tempo).
    @ObservationIgnored private var lastMasterBeat = -Double.infinity

    /// Strobe, blinder and chase on top of everything.
    var liveFX = LiveFX()
    /// Groups the live FX act on (empty = every fixture).
    var fxGroups: Set<UUID> = []
    /// Executors held at full by their Flash button, and the one soloed by Swap.
    var flashing: Set<UUID> = []
    var swapping: UUID?
    /// Presets shown while their button is held.
    var flashPresets: Set<UUID> = []
    /// Executors a Flash started from off (released again when the button is let go).
    @ObservationIgnored var flashStarted: Set<UUID> = []
    @ObservationIgnored private var dropUntilBeat = -1.0
    // Audio reactive
    @ObservationIgnored let audioInput = AudioInput()
    @ObservationIgnored private var audioReactor = AudioReactor()
    @ObservationIgnored private var audioBlinder = false
    @ObservationIgnored private var audioStrobe = false
    private(set) var audioSource = AudioSource(rawValue: UserDefaults.standard.string(forKey: "audioSource") ?? "") ?? .djlink {
        didSet { UserDefaults.standard.set(audioSource.rawValue, forKey: "audioSource") }
    }
    private(set) var audioInputDevice = UserDefaults.standard.string(forKey: "audioInputDevice") {
        didSet { UserDefaults.standard.set(audioInputDevice, forKey: "audioInputDevice") }
    }
    private(set) var audioInputError: String?
    /// Read the waveform this far ahead of the playhead, to make up for output latency.
    var audioLookaheadMs = UserDefaults.standard.object(forKey: "audioLookahead") as? Double ?? 40 {
        didSet { UserDefaults.standard.set(audioLookaheadMs, forKey: "audioLookahead") }
    }
    /// Live analysis for the meters (refreshed at UI rate).
    private(set) var liveBands = AudioBands()
    private(set) var liveHits: Set<AudioBand> = []
    private(set) var liveLinkValues: [UUID: Double] = [:]
    @ObservationIgnored private var buildUp: BeatDivision?
    @ObservationIgnored private var lastBlockKind: PhraseKind?
    @ObservationIgnored private var timecodeMs: Int?
    @ObservationIgnored private var timecodeRunning = false
    /// Pro DJ Link players and the time engine that follows them.
    @ObservationIgnored let djlink = DJLinkService()
    @ObservationIgnored private var triggerTracker = TriggerTracker()
    @ObservationIgnored private var phraseTracker = PhraseTracker()
    /// Block the time source is in, refreshed at UI rate.
    private(set) var currentBlock: SongPhrase?
    /// Time engine readout, refreshed at UI rate.
    private(set) var timecode = "--:--:--:--"
    private(set) var timeSourceDescription = "Sin player"
    private(set) var lastTrigger: String?
    @ObservationIgnored private var lastTimeSourceKey: TrackKey?

    /// Art-Net nodes found by the last poll.
    private(set) var nodes: [ArtNetNode] = []
    private(set) var discovering = false

    /// Sends an ArtPoll from the selected interface and lists the nodes that answer.
    func discoverNodes() {
        guard !discovering else { return }
        let settings = storage.output
        let iface = settings.interface.flatMap { name in NetworkInterface.list().first { $0.name == name } }
        let broadcast = iface?.broadcast ?? (settings.host.hasSuffix(".255") ? settings.host : "255.255.255.255")
        discovering = true
        Task.detached {
            // With "Automática" the poll goes out of every interface, not just the main one.
            let found = settings.interface == nil
                ? ArtNetPoll.discoverEverywhere(timeout: 2)
                : ArtNetPoll.discover(interface: settings.interface, broadcast: broadcast, timeout: 2)
            await MainActor.run {
                self.nodes = found
                self.discovering = false
            }
        }
    }

    // MARK: Output presets (app-wide, not per show)

    private(set) var outputPresets: [OutputPreset] = {
        guard let data = UserDefaults.standard.data(forKey: "outputPresets"),
              let saved = try? JSONDecoder().decode([OutputPreset].self, from: data) else { return [] }
        return saved
    }() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(outputPresets), forKey: "outputPresets") }
    }

    /// The saved setup that matches the current output exactly, if any.
    var currentOutputPreset: OutputPreset? {
        let current = show.output
        return outputPresets.first { $0.settings == current }
    }

    func saveOutputPreset(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        if let i = outputPresets.firstIndex(where: { $0.name == trimmed }) {
            outputPresets[i].settings = show.output
        } else {
            outputPresets.append(OutputPreset(name: trimmed, settings: show.output))
        }
    }

    func applyOutputPreset(_ id: UUID) {
        guard let preset = outputPresets.first(where: { $0.id == id }) else { return }
        show.output = preset.settings
        nodes = []
    }

    func updateOutputPreset(_ id: UUID) {
        guard let i = outputPresets.firstIndex(where: { $0.id == id }) else { return }
        outputPresets[i].settings = show.output
    }

    func renameOutputPreset(_ id: UUID, to name: String) {
        guard let i = outputPresets.firstIndex(where: { $0.id == id }), !name.isEmpty else { return }
        outputPresets[i].name = name
    }

    func deleteOutputPreset(_ id: UUID) {
        outputPresets.removeAll { $0.id == id }
    }

    /// Sends `universe` to a specific IP (empty host removes the route).
    func setRoute(universe: Int, host: String) {
        show.output.routes.removeAll { $0.universe == universe }
        if !host.isEmpty { show.output.routes.append(UniverseRoute(universe: universe, host: host)) }
        show.output.routes.sort { $0.universe < $1.universe }
    }

    /// App universe that carries an Art-Net port-address, given the offset setting.
    func appUniverse(forPortAddress address: Int) -> Int {
        address + 1 - storage.output.artNetOffset
    }

    init() {
        // Common modes: the engine keeps running while a slider or the plan is being dragged.
        let uiTimer = Timer(timeInterval: 1 / Self.frameRate, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        uiTimer.tolerance = 0.002
        RunLoop.main.add(uiTimer, forMode: .common)
        timer = uiTimer
        pump.onError = { [weak self] error in
            DispatchQueue.main.async { if self?.outputError != error { self?.outputError = error } }
        }
        pump.start(rate: Self.frameRate)
        engine.start(rate: Self.frameRate)
        designServer.controller = self
        designServer.start()
        autosaveTimer = Timer.scheduledTimer(withTimeInterval: Self.autosaveInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.autosave() }
        }
    }

    private var now: Double { Date().timeIntervalSince(startTime) }

    var allProfiles: [FixtureProfile] {
        var seen = Set<String>()
        return (BuiltInLibrary.profiles + show.library).filter { seen.insert($0.id).inserted }
    }

    var selectedFixtures: [Fixture] {
        let fixtures = show.fixtures
        return selectionOrder.compactMap { id in fixtures.first { $0.id == id } }
    }

    private func syncSelectionOrder() {
        var order = selectionOrder.filter { selection.contains($0) }
        let added = selection.subtracting(order)
        order += storage.fixtures.map(\.id).filter { added.contains($0) }
        if order != selectionOrder { selectionOrder = order }
    }

    private func select(_ ids: [UUID], add: Bool = false) {
        if add {
            let order = selectionOrder + ids.filter { !selection.contains($0) }
            selection.formUnion(ids)
            selectionOrder = order
        } else {
            selection = Set(ids)
            selectionOrder = ids
        }
    }

    // MARK: - Engine

    private func tick() {
        let time = now
        var moved = false
        clock.advance(by: min(max(time - (lastTick ?? time), 0), 0.25), speed: speedMaster, bpm: storage.bpm)
        lastTick = time
        syncAbletonLink(time: time)

        if let mf = markerFade {
            let x = mf.fade > 0 ? min(max((time - mf.start - mf.delay) / mf.fade, 0), 1) : (time - mf.start >= mf.delay ? 1 : 0)
            let p = x * x * (3 - 2 * x)
            for (id, target) in mf.to {
                guard let i = storage.markers.firstIndex(where: { $0.id == id }), let from = mf.from[id] else { continue }
                storage.markers[i].spatial = from.interpolated(to: target, p)
            }
            moved = true
            if x >= 1 {
                markerFade = nil
                structureRevision &+= 1
            }
        }
        markerPositions = Dictionary(storage.markers.map { ($0.id, $0.spatial.position(time: clock.seconds)) },
                                     uniquingKeysWith: { a, _ in a })
        if storage.markers.contains(where: { $0.spatial.effect != .none }) { moved = true }

        runTimeEngine(uiFrame: liveTicks % 4 == 0)
        let audio = runAudio(time: time, uiFrame: liveTicks % 2 == 0)
        let mixing = LiveMix.playbacks(Array(playbacks.values), audio: audio, flashing: flashing, swapping: swapping)
        let phasers = LiveMix.phasers(storage.phasers, audio: audio)
        // The frame itself is computed by the engine thread; this hands it the state as of now.
        engine.publish(engineInput(time: time, playbacks: mixing, phasers: phasers, audio: audio))
        let result = engine.latest
        let composed = result.composed
        if result.mixed != mixedFixtures {
            mixedFixtures = result.mixed
            mixChanged = true
        }
        moved = composed != outputFixtures || moved
        outputFixtures = composed
        let rendered = result.frames
        sync.update(ms: timecodeMs, running: timecodeRunning, rate: storage.showlist.rate,
                    beats: clock.beats, bpm: storage.bpm, output: storage.output)

        // A list finishing its fade changes what the cue bar shows.
        let fading = Set(playbacks.values.filter { $0.isFading(at: time) }.map(\.listID))
        let fadeEnded = !fadingLists.subtracting(fading).isEmpty
        fadingLists = fading

        liveTicks &+= 1
        let uiFrame = liveTicks % max(Int(Self.frameRate / Self.uiRate), 1) == 0
        let edited = structureRevision != lastStructureRevision
        lastStructureRevision = structureRevision
        if fadeEnded {
            structureRevision &+= 1
        } else if (moved || !fading.isEmpty) && (uiFrame || edited) {
            liveRevision &+= 1
        }
        if uiFrame && storage.bpm != shownBPM { shownBPM = storage.bpm }
        if uiFrame && mixChanged {
            mixChanged = false
            mixRevision &+= 1
        }
        if uiFrame && wantsFrames && frames != rendered { frames = rendered }
        if pendingLiveEdit && uiFrame {
            pendingLiveEdit = false
            pendingFastEdit = false
            lastFastFlush = time
            structureRevision &+= 1
        } else if pendingFastEdit && time - lastFastFlush >= Self.fastEditFlush {
            pendingFastEdit = false
            lastFastFlush = time
            programmerViewRevision &+= 1
        }
    }

    // MARK: - Time engine (Pro DJ Link)

    /// The player that drives timecode and triggers.
    var timeSourcePlayer: DJPlayer? {
        _ = djlink.trackRevision
        let players = djlink.state.players
        switch storage.showlist.source {
        case .master: return players.values.first { $0.isMaster } ?? players.values.first { $0.isPlaying && $0.isOnAir }
        case .player(let n): return players[n]
        }
    }

    private func runTimeEngine(uiFrame: Bool) {
        guard djlink.isActive else {
            timecodeMs = nil
            return
        }
        djlink.tick()
        let player = timeSourcePlayer
        let position = player?.positionMs(at: djlink.now)
        let track = player.flatMap { storage.showlist.track(for: $0.metadata, rekordboxID: $0.status?.rekordboxID) }
        timecodeMs = position.map { (track?.offsetMs ?? 0) + $0 }
        timecodeRunning = player?.isPlaying == true
        updatePhraseFX(block: position.flatMap { player?.metadata?.structure?.phrase(at: $0) }, position: position,
                       playing: timecodeRunning)
        if storage.showlist.triggersEnabled {
            for trigger in triggerTracker.update(track: track, positionMs: position) {
                runCommand(trigger.command)
                lastTrigger = "\(trigger.name) → \(trigger.command)"
            }
        } else {
            _ = triggerTracker.update(track: nil, positionMs: nil)
        }
        let structure = player?.metadata?.structure
        if storage.showlist.blocksEnabled {
            let events = phraseTracker.update(key: player?.trackKey, structure: structure, positionMs: position,
                                              rules: storage.showlist.phraseRules, assignments: track?.blockAssignments ?? [:])
            for event in events {
                runCommand(event.command)
                lastTrigger = (event.isFill ? "Fill de \(event.phrase.name)" : event.phrase.name) + " → \(event.command)"
            }
        } else {
            _ = phraseTracker.update(key: nil, structure: nil, positionMs: nil, rules: [], assignments: [:])
        }
        guard uiFrame else { return }
        let block = position.flatMap { structure?.phrase(at: $0) }
        if block != currentBlock { currentBlock = block }
        let text = position.map { storage.showlist.rate.format((track?.offsetMs ?? 0) + $0) } ?? "--:--:--:--"
        if text != timecode { timecode = text }
        let description = player.map { p in
            let title = p.metadata?.title ?? "track \(p.status?.rekordboxID ?? 0)"
            return "Player \(p.number) · \(title)" + (track == nil ? " (no está en la showlist)" : "")
        } ?? "Sin player"
        if description != timeSourceDescription { timeSourceDescription = description }
        if player?.trackKey != lastTimeSourceKey {
            lastTimeSourceKey = player?.trackKey
            structureRevision &+= 1 // the showlist panel follows the playing track
        }
    }

    /// Automatic build-up strobe during "Up" blocks and a blinder hit when the drop ("Chorus") lands.
    private func updatePhraseFX(block: SongPhrase?, position: Int?, playing: Bool) {
        let list = storage.showlist
        if list.autoBuildUp, playing, let b = block, b.kind == .up, let pos = position, b.endMs > b.startMs {
            buildUp = LiveFX.buildUpDivision(progress: Double(pos - b.startMs) / Double(b.endMs - b.startMs))
        } else {
            buildUp = nil
        }
        if list.autoDrop, playing, block?.kind == .chorus, let last = lastBlockKind, last != .chorus {
            dropUntilBeat = clock.beats + 1
        }
        lastBlockKind = block?.kind
    }

    /// Snapshot of everything the engine needs for its next frames.
    private func engineInput(time: Double, playbacks: [Playback], phasers: [Phaser],
                             audio: AudioReactor.Output?) -> EngineInput {
        let speed = speedMaster
        let fx = LiveMix.effects(liveFX, buildUp: buildUp, audioStrobe: audioStrobe,
                                 blinder: clock.beats < dropUntilBeat || audioBlinder)
        let pool = storage.presetPool
        var input = EngineInput()
        input.refTime = time
        input.seconds = clock.seconds
        input.beats = clock.beats
        input.secondsRate = speed
        input.beatsRate = speed * storage.bpm / 60
        input.fixtures = storage.fixtures
        input.playbacks = playbacks
        input.programmer = programmerStorage
        input.presets = pool
        input.phasers = phasers
        input.follows = storage.follows
        input.patterns = storage.patterns
        input.markers = storage.markers
        input.audio = audio
        input.highlight = highlight ? selection : []
        input.flashValues = LiveMix.flashValues(flashPresets, pool: pool)
        input.liveFX = scoped(fx)
        input.grandMaster = grandMaster * (audio?.master ?? 1)
        input.blackout = blackout
        input.output = storage.output
        return input
    }

    // MARK: Audio reactive

    /// Where the music analysis comes from.
    enum AudioSource: String, CaseIterable {
        case djlink = "DJ Link (waveform)"
        case input = "Entrada de audio"
        case osc = "R3NE Bands (OSC)"
    }

    /// Bands from the time-source player's waveform (slightly ahead of the playhead), the audio input,
    /// or the R3NE Bands plugin over OSC.
    private func runAudio(time: Double, uiFrame: Bool) -> AudioReactor.Output? {
        let links = storage.audioLinks
        let bands: AudioBands
        var externalKick: Bool?
        switch audioSource {
        case .djlink:
            if let player = timeSourcePlayer, player.isPlaying, let wave = player.metadata?.colorWaveform,
               let position = player.positionMs(at: djlink.now) {
                bands = AudioBands.fromWaveform(wave, atMs: Double(position) + audioLookaheadMs)
            } else {
                bands = AudioBands()
            }
        case .input:
            bands = audioInput.bands
        case .osc:
            (bands, externalKick) = remote.oscBands.read()
        }
        let out = audioReactor.step(bands: bands, links: links, groups: storage.groups, time: time,
                                    externalKick: externalKick)
        audioBlinder = out.blinder
        audioStrobe = out.strobe
        for list in out.go { go(list: list) }
        if uiFrame {
            liveBands = bands
            liveHits = audioReactor.hits
            liveLinkValues = out.linkValues
        }
        return links.isEmpty ? nil : out
    }

    /// Dimmer multipliers from audio links, on whole fixtures or single cells.
    nonisolated static func applyAudioDimmers(_ out: AudioReactor.Output, to fixtures: inout [Fixture]) {
        out.applyDimmers(to: &fixtures)
    }

    func setAudioSource(_ source: AudioSource) {
        audioSource = source
        if source == .input { audioInput.start(deviceUID: audioInputDevice) } else { audioInput.stop() }
        audioInputError = audioInput.error
    }

    func setAudioInputDevice(_ uid: String?) {
        audioInputDevice = uid
        if audioSource == .input { setAudioSource(.input) }
    }

    func addAudioLink(_ link: AudioLink) { show.audioLinks.append(link) }

    func updateAudioLink(_ id: UUID, _ change: (inout AudioLink) -> Void) {
        guard let i = show.audioLinks.firstIndex(where: { $0.id == id }) else { return }
        change(&show.audioLinks[i])
    }

    func deleteAudioLink(_ id: UUID) { show.audioLinks.removeAll { $0.id == id } }

    /// Incoming MIDI clock: follows its tempo and beat when enabled.
    /// Shares tempo and phase with the Ableton Link session. A local tempo change goes to the session;
    /// otherwise the show follows it. The beat phase follows Link unless the DJ Link master drives it.
    private func syncAbletonLink(time: Double) {
        guard let link = abletonLink.sample() else {
            linkTempo.reset()
            return
        }
        switch linkTempo.step(showBPM: storage.bpm, linkBPM: link.bpm, hasPeers: abletonLink.peers > 0) {
        case .adopt(let bpm): storage.bpm = bpm
        case .push(let bpm): abletonLink.setTempo(bpm)
        case .none: break
        }
        guard abletonLink.peers > 0, time - lastMasterBeat > 2 else { return }
        clock.lock(toBeat: link.beat, quantum: 4)
    }

    func midiClock(bpm: Double?, beat: Bool, running: Bool) {
        sync.clockIncoming(bpm: running ? bpm ?? sync.incomingClockBPM : nil)
        guard sync.midiClockIn, running else { return }
        if let bpm { storage.bpm = (bpm * 10).rounded() / 10 }
        if beat { clock.alignBeat() }
    }

    /// Whether a controller button mapped to `target` should be lit.
    func isLit(_ target: MIDITarget) -> Bool {
        func active(_ n: Int) -> Bool { listID(number: n).map { cueIndex(of: $0) != nil } ?? false }
        switch target {
        case .go: return selectedList.map { cueIndex(of: $0.id) != nil } ?? false
        case .tap: return clock.beats - clock.beats.rounded(.down) < 0.25
        case .blackout: return blackout
        case .highlight: return highlight
        case .execGo(let n): return active(n)
        case .execFlash(let n): return listID(number: n).map { flashing.contains($0) } ?? false
        case .strobe: return liveFX.strobe != nil
        case .blinder: return liveFX.blinder
        case .chase: return liveFX.chase != nil
        case .pulse: return liveFX.pulse != nil
        case .sparkle: return liveFX.sparkle != nil
        case .kill: return liveFX.kill
        case .colorFlash(let c): return liveFX.colorFlash == c
        case .preset(let f, let n):
            guard let group = FeatureGroup(number: f) else { return false }
            let pool = storage.presets(for: group)
            guard pool.indices.contains(n - 1) else { return false }
            let id = pool[n - 1].id
            return programmer.entries.values.contains { $0.presets[group] == id }
        case .back, .off, .clear, .master, .execLevel, .execOff, .execBack, .group, .speed: return false
        }
    }

    /// Showlist entry of what the time source is playing.
    var currentShowTrack: ShowTrack? {
        guard let p = timeSourcePlayer else { return nil }
        return show.showlist.track(for: p.metadata, rekordboxID: p.status?.rekordboxID)
    }

    /// Adds the time source's track to the showlist with its own timecode hour.
    @discardableResult
    func addCurrentTrackToShowlist() -> ShowTrack? {
        guard let p = timeSourcePlayer, currentShowTrack == nil else { return currentShowTrack }
        var track = ShowTrack(title: p.metadata?.title ?? "", artist: p.metadata?.artist ?? "",
                              rekordboxID: p.status?.rekordboxID, offsetMs: show.showlist.nextOffsetMs)
        if track.title.isEmpty { track.title = "Track \(p.status?.rekordboxID ?? 0)" }
        show.showlist.tracks.append(track)
        return track
    }

    func updateShowTrack(_ id: UUID, _ change: (inout ShowTrack) -> Void) {
        guard let i = show.showlist.tracks.firstIndex(where: { $0.id == id }) else { return }
        change(&show.showlist.tracks[i])
    }

    func deleteShowTrack(_ id: UUID) {
        show.showlist.tracks.removeAll { $0.id == id }
    }

    /// Trigger at the time source's current position.
    func addTriggerHere(command: String = "go") {
        guard let track = addCurrentTrackToShowlist(), let p = timeSourcePlayer,
              let position = p.positionMs(at: djlink.now) else { return }
        updateShowTrack(track.id) {
            $0.triggers.append(TrackTrigger(name: "Trigger \($0.triggers.count + 1)", timeMs: position, command: command))
            $0.triggers.sort { $0.timeMs < $1.timeMs }
        }
    }

    /// One trigger per memory/hot cue of the playing track (skips cues that already have one).
    func addTriggersFromCues() {
        guard let track = addCurrentTrackToShowlist(), let cues = timeSourcePlayer?.metadata?.cues else { return }
        updateShowTrack(track.id) { t in
            for cue in cues where !t.triggers.contains(where: { abs($0.timeMs - cue.positionMs) < 50 }) {
                t.triggers.append(TrackTrigger(name: cue.label, timeMs: cue.positionMs, command: "go"))
            }
            t.triggers.sort { $0.timeMs < $1.timeMs }
        }
    }

    func updateTrigger(track trackID: UUID, trigger id: UUID, _ change: (inout TrackTrigger) -> Void) {
        updateShowTrack(trackID) { t in
            guard let i = t.triggers.firstIndex(where: { $0.id == id }) else { return }
            change(&t.triggers[i])
            t.triggers.sort { $0.timeMs < $1.timeMs }
        }
    }

    func deleteTrigger(track trackID: UUID, trigger id: UUID) {
        updateShowTrack(trackID) { $0.triggers.removeAll { $0.id == id } }
    }

    // MARK: - Song blocks

    func setPhraseRule(_ kind: PhraseKind, _ change: (inout PhraseRule) -> Void) {
        guard let i = show.showlist.phraseRules.firstIndex(where: { $0.kind == kind }) else { return }
        change(&show.showlist.phraseRules[i])
    }

    /// Assigns a command to one block of the playing track (empty clears it, so the global rule applies).
    func assignBlock(_ index: Int, command: String) {
        guard let track = addCurrentTrackToShowlist() else { return }
        let trimmed = command.trimmingCharacters(in: .whitespaces)
        updateShowTrack(track.id) { $0.blockAssignments[index] = trimmed.isEmpty ? nil : trimmed }
    }

    /// Commands for every cue of every list, for quick assignment menus.
    var cueCommands: [(label: String, command: String)] {
        show.cueLists.enumerated().flatMap { n, list in
            list.cues.map { cue in ("\(list.name) · \(cue.numberText) \(cue.name)", "goto cue \(cue.numberText) seq \(n + 1)") }
        }
    }

    // MARK: - Patch editing

    /// Applies `change` to every selected fixture (patch and placement).
    func updateSelected(_ change: (inout Fixture) -> Void) {
        willEdit()
        for i in storage.fixtures.indices where selection.contains(storage.fixtures[i].id) {
            change(&storage.fixtures[i])
        }
        structureRevision &+= 1
    }

    func update(_ id: UUID, _ change: (inout Fixture) -> Void) {
        guard let i = storage.fixtures.firstIndex(where: { $0.id == id }) else { return }
        willEdit()
        change(&storage.fixtures[i])
        structureRevision &+= 1
    }

    func addFixtures(profile: FixtureProfile, modeIndex: Int, count: Int, universe: Int, startAddress: Int?,
                     namePrefix: String, spacing: Double, height: Double) {
        var added: [UUID] = []
        let footprint = profile.modes[modeIndex].channels.count
        let startX = -Double(count - 1) * spacing / 2
        let existing = show.fixtures.filter { $0.profile.id == profile.id }.count
        // Automatic: forward only, spilling into the next universes. Manual start: consecutive from there, also spilling over.
        let slots: [(universe: Int, address: Int)]
        if let startAddress {
            var u = universe, a = startAddress
            slots = (0..<count).map { _ in
                if a + footprint - 1 > 512 { u += 1; a = 1 }
                defer { a += footprint }
                return (u, a)
            }
        } else {
            slots = show.forwardPatch(footprints: [Int](repeating: footprint, count: count), from: universe)
        }
        for n in 0..<count {
            let slot = slots[n]
            var f = Fixture(name: "\(namePrefix) \(existing + n + 1)", profile: profile, modeIndex: modeIndex,
                            universe: slot.universe, address: slot.address,
                            position: Vec3(startX + Double(n) * spacing, height, 0))
            f.number = show.nextFixtureNumber
            if height < 0.5 { f.rotation = Vec3(0, 0, 180) } // on the floor, beam up
            show.fixtures.append(f)
            added.append(f.id)
        }
        if !show.library.contains(where: { $0.id == profile.id }), !BuiltInLibrary.profiles.contains(profile) {
            show.library.append(profile)
        }
        select(added)
    }

    /// Adds a drawn LED strip (one fixture per universe it spans; several get a group) and selects it. One undo step.
    func addStrip(_ spec: LEDStripSpec) {
        var s = show
        let fixtures = LEDStrip.make(spec, firstNumber: s.nextFixtureNumber)
        s.fixtures += fixtures
        if fixtures.count > 1 {
            s.groups.append(FixtureGroup(name: spec.name, fixtureIDs: fixtures.map(\.id)))
        }
        show = s
        select(fixtures.map(\.id))
    }

    /// Next free start for a new strip: after the last address used in `universe`, or the next universe that has room.
    func nextStripPatch(universe: Int, type: LEDPixelType) -> (universe: Int, address: Int) {
        var u = max(universe, 1)
        while true {
            let next = (show.fixtures.filter { $0.universe == u }.map(\.lastAddress).max() ?? 0) + 1
            if next + type.channelsPerPixel - 1 <= 512 { return (u, next) }
            u += 1
        }
    }

    /// "Tira N" with the first free N.
    var nextStripName: String {
        let names = Set(show.fixtures.map(\.name) + show.groups.map(\.name))
        var n = 1
        while names.contains("Tira \(n)") || names.contains("Tira \(n).1") { n += 1 }
        return "Tira \(n)"
    }

    // MARK: - Fixture type, clone, virtual patch, links

    @discardableResult
    func cloneFixtures(from sources: [UUID], to destinations: [UUID], options: CloneOptions) -> Int {
        var s = show
        let changed = s.clone(from: sources, to: destinations, options: options)
        show = s
        return changed
    }

    func replaceType(of ids: [UUID], profile: FixtureProfile, modeIndex: Int, repatch: Bool) {
        var s = show
        s.replaceType(ids, profile: profile, modeIndex: modeIndex, repatch: repatch)
        show = s
    }

    /// Takes the selection out of the DMX patch: it stays in the design and the programming.
    func unpatchSelected() {
        updateSelected { f in
            f.universe = 0
            f.address = 0
        }
    }

    func addExtraPatch(_ id: UUID, universe: Int, address: Int) {
        update(id) { $0.extraPatches.append(PatchAddress(universe: universe, address: address)) }
    }

    func removeExtraPatch(_ id: UUID, at index: Int) {
        update(id) { f in if f.extraPatches.indices.contains(index) { f.extraPatches.remove(at: index) } }
    }

    /// Links each selected fixture, in order, to a leader (repeating the leaders if there are fewer).
    func linkSelected(to leaders: [UUID]) {
        guard !leaders.isEmpty else { return }
        let order = selectionOrder.filter { !leaders.contains($0) }
        for (n, id) in order.enumerated() {
            update(id) { $0.linkedTo = leaders[n % leaders.count] }
        }
    }

    func unlinkSelected() {
        updateSelected { $0.linkedTo = nil }
    }

    // MARK: - Venue and layout

    func updateVenue(_ change: (inout Venue) -> Void) {
        var v = show.venue
        change(&v)
        show.venue = v
        if let stage = v.stage {
            show.stageWidth = stage.width
            show.stageDepth = stage.depth
        }
    }

    func updateArea(_ id: UUID, _ change: (inout VenueArea) -> Void) {
        updateVenue { v in
            guard let i = v.areas.firstIndex(where: { $0.id == id }) else { return }
            change(&v.areas[i])
        }
    }

    /// Lays the selection out (in selection order) as a circle, arc, line or grid. Pitch and roll
    /// (how each fixture is mounted) are kept; position and yaw come from the layout.
    func arrangeSelected(_ layout: ArrayLayout) {
        let ids = selectionOrder
        let placements = layout.placements(count: ids.count)
        var fixtures = show.fixtures
        for (id, placement) in zip(ids, placements) {
            guard let i = fixtures.firstIndex(where: { $0.id == id }) else { continue }
            fixtures[i].position = placement.position
            fixtures[i].rotation.y = placement.yaw
        }
        show.fixtures = fixtures
    }

    /// Turns the selection by `degrees` around the vertical axis: each fixture in place, or the whole
    /// selection around its centre (positions and yaw) when `asGroup`.
    func rotateSelected(by degrees: Double, asGroup: Bool) {
        let selected = show.fixtures.filter { selection.contains($0.id) }
        guard !selected.isEmpty else { return }
        let cx = selected.map(\.position.x).reduce(0, +) / Double(selected.count)
        let cz = selected.map(\.position.z).reduce(0, +) / Double(selected.count)
        let r = degrees * .pi / 180
        updateSelected { f in
            f.rotation.y = ArrayLayout.normalize(f.rotation.y - degrees)
            guard asGroup else { return }
            let dx = f.position.x - cx, dz = f.position.z - cz
            f.position.x = cx + dx * cos(r) - dz * sin(r)
            f.position.z = cz + dx * sin(r) + dz * cos(r)
        }
    }

    enum PlanAxis { case x, z, height }

    /// Same X, Z or height for the whole selection (their average).
    func alignSelected(_ axis: PlanAxis) {
        let selected = show.fixtures.filter { selection.contains($0.id) }
        guard selected.count > 1 else { return }
        let value = selected.map { Self.coordinate($0.position, axis) }.reduce(0, +) / Double(selected.count)
        updateSelected { Self.setCoordinate(&$0.position, axis, value) }
    }

    /// Even spacing along X or Z between the two outermost fixtures, keeping their order.
    func distributeSelected(_ axis: PlanAxis) {
        let selected = show.fixtures.filter { selection.contains($0.id) }
            .sorted { Self.coordinate($0.position, axis) < Self.coordinate($1.position, axis) }
        guard selected.count > 2, let first = selected.first, let last = selected.last else { return }
        let a = Self.coordinate(first.position, axis), b = Self.coordinate(last.position, axis)
        let step = (b - a) / Double(selected.count - 1)
        let targets = Dictionary(uniqueKeysWithValues: selected.enumerated().map { ($1.id, a + step * Double($0)) })
        updateSelected { f in if let t = targets[f.id] { Self.setCoordinate(&f.position, axis, t) } }
    }

    /// Mirrors the selection left↔right (X) or front↔back (Z) around its centre, yaw included.
    func mirrorSelected(_ axis: PlanAxis) {
        let selected = show.fixtures.filter { selection.contains($0.id) }
        guard !selected.isEmpty, axis != .height else { return }
        let c = selected.map { Self.coordinate($0.position, axis) }.reduce(0, +) / Double(selected.count)
        updateSelected { f in
            Self.setCoordinate(&f.position, axis, 2 * c - Self.coordinate(f.position, axis))
            f.rotation.y = ArrayLayout.normalize(axis == .x ? -f.rotation.y : 180 - f.rotation.y)
        }
    }

    private static func coordinate(_ p: Vec3, _ axis: PlanAxis) -> Double {
        switch axis {
        case .x: p.x
        case .z: p.z
        case .height: p.y
        }
    }

    private static func setCoordinate(_ p: inout Vec3, _ axis: PlanAxis, _ value: Double) {
        switch axis {
        case .x: p.x = value
        case .z: p.z = value
        case .height: p.y = value
        }
    }

    func deleteSelected() {
        show.fixtures.removeAll { selection.contains($0.id) }
        selection = []
    }

    /// Moves fixtures to new universe/address pairs in one edit. Addresses are clamped so the footprint fits.
    func repatch(_ moves: [UUID: (universe: Int, address: Int)]) {
        willEdit()
        for i in storage.fixtures.indices {
            guard let move = moves[storage.fixtures[i].id] else { continue }
            let footprint = storage.fixtures[i].footprint
            storage.fixtures[i].universe = max(1, move.universe)
            storage.fixtures[i].address = min(max(1, move.address), max(1, 513 - footprint))
        }
        structureRevision &+= 1
    }

    /// Places `ids` back to back in `universe`, starting at `address` (in the given order).
    func patchSequentially(_ ids: [UUID], universe: Int, from address: Int) {
        var next = address
        var moves: [UUID: (universe: Int, address: Int)] = [:]
        for id in ids {
            guard let f = storage.fixtures.first(where: { $0.id == id }) else { continue }
            moves[id] = (universe, next)
            next += f.footprint
        }
        repatch(moves)
    }

    /// Packs the selection (in selection order) into the first free block of `universe`.
    @discardableResult
    /// Patches the selection in order from `universe`, forward only, spilling into the next universes.
    func autoPatchSelection(universe: Int) -> Bool {
        let fixtures = selectedFixtures
        guard !fixtures.isEmpty else { return false }
        var probe = storage
        probe.fixtures.removeAll { selection.contains($0.id) }
        let slots = probe.forwardPatch(footprints: fixtures.map(\.footprint), from: universe)
        var moves: [UUID: (universe: Int, address: Int)] = [:]
        for (f, slot) in zip(fixtures, slots) { moves[f.id] = slot }
        repatch(moves)
        return true
    }

    func duplicateSelected() {
        var copies: [UUID] = []
        for f in selectedFixtures {
            var copy = f
            copy.id = UUID()
            copy.name = f.name + " copia"
            copy.number = show.nextFixtureNumber
            copy.position.x += 0.5
            if let a = show.nextFreeAddress(universe: f.universe, footprint: f.footprint) { copy.address = a }
            show.fixtures.append(copy)
            copies.append(copy.id)
        }
        select(copies)
    }

    // MARK: - Programmer

    /// Edits the programmer for every selected fixture.
    func program(_ change: (inout ProgrammerValues, Fixture) -> Void) {
        willEdit(affectsShow: false)
        for f in storage.fixtures where selection.contains(f.id) {
            var values = programmerStorage[f.id]
            let before = values
            change(&values, f)
            if !cellSelection.isEmpty { Self.moveToCells(&values, from: before, fixture: f, cells: cellSelection) }
            programmerStorage[f.id] = values
        }
        programmerRevision &+= 1
        fastEdited()
    }

    /// Remote selection by touch: alone, or toggled in / out of the selection.
    func remoteSelect(_ id: UUID, add: Bool) {
        guard storage.fixtures.contains(where: { $0.id == id }) else { return }
        if add, selection.contains(id) {
            selection.remove(id)
        } else {
            select([id], add: add)
        }
    }

    func remoteSelectNone() {
        select([])
    }

    /// One fixture's intensity in the programmer, leaving the selection alone (iPad remote fixture faders).
    func setIntensity(of id: UUID, _ value: Double) {
        guard storage.fixtures.contains(where: { $0.id == id }) else { return }
        willEdit(affectsShow: false)
        programmerStorage[id].values[.intensity] = min(max(value, 0), 1)
        programmerRevision &+= 1
        fastEdited()
    }

    /// Subfixtures the faders, color and presets act on (empty = the whole fixture).
    var cellSelection: Set<Int> = []

    /// Most cells among the selected fixtures (0 = none have subfixtures).
    var selectedCellCount: Int {
        selectedFixtures.map(\.mode.cellCount).max() ?? 0
    }

    func selectCells(_ cells: [Int], odd: Bool? = nil) {
        let count = selectedCellCount
        if let odd {
            cellSelection = Set((1...max(count, 1)).filter { $0 % 2 == (odd ? 1 : 0) })
        } else {
            cellSelection = Set(cells.filter { $0 >= 1 })
        }
    }

    /// What an edit changed on the whole fixture goes to the selected cells instead, for the functions the fixture has per cell.
    static func moveToCells(_ values: inout ProgrammerValues, from before: ProgrammerValues, fixture f: Fixture, cells: Set<Int>) {
        let perCell = f.mode.cellKinds
        let count = f.mode.cellCount
        let targets = cells.filter { $0 <= count }
        guard !perCell.isEmpty, !targets.isEmpty else { return }
        for (kind, value) in values.values where perCell.contains(kind) && before.values[kind] != value {
            values.values[kind] = before.values[kind]
            for n in targets { values.cells[n, default: CellValues()].values[kind] = value }
        }
        if perCell.contains(.tilt), values.tilt != before.tilt, let tilt = values.tilt {
            values.tilt = before.tilt
            for n in targets { values.cells[n, default: CellValues()].tilt = tilt }
        }
        if perCell.contains(.pan), values.pan != before.pan, let pan = values.pan {
            values.pan = before.pan
            for n in targets { values.cells[n, default: CellValues()].pan = pan }
        }
    }

    func clearProgrammer() {
        willEdit(affectsShow: false)
        programmerStorage.clear()
        structureRevision &+= 1
    }

    /// Playback + programmer for one fixture, with live pan/tilt while it follows a marker.
    func programmedFixture(_ id: UUID) -> Fixture? {
        _ = structureRevision
        _ = programmerRevision
        _ = mixRevision
        guard let base = storage.fixtures.first(where: { $0.id == id }) else { return nil }
        let mixed = mixedFixtures.first { $0.id == id } ?? base
        var f = programmerStorage.applied(to: mixed, presets: storage.presetPool)
        if f.followsTarget, let live = outputFixtures.first(where: { $0.id == id }) {
            _ = liveRevision
            f.state.pan = live.state.pan
            f.state.tilt = live.state.tilt
        }
        // With cells selected, the faders show the first selected cell.
        if let n = cellSelection.min(), n <= f.mode.cellCount, let cell = f.state.cells[n] {
            for (kind, value) in cell.values { f.state.values[kind] = value }
            if let tilt = cell.tilt { f.state.tilt = tilt }
            if let pan = cell.pan { f.state.pan = pan }
        }
        return f
    }

    // MARK: - Selection tools

    /// Set that Next/Previous step through (the selection when stepping started, or the whole patch).
    @ObservationIgnored private var stepSet: [UUID] = []

    /// Selects the next (or previous) fixture of the step set, one at a time, like a console's Next/Prev.
    func step(_ direction: Int) {
        let all = storage.fixtures.map(\.id)
        if selectionOrder.count > 1 || stepSet.isEmpty || !stepSet.contains(where: selection.contains) {
            stepSet = selectionOrder.count > 1 ? selectionOrder : all
        }
        stepSet = stepSet.filter(Set(all).contains)
        guard !stepSet.isEmpty else { return }
        let current = selectionOrder.count == 1 ? stepSet.firstIndex(of: selectionOrder[0]) : nil
        let next = current.map { ($0 + direction + stepSet.count) % stepSet.count } ?? (direction > 0 ? 0 : stepSet.count - 1)
        select([stepSet[next]])
    }

    /// Back to the whole set Next/Previous was stepping through.
    func selectStepSet() {
        guard !stepSet.isEmpty else { return }
        select(stepSet)
    }

    /// Keeps every other fixture of the selection order: odd = 1st, 3rd…, even = 2nd, 4th…
    func selectAlternate(odd: Bool) {
        let ids = selectionOrder.enumerated().filter { ($0.offset % 2 == 0) == odd }.map(\.element)
        guard !ids.isEmpty else { return }
        select(ids)
    }

    func invertSelection() {
        select(storage.fixtures.map(\.id).filter { !selection.contains($0) })
    }

    /// Adds every fixture of the same model as the selection.
    func selectSameType() {
        let profiles = Set(selectedFixtures.map(\.profile.id))
        guard !profiles.isEmpty else { return }
        select(storage.fixtures.filter { profiles.contains($0.profile.id) }.map(\.id))
    }

    // MARK: - Highlight and Locate

    /// While on, selected fixtures go full, white and open on the output (the programmer isn't touched).
    var highlight = false

    /// Full, white, shutter open, no gobo/color wheel/prism: the "find this fixture" look.
    nonisolated static func openWhite(_ f: Fixture, from state: FixtureState) -> FixtureState {
        LiveLook.openWhite(f, from: state)
    }

    /// The start of a range labelled open, otherwise the channel default.
    nonisolated static func openShutterValue(_ channel: ChannelDefinition) -> Int {
        LiveLook.openShutterValue(channel)
    }

    /// Puts the selection at full, white, open and home position into the programmer.
    func locate() {
        program { p, f in
            guard let current = self.programmedFixture(f.id) else { return }
            let s = Self.openWhite(f, from: current.state)
            for kind in [ChannelKind.intensity, .red, .green, .blue, .white, .cyan, .magenta, .yellow, .amber, .uv, .lime]
            where kind == .intensity || f.mode.has(kind) {
                p.values[kind] = s[kind]
            }
            for channel in f.mode.channels where channel.fineLevel == 0 {
                if let raw = s.raw[channel.name], [.shutter, .gobo, .colorWheel, .prism].contains(channel.kind) {
                    p.raw[channel.name] = raw
                }
            }
            if f.profile.isMovingHead {
                p.pan = 0
                p.tilt = 0
                p.follow = Follow.none
            }
        }
    }

    // MARK: - Color

    /// Visible color of the first selected fixture with color mixing (white emitter folded back into RGB).
    var selectionColor: RGB? {
        guard let f = selectedFixtures.first(where: { $0.mode.has(.red) || $0.mode.has(.cyan) }),
              let s = programmedFixture(f.id)?.state else { return nil }
        if f.mode.has(.red) {
            let w = f.mode.has(.white) ? s[.white] : 0
            return RGB(s[.red] + w, s[.green] + w, s[.blue] + w)
        }
        return RGB(1 - s[.cyan], 1 - s[.magenta], 1 - s[.yellow])
    }

    /// Sets the selection's color in the programmer. With `useWhite`, RGBW fixtures put the common part on white.
    func setSelectionColor(_ color: RGB, useWhite: Bool) {
        program { p, f in
            if f.mode.has(.red) {
                if useWhite && f.mode.has(.white) {
                    let (rgb, white) = color.withWhiteExtracted
                    p.values[.red] = rgb.r
                    p.values[.green] = rgb.g
                    p.values[.blue] = rgb.b
                    p.values[.white] = white
                } else {
                    p.values[.red] = color.r
                    p.values[.green] = color.g
                    p.values[.blue] = color.b
                    if f.mode.has(.white) { p.values[.white] = 0 }
                }
            }
            if f.mode.has(.cyan) { // subtractive mixing
                p.values[.cyan] = 1 - color.r
                p.values[.magenta] = 1 - color.g
                p.values[.yellow] = 1 - color.b
            }
        }
    }

    // MARK: - Spatial

    /// One-shot aim of the selection at `point` (stored in the programmer, stops following).
    func aimSelected(at point: Vec3) {
        program { p, f in
            guard let current = self.programmedFixture(f.id), let angles = Spatial.aim(current, at: point) else { return }
            p.pan = angles.pan
            p.tilt = angles.tilt
            p.follow = Follow.none
        }
    }

    /// Makes the selection follow a marker (the active one by default), in the programmer.
    func followSelected(_ markerID: UUID? = nil) {
        let id = markerID ?? activeMarkerID
        program { p, f in
            guard f.profile.isMovingHead else { return }
            p.pan = nil
            p.tilt = nil
            p.follow = .marker(id)
        }
    }

    /// Whether any selected head follows a marker right now (from the programmer or a cue).
    var selectionFollows: Bool {
        _ = structureRevision
        return selection.contains { programmedFixture($0)?.followsTarget == true }
    }

    func stopFollowingSelected() {
        program { p, f in
            guard f.profile.isMovingHead, let current = self.programmedFixture(f.id) else { return }
            p.pan = current.state.pan
            p.tilt = current.state.tilt
            p.follow = Follow.none
        }
    }

    /// Symmetric programming: the pad, the gamepad, Home and double click move the left half of the
    /// selection as a mirror image of the right half (see `Symmetry`).
    var mirrorPan = UserDefaults.standard.bool(forKey: "mirrorPan") {
        didSet { UserDefaults.standard.set(mirrorPan, forKey: "mirrorPan") }
    }
    var mirrorTilt = UserDefaults.standard.bool(forKey: "mirrorTilt") {
        didSet { UserDefaults.standard.set(mirrorTilt, forKey: "mirrorTilt") }
    }

    /// Selected heads that get mirrored moves right now.
    var mirroredSelection: Set<UUID> {
        guard mirrorPan || mirrorTilt else { return [] }
        return Symmetry.mirroredSide(selectedFixtures.filter(\.profile.isMovingHead))
    }

    /// Moves the selected heads by a pan/tilt delta in degrees, keeping their spread (XY pad). Stops following.
    func nudgeSelected(pan dp: Double, tilt dt: Double) {
        let mirrored = mirroredSelection
        program { p, f in
            guard f.profile.isMovingHead, let current = self.programmedFixture(f.id) else { return }
            let d = Symmetry.apply(pan: dp, tilt: dt, mirrored: mirrored.contains(f.id),
                                   mirrorPan: self.mirrorPan, mirrorTilt: self.mirrorTilt)
            let hp = f.profile.panRange / 2, ht = f.profile.tiltRange / 2
            p.pan = min(max(current.state.pan + d.pan, -hp), hp)
            p.tilt = min(max(current.state.tilt + d.tilt, -ht), ht)
            p.follow = Follow.none
        }
    }

    /// Puts every selected head at the same pan/tilt (degrees from center); mirrored ones at its mirror image.
    func positionSelected(pan: Double, tilt: Double) {
        let mirrored = mirroredSelection
        program { p, f in
            guard f.profile.isMovingHead else { return }
            let v = Symmetry.apply(pan: pan, tilt: tilt, mirrored: mirrored.contains(f.id),
                                   mirrorPan: self.mirrorPan, mirrorTilt: self.mirrorTilt)
            let hp = f.profile.panRange / 2, ht = f.profile.tiltRange / 2
            p.pan = min(max(v.pan, -hp), hp)
            p.tilt = min(max(v.tilt, -ht), ht)
            p.follow = Follow.none
        }
    }

    // MARK: - Position calibration

    /// Largest correction, in physical degrees: enough for a head that is off by a lot (or patched/hung
    /// differently than in the visualizer). Past the head's own range the DMX value just stops at the end.
    static let calibrationLimit = 180.0
    /// Degrees per pad crossing for dragging (kept fine; the steps reach the big corrections).
    static let calibrationDragRange = 45.0

    var movingHeads: [Fixture] { show.fixtures.filter(\.profile.isMovingHead) }

    /// Shifts one head's calibration (physical degrees, DMX output only).
    func nudgeCalibration(_ id: UUID, pan dp: Double, tilt dt: Double) {
        guard let i = storage.fixtures.firstIndex(where: { $0.id == id }) else { return }
        let limit = Self.calibrationLimit
        liveEdit { show in
            show.fixtures[i].panOffset = min(max(show.fixtures[i].panOffset + dp, -limit), limit)
            show.fixtures[i].tiltOffset = min(max(show.fixtures[i].tiltOffset + dt, -limit), limit)
        }
    }

    func resetCalibration(_ ids: some Sequence<UUID>) {
        let ids = Set(ids)
        willEdit()
        for i in storage.fixtures.indices where ids.contains(storage.fixtures[i].id) {
            storage.fixtures[i].panOffset = 0
            storage.fixtures[i].tiltOffset = 0
            storage.fixtures[i].panReversed = false
            storage.fixtures[i].tiltReversed = false
        }
        structureRevision &+= 1
    }

    /// Calibration: the real head turns the other way on that axis. DMX output only; the software's
    /// axes, the visualizer and aiming don't change (see `Fixture.panReversed`).
    func setReversed(_ id: UUID, pan: Bool? = nil, tilt: Bool? = nil) {
        guard let i = storage.fixtures.firstIndex(where: { $0.id == id }) else { return }
        willEdit()
        if let pan { storage.fixtures[i].panReversed = pan }
        if let tilt { storage.fixtures[i].tiltReversed = tilt }
        structureRevision &+= 1
    }

    /// Guided calibration: the heads hold a fixed pose of the software (model degrees) with an open white
    /// beam, so the real beam can be compared with where the software says it goes.
    func calibrationPose(_ heads: [UUID], pan: Double, tilt: Double, solo: UUID?) {
        willEdit(affectsShow: false)
        for f in storage.fixtures where heads.contains(f.id) {
            var p = programmerStorage[f.id]
            let logical = f.logicalAngles(physicalPan: pan, physicalTilt: tilt)
            p.pan = logical.pan
            p.tilt = logical.tilt
            p.follow = Follow.none
            p.values[.intensity] = solo == nil || solo == f.id ? 1 : 0
            for k in [ChannelKind.red, .green, .blue, .white] where f.mode.has(k) { p.values[k] = 1 }
            for k in [ChannelKind.cyan, .magenta, .yellow] where f.mode.has(k) { p.values[k] = 0 }
            programmerStorage[f.id] = p
        }
        structureRevision &+= 1
    }

    /// Turns the head 180° seen from above (yaw): for a head whose base faces the other way than in the
    /// visualizer, so it aims at the opposite side.
    func turnAround(_ id: UUID) {
        guard let i = storage.fixtures.firstIndex(where: { $0.id == id }) else { return }
        willEdit()
        storage.fixtures[i].rotation.y = ArrayLayout.normalize(storage.fixtures[i].rotation.y + 180)
        structureRevision &+= 1
    }

    /// Calibration look: the heads follow the marker with an open white beam, so each real beam can be
    /// nudged onto the real mark. With `solo`, only that head is lit.
    func calibrationLook(_ heads: [UUID], marker: UUID, solo: UUID?) {
        willEdit(affectsShow: false)
        for f in storage.fixtures where heads.contains(f.id) {
            var p = programmerStorage[f.id]
            p.pan = nil
            p.tilt = nil
            p.follow = .marker(marker)
            p.values[.intensity] = solo == nil || solo == f.id ? 1 : 0
            for k in [ChannelKind.red, .green, .blue, .white] where f.mode.has(k) { p.values[k] = 1 }
            for k in [ChannelKind.cyan, .magenta, .yellow] where f.mode.has(k) { p.values[k] = 0 }
            programmerStorage[f.id] = p
        }
        structureRevision &+= 1
    }

    /// Selects exactly these fixtures, in this order.
    func selectFixtures(_ ids: [UUID]) { select(ids) }

    /// Takes these heads out of the programmer (end of calibration).
    func releaseProgrammer(_ ids: [UUID]) {
        willEdit(affectsShow: false)
        programmerStorage.clear(ids)
        structureRevision &+= 1
    }

    var activeMarker: Marker? { show.markers.first { $0.id == activeMarkerID } }

    func updateMarker(_ id: UUID, _ change: (inout Marker) -> Void) {
        liveEdit { show in
            guard let i = show.markers.firstIndex(where: { $0.id == id }) else { return }
            change(&show.markers[i])
        }
    }

    /// Moves a marker's center; followers update on the next frame.
    func setMarkerCenter(_ id: UUID, _ center: Vec3) {
        updateMarker(id) { $0.spatial.center = center }
    }

    func addMarker() {
        let n = show.markers.count + 1
        let marker = Marker(name: "Marcador \(n)", hue: Double(n) * 0.17, spatial: SpatialSnapshot(center: Vec3(0, 1.5, 0)))
        show.markers.append(marker)
        activeMarkerID = marker.id
    }

    func deleteMarker(_ id: UUID) {
        guard id != Marker.mainID else { return }
        show.markers.removeAll { $0.id == id }
        if activeMarkerID == id { activeMarkerID = Marker.mainID }
    }

    // MARK: - Ordering

    /// Reorders the current selection spatially (drives phaser spread, new groups and cue spread).
    func orderSelection(_ order: FixtureOrder) {
        let fixtures = selectedFixtures
        guard fixtures.count > 1 else { return }
        selectionOrder = order.apply(to: fixtures, viewer: viewer)
    }

    func orderPhaser(_ id: UUID, _ order: FixtureOrder) {
        guard let phaser = show.phasers.first(where: { $0.id == id }) else { return }
        let fixtures = phaser.fixtureIDs.compactMap { fid in storage.fixtures.first { $0.id == fid } }
        updatePhaser(id) { $0.fixtureIDs = order.apply(to: fixtures, viewer: viewer) }
    }

    func orderFollowEffect(_ id: UUID, _ order: FixtureOrder) {
        guard let effect = show.follows.first(where: { $0.id == id }) else { return }
        let fixtures = effect.fixtureIDs.compactMap { fid in storage.fixtures.first { $0.id == fid } }
        updateFollowEffect(id) { $0.fixtureIDs = order.apply(to: fixtures, viewer: viewer) }
    }

    func orderGroup(_ id: UUID, _ order: FixtureOrder) {
        guard let i = show.groups.firstIndex(where: { $0.id == id }) else { return }
        let fixtures = show.groups[i].fixtureIDs.compactMap { fid in storage.fixtures.first { $0.id == fid } }
        show.groups[i].fixtureIDs = order.apply(to: fixtures, viewer: viewer)
    }

    // MARK: - Groups

    @discardableResult
    func storeGroup(number: Int? = nil) -> String {
        guard !selectionOrder.isEmpty else { return "No hay selección" }
        if let number, show.groups.indices.contains(number - 1) {
            show.groups[number - 1].fixtureIDs = selectionOrder
            return "Grupo \(number) actualizado"
        }
        show.groups.append(FixtureGroup(name: "Grupo \(show.groups.count + 1)", fixtureIDs: selectionOrder))
        return "Grupo \(show.groups.count) guardado"
    }

    func selectGroup(_ id: UUID, additive: Bool) {
        guard let group = show.groups.first(where: { $0.id == id }) else { return }
        let existing = Set(storage.fixtures.map(\.id))
        select(group.fixtureIDs.filter(existing.contains), add: additive)
    }

    func updateGroup(_ id: UUID) {
        guard let i = show.groups.firstIndex(where: { $0.id == id }), !selectionOrder.isEmpty else { return }
        show.groups[i].fixtureIDs = selectionOrder
    }

    func renameGroup(_ id: UUID, to name: String) {
        guard let i = show.groups.firstIndex(where: { $0.id == id }) else { return }
        show.groups[i].name = name
    }

    func deleteGroup(_ id: UUID) {
        show.groups.removeAll { $0.id == id }
    }

    // MARK: - Presets

    /// Puts a reference to the preset in the programmer for the selected fixtures it contains.
    @discardableResult
    func applyPreset(_ id: UUID) -> String {
        guard let preset = show.presets.first(where: { $0.id == id }) else { return "No existe ese preset" }
        var applied = 0
        program { p, f in
            guard preset.values[f.id] != nil else { return }
            p.remove(preset.feature, mode: f.mode)
            p.presets[preset.feature] = preset.id
            applied += 1
        }
        return applied > 0 ? "\(preset.name) en \(applied) luminarias" : "Ninguna luminaria seleccionada está en «\(preset.name)»"
    }

    /// Stores the selection's current look of `feature` as a preset (new, or updating `number`),
    /// and leaves a reference to it in the programmer.
    @discardableResult
    func storePreset(_ feature: FeatureGroup, number: Int? = nil) -> String {
        let fixtures = selectedFixtures.compactMap { programmedFixture($0.id) }
            .filter { f in f.mode.channels.contains { $0.kind.feature == feature } }
        guard !fixtures.isEmpty else { return "Selecciona luminarias con \(feature.rawValue.lowercased())" }
        let values = Dictionary(fixtures.map { ($0.id, FixtureValues.capture($0, feature: feature)) },
                                uniquingKeysWith: { a, _ in a })
        let pool = show.presets(for: feature)
        let id: UUID
        let message: String
        if let number, pool.indices.contains(number - 1) {
            id = pool[number - 1].id
            updatePreset(id) { $0.values.merge(values) { _, new in new } }
            message = "Preset \(feature.number).\(number) actualizado"
        } else {
            let preset = Preset(name: "\(feature.rawValue) \(pool.count + 1)", feature: feature, values: values)
            show.presets.append(preset)
            id = preset.id
            message = "Preset \(feature.number).\(pool.count + 1) guardado"
        }
        applyPreset(id)
        return message
    }

    func updatePreset(_ id: UUID, _ change: (inout Preset) -> Void) {
        guard let i = show.presets.firstIndex(where: { $0.id == id }) else { return }
        change(&show.presets[i])
    }

    func deletePreset(_ id: UUID) {
        show.presets.removeAll { $0.id == id }
    }

    // MARK: - Phasers

    /// New phaser on the current selection (in selection order).
    func addPhaser(_ attribute: PhaserAttribute) {
        let ids = selectedFixtures.filter { !attribute.needsMovingHead || $0.profile.isMovingHead }.map(\.id)
        guard !ids.isEmpty else { return }
        var phaser = Phaser(name: "\(attribute.rawValue) \(show.phasers.count + 1)", fixtureIDs: ids, attribute: attribute)
        if attribute == .targetCircle { phaser.marker = activeMarkerID }
        show.phasers.append(phaser)
    }

    func updatePhaser(_ id: UUID, _ change: (inout Phaser) -> Void) {
        liveEdit { show in
            guard let i = show.phasers.firstIndex(where: { $0.id == id }) else { return }
            change(&show.phasers[i])
        }
    }

    func phaserUseSelection(_ id: UUID) {
        let ids = selectedFixtures.map(\.id)
        guard !ids.isEmpty else { return }
        updatePhaser(id) { $0.fixtureIDs = ids }
    }

    // MARK: - Pixel patterns

    /// A pattern over the selection (in selection order), mapped from the front.
    func addPattern(_ kind: PixelPatternKind) {
        let ids = selectedFixtures.map(\.id)
        guard !ids.isEmpty else { return }
        show.patterns.append(PixelEffect(name: "\(kind.rawValue) \(show.patterns.count + 1)", fixtureIDs: ids, pattern: kind))
    }

    func updatePattern(_ id: UUID, _ change: (inout PixelEffect) -> Void) {
        liveEdit { show in
            guard let i = show.patterns.firstIndex(where: { $0.id == id }) else { return }
            change(&show.patterns[i])
        }
    }

    func deletePattern(_ id: UUID) {
        show.patterns.removeAll { $0.id == id }
    }

    func orderPattern(_ id: UUID, _ order: FixtureOrder) {
        guard let effect = show.patterns.first(where: { $0.id == id }) else { return }
        let fixtures = effect.fixtureIDs.compactMap { fid in storage.fixtures.first { $0.id == fid } }
        updatePattern(id) { $0.fixtureIDs = order.apply(to: fixtures, viewer: viewer) }
    }

    // MARK: - Follow effects

    /// A follow effect with the selection (in selection order) around the active marker.
    func addFollowEffect(_ mode: FollowMode) {
        let ids = selectedFixtures.filter(\.profile.isMovingHead).map(\.id)
        guard !ids.isEmpty else { return }
        let marker = activeMarker ?? show.markers[0]
        var effect = FollowEffect(name: "\(mode.rawValue) \(marker.name)", fixtureIDs: ids, marker: marker.id, mode: mode)
        // Bars with per-cell tilt open cell by cell by default.
        effect.perCell = mode != .follow && selectedFixtures.contains { $0.mode.cellCount > 1 && $0.mode.cellKinds.contains(.tilt) }
        show.follows.append(effect)
    }

    func updateFollowEffect(_ id: UUID, _ change: (inout FollowEffect) -> Void) {
        liveEdit { show in
            guard let i = show.follows.firstIndex(where: { $0.id == id }) else { return }
            change(&show.follows[i])
        }
    }

    func deleteFollowEffect(_ id: UUID) {
        show.follows.removeAll { $0.id == id }
    }

    func deletePhaser(_ id: UUID) {
        show.phasers.removeAll { $0.id == id }
    }

    func stopAllPhasers() {
        for i in show.phasers.indices { show.phasers[i].running = false }
    }

    // MARK: - Cue lists and playback

    var selectedList: CueList? {
        let lists = show.cueLists
        return lists.first { $0.id == selectedListID } ?? lists.first
    }

    func list(_ id: UUID?) -> CueList? {
        guard let id else { return selectedList }
        return show.cueLists.first { $0.id == id }
    }

    /// Cue list by 1-based executor number (selected list if nil).
    func listID(number: Int?) -> UUID? {
        guard let number else { return selectedList?.id }
        let lists = show.cueLists
        return lists.indices.contains(number - 1) ? lists[number - 1].id : nil
    }

    func cueIndex(of listID: UUID) -> Int? {
        _ = structureRevision
        return playbacks[listID]?.cueIndex
    }

    func level(of listID: UUID) -> Double {
        _ = structureRevision
        _ = levelRevision
        return playbacks[listID]?.level ?? 1
    }

    func setLevel(of listID: UUID, _ value: Double) {
        playbacks[listID, default: Playback(listID: listID)].level = min(max(value, 0), 1)
        levelRevision &+= 1
    }

    func progress(of listID: UUID) -> Double {
        _ = liveRevision
        return playbacks[listID]?.progress(at: now) ?? 1
    }

    /// Starts cue `index` of a list.
    func fire(list listID: UUID, index: Int, fadeOverride: Double? = nil) {
        guard let list = storage.cueLists.first(where: { $0.id == listID }), list.cues.indices.contains(index) else { return }
        var cue = list.cues[index]
        if let fadeOverride {
            cue.fade = fadeOverride
            cue.delay = 0
            cue.spread = 0
            cue.featureTiming = [:]
        }
        let modes = storage.modes
        let target = LiveMix.target(of: list, upTo: index, show: storage)
        let visible = Dictionary(outputFixtures.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        let time = now
        nextPriority += 1
        playbacks[listID, default: Playback(listID: listID)]
            .go(to: index, cue: cue, target: target, visible: visible, modes: modes, time: time, priority: nextPriority)

        let markers = list.trackedMarkers(upTo: index)
        if !markers.isEmpty {
            let current = Dictionary(storage.markers.map { ($0.id, $0.spatial) }, uniquingKeysWith: { a, _ in a })
            let timing = cue.timing(for: .position)
            markerFade = (current, markers, time, timing.fade, timing.delay)
        }
        let phasers = list.phaserStates(upTo: index, storage.phasers)
        if phasers != storage.phasers { storage.phasers = phasers }
        selectedListID = listID
        structureRevision &+= 1
        tick()
    }

    func go(list id: UUID? = nil) {
        guard let list = list(id), !list.cues.isEmpty else { return }
        let next = playbacks[list.id]?.cueIndex.map { ($0 + 1) % list.cues.count } ?? 0
        fire(list: list.id, index: next)
    }

    func back(list id: UUID? = nil) {
        guard let list = list(id), let index = playbacks[list.id]?.cueIndex, index > 0 else { return }
        fire(list: list.id, index: index - 1)
    }

    func off(list id: UUID? = nil) {
        guard let list = list(id) else { return }
        playbacks[list.id]?.release()
        let phasers = list.phaserStatesAfterOff(storage.phasers)
        if phasers != storage.phasers { storage.phasers = phasers }
        structureRevision &+= 1
    }

    /// Jumps the selected list's running fade to its end.
    func finishFade() {
        guard let list = selectedList, let index = playbacks[list.id]?.cueIndex else { return }
        fire(list: list.id, index: index, fadeOverride: 0)
        markerFade = nil
    }

    /// Stores the programmer as a cue (tracking: only what's in the programmer), then plays it and clears.
    @discardableResult
    func storeCue(number: Double? = nil, list id: UUID? = nil) -> String {
        guard let listID = id ?? selectedList?.id,
              let li = storage.cueLists.firstIndex(where: { $0.id == listID }) else { return "No hay lista de cues" }
        let list = storage.cueLists[li]
        let current = playbacks[listID]?.cueIndex
        // An existing number merges into that cue; otherwise a new cue goes in at its number.
        let existing = number.flatMap { list.index(ofNumber: $0) }
        let cueNumber = number ?? list.numberAfter(current ?? (list.cues.isEmpty ? nil : list.cues.count - 1))
        let isUpdate = existing != nil

        let modes = storage.modes
        let programmed = Set(programmerStorage.entries.keys)
        let order = selectionOrder.filter(programmed.contains)
            + storage.fixtures.map(\.id).filter { programmed.contains($0) && !selectionOrder.contains($0) }

        // Markers and phasers are stored only when they differ from what the list tracks just before.
        let before = existing.map { $0 - 1 } ?? ((list.cues.firstIndex { $0.number > cueNumber } ?? list.cues.count) - 1)
        let trackedMarkers = before >= 0 ? list.trackedMarkers(upTo: before) : [:]
        let markerChanges = Dictionary(storage.markers.compactMap { m in
            trackedMarkers[m.id] == m.spatial ? nil : (m.id, m.spatial)
        }, uniquingKeysWith: { a, _ in a })
        // Phasers another executor controls stay out of this list's cues.
        let others = storage.cueLists.filter { $0.id != listID }.reduce(into: Set<UUID>()) { $0.formUnion($1.ownedPhasers) }
        let running = storage.phasers.filter { $0.running && !others.contains($0.id) }.map(\.id)
        let trackedPhasers = before >= 0 ? list.trackedPhasers(upTo: before) ?? [] : []
        let phaserChange: [UUID]? = Set(running) == Set(trackedPhasers) ? nil : running

        guard !programmerStorage.isEmpty || !markerChanges.isEmpty || phaserChange != nil || isUpdate else {
            return "El programmer está vacío: cambia algo antes de grabar"
        }

        var lists = storage.cueLists
        let index: Int
        if let existing {
            var cue = lists[li].cues[existing]
            for (fid, values) in programmerStorage.entries {
                guard let mode = modes[fid] else { continue }
                cue.values[fid, default: FixtureValues()].merge(values, mode: mode)
            }
            cue.order += order.filter { !cue.order.contains($0) }
            cue.markers.merge(markerChanges) { _, new in new }
            if let phaserChange { cue.phasers = phaserChange }
            lists[li].cues[existing] = cue
            index = existing
        } else {
            var cue = Cue(name: "Cue \(Cue.format(cueNumber))", fade: defaultFadeTime, values: programmerStorage.entries,
                          order: order, markers: markerChanges, phasers: phaserChange)
            cue.number = cueNumber
            index = lists[li].insert(cue)
        }
        show.cueLists = lists
        programmerStorage.clear()
        fire(list: listID, index: index, fadeOverride: 0)
        let label = Cue.format(cueNumber)
        return isUpdate ? "Cue \(label) actualizada en \(list.name)" : "Cue \(label) grabada en \(list.name)"
    }

    /// Changes a cue's number and keeps the list sorted. Refuses numbers already used.
    @discardableResult
    func setCueNumber(list listID: UUID, cue cueID: UUID, to number: Double) -> Bool {
        guard number > 0, let li = show.cueLists.firstIndex(where: { $0.id == listID }),
              show.cueLists[li].index(ofNumber: number) == nil,
              let ci = show.cueLists[li].cues.firstIndex(where: { $0.id == cueID }) else { return false }
        let currentID = playbacks[listID]?.cueIndex.map { show.cueLists[li].cues[$0].id }
        var list = show.cueLists[li]
        var cue = list.cues.remove(at: ci)
        cue.number = number
        list.insert(cue)
        show.cueLists[li] = list
        keepPlaying(listID, at: currentID)
        return true
    }

    func renumberList(_ listID: UUID) {
        guard let li = show.cueLists.firstIndex(where: { $0.id == listID }) else { return }
        show.cueLists[li].renumber()
    }

    /// After reordering, the playback should still point at the same cue.
    private func keepPlaying(_ listID: UUID, at cueID: UUID?) {
        guard let cueID, let index = storage.cueLists.first(where: { $0.id == listID })?.cues.firstIndex(where: { $0.id == cueID }),
              let cue = storage.cueLists.first(where: { $0.id == listID })?.cues[index] else { return }
        playbacks[listID]?.relabel(index: index, cue: cue)
    }

    func updateCue(list listID: UUID, cue cueID: UUID, _ change: (inout Cue) -> Void) {
        guard let li = show.cueLists.firstIndex(where: { $0.id == listID }),
              let ci = show.cueLists[li].cues.firstIndex(where: { $0.id == cueID }) else { return }
        change(&show.cueLists[li].cues[ci])
    }

    /// Merges the programmer into an existing cue.
    func mergeProgrammer(into cueID: UUID, list listID: UUID) {
        guard let cue = show.cueLists.first(where: { $0.id == listID })?.cues.first(where: { $0.id == cueID }) else { return }
        storeCue(number: cue.number, list: listID)
    }

    func deleteCue(list listID: UUID, cue cueID: UUID) {
        guard let li = show.cueLists.firstIndex(where: { $0.id == listID }),
              let ci = show.cueLists[li].cues.firstIndex(where: { $0.id == cueID }) else { return }
        show.cueLists[li].cues.remove(at: ci)
        if let current = playbacks[listID]?.cueIndex, current >= show.cueLists[li].cues.count {
            playbacks[listID]?.release()
        }
    }

    func moveCue(list listID: UUID, cue cueID: UUID, by offset: Int) {
        guard let li = show.cueLists.firstIndex(where: { $0.id == listID }),
              let ci = show.cueLists[li].cues.firstIndex(where: { $0.id == cueID }),
              show.cueLists[li].cues.indices.contains(ci + offset) else { return }
        let currentID = playbacks[listID]?.cueIndex.map { show.cueLists[li].cues[$0].id }
        var list = show.cueLists[li]
        let a = list.cues[ci].number, b = list.cues[ci + offset].number
        list.cues[ci].number = b
        list.cues[ci + offset].number = a
        list.cues.swapAt(ci, ci + offset)
        show.cueLists[li] = list
        keepPlaying(listID, at: currentID)
    }

    func addList() {
        let list = CueList(name: "Lista \(show.cueLists.count + 1)")
        show.cueLists.append(list)
        selectedListID = list.id
    }

    /// Moves an executor to another slot (0-based). Executor numbers follow the new order.
    func moveList(_ id: UUID, to index: Int) {
        var lists = show
        guard lists.moveCueList(id, to: index) else { return }
        show.cueLists = lists.cueLists
    }

    func renameList(_ id: UUID, to name: String) {
        guard let i = show.cueLists.firstIndex(where: { $0.id == id }) else { return }
        show.cueLists[i].name = name
    }

    func deleteList(_ id: UUID) {
        guard show.cueLists.count > 1 else { return }
        playbacks[id] = nil
        show.cueLists.removeAll { $0.id == id }
        if selectedListID == id { selectedListID = show.cueLists.first?.id }
    }

    // MARK: - Command line

    func runCommand(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        commandHistory.append(trimmed)
        do {
            var messages: [String] = []
            for command in try CommandParser.parse(trimmed) {
                if let message = try execute(command) { messages.append(message) }
            }
            commandFeedback = (messages.isEmpty ? "OK" : messages.joined(separator: " · "), false)
        } catch {
            commandFeedback = (error.localizedDescription, true)
        }
    }

    private func execute(_ command: Command) throws -> String? {
        func fail(_ message: String) -> CommandError { CommandError(message: message) }
        let fixtures = storage.fixtures
        switch command {
        case .select(let numbers, let add):
            let byNumber = Dictionary(fixtures.map { ($0.number, $0.id) }, uniquingKeysWith: { a, _ in a })
            let found = numbers.compactMap { byNumber[$0] }
            // Ranges may skip gaps (1 thru 10 with 4 missing); a single missing number is an error.
            guard !found.isEmpty, numbers.count > 1 || found.count == 1 else {
                throw fail("No existe la luminaria \(numbers.first ?? 0)")
            }
            select(found, add: add)
            return nil
        case .selectGroup(let n):
            let groups = storage.groups
            guard groups.indices.contains(n - 1) else { throw fail("No existe el grupo \(n)") }
            selectGroup(groups[n - 1].id, additive: false)
            return nil
        case .at(let value, let relative):
            guard !selection.isEmpty else { throw fail("No hay selección") }
            program { p, f in
                let current = self.programmedFixture(f.id)?.state[.intensity] ?? 0
                p.values[.intensity] = min(max(relative ? current + value : value, 0), 1)
            }
            return nil
        case .applyPreset(let feature, let number):
            guard let group = FeatureGroup(number: feature) else { throw fail("Tipo de preset inválido") }
            let pool = storage.presets(for: group)
            guard pool.indices.contains(number - 1) else { throw fail("No existe el preset \(feature).\(number)") }
            return applyPreset(pool[number - 1].id)
        case .storeCue(let number, let list):
            guard let id = listID(number: list) else { throw fail("No existe la lista \(list ?? 0)") }
            return storeCue(number: number, list: id)
        case .storePreset(let feature, let number):
            guard let group = FeatureGroup(number: feature) else { throw fail("Tipo de preset inválido") }
            return storePreset(group, number: number)
        case .storeGroup(let number):
            return storeGroup(number: number)
        case .go(let list):
            guard let id = listID(number: list) else { throw fail("No existe la lista \(list ?? 0)") }
            go(list: id)
            return nil
        case .back(let list):
            guard let id = listID(number: list) else { throw fail("No existe la lista \(list ?? 0)") }
            back(list: id)
            return nil
        case .goto(let cue, let list):
            guard let id = listID(number: list), let l = self.list(id) else { throw fail("No existe la lista \(list ?? 0)") }
            guard let index = l.index(ofNumber: cue) else { throw fail("La lista \(l.name) no tiene cue \(Cue.format(cue))") }
            fire(list: id, index: index)
            return nil
        case .off(let list):
            guard let id = listID(number: list) else { throw fail("No existe la lista \(list ?? 0)") }
            off(list: id)
            return nil
        case .clear:
            clearProgrammer()
            return "Programmer limpio"
        case .follow(let marker):
            guard !selection.isEmpty else { throw fail("No hay selección") }
            if marker == 0 {
                stopFollowingSelected()
                return nil
            }
            let markers = storage.markers
            guard markers.indices.contains(marker - 1) else { throw fail("No existe el marcador \(marker)") }
            followSelected(markers[marker - 1].id)
            return "Siguen a \(markers[marker - 1].name)"
        case .deleteCue(let cue, let list):
            guard let id = listID(number: list), let l = self.list(id), let index = l.index(ofNumber: cue) else {
                throw fail("No existe esa cue")
            }
            deleteCue(list: id, cue: l.cues[index].id)
            return "Cue \(Cue.format(cue)) borrada"
        case .deletePreset(let feature, let number):
            guard let group = FeatureGroup(number: feature) else { throw fail("Tipo de preset inválido") }
            let pool = storage.presets(for: group)
            guard pool.indices.contains(number - 1) else { throw fail("No existe el preset \(feature).\(number)") }
            deletePreset(pool[number - 1].id)
            return "Preset \(feature).\(number) borrado"
        case .deleteGroup(let n):
            guard storage.groups.indices.contains(n - 1) else { throw fail("No existe el grupo \(n)") }
            deleteGroup(storage.groups[n - 1].id)
            return "Grupo \(n) borrado"
        case .strobe(let division):
            setStrobe(division)
            return division.map { "Strobe \($0.label)" } ?? "Strobe apagado"
        case .chase(let division):
            setChase(division)
            return division.map { "Chase \($0.label)" } ?? "Chase apagado"
        case .blinder(let on):
            liveFX.blinder = on ?? !liveFX.blinder
            return liveFX.blinder ? "Blinder" : "Blinder apagado"
        case .pulse(let division):
            liveFX.pulse = division
            return division.map { "Pulso \($0.label)" } ?? "Pulso apagado"
        case .sparkle(let division):
            liveFX.sparkle = division
            return division.map { "Sparkle \($0.label)" } ?? "Sparkle apagado"
        case .kill(let on):
            liveFX.kill = on ?? !liveFX.kill
            return liveFX.kill ? "Corte (FX a negro)" : "Corte apagado"
        case .colorFlash(let color):
            liveFX.colorFlash = color
            return color.map { "Flash \($0.title)" } ?? "Flash de color apagado"
        case .fxOff:
            fxOff()
            return "FX apagados"
        case .cells(let cells, let odd):
            selectCells(cells, odd: odd)
            return cellSelection.isEmpty ? "Luminaria completa" : "Celdas " + cellSelection.sorted().map(String.init).joined(separator: ", ")
        case .clone(let from, let to):
            let byNumber = Dictionary(storage.fixtures.map { ($0.number, $0.id) }, uniquingKeysWith: { a, _ in a })
            let sources = from.compactMap { byNumber[$0] }, targets = to.compactMap { byNumber[$0] }
            guard !sources.isEmpty, !targets.isEmpty else { throw fail("No existen esas luminarias") }
            let changed = cloneFixtures(from: sources, to: targets, options: CloneOptions())
            return "Clonadas \(sources.count) → \(targets.count) (\(changed) cues/presets)"
        }
    }

    // MARK: - Design API (foton-design MCP / CLI)

    @ObservationIgnored let designServer = DesignServer()

    /// Runs a layout design operation on the open show; changes are one undo step.
    func applyDesign(_ request: [String: Any]) throws -> [String: Any] {
        var copy = storage
        var result = try DesignOps.apply(request, to: &copy, library: allProfiles)
        if let op = request["op"] as? String, !DesignOps.readOnly.contains(op) {
            show = copy
            result["show"] = fileURL?.lastPathComponent ?? "sin guardar"
        }
        return result
    }

    // MARK: - Library

    func importLibrary() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json] + [UTType(filenameExtension: "gdtf")].compactMap { $0 }
        panel.allowsMultipleSelection = true
        panel.message = "Elige perfiles GDTF (.gdtf), de Open Fixture Library (.json) o exportados por STROB3"
        guard panel.runModal() == .OK else { return }
        var errors: [String] = []
        for url in panel.urls {
            do {
                for profile in try LibraryImporter.load(url: url) { addToLibrary(profile) }
            } catch {
                errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if !errors.isEmpty { alert("Algunos archivos no se importaron", errors.joined(separator: "\n")) }
    }

    /// Adds a profile to the show's library, replacing an older copy of the same fixture.
    func addToLibrary(_ profile: FixtureProfile) {
        show.library.removeAll { $0.id == profile.id }
        show.library.append(profile)
    }

    // MARK: - MVR (Depence, grandMA3, Vectorworks…)

    func exportMVR() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "mvr")].compactMap { $0 }
        panel.nameFieldStringValue = "\(showName).mvr"
        panel.message = "El rig de STROB3 (luminarias, patch, posiciones y rotaciones) para Depence u otro software"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try MVR.export(show.fixtures, layerName: showName).write(to: url)
        } catch {
            alert("No se pudo exportar el MVR", error.localizedDescription)
        }
    }

    /// Patch list for the crew: CSV and a printable HTML page with the check of overlaps, unpatched fixtures
    /// and universes without a node, in a folder (by default the show's). Opens the HTML when done.
    func exportPatchList() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Exportar aquí"
        panel.message = "Carpeta para el patch list (CSV y HTML para imprimir)"
        panel.directoryURL = fileURL?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let snapshot = show
        let title = showName
        // Off the main thread, so the output never waits on the disk.
        Task.detached(priority: .utility) {
            do {
                let urls = try PatchList.write(snapshot, title: title, to: folder)
                await MainActor.run { _ = NSWorkspace.shared.open(urls.html) }
            } catch {
                await MainActor.run { self.alert("No se pudo exportar el patch list", error.localizedDescription) }
            }
        }
    }

    /// The rig (MVR with GDTFs) and the programming (Lua) for grandMA3, side by side in one folder.
    func exportGrandMA3() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Exportar aquí"
        panel.message = "Carpeta para el MVR (rig) y el Lua (grupos, presets, cues y phasers) de grandMA3"
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("MALightingTechnology/gma3_library")
        if FileManager.default.fileExists(atPath: library.path) { panel.directoryURL = library }
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let base = showName.replacingOccurrences(of: "/", with: "-")
        // MA3 lists the MVR files of gma3_library/mvr in Partial Show Read.
        let mvrFolder = folder.lastPathComponent == "gma3_library" ? folder.appendingPathComponent("mvr") : folder
        try? FileManager.default.createDirectory(at: mvrFolder, withIntermediateDirectories: true)
        let mvr = mvrFolder.appendingPathComponent("\(base).mvr")
        let lua = folder.appendingPathComponent("\(base).lua")
        // Pattern videos go where MA3 looks for them (gma3_library/media/videos).
        let videoFolder = folder.lastPathComponent == "gma3_library" ? folder.appendingPathComponent("media/videos") : folder
        let snapshot = show
        var options = MA3Export.Options()
        var videos: [(PixelEffect, URL)] = []
        for p in snapshot.patterns {
            let safe = p.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: " ", with: "_")
            let url = videoFolder.appendingPathComponent("\(base)-\(safe).mp4")
            options.patternVideos[p.id] = url.lastPathComponent
            videos.append((p, url))
        }
        let name = showName
        // Rendering the videos takes seconds: off the main thread, so the output never waits.
        Task.detached(priority: .utility) {
            var failures: [String] = []
            do {
                try FileManager.default.createDirectory(at: videoFolder, withIntermediateDirectories: true)
                try MVR.export(snapshot.fixtures, layerName: name).write(to: mvr)
                try MA3Export.lua(snapshot, name: base, options: options).write(to: lua, atomically: true, encoding: .utf8)
                for (pattern, url) in videos {
                    do {
                        _ = try PatternExport.writeVideo(pattern, fixtures: snapshot.fixtures, bpm: snapshot.bpm, to: url)
                    } catch {
                        failures.append("\(pattern.name): \(error.localizedDescription)")
                    }
                }
            } catch {
                await MainActor.run { self.alert("No se pudo exportar para grandMA3", error.localizedDescription) }
                return
            }
            let patternsNote = videos.isEmpty ? "" : """

            3. Patrones de píxeles: cada uno quedó como video en \(videoFolder.path) y como un grupo con sus celdas en la Selection Grid. En MA3 importa el video al pool de Videos, crea un Bitmap con ese video (Content Mode: Clip) y aplícalo al grupo del patrón (At Bitmap). Activa antes el software de terceros (Menu → Settings → Software Update → EULA).
            """
            let failureNote = failures.isEmpty ? "" : "\n\nNo se pudieron renderizar: " + failures.joined(separator: "; ")
            await MainActor.run {
                self.alert("Exportado para grandMA3", """
                1. En MA3 importa el rig: Menu → Show Creator → Partial Show Read → MVR → \(mvr.lastPathComponent) (debe estar en gma3_library/mvr).
                2. Luego escribe en la línea de comandos:
                LuaFile "\(lua.path)"
                Crea grupos, presets, una secuencia por lista de cues y una por phaser, en los executors de la página 1.
                """ + patternsNote + failureNote)
            }
        }
    }

    func importMVR() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "mvr")].compactMap { $0 }
        panel.message = "Un MVR exportado desde Depence, grandMA3, Vectorworks…"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let scene = try MVR.load(Data(contentsOf: url))
            alert("MVR importado", importMVR(scene))
        } catch {
            alert("No se pudo leer el MVR", error.localizedDescription)
        }
    }

    /// Adds the scene's fixtures, or updates the ones Foton exported before (same UUID). Returns a summary.
    @discardableResult
    func importMVR(_ scene: MVR.Scene) -> String {
        var fixtures = show.fixtures
        var library = show.library
        var created = 0, updated = 0
        var missing = Set<String>()
        var profilesBySpec: [String: FixtureProfile] = [:]
        func profile(for item: MVR.Item) -> FixtureProfile {
            if let p = profilesBySpec[item.gdtfSpec] { return p }
            var found: FixtureProfile?
            if let data = scene.gdtf[item.gdtfSpec], let p = try? GDTFImporter.load(data: data) {
                found = p
                library.removeAll { $0.id == p.id }
                library.append(p)
            } else {
                let spec = item.gdtfSpec.lowercased()
                let all = allProfiles + library
                found = all.first { MVR.specName($0).lowercased() == spec }
                    ?? all.first { spec.contains($0.name.lowercased()) && !$0.name.isEmpty }
            }
            let result = found ?? {
                // No GDTF and nothing similar: a 1-channel placeholder so the position and patch aren't lost.
                missing.insert(item.gdtfSpec)
                let name = (item.gdtfSpec as NSString).deletingPathExtension
                let p = FixtureProfile(manufacturer: "MVR", name: name.isEmpty ? "Sin perfil" : name,
                                       modes: [FixtureMode(name: item.gdtfMode.isEmpty ? "1ch" : item.gdtfMode,
                                                           channels: [ChannelDefinition(name: "Dimmer", kind: .intensity)])])
                library.removeAll { $0.id == p.id }
                library.append(p)
                return p
            }()
            profilesBySpec[item.gdtfSpec] = result
            return result
        }
        let usedNumbers = Set(fixtures.map(\.number))
        for item in scene.items {
            if let i = fixtures.firstIndex(where: { $0.id == item.uuid }) {
                fixtures[i].name = item.name
                if item.number > 0 { fixtures[i].number = item.number }
                fixtures[i].universe = item.universe
                fixtures[i].address = item.address
                fixtures[i].position = item.position
                fixtures[i].rotation = item.rotation
                updated += 1
                continue
            }
            let p = profile(for: item)
            let mode = p.modes.firstIndex { $0.name == item.gdtfMode } ?? 0
            var f = Fixture(name: item.name, profile: p, modeIndex: mode, universe: item.universe, address: item.address,
                            position: item.position, rotation: item.rotation)
            f.id = item.uuid
            f.number = item.number > 0 && !usedNumbers.contains(item.number) ? item.number : 0
            fixtures.append(f)
            created += 1
        }
        show.library = library
        show.fixtures = fixtures
        show.assignFixtureNumbers()
        var summary = "\(created) luminarias nuevas, \(updated) actualizadas."
        if !missing.isEmpty {
            summary += "\n\nSin perfil (el MVR no traía su GDTF; quedaron como dimmer de 1 canal, cámbiales el perfil en el patch): "
                + missing.sorted().joined(separator: ", ")
        }
        return summary
    }

    func exportProfile(_ profile: FixtureProfile) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(profile.manufacturer) \(profile.name).json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do { try encoder.encode(profile).write(to: url) } catch { alert("No se pudo exportar", error.localizedDescription) }
    }

    // MARK: - Files

    private func resetRuntime() {
        programmerStorage.clear()
        playbacks = [:]
        markerFade = nil
        outputFixtures = []
        mixedFixtures = []
        selection = []
        selectedListID = storage.cueLists.first?.id
        activeMarkerID = Marker.mainID
        commandFeedback = nil
    }

    /// Replaces the whole show (no prompts): clean, no undo history.
    private func replaceShow(_ newShow: Show, url: URL?) {
        isDemo = false
        restoring = true
        storage = newShow
        restoring = false
        fileURL = url
        structureRevision &+= 1
        resetRuntime()
        markClean()
    }

    /// Starts an empty show without asking (used to build the demo).
    /// The sample show loaded on first launch: the UI tells the user, since its output starts off.
    var isDemo = false
    /// The user closed the first-light hint this session.
    var startHintDismissed = false

    func startEmptyShow() {
        replaceShow(Show(), url: nil)
    }

    func markClean() {
        hasUnsavedChanges = false
        resetUndo()
        removeAutosave()
    }

    func newShow() {
        guard confirmDiscardChanges() else { return }
        startEmptyShow()
    }

    func openDemo() {
        guard confirmDiscardChanges() else { return }
        loadDemo()
    }

    func openShow() {
        guard confirmDiscardChanges() else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        load(url)
    }

    func openShow(at url: URL) {
        guard confirmDiscardChanges() else { return }
        load(url)
    }

    @discardableResult
    private func load(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else {
            forgetRecent(url)
            alert("No se encontró el show", "\(url.path) ya no existe; se quitó de Recientes.")
            return false
        }
        do {
            replaceShow(try JSONDecoder().decode(Show.self, from: Data(contentsOf: url)), url: url)
            noteRecent(url)
            return true
        } catch {
            alert("No se pudo abrir el show", error.localizedDescription)
            return false
        }
    }

    /// Returns true if the show was written.
    @discardableResult
    func saveShow(as: Bool = false) -> Bool {
        var url = fileURL
        if url == nil || `as` {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = "\(showName == "Sin título" ? "Show" : showName).foton.json"
            guard panel.runModal() == .OK else { return false }
            url = panel.url
        }
        guard let url else { return false }
        do {
            try ShowFile.encode(show).write(to: url, options: .atomic)
            fileURL = url
            noteRecent(url)
            hasUnsavedChanges = false
            removeAutosave()
            return true
        } catch {
            alert("No se pudo guardar", error.localizedDescription)
            return false
        }
    }

    /// Asks to save unsaved changes. Returns false if the user cancels.
    func confirmDiscardChanges() -> Bool {
        guard hasUnsavedChanges else { return true }
        let a = NSAlert()
        a.messageText = "¿Guardar los cambios de «\(showName)»?"
        a.informativeText = "Si no los guardas, se perderán."
        a.addButton(withTitle: "Guardar")
        a.addButton(withTitle: "No guardar")
        a.addButton(withTitle: "Cancelar")
        switch a.runModal() {
        case .alertFirstButtonReturn: return saveShow()
        case .alertSecondButtonReturn:
            removeAutosave()
            return true
        default: return false
        }
    }

    var showName: String {
        fileURL?.deletingPathExtension().deletingPathExtension().lastPathComponent ?? "Sin título"
    }

    /// For the app delegate: may the app quit?
    func shouldTerminate() -> Bool {
        confirmDiscardChanges()
    }

    // MARK: - Recent files

    static let recentsKey = "recentShows"
    static let maxRecents = 10

    /// Most recent first. Stored as paths in UserDefaults (the app isn't sandboxed, so plain paths reopen fine).
    private(set) var recentFiles: [URL] = (UserDefaults.standard.stringArray(forKey: ShowController.recentsKey) ?? [])
        .map { URL(fileURLWithPath: $0) }

    private func noteRecent(_ url: URL) {
        var list = recentFiles.filter { $0.standardizedFileURL != url.standardizedFileURL }
        list.insert(url, at: 0)
        recentFiles = Array(list.prefix(Self.maxRecents))
        storeRecents()
    }

    private func forgetRecent(_ url: URL) {
        recentFiles.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
        storeRecents()
    }

    func clearRecents() {
        recentFiles = []
        storeRecents()
    }

    private func storeRecents() {
        UserDefaults.standard.set(recentFiles.map(\.path), forKey: Self.recentsKey)
    }

    // MARK: - Launch, autosave and recovery

    static let reopenKey = "reopenLastShow"
    static let autosaveSourceKey = "autosaveSource"
    static let autosaveInterval: TimeInterval = 60

    var reopenLastShow: Bool {
        get { UserDefaults.standard.object(forKey: Self.reopenKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.reopenKey) }
    }

    private static var autosaveURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Foton", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Each build (release app, dev app, bare binary) keeps its own autosave so they never recover each other's.
        let id = Bundle.main.bundleIdentifier ?? "sin-bundle"
        return dir.appendingPathComponent(id == "com.fran.foton" ? "Autoguardado.foton.json" : "Autoguardado-\(id).foton.json")
    }

    /// Called once when the first window appears: recover an autosave, reopen the last show, or load the demo.
    func launch() {
        guard !launched else { return }
        launched = true
        remote.controller = self
        remote.start()
        FotonP1M.shared.start(self)
        gamepad.start(self)
        djlink.onMasterBeat = { [weak self] bpm, beatInBar in
            guard let self, self.storage.showlist.followMasterBPM, bpm > 20 else { return }
            self.storage.bpm = (bpm * 10).rounded() / 10
            self.clock.align(toBeatInBar: beatInBar)
            self.lastMasterBeat = self.now
        }
        djlink.start()
        if audioSource == .input { setAudioSource(.input) }
        if recoverAutosave() { return }
        if reopenLastShow, let last = recentFiles.first, FileManager.default.fileExists(atPath: last.path), load(last) {
            return
        }
        loadDemo()
    }

    /// Writes unsaved changes to Application Support so a crash or force quit doesn't lose them.
    private func autosave() {
        guard hasUnsavedChanges else { return }
        do {
            try JSONEncoder().encode(storage).write(to: Self.autosaveURL, options: .atomic)
            UserDefaults.standard.set(fileURL?.path ?? "", forKey: Self.autosaveSourceKey)
        } catch {
            // Best effort; the next tick tries again.
        }
    }

    private func removeAutosave() {
        try? FileManager.default.removeItem(at: Self.autosaveURL)
        UserDefaults.standard.removeObject(forKey: Self.autosaveSourceKey)
    }

    /// An autosave left behind means the last session ended with unsaved changes.
    private func recoverAutosave() -> Bool {
        let url = Self.autosaveURL
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let source = UserDefaults.standard.string(forKey: Self.autosaveSourceKey).flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        let name = source?.deletingPathExtension().deletingPathExtension().lastPathComponent ?? "Sin título"
        let a = NSAlert()
        a.messageText = "Hay cambios sin guardar de la sesión anterior"
        a.informativeText = "STROB3 se cerró con cambios sin guardar en «\(name)». ¿Quieres recuperarlos?"
        a.addButton(withTitle: "Recuperar")
        a.addButton(withTitle: "Descartar")
        guard a.runModal() == .alertFirstButtonReturn,
              let recovered = try? JSONDecoder().decode(Show.self, from: Data(contentsOf: url)) else {
            removeAutosave()
            return false
        }
        replaceShow(recovered, url: source)
        hasUnsavedChanges = true // still needs saving
        autosave()
        return true
    }

    private func alert(_ title: String, _ message: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.runModal()
    }
}

