// The C functions Blood calls. All of them run on the UI thread and return at once. Anything slow
// reports back as an event.
import AppKit
import AVFoundation
import Carbon.HIToolbox
import ScreenCaptureKit
import UniformTypeIdentifiers

public typealias Bytes = UnsafePointer<UInt8>?
func string(_ p: Bytes, _ n: Int) -> String {
    guard let p, n > 0 else { return "" }
    return String(decoding: UnsafeBufferPointer(start: p, count: n), as: UTF8.self)
}
func answer(_ s: String) -> UInt64 {
    Bus.shared.text = Data(s.utf8)
    return UInt64(Bus.shared.text.count)
}

final class Engine: @unchecked Sendable {
    static let shared = Engine()
    var recorder: Recorder?
    var player: Player?
    var edit = Edit()
    var exporter: Exporter?
    var shown: CVPixelBuffer?
    var still: CVPixelBuffer?
    var peaks: [Float] = []
    var thumbs: [String: CVPixelBuffer] = [:]
    var folder = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("Vitrine")
    private var saving: DispatchWorkItem?
    private var treating = ""

    struct Info: Codable { var title: String; var duration: Double; var width: Int; var height: Int; var has_camera: Bool; var has_mic: Bool; var has_system: Bool }
    struct Opened: Codable { var info: Info; var edit: Edit; var words: [Word]; var fresh: Bool }

    func open(_ path: String) {
        close()
        do {
            let p = try Project(URL(fileURLWithPath: path))
            let saved = (try? Data(contentsOf: p.file("edit.json"))).flatMap { try? JSONDecoder().decode(Edit.self, from: $0) }
            edit = saved ?? p.firstEdit()
            let m = p.meta
            opened = json(Opened(info: Info(title: m.title, duration: m.duration, width: m.width, height: m.height, has_camera: m.hasCamera, has_mic: m.hasMic, has_system: m.hasSystem), edit: edit, words: p.words, fresh: saved == nil))
            player = Player(p, edit, voice: nil)
            treat()
            let sound = p.meta.hasMic ? p.mic : p.meta.hasSystem ? p.system : nil
            peaks = []
            if let sound {
                DispatchQueue.global(qos: .utility).async {
                    let x = Voice.peaks(sound, p.meta.duration)
                    DispatchQueue.main.async { if self.player?.project === p { self.peaks = x; Bus.shared.post(.voiceReady) } }
                }
            }
        } catch { Bus.shared.post(.openFailed, 0, error.localizedDescription) }
    }
    var opened = ""
    /// The open recording looks different from its picture in the library.
    private var touched = false

    func apply(_ e: Edit) {
        guard let player else { return }
        let sound = e.denoise != edit.denoise || e.level != edit.level
        edit = e
        touched = true
        player.apply(e, voice: sound ? nil : player.voiceFile)
        if sound { treat() }
        saving?.cancel()
        let url = player.project.file("edit.json")
        let work = DispatchWorkItem { try? Project.save(e, url) }
        saving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// Makes the cleaned-up microphone track if the edit wants one.
    private func treat() {
        guard let player, player.project.meta.hasMic, edit.denoise || edit.level else { return }
        let p = player.project, e = edit
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result { try Voice.treated(p, denoise: e.denoise, level: e.level) }
            DispatchQueue.main.async {
                guard self.player?.project === p, self.edit.denoise == e.denoise, self.edit.level == e.level else { return }
                switch r {
                case .success(let url): self.player?.apply(self.edit, voice: url); Bus.shared.post(.voiceReady)
                case .failure(let x): Bus.shared.post(.voiceFailed, 0, x.localizedDescription)
                }
            }
        }
    }

    func close() {
        guard let p = player else { return }
        saving?.perform(); saving = nil
        p.close()
        if touched { picture(p.project.url) }
        touched = false
        player = nil
        shown = nil
        still = nil
        glow = nil
        film = [:]; filming = []; camera = nil
        exporter?.cancel()
    }

    // MARK: Light and film

    private let lamp = Renderer()
    private var glow: CVPixelBuffer?
    private var glows: [String: CVPixelBuffer] = [:]
    /// What the picture on screen throws on the glass around it.
    func glow(share: SIMD2<Float>) -> CVPixelBuffer? {
        guard let b = shown else { return nil }
        glow = lamp.glow(b, share: share, strength: 1)
        return glow
    }
    /// The same for a recording in the library.
    func glow(_ path: String, share: SIMD2<Float>) -> CVPixelBuffer? {
        if let g = glows[path] { return g }
        guard let b = thumb(path), let g = lamp.glow(b, share: share, strength: 1) else { return nil }
        glows[path] = g
        return g
    }

