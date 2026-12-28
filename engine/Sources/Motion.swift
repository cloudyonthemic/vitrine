// Everything that moves, worked out ahead of time.
//
// A recording is finished before it is edited, so nothing here has to react: the pointer can be
// smoothed without lagging, and the camera can set off before the click it is going to. A `Plan` holds
// the result at 120 steps per second of finished video. The preview and the export read the same plan,
// and any moment can be looked up without playing up to it.
import CoreGraphics
import Foundation
import simd

/// Decides where to zoom from what was clicked and typed.
enum AutoZoom {
    static let lead = 0.75, tail = 1.7, join = 2.6

    static func plan(_ ev: Events, _ meta: Meta) -> [Edit.Zoom] {
        struct Beat { var t: Double; var x: Double; var y: Double }
        let track = PointerTrack(ev)
        var beats = ev.clicks.map { Beat(t: $0.t, x: $0.x, y: $0.y) }
        // Typing keeps a zoom alive, but doesn't start one: there may be nothing to see near the pointer.
        let typed = ev.typing.sorted()
        beats.removeAll { $0.x < -0.02 || $0.x > 1.02 || $0.y < -0.02 || $0.y > 1.02 }
        guard !beats.isEmpty, meta.duration > 2 else { return [] }
        beats.sort { $0.t < $1.t }

        var groups: [[Beat]] = []
        var end = -1.0
        for b in beats {
            if groups.isEmpty || b.t - end > join { groups.append([b]) } else { groups[groups.count - 1].append(b) }
            end = b.t
            while let next = typed.first(where: { $0 > end }), next - end < 1.6 { end = next }
            groups[groups.count - 1].append(Beat(t: end, x: b.x, y: b.y))
        }
        var out: [Edit.Zoom] = []
        for g in groups {
            let a = max(g[0].t - lead, 0.15), b = min(g[g.count - 1].t + tail, meta.duration - 0.35)
            guard b - a > 1.0 else { continue }
            let xs = g.map(\.x), ys = g.map(\.y)
            let spread = max(xs.max()! - xs.min()!, ys.max()! - ys.min()!)
            // Close work gets a close look. Clicks far apart get a gentler one, so the camera doesn't swing.
            let scale = spread < 0.25 ? 2.0 : spread < 0.5 ? 1.7 : 1.45
            let p = track.at(g[0].t)
            if let last = out.last, a - last.b < 1.1 {
                out[out.count - 1].b = b
                out[out.count - 1].scale = min(last.scale, scale)
            } else {
                out.append(.init(a: a, b: b, scale: scale, follow: true, x: Double(p.x), y: Double(p.y)))
            }
        }
        return out
    }
}

/// The recorded pointer, readable at any time.
struct PointerTrack {
    let ev: Events
    init(_ e: Events) { ev = e }

    /// The last sample at or before `t`.
    func index(_ t: Double, _ hint: Int = 0) -> Int {
        let n = ev.t.count
        if n == 0 { return -1 }
        if hint >= 0, hint < n, ev.t[hint] <= t {
            var i = hint, steps = 0
            while i + 1 < n, ev.t[i + 1] <= t, steps < 64 { i += 1; steps += 1 }
            if i + 1 >= n || ev.t[i + 1] > t { return i }
        }
        var lo = 0, hi = n
        while lo < hi { let m = (lo + hi) / 2; if ev.t[m] <= t { lo = m + 1 } else { hi = m } }
        return max(lo - 1, 0)
    }

    func at(_ t: Double, _ hint: Int = 0) -> SIMD2<Float> {
        let i = index(t, hint)
        if i < 0 { return SIMD2(0.5, 0.5) }
        let p = SIMD2(Float(ev.x[i]), Float(ev.y[i]))
        // Samples are 1/120 s apart while moving. A longer gap means the pointer rested.
        guard i + 1 < ev.t.count, t > ev.t[i] else { return p }
        let gap = ev.t[i + 1] - ev.t[i]
        let start = gap > 0.03 ? ev.t[i + 1] - 1.0 / 120 : ev.t[i]
        if t <= start { return p }
        let k = Float((t - start) / max(ev.t[i + 1] - start, 1e-6))
        return p + (SIMD2(Float(ev.x[i + 1]), Float(ev.y[i + 1])) - p) * k
    }
}

