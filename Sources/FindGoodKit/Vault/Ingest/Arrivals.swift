import Foundation
import Darwin

/// Videos the base filed from trip uploads, waiting for FindGood's free pass (`findgood vault-index-arrivals`, or the
/// app on the base): `to-index.json` in the home base's state folder. Each keeps what its arrival receipt proved (the
/// SHA-256 read back in full on the master), so the clip the pass makes gets its verified master copy and its hash.
public final class ArrivalIndexList: @unchecked Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public var libraryId: String
        /// The master root the path starts from (the RAID's RawFootage).
        public var root: String
        /// From the master root.
        public var path: String
        public var batchId: String
        public var sha256: String
        public var bytes: Int64
        /// When the base read it back and it matched.
        public var verified: Date
        /// The master's `VaultLocation.id`.
        public var locationId: String
        public var added: Date
    }

    struct File: Codable, Equatable {
        var schema = "findgood.to-index.v1"
        var items: [Item] = []
    }

    public let url: URL
    private let lock = NSLock()

    /// `to-index.json` in `stateFolder` (the home base's, `VaultServer.defaultStateFolder`, unless told otherwise).
    public init(stateFolder: URL = VaultServer.defaultStateFolder) {
        url = stateFolder.appendingPathComponent("to-index.json")
    }

    /// Every waiting video, oldest first; only `libraryId`'s when given.
    public func items(libraryId: String? = nil) -> [Item] {
        lock.withLock { read().items.filter { libraryId == nil || $0.libraryId == libraryId } }
    }

    /// Adds videos (one already waiting at the same place is replaced).
    public func add(_ new: [Item]) throws {
        guard !new.isEmpty else { return }
        try change { file in
            for item in new {
                file.items.removeAll { $0.libraryId == item.libraryId && $0.root == item.root && $0.path == item.path }
                file.items.append(item)
            }
        }
    }

    /// Takes these off the list (the pass ran over them).
    public func remove(_ done: [Item]) throws {
        guard !done.isEmpty else { return }
        try change { file in
            file.items.removeAll { item in done.contains { $0.libraryId == item.libraryId && $0.root == item.root && $0.path == item.path } }
        }
    }

    private func read() -> File {
        (try? Data(contentsOf: url)).flatMap { try? FileIO.decoder.decode(File.self, from: $0) } ?? File()
    }

    /// Read, change and write under a lock on the state folder, so the base adding and the command line taking off
    /// never lose each other's items.
    private func change(_ body: (inout File) -> Void) throws {
        try lock.withLock {
            let folder = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let fd = Darwin.open(folder.path, O_RDONLY | O_CLOEXEC)
            guard fd >= 0 else { throw FindGoodError.unreadable(folder.path) }
            defer { Darwin.close(fd) }
            while flock(fd, LOCK_EX) != 0 { guard errno == EINTR else { throw FindGoodError.invalid("FindGood couldn't lock \(folder.path).") } }
            defer { flock(fd, LOCK_UN) }
            if FileManager.default.fileExists(atPath: url.path), (try? Data(contentsOf: url)).flatMap({ try? FileIO.decoder.decode(File.self, from: $0) }) == nil {
                throw FindGoodError.invalid("\(url.path) can't be read, so it was left alone.")
            }
            var file = read()
            body(&file)
            try FileIO.writeAtomically(try FileIO.encoder.encode(file), to: url)
        }
    }
}

/// What the base does once a trip batch is filed and its receipt written (`IngestReceiver.onFiled`):
///
/// 1. A clip the library already has (found by the filed file's `fg1-` fingerprint: one a mirror added on the road, or
///    the same footage again) gets its verified master copy and, the first time, its SHA-256 from the receipt (read back
///    in full on the master). A clip that arrived on a mirror first stops being the only copy. A 360 recording's other
///    files give their hashes to its bundle.
/// 2. Every other filed video goes on the to-index list for the free pass.
///
/// It writes only the base's own catalogue and state, never a file on the master.
public struct ArrivalFiling: Sendable {
    public let library: Library
    public let libraryId: String
    public let masterRoot: URL
    public let masterLocationId: String
    public let applier: JournalApplier?
    public let toIndex: ArrivalIndexList

