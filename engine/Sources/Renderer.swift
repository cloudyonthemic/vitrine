// Draws one finished frame. The preview and the export both end up here.
import AppKit
import CoreText
import CoreVideo
import Metal
import MetalKit
import Vision

/// Named backgrounds, after the pigments they borrow their colours from.
let papers: [(id: String, name: String, colors: [Int], seed: Float)] = [
    ("bone", "Bone black", [0x0B0B0C, 0x27272B, 0x5A5A61, 0x151517], 17.0),
    ("lapis", "Lapis", [0x101C4F, 0x2F55C8, 0x9CC2F2, 0x1B2F8A], 31.37),
    ("cinnabar", "Cinnabar", [0x7E1F1C, 0xE2583A, 0xF9C28E, 0xB1322B], 4.8),
    ("ochre", "Ochre", [0x8C5A1E, 0xE0A443, 0xF7E2AE, 0xC47A2C], 11.3),
    ("verdigris", "Verdigris", [0x0F3B3A, 0x4FA596, 0xBFE3CF, 0x12706B], 2.1),
    ("malachite", "Malachite", [0x0B2F20, 0x2A8A55, 0xB9DD8C, 0x135C3B], 45.74),
    ("madder", "Madder", [0x5A1636, 0xC94B73, 0xF6BFB4, 0x8E2450], 20.2),
    ("alabaster", "Alabaster", [0xD9D3C7, 0xF4F0E8, 0xFFFFFF, 0xC9C6C1], 46.11),
    ("smalt", "Smalt", [0x35506B, 0x86A9C4, 0xE3E6E2, 0x5A7E9E], 31.7),
    ("terra", "Terra rosa", [0x8B4A3A, 0xD99478, 0xF3DCC6, 0xB5685A], 42.6),
    ("celadon", "Celadon", [0x7FA491, 0xBFD8C2, 0xF0F3E2, 0x9CBFB0], 32.48),
    ("aubergine", "Aubergine", [0x1F1230, 0x5B3A78, 0xE09A8A, 0x34204F], 53.8),
]

func rgb(_ hex: Int) -> SIMD4<Float> { SIMD4(Float(hex >> 16 & 255) / 255, Float(hex >> 8 & 255) / 255, Float(hex & 255) / 255, 1) }

/// The Metal device and everything compiled for it, shared by every renderer.
final class GPU: @unchecked Sendable {
    static let shared = GPU()
    let device: MTLDevice
    let queue: MTLCommandQueue
    let yuv, paper, glow, picture, scene, pointer, ring, cam, label: MTLRenderPipelineState
    let loader: MTKTextureLoader

    private init() {
        device = MTLCreateSystemDefaultDevice()!
        queue = device.makeCommandQueue()!
        loader = MTKTextureLoader(device: device)
        let lib: MTLLibrary
        do { lib = try device.makeLibrary(source: shaderSource, options: nil) } catch { fatalError("Shaders: \(error)") }
        let device = self.device
        func pipe(_ vs: String, _ fs: String, blend: Bool) -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: vs)
            d.fragmentFunction = lib.makeFunction(name: fs)
            let a = d.colorAttachments[0]!
            a.pixelFormat = .bgra8Unorm
            if blend {
                a.isBlendingEnabled = true
                a.sourceRGBBlendFactor = .one; a.sourceAlphaBlendFactor = .one
                a.destinationRGBBlendFactor = .oneMinusSourceAlpha; a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try! device.makeRenderPipelineState(descriptor: d)
        }
        yuv = pipe("full_vs", "yuv_fs", blend: false)
        paper = pipe("full_vs", "paper_fs", blend: false)
        glow = pipe("full_vs", "glow_fs", blend: false)
        picture = pipe("full_vs", "picture_fs", blend: false)
        scene = pipe("full_vs", "scene_fs", blend: false)
        pointer = pipe("quad_vs", "pointer_fs", blend: true)
        ring = pipe("quad_vs", "ring_fs", blend: true)
        cam = pipe("quad_vs", "cam_fs", blend: true)
        label = pipe("quad_vs", "label_fs", blend: true)
    }

    func texture(_ w: Int, _ h: Int, mips: Bool, _ format: MTLPixelFormat = .bgra8Unorm) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(w, 1), height: max(h, 1), mipmapped: mips)
        d.usage = [.shaderRead, .renderTarget]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)!
    }

    func texture(_ image: CGImage, mips: Bool) -> MTLTexture? {
        try? loader.newTexture(cgImage: image, options: [.SRGB: false, .generateMipmaps: mips, .allocateMipmaps: mips, .textureUsage: MTLTextureUsage.shaderRead.rawValue])
    }
}

