import AVFoundation
import FotonCore
import Foundation
import Observation
import UIKit

/// Runs a Foton show on the iPad: the same engine as Foton on the Mac (`ShowRunner` → `LightEngine` → `OutputPump`).
/// DMX is computed and sent from their own threads at 40 Hz; the main thread only hands them the state,
/// so nothing in the UI, the network or the audio can stall the output (the last frame is repeated).
@MainActor @Observable
final class ShowHost {
    static let frameRate = 40.0

    let runner = ShowRunner()
    @ObservationIgnored private let pump = OutputPump()
    var outputStatistics: OutputStatistics { pump.statistics }
    var renderMetrics: FrameMetrics? { engine.performance }
    @ObservationIgnored private lazy var engine = LightEngine(pump: pump, clock: showClock)
    @ObservationIgnored private let showClock = ShowClock()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var ticks = 0
    /// Where the controls get the state from (FotonLink in show mode).
    @ObservationIgnored var onStatus: ((RemoteStatus) -> Void)?

    private(set) var showName = "Sin show"
    private(set) var fileURL: URL?
    private(set) var message: String?
    private(set) var outputError: String?
    private(set) var isRunning = false
    /// Bumps on every edit of phasers, patterns or the patch, so the edit tabs refresh.
    private(set) var revision = 0

    /// Edits the running show (phasers, pixel patterns, patch). «Guardar» writes it to the file.
    func edit(_ body: (ShowRunner) -> Void) {
        body(runner)
        revision &+= 1
    }

    // MARK: Output on this iPad

    /// Network interface to send from ("" = the system decides, usually Wi-Fi or the Ethernet adapter).
    var interface = UserDefaults.standard.string(forKey: "show.interface") ?? "" {
        didSet { UserDefaults.standard.set(interface, forKey: "show.interface"); applyOutput() }
    }
    /// Destination instead of the show's broadcast address ("" = the show's own, with its routes).
    var hostOverride = UserDefaults.standard.string(forKey: "show.host") ?? "" {
        didSet { UserDefaults.standard.set(hostOverride, forKey: "show.host"); applyOutput() }
    }
    var outputEnabled = UserDefaults.standard.object(forKey: "show.output") as? Bool ?? true {
        didSet { UserDefaults.standard.set(outputEnabled, forKey: "show.output"); applyOutput() }
    }

    // MARK: Audio

    enum AudioSource: String, CaseIterable, Identifiable {
        case off = "Apagado"
        case input = "Micrófono o interfaz"
        case osc = "R3NE Bands (OSC)"
        var id: String { rawValue }
    }

    private(set) var audioSource = AudioSource(rawValue: UserDefaults.standard.string(forKey: "show.audio") ?? "") ?? .off
    var oscBandsPort = UserDefaults.standard.object(forKey: "show.bandsPort") as? Int ?? 8000 {
        didSet { UserDefaults.standard.set(oscBandsPort, forKey: "show.bandsPort"); if audioSource == .osc { startAudio() } }
    }
    @ObservationIgnored let audioInput = LiveAudioInput()
    @ObservationIgnored private let oscBands = OSCBandsInput()
    @ObservationIgnored private var oscServer: OSCServer?
    private(set) var audioError: String?
    /// For the meters, refreshed at UI rate.
    private(set) var bands = AudioBands()
    private(set) var hits: Set<AudioBand> = []
    private(set) var audioLinkCount = 0

    // MARK: Ableton Link (only when the SDK is in the build, as on the Mac)

    @ObservationIgnored let abletonLink = AbletonLinkService()
    @ObservationIgnored private var linkTempo = LinkTempoSync()

    // MARK: Lifecycle

