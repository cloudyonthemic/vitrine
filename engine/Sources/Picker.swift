// Choosing what to record: a window by pointing at it, or an area by dragging.
import AppKit
import AVFoundation
import ScreenCaptureKit

struct Pick: Codable {
    var kind = "display"
    var display: UInt32 = 0
    var window: UInt32 = 0
    var x = 0.0, y = 0.0, w = 0.0, h = 0.0
    var name = ""
}

/// The app's one bright colour.
let markWhite = NSColor(white: 0.97, alpha: 1)

final class Picker {
    static let shared = Picker()
    private var panels: [NSPanel] = []
    private var kind = "area"
    struct Target { var id: CGWindowID; var frame: CGRect; var name: String }
    fileprivate var targets: [Target] = []

    func begin(_ kind: String) {
        end()
        self.kind = kind
        if kind == "display", NSScreen.screens.count == 1 { finish(pick(NSScreen.screens[0])); return }
        targets = kind == "window" ? Self.windows() : []
        for s in NSScreen.screens {
            let p = Overlay(contentRect: s.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .screenSaver
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.acceptsMouseMovedEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.isReleasedWhenClosed = false
            let v = PickView(frame: CGRect(origin: .zero, size: s.frame.size))
            v.picker = self; v.screen = s; v.kind = kind
            p.contentView = v
            p.setFrame(s.frame, display: true)
            p.orderFrontRegardless()
            panels.append(p)
        }
        panels.first { $0.frame.contains(NSEvent.mouseLocation) }?.makeKeyAndOrderFront(nil)
    }

    func end() { panels.forEach { $0.orderOut(nil); $0.close() }; panels = [] }
    fileprivate func cancel() { end(); Bus.shared.post(.pickCancelled) }
    fileprivate func finish(_ p: Pick) { end(); Bus.shared.post(.picked, 0, json(p)) }

    fileprivate func pick(_ s: NSScreen) -> Pick { Pick(kind: "display", display: s.number, w: s.frame.width, h: s.frame.height, name: s.localizedName) }

    /// Ordinary windows from front to back, in global points from the top left.
    static func windows() -> [Target] {
        let me = ProcessInfo.processInfo.processIdentifier
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return all.compactMap { i in
            guard (i[kCGWindowLayer as String] as? Int) == 0, (i[kCGWindowOwnerPID as String] as? Int32) != me, (i[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let id = i[kCGWindowNumber as String] as? CGWindowID, let b = i[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b), r.width > 80, r.height > 60 else { return nil }
            return Target(id: id, frame: r, name: i[kCGWindowOwnerName as String] as? String ?? "Window")
        }
    }

    private final class Overlay: NSPanel {
        override var canBecomeKey: Bool { true }
    }
}

extension NSScreen {
    var number: UInt32 { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 }
}

private final class PickView: NSView {
    weak var picker: Picker?
    var screen: NSScreen!
    var kind = "area"
    private var from: CGPoint?
    private var box = CGRect.zero
    private var hover: Picker.Target?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .cursorUpdate, .mouseEnteredAndExited], owner: self))
    }
    override func cursorUpdate(with e: NSEvent) { (kind == "area" ? NSCursor.crosshair : .pointingHand).set() }

    /// This display's corner in the global space that has its origin at the top left.
    private var origin: CGPoint { CGPoint(x: screen.frame.minX, y: (NSScreen.screens.first?.frame.height ?? 0) - screen.frame.maxY) }

    private func aim(_ p: CGPoint) {
        guard kind == "window" else { return }
        let g = CGPoint(x: p.x + origin.x, y: p.y + origin.y)
        let t = picker?.targets.first { $0.frame.contains(g) }
        if t?.id != hover?.id { hover = t; needsDisplay = true }
    }
    override func mouseMoved(with e: NSEvent) { aim(convert(e.locationInWindow, from: nil)) }
    override func mouseEntered(with e: NSEvent) { window?.makeKey(); if kind == "display" { hover = .init(id: 0, frame: .zero, name: screen.localizedName); needsDisplay = true } }
    override func mouseExited(with e: NSEvent) { hover = nil; needsDisplay = true }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if kind == "display" { picker?.finish(picker!.pick(screen)); return }
        if kind == "window" {
            aim(p)
            if let h = hover { picker?.finish(Pick(kind: "window", display: screen.number, window: h.id, x: h.frame.minX, y: h.frame.minY, w: h.frame.width, h: h.frame.height, name: h.name)) }
            return
        }
        from = p; box = .zero; needsDisplay = true
    }
    override func mouseDragged(with e: NSEvent) {
        guard kind == "area", let a = from else { return }
        let b = convert(e.locationInWindow, from: nil)
        var w = b.x - a.x, h = b.y - a.y
        // Shift keeps it 16:9.
        if e.modifierFlags.contains(.shift) { h = abs(w) * 9 / 16 * (h < 0 ? -1 : 1) }
        w = min(max(w, -a.x), bounds.width - a.x); h = min(max(h, -a.y), bounds.height - a.y)
        box = CGRect(x: min(a.x, a.x + w), y: min(a.y, a.y + h), width: abs(w), height: abs(h)).integral
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) {
        guard kind == "area" else { return }
        from = nil
        if box.width < 60 || box.height < 60 { box = .zero; needsDisplay = true; return }
        picker?.finish(Pick(kind: "area", display: screen.number, x: box.minX, y: box.minY, w: box.width, h: box.height, name: "\(Int(box.width)) × \(Int(box.height))"))
    }
    override func keyDown(with e: NSEvent) { if e.keyCode == 53 { picker?.cancel() } else { super.keyDown(with: e) } }
    override func rightMouseDown(with e: NSEvent) { picker?.cancel() }

    override func draw(_ r: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.setFillColor(CGColor(gray: 0.02, alpha: 0.52))
        c.fill(bounds)
        var hole = box, radius: CGFloat = 0
        if kind == "window", let h = hover { hole = h.frame.offsetBy(dx: -origin.x, dy: -origin.y); radius = 14 }
        if kind == "display", hover != nil { hole = bounds.insetBy(dx: 3, dy: 3); radius = 12 }
        if hole.width > 1 {
            let path = CGPath(roundedRect: hole, cornerWidth: min(radius, hole.width / 2), cornerHeight: min(radius, hole.height / 2), transform: nil)
            c.setBlendMode(.clear); c.addPath(path); c.fillPath(); c.setBlendMode(.normal)
            // Nearly clear, so that clicks still land here instead of in the window underneath.
            c.setFillColor(CGColor(gray: 0, alpha: 0.005)); c.addPath(path); c.fillPath()
            c.setStrokeColor(markWhite.cgColor); c.setLineWidth(kind == "area" ? 1 : 3); c.addPath(path); c.strokePath()
            if kind == "area" { corners(c, hole) }
            label(kind == "window" ? hover!.name : "\(Int(hole.width)) × \(Int(hole.height))", CGPoint(x: hole.midX, y: kind == "area" ? min(hole.maxY + 24, bounds.maxY - 24) : hole.midY))
        } else {
            label(kind == "area" ? "Drag over the area to record. Hold Shift for 16:9, or press Esc to cancel." : kind == "window" ? "Click the window to record, or press Esc to cancel." : "Click the display to record.", CGPoint(x: bounds.midX, y: bounds.midY))
        }
    }

    /// Heavier corners, like a viewfinder's.
    private func corners(_ c: CGContext, _ r: CGRect) {
        let n = min(22, min(r.width, r.height) / 3)
        for (x, y, dx, dy) in [(r.minX, r.minY, n, n), (r.maxX, r.minY, -n, n), (r.minX, r.maxY, n, -n), (r.maxX, r.maxY, -n, -n)] {
            c.move(to: CGPoint(x: x + dx, y: y)); c.addLine(to: CGPoint(x: x, y: y)); c.addLine(to: CGPoint(x: x, y: y + dy))
        }
        c.setLineWidth(4); c.setLineCap(.round); c.setLineJoin(.round); c.strokePath()
    }

    private func label(_ s: String, _ at: CGPoint) {
        let t = NSAttributedString(string: s, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white])
        let z = t.size(), b = CGRect(x: at.x - z.width / 2 - 16, y: at.y - z.height / 2 - 9, width: z.width + 32, height: z.height + 18)
        let pill = NSBezierPath(roundedRect: b, xRadius: b.height / 2, yRadius: b.height / 2)
        NSColor(white: 0.06, alpha: 0.92).setFill(); pill.fill()
        NSColor(white: 1, alpha: 0.18).setStroke(); pill.lineWidth = 1; pill.stroke()
        t.draw(at: CGPoint(x: b.minX + 16, y: b.minY + 9))
    }
}

