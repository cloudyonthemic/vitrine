// Writes the finished video.
import AVFoundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

struct ExportOptions: Codable {
    var path = ""
    /// mp4, hevc, prores or gif
    var format = "mp4"
    /// The shorter side of the picture in pixels.
    var height = 1080
    var fps = 60
}

final class Exporter: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var isStopped: Bool { lock.withLock { stopped } }
    func cancel() { lock.withLock { stopped = true } }

    static func size(_ canvas: SIMD2<Float>, _ height: Int) -> CGSize {
        let k = Float(height) / 1080
        func even(_ x: Float) -> CGFloat { CGFloat((x * k / 2).rounded() * 2) }
        return CGSize(width: even(canvas.x), height: even(canvas.y))
    }

    func run(_ p: Project, _ e: Edit, _ o: ExportOptions, voice: URL?, progress: @escaping (Double) -> Void) async throws {
        let url = URL(fileURLWithPath: o.path)
        // Written beside the target first, so a cancelled export never destroys an older file.
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).\(url.pathExtension)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let stage = Stage(Look(p, e))
        let size = Exporter.size(stage.look.plan.canvas, o.height)
        let fps = o.format == "gif" ? min(o.fps, 25) : o.fps
        let reel = try await Reel(stage, size: size, fps: fps, voice: voice)
        if o.format == "gif" { try await gif(reel, fps, temp, progress) } else { try await movie(reel, size, fps, o.format, temp, progress) }
        if isStopped { throw CancellationError() }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
    }

    private func reader(_ reel: Reel) async throws -> (AVAssetReader, AVAssetReaderVideoCompositionOutput) {
        let r = try AVAssetReader(asset: reel.asset)
        r.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: reel.duration, preferredTimescale: 60_000))
        let v = AVAssetReaderVideoCompositionOutput(videoTracks: try await reel.asset.loadTracks(withMediaType: .video), videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        v.videoComposition = reel.video
        v.alwaysCopiesSampleData = false
        r.add(v)
        return (r, v)
    }

    private func movie(_ reel: Reel, _ size: CGSize, _ fps: Int, _ format: String, _ url: URL, _ progress: @escaping (Double) -> Void) async throws {
        let (r, v) = try await reader(reel)
        let sounds = try await reel.asset.loadTracks(withMediaType: .audio)
        var audio: AVAssetReaderAudioMixOutput?
        if !sounds.isEmpty {
            let a = AVAssetReaderAudioMixOutput(audioTracks: sounds, audioSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false])
            a.audioMix = reel.mix
            a.audioTimePitchAlgorithm = .timeDomain
            a.alwaysCopiesSampleData = false
            r.add(a)
            audio = a
        }
        let w = try AVAssetWriter(outputURL: url, fileType: format == "prores" ? .mov : .mp4)
        w.shouldOptimizeForNetworkUse = format != "prores"
        var settings: [String: Any] = [AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]]
        if format == "prores" { settings[AVVideoCodecKey] = AVVideoCodecType.proRes422 } else {
            let hevc = format == "hevc"
            // Sharp text needs more than video sites suggest, so this is generous: about 20 Mbit/s for 1080p60.
            let rate = size.width * size.height * CGFloat(30 + fps) / 2 * (hevc ? 0.13 : 0.21)
            settings[AVVideoCodecKey] = hevc ? AVVideoCodecType.hevc : .h264
            var c: [String: Any] = [AVVideoAverageBitRateKey: Int(rate), AVVideoExpectedSourceFrameRateKey: fps, AVVideoMaxKeyFrameIntervalDurationKey: 2]
            if !hevc { c[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
            settings[AVVideoCompressionPropertiesKey] = c
        }
        let vi = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        vi.expectsMediaDataInRealTime = false
        w.add(vi)
        var ai: AVAssetWriterInput?
        if audio != nil {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000])
            a.expectsMediaDataInRealTime = false
            w.add(a)
            ai = a
        }
        guard r.startReading() else { throw r.error ?? VitrineError("The recording can't be read.") }
        guard w.startWriting() else { throw w.error ?? VitrineError("The video can't be written there.") }
        w.startSession(atSourceTime: .zero)

        let total = max(reel.duration, 0.01)
        await withTaskGroup(of: Void.self) { g in
            nonisolated(unsafe) let vi = vi, v = v, ai = ai, audio = audio
            g.addTask { await self.pump(vi, v, "video") { progress(min($0 / total, 1)) } }
            if let ai, let audio { g.addTask { await self.pump(ai, audio, "audio") { _ in } } }
        }
        if isStopped { r.cancelReading(); w.cancelWriting(); throw CancellationError() }
        if r.status == .failed { w.cancelWriting(); throw r.error ?? VitrineError("A frame couldn't be drawn.") }
        await w.finishWriting()
        if w.status != .completed { throw w.error ?? VitrineError("The video couldn't be saved.") }
    }

    private func pump(_ input: AVAssetWriterInput, _ out: AVAssetReaderOutput, _ name: String, _ seen: @escaping (Double) -> Void) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            nonisolated(unsafe) var finished = false
            nonisolated(unsafe) let input = input, out = out
            input.requestMediaDataWhenReady(on: DispatchQueue(label: "vitrine.export.\(name)", qos: .userInitiated)) {
                while input.isReadyForMoreMediaData, !finished {
                    let more = autoreleasepool { () -> Bool in
                        guard !self.isStopped, let b = out.copyNextSampleBuffer() else { return false }
                        seen(b.presentationTimeStamp.seconds)
                        return input.append(b)
                    }
                    if !more { finished = true; input.markAsFinished(); done.resume() }
                }
            }
        }
    }

    private func gif(_ reel: Reel, _ fps: Int, _ url: URL, _ progress: @escaping (Double) -> Void) async throws {
        let (r, v) = try await reader(reel)
        guard r.startReading() else { throw r.error ?? VitrineError("The recording can't be read.") }
        let count = max(Int(reel.duration * Double(fps)), 1)
        guard let dst = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, count, nil) else { throw VitrineError("The GIF can't be written there.") }
        CGImageDestinationSetProperties(dst, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let ci = CIContext()
        let props = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: 1.0 / Double(fps)]] as CFDictionary
        var n = 0
        while !isStopped, let s = v.copyNextSampleBuffer() {
            autoreleasepool {
                if n < count, let b = s.imageBuffer, let img = ci.createCGImage(CIImage(cvPixelBuffer: b), from: CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(b), height: CVPixelBufferGetHeight(b))) {
                    CGImageDestinationAddImage(dst, img, props)
                    n += 1
                    progress(min(Double(n) / Double(count), 1) * 0.9)
                }
            }
        }
        if isStopped { r.cancelReading(); throw CancellationError() }
        if r.status == .failed { throw r.error ?? VitrineError("A frame couldn't be drawn.") }
        guard CGImageDestinationFinalize(dst) else { throw VitrineError("The GIF couldn't be saved.") }
        progress(1)
    }
}
