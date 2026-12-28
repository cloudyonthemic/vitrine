// Records the screen, camera, microphone and system sound as separate files that share one clock, and
// the pointer as data.
import AVFoundation
import AppKit
import CoreMediaIO
import ScreenCaptureKit

struct RecordOptions: Codable {
    /// display, window, area or device
    var kind = "display"
    var display: UInt32 = 0
    var window: UInt32 = 0
    /// In points from the top left of the display.
    var x = 0.0, y = 0.0, w = 0.0, h = 0.0
    var device = ""
    /// Unique IDs. Empty means off.
    var camera = ""
    var mic = ""
    var system = true
    var shortcuts = true
    var fps = 60
    var folder = ""
}

/// One file with one track. Every file starts at the same moment, `origin`.
private final class Track: @unchecked Sendable {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    var began = false
    var last: CMTime = .invalid
    init(_ url: URL, _ type: AVFileType, _ media: AVMediaType, _ settings: [String: Any]) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: type)
        input = AVAssetWriterInput(mediaType: media, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        // Saves the file's index as it goes, so a crash loses seconds instead of everything.
        if type == .mov { writer.movieFragmentInterval = CMTime(seconds: 4, preferredTimescale: 600) }
        writer.add(input)
    }
    func append(_ b: CMSampleBuffer, _ origin: CMTime) {
        if !began {
            guard writer.startWriting() else { return }
            writer.startSession(atSourceTime: origin)
            began = true
        }
        let t = b.presentationTimeStamp
        guard writer.status == .writing, input.isReadyForMoreMediaData, t >= origin, !last.isValid || t > last else { return }
        if input.append(b) { last = t }
    }
    func finish(_ end: CMTime) async {
        guard began, writer.status == .writing else { writer.cancelWriting(); return }
        input.markAsFinished()
        writer.endSession(atSourceTime: end)
        await writer.finishWriting()
    }
}

private func videoSettings(_ w: Int, _ h: Int, quality: Double, fps: Int) -> [String: Any] {
    [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: w, AVVideoHeightKey: h,
     AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
     // Two key frames a second and no reordering make scrubbing quick.
     AVVideoCompressionPropertiesKey: [AVVideoQualityKey: quality, AVVideoExpectedSourceFrameRateKey: fps, AVVideoAllowFrameReorderingKey: false, AVVideoMaxKeyFrameIntervalDurationKey: 0.5]]
}
private let soundSettings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000]
private let voiceSettings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 160_000]

private func hostNow() -> CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

