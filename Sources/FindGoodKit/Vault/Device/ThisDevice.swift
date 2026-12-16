import Foundation
import Darwin

// This Mac's device id (docs/VAULT.md, "Identity": `deviceId` in FindGood's Application Support, one per Mac).
// Upload batches, a mirror's journal (`.findgood/journal/<deviceId>.jsonl`) and pairing all name the Mac by it, so it
// is made once and never changes.

extension VaultDevice {
    /// `~/Library/Application Support/FindGood/device.json`.
    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FindGood", isDirectory: true).appendingPathComponent("device.json")
    }

    /// The Mac's name as people see it ("Simon's MacBook Air").
    public static var macName: String { Host.current().localizedName?.vaultNonEmpty ?? "This Mac" }

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [String: VaultDevice] = [:]

    /// This Mac: read from `device.json`, or made once (`VaultID.make("dev")` and the Mac's name) and written
    /// atomically while holding a lock on its folder, so two processes starting together agree on one id.
    /// `isHomeBase` is as the home base settings say now. When the file can't be written (a read-only home folder),
    /// the id made is still kept for the rest of this run.
    public static func current(at url: URL = defaultURL, name: @autoclosure () -> String = macName,
                               isHomeBase: @autoclosure () -> Bool = HomeBaseSettings.load().isOn) -> VaultDevice {
        var device = cacheLock.withLock { () -> VaultDevice in
            if let known = cache[url.path] { return known }
            let made = (try? loadOrMake(at: url, name: name())) ?? VaultDevice(name: name())
            cache[url.path] = made
            return made
        }
        device.isHomeBase = isHomeBase()
        return device
    }

    /// The device in `url`, made and written when there isn't a usable one. Under an exclusive `flock` on the folder,
    /// so a second process waits and reads the first one's file. A file that can't be read is kept beside it
    /// (`device.json.unreadable`), never silently replaced.
    public static func loadOrMake(at url: URL, name: String) throws -> VaultDevice {
        if let found = read(url) { return found }
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = Darwin.open(folder.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw FindGoodError.unreadable(folder.path) }
        defer { Darwin.close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw FindGoodError.invalid("FindGood couldn't lock \(folder.path).") }
        }
        defer { flock(fd, LOCK_UN) }
        // Another process may have made it while this one waited.
        if let found = read(url) { return found }
        if FileManager.default.fileExists(atPath: url.path) {
            let aside = url.appendingPathExtension("unreadable")
            try? FileManager.default.removeItem(at: aside)
            try FileManager.default.moveItem(at: url, to: aside)
        }
        let device = VaultDevice(id: VaultID.make("dev"), name: name)
        try FileIO.writeAtomically(try FileIO.encoder.encode(device), to: url)
        return device
    }

    /// A saved device with a valid `dev_` id, or nil.
    static func read(_ url: URL) -> VaultDevice? {
        guard let data = try? Data(contentsOf: url), let device = try? JSONDecoder().decode(VaultDevice.self, from: data),
              VaultID.isValid(device.id, prefix: "dev") else { return nil }
        return device
    }

    /// Forgets what `current` remembered (tests).
    static func forgetCached() { cacheLock.withLock { cache = [:] } }

    /// Makes `current(at: url)` answer `device` without reading or writing the file (tests, so they never write the
    /// real Application Support).
    static func remember(_ device: VaultDevice, at url: URL = defaultURL) { cacheLock.withLock { cache[url.path] = device } }
}

extension MirrorJournal {
    /// This Mac's journal in `library` (`.findgood/journal/<this Mac's device id>.jsonl`).
    public convenience init(library: Library) {
        self.init(library: library, deviceId: VaultDevice.current().id)
    }
}
