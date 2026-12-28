// Plays and exports an edit. AVFoundation decodes, cuts, stretches and keeps sound in step. For each
// frame it asks `Compositor`, which hands the pictures to the renderer. Preview and export differ only
// in size, so what you see is what you get.
import AVFoundation
import AppKit
import CoreVideo

/// What the compositor needs, shared by reference so that an edit shows up without rebuilding anything.
final class Stage: @unchecked Sendable {
    let renderer = Renderer()
    private let lock = NSLock()
    private var _look: Look
    private var last: (screen: CVPixelBuffer, camera: CVPixelBuffer?, t: Double)?
    init(_ l: Look) { _look = l }
    var look: Look { get { lock.withLock { _look } } set { lock.withLock { _look = newValue } } }
    var sources: (screen: CVPixelBuffer, camera: CVPixelBuffer?, t: Double)? {
        get { lock.withLock { last } } set { lock.withLock { last = newValue } }
    }
}

final class Instruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let stage: Stage
    let screenID: CMPersistentTrackID, cameraID: CMPersistentTrackID?
    init(_ range: CMTimeRange, _ stage: Stage, _ screen: CMPersistentTrackID, _ camera: CMPersistentTrackID?) {
        timeRange = range
        self.stage = stage
        screenID = screen
        cameraID = camera
        requiredSourceTrackIDs = ([screen] + (camera.map { [$0] } ?? [])).map { NSNumber(value: $0) }
    }
}

final class Compositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let queue = DispatchQueue(label: "vitrine.compositor", qos: .userInteractive)
    private let lock = NSLock()
    private var generation = 0

    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange], kCVPixelBufferMetalCompatibilityKey as String: true]
    }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true]
    }
    func renderContextChanged(_ c: AVVideoCompositionRenderContext) {}
    func cancelAllPendingVideoCompositionRequests() { lock.withLock { generation += 1 } }

    func startRequest(_ r: AVAsynchronousVideoCompositionRequest) {
        let mine = lock.withLock { generation }
        nonisolated(unsafe) let r = r
        queue.async { [self] in
            guard lock.withLock({ generation }) == mine else { r.finishCancelledRequest(); return }
            autoreleasepool {
                guard let i = r.videoCompositionInstruction as? Instruction, let out = r.renderContext.newPixelBuffer() else { r.finish(with: VitrineError("No room for a frame")); return }
                let t = r.compositionTime.seconds
                guard let screen = r.sourceFrame(byTrackID: i.screenID) ?? i.stage.sources?.screen else { r.finish(with: VitrineError("The recording has no picture here")); return }
                let camera = i.cameraID.flatMap { r.sourceFrame(byTrackID: $0) }
                i.stage.sources = (screen, camera, t)
                i.stage.renderer.draw(i.stage.look, t, screen: screen, camera: camera, into: out)
                r.finish(withComposedVideoFrame: out)
            }
        }
    }
}

/// An edit as AVFoundation wants it.
struct Reel {
    let asset: AVMutableComposition
    let video: AVMutableVideoComposition
    let mix: AVMutableAudioMix?
    let duration: Double

    init(_ stage: Stage, size: CGSize, fps: Int, voice: URL?) async throws {
        let look = stage.look, p = look.project, e = look.edit
        let comp = AVMutableComposition()
        let spans = look.plan.map.spans
        func tm(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 60_000) }

        /// Lays the kept parts of one file end to end.
        func lay(_ url: URL, _ type: AVMediaType) async throws -> AVMutableCompositionTrack? {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let src = try await asset.loadTracks(withMediaType: type).first,
                  let dst = comp.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
            let range = try await src.load(.timeRange)
            for s in spans {
                let a = max(s.a, range.start.seconds), b = min(s.b, range.end.seconds)
                guard b - a > 0.005 else { continue }
                let at = tm(s.at + (a - s.a) / s.speed)
                if type == .audio, dst.timeRange.end < at { dst.insertEmptyTimeRange(CMTimeRange(start: dst.timeRange.end, end: at)) }
                try dst.insertTimeRange(CMTimeRange(start: tm(a), end: tm(b)), of: src, at: at)
                if abs(s.speed - 1) > 0.001 {
                    dst.scaleTimeRange(CMTimeRange(start: at, duration: tm(b - a)), toDuration: tm((b - a) / s.speed))
                }
            }
            return dst
        }
        guard let screen = try await lay(p.screen, .video) else { throw VitrineError("The recording's video can't be read.") }
        let camera = p.meta.hasCamera ? try await lay(p.camera, .video) : nil
        let mic = try await lay(voice ?? p.mic, .audio)
        let system = try await lay(p.system, .audio)