    public init(library: Library, libraryId: String, masterRoot: URL, masterLocationId: String, applier: JournalApplier?, toIndex: ArrivalIndexList) {
        self.library = library; self.libraryId = libraryId; self.masterRoot = masterRoot.standardizedFileURL
        self.masterLocationId = masterLocationId; self.applier = applier; self.toIndex = toIndex
    }

    /// What it did, for a log.
    public struct Outcome: Equatable, Sendable {
        public var arrived: [String] = []
        public var waiting: [String] = []
        public var problems: [String] = []
    }

    @discardableResult
    public func handle(_ filed: IngestReceiver.Filed) -> Outcome {
        var outcome = Outcome()
        let receipt = filed.receipt
        let byPath = Dictionary(receipt.files.map { ($0.filedPath, $0) }, uniquingKeysWith: { a, _ in a })
        var waiting: [ArrivalIndexList.Item] = []
        for path in filed.videos {
            guard let file = byPath[path], let url = try? VaultPath.file(path, under: masterRoot) else { continue }
            guard let id = try? Fingerprint.id(of: url, byteSize: file.bytes), let existing = (try? library.record(id)) ?? nil else {
                waiting.append(ArrivalIndexList.Item(libraryId: libraryId, root: masterRoot.path, path: path, batchId: receipt.batchId, sha256: file.sha256,
                                                     bytes: file.bytes, verified: receipt.verifiedAt, locationId: masterLocationId, added: Date()))
                continue
            }
            do {
                try Self.markArrived(existing, file: file, verified: receipt.verifiedAt, masterRoot: masterRoot, locationId: masterLocationId,
                                     library: library, applier: applier, receipt: receipt)
                outcome.arrived.append(id)
            } catch {
                outcome.problems.append("\(path): \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
            }
        }
        do {
            try toIndex.add(waiting)
            outcome.waiting = waiting.map(\.path)
        } catch {
            outcome.problems.append("The to-index list couldn't be saved: \(error.localizedDescription)")
        }
        return outcome
    }

    /// The record gets its verified master copy (and its hash, when it has none yet and the sizes agree). Through the
    /// journal applier when there is one, so a clip that arrived on a mirror first stops being the only copy.
    static func markArrived(_ record: ClipRecord, file: ArrivalReceipt.File, verified: Date, masterRoot: URL, locationId: String,
                            library: Library, applier: JournalApplier?, receipt: ArrivalReceipt) throws {
        let onMaster = record.source.root.hasPrefix("/") && URL(fileURLWithPath: record.source.root).standardizedFileURL == masterRoot
            && record.source.relativePath == file.filedPath
        let fromMirrorOnly = !record.source.root.hasPrefix("/")
        let sizeAgrees = record.source.byteSize <= 0 || record.source.byteSize == file.bytes || fromMirrorOnly
        let hashAgrees = record.sha256 == nil || record.sha256 == file.sha256
        let entry = ClipLocation(at: locationId, path: onMaster || fromMirrorOnly && file.filedPath == record.source.relativePath ? nil : file.filedPath,
                                 role: .original, sha256: file.sha256, bytes: file.bytes, verified: sizeAgrees && hashAgrees ? verified : nil)
        if let applier, entry.verified != nil {
            try applier.markArrived(clipId: record.id, masterLocation: entry, masterRoot: masterRoot)
        } else {
            var updated = record
            updated.setLocation(entry)
            if updated.sha256 == nil, entry.verified != nil { updated.sha256 = file.sha256 }
            // Only this copy and hash are laid over the record as it is now (a classification or a use saved meanwhile stays).
            try library.save(updated, changedFrom: record)
        }
        // A 360 recording's other files: their hashes, from the same receipt, on its bundle. Each member is found by the
        // name it was *sent* under, beside the primary as sent (a member filed as "… 2.insv" because the name was taken
        // is still this recording's; the file that kept the plain name is another's).
        guard var latest = (try? library.record(record.id)) ?? nil, var capture = latest.capture360 else { return }
        let read = latest
        let folder = (file.sentPath as NSString).deletingLastPathComponent
        var changed = false
        for index in capture.bundle.members.indices where capture.bundle.members[index].sha256 == nil {
            let name = (capture.bundle.members[index].relativePath as NSString).lastPathComponent
            let path = folder.isEmpty ? name : folder + "/" + name
            if let member = receipt.files.first(where: { $0.sentPath == path }), member.bytes == capture.bundle.members[index].bytes {
                capture.bundle.members[index].sha256 = member.sha256
                changed = true
            }
        }
        if changed {
            latest.facts?.capture360 = capture
            try library.save(latest, changedFrom: read)
        }
    }
}

/// The free pass over videos that arrived from a trip (`findgood vault-index-arrivals`): FindGood's local work only
/// (camera, place, sun, speech, picture changes, sheets; no AI), on just those files, then each clip made gets the
/// verified master copy its receipt proved. Those done come off the list.
public enum ArrivalIndexing {
    public struct Done: Equatable, Sendable {
        public var files: Int
        public var clips: Int
        public var located: Int
    }

