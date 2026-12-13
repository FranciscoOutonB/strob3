import Foundation
#if canImport(AVFoundation)
import AVFoundation
import CoreVideo
#endif

/// A pixel pattern rendered frame by frame for another console (grandMA3 bitmaps, media servers): every pixel
/// of the effect gets its own cell of a grid, and each frame paints each cell with exactly the color the pattern
/// gives that pixel in Foton. The console then maps the video back onto the same cells (its selection grid).
public enum PatternExport {
    /// Where each pixel of the effect sits on a grid of `columns` × `rows` cells (row 0 at the top).
    public struct Layout: Sendable {
        public struct Cell: Sendable {
            public let pixel: PixelEffect.Pixel
            public let x: Int
            public let y: Int
        }

        public let columns: Int
        public let rows: Int
        public let cells: [Cell]
    }

    /// Smallest grid where no two pixels share a cell, keeping the pattern's proportions (u right, v up).
    /// Falls back to the finest grid tried (512) if pixels still overlap there.
    public static func layout(_ effect: PixelEffect, fixtures: [Fixture]) -> Layout {
        let pixels = effect.pixels(fixtures)
        guard !pixels.isEmpty else { return Layout(columns: 0, rows: 0, cells: []) }
        func place(_ n: Int) -> [(x: Int, y: Int)] {
            pixels.map { (Int(($0.u * Double(n - 1)).rounded()), Int(((1 - $0.v) * Double(n - 1)).rounded())) }
        }
        var spots = place(512)
        for n in 1...512 {
            let candidate = place(n)
            if Set(candidate.map { $0.x * 1024 + $0.y }).count == candidate.count {
                spots = candidate
                break
            }
        }
        // Crop to the used area.
        let minX = spots.map(\.x).min()!, minY = spots.map(\.y).min()!
        let maxX = spots.map(\.x).max()!, maxY = spots.map(\.y).max()!
        let cells = zip(pixels, spots).map { Layout.Cell(pixel: $0, x: $1.x - minX, y: $1.y - minY) }
        return Layout(columns: maxX - minX + 1, rows: maxY - minY + 1, cells: cells)
    }

    /// Cycles after which the pattern repeats exactly, so the video loops without a jump. Noise, fire and
    /// sparkles never repeat: they get a long take and jump once per loop.
    public static func loopCycles(_ pattern: PixelPatternKind) -> Double {
        switch pattern {
        case .checker: 2
        case .plasma: 10 // its waves run at 1, 0.7 and 1.3 cycles
        case .noise, .fire, .sparkle: 16
        default: 1
        }
    }

    public static func repeatsExactly(_ pattern: PixelPatternKind) -> Bool {
        ![.noise, .fire, .sparkle].contains(pattern)
    }

    /// Seconds per cycle: from the show's tempo when the effect follows the beat, else from its speed.
    public static func secondsPerCycle(_ effect: PixelEffect, bpm: Double) -> Double {
        if effect.bpmSync { return max(effect.beatsPerCycle, 0.25) * 60 / max(bpm, 1) }
        return 1 / max(abs(effect.speed), 0.01)
    }

    /// Length of the loop in seconds (capped at a minute for the slow, never-repeating ones).
    public static func duration(_ effect: PixelEffect, bpm: Double) -> Double {
        min(loopCycles(effect.pattern) * secondsPerCycle(effect, bpm: bpm), repeatsExactly(effect.pattern) ? 600 : 60)
    }

    /// Pattern clock (cycles) at `seconds` into the loop, as Foton's own clock runs it.
    public static func cycles(_ effect: PixelEffect, seconds: Double, bpm: Double) -> Double {
        let c = seconds / secondsPerCycle(effect, bpm: bpm)
        return effect.speed < 0 ? -c : c
    }