    func start() {
        guard timer == nil else { return }
        restoreLastShow()
        applyOutput()
        pump.onError = { [weak self] text in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.outputError = text } }
        }
        engine.start(rate: Self.frameRate)
        pump.start(rate: Self.frameRate)
        let t = Timer(timeInterval: 1 / Self.frameRate, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.002
        RunLoop.main.add(t, forMode: .common) // keeps going while a fader is dragged
        timer = t
        isRunning = true
        if audioSource != .off { startAudio() }
    }

    private var now: Double { showClock.now }

    private func tick() {
        let time = now
        syncAbletonLink()
        let (input, kick) = currentBands()
        let engineInput = runner.tick(time: time, bands: input, externalKick: kick)
        engine.publish(engineInput)
        let latest = engine.latest
        runner.output = latest.composed
        runner.mixed = latest.mixed
        ticks &+= 1
        // Controls and meters at 20 Hz.
        if ticks % 2 == 0 {
            onStatus?(runner.status(showName: showName))
            bands = runner.lastBands
            hits = runner.audioHits
        }
    }

    private func currentBands() -> (AudioBands?, Bool?) {
        switch audioSource {
        case .off: return (nil, nil)
        case .input: return (audioInput.bands, nil)
        case .osc:
            let (b, kick) = oscBands.read()
            return (b, kick)
        }
    }

    private func syncAbletonLink() {
        guard let link = abletonLink.sample() else {
            linkTempo.reset()
            return
        }
        switch linkTempo.step(showBPM: runner.bpm, linkBPM: link.bpm, hasPeers: abletonLink.peers > 0) {
        case .adopt(let bpm): runner.followTempo(bpm)
        case .push(let bpm): abletonLink.setTempo(bpm)
        case .none: break
        }
        if abletonLink.peers > 0 { runner.lockBeat(link.beat, quantum: 4) }
    }

    func perform(_ action: RemoteAction) {
        runner.perform(action)
    }

    // MARK: Output settings

    private func applyOutput() {
        var o = runner.show.output
        // USB DMX interfaces are a Mac thing; on the iPad it's always the network.
        o.usbEnabled = false
        o.enabled = o.enabled && outputEnabled
        let name = interface.trimmingCharacters(in: .whitespaces)
        // The show's interface is the Mac's (en17…): on the iPad use the chosen one, or let the system route.
        o.interface = name.isEmpty ? nil : name
        let host = hostOverride.trimmingCharacters(in: .whitespaces)
        if !host.isEmpty {
            o.host = host
            o.routes = []
        }
        runner.outputOverride = o
    }

    var output: OutputSettings { runner.outputOverride ?? runner.show.output }

    static func interfaces() -> [NetworkInterface] { NetworkInterface.list() }

    // MARK: Audio sources

    func setAudioSource(_ source: AudioSource) {
        audioSource = source
        UserDefaults.standard.set(source.rawValue, forKey: "show.audio")
        startAudio()
    }

    private func startAudio() {
        audioInput.stop()
        oscServer = nil
        audioError = nil
        switch audioSource {
        case .off: break
        case .input:
            audioInput.start { [weak self] error in self?.audioError = error }
        case .osc:
            let bands = oscBands
            do {
                oscServer = try OSCServer(port: UInt16(clamping: oscBandsPort)) { messages, _ in
                    for m in messages {
                        if let slot = R3NEBandsOSC.slot(for: m.address), let v = m.arguments.first?.number {
                            bands.set(slot, Float(v))
                        }
                    }
                }
            } catch {
                audioError = "No se pudo abrir el puerto \(oscBandsPort): \(error.localizedDescription)"
            }
        }
    }

    // MARK: Show files

    /// Copy of the show inside the app, so it reopens after a restart even if the original moved.
    private static var lastShowURL: URL {
        URL.documentsDirectory.appendingPathComponent("Último show.json")
    }

    func open(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let show = try ShowFile.decode(data)
            try? data.write(to: Self.lastShowURL, options: .atomic)
            load(show, name: Self.name(of: url), url: url)
            UserDefaults.standard.set(showName, forKey: "show.name")
            UserDefaults.standard.set(try? url.bookmarkData(), forKey: "show.bookmark")
            message = "Abierto: \(showName)"
        } catch {
            message = "No se pudo abrir el show: \(error.localizedDescription)"
        }
    }

    private func load(_ show: Show, name: String, url: URL?) {
        runner.load(show)
        revision &+= 1
        showName = name
        fileURL = url
        audioLinkCount = show.audioLinks.count
        applyOutput()
        onStatus?(runner.status(showName: showName))
    }

    private func restoreLastShow() {
        guard let data = try? Data(contentsOf: Self.lastShowURL), let show = try? ShowFile.decode(data) else {
            // First launch: the demo show, so the app runs without a Mac or a show file.
            load(Show.demo(), name: "Demo", url: nil)
            return
        }
        var stale = false
        let url = (UserDefaults.standard.data(forKey: "show.bookmark")).flatMap {
            try? URL(resolvingBookmarkData: $0, bookmarkDataIsStale: &stale)
        }
        load(show, name: UserDefaults.standard.string(forKey: "show.name") ?? "Show", url: url)
    }

    /// The authored show, excluding cue playback and external tempo.
    func showData() throws -> Data { try ShowFile.encode(runner.document) }

    /// Writes the show back where it was opened from (Files, iCloud Drive…).
    func save() {
        guard let url = fileURL else {
            message = "Este show no tiene archivo: usa «Exportar»."
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try showData()
            try data.write(to: url, options: .atomic)
            try? data.write(to: Self.lastShowURL, options: .atomic)
            runner.markSaved()
            message = "Guardado en \(url.lastPathComponent)"
        } catch {
            message = "No se pudo guardar: \(error.localizedDescription)"
        }
    }

    /// Downloads the show open in Foton on the Mac (Foton → Ajustes → Control remoto → control web).
    /// - Parameter key: the web control's key; an address pasted with `?k=…` brings its own.
    func receive(from address: String, key: String? = nil) async {
        var text = address.trimmingCharacters(in: .whitespaces)
        if !text.contains("://") { text = "http://" + text }
        guard var components = URLComponents(string: text), components.host?.isEmpty == false else {
            message = "Dirección no válida"
            return
        }
        if components.port == nil { components.port = 8080 }
        components.path = "/api/show"
        if let key, !key.isEmpty { components.queryItems = [URLQueryItem(name: "k", value: key)] }
        guard let url = components.url else { return }
        message = "Recibiendo de \(components.host ?? "")…"
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 30
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                message = (response as? HTTPURLResponse)?.statusCode == 401
                    ? "Falta la clave del control web: pega el enlace completo que muestra STROB3 en la Mac"
                    : "STROB3 no mandó el show (¿control web encendido en la Mac?)"
                return
            }
            let show = try ShowFile.decode(data)
            let name = ((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Foton-Show")?.removingPercentEncoding)
                .flatMap { $0.isEmpty ? nil : $0 } ?? "Show de la Mac"
            // Kept in the app's folder (visible in Files → En mi iPad → Foton), so «Guardar» works.
            let file = URL.documentsDirectory.appendingPathComponent("\(name).json")
            try data.write(to: file, options: .atomic)
            try? data.write(to: Self.lastShowURL, options: .atomic)
            load(show, name: name, url: file)
            UserDefaults.standard.set(name, forKey: "show.name")
            UserDefaults.standard.set(try? file.bookmarkData(), forKey: "show.bookmark")
            message = "Recibido: \(name) (\(show.fixtures.count) luminarias, \(show.cueLists.count) executors)"
        } catch {
            message = "No se pudo recibir: \(error.localizedDescription)"
        }
    }

    static func name(of url: URL) -> String {
        var name = url.deletingPathExtension().lastPathComponent
        if name.hasSuffix(".foton") { name = String(name.dropLast(6)) }
        return name
    }
}