    /// Runs the pass for `library`'s waiting videos. `options` are `Pipeline`'s (made local only here).
    public static func run(library: Library, list: ArrivalIndexList, options: Pipeline.Options = Pipeline.Options(),
                           events: @escaping @Sendable (Pipeline.Event) -> Void = { _ in }) async throws -> Done {
        guard let libraryId = library.info()?.id else {
            throw FindGoodError.invalid("\(library.root.path) isn't in the vault yet (it has no id): run findgood vault-init first.")
        }
        let items = list.items(libraryId: libraryId)
        guard !items.isEmpty else { return Done(files: 0, clips: 0, located: 0) }
        var options = options
        options.localOnly = true
        var clips = 0, located = 0
        for (root, group) in Dictionary(grouping: items, by: \.root) {
            let paths = Set(group.map(\.path))
            let folders = Set(group.map { ($0.path as NSString).deletingLastPathComponent }).sorted()
            let counter = Counter()
            try await Pipeline(library: library, options: options).run(source: URL(fileURLWithPath: root, isDirectory: true), within: folders,
                                                                       filter: { file in
                paths.contains(file.source.relativePath)
            }) { event in
                if case .finished = event { counter.add() }
                events(event)
            }
            clips += counter.value
            // Each clip made from these files gets the master copy and hash its receipt proved.
            let rootURL = URL(fileURLWithPath: root, isDirectory: true).standardizedFileURL
            let byPath = Dictionary(group.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            for record in library.loadRecords() where URL(fileURLWithPath: record.source.root).standardizedFileURL == rootURL {
                guard let item = byPath[record.source.relativePath], record.location(at: item.locationId)?.verified == nil else { continue }
                let receipt = ArrivalReceipt(batchId: item.batchId, libraryId: libraryId, locationId: item.locationId, fromDevice: "",
                                             files: group.map { .init(sentPath: $0.path, filedPath: $0.path, bytes: $0.bytes, sha256: $0.sha256) },
                                             verifiedAt: item.verified)
                guard let full = (try? library.record(record.id)) ?? nil else { continue }
                try ArrivalFiling.markArrived(full, file: .init(sentPath: item.path, filedPath: item.path, bytes: item.bytes, sha256: item.sha256),
                                              verified: item.verified, masterRoot: rootURL, locationId: item.locationId, library: library,
                                              applier: nil, receipt: receipt)
                located += 1
            }
        }
        try list.remove(items)
        return Done(files: items.count, clips: clips, located: located)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func add() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }
}
