import Foundation
import CutGoodCore

/// A link pasted in CutGood (docs/OWN_MEDIA.md section 2), as Good Junk sends it: a one-beat job of kind
/// `link` whose beat carries `meta.link = {url, start_s, end_s, shelf}`. FindGood fetches the whole file
/// into the attached Overlay library (`Memes/` for a meme, `Yours/` otherwise), records it, sends ONE
/// result whose moment is the asked time, and reports the job done. It is described afterwards, like a drop.
public struct LinkJob: Equatable, Sendable {
    public var beatId: String
    public var url: String
    public var start: Double?
    public var end: Double?
    /// "meme" or "overlay", as CutGood's chip had it.
    public var shelf: String
    /// The user's title for it, or the link itself (the beat's first `see` line).
    public var title: String?

    public init(beatId: String, url: String, start: Double? = nil, end: Double? = nil, shelf: String = "overlay", title: String? = nil) {
        self.beatId = beatId; self.url = url; self.start = start; self.end = end; self.shelf = shelf; self.title = title
    }

    /// The record's shelf: "meme" for a meme, "yours" for anything else.
    public var recordShelf: String { shelf == ClipRecord.Shelf.meme ? ClipRecord.Shelf.meme : ClipRecord.Shelf.yours }

    /// The link in a claimed job's beats (the sheet object Good Junk sends, or a bare list of beats); nil
    /// when no beat carries one.
    public static func read(_ beats: JSONValue) -> LinkJob? {
        var list: [JSONValue] = []
        switch beats {
        case .array(let items): list = items
        case .object(let sheet): if case .array(let items)? = sheet["beats"] { list = items }
        default: break
        }
        for case .object(let beat) in list {
            guard case .string(let id)? = beat["id"], case .object(let meta)? = beat["meta"], case .object(let link)? = meta["link"],
                  case .string(let url)? = link["url"], !url.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            func number(_ key: String) -> Double? { if case .number(let value)? = link[key] { return value }; return nil }
            var shelf = "overlay"
            if case .string(let value)? = link["shelf"] { shelf = value }
            var title: String?
            if case .array(let see)? = beat["see"], case .string(let first)? = see.first, first != url { title = first }
            return LinkJob(beatId: id, url: url.trimmingCharacters(in: .whitespaces), start: number("start_s"), end: number("end_s"), shelf: shelf, title: title)
        }
        return nil
    }

    /// The one result sent for the job (link contract v1): the clip where it was filed, the asked time as
    /// its moment (none when no time was asked), `meta: {link: true, shelf}`.
    public func result(_ record: ClipRecord, libraryName: String) -> GJResultInput {
        let still = record.media?.codec == "still" || (record.media?.durationSeconds ?? 0) == 0
        let path = record.library?.relativePath ?? record.source.relativePath
        let moments = start == nil && end == nil ? [] : [GJMoment(start: start ?? 0, end: end, note: "Asked for")]
        return GJResultInput(beat_id: beatId, rank: 0, clip_id: record.id, library_kind: "overlay", library_name: libraryName, relative_path: path,
                             media: still ? "still" : "video", title: title ?? record.origin?.title ?? (path as NSString).lastPathComponent, source_url: url,
                             fit: "exact", moments: moments, duration: still ? nil : record.media?.durationSeconds,
                             meta: .object(["link": .bool(true), "shelf": .string(shelf)]))
    }

    /// Why a link couldn't be fetched, in plain words for CutGood's Activity bell.
    public static func failure(_ error: Error, now: Date = Date()) -> String {
        if case Fetcher.Failure.resting(let site, let until) = error {
            let minutes = max(1, Int((until.timeIntervalSince(now) / 60).rounded(.up)))
            return "\(HostGate.site(ofKey: site)) is resting, try again in \(minutes) min"
        }
        if case Fetcher.Failure.blocked(let site, _) = error { return "\(HostGate.site(ofKey: site)) asked FindGood to slow down, try again later" }
        return error.localizedDescription
    }
}