/// A pointer picture with its tip.
struct PointerArt { let texture: MTLTexture; let size: SIMD2<Float>; let hot: SIMD2<Float> }

/// Pointer pictures, drawn large. macOS keeps its own as vector files, so they stay sharp when zoomed.
enum PointerShelf {
    private static let folder = "/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/HIServices.framework/Versions/A/Resources/cursors/"

    static func art(_ s: Events.Shape, style: String, in project: URL) -> PointerArt? {
        if style == "touch" { return touch() }
        if style == "system" || s.name != "arrow" {
            if s.name != "arrow", s.name != "custom", let a = vector(s.name) { return a }
            if let f = s.file, let img = NSImage(contentsOf: project.appendingPathComponent(f)), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil), let t = GPU.shared.texture(cg, mips: true) {
                return PointerArt(texture: t, size: SIMD2(Float(s.w), Float(s.h)), hot: SIMD2(Float(s.hx / max(s.w, 1)), Float(s.hy / max(s.h, 1))))
            }
        }
        return arrow(light: style == "light")
    }

    private static func draw(_ size: CGSize, _ hot: CGPoint, scale: CGFloat, _ body: (CGContext) -> Void) -> PointerArt? {
        let w = Int(size.width * scale), h = Int(size.height * scale)
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.scaleBy(x: scale, y: scale)
        body(c)
        guard let img = c.makeImage(), let t = GPU.shared.texture(img, mips: true) else { return nil }
        return PointerArt(texture: t, size: SIMD2(Float(size.width), Float(size.height)), hot: SIMD2(Float(hot.x / size.width), Float(hot.y / size.height)))
    }

    private static func vector(_ name: String) -> PointerArt? {
        let dir = folder + name
        guard let pdf = CGPDFDocument(URL(fileURLWithPath: dir + "/cursor.pdf") as CFURL), let page = pdf.page(at: 1) else { return nil }
        let info = NSDictionary(contentsOfFile: dir + "/info.plist")
        let hx = (info?["hotx-scaled"] ?? info?["hotx"]) as? Double ?? 0, hy = (info?["hoty-scaled"] ?? info?["hoty"]) as? Double ?? 0
        let b = page.getBoxRect(.mediaBox), m: CGFloat = 4
        return draw(CGSize(width: b.width + 2 * m, height: b.height + 2 * m), CGPoint(x: hx + m, y: hy + m), scale: 14) { c in
            c.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: CGColor(gray: 0, alpha: 0.4))
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            c.translateBy(x: m - b.minX, y: m - b.minY)
            c.drawPDFPage(page)
            c.endTransparencyLayer()
        }
    }

    /// Vitrine's own arrow: a straight-sided wedge with softened corners.
    static func arrowPath() -> CGPath {
        let p = CGMutablePath()
        let pts = [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: -17.2), CGPoint(x: 4.35, y: -13.1), CGPoint(x: 7.0, y: -19.2), CGPoint(x: 9.9, y: -17.95),
                   CGPoint(x: 7.3, y: -11.95), CGPoint(x: 13.0, y: -11.9)]
        p.addLines(between: pts)
        p.closeSubpath()
        return p
    }

    private static func arrow(light: Bool) -> PointerArt? {
        let m: CGFloat = 5, size = CGSize(width: 13 + 2 * m, height: 19.2 + 2 * m)
        return draw(size, CGPoint(x: m, y: m), scale: 16) { c in
            c.translateBy(x: m, y: size.height - m)
            c.setLineJoin(.round)
            let path = arrowPath()
            c.saveGState()
            c.setShadow(offset: CGSize(width: 0, height: -18), blur: 34, color: CGColor(gray: 0, alpha: 0.42))
            c.addPath(path); c.setLineWidth(2.6)
            c.setStrokeColor(CGColor(gray: light ? 0.08 : 1, alpha: 1)); c.setFillColor(CGColor(gray: light ? 0.08 : 1, alpha: 1))
            c.drawPath(using: .fillStroke)
            c.restoreGState()
            c.addPath(path); c.setLineWidth(0.5)
            c.setFillColor(CGColor(gray: light ? 1 : 0.02, alpha: 1)); c.setStrokeColor(CGColor(gray: light ? 1 : 0.02, alpha: 1))
            c.drawPath(using: .fillStroke)
        }
    }

    private static func touch() -> PointerArt? {
        draw(CGSize(width: 34, height: 34), CGPoint(x: 17, y: 17), scale: 12) { c in
            c.setShadow(offset: CGSize(width: 0, height: -12), blur: 34, color: CGColor(gray: 0, alpha: 0.4))
            c.setFillColor(CGColor(gray: 1, alpha: 0.55)); c.fillEllipse(in: CGRect(x: 5, y: 5, width: 24, height: 24))
            c.setShadow(offset: .zero, blur: 0, color: nil)
            c.setStrokeColor(CGColor(gray: 1, alpha: 0.95)); c.setLineWidth(1.6); c.strokeEllipse(in: CGRect(x: 5.8, y: 5.8, width: 22.4, height: 22.4))
        }
    }
}

