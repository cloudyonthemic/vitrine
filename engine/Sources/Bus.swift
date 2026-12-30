// The one-way channel from macOS to Blood. Engine code posts events from any thread. Blood is woken
// through a pipe it watches with `Shell.fd`, and drains the queue on the UI thread.
import Foundation

/// Mirrors the `EV_` constants in `app/bridge.blood`.
enum Ev: Int32 {
    case picked = 1, pickCancelled = 2
    case started = 10, stopped = 11, recordFailed = 12, elapsed = 13, saving = 14
    case opened = 20, openFailed = 21, frame = 22, playing = 23, ended = 24, still = 25, film = 26
    case exportProgress = 30, exportDone = 31, exportFailed = 32
    case words = 40, wordsFailed = 41, voiceReady = 42, voiceFailed = 43
    case chosen = 50, hotkey = 51, menuOpen = 52, menuNew = 53, menuStop = 54, menuQuit = 55, openFile = 56, menuUpdate = 57
    case sources = 60, library = 61, sample = 62
    case update = 70, updateProgress = 71
}

final class Bus: @unchecked Sendable {
    static let shared = Bus()
    private let lock = NSLock()
    private var queue: [(kind: Int32, a: Int64, text: Data)] = []
    private var fds: [Int32] = [-1, -1]
    /// Text of the last event or query, copied out by `vt_text`. UI thread only.
    var text = Data()
    /// The command line listens here instead of through the pipe.
    var listener: ((Ev, Int64, String) -> Void)?

    func open() -> Int32 {
        if fds[0] < 0 {
            guard pipe(&fds) == 0 else { return -1 }
            for fd in fds {
                _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
                _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            }
        }
        return fds[0]
    }

    func post(_ kind: Ev, _ a: Int64 = 0, _ text: String = "") {
        if let listener { listener(kind, a, text); return }
        lock.lock()
        // Only the newest frame and progress matter, so they never pile up.
        let lone = kind == .frame || kind == .exportProgress || kind == .elapsed || kind == .updateProgress || kind == .film
        if lone, let i = queue.lastIndex(where: { $0.kind == kind.rawValue }) { queue[i] = (kind.rawValue, a, Data(text.utf8)) }
        else { queue.append((kind.rawValue, a, Data(text.utf8))) }
        lock.unlock()
        var byte: UInt8 = 1
        _ = write(fds[1], &byte, 1)
    }

    func next() -> (kind: Int32, a: Int64, text: Data)? {
        lock.lock()
        defer { lock.unlock() }
        return queue.isEmpty ? nil : queue.removeFirst()
    }

    func drainPipe() {
        var buf = [UInt8](repeating: 0, count: 256)
        while read(fds[0], &buf, buf.count) > 0 {}
    }
}

func json<T: Encodable>(_ v: T) -> String { (try? JSONEncoder().encode(v)).map { String(decoding: $0, as: UTF8.self) } ?? "null" }