/// Microphone or audio interface → FFT bands (the same `BandAnalyzer` as Foton's audio input on the Mac).
/// The analysis runs on the audio thread; the engine only reads the latest bands.
@MainActor
final class LiveAudioInput {
    private var engine: AVAudioEngine?
    private let analyzer = BandAnalyzer()
    private(set) var running = false

    var bands: AudioBands { analyzer.read() }

    /// Inputs the session offers (built-in mic, USB interface…), and the one in use.
    var inputs: [AVAudioSessionPortDescription] { AVAudioSession.sharedInstance().availableInputs ?? [] }
    var currentInput: String? { AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName }

    func selectInput(_ uid: String) {
        let session = AVAudioSession.sharedInstance()
        try? session.setPreferredInput(inputs.first { $0.uid == uid })
    }

    func start(onError: @escaping @MainActor (String?) -> Void) {
        AVAudioApplication.requestRecordPermission { granted in
            Task { @MainActor in
                guard granted else {
                    onError("Sin permiso de micrófono: actívalo en Ajustes → STROB3.")
                    return
                }
                onError(self.begin())
            }
        }
    }

    private func begin() -> String? {
        stop()
        let session = AVAudioSession.sharedInstance()
        do {
            // Measurement mode: no automatic gain or voice processing, the bands see the real music.
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
            try session.setActive(true)
        } catch {
            return "No se pudo abrir el audio: \(error.localizedDescription)"
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return "La entrada no da audio" }
        analyzer.configure(sampleRate: format.sampleRate)
        let analyzer = analyzer
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in analyzer.process(buffer) }
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            return "No se pudo abrir la entrada de audio: \(error.localizedDescription)"
        }
        self.engine = engine
        running = true
        return nil
    }

    func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        running = false
        analyzer.clear()
    }
}
