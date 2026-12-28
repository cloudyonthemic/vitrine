// Makes a recording without recording anything: a small exhibition planner, drawn in code, used by an
// invisible hand. It lets people try the editor before granting any permission, and is what the tests
// and the pictures in the README are made from.
import AVFoundation
import AppKit
import CoreText

enum Sample {
    static let W = 1440.0, H = 900.0, length = 16.0

    // MARK: The hand

    struct Stop { var t: Double; var x: Double; var y: Double; var click: Bool; var shape: Int }
    // Shapes: 0 arrow, 1 hand, 2 I-beam.
    static let stops: [Stop] = [
        .init(t: 0.0, x: 820, y: 560, click: false, shape: 0), .init(t: 0.7, x: 835, y: 548, click: false, shape: 0),
        .init(t: 1.7, x: 104, y: 203, click: true, shape: 1), .init(t: 2.4, x: 110, y: 206, click: false, shape: 1),
        .init(t: 3.5, x: 1322, y: 77, click: true, shape: 1), .init(t: 4.0, x: 1318, y: 80, click: false, shape: 0),
        .init(t: 4.7, x: 640, y: 377, click: true, shape: 2), .init(t: 7.3, x: 648, y: 380, click: false, shape: 2),
        .init(t: 8.0, x: 728, y: 463, click: true, shape: 1), .init(t: 8.5, x: 730, y: 465, click: false, shape: 1),
        .init(t: 9.3, x: 868, y: 584, click: true, shape: 1), .init(t: 10.0, x: 862, y: 580, click: false, shape: 0),
        .init(t: 11.4, x: 520, y: 236, click: true, shape: 1), .init(t: 12.4, x: 530, y: 240, click: false, shape: 1),
        .init(t: 14.2, x: 900, y: 660, click: false, shape: 0), .init(t: 16.0, x: 905, y: 664, click: false, shape: 0),
    ]
    static let typed = "Harbour at noon", typeFrom = 5.1, typeStep = 0.125

    static func events() -> Events {
        var e = Events()
        func shape(_ n: String) -> Events.Shape { .init(name: n, file: nil, w: 0, h: 0, hx: 0, hy: 0) }
        e.shapes = [shape("arrow"), shape("pointinghand"), shape("ibeamhorizontal")]
        var seg = 0
        for i in 0...Int(length * 120) {
            let t = Double(i) / 120
            while seg + 1 < stops.count - 1, t >= stops[seg + 1].t { seg += 1 }
            let a = stops[seg], b = stops[seg + 1]
            // People reach fast and correct slowly, along a slight arc, with a little tremor.
            let far = hypot(b.x - a.x, b.y - a.y), move = min(0.28 + far / 1500, (b.t - a.t))
            let k = min(max((t - (b.t - 0.12 - move)) / move, 0), 1), s = k * k * k * (k * (k * 6 - 15) + 10)
            let bend = sin(.pi * s) * min(far * 0.07, 46), live = k > 0 && k < 1 ? 1.0 : 0.0
            let nx = far > 1 ? -(b.y - a.y) / far : 0, ny = far > 1 ? (b.x - a.x) / far : 0
            let x = a.x + (b.x - a.x) * s + nx * bend + live * (sin(t * 47) * 1.6 + sin(t * 83) * 0.9)
            let y = a.y + (b.y - a.y) * s + ny * bend + live * (cos(t * 53) * 1.6 + sin(t * 71) * 0.9)
            let sh = s > 0.92 ? b.shape : s < 0.08 ? a.shape : 0
            let px = (x * 2).rounded() / 2 / W, py = (y * 2).rounded() / 2 / H
            if e.x.last != px || e.y.last != py || e.shape.last != sh { e.t.append(t); e.x.append(px); e.y.append(py); e.shape.append(sh) }
        }
        e.clicks = stops.filter(\.click).map { .init(t: $0.t, x: $0.x / W, y: $0.y / H, up: $0.t + 0.09) }
        e.typing = (0..<typed.count).map { typeFrom + Double($0) * typeStep }
        e.keys = [.init(t: 9.26, label: "⌘S")]
        return e
    }

    // MARK: The app

