// Cleaning up the microphone and turning it into words. All of it runs on this Mac.
import AVFoundation
import Foundation
import Speech

enum Voice {
    /// The microphone track with the chosen treatment, made once and kept in the recording's folder.
    static func treated(_ p: Project, denoise: Bool, level: Bool) throws -> URL? {
        guard denoise || level, FileManager.default.fileExists(atPath: p.mic.path) else { return nil }
        let out = p.file("mic-\(denoise ? "clean" : "")\(level ? "level" : "").caf")
        if FileManager.default.fileExists(atPath: out.path) { return out }
        var (pcm, rate, start) = try read(p.mic)
        if denoise { pcm = try isolate(pcm, rate) }
        if level { even(&pcm, rate) }
        // The microphone can start later than the screen. Silence keeps the two in step.
        let lead = [Float](repeating: 0, count: max(Int(start * rate), 0))
        try write(lead + pcm, rate, out)
        return out
    }

    /// Mono samples, their rate, and when they start in the recording.
    static func read(_ url: URL) throws -> ([Float], Double, Double) {
        let asset = AVURLAsset(url: url)
        let wait = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var found: (AVAssetTrack, CMTimeRange)?
        Task.detached {
            if let t = try? await asset.loadTracks(withMediaType: .audio).first, let r = try? await t.load(.timeRange) { found = (t, r) }
            wait.signal()
        }
        wait.wait()
        guard let (track, _) = found else { throw VitrineError("There's no sound in this recording.") }
        let r = try AVAssetReader(asset: asset)
        let rate = 48_000.0
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false])
        r.add(o)
        guard r.startReading() else { throw r.error ?? VitrineError("The sound can't be read.") }
        var out: [Float] = []
        var first: Double?
        while let s = o.copyNextSampleBuffer(), let b = s.dataBuffer {
            if first == nil { first = s.presentationTimeStamp.seconds }
            let n = CMBlockBufferGetDataLength(b) / 4
            let at = out.count
            out.append(contentsOf: repeatElement(0, count: n))
            out.withUnsafeMutableBytes { p in _ = CMBlockBufferCopyDataBytes(b, atOffset: 0, dataLength: n * 4, destination: p.baseAddress! + at * 4) }
        }
        return (out, rate, first ?? 0)
    }

    private static func write(_ x: [Float], _ rate: Double, _ url: URL) throws {
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).caf")
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
        do {
            let f = try AVAudioFile(forWriting: temp, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false], commonFormat: .pcmFormatFloat32, interleaved: false)
            var i = 0
            while i < x.count {
                let n = min(65_536, x.count - i)
                let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n))!
                b.frameLength = AVAudioFrameCount(n)
                x.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress! + i, count: n) }
                try f.write(from: b)
                i += n
            }
        }
        try FileManager.default.moveItem(at: temp, to: url)
    }

    /// Apple's voice isolation, run faster than real time.
    static func isolate(_ x: [Float], _ rate: Double) throws -> [Float] {
        let engine = AVAudioEngine(), node = AVAudioPlayerNode()
        let unit = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
        try engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 4096)
        engine.attach(node); engine.attach(unit)
        engine.connect(node, to: unit, format: fmt)
        engine.connect(unit, to: engine.mainMixerNode, format: fmt)
        AudioUnitSetParameter(unit.audioUnit, kAUSoundIsolationParam_WetDryMixPercent, kAudioUnitScope_Global, 0, 88, 0)
        try engine.start()
        let late = Int((unit.auAudioUnit.latency * rate).rounded())
        let src = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(x.count + late + 4096))!
        src.frameLength = src.frameCapacity
        src.floatChannelData![0].update(repeating: 0, count: Int(src.frameCapacity))
        x.withUnsafeBufferPointer { src.floatChannelData![0].update(from: $0.baseAddress!, count: x.count) }
        node.scheduleBuffer(src)
        node.play()
        let b = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096)!
        var out: [Float] = []
        out.reserveCapacity(x.count + late)
        while out.count < x.count + late {
            guard try engine.renderOffline(4096, to: b) == .success, b.frameLength > 0 else { break }
            out.append(contentsOf: UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
        }
        engine.stop()
        out.removeFirst(min(late, out.count))
        if out.count > x.count { out.removeLast(out.count - x.count) }
        // If the unit isn't available it renders silence. The original is better than nothing.
        let was = x.reduce(0) { $0 + abs($1) }, now = out.reduce(0) { $0 + abs($1) }
        if was > 1, now < was * 0.001 { throw VitrineError("Noise reduction isn't available on this Mac.") }
        return out
    }

    /// Brings quiet and loud speech to about the same level, without lifting the pauses between.
    static func even(_ x: inout [Float], _ rate: Double) {
        let hop = Int(rate / 100)
        let n = x.count / hop
        guard n > 10 else { return }
        var db = [Float](repeating: -90, count: n)
        for i in 0..<n {
            var s: Float = 0
            for j in 0..<hop { let v = x[i * hop + j]; s += v * v }
            db[i] = 10 * log10(s / Float(hop) + 1e-9)
        }
        let loud = db.sorted()[Int(Double(n) * 0.9)], floor = max(loud - 28, -58)
        let target: Float = -20
        var gain = target - loud, gains = [Float](repeating: 0, count: n)
        var held = gain
        for i in 0..<n {
            if db[i] > floor {
                // The average level of the speech around this moment.
                var s: Float = 0, c: Float = 0
                for j in max(0, i - 60)..<min(n, i + 60) where db[j] > floor { s += db[j]; c += 1 }
                held = min(max(target - s / max(c, 1), -18), 24)
            }
            gain += (held - gain) * (held < gain ? 0.06 : 0.025)
            gains[i] = gain
        }
        for i in 0..<x.count {
            let f = Float(i) / Float(hop), a = min(Int(f), n - 1), b = min(a + 1, n - 1)
            let g = pow(10, (gains[a] + (gains[b] - gains[a]) * (f - Float(a))) / 20)
            // A soft ceiling instead of clipping.
            let v = x[i] * g
            x[i] = abs(v) < 0.6 ? v : (v > 0 ? 1 : -1) * (0.6 + 0.36 * tanh((abs(v) - 0.6) / 0.36))
        }
    }

    /// Words with their times, from the on-device speech model.
    static func transcribe(_ url: URL, locale: String) async throws -> [Word] {
        guard let loc = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: locale)) else { throw VitrineError("Captions don't support \(locale) on this Mac.") }
        let t = SpeechTranscriber(locale: loc, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        try await AssetInventory.assetInstallationRequest(supporting: [t])?.downloadAndInstall()
        let (pcm, rate, start) = try read(url)
        guard let fmt = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else { throw VitrineError("The speech model isn't available.") }
        let src = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
        guard let conv = AVAudioConverter(from: src, to: fmt), let a = AVAudioPCMBuffer(pcmFormat: src, frameCapacity: AVAudioFrameCount(max(pcm.count, 1))),
              let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(Double(pcm.count) * fmt.sampleRate / rate) + 64) else { throw VitrineError("The sound can't be converted.") }
        a.frameLength = AVAudioFrameCount(pcm.count)
        pcm.withUnsafeBufferPointer { if let p = $0.baseAddress { a.floatChannelData![0].update(from: p, count: pcm.count) } }
        var fed = false
        var err: NSError?
        nonisolated(unsafe) let whole = a
        conv.convert(to: b, error: &err) { _, s in
            if fed { s.pointee = .endOfStream; return nil }
            fed = true; s.pointee = .haveData; return whole
        }
        if let err { throw err }
        let analyzer = SpeechAnalyzer(modules: [t])
        async let words: [Word] = {
            var out: [Word] = []
            for try await r in t.results {
                for run in r.text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    let w = String(r.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    if w.isEmpty { continue }
                    // Punctuation can arrive by itself.
                    if w.unicodeScalars.allSatisfy({ !CharacterSet.alphanumerics.contains($0) }), !out.isEmpty { out[out.count - 1].w += w; continue }
                    let pieces = w.split(separator: " ")
                    let a = range.start.seconds + start, d = range.duration.seconds / Double(pieces.count)
                    for (i, p) in pieces.enumerated() { out.append(Word(a: a + d * Double(i), b: a + d * Double(i + 1), w: String(p))) }
                }
            }
            return out
        }()
        let (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
        input.yield(AnalyzerInput(buffer: b))
        input.finish()
        try await analyzer.start(inputSequence: stream)
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await words
    }

    /// How loud each 1/50 s is, for the timeline.
    static func peaks(_ url: URL, _ duration: Double) -> [Float] {
        guard let (x, rate, start) = try? read(url) else { return [] }
        let n = Int(duration * 50) + 1, hop = Int(rate / 50), lead = Int(start * 50)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let a = (i - lead) * hop
            guard a >= 0, a + hop <= x.count else { continue }
            var m: Float = 0
            for j in a..<(a + hop) { m = max(m, abs(x[j])) }
            out[i] = m
        }
        let top = max(out.max() ?? 1, 0.05)
        return out.map { min(pow($0 / top, 0.7), 1) }
    }
}