/// Everything a frame depends on besides its video. Replaced as a whole when an edit changes.
final class Look {
    let project: Project
    let edit: Edit
    let plan: Plan
    let lines: [CaptionLine]
    let keys: [(at: Double, label: String)]

    init(_ p: Project, _ e: Edit) {
        project = p
        edit = e
        plan = Plan(p, e)
        lines = e.captions ? CaptionLine.make(p.words, plan.map) : []
        let map = plan.map
        keys = e.keys ? p.events.keys.compactMap { k in map.output(k.t).map { ($0, k.label) } } : []
    }
}

struct CaptionLine {
    var a: Double, b: Double
    var words: [(w: String, a: Double)]

    /// Breaks words into short lines at pauses and sentence ends.
    static func make(_ words: [Word], _ map: TimeMap) -> [CaptionLine] {
        var out: [CaptionLine] = []
        var letters = 0
        for w in words {
            guard let a = map.output(w.a + 0.01) else { continue }
            let b = map.output(w.b) ?? a + (w.b - w.a)
            let last = out.last
            let ended = last?.words.last.map { ".?!".contains($0.w.last ?? " ") } ?? true
            if last == nil || a - last!.b > 0.7 || letters + w.w.count > 38 || (ended && letters > 12) {
                out.append(CaptionLine(a: a, b: b, words: [(w.w, a)]))
                letters = w.w.count
            } else {
                out[out.count - 1].words.append((w.w, a))
                out[out.count - 1].b = b
                letters += w.w.count + 1
            }
        }
        for i in out.indices {
            // Stay a moment longer, but never into the next line.
            let next = i + 1 < out.count ? out[i + 1].a : .infinity
            out[i].b = min(out[i].b + 0.5, next)
        }
        return out
    }
}

final class Renderer: @unchecked Sendable {
    private let gpu = GPU.shared
    private var cache: CVMetalTextureCache!
    private let lock = NSLock()
    private var backKey = ""
    private var back: MTLTexture?
    private var screen: (buffer: CVPixelBuffer, texture: MTLTexture)?
    private var camera: (buffer: CVPixelBuffer, texture: MTLTexture)?
    private var mask: (buffer: CVPixelBuffer, texture: MTLTexture)?
    private var arts: [String: PointerArt] = [:]
    private var labels: [String: (texture: MTLTexture, size: SIMD2<Float>)] = [:]
    private let people = VNSequenceRequestHandler()
    private let person: VNGeneratePersonSegmentationRequest = {
        let r = VNGeneratePersonSegmentationRequest()
        r.qualityLevel = .balanced
        r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return r
    }()

    init() { CVMetalTextureCacheCreate(nil, nil, gpu.device, nil, &cache) }