    /// Small frames of the recording for the timeline, by their time in milliseconds.
    private var film: [Int: CVPixelBuffer] = [:]
    private var filming: Set<Int> = []
    private var camera: AVAssetImageGenerator?
    static let filmSize = CGSize(width: 192, height: 120)
    /// The frame at `ms`, or nil until it has been made. `film` says when more are ready.
    func frame(_ ms: Int) -> CVPixelBuffer? {
        if let b = film[ms] { return b }
        guard let p = player?.project, filming.insert(ms).inserted else { return nil }
        let g = camera ?? {
            let g = AVAssetImageGenerator(asset: AVURLAsset(url: p.screen))
            g.maximumSize = CGSize(width: Self.filmSize.width * 1.6, height: Self.filmSize.height * 1.6)
            g.appliesPreferredTrackTransform = true
            let near = CMTime(seconds: 0.25, preferredTimescale: 600)
            g.requestedTimeToleranceBefore = near; g.requestedTimeToleranceAfter = near
            camera = g
            return g
        }()
        let at = min(Double(ms) / 1000, max(p.meta.duration - 0.1, 0))
        Task { @MainActor in
            let img = try? await g.image(at: CMTime(seconds: at, preferredTimescale: 600)).image
            guard self.player?.project === p else { return }
            self.filming.remove(ms)
            guard let img, let b = Self.buffer(img, Int(Self.filmSize.width), Int(Self.filmSize.height), fill: true) else { return }
            if self.film.count > 400 { self.film = [:] }
            self.film[ms] = b
            Bus.shared.post(.film)
        }
        return nil
    }

    // MARK: Library

    struct Entry: Codable { var path: String; var title: String; var created: Double; var duration: Double; var kind: String }