    private static func hex(_ h: Int, _ a: Double = 1) -> CGColor { CGColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a) }
    private static let ink = 0x1C1C1F, soft = 0x737378, line = 0xE5E5E8, paper = 0xFBFBFC, side = 0xF2F2F4, accent = 0x1C1C1F

    private struct Pen {
        let c: CGContext
        func fill(_ r: CGRect, _ h: Int, _ radius: Double = 0, _ a: Double = 1) {
            c.setFillColor(hex(h, a))
            c.addPath(CGPath(roundedRect: r, cornerWidth: min(radius, r.width / 2), cornerHeight: min(radius, r.height / 2), transform: nil)); c.fillPath()
        }
        func edge(_ r: CGRect, _ h: Int, _ radius: Double, _ w: Double = 1) {
            c.setStrokeColor(hex(h)); c.setLineWidth(w)
            c.addPath(CGPath(roundedRect: r.insetBy(dx: w / 2, dy: w / 2), cornerWidth: radius, cornerHeight: radius, transform: nil)); c.strokePath()
        }
        @discardableResult
        func text(_ s: String, _ x: Double, _ y: Double, _ size: Double, _ h: Int, _ weight: NSFont.Weight = .regular, serif: Bool = false, a: Double = 1, right: Bool = false) -> Double {
            var f = NSFont.systemFont(ofSize: size, weight: weight)
            if serif, let d = f.fontDescriptor.withDesign(.serif) { f = NSFont(descriptor: d, size: size) ?? f }
            let l = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: NSColor(cgColor: hex(h, a))!]))
            let w = CTLineGetTypographicBounds(l, nil, nil, nil)
            c.saveGState()
            c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            c.textPosition = CGPoint(x: right ? x - w : x, y: y)
            CTLineDraw(l, c)
            c.restoreGState()
            return w
        }
    }

    /// Small abstract paintings.
    private static func art(_ p: Pen, _ r: CGRect, _ i: Int) {
        let sets = [[0xE9DFC9, 0xC8452F, 0x23303B, 0xE3A93B], [0x2C5C74, 0xF0E3C4, 0xD9703F, 0x9CC3C4], [0xE8C9B9, 0x7A3E48, 0x2D3E4E, 0xF2EBDD], [0x3C5A40, 0xE7D9A8, 0xC05B3A, 0xA9BE8E], [0xDCE3E3, 0x34465E, 0xE0A15A, 0xB7452F], [0x9FC6D3, 0xF6D48B, 0xE8744C, 0x24506B]]
        let k = sets[i % sets.count], c = p.c
        c.saveGState()
        c.addPath(CGPath(roundedRect: r, cornerWidth: r.width * 0.05, cornerHeight: r.width * 0.05, transform: nil)); c.clip()
        p.fill(r, k[0])
        let w = r.width, h = r.height, x = r.minX, y = r.minY
        func dot(_ cx: Double, _ cy: Double, _ s: Double, _ col: Int) { p.fill(CGRect(x: x + (cx - s) * w, y: y + cy * h - s * w, width: 2 * s * w, height: 2 * s * w), col, 9999) }
        switch i % 6 {
        case 0: dot(0.38, 0.42, 0.26, k[1]); p.fill(CGRect(x: x + 0.55 * w, y: y, width: 0.12 * w, height: h), k[2]); p.fill(CGRect(x: x, y: y + 0.78 * h, width: w, height: 0.08 * h), k[3])
        case 1: p.fill(CGRect(x: x, y: y + 0.55 * h, width: w, height: 0.45 * h), k[3]); dot(0.66, 0.36, 0.17, k[1]); p.fill(CGRect(x: x + 0.12 * w, y: y + 0.4 * h, width: 0.24 * w, height: 0.42 * h), k[2])
        case 2: for j in 0..<4 { p.fill(CGRect(x: x + Double(j) * 0.25 * w, y: y + Double(j) * 0.14 * h, width: 0.25 * w, height: h), k[(j % 3) + 1]) }
        case 3: dot(0.5, 1.0, 0.44, k[1]); dot(0.5, 1.0, 0.29, k[2]); dot(0.5, 1.0, 0.14, k[3])
        case 4: p.fill(CGRect(x: x + 0.16 * w, y: y + 0.16 * h, width: 0.5 * w, height: 0.5 * h), k[1]); p.fill(CGRect(x: x + 0.42 * w, y: y + 0.42 * h, width: 0.42 * w, height: 0.42 * h), k[2]); dot(0.76, 0.24, 0.1, k[3])
        default:
            p.fill(CGRect(x: x, y: y + 0.58 * h, width: w, height: 0.42 * h), k[3]); dot(0.7, 0.3, 0.13, k[1])
            for (j, v) in [0.18, 0.42, 0.66].enumerated() {
                c.setFillColor(hex(j == 1 ? k[2] : 0xF7F1E3)); c.move(to: CGPoint(x: x + v * w, y: y + (0.3 + Double(j) * 0.05) * h)); c.addLine(to: CGPoint(x: x + v * w, y: y + 0.62 * h)); c.addLine(to: CGPoint(x: x + (v + 0.17) * w, y: y + 0.62 * h)); c.closePath(); c.fillPath()
            }
            for j in 0..<4 { p.fill(CGRect(x: x + (0.1 + 0.2 * Double(j)) * w, y: y + (0.7 + 0.07 * Double(j % 3)) * h, width: 0.16 * w, height: 0.018 * h), 0xBFD9E0) }
        }
        c.restoreGState()
    }

    private static func ease(_ t: Double, _ a: Double, _ d: Double) -> Double { let k = min(max((t - a) / d, 0), 1); return 1 - pow(1 - k, 3) }

    private static let rows = [("Two chairs", "Ines Marlow", "Oil on canvas", "Room 1"), ("The orchard wall", "Tomas Reyk", "Tempera", "Room 1"), ("Study in ochre", "Ada Brandt", "Gouache", "Room 2"), ("Night ferry", "Ines Marlow", "Oil on canvas", "Room 2"), ("Low tide", "Jun Okafor", "Watercolour", "Room 3")]

    private static func draw(_ c: CGContext, _ t: Double) {
        let p = Pen(c: c)
        let works = t >= 1.74, open = ease(t, 3.56, 0.28) - ease(t, 9.36, 0.22), saved = ease(t, 9.5, 0.4), picked = ease(t, 11.46, 0.35)
        p.fill(CGRect(x: 0, y: 0, width: W, height: H), paper)
        // Sidebar
        p.fill(CGRect(x: 0, y: 0, width: 232, height: H), side)
        for (i, col) in [0xEC6A5E, 0xF4BF4F, 0x61C554].enumerated() { p.fill(CGRect(x: 20 + Double(i) * 20, y: 20, width: 12, height: 12), col, 6) }
        p.text("Atelier", 24, 78, 24, ink, .semibold, serif: true)
        p.text("Spring exhibition", 24, 100, 13, soft)
        for (i, n) in ["Overview", "Works", "Rooms", "Loans", "Visitors"].enumerated() {
            let y = 140 + Double(i) * 42, on = works ? i == 1 : i == 0
            if on { p.fill(CGRect(x: 12, y: y + 0, width: 208, height: 36), 0xE2E2E6, 9) }
            p.fill(CGRect(x: 26, y: y + 12, width: 12, height: 12), on ? accent : 0xB6B6BC, i % 2 == 0 ? 6 : 3)
            p.text(n, 52, y + 23.5, 15, on ? ink : soft, on ? .semibold : .medium)
        }
        p.fill(CGRect(x: 20, y: H - 60, width: 34, height: 34), 0xD98F6C, 17); p.text("IM", 28.5, H - 38, 13, 0xFFFFFF, .semibold); p.text("Ines Marlow", 66, H - 38, 14, ink, .medium)
        // Main
        p.text(works ? "Works" : "Overview", 272, 90, 32, ink, .semibold, serif: true)
        p.fill(CGRect(x: 1258, y: 54, width: 142, height: 44), t >= 3.5 && t < 3.62 ? 0x46464C : accent, 11)
        p.text("Add work", 1296, 81.5, 15, 0xFFFFFF, .semibold)
        p.fill(CGRect(x: 1277, y: 75, width: 12, height: 2), 0xFFFFFF); p.fill(CGRect(x: 1282, y: 70, width: 2, height: 12), 0xFFFFFF)
        if !works {
            for (i, v) in [("38", "works on show"), ("6", "rooms"), ("1,204", "visitors this week")].enumerated() {
                let r = CGRect(x: 272 + Double(i) * 382, y: 128, width: 364, height: 128)
                p.fill(r, 0xFFFFFF, 14); p.edge(r, line, 14)
                p.text(v.0, r.minX + 24, 192, 40, ink, .semibold, serif: true); p.text(v.1, r.minX + 24, 226, 15, soft)
            }
            for i in 0..<6 { art(p, CGRect(x: 272 + Double(i % 3) * 382, y: 288 + Double(i / 3) * 296, width: 364, height: 276), i) }
        } else {
            let wide = 1128.0 - 356 * picked
            p.text("Title", 352, 146, 13, soft, .medium); p.text("Artist", 640, 146, 13, soft, .medium)
            c.saveGState(); c.clip(to: CGRect(x: 272, y: 120, width: wide, height: 700))
            p.text("Medium", 850, 146, 13, soft, .medium); p.text("Room", 1080, 146, 13, soft, .medium)
            var y = 164.0
            func row(_ i: Int, _ d: (String, String, String, String), _ a: Double, new: Bool) {
                let r = CGRect(x: 272, y: y + 6, width: wide, height: 72)
                if new { p.fill(r, 0xE6E6EA, 12, a * (0.35 + 0.65 * max(1 - max(t - 10.4, 0) * 1.2, picked))) }
                c.saveGState(); c.setAlpha(a)
                art(p, CGRect(x: 286, y: y + 15, width: 54, height: 54), i)
                p.text(d.0, 360, y + 48, 17, ink, .medium, serif: true); p.text(d.1, 640, y + 47, 15, soft); p.text(d.2, 850, y + 47, 15, soft); p.text(d.3, 1080, y + 47, 15, soft)
                p.fill(CGRect(x: 272, y: y + 83, width: wide, height: 1), line)
                c.restoreGState()
            }
            if saved > 0 { row(5, ("Harbour at noon", "Ines Marlow", "Watercolour", "Room 3"), saved, new: true); y += 84 * saved }
            for (i, d) in rows.enumerated() { row(i, d, 1, new: false); y += 84 }
            c.restoreGState()
            if picked > 0 {
                let x = 1064 + 80 * (1 - picked)
                c.saveGState(); c.setAlpha(picked)
                let r = CGRect(x: x, y: 128, width: 336, height: 560)
                p.fill(r, 0xFFFFFF, 16); p.edge(r, line, 16)
                art(p, CGRect(x: x + 20, y: 148, width: 296, height: 296), 5)
                p.text("Harbour at noon", x + 20, 484, 24, ink, .semibold, serif: true)
                p.text("Ines Marlow", x + 20, 510, 15, soft)
                for (i, v) in [("Medium", "Watercolour"), ("Room", "Room 3"), ("Status", "Ready to hang")].enumerated() {
                    let yy = 552 + Double(i) * 38
                    p.text(v.0, x + 20, yy, 14, soft); p.text(v.1, x + 316, yy, 14, i == 2 ? accent : ink, .medium, right: true)
                    if i < 2 { p.fill(CGRect(x: x + 20, y: yy + 14, width: 296, height: 1), line) }
                }
                c.restoreGState()
            }
            let toast = ease(t, 9.7, 0.3) - ease(t, 12.6, 0.3)
            if toast > 0.01 {
                c.saveGState(); c.setAlpha(toast)
                let y = H - 76 + 14 * (1 - toast)
                p.fill(CGRect(x: 690, y: y, width: 292, height: 48), ink, 13)
                p.fill(CGRect(x: 706, y: y + 17, width: 14, height: 14), 0xFFFFFF, 7); p.text("Harbour at noon added", 732, y + 30, 15, 0xFFFFFF, .medium)
                c.restoreGState()
            }
        }
        if open > 0.01 {
            p.fill(CGRect(x: 0, y: 0, width: W, height: H), 0x141416, 0, 0.36 * open)
            c.saveGState(); c.setAlpha(open)
            let s = 0.96 + 0.04 * open
            c.translateBy(x: 720, y: 450); c.scaleBy(x: s, y: s); c.translateBy(x: -720, y: -450)
            let r = CGRect(x: 492, y: 274, width: 456, height: 352)
            c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -36), blur: 90, color: hex(0, 0.3)); p.fill(r, 0xFFFFFF, 18); c.restoreGState()
            p.text("Add a work", 520, 320, 23, ink, .semibold, serif: true)
            p.text("Title", 520, 352, 13, soft, .medium)
            let field = CGRect(x: 520, y: 360, width: 400, height: 42), focus = t > 4.72
            p.fill(field, 0xFFFFFF, 9); p.edge(field, focus ? accent : 0xD2D2D7, 9, focus ? 2 : 1)
            let n = min(max(Int((t - typeFrom) / typeStep) + 1, 0), typed.count)
            var w = 0.0
            if n > 0 { w = p.text(String(typed.prefix(n)), 534, 386.5, 16, ink) } else { p.text("Untitled", 534, 386.5, 16, 0xADADB3) }
            if focus, t < 8, Int(t * 2) % 2 == 0 || (t > 5 && t < 7.1) { p.fill(CGRect(x: 535 + w, y: 371, width: 2, height: 20), accent) }
            p.text("Medium", 520, 434, 13, soft, .medium)
            let chosen = t >= 8.0
            for (i, m) in ["Oil", "Watercolour", "Gouache"].enumerated() {
                let b = CGRect(x: [520, 596, 730][i], y: 443, width: [66, 124, 98][i], height: 40), on = chosen && i == 1
                let bb = i == 1 ? CGRect(x: 666, y: 443, width: 124, height: 40) : i == 2 ? CGRect(x: 800, y: 443, width: 120, height: 40) : CGRect(x: 520, y: 443, width: 136, height: 40)
                _ = b
                p.fill(bb, on ? 0xE6E6EA : 0xFFFFFF, 9); p.edge(bb, on ? accent : 0xD2D2D7, 9, on ? 2 : 1)
                let tw = Double((m as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 15, weight: .medium)]).width)
                p.text(m, bb.midX - tw / 2, 468, 15, on ? accent : ink, .medium)
            }
            p.fill(CGRect(x: 520, y: 520, width: 400, height: 1), line)
            p.text("Cancel", 744, 589, 15, soft, .medium)
            p.fill(CGRect(x: 816, y: 562, width: 104, height: 42), t >= 9.3 && t < 9.42 ? 0x46464C : accent, 10); p.text("Save", 850, 588.5, 15, 0xFFFFFF, .semibold)
            c.restoreGState()
        }
    }

    /// Whether anything on screen is changing at `t`, so still stretches need no frames, as in a real recording.
    private static func busy(_ t: Double) -> Bool {
        [(1.7, 1.8), (3.48, 3.9), (4.7, 7.15), (7.95, 8.1), (9.28, 11.0), (11.4, 11.9), (12.55, 12.95)].contains { $0.0 <= t && t <= $0.1 }
    }

    // MARK: Files

    static let script = "This is, um, our exhibition planner. I'll add a new work, give it a title, and choose the medium. Then I save it. And there it is, ready to hang."

    static func make(in dir: URL, camera: Bool = false, voice: Bool = true) async throws -> URL {
        let out = dir.appendingPathComponent("Sample.vitrine")
        let temp = dir.appendingPathComponent(".\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        var m = Meta()
        m.title = "Sample: Atelier"; m.kind = "sample"; m.created = Date().timeIntervalSince1970
        m.width = Int(W * 2); m.height = Int(H * 2); m.duration = length
        if camera { m.hasCamera = true; m.cameraWidth = 1280; m.cameraHeight = 720 }
        let size = (m.width, m.height), person = camera ? Engine.shared.picture("person.png") : nil
        async let screen: Void = film(temp.appendingPathComponent("screen.mov"), size.0, size.1, 60, every: { busy($0) }) { c, t in
            c.translateBy(x: 0, y: CGFloat(size.1)); c.scaleBy(x: 2, y: -2)
            draw(c, t)
        }
        async let face: Void = camera ? film(temp.appendingPathComponent("camera.mov"), 1280, 720, 30, every: { _ in true }) { c, t in
            room(c)
            guard let person else { return }
            // Talking: small nods, a slow sway, and a breath.
            let talk = t > 0.4 && t < 13 ? 1.0 : 0.25
            let nod = (sin(t * 5.3) * 3 + sin(t * 3.1) * 4) * talk, sway = sin(t * 0.9) * 9 + sin(t * 2.3) * 3 * talk
            c.saveGState()
            c.translateBy(x: 640 + sway, y: -40)
            c.rotate(by: (sin(t * 1.1) * 0.012 + sin(t * 2.7) * 0.006 * talk))
            c.scaleBy(x: 1 + sin(t * 1.6) * 0.002, y: 1 + sin(t * 1.6) * 0.004)
            c.interpolationQuality = .high
            c.draw(person, in: CGRect(x: -375, y: nod, width: 750, height: 750))
            c.restoreGState()
        } : ()
        _ = try await (screen, face)
        if voice, (try? await speak(temp.appendingPathComponent("mic.m4a"))) != nil { m.hasMic = true }
        try Project.save(events(), temp.appendingPathComponent("events.json"))
        try Project.save(m, temp.appendingPathComponent("meta.json"))
        try? FileManager.default.removeItem(at: out)
        try FileManager.default.moveItem(at: temp, to: out)
        return out
    }

    /// A studio wall behind the person, out of focus: dark at the edges, with a lamp to the left.
    private static func room(_ c: CGContext) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        c.setFillColor(hex(0x24262B)); c.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
        func light(_ x: Double, _ y: Double, _ r: Double, _ col: Int, _ a: Double) {
            let g = CGGradient(colorsSpace: space, colors: [hex(col, a), hex(col, a * 0.45), hex(col, 0)] as CFArray, locations: [0, 0.4, 1])!
            c.drawRadialGradient(g, startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: r, options: [])
        }
        light(560, 470, 640, 0x8D94A3, 0.75); light(300, 560, 300, 0xF3D9B8, 0.55); light(1100, 260, 420, 0x4A5468, 0.6)
    }

    private static func film(_ url: URL, _ w: Int, _ h: Int, _ fps: Int, every: (Double) -> Bool, _ paint: (CGContext, Double) -> Void) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [AVVideoQualityKey: 0.85, AVVideoAllowFrameReorderingKey: false, AVVideoMaxKeyFrameIntervalDurationKey: 0.5]])
        input.expectsMediaDataInRealTime = false
        let pool = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? VitrineError("The sample can't be written.") }
        writer.startSession(atSourceTime: .zero)
        let n = Int(length) * fps
        for i in 0...n where i == 0 || i == n || every(Double(i) / Double(fps)) || every(Double(i - 1) / Double(fps)) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(3)) }
            try autoreleasepool {
                var b: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool.pixelBufferPool!, &b)
                guard let b else { throw VitrineError("Out of memory") }
                CVPixelBufferLockBaseAddress(b, [])
                defer { CVPixelBufferUnlockBaseAddress(b, []) }
                let c = CGContext(data: CVPixelBufferGetBaseAddress(b), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
                paint(c, Double(i) / Double(fps))
                pool.append(b, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps)))
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: length, preferredTimescale: 600))
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? VitrineError("The sample couldn't be made.") }
    }

    private static func speak(_ url: URL) async throws {
        let synth = AVSpeechSynthesizer(), u = AVSpeechUtterance(string: script)
        u.voice = AVSpeechSynthesisVoice(language: "en-GB") ?? AVSpeechSynthesisVoice(language: "en-US")
        u.rate = 0.47
        u.preUtteranceDelay = 0.4
        nonisolated(unsafe) var file: AVAudioFile?
        nonisolated(unsafe) var ended = false
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            synth.write(u) { b in
                guard let b = b as? AVAudioPCMBuffer, !ended else { return }
                if b.frameLength == 0 { ended = true; file = nil; done.resume(); return }
                do {
                    if file == nil { file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1], commonFormat: b.format.commonFormat, interleaved: b.format.isInterleaved) }
                    if b.format.sampleRate == file!.processingFormat.sampleRate { try file!.write(from: b) } else {
                        let conv = AVAudioConverter(from: b.format, to: file!.processingFormat)!
                        conv.primeMethod = .none
                        let o = AVAudioPCMBuffer(pcmFormat: file!.processingFormat, frameCapacity: AVAudioFrameCount(Double(b.frameLength) * file!.processingFormat.sampleRate / b.format.sampleRate) + 16)!
                        nonisolated(unsafe) var fed = false
                        conv.convert(to: o, error: nil) { _, s in if fed { s.pointee = .noDataNow; return nil }; fed = true; s.pointee = .haveData; return b }
                        try file!.write(from: o)
                    }
                } catch { ended = true; done.resume(throwing: error) }
            }
        }
        withExtendedLifetime(synth) {}
    }
}
