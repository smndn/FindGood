import Foundation

/// `findgood vault-init`: brings a library from before the vault into it (docs/VAULT.md). It
///
/// 1. gives the library its permanent id, and its new name and organisation when asked (the old name is kept in
///    `formerNames`, so CutGood's `broll:<old name>` still resolves; the folder isn't renamed);
/// 2. writes `.findgood/locations.json`: the library folder as a `mirror` drive location, and `--master` (the RAID) as
///    the add-only `master`;
/// 3. adds to each record the locations that hold it: the library's own copy when the file is there, and the master
///    (checked when the master is attached; taken from the record's source folder when it isn't). None of them is
///    verified: a copy counts only once a verify pass has hashed it (`LocationVerifier`).
///
/// `plan` only reads, never through the record cache (it reads each catalog file), so a dry run writes nothing at all.
/// `apply` writes `library.json`, `locations.json` and catalog entries, never a sidecar beside media and never a file on
/// the master. Running it again adds nothing new.
public enum VaultInit {
    public struct Options: Sendable {
        /// The organisation the library belongs to ("Flight Formula").
        public var org: String?
        /// A new name for the library ("Flight Formula B-roll").
        public var name: String?
        /// The master's root folder: where clips' source paths start (`/Volumes/LocalRAID/FlightFormula/RawFootage`).
        public var master: String?
        /// The master drive's volume UUID, when it isn't attached to read it from.
        public var masterUUID: String?
        public init(org: String? = nil, name: String? = nil, master: String? = nil, masterUUID: String? = nil) {
            self.org = org; self.name = name; self.master = master; self.masterUUID = masterUUID
        }
    }

    public struct Plan: Sendable {
        public var info: LibraryInfo
        public var makesId: Bool
        public var newName: String?
        public var newOrg: OrgRef?
        /// The registry as it will be.
        public var registry: LocationRegistry
        public var mirror: VaultLocation
        public var mirrorIsNew: Bool
        public var master: VaultLocation?
        public var masterIsNew: Bool
        public var masterAttached: Bool
        /// By record id, the entries to add.
        public var additions: [String: [ClipLocation]]
        public var recordsRead = 0
        public var unreadable = 0
        public var copies = 0
        public var copiesMissing = 0
        public var masterEntries = 0
        public var masterMissing = 0
        public var notFromMaster = 0
        public var alreadyThere = 0

        /// What it will do, line by line, in plain words.
        public var lines: [String] {
            var out: [String] = []
            let kind = info.kind.title
            out.append("\(kind) library \"\(info.name)\"" + (makesId ? ": gets its permanent id." : " (\(info.id ?? "")): already has its id."))
            if let newName { out.append("Name: \"\(info.name)\" becomes \"\(newName)\". The old name is kept, so CutGood still finds it. The folder isn't renamed.") }
            if let newOrg { out.append("Belongs to: \(newOrg.name).") }
            out.append("Locations (.findgood/locations.json):")
            out.append("  \(mirrorIsNew ? "+" : "=") mirror  \(mirror.name)  \(mirror.root ?? "")" + (mirror.volumeUUID.map { "  (drive \($0))" } ?? ""))
            if let master {
                out.append("  \(masterIsNew ? "+" : "=") master  \(master.name)  \(master.root ?? "")  add-only" + (master.volumeUUID.map { "  (drive \($0))" } ?? "")
                           + (masterAttached ? "" : "  · not attached, so its files aren't checked"))
            }
            out.append("Clips: " + count(recordsRead, "record") + (unreadable > 0 ? ", \(count(unreadable, "record")) can't be read (left alone)" : "") + ".")
            out.append("  " + count(copies, "copy", "copies") + " in this library " + (copies == 1 ? "gets its" : "get their") + " location"
                       + (copiesMissing > 0 ? "; " + count(copiesMissing, "listed copy", "listed copies") + (copiesMissing == 1 ? " isn't" : " aren't") + " in the folder" : "") + ".")
            if master != nil {
                out.append("  " + count(masterEntries, "clip") + (masterEntries == 1 ? " gets" : " get") + " the master's location" + (masterAttached ? "" : " (not checked)")
                           + (masterMissing > 0 ? "; " + count(masterMissing, "clip") + (masterMissing == 1 ? " isn't" : " aren't") + " on the master" : "")
                           + (notFromMaster > 0 ? "; " + count(notFromMaster, "clip") + " came from another folder" : "") + ".")
            }
            if alreadyThere > 0 { out.append("  " + count(alreadyThere, "location") + (alreadyThere == 1 ? " was" : " were") + " already there.") }
            out.append("None is verified yet: a copy counts once it has been read in full and its hash matches.")
            return out
        }
    }

    /// "1 copy", "3 copies".
    static func count(_ n: Int, _ one: String, _ many: String? = nil) -> String { "\(n) " + (n == 1 ? one : many ?? one + "s") }

    public struct Done: Equatable, Sendable {
        public var infoWritten: Bool
        public var locationsWritten: Bool
        public var recordsWritten: Int
        public var recordsSkipped: Int
    }