    func library() -> [Entry] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.pathExtension == "vitrine" }.compactMap { u in
            guard let d = try? Data(contentsOf: u.appendingPathComponent("meta.json")), let m = try? JSONDecoder().decode(Meta.self, from: d) else { return nil }
            return Entry(path: u.path, title: m.title, created: m.created, duration: m.duration, kind: m.kind)
        }.sorted { $0.created > $1.created }
    }

    private func poster(_ p: Project, _ b: CVPixelBuffer) {
        let ci = CIImage(cvPixelBuffer: b, options: [.colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
        let k = 1440 / max(ci.extent.width, 1)
        let small = ci.applyingFilter("CILanczosScaleTransform", parameters: ["inputScale": min(k, 1)])
        if let d = CIContext().jpegRepresentation(of: small, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) { try? d.write(to: p.file("poster.jpg")) }
        thumbs[p.url.path] = nil
        glows[p.url.path] = nil
        if cover?.path == p.url.path { cover = nil }
    }

    /// The picture of a recording, or nil until it has been made.
    func thumb(_ path: String, large: Bool = false) -> CVPixelBuffer? {
        if large, let b = cover, b.path == path { return b.picture }
        if !large, let b = thumbs[path] { return b }
        let u = URL(fileURLWithPath: path), f = u.appendingPathComponent("poster.jpg")
        if let src = CGImageSourceCreateWithURL(f as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil), let b = Self.card(img, large ? 2 : 1) {
            if large { cover = (path, b) } else { thumbs[path] = b }
            // Pictures from before version 0.2 were smaller.
            if large, img.width < 1200 { picture(u) }
            return b
        }
        picture(u)
        return nil
    }

    /// Makes the picture for the library from the start of the video. The old one stays until then.
    private func picture(_ u: URL) {
        if making.insert(u.path).inserted {
            Task.detached(priority: .utility) {
                guard let p = try? Project(u) else { return }
                let e = (try? Data(contentsOf: p.file("edit.json"))).flatMap { try? JSONDecoder().decode(Edit.self, from: $0) } ?? p.firstEdit()
                let g = AVAssetImageGenerator(asset: AVURLAsset(url: p.screen))
                g.requestedTimeToleranceBefore = .zero
                let look = Look(p, e)
                guard let (img, _) = try? await g.image(at: CMTime(seconds: min((e.clips.first?.a ?? 0) + 0.2, max(p.meta.duration - 0.2, 0)), preferredTimescale: 600)),
                      let src = Self.buffer(img, img.width, img.height), let out = makePixelBuffer(1440, Int(1440 * look.plan.canvas.y / look.plan.canvas.x) / 2 * 2) else { return }
                Renderer().draw(look, 0, screen: src, camera: nil, into: out)
                nonisolated(unsafe) let b = out
                await MainActor.run { self.poster(p, b); self.making.remove(u.path); Bus.shared.post(.library) }
            }
        }
    }
    private var making: Set<String> = []

    static func buffer(_ img: CGImage, _ w: Int, _ h: Int, fill: Bool = false) -> CVPixelBuffer? {
        guard let b = makePixelBuffer(w, h) else { return nil }
        CVPixelBufferLockBaseAddress(b, [])
        defer { CVPixelBufferUnlockBaseAddress(b, []) }
        // A new buffer isn't always empty, and pictures can be see-through.
        memset(CVPixelBufferGetBaseAddress(b)!, 0, CVPixelBufferGetDataSize(b))
        guard let c = CGContext(data: CVPixelBufferGetBaseAddress(b), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.interpolationQuality = .high
        let k = fill ? max(CGFloat(w) / CGFloat(img.width), CGFloat(h) / CGFloat(img.height)) : 0
        let r = fill ? CGRect(x: (CGFloat(w) - CGFloat(img.width) * k) / 2, y: (CGFloat(h) - CGFloat(img.height) * k) / 2, width: CGFloat(img.width) * k, height: CGFloat(img.height) * k) : CGRect(x: 0, y: 0, width: w, height: h)
        c.draw(img, in: r)
        return b
    }
    /// The first recording's picture, which is shown larger.
    private var cover: (path: String, picture: CVPixelBuffer)?
    /// Every library card is 16:10.
    private static func card(_ img: CGImage, _ k: Int) -> CVPixelBuffer? { buffer(img, 720 * k, 450 * k, fill: true) }

    func art(_ name: String) -> CVPixelBuffer? {
        if arts[name] == nil, let img = picture(name) { arts[name] = Self.buffer(img, img.width, img.height) }
        return arts[name]
    }
    private var arts: [String: CVPixelBuffer] = [:]
    /// A picture that comes with the app. Outside the app bundle it's read from the folder in `VITRINE_ART`.
    func picture(_ name: String) -> CGImage? {
        let folder = ProcessInfo.processInfo.environment["VITRINE_ART"].map { URL(fileURLWithPath: $0) } ?? Bundle.main.resourceURL
        guard let f = folder?.appendingPathComponent(name), let src = CGImageSourceCreateWithURL(f as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// Small copies of the backgrounds, for choosing one.
    func swatch(_ i: Int) -> CVPixelBuffer? {
        if swatches.isEmpty { swatches = papers.map { Renderer().paper($0.id, 192, 132) } }
        return i < swatches.count ? swatches[i] : nil
    }
    private var swatches: [CVPixelBuffer?] = []
}

// MARK: - Events

@_cdecl("vt_drain") public func vt_drain() { Bus.shared.drainPipe() }
/// Pops one event and returns its kind, or 0 when there are none. Its text is then read with `vt_text`.
@_cdecl("vt_next") public func vt_next(_ a: UnsafeMutablePointer<Int64>, _ len: UnsafeMutablePointer<UInt64>) -> Int32 {
    guard let e = Bus.shared.next() else { return 0 }
    a.pointee = e.a
    Bus.shared.text = e.text
    len.pointee = UInt64(e.text.count)
    return e.kind
}
@_cdecl("vt_text") public func vt_text(_ out: UnsafeMutablePointer<UInt8>?, _ cap: Int) -> UInt64 {
    let t = Bus.shared.text
    guard let out, cap >= t.count else { return 0 }
    t.copyBytes(to: out, count: t.count)
    return UInt64(t.count)
}

// MARK: - Start

private var hotkey: EventHotKeyRef?
/// Off for the command line and the screenshots.
private var onDesktop = false
/// What other programs ask of the app: to open recordings, and to quit.
private final class FileOpener: NSObject {
    @objc func open(_ e: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let l = e.paramDescriptor(forKeyword: keyDirectObject), l.numberOfItems > 0 else { return }
        for i in 1...l.numberOfItems { if let u = l.atIndex(i)?.fileURLValue { Bus.shared.post(.openFile, 0, u.path) } }
    }
    @objc func quit(_ e: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) { Bus.shared.post(.menuQuit) }
}
private let opener = FileOpener()

/// Opens the event pipe and returns its read end. `desktop` adds the menu bar item and the hotkey.
@_cdecl("vt_start") public func vt_start(_ desktop: Int32) -> Int32 {
    let fd = Bus.shared.open()
    guard desktop != 0 else { return fd }
    onDesktop = true
    Updating.shared.start()
    MenuBar.shared.install()
    Lights.shared.start()
    NSAppleEventManager.shared().setEventHandler(opener, andSelector: #selector(FileOpener.open(_:reply:)), forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEOpenDocuments))
    // The Dock, the updater and logging out ask it to quit this way. The window loop would take it for closing the window.
    NSAppleEventManager.shared().setEventHandler(opener, andSelector: #selector(FileOpener.quit(_:reply:)), forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEQuitApplication))
    // Control-Option-R starts and stops a recording from anywhere.
    var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in Bus.shared.post(.hotkey); return noErr }, 1, &type, nil, nil)
    RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x5654524E, id: 1), GetApplicationEventTarget(), 0, &hotkey)
    NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasConnectedNotification, object: nil, queue: .main) { _ in Bus.shared.post(.sources) }
    NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: .main) { _ in Bus.shared.post(.sources) }
    // The user may be coming back from System Settings.
    NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in Bus.shared.post(.sources) }
    return fd
}

