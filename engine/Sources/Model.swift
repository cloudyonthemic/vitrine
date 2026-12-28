// The files inside a `.vitrine` recording, and the edit document the app sends as JSON.
import CoreGraphics
import Foundation

struct VitrineError: LocalizedError {
    let errorDescription: String?
    init(_ s: String) { errorDescription = s }
}

/// `meta.json`: facts about the recording. They never change after it is made.
struct Meta: Codable {
    var version = 1
    var title = "Recording"
    var created = 0.0
    /// display, window, area, device or sample
    var kind = "display"
    /// The size of the screen track in pixels, and how many of them make a point.
    var width = 0
    var height = 0
    var scale = 2.0
    var duration = 0.0
    var hasCamera = false
    var hasMic = false
    var hasSystem = false
    var cameraWidth = 0
    var cameraHeight = 0
    /// The radius of the recorded window's own corners in pixels. Outside them there is nothing to show.
    var corner: Double?
}

/// `events.json`: the pointer and keyboard, kept apart from the picture so they can be redrawn.
/// Times are seconds in the recording. Positions run from 0 to 1 across the captured picture.
struct Events: Codable {
    struct Click: Codable { var t: Double; var x: Double; var y: Double; var up: Double; var right = false }
    struct Key: Codable { var t: Double; var label: String }
    struct Shape: Codable { var name: String; var file: String?; var w: Double; var h: Double; var hx: Double; var hy: Double }
    /// One pointer sample per entry, written only when something changed.
    var t: [Double] = []
    var x: [Double] = []
    var y: [Double] = []
    var shape: [Int] = []
    var shapes: [Shape] = []
    var clicks: [Click] = []
    /// Shortcuts only, never typed text.
    var keys: [Key] = []
    /// When keys were pressed, without which ones.
    var typing: [Double] = []
}

struct Word: Codable { var a: Double; var b: Double; var w: String }

/// Decodes a field, or keeps its default when the document doesn't have it.
private func get<T: Decodable, K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ k: K, _ fallback: T) -> T {
    ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? fallback
}

/// `edit.json`: every choice made in the editor. The same shape as `core/edit.blood`.
struct Edit: Codable, Equatable {
    struct Clip: Codable, Equatable { var a: Double; var b: Double; var speed: Double }
    struct Zoom: Codable, Equatable { var a: Double; var b: Double; var scale: Double; var follow: Bool; var x: Double; var y: Double }
    struct Layout: Codable, Equatable { var a: Double; var b: Double; var kind: String }

    /// The parts of the recording that are kept, in order.
    var clips: [Clip] = []
    var zooms: [Zoom] = []
    var layouts: [Layout] = []

    var aspect = "auto"
    var bg_kind = "wallpaper"
    var bg_name = "bone"
    var bg_color = 0x1E1E21
    var bg_path = ""
    var bg_blur = 0.0
    var pad = 0.08
    var radius = 0.35
    var shadow = 0.6
    var zoom_speed = 0.5
    var motion_blur = 0.5

    var cursor = true
    var cursor_size = 1.6
    var cursor_smooth = 0.5
    var cursor_style = "system"
    var cursor_idle = false
    var cursor_ripple = false

    var cam_shape = "circle"
    var cam_size = 0.24
    var cam_corner = "br"
    var cam_mirror = true
    var cam_dodge = true
    var cam_shrink = true
    var cam_bg = "keep"

    var mic_gain = 1.0
    var system_gain = 0.8
    var denoise = false
    var level = false

    var captions = false
    var caption_size = 0.5
    var caption_low = true
    var keys = true