/// Watches the pointer 120 times a second. Needs no permission, except for shortcuts.
private final class PointerWatch: @unchecked Sendable {
    var events = Events()
    /// The captured rectangle on screen, in global points from the top left.
    var area: CGRect
    private let window: CGWindowID?
    private let folder: URL
    private let clock: () -> Double?
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "vitrine.pointer", qos: .userInteractive)
    private var known: [Int: Int] = [:]
    private var shape = 0
    private var wasDown = false, wasRight = false
    private var downs: UInt32 = 0, keysSeen: UInt32 = 0
    private var ticks = 0
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var named: [Int: String] = [:]

    init(area: CGRect, window: CGWindowID?, folder: URL, shortcuts: Bool, clock: @escaping () -> Double?) {
        self.area = area
        self.window = window
        self.folder = folder
        self.clock = clock
        for (c, n) in [(NSCursor.arrow, "arrow"), (.pointingHand, "pointinghand"), (.iBeam, "ibeamhorizontal"), (.openHand, "openhand"), (.closedHand, "closedhand"),
                       (.crosshair, "cross"), (.resizeLeftRight, "resizeleftright"), (.resizeUpDown, "resizeupdown"), (.operationNotAllowed, "notallowed"),
                       (.dragCopy, "copy"), (.dragLink, "makealias"), (.contextualMenu, "contextualmenu"), (.iBeamCursorForVerticalLayout, "ibeamvertical")] {
            if let k = Self.print(c) { named[k] = n }
        }
        events.shapes = [.init(name: "arrow", file: nil, w: 0, h: 0, hx: 0, hy: 0)]
        if shortcuts, CGPreflightListenEventAccess() { listen() }
    }

    private static func print(_ c: NSCursor) -> Int? {
        guard let r = c.image.representations.max(by: { $0.pixelsWide < $1.pixelsWide }), let cg = r.cgImage(forProposedRect: nil, context: nil, hints: nil), let d = cg.dataProvider?.data as Data? else { return nil }
        var h = Hasher()
        h.combine(d); h.combine(cg.width); h.combine(Int(c.hotSpot.x * 4)); h.combine(Int(c.hotSpot.y * 4))
        return h.finalize()
    }

    func start() {
        downs = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        keysSeen = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: .microseconds(8333), leeway: .microseconds(500))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func stop() -> Events {
        timer?.cancel()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        return queue.sync { events }
    }

    private func tick() {
        guard let t = clock() else { return }
        ticks += 1
        if window != nil, ticks % 6 == 0 { follow() }
        if ticks % 4 == 0 { DispatchQueue.main.async { [weak self] in self?.look() } }
        guard let p = CGEvent(source: nil)?.location, area.width > 0 else { return }
        let x = (p.x - area.minX) / area.width, y = (p.y - area.minY) / area.height
        if events.x.last != x || events.y.last != y || events.shape.last != shape {
            events.t.append(t); events.x.append(x); events.y.append(y); events.shape.append(shape)
        }
        // The counter also catches clicks that are shorter than a tick.
        let n = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        let down = CGEventSource.buttonState(.combinedSessionState, button: .left)
        if n != downs { events.clicks.append(.init(t: t, x: x, y: y, up: t + 0.08)); downs = n; wasDown = true }
        if wasDown, !events.clicks.isEmpty { events.clicks[events.clicks.count - 1].up = max(t, events.clicks.last!.t + 0.08); if !down { wasDown = false } }
        let right = CGEventSource.buttonState(.combinedSessionState, button: .right)
        if right, !wasRight { events.clicks.append(.init(t: t, x: x, y: y, up: t + 0.12, right: true)) }
        wasRight = right
        let k = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
        if k != keysSeen { events.typing.append(t); keysSeen = k }
    }

    /// Windows can move while they are recorded.
    private func follow() {
        guard let window, let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[String: Any]])?.first,
              let b = info[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b), r.width > 1 else { return }
        area = r
    }

    /// Notes which pointer the system is showing.
    private func look() {
        guard let c = NSCursor.currentSystem, let key = Self.print(c) else { return }
        queue.async { [self] in
            if let i = known[key] { shape = i; return }
            let size = c.image.size
            var s = Events.Shape(name: named[key] ?? "custom", file: nil, w: size.width, h: size.height, hx: c.hotSpot.x, hy: c.hotSpot.y)
            if s.name == "arrow" { known[key] = 0; shape = 0; return }
            if let r = c.image.representations.max(by: { $0.pixelsWide < $1.pixelsWide }), let cg = r.cgImage(forProposedRect: nil, context: nil, hints: nil),
               let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
                let f = "pointer-\(events.shapes.count).png"
                if (try? png.write(to: folder.appendingPathComponent(f))) != nil { s.file = f }
            }
            events.shapes.append(s)
            shape = events.shapes.count - 1
            known[key] = shape
        }
    }

    private func listen() {
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly, eventsOfInterest: 1 << CGEventType.keyDown.rawValue, callback: { _, _, e, me in
            Unmanaged<PointerWatch>.fromOpaque(me!).takeUnretainedValue().key(e)
            return Unmanaged.passUnretained(e)
        }, userInfo: me) else { return }
        tap = port
        tapSource = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), tapSource, .commonModes)
    }

    /// Keeps shortcuts only. Plain typing, including with Shift, is never looked at.
    private func key(_ e: CGEvent) {
        let f = e.flags
        guard f.contains(.maskCommand) || f.contains(.maskControl), let t = clock(), let n = NSEvent(cgEvent: e) else { return }
        var s = ""
        if f.contains(.maskControl) { s += "⌃" }
        if f.contains(.maskAlternate) { s += "⌥" }
        if f.contains(.maskShift) { s += "⇧" }
        if f.contains(.maskCommand) { s += "⌘" }
        let special: [UInt16: String] = [36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "Esc", 123: "←", 124: "→", 125: "↓", 126: "↑", 117: "⌦", 116: "⇞", 121: "⇟", 115: "↖", 119: "↘"]
        s += special[n.keyCode] ?? (n.charactersIgnoringModifiers ?? "").uppercased()
        queue.async { self.events.keys.append(.init(t: t, label: s)) }
    }
}