@_cdecl("vt_folder") public func vt_folder(_ p: Bytes, _ n: Int) { let s = string(p, n); if !s.isEmpty { Engine.shared.folder = URL(fileURLWithPath: s) } }
@_cdecl("vt_library") public func vt_library() -> UInt64 { answer(json(Engine.shared.library())) }
@_cdecl("vt_thumb") public func vt_thumb(_ p: Bytes, _ n: Int) -> UInt64 { pointer(Engine.shared.thumb(string(p, n))) }
/// A larger copy, for the recording that is shown first.
@_cdecl("vt_cover") public func vt_cover(_ p: Bytes, _ n: Int) -> UInt64 { pointer(Engine.shared.thumb(string(p, n), large: true)) }
@_cdecl("vt_swatch") public func vt_swatch(_ i: Int32) -> UInt64 { pointer(Engine.shared.swatch(Int(i))) }
@_cdecl("vt_papers") public func vt_papers() -> UInt64 {
    struct P: Codable { var id: String; var name: String }
    return answer(json(papers.map { P(id: $0.id, name: $0.name) }))
}
private func pointer(_ b: CVPixelBuffer?) -> UInt64 { b.map { UInt64(UInt(bitPattern: Unmanaged.passUnretained($0).toOpaque())) } ?? 0 }

@_cdecl("vt_sources") public func vt_sources(_ phones: Int32) -> UInt64 {
    if phones != 0 { Sources.allowPhones() }
    return answer(json(Sources.list()))
}

/// macOS tells a program once, when it starts, whether it may record the screen. If the user allows it later,
/// only a new process hears about it. So while the answer is no, a short-lived copy of Vitrine asks again.
final class ScreenAccess: @unchecked Sendable {
    static let shared = ScreenAccess()
    /// Allowed since this process started: it has to be opened again to record.
    private(set) var needsReopening = false
    private var asking = false
    private var until = Date.distantPast

    /// Main thread only. `soon` keeps asking for a while, because the user was just sent to System Settings.
    func check(soon: Bool = false) {
        guard onDesktop, !needsReopening, !CGPreflightScreenCaptureAccess() else { return }
        if soon { until = Date(timeIntervalSinceNow: 300) }
        guard !asking, let me = Bundle.main.executableURL else { return }
        asking = true
        let p = Process()
        p.executableURL = me
        p.arguments = ["--may-record"]
        p.terminationHandler = { p in
            DispatchQueue.main.async {
                self.asking = false
                if p.terminationStatus == 0 { self.needsReopening = true; Bus.shared.post(.sources); return }
                if Date() < self.until { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.check() } }
            }
        }
        do { try p.run() } catch { asking = false }
    }

    /// Opens Vitrine again as soon as this process has quit.
    func reopen() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$0\" 2>/dev/null; do sleep 0.1; done; app=$1; shift; if [ $# -gt 0 ]; then exec /usr/bin/open \"$app\" --args \"$@\"; else exec /usr/bin/open \"$app\"; fi",
                       "\(getpid())", Bundle.main.bundlePath] + CommandLine.arguments.dropFirst()
        do { try p.run(); Bus.shared.post(.menuQuit) } catch { NSLog("Vitrine couldn't open itself again: %@", error.localizedDescription) }
    }
}

