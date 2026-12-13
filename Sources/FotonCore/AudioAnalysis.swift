import Accelerate
import AVFoundation
import Foundation
import os

/// FFT band energies on the audio thread, for live audio (Mac audio input, iPad microphone or interface).
/// Each band is normalized against its own recent peak, so it works at any volume.
public final class BandAnalyzer: @unchecked Sendable {
    private var lock = os_unfair_lock()
    private var latest = AudioBands()
    private var sampleRate = 48_000.0
    private let size = 1024
    private lazy var setup = vDSP_create_fftsetup(vDSP_Length(log2(Double(size))), FFTRadix(kFFTRadix2))
    private var window = [Float]()
    public init() {}

    /// Recent peak per band (automatic gain), decays slowly.
    private var peaks = [Float](repeating: 1e-4, count: 4)

    public func configure(sampleRate: Double) {
        self.sampleRate = sampleRate
        window = [Float](repeating: 0, count: size)
        vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_NORM))
    }

    public func clear() {
        os_unfair_lock_lock(&lock)
        latest = AudioBands()
        os_unfair_lock_unlock(&lock)
    }

    public func read() -> AudioBands {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return latest
    }

    public func process(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData, let setup, buffer.frameLength > 0 else { return }
        let n = min(Int(buffer.frameLength), size)
        // Mono mix, windowed.
        var mono = [Float](repeating: 0, count: size)
        let channels = Int(buffer.format.channelCount)
        for c in 0..<channels {
            vDSP_vadd(mono, 1, data[c], 1, &mono, 1, vDSP_Length(n))
        }
        var scale = 1 / Float(channels)
        vDSP_vsmul(mono, 1, &scale, &mono, 1, vDSP_Length(size))
        var rms: Float = 0
        vDSP_rmsqv(mono, 1, &rms, vDSP_Length(n))
        if window.count == size { vDSP_vmul(mono, 1, window, 1, &mono, 1, vDSP_Length(size)) }

        var real = [Float](repeating: 0, count: size / 2), imag = [Float](repeating: 0, count: size / 2)
        var magnitudes = [Float](repeating: 0, count: size / 2)
        real.withUnsafeMutableBufferPointer { r in
            imag.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                mono.withUnsafeBufferPointer { m in
                    m.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: size / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(size / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2(Double(size))), FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(size / 2))
            }
        }
        let binHz = sampleRate / Double(size)
        func energy(_ from: Double, _ to: Double) -> Float {
            let a = max(Int(from / binHz), 1), b = min(Int(to / binHz), size / 2 - 1)
            guard b > a else { return 0 }
            var sum: Float = 0
            vDSP_sve(Array(magnitudes[a...b]), 1, &sum, vDSP_Length(b - a + 1))
            return sqrt(sum / Float(b - a + 1))
        }
        let raw = [energy(30, 150), energy(150, 2_500), energy(2_500, 12_000), rms]
        var out = [Double](repeating: 0, count: 4)
        for i in 0..<4 {
            // Peaks rise at once and fall over ~8 s, so the bands use the full 0…1 at any volume.
            peaks[i] = max(raw[i], peaks[i] * 0.997, 1e-4)
            out[i] = Double(min(raw[i] / peaks[i], 1))
        }
        os_unfair_lock_lock(&lock)
        latest = AudioBands(low: out[0], mid: out[1], high: out[2], level: out[3])
        os_unfair_lock_unlock(&lock)
    }
}