/// A spring without overshoot, solved exactly, so its path doesn't depend on the step.
struct Glide {
    var x: Float, v: Float = 0
    init(_ x: Float) { self.x = x }
    mutating func step(to goal: Float, omega w: Float, dt: Float) {
        let d = x - goal, k = v + w * d, e = exp(-w * dt)
        x = goal + (d + k * dt) * e
        v = (v - w * k * dt) * e
    }
}

struct Box: Equatable {
    var x: Float = 0, y: Float = 0, w: Float = 0, h: Float = 0
    var simd: SIMD4<Float> { SIMD4(x, y, w, h) }
    var center: SIMD2<Float> { SIMD2(x + w / 2, y + h / 2) }
    func inset(_ d: Float) -> Box { Box(x: x + d, y: y + d, w: w - 2 * d, h: h - 2 * d) }
    func has(_ p: SIMD2<Float>) -> Bool { p.x > x && p.x < x + w && p.y > y && p.y < y + h }
}

/// Where everything is at one moment, in canvas units: the shorter side of the canvas is 1080.
struct Pose {
    /// The part of the canvas in view: centre and width.
    var view = SIMD3<Float>(960, 540, 1920)
    /// The recording's place on the canvas.
    var card = Box()
    var cardRadius: Float = 0
    var cursor = SIMD2<Float>(0, 0)
    var cursorScale: Float = 1
    var cursorAlpha: Float = 0
    var shape = 0
    /// Seconds since the last press, for the ripple.
    var press: Float = 99
    var pressAt = SIMD2<Float>(0, 0)
    /// The webcam, fixed to the finished frame rather than to the canvas.
    var cam = Box()
    var camRadius: Float = 0
    var camAlpha: Float = 0
    var camCut: Float = 0
}

final class Plan {
    static let rate = 120.0
    let map: TimeMap
    let canvas: SIMD2<Float>
    /// Canvas units per point of the recorded screen.
    let unit: Float
    private(set) var poses: [Pose] = []
    var duration: Double { map.duration }

    static func canvas(_ e: Edit, _ m: Meta) -> SIMD2<Float> {
        let content = Float(max(m.width, 1)) / Float(max(m.height, 1))
        func size(_ a: Float) -> SIMD2<Float> { a >= 1 ? SIMD2(1080 * a, 1080) : SIMD2(1080, 1080 / a) }
        switch e.aspect {
        case "16:9": return size(16 / 9)
        case "4:3": return size(4 / 3)
        case "1:1": return size(1)
        case "4:5": return size(4 / 5)
        case "9:16": return size(9 / 16)
        default:
            // The recording's own shape, with the same margin on every side.
            let pad = Float(e.pad) * 1080, inner = 1080 - 2 * pad
            return content >= 1 ? SIMD2(inner * content + 2 * pad, 1080) : SIMD2(1080, inner / content + 2 * pad)
        }
    }