    init() {}
    enum CodingKeys: String, CodingKey {
        case clips, zooms, layouts, aspect, bg_kind, bg_name, bg_color, bg_path, bg_blur, pad, radius, shadow, zoom_speed, motion_blur
        case cursor, cursor_size, cursor_smooth, cursor_style, cursor_idle, cursor_ripple
        case cam_shape, cam_size, cam_corner, cam_mirror, cam_dodge, cam_shrink, cam_bg
        case mic_gain, system_gain, denoise, level, captions, caption_size, caption_low, keys
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Edit()
        clips = get(c, .clips, d.clips); zooms = get(c, .zooms, d.zooms); layouts = get(c, .layouts, d.layouts)
        aspect = get(c, .aspect, d.aspect)
        bg_kind = get(c, .bg_kind, d.bg_kind); bg_name = get(c, .bg_name, d.bg_name); bg_color = get(c, .bg_color, d.bg_color)
        bg_path = get(c, .bg_path, d.bg_path); bg_blur = get(c, .bg_blur, d.bg_blur)
        pad = get(c, .pad, d.pad); radius = get(c, .radius, d.radius); shadow = get(c, .shadow, d.shadow)
        zoom_speed = get(c, .zoom_speed, d.zoom_speed); motion_blur = get(c, .motion_blur, d.motion_blur)
        cursor = get(c, .cursor, d.cursor); cursor_size = get(c, .cursor_size, d.cursor_size)
        cursor_smooth = get(c, .cursor_smooth, d.cursor_smooth); cursor_style = get(c, .cursor_style, d.cursor_style)
        cursor_idle = get(c, .cursor_idle, d.cursor_idle); cursor_ripple = get(c, .cursor_ripple, d.cursor_ripple)
        cam_shape = get(c, .cam_shape, d.cam_shape); cam_size = get(c, .cam_size, d.cam_size); cam_corner = get(c, .cam_corner, d.cam_corner)
        cam_mirror = get(c, .cam_mirror, d.cam_mirror); cam_dodge = get(c, .cam_dodge, d.cam_dodge)
        cam_shrink = get(c, .cam_shrink, d.cam_shrink); cam_bg = get(c, .cam_bg, d.cam_bg)
        mic_gain = get(c, .mic_gain, d.mic_gain); system_gain = get(c, .system_gain, d.system_gain)
        denoise = get(c, .denoise, d.denoise); level = get(c, .level, d.level)
        captions = get(c, .captions, d.captions); caption_size = get(c, .caption_size, d.caption_size)
        caption_low = get(c, .caption_low, d.caption_low); keys = get(c, .keys, d.keys)
    }

    /// Clips that make sense for a recording of this length. Nothing kept means everything is kept.
    func kept(_ duration: Double) -> [Clip] {
        var out: [Clip] = []
        var last = 0.0
        for c in clips.sorted(by: { $0.a < $1.a }) {
            let a = max(c.a, last), b = min(c.b, duration)
            if b - a < 0.02 { continue }
            out.append(Clip(a: a, b: b, speed: min(max(c.speed, 0.25), 16)))
            last = b
        }
        return out.isEmpty ? [Clip(a: 0, b: max(duration, 0.1), speed: 1)] : out
    }
}

/// Converts between time in the recording and time in the finished video.
struct TimeMap {
    struct Span { var a: Double; var b: Double; var speed: Double; var at: Double }
    let spans: [Span]
    let duration: Double

    init(_ clips: [Edit.Clip]) {
        var at = 0.0
        spans = clips.map { c in
            defer { at += (c.b - c.a) / c.speed }
            return Span(a: c.a, b: c.b, speed: c.speed, at: at)
        }
        duration = at
    }

    /// The span playing at `t`, searching from `hint` so that walking forward costs nothing.
    func index(_ t: Double, _ hint: Int = 0) -> Int {
        var i = min(max(hint, 0), spans.count - 1)
        while i > 0, t < spans[i].at { i -= 1 }
        while i + 1 < spans.count, t >= spans[i + 1].at { i += 1 }
        return i
    }

    func source(_ t: Double, _ hint: Int = 0) -> Double {
        let s = spans[index(t, hint)]
        return min(max(s.a + (t - s.at) * s.speed, s.a), s.b)
    }

    /// Where a moment of the recording plays, or nil when it was cut.
    func output(_ s: Double) -> Double? {
        for p in spans where s >= p.a && s <= p.b { return p.at + (s - p.a) / p.speed }
        return nil
    }
}

/// A `.vitrine` folder.
final class Project {
    let url: URL
    var meta: Meta
    let events: Events
    var words: [Word]

    init(_ url: URL) throws {
        self.url = url
        let dec = JSONDecoder()
        guard let m = try? Data(contentsOf: url.appendingPathComponent("meta.json")) else { throw VitrineError("This isn't a Vitrine recording, or it's incomplete.") }
        meta = try dec.decode(Meta.self, from: m)
        events = (try? Data(contentsOf: url.appendingPathComponent("events.json"))).flatMap { try? dec.decode(Events.self, from: $0) } ?? Events()
        words = (try? Data(contentsOf: url.appendingPathComponent("words.json"))).flatMap { try? dec.decode([Word].self, from: $0) } ?? []
        guard FileManager.default.fileExists(atPath: screen.path) else { throw VitrineError("The recording's video is missing.") }
    }

    func file(_ name: String) -> URL { url.appendingPathComponent(name) }
    var screen: URL { file("screen.mov") }
    var camera: URL { file("camera.mov") }
    var mic: URL { file("mic.m4a") }
    var system: URL { file("system.m4a") }

    static func save<T: Encodable>(_ v: T, _ url: URL) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        try e.encode(v).write(to: url, options: .atomic)
    }

    /// The edit to start with: everything kept, and a zoom wherever something was clicked.
    func firstEdit() -> Edit {
        var e = Edit()
        e.clips = [.init(a: 0, b: meta.duration, speed: 1)]
        e.zooms = AutoZoom.plan(events, meta)
        if meta.kind == "device" { e.cursor = false; e.radius = 1; e.pad = 0.06 }
        return e
    }
}