/// Bits: 0 screen, 1-2 camera, 3-4 microphone (0 not asked, 1 denied, 2 allowed), 5 keyboard shortcuts,
/// 6 the screen is allowed once Vitrine has been opened again.
@_cdecl("vt_permissions") public func vt_permissions() -> UInt32 {
    ScreenAccess.shared.check()
    func level(_ t: AVMediaType) -> UInt32 { switch AVCaptureDevice.authorizationStatus(for: t) { case .authorized: 2; case .notDetermined: 0; default: 1 } }
    return (CGPreflightScreenCaptureAccess() ? 1 : 0) | level(.video) << 1 | level(.audio) << 3 | (CGPreflightListenEventAccess() ? 32 : 0) | (ScreenAccess.shared.needsReopening ? 64 : 0)
}
/// 0 screen, 1 camera, 2 microphone, 3 keyboard, 4 open Vitrine again.
@_cdecl("vt_request") public func vt_request(_ what: Int32) {
    func settings(_ s: String) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + s)!) }
    func ask(_ t: AVMediaType, _ s: String) {
        if AVCaptureDevice.authorizationStatus(for: t) == .notDetermined { AVCaptureDevice.requestAccess(for: t) { _ in Bus.shared.post(.sources) } } else { settings(s) }
    }
    switch what {
    case 0: if !CGRequestScreenCaptureAccess() { settings("ScreenCapture"); ScreenAccess.shared.check(soon: true) }
    case 1: ask(.video, "Camera")
    case 2: ask(.audio, "Microphone")
    case 4: ScreenAccess.shared.reopen()
    default: if !CGRequestListenEventAccess() { settings("ListenEvent") }
    }
}

// MARK: - Recording

@_cdecl("vt_pick") public func vt_pick(_ p: Bytes, _ n: Int) { Picker.shared.begin(string(p, n)) }
@_cdecl("vt_pick_end") public func vt_pick_end() { Picker.shared.end() }
@_cdecl("vt_mirror") public func vt_mirror(_ p: Bytes, _ n: Int) { Marks.shared.camera(string(p, n)) }

@_cdecl("vt_record") public func vt_record(_ p: Bytes, _ n: Int) {
    guard Engine.shared.recorder == nil, var o = try? JSONDecoder().decode(RecordOptions.self, from: Data(string(p, n).utf8)) else { return }
    o.folder = Engine.shared.folder.path
    let r = Recorder(o)
    Engine.shared.recorder = r
    Marks.shared.frame(Pick(kind: o.kind, display: o.display, x: o.x, y: o.y, w: o.w, h: o.h))
    MenuBar.shared.show(recording: true)
    Task { @MainActor in
        do { try await r.start() } catch {
            Engine.shared.recorder = nil
            Marks.shared.frame(nil)
            MenuBar.shared.show(recording: false)
            Bus.shared.post(.recordFailed, 0, error.localizedDescription)
        }
    }
}
@_cdecl("vt_pause") public func vt_pause(_ on: Int32) { Engine.shared.recorder?.pause(on != 0) }
@_cdecl("vt_stop") public func vt_stop(_ keep: Int32) {
    guard let r = Engine.shared.recorder else { return }
    Engine.shared.recorder = nil
    Marks.shared.frame(nil)
    MenuBar.shared.show(recording: false)
    Task { @MainActor in
        do { Bus.shared.post(.stopped, 1, try await r.stop(keep: keep != 0).path) }
        catch is CancellationError { Bus.shared.post(.stopped, 0) }
        catch { Bus.shared.post(.recordFailed, 0, error.localizedDescription) }
    }
}
@_cdecl("vt_sample") public func vt_sample() {
    let dir = Engine.shared.folder
    Task.detached {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            Bus.shared.post(.sample, 1, try await Sample.make(in: dir, camera: true).path)
        } catch { Bus.shared.post(.sample, 0, error.localizedDescription) }
    }
}

// MARK: - Editing