/// The frame shown around an area while it is being recorded, and the camera's mirror.
final class Marks {
    static let shared = Marks()
    private var border: NSPanel?
    private var mirror: NSPanel?
    private var session: AVCaptureSession?

    private func panel(_ r: CGRect) -> NSPanel {
        let p = NSPanel(contentRect: r, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        return p
    }

    func frame(_ p: Pick?) {
        border?.close(); border = nil
        guard let p, p.kind == "area", let s = NSScreen.screens.first(where: { $0.number == p.display }) else { return }
        let r = CGRect(x: s.frame.minX + p.x, y: s.frame.maxY - p.y - p.h, width: p.w, height: p.h).insetBy(dx: -4, dy: -4)
        let w = panel(r)
        w.ignoresMouseEvents = true
        let v = NSView(frame: CGRect(origin: .zero, size: r.size))
        v.wantsLayer = true
        v.layer?.borderColor = markWhite.cgColor; v.layer?.borderWidth = 2; v.layer?.cornerRadius = 5
        w.contentView = v
        w.orderFrontRegardless()
        border = w
    }

    /// Shows the camera in a circle you can drag about. It isn't in the recording: the camera is saved by itself.
    func camera(_ id: String) {
        mirror?.close(); mirror = nil
        session?.stopRunning(); session = nil
        guard !id.isEmpty, AVCaptureDevice.authorizationStatus(for: .video) == .authorized, let d = AVCaptureDevice(uniqueID: id), let i = try? AVCaptureDeviceInput(device: d), let s = NSScreen.main else { return }
        let c = AVCaptureSession()
        guard c.canAddInput(i) else { return }
        c.addInput(i)
        let size: CGFloat = 168
        let w = panel(CGRect(x: s.visibleFrame.maxX - size - 28, y: s.visibleFrame.minY + 28, width: size, height: size))
        w.isMovableByWindowBackground = true
        w.hasShadow = true
        let v = NSView(frame: CGRect(x: 0, y: 0, width: size, height: size))
        v.wantsLayer = true
        let l = AVCaptureVideoPreviewLayer(session: c)
        l.videoGravity = .resizeAspectFill
        l.frame = v.bounds; l.cornerRadius = size / 2; l.masksToBounds = true
        if let k = l.connection, k.isVideoMirroringSupported { k.automaticallyAdjustsVideoMirroring = false; k.isVideoMirrored = true }
        v.layer = CALayer(); v.layer?.addSublayer(l)
        w.contentView = v
        w.orderFrontRegardless()
        mirror = w
        session = c
        DispatchQueue.global(qos: .userInitiated).async { nonisolated(unsafe) let c = c; c.startRunning() }
    }
}