        duration = look.plan.duration
        let v = AVMutableVideoComposition()
        v.customVideoCompositorClass = Compositor.self
        v.renderSize = size
        v.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
        v.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        v.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        v.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        let whole = CMTimeRange(start: .zero, duration: max(comp.duration, tm(duration)))
        v.instructions = [Instruction(whole, stage, screen.trackID, camera?.trackID)]
        video = v
        asset = comp

        var params: [AVMutableAudioMixInputParameters] = []
        for (track, gain) in [(mic, e.mic_gain), (system, e.system_gain)] {
            guard let track else { continue }
            let m = AVMutableAudioMixInputParameters(track: track)
            m.audioTimePitchAlgorithm = .timeDomain
            m.setVolume(Float(gain), at: .zero)
            // Very fast stretches are for skipping, not for listening.
            for s in spans where s.speed > 2.5 {
                let a = tm(s.at), b = tm(s.at + (s.b - s.a) / s.speed)
                m.setVolume(0, at: a)
                m.setVolume(Float(gain), at: b)
            }
            params.append(m)
        }
        if params.isEmpty { mix = nil } else { let m = AVMutableAudioMix(); m.inputParameters = params; mix = m }
    }
}

/// The preview. Main thread only, except where noted.
final class Player: NSObject, @unchecked Sendable {
    let project: Project
    let stage: Stage
    private let player = AVPlayer()
    private var output: AVPlayerItemVideoOutput?
    private var link: CADisplayLink?
    private var size = CGSize(width: 1280, height: 720)
    private var voice: URL?
    private var building = 0
    private var wanted: Double?
    private var seeking = false
    private var redrawing = false, redrawAgain = false
    private let paint = DispatchQueue(label: "vitrine.redraw", qos: .userInteractive)
    private(set) var latest: CVPixelBuffer?
    private(set) var playing = false
    private var ready = false