@_cdecl("vt_open") public func vt_open(_ p: Bytes, _ n: Int) { Engine.shared.open(string(p, n)) }
@_cdecl("vt_opened") public func vt_opened() -> UInt64 { answer(Engine.shared.opened) }
@_cdecl("vt_close") public func vt_close() { Engine.shared.close() }
@_cdecl("vt_edit") public func vt_edit(_ p: Bytes, _ n: Int) -> Int32 {
    guard let e = try? JSONDecoder().decode(Edit.self, from: Data(string(p, n).utf8)) else { return 0 }
    Engine.shared.apply(e)
    return 1
}
@_cdecl("vt_auto_zoom") public func vt_auto_zoom() -> UInt64 {
    guard let p = Engine.shared.player?.project else { return answer("[]") }
    return answer(json(AutoZoom.plan(p.events, p.meta)))
}
@_cdecl("vt_play") public func vt_play(_ on: Int32) { Engine.shared.player?.play(on != 0) }
@_cdecl("vt_seek") public func vt_seek(_ t: Double) { Engine.shared.player?.seek(t) }
@_cdecl("vt_time") public func vt_time() -> Double { Engine.shared.player?.time ?? 0 }
@_cdecl("vt_fit") public func vt_fit(_ w: Int32, _ h: Int32) { Engine.shared.player?.fit(Int(w), Int(h)) }
/// The newest frame as a `CVPixelBufferRef`, kept alive until the next call. 0 when there is none.
@_cdecl("vt_frame") public func vt_frame(_ aspect: UnsafeMutablePointer<Float>) -> UInt64 {
    guard let p = Engine.shared.player, let b = p.latest else { return 0 }
    Engine.shared.shown = b
    aspect.pointee = Float(CVPixelBufferGetWidth(b)) / Float(CVPixelBufferGetHeight(b))
    return pointer(b)
}
/// Makes a small picture of the recording itself at `t` seconds, without zoom or background. `still` says when it's ready.
@_cdecl("vt_still") public func vt_still(_ t: Double) {
    guard let p = Engine.shared.player?.project else { return }
    let g = AVAssetImageGenerator(asset: AVURLAsset(url: p.screen))
    g.maximumSize = CGSize(width: 640, height: 640)
    Task { @MainActor in
        guard let (img, _) = try? await g.image(at: CMTime(seconds: t, preferredTimescale: 600)) else { return }
        Engine.shared.still = Engine.buffer(img, img.width, img.height)
        Bus.shared.post(.still)
    }
}
@_cdecl("vt_still_frame") public func vt_still_frame() -> UInt64 { pointer(Engine.shared.still) }
/// The light the newest frame throws around itself. The frame takes up `w` by `h` of it, from 0 to 1.
@_cdecl("vt_glow") public func vt_glow(_ w: Float, _ h: Float) -> UInt64 { pointer(Engine.shared.glow(share: SIMD2(w, h))) }
@_cdecl("vt_card_glow") public func vt_card_glow(_ p: Bytes, _ n: Int, _ w: Float, _ h: Float) -> UInt64 { pointer(Engine.shared.glow(string(p, n), share: SIMD2(w, h))) }
/// A small frame of the recording for the timeline, or 0 until it has been made.
@_cdecl("vt_film") public func vt_film(_ ms: Int64) -> UInt64 { pointer(Engine.shared.frame(Int(ms))) }
/// A picture from the app's own files.
@_cdecl("vt_art") public func vt_art(_ p: Bytes, _ n: Int) -> UInt64 { pointer(Engine.shared.art(string(p, n))) }
/// Copies loudness, 50 values a second, and returns how many there are.
@_cdecl("vt_peaks") public func vt_peaks(_ out: UnsafeMutablePointer<Float>?, _ cap: Int) -> UInt64 {
    let x = Engine.shared.peaks
    if let out { for i in 0..<min(cap, x.count) { out[i] = x[i] } }
    return UInt64(x.count)
}
@_cdecl("vt_words") public func vt_words(_ loc: Bytes, _ n: Int) {
    guard let p = Engine.shared.player?.project else { return }
    let locale = n > 0 ? string(loc, n) : Locale.current.identifier(.bcp47)
    guard p.meta.hasMic else { Bus.shared.post(.wordsFailed, 0, "This recording has no microphone track."); return }
    Task { @MainActor in
        do {
            var words: [Word]
            do { words = try await Voice.transcribe(p.mic, locale: locale) }
            catch { words = try await Voice.transcribe(p.mic, locale: "en-US") }
            if words.isEmpty { throw VitrineError("No speech was found.") }
            p.words = words
            try Project.save(words, p.file("words.json"))
            if let pl = Engine.shared.player, pl.project === p { pl.refresh() }
            Bus.shared.post(.words, 0, json(words))
        } catch { Bus.shared.post(.wordsFailed, 0, error.localizedDescription) }
    }
}

@_cdecl("vt_export") public func vt_export(_ p: Bytes, _ n: Int) {
    guard let pl = Engine.shared.player, let o = try? JSONDecoder().decode(ExportOptions.self, from: Data(string(p, n).utf8)) else { return }
    let x = Exporter(), e = Engine.shared.edit, project = pl.project, voice = pl.voiceFile
    Engine.shared.exporter = x
    pl.play(false)
    Task.detached(priority: .userInitiated) {
        do {
            try await x.run(project, e, o, voice: voice) { Bus.shared.post(.exportProgress, Int64($0 * 1000)) }
            Bus.shared.post(.exportDone, 0, o.path)
        } catch is CancellationError { Bus.shared.post(.exportFailed, 1) }
        catch { Bus.shared.post(.exportFailed, 0, error.localizedDescription) }
    }
}
@_cdecl("vt_export_cancel") public func vt_export_cancel() { Engine.shared.exporter?.cancel() }