    private func wrap(_ b: CVPixelBuffer, _ plane: Int, _ format: MTLPixelFormat) -> CVMetalTexture? {
        let planar = CVPixelBufferIsPlanar(b)
        let w = planar ? CVPixelBufferGetWidthOfPlane(b, plane) : CVPixelBufferGetWidth(b)
        let h = planar ? CVPixelBufferGetHeightOfPlane(b, plane) : CVPixelBufferGetHeight(b)
        var t: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, b, nil, format, w, h, plane, &t)
        return t
    }

    private func pass(_ cmd: MTLCommandBuffer, _ target: MTLTexture, load: Bool = false, _ body: (MTLRenderCommandEncoder) -> Void) {
        let d = MTLRenderPassDescriptor()
        d.colorAttachments[0].texture = target
        d.colorAttachments[0].loadAction = load ? .load : .dontCare
        d.colorAttachments[0].storeAction = .store
        guard let e = cmd.makeRenderCommandEncoder(descriptor: d) else { return }
        body(e)
        e.endEncoding()
    }

    /// Converts a video frame to RGB with smaller copies for scaling down. Kept until the frame changes.
    private func bring(_ b: CVPixelBuffer, _ old: (buffer: CVPixelBuffer, texture: MTLTexture)?, _ cmd: MTLCommandBuffer, _ hold: inout [Any]) -> (buffer: CVPixelBuffer, texture: MTLTexture)? {
        if let old, old.buffer === b { return old }
        let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b)
        let t = old.flatMap { $0.texture.width == w && $0.texture.height == h ? $0.texture : nil } ?? gpu.texture(w, h, mips: true)
        let type = CVPixelBufferGetPixelFormatType(b)
        if CVPixelBufferIsPlanar(b) {
            let ten = type == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange || type == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
            guard let y = wrap(b, 0, ten ? .r16Unorm : .r8Unorm), let c = wrap(b, 1, ten ? .rg16Unorm : .rg8Unorm) else { return old }
            hold += [y, c, b]
            var k = SIMD2<Float>(type == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || type == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ? 1 : 0, 0)
            pass(cmd, t) { e in
                e.setRenderPipelineState(gpu.yuv)
                e.setFragmentTexture(CVMetalTextureGetTexture(y), index: 0)
                e.setFragmentTexture(CVMetalTextureGetTexture(c), index: 1)
                e.setFragmentBytes(&k, length: 8, index: 0)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
        } else {
            guard let s = wrap(b, 0, .bgra8Unorm), let src = CVMetalTextureGetTexture(s), let blit = cmd.makeBlitCommandEncoder() else { return old }
            hold += [s, b]
            blit.copy(from: src, sourceSlice: 0, sourceLevel: 0, to: t, destinationSlice: 0, destinationLevel: 0, sliceCount: 1, levelCount: 1)
            blit.endEncoding()
        }
        if let blit = cmd.makeBlitCommandEncoder() { blit.generateMipmaps(for: t); blit.endEncoding() }
        return (b, t)
    }

    private struct Paper { var c = (SIMD4<Float>.zero, SIMD4<Float>.zero, SIMD4<Float>.zero, SIMD4<Float>.zero); var out = SIMD2<Float>.zero; var seed: Float = 0; var kind: Float = 0; var blur: Float = 0; var aspect: Float = 1 }

    private func background(_ e: Edit, _ w: Int, _ h: Int, _ cmd: MTLCommandBuffer, _ hold: inout [Any]) -> MTLTexture {
        let key = "\(e.bg_kind) \(e.bg_name) \(e.bg_color) \(e.bg_path) \(e.bg_blur) \(w)x\(h)"
        if key == backKey, let back { return back }
        let t = gpu.texture(w, h, mips: false)
        var u = Paper()
        u.out = SIMD2(Float(w), Float(h))
        var picture: MTLTexture?
        if e.bg_kind == "image", let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: e.bg_path) as CFURL, nil),
           let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 4096] as CFDictionary) {
            // Redrawn in sRGB, because pictures come in many colour spaces.
            if let c = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
                picture = c.makeImage().flatMap { gpu.texture($0, mips: true) }
            }
            u.aspect = Float(img.width) / Float(img.height)
        }
        u.blur = Float(e.bg_blur)
        if e.bg_kind == "color" {
            u.c.0 = rgb(e.bg_color)
        } else {
            let p = papers.first { $0.id == e.bg_name } ?? papers[0]
            u.c = (rgb(p.colors[0]), rgb(p.colors[1]), rgb(p.colors[2]), rgb(p.colors[3]))
            u.seed = p.seed
            u.kind = 1
        }
        pass(cmd, t) { enc in
            enc.setRenderPipelineState(picture == nil ? gpu.paper : gpu.picture)
            if let picture { enc.setFragmentTexture(picture, index: 0); hold.append(picture) }
            enc.setFragmentBytes(&u, length: MemoryLayout<Paper>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        backKey = key
        back = t
        return t
    }

    /// One background by itself.
    func paper(_ id: String, _ w: Int, _ h: Int) -> CVPixelBuffer? {
        guard let b = makePixelBuffer(w, h), let cmd = gpu.queue.makeCommandBuffer(), let t = wrap(b, 0, .bgra8Unorm), let out = CVMetalTextureGetTexture(t) else { return nil }
        var e = Edit(), hold: [Any] = [t]
        e.bg_name = id
        let src = background(e, w, h, cmd, &hold)
        if let blit = cmd.makeBlitCommandEncoder() { blit.copy(from: src, to: out); blit.endEncoding() }
        cmd.commit(); cmd.waitUntilCompleted()
        return b
    }

    /// The light that `source` throws on what is around it. The picture itself takes up `share` of the glow's width and height.
    func glow(_ source: CVPixelBuffer, share: SIMD2<Float>, strength: Float) -> CVPixelBuffer? {
        lock.lock()
        defer { lock.unlock() }
        let w = 176, h = max(Int(176 * Float(CVPixelBufferGetHeight(source)) / Float(CVPixelBufferGetWidth(source)) * share.x / share.y), 16)
        guard let b = makePixelBuffer(w, h), let cmd = gpu.queue.makeCommandBuffer(), let t = wrap(b, 0, .bgra8Unorm), let out = CVMetalTextureGetTexture(t) else { return nil }
        var hold: [Any] = [t, b]
        guard let src = bring(source, lamp, cmd, &hold) else { return nil }
        lamp = src
        var k = SIMD4(share.x, share.y, strength, 0)
        pass(cmd, out) { e in
            e.setRenderPipelineState(gpu.glow)
            e.setFragmentTexture(src.texture, index: 0)
            e.setFragmentBytes(&k, length: 16, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        cmd.commit(); cmd.waitUntilCompleted()
        withExtendedLifetime(hold) {}
        return b
    }
    private var lamp: (buffer: CVPixelBuffer, texture: MTLTexture)?

    private struct Scene {
        var view_a = SIMD4<Float>.zero, view_b = SIMD4<Float>.zero, paper = SIMD4<Float>.zero, card = SIMD4<Float>.zero
        var out = SIMD2<Float>.zero, tex = SIMD2<Float>.zero
        var radius: Float = 0, shadow: Float = 0, bezel: Float = 0, rim: Float = 0
        var taps: Int32 = 1, light: Float = 0, spare = SIMD2<Float>.zero
    }
    private struct Pointer { var a = SIMD4<Float>.zero, b = SIMD4<Float>.zero, hot = SIMD2<Float>.zero, alpha: Float = 1, taps: Int32 = 1 }
    private struct Ring { var at = SIMD2<Float>.zero, radius: Float = 0, width: Float = 0, alpha: Float = 0, fill: Float = 0, color = SIMD4<Float>.zero }
    private struct Cam { var rect = SIMD4<Float>.zero, out = SIMD2<Float>.zero, radius: Float = 0, alpha: Float = 0, shadow: Float = 0, cut: Float = 0, mirror: Float = 0, aspect: Float = 1, blur: Float = 0, spare: Float = 0 }

    /// Draws the frame at `t` seconds of finished video into `target`, and waits for it.
    func draw(_ look: Look, _ t: Double, screen source: CVPixelBuffer, camera face: CVPixelBuffer?, into target: CVPixelBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let cmd = gpu.queue.makeCommandBuffer(), let wrapped = wrap(target, 0, .bgra8Unorm), let out = CVMetalTextureGetTexture(wrapped) else { return }
        var hold: [Any] = [wrapped, target]
        let e = look.edit, plan = look.plan, meta = look.project.meta
        let W = Float(out.width), H = Float(out.height), px = W / plan.canvas.x

        guard let shot = bring(source, screen, cmd, &hold) else { return }
        screen = shot
        let back = background(e, out.width, out.height, cmd, &hold)

        // The shutter stays open for up to half of a 1/30 s frame.
        let shutter = e.motion_blur * 0.018
        let now = plan.pose(t), p0 = plan.pose(t - shutter / 2), p1 = plan.pose(t + shutter / 2)
        func view(_ p: Pose) -> SIMD4<Float> { let h = p.view.z * H / W; return SIMD4(p.view.x - p.view.z / 2, p.view.y - h / 2, p.view.z, h) }
        let va = view(p0), vb = view(p1), v = view(now)
        func toOut(_ p: SIMD2<Float>, _ v: SIMD4<Float>) -> SIMD2<Float> { SIMD2((p.x - v.x) / v.z * W, (p.y - v.y) / v.w * H) }

        var u = Scene()
        // How far the corners of the picture travel while the shutter is open decides how many samples it needs.
        let corners = [SIMD2(now.card.x, now.card.y), SIMD2(now.card.x + now.card.w, now.card.y + now.card.h), now.view.xy]
        let travel = corners.map { simd_distance(toOut($0, va), toOut($0, vb)) }.max()!
        u.taps = travel < 0.7 ? 1 : Int32(min(max(travel / 1.4, 6), 28))
        u.view_a = u.taps == 1 ? v : va
        u.view_b = u.taps == 1 ? v : vb
        // The background moves a little less than the recording, which puts it further away.
        let far = 1 + (plan.canvas.x / now.view.z - 1) * 0.18
        let size = 1 / far
        let cx = 0.5 + (now.view.x / plan.canvas.x - 0.5) * (1 - size) / max(1 - now.view.z / plan.canvas.x, 0.02)
        let cy = 0.5 + (now.view.y / plan.canvas.y - 0.5) * (1 - size) / max(1 - now.view.z / plan.canvas.x, 0.02)
        u.paper = SIMD4(min(max(cx - size / 2, 0), 1 - size), min(max(cy - size / 2, 0), 1 - size), size, size)
        u.card = now.card.simd
        u.out = SIMD2(W, H)
        u.tex = SIMD2(Float(shot.texture.width), Float(shot.texture.height))
        u.radius = now.cardRadius
        u.shadow = e.pad < 0.005 ? 0 : Float(e.shadow)
        u.bezel = meta.kind == "device" ? now.card.w * 0.032 : 0
        u.rim = e.pad < 0.005 ? 0 : 0.14
        let fullCam = now.camAlpha > 0.99 && now.camCut < 0.01 && now.cam.x <= 0.5 && now.cam.y <= 0.5 && now.cam.w >= plan.canvas.x - 1 && now.cam.h >= plan.canvas.y - 1

        pass(cmd, out) { enc in
            enc.setRenderPipelineState(gpu.scene)
            enc.setFragmentBytes(&u, length: MemoryLayout<Scene>.stride, index: 0)
            enc.setFragmentTexture(back, index: 0)
            enc.setFragmentTexture(shot.texture, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

            func quad(_ r: SIMD4<Float>) {
                var r = r, o = SIMD2(W, H)
                enc.setVertexBytes(&r, length: 16, index: 0)
                enc.setVertexBytes(&o, length: 8, index: 1)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }

            let zoom = plan.canvas.x / now.view.z * px
            if e.cursor_ripple, now.press < 0.55, now.cursorAlpha > 0.01, !fullCam {
                let k = now.press / 0.55, ease = 1 - pow(1 - k, 3)
                var r = Ring()
                r.at = toOut(now.pressAt, v)
                r.radius = (6 + 26 * ease) * plan.unit * zoom * Float(e.cursor_size) * 0.7
                r.width = max(2.2 * plan.unit * zoom * (1 - k * 0.6), 1)
                r.alpha = 0.75 * (1 - k)
                r.fill = 0.16 * (1 - k)
                r.color = SIMD4(1, 1, 1, 1)
                enc.setRenderPipelineState(gpu.ring)
                enc.setFragmentBytes(&r, length: MemoryLayout<Ring>.stride, index: 0)
                let m = r.radius + r.width + 2
                quad(SIMD4(r.at.x - m, r.at.y - m, 2 * m, 2 * m))
            }

            if now.cursorAlpha > 0.005, !fullCam, let art = art(look, now.shape) {
                func place(_ p: Pose, _ v: SIMD4<Float>) -> SIMD4<Float> {
                    let k = plan.unit * plan.canvas.x / v.z * px * Float(e.cursor_size) * p.cursorScale
                    let at = toOut(p.cursor, v)
                    return SIMD4(at.x, at.y, art.size.x * k, art.size.y * k)
                }
                var c = Pointer()
                c.a = place(p0, va); c.b = place(p1, vb); c.hot = art.hot; c.alpha = now.cursorAlpha
                let far = simd_distance(SIMD2(c.a.x, c.a.y), SIMD2(c.b.x, c.b.y))
                c.taps = far < 0.7 ? 1 : Int32(min(max(far / 1.2, 6), 48))
                func bounds(_ r: SIMD4<Float>) -> (SIMD2<Float>, SIMD2<Float>) {
                    let o = SIMD2(r.x, r.y) - art.hot * SIMD2(r.z, r.w)
                    return (o, o + SIMD2(r.z, r.w))
                }
                let (a0, a1) = bounds(c.a), (b0, b1) = bounds(c.b)
                let lo = simd_min(a0, b0) - 1, hi = simd_max(a1, b1) + 1
                enc.setRenderPipelineState(gpu.pointer)
                enc.setFragmentBytes(&c, length: MemoryLayout<Pointer>.stride, index: 0)
                enc.setFragmentTexture(art.texture, index: 0)
                quad(SIMD4(lo.x, lo.y, hi.x - lo.x, hi.y - lo.y))
            }
        }

        if let face, now.camAlpha > 0.004 {
            if let f = bring(face, camera, cmd, &hold) {
                camera = f
                let wantsMask = now.camCut > 0.01 || e.cam_bg == "blur"
                let m = wantsMask ? cutOut(face) : nil
                var c = Cam()
                c.rect = now.cam.simd * px
                c.out = SIMD2(W, H)
                c.radius = now.camRadius * px
                c.alpha = min(now.camAlpha, 1)
                c.shadow = fullCam ? 0 : 1
                c.cut = m == nil ? 0 : now.camCut
                c.mirror = e.cam_mirror ? 1 : 0
                c.aspect = Float(f.texture.width) / Float(f.texture.height)
                c.blur = m != nil && e.cam_bg == "blur" ? 1 : 0
                pass(cmd, out, load: true) { enc in
                    enc.setRenderPipelineState(gpu.cam)
                    enc.setFragmentBytes(&c, length: MemoryLayout<Cam>.stride, index: 0)
                    enc.setFragmentTexture(f.texture, index: 0)
                    enc.setFragmentTexture(m ?? f.texture, index: 1)
                    let g = c.rect.w * 0.3
                    var r = SIMD4(c.rect.x - g, c.rect.y - g, c.rect.z + 2 * g, c.rect.w + 2 * g), o = SIMD2(W, H)
                    enc.setVertexBytes(&r, length: 16, index: 0)
                    enc.setVertexBytes(&o, length: 8, index: 1)
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                }
            }
        }
        captions(look, t, cmd, out, W, H, px)
        cmd.commit()
        cmd.waitUntilCompleted()
        withExtendedLifetime(hold) {}
    }

    /// Finds the person in a webcam frame.
    private func cutOut(_ face: CVPixelBuffer) -> MTLTexture? {
        if let mask, mask.buffer === face { return mask.texture }
        do { try people.perform([person], on: face) } catch { return mask?.texture }
        guard let m = person.results?.first?.pixelBuffer, let w = wrap(m, 0, .r8Unorm), let src = CVMetalTextureGetTexture(w) else { return mask?.texture }
        // Copied, because Vision reuses its buffers.
        let t = gpu.texture(src.width, src.height, mips: false, .r8Unorm)
        if let cmd = gpu.queue.makeCommandBuffer(), let b = cmd.makeBlitCommandEncoder() {
            b.copy(from: src, to: t); b.endEncoding(); cmd.commit(); cmd.waitUntilCompleted()
        }
        mask = (face, t)
        return t
    }

    private func art(_ look: Look, _ i: Int) -> PointerArt? {
        let shapes = look.project.events.shapes
        let s = i < shapes.count ? shapes[i] : Events.Shape(name: "arrow", file: nil, w: 0, h: 0, hx: 0, hy: 0)
        let key = "\(look.project.url.path) \(look.edit.cursor_style) \(i)"
        if let a = arts[key] { return a }
        guard let a = PointerShelf.art(s, style: look.edit.cursor_style, in: look.project.url) else { return nil }
        arts[key] = a
        return a
    }

    // MARK: Text

    private func captions(_ look: Look, _ t: Double, _ cmd: MTLCommandBuffer, _ out: MTLTexture, _ W: Float, _ H: Float, _ px: Float) {
        let e = look.edit, unit = min(W, H)
        var items: [(tex: MTLTexture, rect: SIMD4<Float>, alpha: Float)] = []
        var lift: Float = 0
        if let line = look.lines.last(where: { $0.a <= t }), t < line.b {
            let on = line.words.lastIndex { $0.a <= t + 0.03 } ?? 0
            let size = unit * Float(0.030 + 0.030 * e.caption_size)
            if let l = text(line.words.map(\.w), on: on, size: size, maxWidth: W * 0.86, key: "c\(line.a) \(on)") {
                let fade = min(Float((t - line.a) / 0.12), Float((line.b - t) / 0.12), 1)
                let y = e.caption_low ? H - unit * 0.055 - l.size.y : unit * 0.055
                items.append((l.texture, SIMD4(((W - l.size.x) / 2).rounded(), y.rounded(), l.size.x, l.size.y), fade))
                if e.caption_low { lift = l.size.y + unit * 0.02 }
            }
        }
        if let k = look.keys.last(where: { $0.at <= t }), t - k.at < 1.3 {
            if let l = text([k.label], on: 0, size: unit * 0.042, maxWidth: W * 0.5, key: "k\(k.label)") {
                let fade = min(Float((t - k.at) / 0.08) + 0.3, Float((1.3 - (t - k.at)) / 0.2), 1)
                items.append((l.texture, SIMD4(((W - l.size.x) / 2).rounded(), (H - unit * 0.055 - l.size.y - lift).rounded(), l.size.x, l.size.y), fade))
            }
        }
        guard !items.isEmpty else { return }
        pass(cmd, out, load: true) { enc in
            enc.setRenderPipelineState(gpu.label)
            for i in items {
                var r = i.rect, a = i.alpha, o = SIMD2(W, H)
                enc.setVertexBytes(&r, length: 16, index: 0)
                enc.setVertexBytes(&o, length: 8, index: 1)
                enc.setFragmentBytes(&r, length: 16, index: 0)
                enc.setFragmentBytes(&a, length: 4, index: 1)
                enc.setFragmentTexture(i.tex, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }
    }

    /// Words on a dark plate. The one being spoken is brighter than the rest.
    private func text(_ words: [String], on: Int, size: Float, maxWidth: Float, key: String) -> (texture: MTLTexture, size: SIMD2<Float>)? {
        let id = "\(key) \(Int(size * 8)) \(Int(maxWidth))"
        if let l = labels[id] { return l }
        if labels.count > 240 { labels.removeAll() }
        let font = NSFont.systemFont(ofSize: CGFloat(size), weight: .semibold)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let s = NSMutableAttributedString()
        for (i, w) in words.enumerated() {
            s.append(NSAttributedString(string: (i > 0 ? " " : "") + w, attributes: [.font: font, .paragraphStyle: para, .foregroundColor: NSColor(white: 1, alpha: words.count == 1 || i <= on ? 1 : 0.5)]))
        }
        let frame = CTFramesetterCreateWithAttributedString(s)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(frame, CFRange(), nil, CGSize(width: CGFloat(maxWidth), height: 4000), nil)
        let mx = CGFloat(size) * 0.62, my = CGFloat(size) * 0.36
        let w = Int(ceil(fit.width + 2 * mx)), h = Int(ceil(fit.height + 2 * my))
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let r = min(CGFloat(size) * 0.5, CGFloat(h) / 2)
        c.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil))
        c.setFillColor(CGColor(srgbRed: 0.07, green: 0.07, blue: 0.075, alpha: 0.84)); c.fillPath()
        CTFrameDraw(CTFramesetterCreateFrame(frame, CFRange(), CGPath(rect: CGRect(x: mx - 1, y: my, width: fit.width + 2, height: fit.height), transform: nil), nil), c)
        guard let img = c.makeImage(), let t = gpu.texture(img, mips: false) else { return nil }
        let l = (t, SIMD2(Float(w), Float(h)))
        labels[id] = l
        return l
    }
}

extension SIMD3 where Scalar == Float { var xy: SIMD2<Float> { SIMD2(x, y) } }

func makePixelBuffer(_ w: Int, _ h: Int) -> CVPixelBuffer? {
    var b: CVPixelBuffer?
    let attrs = [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as [CFString: Any]
    CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &b)
    return b
}