final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let options: RecordOptions
    let folder: URL
    private var stream: SCStream?
    private var session: AVCaptureSession?
    private var phone: AVCaptureSession?
    /// Everything below is touched on this queue only.
    private let queue = DispatchQueue(label: "vitrine.record", qos: .userInteractive)
    private var origin: CMTime = .invalid
    private var screen: Track?, camera: Track?, mic: Track?, system: Track?
    private var lastShot: CMSampleBuffer?
    private var watch: PointerWatch?
    private var meta = Meta()
    private var paused = false
    private var pausedAt: CMTime = .invalid
    /// How long recording has been paused in total. Taken off every time stamp.
    private var gap: CMTime = .zero
    private var stopping = false
    private(set) var cameraOutput: AVCaptureSession?

    init(_ o: RecordOptions) {
        options = o
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        folder = URL(fileURLWithPath: o.folder).appendingPathComponent("Recording \(f.string(from: Date())).vitrine")
        super.init()
    }

    private func elapsed(_ t: CMTime) -> CMTime { CMTimeSubtract(t, gap) }

    /// Seconds of recording so far, or nil before the first frame and while paused.
    private func clock() -> Double? {
        queue.sync { origin.isValid && !paused && !stopping ? (elapsed(hostNow()) - origin).seconds : nil }
    }

    func start() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            if options.kind == "device" { try startPhone() } else { try await startScreen() }
            if !options.camera.isEmpty { try startCamera() }
        } catch {
            await tearDown()
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private func startScreen() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let cfg = SCStreamConfiguration()
        let filter: SCContentFilter
        var area: CGRect, scale = 2.0
        var win: CGWindowID?
        if options.kind == "window" {
            guard let w = content.windows.first(where: { $0.windowID == options.window }) else { throw VitrineError("That window has closed.") }
            filter = SCContentFilter(desktopIndependentWindow: w)
            scale = Double(filter.pointPixelScale)
            area = w.frame
            win = w.windowID
            cfg.ignoreShadowsSingleWindow = true
        } else {
            guard let d = content.displays.first(where: { $0.displayID == options.display }) ?? content.displays.first else { throw VitrineError("No display found.") }
            // Vitrine's own controls stay out of the picture.
            let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            filter = SCContentFilter(display: d, excludingApplications: me, exceptingWindows: [])
            scale = Double(filter.pointPixelScale)
            area = d.frame
            if options.kind == "area" {
                let r = CGRect(x: options.x, y: options.y, width: options.w, height: options.h).intersection(CGRect(origin: .zero, size: d.frame.size))
                guard r.width >= 32, r.height >= 32 else { throw VitrineError("The area is too small.") }
                cfg.sourceRect = r
                area = r.offsetBy(dx: d.frame.minX, dy: d.frame.minY)
            }
        }
        func even(_ x: Double) -> Int { max(Int((x / 2).rounded(.down)) * 2, 2) }
        cfg.width = even(area.width * scale)
        cfg.height = even(area.height * scale)
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(options.fps))
        cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        cfg.colorSpaceName = CGColorSpace.sRGB
        cfg.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        cfg.showsCursor = false
        cfg.scalesToFit = true
        cfg.queueDepth = 8
        cfg.capturesAudio = options.system
        cfg.excludesCurrentProcessAudio = true
        cfg.sampleRate = 48_000
        cfg.channelCount = 2
        if !options.mic.isEmpty {
            cfg.captureMicrophone = true
            if options.mic != "default" { cfg.microphoneCaptureDeviceID = options.mic }
        }
        if win != nil { meta.corner = await Self.corner(filter, cfg.width, cfg.height) }
        meta.kind = options.kind
        meta.width = cfg.width; meta.height = cfg.height; meta.scale = scale
        screen = try Track(folder.appendingPathComponent("screen.mov"), .mov, .video, videoSettings(cfg.width, cfg.height, quality: 0.82, fps: options.fps))
        if options.system { system = try Track(folder.appendingPathComponent("system.m4a"), .m4a, .audio, soundSettings) }
        if !options.mic.isEmpty { mic = try Track(folder.appendingPathComponent("mic.m4a"), .m4a, .audio, voiceSettings) }
        let framed = area, target = win
        watch = await MainActor.run { PointerWatch(area: framed, window: target, folder: folder, shortcuts: options.shortcuts) { [weak self] in self?.clock() } }

        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if options.system { try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
        if !options.mic.isEmpty { try s.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue) }
        try await s.startCapture()
        stream = s
        watch?.start()
    }

    /// Measures a window's rounded corner from a picture of it with transparency.
    private static func corner(_ f: SCContentFilter, _ w: Int, _ h: Int) async -> Double? {
        let c = SCStreamConfiguration()
        c.width = w; c.height = h; c.showsCursor = false; c.ignoreShadowsSingleWindow = true
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.backgroundColor = .clear
        guard let img = try? await SCScreenshotManager.captureImage(contentFilter: f, configuration: c) else { return nil }
        let n = min(140, img.width, img.height)
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: n - img.height, width: img.width, height: img.height))
        // Along the diagonal, a corner of radius r starts r * (1 - 1 / sqrt 2) in.
        guard let d = (0..<n).first(where: { px[($0 * n + $0) * 4 + 3] > 200 }), d > 0 else { return nil }
        return Double(d) / 0.2929
    }

    private func startCamera() throws {
        guard let d = AVCaptureDevice(uniqueID: options.camera) else { throw VitrineError("That camera isn't connected.") }
        let s = AVCaptureSession()
        s.beginConfiguration()
        s.sessionPreset = s.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high
        let i = try AVCaptureDeviceInput(device: d)
        guard s.canAddInput(i) else { throw VitrineError("The camera is in use.") }
        s.addInput(i)
        let o = AVCaptureVideoDataOutput()
        o.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        o.setSampleBufferDelegate(self, queue: queue)
        s.addOutput(o)
        s.commitConfiguration()
        session = s
        s.startRunning()
    }

    /// An iPhone or iPad on a cable shows up as a camera that sends its screen.
    private func startPhone() throws {
        Sources.allowPhones()
        guard let d = AVCaptureDevice(uniqueID: options.device) else { throw VitrineError("Connect the iPhone with a cable, unlock it, and tap Trust.") }
        let s = AVCaptureSession()
        s.beginConfiguration()
        let i = try AVCaptureDeviceInput(device: d)
        guard s.canAddInput(i) else { throw VitrineError("The iPhone is busy. Unplug it and try again.") }
        s.addInput(i)
        let v = AVCaptureVideoDataOutput()
        v.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        v.setSampleBufferDelegate(self, queue: queue)
        s.addOutput(v)
        if options.system {
            let a = AVCaptureAudioDataOutput()
            a.setSampleBufferDelegate(self, queue: queue)
            if s.canAddOutput(a) { s.addOutput(a); system = try Track(folder.appendingPathComponent("system.m4a"), .m4a, .audio, soundSettings) }
        }
        if !options.mic.isEmpty, let m = options.mic == "default" ? AVCaptureDevice.default(for: .audio) : AVCaptureDevice(uniqueID: options.mic) {
            let ms = AVCaptureSession()
            let mi = try AVCaptureDeviceInput(device: m)
            let mo = AVCaptureAudioDataOutput()
            if ms.canAddInput(mi), ms.canAddOutput(mo) {
                ms.addInput(mi); ms.addOutput(mo)
                mo.setSampleBufferDelegate(self, queue: queue)
                mic = try Track(folder.appendingPathComponent("mic.m4a"), .m4a, .audio, voiceSettings)
                voice = (ms, mo)
                ms.startRunning()
            }
        }
        s.commitConfiguration()
        meta.kind = "device"
        meta.scale = 3
        phone = s
        s.startRunning()
    }
    private var voice: (session: AVCaptureSession, output: AVCaptureOutput)?

    // MARK: Samples

    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        guard b.isValid, !stopping else { return }
        switch type {
        case .screen:
            guard let info = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
                  let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete, b.imageBuffer != nil else { return }
            shot(b)
        case .audio: sound(b, system)
        case .microphone: sound(b, mic)
        @unknown default: break
        }
    }

    private func shot(_ b: CMSampleBuffer) {
        if !origin.isValid {
            origin = b.presentationTimeStamp
            meta.created = Date().timeIntervalSince1970
            Bus.shared.post(.started, 0, folder.path)
        }
        lastShot = b
        if paused { return }
        if let r = retimed(b) { screen?.append(r, origin) }
        Bus.shared.post(.elapsed, Int64((elapsed(b.presentationTimeStamp) - origin).seconds * 1000))
    }

    private func sound(_ b: CMSampleBuffer, _ track: Track?) {
        guard origin.isValid, !paused, let track, let r = retimed(b) else { return }
        track.append(r, origin)
    }

    private func retimed(_ b: CMSampleBuffer, at: CMTime? = nil) -> CMSampleBuffer? {
        if at == nil, gap == .zero { return b }
        var out: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: b.duration, presentationTimeStamp: at ?? elapsed(b.presentationTimeStamp), decodeTimeStamp: .invalid)
        if b.numSamples > 1 { timing.duration = CMTime(value: 1, timescale: CMTimeScale(b.formatDescription?.audioStreamBasicDescription?.mSampleRate ?? 48_000)) }
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: b, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &out)
        return out
    }

    func captureOutput(_ o: AVCaptureOutput, didOutput b: CMSampleBuffer, from c: AVCaptureConnection) {
        guard !stopping else { return }
        func host(_ s: AVCaptureSession?) -> CMSampleBuffer? {
            // Cameras keep their own time. Everything here is on the host's.
            guard let k = s?.synchronizationClock, k !== CMClockGetHostTimeClock() else { return b }
            let t = CMSyncConvertTime(b.presentationTimeStamp, from: k, to: CMClockGetHostTimeClock())
            return retimedRaw(b, t)
        }
        if let phone, phone.outputs.contains(o) {
            guard let h = host(phone) else { return }
            if o is AVCaptureVideoDataOutput {
                guard let img = h.imageBuffer else { return }
                if screen == nil {
                    meta.width = CVPixelBufferGetWidth(img); meta.height = CVPixelBufferGetHeight(img)
                    screen = try? Track(folder.appendingPathComponent("screen.mov"), .mov, .video, videoSettings(meta.width, meta.height, quality: 0.82, fps: 60))
                }
                shot(h)
            } else { sound(h, system) }
            return
        }
        if let voice, voice.output === o { if let h = host(voice.session) { sound(h, mic) }; return }
        guard let h = host(session), let img = h.imageBuffer, origin.isValid, !paused else { return }
        if camera == nil {
            meta.cameraWidth = CVPixelBufferGetWidth(img); meta.cameraHeight = CVPixelBufferGetHeight(img)
            camera = try? Track(folder.appendingPathComponent("camera.mov"), .mov, .video, videoSettings(meta.cameraWidth, meta.cameraHeight, quality: 0.7, fps: 30))
        }
        if let r = retimed(h) { camera?.append(r, origin) }
    }

    private func retimedRaw(_ b: CMSampleBuffer, _ t: CMTime) -> CMSampleBuffer? {
        var out: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: b.numSamples > 1 ? CMTime(value: 1, timescale: CMTimeScale(b.formatDescription?.audioStreamBasicDescription?.mSampleRate ?? 48_000)) : b.duration, presentationTimeStamp: t, decodeTimeStamp: .invalid)
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: b, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &out)
        return out
    }

    // MARK: Control

    func pause(_ on: Bool) {
        queue.async { [self] in
            guard on != paused, origin.isValid else { return }
            if on { paused = true; pausedAt = hostNow() } else {
                gap = CMTimeAdd(gap, CMTimeSubtract(hostNow(), pausedAt))
                paused = false
                // The screen may not have changed since, so show what is there now.
                if let last = lastShot, let r = retimed(last, at: elapsed(hostNow())) { screen?.append(r, origin) }
            }
        }
    }

    private func tearDown() async {
        try? await stream?.stopCapture()
        session?.stopRunning(); phone?.stopRunning(); voice?.session.stopRunning()
        stream = nil; session = nil; phone = nil; voice = nil
    }

    /// Ends the recording and returns its folder, or throws away what was recorded.
    func stop(keep: Bool = true) async throws -> URL {
        let end: CMTime = queue.sync {
            stopping = true
            let t = paused ? pausedAt : hostNow()
            return elapsed(t)
        }
        let events = watch?.stop() ?? Events()
        await tearDown()
        guard keep, origin.isValid else {
            for t in [screen, camera, mic, system] { t?.writer.cancelWriting() }
            try? FileManager.default.removeItem(at: folder)
            if !keep { throw CancellationError() }
            throw VitrineError("Nothing was recorded. Check that Vitrine may record the screen in System Settings.")
        }
        // A still screen sends no frames, so the last one is written again to hold until the end.
        if let last = lastShot, let screen, end > screen.last, let r = retimed(last, at: end - CMTime(value: 1, timescale: 60)) { screen.append(r, origin) }
        for t in [screen, camera, mic, system] { await t?.finish(end) }
        if let e = screen?.writer.error { throw e }
        meta.duration = (end - origin).seconds
        meta.hasCamera = camera?.began ?? false
        meta.hasMic = mic?.began ?? false
        meta.hasSystem = system?.began ?? false
        for (t, f) in [(camera, "camera.mov"), (mic, "mic.m4a"), (system, "system.m4a")] where !(t?.began ?? false) { try? FileManager.default.removeItem(at: folder.appendingPathComponent(f)) }
        meta.title = folder.deletingPathExtension().lastPathComponent
        try Project.save(events, folder.appendingPathComponent("events.json"))
        try Project.save(meta, folder.appendingPathComponent("meta.json"))
        return folder
    }

    func stream(_ s: SCStream, didStopWithError error: any Error) {
        // The user stopped sharing from the menu bar, or the window closed. Keep what there is.
        if !queue.sync(execute: { stopping }) { Bus.shared.post(.menuStop, 0, error.localizedDescription) }
    }
}

/// Things that can be recorded.
enum Sources {
    struct Item: Codable { var id: String; var name: String }
    struct List: Codable { var cameras: [Item] = []; var mics: [Item] = []; var phones: [Item] = [] }

    /// Asks macOS to list iPhones on a cable among the cameras.
    static func allowPhones() {
        var a = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices), mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal), mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var on: UInt32 = 1
        CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &a, 0, nil, 4, &on)
    }

    static func list() -> List {
        var l = List()
        l.cameras = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video, position: .unspecified).devices.map { Item(id: $0.uniqueID, name: $0.localizedName) }
        l.mics = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified).devices.map { Item(id: $0.uniqueID, name: $0.localizedName) }
        l.phones = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .muxed, position: .unspecified).devices.map { Item(id: $0.uniqueID, name: $0.localizedName) }
        return l
    }
}