// MARK: - Files

/// Asks for a file. 0 picture for the background, 1 where to save (text is `name.ext`), 2 a recording to open.
@_cdecl("vt_choose") public func vt_choose(_ what: Int32, _ p: Bytes, _ n: Int) {
    let name = string(p, n)
    // Runs after this call returns, because the panel runs its own event loop.
    DispatchQueue.main.async {
        NSApp.activate(ignoringOtherApps: true)
        if what == 1 {
            let s = NSSavePanel()
            s.nameFieldStringValue = name
            s.directoryURL = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            s.canCreateDirectories = true
            s.begin { r in Bus.shared.post(.chosen, 1, r == .OK ? s.url?.path ?? "" : "") }
        } else {
            let o = NSOpenPanel()
            if what == 0 { o.allowedContentTypes = [.image] } else { o.treatsFilePackagesAsDirectories = false; o.canChooseDirectories = true; o.directoryURL = Engine.shared.folder }
            o.begin { r in Bus.shared.post(.chosen, Int64(what), r == .OK ? o.url?.path ?? "" : "") }
        }
    }
}
@_cdecl("vt_reveal") public func vt_reveal(_ p: Bytes, _ n: Int) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: string(p, n))]) }
@_cdecl("vt_copy_file") public func vt_copy_file(_ p: Bytes, _ n: Int) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.writeObjects([URL(fileURLWithPath: string(p, n)) as NSURL])
}
/// Moves a recording to the Trash, where it can be got back.
@_cdecl("vt_trash") public func vt_trash(_ p: Bytes, _ n: Int) -> Int32 {
    let u = URL(fileURLWithPath: string(p, n))
    guard u.pathExtension == "vitrine" else { return 0 }
    return (try? FileManager.default.trashItem(at: u, resultingItemURL: nil)) != nil ? 1 : 0
}
@_cdecl("vt_rename") public func vt_rename(_ p: Bytes, _ n: Int, _ t: Bytes, _ tn: Int) {
    let u = URL(fileURLWithPath: string(p, n)).appendingPathComponent("meta.json"), title = string(t, tn)
    guard let d = try? Data(contentsOf: u), var m = try? JSONDecoder().decode(Meta.self, from: d) else { return }
    m.title = title
    try? Project.save(m, u)
    Engine.shared.player?.project.meta.title = title
}

// MARK: - The Mac