/// Saving a link into an Overlay library: the link lane's fetch, and FindGood's own Paste a Link.
public enum LinkSave {
    /// Fetches the whole of `url` into the shelf's folder (`Memes/` or `Yours/`) and writes its record: the
    /// file's media, where it came from (`origin`, for credits), the shelf. No contact sheet or description
    /// yet: the take-in does those afterwards. The same bytes already in the library are kept once.
    public static func save(_ url: String, shelf: String, title: String? = nil, into library: Library, fetcher: Fetcher,
                            stage: @escaping @Sendable (Fetcher.Stage) async -> Void = { _ in }) async throws -> ClipRecord {
        try library.prepare()
        let folder = library.root.appendingPathComponent(OwnMedia.folder(for: shelf), isDirectory: true)
        var candidate = Candidate(url: url, media: Fetcher.looksLikeImage(url) ? .still : .video, beats: [])
        candidate.title = title
        let fetched = try await fetcher.fetch(candidate, into: folder, stage: stage)
        return try await record(fetched, url: url, shelf: shelf, in: library)
    }

    /// The record of a fetched file in the library (the link lane's and Paste a Link's).
    static func record(_ fetched: Fetcher.Fetched, url: String, shelf: String, in library: Library) async throws -> ClipRecord {
        let file = fetched.file.standardizedFileURL
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let relative = String(file.path.dropFirst(library.root.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let source = ClipRecord.Source(root: library.root.path, relativePath: relative, byteSize: Int64(values.fileSize ?? 0),
                                       modified: values.contentModificationDate ?? Date())
        let id = try Fingerprint.id(of: file, byteSize: source.byteSize)
        if let existing = try library.record(id), let copy = existing.library, copy.relativePath != relative,
           FileManager.default.fileExists(atPath: library.root.appendingPathComponent(copy.relativePath).path) {
            // Saved before: the copy already there stands, and this second download goes.
            try? FileManager.default.removeItem(at: file)
            return existing
        }
        let read = try library.record(id)
        var record = read ?? ClipRecord(id: id, source: source)
        record.source = source
        if record.media == nil {
            if fetched.media == .still {
                record.media = try FoundCheck.stillSheet(file, to: library.sheetURL(id))
                record.sheet = FoundCheck.stillLayout()
            } else {
                record.media = try? await MediaProbe.probe(file)
            }
        }
        var origin = record.origin ?? ClipRecord.Origin(url: url)
        origin.url = url
        origin.publisher = fetched.info.publisher ?? fetched.info.uploader
        origin.channel = fetched.info.channel
        origin.title = fetched.info.title
        origin.published = fetched.info.published
        origin.credit = fetched.info.credit
        origin.channelId = fetched.info.channelId
        origin.handle = fetched.info.handle
        origin.verified = fetched.info.verified
        origin.followers = fetched.info.followers
        origin.sourceKind = "link"
        if let notes = fetched.info.notes { origin.notes = notes }
        else if Candidate.key(fetched.info.url) != Candidate.key(url) { origin.notes = "Video: \(fetched.info.url)" }
        record.origin = origin
        record.library = ClipRecord.LibraryCopy(relativePath: relative, copiedAt: Date())
        record.shelf = shelf == ClipRecord.Shelf.meme ? ClipRecord.Shelf.meme : ClipRecord.Shelf.yours
        record.problem = nil
        return try library.save(record, changedFrom: read)
    }
}

// MARK: - The link lane

extension GoodJunkWorker {
    /// Saves a claimed link into the library; tests put a stub here.
    public typealias SaveLink = @Sendable (_ job: LinkJob, _ library: Library) async throws -> ClipRecord

    /// Links, one at a time, beside the hunt lane: polls every `poll` while nothing comes, at once after one did.
    func linkLane(poll: Duration = .seconds(30), events: @escaping @Sendable (Event) -> Void) async {
        while !Task.isCancelled {
            do {
                if try await claimAndSaveLink(events: events) { continue }
            } catch is CancellationError {
                return
            } catch {
                events(.note("Links from CutGood: \(error.localizedDescription)"))
            }
            try? await Task.sleep(for: poll)
        }
    }

    /// Claims the next link job (`kinds: ["link"]`) and works it: fetched, filed, its one result sent, the
    /// job finished (or failed, in plain words). False when there was nothing to do. A Good Junk that
    /// doesn't know `kinds` hands back a hunt instead: that is given straight back, and links rest for half
    /// an hour so the hunt lane gets it.
    @discardableResult
    public func claimAndSaveLink(events: @escaping @Sendable (Event) -> Void) async throws -> Bool {
        if let until = linksPausedUntil, until > Date() { return false }
        let overlay = libraries.overlay
        guard FileManager.default.fileExists(atPath: overlay.root.path), overlay.info()?.kind == .overlay else { return false }
        // Another program (the command line) working the library goes first; this app's own lanes never block it.
        if RunLock.heldElsewhere(overlay) != nil { return false }
        let id: String
        if let known = workerId { id = known } else { id = try await heartbeat() }
        guard let (hunt, beats) = try await client.claimHuntBeats(workerId: id, kinds: ["link"]) else { return false }
        guard hunt.kind == "link" else {
            linksPausedUntil = Date().addingTimeInterval(30 * 60)
            try? await client.releaseHunt(hunt.id, workerId: id)
            events(.note("Good Junk doesn't know link jobs yet: links from CutGood wait for an update."))
            return false
        }
        guard let job = LinkJob.read(beats) else {
            try? await client.finishHunt(hunt.id, workerId: id, failed: "The job had no link in it.")
            return true
        }
        let site = FindRun.siteName(HostGate.site(job.url))
        events(.link("Downloading \(job.title ?? job.url) from \(site)"))
        defer { events(.link(nil)) }
        // The lease is kept while a long video comes down.
        let client = self.client
        let keepalive = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(120))
                if Task.isCancelled { break }
                try? await client.huntProgress(hunt.id, workerId: id, stage: "fetching", beatsDone: 0, beatsTotal: 1, note: "Downloading from \(site)")
            }
        }
        defer { keepalive.cancel() }
        let record: ClipRecord
        do {
            try RunLock.take(overlay, what: "saving a link")
            defer { RunLock.release(overlay) }
            record = try await (saveLink ?? defaultSaveLink)(job, overlay)
        } catch is CancellationError {
            try? await client.releaseHunt(hunt.id, workerId: id)
            throw CancellationError()
        } catch {
            let reason = LinkJob.failure(error)
            events(.note("Couldn't save the link \(job.url): \(reason)."))
            try? await client.finishHunt(hunt.id, workerId: id, failed: reason)
            return true
        }
        let name = overlay.info()?.name ?? overlay.root.lastPathComponent
        do {
            try await client.postResults(hunt.id, workerId: id, results: [job.result(record, libraryName: name)])
            try await client.finishHunt(hunt.id, workerId: id)
            events(.note("Saved \(record.origin?.title ?? job.url) into \(OwnMedia.folder(for: job.recordShelf)) for CutGood."))
        } catch let error as GoodJunkError where error.code == "lease_lost" {
            events(.note("The link \(job.url) was cancelled from CutGood; the file stays in \(OwnMedia.folder(for: job.recordShelf))."))
        }
        events(.linked(record))
        return true
    }

    /// The real fetch: FindGood's routes and rests, as the hunts use them.
    private var defaultSaveLink: SaveLink {
        let options = self.options
        return { job, library in
            let tools = try await FetchTools.shared.paths()
            let fetcher = Fetcher(tools: tools, gate: options.gate, options: options.fetch)
            return try await LinkSave.save(job.url, shelf: job.recordShelf, title: job.title, into: library, fetcher: fetcher)
        }
    }
}