    /// One frame: RGB 0…1 per grid cell, row by row; cells without a pixel stay black.
    /// "Color y dimmer" is the light that comes out (color × level), so the console runs the dimmer at full.
    public static func frame(_ effect: PixelEffect, layout: Layout, cycles t: Double) -> [(Double, Double, Double)] {
        var out = [(Double, Double, Double)](repeating: (0, 0, 0), count: layout.columns * layout.rows)
        let count = layout.cells.count
        for cell in layout.cells {
            let x = effect.value(cell.pixel, count: count, t: t)
            let rgb: (Double, Double, Double)
            switch effect.output {
            case .color:
                let c = GradientStop.sample(effect.gradient, at: x)
                rgb = c
            case .dimmer:
                rgb = (x, x, x)
            case .both:
                let c = GradientStop.sample(effect.gradient, at: x)
                rgb = (c.0 * x, c.1 * x, c.2 * x)
            }
            out[cell.y * layout.columns + cell.x] = rgb
        }
        return out
    }

#if canImport(AVFoundation)
    public struct VideoInfo: Sendable {
        public let url: URL
        public let columns: Int
        public let rows: Int
        /// Pixels per cell side in the video.
        public let cellSize: Int
        public let seconds: Double
        public let fps: Int
        public let loopsExactly: Bool
    }

    public enum VideoError: LocalizedError {
        case empty, writer(String)
        public var errorDescription: String? {
            switch self {
            case .empty: "El patrón no tiene píxeles (sus luminarias no están en el show)"
            case .writer(let m): "No se pudo escribir el video: \(m)"
            }
        }
    }

    /// Writes the pattern's loop as an H.264 .mp4 (30 fps; grandMA3 bitmaps output DMX at 30 Hz). Each cell is
    /// a solid square of `cellSize` pixels, big enough that video compression doesn't bleed into neighbours.
    public static func writeVideo(_ effect: PixelEffect, fixtures: [Fixture], bpm: Double, to url: URL,
                                  fps: Int = 30) throws -> VideoInfo {
        let layout = layout(effect, fixtures: fixtures)
        guard !layout.cells.isEmpty else { throw VideoError.empty }
        // Even, at most 1920×1080, at least 8 px per cell when it fits.
        var cell = max(2, min(16, 1920 / max(layout.columns, 1), 1080 / max(layout.rows, 1)))
        if cell % 2 == 1 { cell -= 1 }
        var width = layout.columns * cell, height = layout.rows * cell
        // H.264 wants dimensions of at least 16 and a multiple of 2.
        width = max(width + width % 2, 16)
        height = max(height + height % 2, 16)
        let seconds = duration(effect, bpm: bpm)
        let frames = max(Int((seconds * Double(fps)).rounded()), 1)

        try? FileManager.default.removeItem(at: url)
        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: url, fileType: .mp4) } catch { throw VideoError.writer(error.localizedDescription) }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: max(width * height * 30 * 2, 2_000_000)],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw VideoError.writer(writer.error?.localizedDescription ?? "?") }
        writer.startSession(atSourceTime: .zero)

        for i in 0..<frames {
            while !input.isReadyForMoreMediaData { usleep(1000) }
            guard let pool = adaptor.pixelBufferPool else { throw VideoError.writer("sin buffers") }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw VideoError.writer("sin buffer") }
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            memset(base, 0, stride * height)
            let rgb = frame(effect, layout: layout, cycles: cycles(effect, seconds: Double(i) / Double(fps), bpm: bpm))
            func byte(_ v: Double) -> UInt8 { UInt8(min(max(v, 0), 1) * 255 + 0.5) }
            for cy in 0..<layout.rows {
                for cx in 0..<layout.columns {
                    let c = rgb[cy * layout.columns + cx]
                    let (r, g, b) = (byte(c.0), byte(c.1), byte(c.2))
                    for py in 0..<cell {
                        var p = base + (cy * cell + py) * stride + cx * cell * 4
                        for _ in 0..<cell {
                            p[0] = b; p[1] = g; p[2] = r; p[3] = 255
                            p += 4
                        }
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        if writer.status != .completed { throw VideoError.writer(writer.error?.localizedDescription ?? "estado \(writer.status.rawValue)") }
        return VideoInfo(url: url, columns: layout.columns, rows: layout.rows, cellSize: cell, seconds: seconds, fps: fps,
                         loopsExactly: repeatsExactly(effect.pattern))
    }
#endif
}