final class MenuBar: NSObject {
    static let shared = MenuBar()
    private var item: NSStatusItem?
    private var recording = false
    private let toggle = NSMenuItem(title: "New Recording", action: #selector(onToggle), keyEquivalent: "")

    func install() {
        guard item == nil else { return }
        let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        let open = NSMenuItem(title: "Show Recordings", action: #selector(onOpen), keyEquivalent: "")
        let quit = NSMenuItem(title: "Quit Vitrine", action: #selector(onQuit), keyEquivalent: "q")
        for m in [toggle, open, quit] { m.target = self }
        let updates = Updating.shared.items()
        menu.items = [toggle, open, .separator()] + updates + (updates.isEmpty ? [] : [.separator()]) + [quit]
        it.menu = menu
        item = it
        show(recording: false)
        fillAppMenu()
    }
    /// The menu with the app's name: what Mac apps have at its top, and a Quit that quits.
    private func fillAppMenu() {
        guard let m = NSApp.mainMenu?.items.first?.submenu else { return }
        for x in m.items where x.action == #selector(NSApplication.terminate(_:)) || x.keyEquivalent == "q" { x.target = self; x.action = #selector(onQuit) }
        let about = NSMenuItem(title: "About Vitrine", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        for (i, x) in ([about] + Updating.shared.items() + [.separator()]).enumerated() { m.insertItem(x, at: i) }
    }
    func show(recording on: Bool) {
        recording = on
        toggle.title = on ? "Stop Recording" : "New Recording"
        let img = Self.mark(on)
        item?.button?.image = img
    }
    /// The logo, a pointer turned into a V. While recording it's cut out of a disc.
    static func mark(_ filled: Bool) -> NSImage {
        let i = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let c = NSGraphicsContext.current!.cgContext
            if filled { c.fillEllipse(in: CGRect(x: 0.5, y: 0.5, width: 17, height: 17)); c.setBlendMode(.clear) }
            let k: CGFloat = filled ? 5 : 7.6, m = CGPoint(x: 9, y: filled ? 9.2 : 9.6)
            func side(_ x: CGFloat, _ alpha: CGFloat) {
                c.move(to: CGPoint(x: m.x, y: m.y - k)); c.addLine(to: CGPoint(x: m.x + x * k, y: m.y + 0.8 * k)); c.addLine(to: CGPoint(x: m.x, y: m.y + 0.02 * k)); c.closePath()
                c.setFillColor(CGColor(gray: 0, alpha: alpha)); c.fillPath()
            }
            side(-0.88, 1); side(0.88, filled ? 1 : 0.55)
            return true
        }
        i.isTemplate = true
        i.accessibilityDescription = filled ? "Vitrine, recording" : "Vitrine"
        return i
    }
    @objc private func onToggle() { Bus.shared.post(recording ? .menuStop : .menuNew) }
    @objc private func onOpen() { Bus.shared.post(.menuOpen) }
    @objc private func onQuit() { Bus.shared.post(.menuQuit) }
}

/// Keeps the close, minimise and zoom buttons in the middle of the app's tall title bar, and lets the
/// empty part of the bar move the window.
final class Lights {
    static let shared = Lights()
    /// `TOP` in the app, and how far the first button is from the left.
    static let bar: CGFloat = 56, left: CGFloat = 20
    private var watch: [NSObjectProtocol] = []
    func start() {
        guard watch.isEmpty else { return }
        for n in [NSWindow.didUpdateNotification, NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.didExitFullScreenNotification] {
            watch.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: nil) { n in (n.object as? NSWindow).map(Self.place) })
        }
        NSApp.windows.forEach(Self.place)
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged]) { [self] e in
            if e.type == .leftMouseDown {
                held = e.window.map { Self.empty($0, e.locationInWindow) } == true ? e : nil
                if held != nil, e.clickCount == 2 { held = nil; e.window?.performZoom(nil) }
            } else if let d = held, let w = d.window, hypot(e.locationInWindow.x - d.locationInWindow.x, e.locationInWindow.y - d.locationInWindow.y) > 3 {
                held = nil
                w.performDrag(with: d)
            }
            return e
        }
    }
    private var held: NSEvent?
    /// Whether the app has no control at `p` in the title bar.
    private static func empty(_ w: NSWindow, _ p: CGPoint) -> Bool {
        guard ours(w), let h = w.contentView?.bounds.height, p.y > h - bar else { return false }
        return Engine.shared.player == nil ? p.x > 98 && p.x < w.frame.width - 170 : p.x > 500 && p.x < w.frame.width - 220
    }
    private static func ours(_ w: NSWindow) -> Bool { w.styleMask.contains([.titled, .closable, .fullSizeContentView]) && !w.styleMask.contains(.fullScreen) && !(w is NSPanel) }
    private static func place(_ w: NSWindow) {
        guard ours(w) else { return }
        let all = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap(w.standardWindowButton)
        guard all.count == 3, let bar = all[0].superview?.superview, let whole = bar.superview else { return }
        let r = CGRect(x: 0, y: whole.bounds.height - Self.bar, width: whole.bounds.width, height: Self.bar)
        if bar.frame != r { bar.frame = r }
        for (i, b) in all.enumerated() {
            let at = CGPoint(x: left + CGFloat(i) * 23, y: ((b.superview!.bounds.height - b.frame.height) / 2).rounded())
            if b.frame.origin != at { b.setFrameOrigin(at) }
        }
    }
}

/// Shows or hides the Dock icon. The main window comes to the front with it.
@_cdecl("vt_dock") public func vt_dock(_ on: Int32) {
    guard onDesktop else { return }
    NSApp.setActivationPolicy(on != 0 ? .regular : .accessory)
    if on != 0 { NSApp.activate(ignoringOtherApps: true) }
}
/// Usable area `(x, y, w, h)` of the screen the pointer is on, from the bottom left.
@_cdecl("vt_screen") public func vt_screen(_ out: UnsafeMutablePointer<Float>, _ n: Int) {
    let s = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    guard let f = s?.visibleFrame, n >= 5 else { return }
    out[0] = Float(f.minX); out[1] = Float(f.minY); out[2] = Float(f.width); out[3] = Float(f.height); out[4] = Float(s?.backingScaleFactor ?? 2)
}
/// Runs the main thread's queue once, for a program without a window loop.
@_cdecl("vt_turn") public func vt_turn() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.002)) }
@_cdecl("vt_now_ms") public func vt_now_ms() -> Int64 { Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000) }
/// "Today, 14:05", in the user's language and time zone.
@_cdecl("vt_when") public func vt_when(_ t: Double) -> UInt64 {
    let f = DateFormatter()
    f.dateStyle = .medium; f.timeStyle = .short; f.doesRelativeDateFormatting = true
    return answer(f.string(from: Date(timeIntervalSince1970: t)))
}
