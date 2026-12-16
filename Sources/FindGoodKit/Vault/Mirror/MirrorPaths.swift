import Foundation
import Darwin

/// Paths on a mirror drive that a record or a journal names. Every one is checked here before anything is read, written,
/// moved or trashed there (docs/VAULT.md, "Mirror sync"): a path that would leave the mirror, or reach it through a
/// link, is refused.
enum MirrorPaths {
    /// A clip id that can name a catalogue file (`fg1-…`): letters, digits, `-`, `_` and `.`, never `..`, a leading dot or
    /// a `/`. The base takes ids from mirrors' journals; a mirror takes them from the base's feed.
    static func isClipId(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 128, !id.hasPrefix("."), !id.contains("..") else { return false }
        return id.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0)) }
    }

    /// A media path from a mirror's root: inside it (`VaultPath.isSafe`), with no empty, `.` or hidden part, so never into
    /// `.findgood`, a `.partial` or the drive's own folders. FindGood's scan skips hidden files, so footage never has one.
    static func isMediaPath(_ path: String) -> Bool {
        guard VaultPath.isSafe(path), path.utf8.count <= 1024 else { return false }
        return !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0.hasPrefix(".") }
    }

    /// `relative` under the mirror's `root`, for reading, writing or trashing. It must be a media path (`isMediaPath`), and
    /// every part of it already on disk a real folder (the last one: a real file), never a link: a link could lead to
    /// another drive, the master's included. The URL is under the root's real path, so what was checked is what is used.
    /// Parts not there yet are fine (a copy makes them).
    static func file(_ relative: String, under root: URL) throws -> URL {
        guard isMediaPath(relative) else {
            throw FindGoodError.invalid("FindGood won't use the path \"\(relative)\" on the mirror: it isn't a footage path inside the mirror's folder.")
        }
        guard let resolved = realpath(root.path, nil) else {
            throw FindGoodError.invalid("The mirror's folder \(root.path) isn't there. Is the drive connected?")
        }
        let base = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        free(resolved)
        let parts = relative.split(separator: "/").map(String.init)
        var current = base
        for (index, part) in parts.enumerated() {
            current = current.appendingPathComponent(part)
            var info = stat()
            guard lstat(current.path, &info) == 0 else {
                guard errno == ENOENT else {
                    throw FindGoodError.invalid("FindGood couldn't check \(current.path): \(String(cString: strerror(errno))).")
                }
                break
            }
            let type = info.st_mode & S_IFMT
            if type == S_IFLNK {
                throw FindGoodError.invalid("FindGood won't use \(relative) on the mirror: \(current.path) is a link, and a link is never a copy.")
            }
            if index < parts.count - 1, type != S_IFDIR {
                throw FindGoodError.invalid("FindGood won't use \(relative) on the mirror: \(current.path) isn't a folder.")
            }
        }
        // Belt and braces (no part is `..` or `.`, so this is the root's real path and the parts): compared as written,
        // since `standardizedFileURL` turns `/private/var/…` back into `/var/…`.
        let url = base.appendingPathComponent(relative)
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        guard url.path.hasPrefix(prefix) else {
            throw FindGoodError.invalid("FindGood won't use the path \"\(relative)\": it leads outside the mirror's folder.")
        }
        return url
    }

    /// Whether `url` is a plain file right now (not a link, a folder or a device).
    static func isRegularFile(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    /// Whether anything (a link included) is at `url`.
    static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }
}

/// An exclusive `flock` on a small lock file, so the app and the CLI (or two of anything) take turns changing a mirror's
/// journal or state: each re-reads what is on disk inside the lock, never a copy from before it.
enum MirrorFileLock {
    static func withLock<T>(_ lockURL: URL, _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: lockURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = Darwin.open(lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o644)
        guard fd >= 0 else {
            throw FindGoodError.invalid("FindGood couldn't open the lock \(lockURL.path): \(String(cString: strerror(errno))).")
        }
        defer { Darwin.close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw FindGoodError.invalid("FindGood couldn't lock \(lockURL.path).") }
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
}
