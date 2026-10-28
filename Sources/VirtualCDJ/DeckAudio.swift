import AVFoundation
import FotonCore

/// Plays one deck's audio file, following the deck's playhead and pitch.
@MainActor
final class DeckAudio {
    private let engine: AVAudioEngine
    private let player = AVAudioPlayerNode()
    /// Pitch like a turntable (speed and key change together).
    private let speed = AVAudioUnitVarispeed()
    /// Master Tempo: speed changes, key stays.
    private let keylock = AVAudioUnitTimePitch()
    private(set) var file: AVAudioFile?

    init(engine: AVAudioEngine) {
        self.engine = engine
        engine.attach(player)
        engine.attach(speed)
        engine.attach(keylock)
        engine.connect(speed, to: keylock, format: nil)
        engine.connect(keylock, to: engine.mainMixerNode, format: nil)
    }

    func detach() {
        player.stop()
        engine.detach(player)
        engine.detach(speed)
        engine.detach(keylock)
    }

    var volume: Float {
        get { player.volume }
        set { player.volume = newValue }
    }

    func load(_ url: URL?) throws {
        player.stop()
        file = nil
        guard let url else { return }
        let f = try AVAudioFile(forReading: url)
        engine.disconnectNodeOutput(player)
        engine.connect(player, to: speed, format: f.processingFormat)
        file = f
    }

    /// Length of the loaded file in ms.
    var lengthMs: Int? {
        file.map { Int(Double($0.length) / $0.processingFormat.sampleRate * 1000) }
    }

    /// Starts (or restarts) playback from `ms`.
    func play(fromMs ms: Double, rate: Double, masterTempo: Bool) {
        guard let file else { return }
        player.stop()
        let sampleRate = file.processingFormat.sampleRate
        let start = AVAudioFramePosition(max(ms, 0) / 1000 * sampleRate)
        guard start < file.length else { return }
        player.scheduleSegment(file, startingFrame: start, frameCount: AVAudioFrameCount(file.length - start), at: nil)
        setRate(rate, masterTempo: masterTempo)
        if !engine.isRunning { try? engine.start() }
        player.play()
    }

    func stop() {
        player.stop()
    }

    func setRate(_ rate: Double, masterTempo: Bool) {
        let r = Float(min(max(rate, 0.25), 4))
        speed.rate = masterTempo ? 1 : r
        keylock.rate = masterTempo ? r : 1
    }
}
