// Updates: loads the updater that comes with the app, and passes messages between it and Blood.
import AppKit

final class Updating: NSObject, NSMenuItemValidation {
    static let shared = Updating()
    private typealias Tell = @convention(c) (Int32, Int64, UnsafePointer<CChar>) -> Void
    private var act: (@convention(c) (Int32) -> Void)?
    private var daily: (@convention(c) (Int32) -> Int32)?
    static let page = URL(string: "https://github.com/cloudyonthemic/vitrine/releases/latest")!

    /// Main thread only. An app without the updater, or one that can't start it, still does everything else.
    func start() {
        guard act == nil, let dir = Bundle.main.privateFrameworksPath, let lib = dlopen(dir + "/libVitrineUpdater.dylib", RTLD_NOW | RTLD_LOCAL),
              let s = dlsym(lib, "vtu_start"), let a = dlsym(lib, "vtu_act"), let d = dlsym(lib, "vtu_daily") else {
            if let why = dlerror() { NSLog("Vitrine has no updater: %@", String(cString: why)) }
            return
        }
        let begin = unsafeBitCast(s, to: (@convention(c) (Tell) -> Int32).self)
        guard begin({ state, n, text in Bus.shared.post(state == 4 ? .updateProgress : .update, state == 4 ? n : Int64(state) | n << 8, String(cString: text)) }) != 0 else { return }
        act = unsafeBitCast(a, to: (@convention(c) (Int32) -> Void).self)
        daily = unsafeBitCast(d, to: (@convention(c) (Int32) -> Int32).self)
    }
    func items() -> [NSMenuItem] {
        guard act != nil else { return [] }
        let look = NSMenuItem(title: "Check for Updates…", action: #selector(onLook), keyEquivalent: "")
        let auto = NSMenuItem(title: "Check for Updates Daily", action: #selector(onDaily), keyEquivalent: "")
        for m in [look, auto] { m.target = self }
        return [look, auto]
    }
    func validateMenuItem(_ m: NSMenuItem) -> Bool {
        if m.action == #selector(onDaily) { m.state = daily?(-1) == 1 ? .on : .off; return true }
        return Engine.shared.recorder == nil
    }
    func act(_ what: Int32) {
        if what == 5 { NSWorkspace.shared.open(Self.page); return }
        act?(what)
    }
    @objc private func onLook() { Bus.shared.post(.menuUpdate) }
    @objc private func onDaily() { _ = daily?(daily?(-1) == 1 ? 0 : 1) }
}

/// 0 look for a new version, 1 go on with the update, 2 not now, 3 skip this version, 4 stop the download,
/// 5 open the page to download it by hand.
@_cdecl("vt_update") public func vt_update(_ what: Int32) {
    // After this call returns, because the updater may answer at once.
    DispatchQueue.main.async { Updating.shared.act(what) }
}
@_cdecl("vt_version") public func vt_version() -> UInt64 { answer(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") }