    init(_ p: Project, _ e: Edit, voice: URL?) {
        project = p
        self.voice = voice
        stage = Stage(Look(p, e))
        super.init()
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = false
        NotificationCenter.default.addObserver(self, selector: #selector(ended), name: AVPlayerItem.didPlayToEndTimeNotification, object: nil)
        if let screen = NSScreen.main {
            link = screen.displayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
            link?.isPaused = true
        }
        fitCanvas()
        rebuild(at: 0)
    }

    func close() {
        link?.invalidate()
        link = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        NotificationCenter.default.removeObserver(self)
    }

    var time: Double {
        if let wanted { return wanted }
        let t = player.currentTime().seconds
        return t.isFinite ? min(max(t, 0), stage.look.plan.duration) : 0
    }

    private var box = CGSize(width: 1280, height: 720)
    private func fitCanvas() {
        let c = stage.look.plan.canvas, a = CGFloat(c.x / c.y)
        let w = min(box.width, box.height * a)
        size = CGSize(width: max((w / 2).rounded() * 2, 64), height: max((w / a / 2).rounded() * 2, 64))
    }

    /// Sets the room there is for the picture, in pixels.
    func fit(_ w: Int, _ h: Int) {
        let b = CGSize(width: min(w, 2200), height: min(h, 1600))
        if b == box { return }
        box = b
        resize()
    }

    private func resize() {
        let old = size
        fitCanvas()
        if old != size { rebuild(at: time) }
    }

    /// Applies an edit. Most changes only swap the look. Changes to time or sound rebuild the reel.
    func apply(_ e: Edit, voice v: URL?) {
        let old = stage.look.edit
        if old == e, v == voice { return }
        let was = stage.look.plan.map, now = time
        stage.look = Look(project, e)
        let timing = old.clips != e.clips || v != voice
        let sound = old.mic_gain != e.mic_gain || old.system_gain != e.system_gain
        voice = v
        let before = size
        fitCanvas()
        if timing || sound || size != before {
            // Stay on the same moment of the recording, even if it now plays at another time.
            let at = timing ? stage.look.plan.map.output(was.source(now)) ?? min(now, stage.look.plan.duration) : now
            rebuild(at: at)
        } else { redraw() }
    }

    var voiceFile: URL? { voice }

    /// Draws again with the same edit, after the words changed.
    func refresh() { stage.look = Look(project, stage.look.edit); redraw() }

    private func rebuild(at t: Double) {
        building += 1
        let id = building, resume = playing
        wanted = t
        if resume { player.pause() }
        let stage = self.stage, size = self.size, voice = self.voice
        Task { @MainActor in
            do {
                let reel = try await Reel(stage, size: size, fps: 60, voice: voice)
                guard id == self.building else { return }
                let item = AVPlayerItem(asset: reel.asset)
                item.videoComposition = reel.video
                item.audioMix = reel.mix
                item.audioTimePitchAlgorithm = .timeDomain
                let out = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true, kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()])
                item.add(out)
                self.output = out
                self.player.replaceCurrentItem(with: item)
                self.link?.isPaused = false
                self.seeking = false
                self.seek(self.wanted ?? t)
                if resume { self.player.play() }
                if !self.ready { self.ready = true; Bus.shared.post(.opened, 0, self.project.url.path) }
            } catch { Bus.shared.post(.openFailed, 0, error.localizedDescription) }
        }
    }

    func seek(_ t: Double) {
        wanted = min(max(t, 0), stage.look.plan.duration)
        link?.isPaused = false
        chase()
    }

    /// Only one seek runs at a time. When it lands, the next goes to wherever the playhead is by then.
    private func chase() {
        guard !seeking, let t = wanted, player.currentItem != nil else { return }
        seeking = true
        let id = building
        // The last frame is asked for a little early, because there is nothing at the very end.
        let at = min(t, max(stage.look.plan.duration - 1.0 / 60, 0))
        player.seek(to: CMTime(seconds: at, preferredTimescale: 60_000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, id == self.building else { return }
                self.seeking = false
                if let w = self.wanted, abs(w - t) > 0.0005 { self.chase() } else { self.wanted = nil; self.idleSince = 0 }
            }
        }
    }

    func play(_ on: Bool) {
        if on, time >= stage.look.plan.duration - 0.05 { seek(0) }
        playing = on
        if on { link?.isPaused = false; player.play() } else { player.pause() }
        Bus.shared.post(.playing, on ? 1 : 0)
    }

    @objc private func ended(_ n: Notification) {
        guard (n.object as? AVPlayerItem) === player.currentItem else { return }
        playing = false
        Bus.shared.post(.playing, 0)
    }

    private var idleSince = 0
    @objc private func tick(_ l: CADisplayLink) {
        guard let output else { return }
        let t = output.itemTime(forHostTime: l.targetTimestamp)
        if output.hasNewPixelBuffer(forItemTime: t), let b = output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) {
            latest = b
            idleSince = 0
            Bus.shared.post(.frame)
        } else if !playing, !seeking {
            // Nothing is moving, so stop asking after a moment.
            idleSince += 1
            if idleSince > 90 { l.isPaused = true }
        }
    }

    /// Draws the frame that is already on screen again, with the current look.
    private func redraw() {
        if playing { return }
        if redrawing { redrawAgain = true; return }
        guard let s = stage.sources else { return }
        redrawing = true
        let size = self.size, stage = self.stage
        nonisolated(unsafe) let screen = s.screen, camera = s.camera
        paint.async { [weak self] in
            nonisolated(unsafe) let b = makePixelBuffer(Int(size.width), Int(size.height))
            if let b { stage.renderer.draw(stage.look, s.t, screen: screen, camera: camera, into: b) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.redrawing = false
                if let b, !self.playing { self.latest = b; Bus.shared.post(.frame) }
                if self.redrawAgain { self.redrawAgain = false; self.redraw() }
            }
        }
    }
}
