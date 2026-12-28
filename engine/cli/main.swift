// A command line for the engine, for trying things without the app and for the tests.
//   vt sample DIR [camera]          make the sample recording
//   vt record DIR SECONDS WINDOWID [PAUSE]  record one window, with a pause of PAUSE seconds halfway
//   vt render PROJECT OUT.mp4|.hevc.mp4|.mov|.gif [height] [fps] [edit.json]
//   vt shot PROJECT OUT.png T [height] [edit.json]
//   vt play PROJECT SECONDS [edit.json]   plays the live preview, and counts its frames
//   vt words PROJECT [locale]
import AppKit
import AVFoundation

setbuf(stdout, nil)
let args = Array(CommandLine.arguments.dropFirst())
func fail(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1) }
guard args.count >= 2 else { fail("vt sample|record|render|shot|play|words …") }
_ = NSApplication.shared

func edit(_ p: Project, _ path: String?) -> Edit {
    if let path { do { return try JSONDecoder().decode(Edit.self, from: Data(contentsOf: URL(fileURLWithPath: path))) } catch { fail("edit: \(error)") } }
    return p.firstEdit()
}

func run() async throws {
    let url = URL(fileURLWithPath: args[1])
    switch args[0] {
    case "sample":
        let t = Date()
        let made = try await Sample.make(in: url, camera: args.contains("camera"))
        print(made.path, String(format: "%.1fs", -t.timeIntervalSinceNow))
    case "record":
        var o = RecordOptions()
        o.kind = "window"; o.window = UInt32(args[3])!; o.folder = args[1]; o.shortcuts = false
        let r = Recorder(o)
        try await r.start()
        let half = Double(args[2])! / 2
        try await Task.sleep(for: .seconds(half))
        if args.count > 4 { r.pause(true); try await Task.sleep(for: .seconds(Double(args[4])!)); r.pause(false) }
        try await Task.sleep(for: .seconds(half))
        print(try await r.stop().path)
    case "render":
        let p = try Project(url)
        var o = ExportOptions()
        o.path = args[2]; o.height = args.count > 3 ? Int(args[3])! : 1080; o.fps = args.count > 4 ? Int(args[4])! : 60
        let ext = URL(fileURLWithPath: args[2]).pathExtension
        o.format = ext == "gif" ? "gif" : ext == "mov" ? "prores" : args[2].contains("hevc") ? "hevc" : "mp4"
        let e = edit(p, args.count > 5 ? args[5] : nil)
        let t = Date()
        let voice = try Voice.treated(p, denoise: e.denoise, level: e.level)
        try await Exporter().run(p, e, o, voice: voice) { _ in }
        print(String(format: "%.1f s of video in %.1f s", Look(p, e).plan.duration, -t.timeIntervalSinceNow))
    case "shot":
        let p = try Project(url)
        let e = edit(p, args.count > 5 ? args[5] : nil)
        let look = Look(p, e), t = Double(args[3])!
        let size = Exporter.size(look.plan.canvas, args.count > 4 ? Int(args[4])! : 1080)
        func frame(_ f: URL) async -> CVPixelBuffer? {
            let asset = AVURLAsset(url: f)
            guard let track = try? await asset.loadTracks(withMediaType: .video).first, let r = try? AVAssetReader(asset: asset) else { return nil }
            let o = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange])
            r.add(o); r.startReading()
            var last: CVPixelBuffer?
            while let s = o.copyNextSampleBuffer() { if s.presentationTimeStamp.seconds > look.plan.map.source(t) + 0.001 { break }; last = s.imageBuffer }
            return last
        }
        guard let s = await frame(p.screen), let b = makePixelBuffer(Int(size.width), Int(size.height)) else { fail("no frame") }
        Renderer().draw(look, t, screen: s, camera: p.meta.hasCamera ? await frame(p.camera) : nil, into: b)
        let cg = CIContext().createCGImage(CIImage(cvPixelBuffer: b, options: [.colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!]), from: CGRect(origin: .zero, size: size))!
        try NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
    case "play":
        let p = try Project(url), e = edit(p, args.count > 3 ? args[3] : nil), seconds = Double(args[2])!
        nonisolated(unsafe) var frames = 0, opened = false
        Bus.shared.listener = { k, _, s in if k == .frame { frames += 1 }; if k == .opened { opened = true }; if k == .openFailed { fail(s) } }
        await MainActor.run { Engine.shared.player = Player(p, e, voice: nil); Engine.shared.player!.fit(1960, 1100) }
        let t0 = Date()
        while !opened || frames == 0 { try await Task.sleep(for: .milliseconds(5)); if -t0.timeIntervalSinceNow > 10 { fail("no picture") } }
        print(String(format: "first picture after %.2f s", -t0.timeIntervalSinceNow))
        // Seeking: how long until the picture under the playhead changes.
        var waits: [Double] = []
        for i in 1...8 {
            let n = frames, t = Date()
            await MainActor.run { Engine.shared.player!.seek(Double(i) * 1.1) }
            while frames == n, -t.timeIntervalSinceNow < 2 { try await Task.sleep(for: .milliseconds(1)) }
            waits.append(-t.timeIntervalSinceNow)
        }
        print(String(format: "seek: %.0f ms, at worst %.0f ms", waits.reduce(0, +) / 8 * 1000, waits.max()! * 1000))
        await MainActor.run { Engine.shared.player!.seek(0) }
        try await Task.sleep(for: .milliseconds(400))
        let from = await MainActor.run { Engine.shared.player!.play(true); return Engine.shared.player!.time }, n = frames, t = Date()
        try await Task.sleep(for: .seconds(seconds))
        let to = await MainActor.run { Engine.shared.player!.time }
        print(String(format: "played %.2f s in %.2f s, %.1f pictures a second", to - from, -t.timeIntervalSinceNow, Double(frames - n) / -t.timeIntervalSinceNow))
    case "words":
        let p = try Project(url)
        for w in try await Voice.transcribe(p.mic, locale: args.count > 2 ? args[2] : "en-US") { print(String(format: "%6.2f %6.2f  %@", w.a, w.b, w.w)) }
    default: fail("unknown command")
    }
}
Task {
    do { try await run(); exit(0) } catch { fail("\(error.localizedDescription) \(error)") }
}
NSApplication.shared.run()
