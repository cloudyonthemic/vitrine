// Updates, by Sparkle. This is a library of its own, `libVitrineUpdater.dylib`, which the engine loads
// when it's in the app. Tests and the command line do without it.
import AppKit
import Sparkle

/// What is happening. Mirrors the `UP_` constants in `app/bridge.blood`.
enum State: Int32 {
    case none = 0, checking = 1, found = 2, current = 3, loading = 4, checked = 5, ready = 6, installing = 7, failed = 8
}

public typealias Tell = @convention(c) (Int32, Int64, UnsafePointer<CChar>) -> Void

@MainActor final class Updates: NSObject, SPUUserDriver, SPUUpdaterDelegate {
    static let shared = Updates()
    var tell: Tell?
    var updater: SPUUpdater?
    private var choose: ((SPUUserUpdateChoice) -> Void)?
    private var cancel: (() -> Void)?
    private var expected: UInt64 = 0, received: UInt64 = 0

    private func say(_ s: State, _ n: Int64 = 0, _ text: String = "") { text.withCString { tell?(s.rawValue, n, $0) } }

    func start() -> Bool {
        let u = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
        do { try u.start() } catch { NSLog("Vitrine can't update itself: %@", error.localizedDescription); return false }
        updater = u
        return true
    }

    /// 0 look for a new version, 1 go on with the update, 2 not now, 3 skip this version, 4 stop the download.
    func act(_ what: Int32) {
        switch what {
        case 0: if updater?.canCheckForUpdates == true { updater?.checkForUpdates() }
        case 1: answer(.install)
        case 2: answer(.dismiss)
        case 3: answer(.skip)
        default: let c = cancel; cancel = nil; c?()
        }
    }
    private func answer(_ c: SPUUserUpdateChoice) { let f = choose; choose = nil; f?(c) }

    // MARK: What Sparkle says

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }
    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) { cancel = cancellation; say(.checking) }

    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        struct News: Encodable { var version: String; var notes: String; var size: UInt64 }
        cancel = nil
        let d = (try? JSONEncoder().encode(News(version: item.displayVersionString, notes: item.itemDescription ?? "", size: item.contentLength))) ?? Data()
        say(.found, state.userInitiated ? 1 : 0, String(decoding: d, as: UTF8.self))
        // The daily check only says that there is one. Asking for it looks again, so it's never out of date.
        if state.userInitiated { choose = reply } else { reply(.dismiss) }
    }
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        let e = error as NSError
        // It can also mean that the newest version needs a newer macOS, which Sparkle puts well.
        let why = (e.userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber).flatMap { SPUNoUpdateFoundReason(rawValue: OSStatus($0.int32Value)) }
        switch why {
        case .systemIsTooOld, .systemIsTooNew, .hardwareDoesNotSupportARM64: say(.failed, 0, e.localizedRecoverySuggestion ?? e.localizedDescription)
        default: say(.current)
        }
        acknowledgement()
    }
    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        let e = error as NSError
        NSLog("Vitrine couldn't update: %@", String(describing: e))
        say(.failed, 0, e.localizedDescription)
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) { cancel = cancellation; expected = 0; received = 0; say(.loading) }
    func showDownloadDidReceiveExpectedContentLength(_ n: UInt64) { expected = n; received = 0 }
    func showDownloadDidReceiveData(ofLength n: UInt64) {
        received += n
        if expected > 0 { say(.loading, Int64(min(received * 1000 / expected, 1000))) }
    }
    func showDownloadDidStartExtractingUpdate() { cancel = nil; say(.checked) }
    func showExtractionReceivedProgress(_ progress: Double) {}
    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) { choose = reply; say(.ready) }
    func showInstallingUpdate(withApplicationTerminated terminated: Bool, retryTerminatingApplication: @escaping () -> Void) { say(.installing) }
    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func showUpdateInFocus() {}
    func dismissUpdateInstallation() { choose = nil; cancel = nil; say(.none) }
}

/// Starts looking for updates, and says how it goes through `tell`, on the main thread. Returns 0 when it can't.
@_cdecl("vtu_start") public func vtu_start(_ tell: @escaping Tell) -> Int32 {
    MainActor.assumeIsolated { Updates.shared.tell = tell; return Updates.shared.start() ? 1 : 0 }
}
@_cdecl("vtu_act") public func vtu_act(_ what: Int32) { MainActor.assumeIsolated { Updates.shared.act(what) } }
/// Whether it looks by itself once a day. 1 and 0 change it, and -1 only asks.
@_cdecl("vtu_daily") public func vtu_daily(_ on: Int32) -> Int32 {
    MainActor.assumeIsolated {
        guard let u = Updates.shared.updater else { return 0 }
        if on >= 0 { u.automaticallyChecksForUpdates = on != 0 }
        return u.automaticallyChecksForUpdates ? 1 : 0
    }
}