    init(_ project: Project, _ e: Edit) {
        let meta = project.meta, ev = project.events
        map = TimeMap(e.kept(meta.duration))
        canvas = Plan.canvas(e, meta)
        let W = canvas.x, H = canvas.y
        let content = Float(max(meta.width, 1)) / Float(max(meta.height, 1))
        let pad = Float(e.pad) * min(W, H)

        func fit(_ b: Box) -> Box {
            let w = min(b.w, b.h * content), h = w / content
            return Box(x: b.x + (b.w - w) / 2, y: b.y + (b.h - h) / 2, w: w, h: h)
        }
        let whole = fit(Box(x: pad, y: pad, w: W - 2 * pad, h: H - 2 * pad))
        unit = whole.w / (Float(max(meta.width, 1)) / Float(max(meta.scale, 0.1)))
        let own = Float(meta.corner ?? 0) * whole.w / Float(max(meta.width, 1))
        let radius = max(Float(e.radius) * (meta.kind == "device" ? whole.w * 0.13 : 44), own > 0 ? own + 1 : 0)

        let dt = 1 / Plan.rate
        let n = max(Int((map.duration * Plan.rate).rounded(.up)) + 1, 2)
        poses = [Pose](repeating: Pose(), count: n)

        // --- Pointer ---
        // Smoothing looks both ways in time, so the pointer never trails behind the click it caused.
        let track = PointerTrack(ev)
        var path = [SIMD2<Float>](repeating: .zero, count: n)
        var src = [Double](repeating: 0, count: n)
        var spanOf = [Int](repeating: 0, count: n)
        var hint = 0, ph = 0
        for i in 0..<n {
            let t = min(Double(i) * dt, map.duration)
            hint = map.index(t, hint)
            spanOf[i] = hint
            src[i] = map.source(t, hint)
            ph = max(track.index(src[i], ph), 0)
            path[i] = track.at(src[i], ph)
        }
        let raw = path
        let sigma = Float(e.cursor_smooth) * 0.16 * Float(Plan.rate)
        if sigma > 0.5, !ev.t.isEmpty {
            // Three box blurs are close to a bell curve, and cost the same at any width.
            // Each stretch between cuts is smoothed by itself, so the pointer doesn't drift towards a cut.
            let r = max(Int((sigma * 1.0).rounded()), 1)
            var from = 0
            while from < n {
                var to = from
                while to + 1 < n, spanOf[to + 1] == spanOf[from] { to += 1 }
                for _ in 0..<3 { Plan.blur(&path, from, to, r) }
                from = to + 1
            }
            // At a press, and all through a drag, the pointer belongs exactly where it was.
            for c in ev.clicks {
                guard let a = map.output(c.t) else { continue }
                let held = max(c.up - c.t, 0)
                let b = held > 0.25 ? (map.output(c.up) ?? a) : a
                let ease = 0.22
                let i0 = max(Int((a - ease) * Plan.rate), 0), i1 = min(Int((b + ease) * Plan.rate), n - 1)
                if i0 > i1 { continue }
                for i in i0...i1 {
                    let t = Double(i) * dt
                    let away = t < a ? (a - t) / ease : t > b ? (t - b) / ease : 0
                    let k = Float(1 - min(max(away, 0), 1)), s = k * k * (3 - 2 * k)
                    path[i] += (raw[i] - path[i]) * s
                }
            }
        }

        // --- Webcam layouts ---
        let hasCam = meta.hasCamera
        let camAspect = meta.cameraHeight > 0 ? Float(meta.cameraWidth) / Float(meta.cameraHeight) : 16 / 9
        struct Stage { var card: Box; var cam: Box; var camR: Float; var camA: Float; var cut: Float; var cardR: Float; var kind: Int }
        let margin = max(min(W, H) * 0.035, pad * 0.35)
        func bubble(_ corner: String, _ size: Float) -> Box {
            let h = size * min(W, H), w = e.cam_shape == "wide" ? h * min(camAspect, 16 / 9) : h
            return Box(x: corner.hasSuffix("l") ? margin : W - margin - w, y: corner.hasPrefix("t") ? margin : H - margin - h, w: w, h: h)
        }
        func bubbleRadius(_ b: Box) -> Float { e.cam_shape == "circle" ? min(b.w, b.h) / 2 : min(b.w, b.h) * 0.16 }
        func stage(_ kind: String, _ corner: String, _ shrink: Float) -> Stage {
            let b = bubble(corner, Float(e.cam_size) * shrink)
            guard hasCam else { return Stage(card: whole, cam: b, camR: 0, camA: 0, cut: 0, cardR: radius, kind: 3) }
            switch kind {
            case "camera":
                return Stage(card: whole, cam: Box(x: 0, y: 0, w: W, h: H), camR: 0, camA: 1, cut: 0, cardR: radius, kind: 1)
            case "split":
                let p = max(pad, min(W, H) * 0.04)
                if W >= H {
                    let cw = (W - 3 * p) * 0.3
                    let area = Box(x: p, y: p, w: W - 3 * p - cw, h: H - 2 * p)
                    let card = fit(area)
                    return Stage(card: card, cam: Box(x: W - p - cw, y: card.y, w: cw, h: card.h), camR: radius, camA: 1, cut: 0, cardR: radius, kind: 2)
                }
                let card = fit(Box(x: p, y: p, w: W - 2 * p, h: (H - 3 * p) * 0.5))
                let top = (H - card.h - p - (H - 3 * p) * 0.5) / 2
                return Stage(card: Box(x: card.x, y: top, w: card.w, h: card.h), cam: Box(x: card.x, y: top + card.h + p, w: card.w, h: (H - 3 * p) * 0.5), camR: radius, camA: 1, cut: 0, cardR: radius, kind: 2)
            case "screen":
                let c = b.center
                return Stage(card: whole, cam: Box(x: c.x - b.w * 0.3, y: c.y - b.h * 0.3, w: b.w * 0.6, h: b.h * 0.6), camR: bubbleRadius(b) * 0.6, camA: 0, cut: 0, cardR: radius, kind: 3)
            case "cutout":
                let h = min(W, H) * Float(min(e.cam_size * 2.4, 0.95)), w = h * min(camAspect, 1.3)
                return Stage(card: whole, cam: Box(x: corner.hasSuffix("l") ? 0 : W - w, y: H - h, w: w, h: h), camR: 0, camA: 1, cut: 1, cardR: radius, kind: 4)
            default:
                return Stage(card: whole, cam: b, camR: bubbleRadius(b), camA: 1, cut: 0, cardR: radius, kind: 0)
            }
        }
        let layouts = e.layouts.sorted { $0.a < $1.a }
        let base = e.cam_bg == "cutout" ? "cutout" : "overlay"
        func kindAt(_ s: Double) -> String { layouts.last { $0.a <= s && s < $0.b }?.kind ?? base }

        // --- Camera ---
        let zooms = e.zooms.sorted { $0.a < $1.a }
        // How quickly the camera moves: a full move settles in roughly 5 / omega seconds.
        let omega = 4.2 + Float(e.zoom_speed) * 7.0
        let ahead = Double(1.1 / omega)
        var cx = Glide(W / 2), cy = Glide(H / 2), cw = Glide(W)
        var aim = SIMD2<Float>(W / 2, H / 2)
        var active = -1
        let first = stage(kindAt(src[0]), e.cam_corner, 1)
        var s0 = [first.card.x, first.card.y, first.card.w, first.card.h, first.cardR, first.cam.x, first.cam.y, first.cam.w, first.cam.h, first.camR, first.camA, first.cut].map(Glide.init)
        var corner = e.cam_corner
        var cornerSince = -9.0

        // --- Presses ---
        let presses = ev.clicks.compactMap { c in map.output(c.t).map { (at: $0, up: map.output(c.up) ?? $0 + 0.1, p: SIMD2(Float(c.x), Float(c.y))) } }
        var pi = 0, sh = 0
        var squeeze = Glide(1)
        var lastMove = -99.0, prev = path[0]
        var idle = Glide(1)

        for i in 0..<n {
            let t = Double(i) * dt, s = src[i]
            let cut = i > 0 && spanOf[i] != spanOf[i - 1]
            let soon = min(Int((t + ahead) * Plan.rate), n - 1)
            let when = src[soon]

            let st = stage(kindAt(src[min(Int((t + 0.12) * Plan.rate), n - 1)]), corner, e.cam_shrink ? 0.62 + 0.38 * min(cw.x / W, 1) : 1)
            let goals = [st.card.x, st.card.y, st.card.w, st.card.h, st.cardR, st.cam.x, st.cam.y, st.cam.w, st.cam.h, st.camR, st.camA, st.cut]
            for k in 0..<goals.count { s0[k].step(to: goals[k], omega: 9, dt: Float(dt)) }
            let card = Box(x: s0[0].x, y: s0[1].x, w: s0[2].x, h: s0[3].x)
            func place(_ p: SIMD2<Float>) -> SIMD2<Float> { SIMD2(card.x + p.x * card.w, card.y + p.y * card.h) }

            // Which zoom is on, looking a little ahead so the move is under way when it's needed.
            var on = zooms.firstIndex { $0.a <= when && when < $0.b } ?? -1
            if st.kind == 1 { on = -1 }
            var goal = SIMD3<Float>(W / 2, H / 2, W)
            if on >= 0 {
                let z = zooms[on]
                let vw = W / Float(max(z.scale, 1)), vh = vw * H / W
                let p = z.follow ? place(path[soon]) : place(SIMD2(Float(z.x), Float(z.y)))
                if on != active || !z.follow { aim = p }
                // The pointer may roam the middle of the view. The camera only moves to keep it there.
                let rx = vw * 0.24, ry = vh * 0.24
                aim.x += p.x > aim.x + rx ? p.x - aim.x - rx : p.x < aim.x - rx ? p.x - aim.x + rx : 0
                aim.y += p.y > aim.y + ry ? p.y - aim.y - ry : p.y < aim.y - ry ? p.y - aim.y + ry : 0
                goal = SIMD3(min(max(aim.x, vw / 2), W - vw / 2), min(max(aim.y, vh / 2), H - vh / 2), vw)
            }
            active = on
            if i == 0 { cx = Glide(goal.x); cy = Glide(goal.y); cw = Glide(goal.z) }
            cx.step(to: goal.x, omega: omega, dt: Float(dt))
            cy.step(to: goal.y, omega: omega, dt: Float(dt))
            cw.step(to: goal.z, omega: omega, dt: Float(dt))

            var p = Pose()
            p.view = SIMD3(cx.x, cy.x, cw.x)
            p.card = card
            p.cardRadius = s0[4].x

            // The pointer itself.
            p.cursor = place(path[i])
            while pi < presses.count, presses[pi].at <= t { pi += 1 }
            var down = false
            if pi > 0 {
                let c = presses[pi - 1]
                p.press = Float(t - c.at)
                p.pressAt = place(c.p)
                down = t < max(c.up, c.at + 0.09)
            }
            squeeze.step(to: down ? 0.8 : 1, omega: 38, dt: Float(dt))
            p.cursorScale = squeeze.x
            if simd_distance(path[i], prev) > 0.0004 || p.press < 0.1 || cut { lastMove = t }
            prev = path[i]
            // Looks ahead, so the pointer is back before it moves.
            let wakes = simd_distance(path[min(i + 30, n - 1)], path[i]) > 0.0006
            idle.step(to: e.cursor_idle && t - lastMove > 1.6 && !wakes ? 0 : 1, omega: 12, dt: Float(dt))
            let inside = path[i].x > -0.03 && path[i].x < 1.03 && path[i].y > -0.03 && path[i].y < 1.03
            p.cursorAlpha = !e.cursor || ev.t.isEmpty || !inside || st.kind == 1 ? 0 : idle.x
            sh = track.index(s, sh)
            let k = sh
            p.shape = k >= 0 ? ev.shape[k] : 0

            // The webcam steps aside when the pointer is about to go behind it.
            if hasCam, e.cam_dodge, st.kind == 0 {
                let f = min(i + 48, n - 1)
                let vw = goal.z, vh = vw * H / W
                let q = place(path[f])
                let on = SIMD2((q.x - goal.x + vw / 2) / vw * W, (q.y - goal.y + vh / 2) / vh * H)
                let home = bubble(e.cam_corner, Float(e.cam_size)).inset(-min(W, H) * 0.05)
                let other = (e.cam_corner.hasPrefix("t") ? "b" : "t") + e.cam_corner.suffix(1)
                let want = home.has(on) ? other : e.cam_corner
                if want != corner, t - cornerSince > 1.2 { corner = want; cornerSince = t }
            } else { corner = e.cam_corner }
            p.cam = Box(x: s0[5].x, y: s0[6].x, w: s0[7].x, h: s0[8].x)
            p.camRadius = s0[9].x
            p.camAlpha = s0[10].x
            p.camCut = s0[11].x
            poses[i] = p
        }
    }

