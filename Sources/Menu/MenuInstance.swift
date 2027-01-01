import Darwin
import Foundation

/// LaunchServices normally reopens the existing agent. A direct executable
/// launch, a simultaneous login and open, or another signed copy must not
/// attach a second event tap or drive the same hardware twice.
final class MenuInstance {
    enum Failure: Error { case busy, unavailable }
    private let descriptor: Int32

    init(in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let url = directory.appendingPathComponent("Menu.lock")
        let fd = Darwin.open(url.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.unavailable }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(),
              (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1 else {
            Darwin.close(fd)
            throw Failure.unavailable
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            Darwin.close(fd)
            throw code == EWOULDBLOCK ? Failure.busy : Failure.unavailable
        }
        descriptor = fd
    }

    // Keep the inode in place so two instances can never lock different
    // files during a restart. Closing or a crash releases the kernel lock.
    deinit { Darwin.close(descriptor) }
}
