import Darwin
import Foundation

/// Canonical app-owned storage. The service installer owns secrets and runtime
/// state; UI consumers use these paths to locate/reveal them without copying.
enum PortsKillerStorage {
    static var appDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PortsKiller", isDirectory: true)
    }
    static var bridgeDirectory: URL {
        appDirectory.appendingPathComponent("gemini-mac-mcp", isDirectory: true)
    }
    static var macMCPStateDirectory: URL {
        appDirectory.appendingPathComponent("MacMCPState", isDirectory: true)
    }
    static var configurationDirectory: URL {
        appDirectory.appendingPathComponent("Configuration", isDirectory: true)
    }
    static var legacyMacMCPStateDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini-remote", isDirectory: true)
    }

    static func pathExists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 || errno != ENOENT
    }

    private static func hasNoSymlink(_ url: URL) -> Bool {
        url.isFileURL && url.standardizedFileURL.path == url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    static func isPrivateDirectory(_ url: URL) -> Bool {
        guard hasNoSymlink(url) else { return false }
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        return fstat(fd, &info) == 0 && info.st_uid == getuid()
            && info.st_mode & 0o777 == 0o700
    }

    /// Create a missing private leaf; never chmod or replace an existing owner.
    static func ensurePrivateDirectory(_ url: URL) -> Bool {
        if pathExists(url) { return isPrivateDirectory(url) }
        guard hasNoSymlink(url.deletingLastPathComponent()) else { return false }
        do {
            try FileManager.default.createDirectory(
                at: url, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch { return false }
        return isPrivateDirectory(url)
    }

    /// Bounded read of an owner-only regular file with no links. A LaunchAgent
    /// plist may have a non-private parent directory; bridge state and app
    /// configuration explicitly require a private parent.
    static func readPrivateFile(_ url: URL, maxBytes: Int, tail: Bool = false,
                                requirePrivateParent: Bool = false) -> Data? {
        guard maxBytes > 0, hasNoSymlink(url.deletingLastPathComponent()) else { return nil }
        let parent = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parent >= 0 else { return nil }
        defer { close(parent) }
        if requirePrivateParent {
            var directory = stat()
            guard fstat(parent, &directory) == 0, directory.st_uid == getuid(),
                  directory.st_mode & 0o777 == 0o700 else { return nil }
        }
        let fd = openat(parent, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0, info.st_nlink == 1, info.st_size >= 0 else { return nil }
        guard tail || info.st_size <= maxBytes else { return nil }
        if tail && info.st_size > maxBytes {
            guard lseek(fd, info.st_size - off_t(maxBytes), SEEK_SET) >= 0 else { return nil }
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < maxBytes {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, min($0.count, maxBytes - data.count)) }
            if count == 0 { break }
            if count < 0 { if errno == EINTR { continue }; return nil }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }

    /// Same-directory atomic replacement in a verified private 0700 parent and
    /// exact mode600 file. No backup copies, symlinks, or world-readable files.
    static func atomicPrivateWrite(_ data: Data, to url: URL) -> Bool {
        guard hasNoSymlink(url.deletingLastPathComponent()) else { return false }
        let parent = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parent >= 0 else { return false }
        defer { close(parent) }
        var directory = stat()
        guard fstat(parent, &directory) == 0, directory.st_uid == getuid(),
              directory.st_mode & 0o777 == 0o700 else { return false }
        var old = stat()
        let oldStatus = fstatat(parent, url.lastPathComponent, &old, AT_SYMLINK_NOFOLLOW)
        if oldStatus == 0 {
            guard old.st_mode & S_IFMT == S_IFREG, old.st_uid == getuid(),
                  old.st_mode & 0o077 == 0, old.st_nlink == 1 else { return false }
        } else if errno != ENOENT { return false }
        let temporary = ".private-settings-\(UUID().uuidString).tmp"
        let fd = openat(parent, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { return false }
        defer { close(fd); unlinkat(parent, temporary, 0) }
        guard fchmod(fd, S_IRUSR | S_IWUSR) == 0 else { return false }
        let written = data.withUnsafeBytes { bytes -> Bool in
            if bytes.isEmpty { return fsync(fd) == 0 }
            guard let base = bytes.baseAddress else { return false }
            var offset = 0
            while offset < bytes.count {
                let n = write(fd, base.advanced(by: offset), bytes.count - offset)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return false }
                offset += n
            }
            return fsync(fd) == 0
        }
        guard written, renameat(parent, temporary, parent, url.lastPathComponent) == 0 else { return false }
        _ = fsync(parent)
        return true
    }
}