    private static func blur(_ p: inout [SIMD2<Float>], _ a: Int, _ b: Int, _ r: Int) {
        let n = b - a + 1
        if n < 3 { return }
        let r = min(r, n - 1)
        let old = Array(p[a...b])
        func at(_ i: Int) -> SIMD2<Float> { old[min(max(i, 0), n - 1)] }
        var sum = SIMD2<Double>.zero
        for i in -r...r { sum += SIMD2<Double>(at(i)) }
        let k = 1 / Double(2 * r + 1)
        for i in 0..<n {
            p[a + i] = SIMD2<Float>(sum * k)
            sum += SIMD2<Double>(at(i + r + 1)) - SIMD2<Double>(at(i - r))
        }
    }

    func pose(_ t: Double) -> Pose {
        let f = min(max(t * Plan.rate, 0), Double(poses.count - 1))
        let i = Int(f), j = min(i + 1, poses.count - 1), k = Float(f - Double(i))
        let a = poses[i], b = poses[j]
        func m(_ x: Float, _ y: Float) -> Float { x + (y - x) * k }
        func box(_ x: Box, _ y: Box) -> Box { Box(x: m(x.x, y.x), y: m(x.y, y.y), w: m(x.w, y.w), h: m(x.h, y.h)) }
        var p = a
        p.view = a.view + (b.view - a.view) * k
        p.card = box(a.card, b.card)
        p.cardRadius = m(a.cardRadius, b.cardRadius)
        // Across a cut the pointer jumps rather than flies.
        p.cursor = simd_distance(a.cursor, b.cursor) > 160 ? a.cursor : a.cursor + (b.cursor - a.cursor) * k
        p.cursorScale = m(a.cursorScale, b.cursorScale)
        p.cursorAlpha = m(a.cursorAlpha, b.cursorAlpha)
        p.cam = box(a.cam, b.cam)
        p.camRadius = m(a.camRadius, b.camRadius)
        p.camAlpha = m(a.camAlpha, b.camAlpha)
        p.camCut = m(a.camCut, b.camCut)
        return p
    }
}