    /// What `apply` would do. Only reads.
    public static func plan(_ library: Library, options: Options, volumes: VolumeLookup = .system) throws -> Plan {
        let manager = FileManager.default
        guard let info = library.info() else {
            if manager.fileExists(atPath: library.infoURL.path) {
                throw FindGoodError.invalid("\(library.infoURL.path) can't be read by this version of FindGood, so it was left alone.")
            }
            throw FindGoodError.invalid("\(library.root.path) is not a FindGood library. Is the drive connected?")
        }
        var registry = try library.locations()
        let rootPath = library.root.standardizedFileURL.path

        // The library folder: a mirror drive location.
        var mirrorIsNew = false
        var mirror: VaultLocation
        if let existing = registry.locations.first(where: { $0.kind == .volume && samePath($0.root, rootPath) }) {
            mirror = existing
        } else {
            mirror = VaultLocation(name: VolumeLookup.volumeName(rootPath) ?? library.root.lastPathComponent, kind: .volume, role: .mirror,
                                   root: rootPath, volumeUUID: volumes.uuidOfVolume(rootPath))
            mirrorIsNew = true
        }
        if mirror.volumeUUID == nil, let uuid = volumes.uuidOfVolume(rootPath) { mirror.volumeUUID = uuid }
        registry.upsert(mirror)

        // The master: add-only.
        var master: VaultLocation?
        var masterIsNew = false
        var masterAttached = false
        if let given = options.master?.trimmingCharacters(in: .whitespacesAndNewlines), !given.isEmpty {
            let masterPath = URL(fileURLWithPath: (given as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL.path
            try validateMaster(masterPath, for: library)
            masterAttached = volumes.exists(masterPath)
            let seenUUID = masterAttached ? volumes.uuidOfVolume(masterPath) : nil
            if let wanted = options.masterUUID, let seenUUID, wanted.caseInsensitiveCompare(seenUUID) != .orderedSame {
                throw FindGoodError.invalid("The drive at \(masterPath) is \(seenUUID), not \(wanted). Check --master-uuid.")
            }
            if let existing = registry.master {
                guard samePath(existing.root, masterPath) else {
                    throw FindGoodError.invalid("This library's master is already \(existing.name) at \(existing.root ?? "?"). FindGood won't add a second one.")
                }
                master = existing
            } else {
                let name = (masterAttached ? VolumeLookup.volumeName(masterPath) : nil) ?? volumeNameFromPath(masterPath)
                master = VaultLocation(name: name, kind: .volume, role: .master, root: masterPath, addOnly: true)
                masterIsNew = true
            }
            if master?.volumeUUID == nil { master?.volumeUUID = options.masterUUID ?? seenUUID }
            master?.addOnly = true
            registry.upsert(master!)
        }

        var newName: String?
        if let name = options.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, name != info.name { newName = name }
        var newOrg: OrgRef?
        if let org = options.org?.trimmingCharacters(in: .whitespacesAndNewlines), !org.isEmpty, info.org?.name != org {
            newOrg = OrgRef(name: org)
        }

        var plan = Plan(info: info, makesId: info.id == nil, newName: newName, newOrg: newOrg, registry: registry,
                        mirror: mirror, mirrorIsNew: mirrorIsNew, master: master, masterIsNew: masterIsNew, masterAttached: masterAttached,
                        additions: [:])

        let masterRoots = master.flatMap(\.root).map { pathForms($0) } ?? []
        // Source folders repeat for thousands of clips: each is looked at once.
        var forms: [String: [String]] = [:]
        for (record, ok) in catalogRecords(library) {
            guard ok, let record else { plan.unreadable += 1; continue }
            plan.recordsRead += 1
            var adds: [ClipLocation] = []
            if let copy = record.library {
                if record.location(at: mirror.id) != nil { plan.alreadyThere += 1 }
                else if VaultPath.isSafe(copy.relativePath), let file = try? VaultPath.file(copy.relativePath, under: library.root),
                        let size = fileSize(file.path) {
                    adds.append(ClipLocation(at: mirror.id, path: copy.relativePath == record.source.relativePath ? nil : copy.relativePath,
                                             role: .original, bytes: size))
                    plan.copies += 1
                } else {
                    plan.copiesMissing += 1
                }
            }
            if let master, let masterRoot = master.root {
                if record.location(at: master.id) != nil { plan.alreadyThere += 1 }
                else if let path = pathOnMaster(record, sourceForms: cached(record.source.root, in: &forms), masterRoots: masterRoots),
                        VaultPath.isSafe(path) {
                    if masterAttached {
                        if let file = try? VaultPath.file(path, under: URL(fileURLWithPath: masterRoot, isDirectory: true)), let size = fileSize(file.path) {
                            adds.append(ClipLocation(at: master.id, path: path == record.source.relativePath ? nil : path, role: .original, bytes: size))
                            plan.masterEntries += 1
                        } else {
                            plan.masterMissing += 1
                        }
                    } else {
                        adds.append(ClipLocation(at: master.id, path: path == record.source.relativePath ? nil : path, role: .original,
                                                 bytes: record.source.byteSize > 0 ? record.source.byteSize : nil))
                        plan.masterEntries += 1
                    }
                } else {
                    plan.notFromMaster += 1
                }
            }
            if !adds.isEmpty { plan.additions[record.id] = adds }
        }
        return plan
    }

    /// Does what `plan` said: identity, locations, then each record (read again just before it is written, so nothing
    /// changed since the plan is lost). Catalog entries only: the sidecars beside media never carry locations.
    public static func apply(_ plan: Plan, to library: Library) throws -> Done {
        let before = library.info()
        var info = try library.ensureIdentity()
        if let name = plan.newName { info = try library.rename(to: name) }
        if let org = plan.newOrg { info = try library.setOrg(org) }
        let infoWritten = before != info

        // Saved as planned, keeping any location another FindGood added since.
        var registry = try library.locations()
        registry.upsert(plan.mirror)
        if let master = plan.master { registry.upsert(master) }
        let locationsWritten = try library.saveLocations(registry)

        var written = 0, skipped = 0
        for id in plan.additions.keys.sorted() {
            let url = library.recordURL(id)
            guard let data = try? Data(contentsOf: url), var record = try? FileIO.decoder.decode(ClipRecord.self, from: data) else { skipped += 1; continue }
            let read = record
            var changed = false
            for entry in plan.additions[id] ?? [] where record.location(at: entry.at, role: entry.role) == nil {
                record.setLocation(entry)
                changed = true
            }
            guard changed else { continue }
            // Only the copies added here are laid over the record as it is now.
            try library.save(record, changedFrom: read, sidecar: false)
            written += 1
        }
        return Done(infoWritten: infoWritten, locationsWritten: locationsWritten, recordsWritten: written, recordsSkipped: skipped)
    }

    /// Every catalog file, read directly (not through the record cache, which may write). Nil with `false` for one that
    /// can't be read.
    static func catalogRecords(_ library: Library) -> [(ClipRecord?, Bool)] {
        let files = ((try? FileManager.default.contentsOfDirectory(at: library.catalog, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return files.map { url in
            guard let data = try? Data(contentsOf: url), let record = try? FileIO.decoder.decode(ClipRecord.self, from: data) else { return (nil, false) }
            return (record, true)
        }
    }

    /// The record's path from the master's root: its source path, below its source folder's place under the master.
    /// Nil when the clip came from a folder outside the master.
    static func pathOnMaster(_ record: ClipRecord, sourceForms: [String], masterRoots: [String]) -> String? {
        for root in masterRoots {
            for from in sourceForms {
                if from == root { return record.source.relativePath }
                let prefix = root.hasSuffix("/") ? root : root + "/"
                if from.hasPrefix(prefix) { return String(from.dropFirst(prefix.count)) + "/" + record.source.relativePath }
            }
        }
        return nil
    }

    /// A path as written, standardised, and with its links followed (an old drive name that is now a link, `/var` → `/private/var`).
    static func pathForms(_ path: String) -> [String] {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        var forms = [url.standardizedFileURL.path]
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        if !forms.contains(resolved) { forms.append(resolved) }
        return forms.map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
    }

    private static func cached(_ path: String, in cache: inout [String: [String]]) -> [String] {
        if let known = cache[path] { return known }
        let made = pathForms(path)
        cache[path] = made
        return made
    }

    /// Checks that `masterPath` is a valid raw-footage archive for `library`: never the library folder itself,
    /// never inside the library folder, and never a folder that holds a `.findgood` of its own.
    public static func validateMaster(_ masterPath: String, for library: Library) throws {
        let rootPath = library.root.standardizedFileURL.path
        guard !samePath(masterPath, rootPath) else {
            throw FindGoodError.invalid("The master folder can't be the library folder itself. Choose the archive folder FindGood scans for footage.")
        }
        guard !isInside(masterPath, of: rootPath) else {
            throw FindGoodError.invalid("The master folder can't be inside the library folder. Choose the archive folder FindGood scans for footage.")
        }
        let dotFindGood = URL(fileURLWithPath: masterPath, isDirectory: true).appendingPathComponent(".findgood")
        guard !FileManager.default.fileExists(atPath: dotFindGood.path) else {
            throw FindGoodError.invalid("That folder holds a FindGood library (.findgood), so it can't be an add-only master. Choose the raw footage archive folder instead.")
        }
    }

    static func isInside(_ child: String, of parent: String) -> Bool {
        let parentForms = pathForms(parent)
        for childForm in pathForms(child) {
            for parentForm in parentForms {
                let prefix = parentForm == "/" ? "/" : parentForm + "/"
                if childForm.hasPrefix(prefix) { return true }
            }
        }
        return false
    }

    static func samePath(_ a: String?, _ b: String) -> Bool {
        guard let a else { return false }
        return !Set(pathForms(a)).isDisjoint(with: pathForms(b))
    }

    static func volumeNameFromPath(_ path: String) -> String {
        let parts = path.split(separator: "/").map(String.init)
        if parts.first == "Volumes", parts.count > 1 { return parts[1] }
        return parts.last ?? path
    }

    static func fileSize(_ path: String) -> Int64? {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return Int64(info.st_size)
    }
}
