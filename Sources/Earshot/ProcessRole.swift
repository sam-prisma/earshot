import AppKit
import Darwin

/// LaunchServices can promote an accessory app to regular. Only the process
/// holding the corresponding kernel lock owns a role, regardless of Dock state.
final class ProcessRole {
    enum Kind: String { case recorder, reminder }
    static let recorder = ProcessRole(.recorder, in: Log.dir)
    static let reminder = ProcessRole(.reminder, in: Log.dir)

    // One descriptor per file for the lifetime of this process. Closing *any*
    // descriptor for the same file releases that process's POSIX record locks.
    private let fd: Int32

    init(_ kind: Kind, in directory: URL) {
        let file = directory.appendingPathComponent(".\(kind.rawValue).lock")
        fd = open(file.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    }

    deinit { if fd >= 0 { close(fd) } }

    private func request() -> flock {
        var lock = flock()
        lock.l_type = Int16(F_WRLCK)
        lock.l_whence = Int16(SEEK_SET)
        return lock
    }

    /// Wait briefly for a previous copy to finish shutting down during handoff.
    func claim(wait: TimeInterval = 0) throws -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + wait
        var lock = request()
        while fcntl(fd, F_SETLK, &lock) != 0 {
            if errno == EINTR { continue }
            guard errno == EAGAIN || errno == EACCES else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return true
    }

    /// F_GETLK reports only conflicting locks held by other processes. No PID
    /// is written to disk and the kernel drops the lock even on a crash.
    var otherPID: pid_t? {
        var lock = request()
        guard fcntl(fd, F_GETLK, &lock) == 0, lock.l_type == F_WRLCK else { return nil }
        return lock.l_pid
    }

    var otherApplication: NSRunningApplication? {
        guard let pid = otherPID, let app = NSRunningApplication(processIdentifier: pid),
              app.bundleIdentifier == Bundle.main.bundleIdentifier, otherPID == pid, !app.isTerminated else { return nil }
        return app
    }
}
