import Darwin
import Foundation

/// Serializes app startup and bundle replacement for the current user.
final class ApplicationInstanceLock {
    struct AlreadyRunning: LocalizedError {
        var errorDescription: String? { "Wakecup is already running." }
    }

    static var runtimeDirectory: String {
        let count = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        var buffer = [CChar](repeating: 0, count: count)
        let temporary = count > 0 && confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, count) == count
            ? String(cString: buffer) : NSTemporaryDirectory()
        return URL(fileURLWithPath: temporary).appendingPathComponent("wakecup").path
    }

    private let descriptor: Int32

    init(directory: String = runtimeDirectory) throws {
        guard mkdir(directory, 0o700) == 0 || errno == EEXIST else {
            throw WakecupError(message: "Cannot create the Wakecup runtime directory.")
        }
        var info = stat()
        guard lstat(directory, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o777 == 0o700 else {
            throw WakecupError(message: "Invalid Wakecup runtime directory permissions.")
        }
        // Keep the path used by already installed versions during an upgrade.
        let path = (directory as NSString).appendingPathComponent("control.lock")
        let fd = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw WakecupError(message: "Cannot open the Wakecup instance lock.") }
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG else {
            close(fd)
            throw WakecupError(message: "Invalid Wakecup instance lock.")
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let alreadyRunning = errno == EWOULDBLOCK
            close(fd)
            if alreadyRunning { throw AlreadyRunning() }
            throw WakecupError(message: "Cannot acquire the Wakecup instance lock.")
        }
        descriptor = fd
    }

    deinit { close(descriptor) }
}
