import Foundation
import AVFoundation
import UniformTypeIdentifiers

/// What the vault's API calls do, whoever asks: the HTTP routes (`VaultServer`), the MCP tools in-process
/// (`findgood mcp --library`), and the client against a base (`VaultClient`) all answer these.
public protocol VaultCalls: Sendable {
    func libraries() async throws -> [VaultLibrarySummary]
    func search(_ request: VaultSearchRequest) async throws -> VaultSearchResult
    func clip(_ id: String, detail: Bool) async throws -> VaultClip
    /// The page's JPEG.
    func sheet(_ id: String, page: Int) async throws -> Data
    func transcript(_ id: String) async throws -> VaultTranscript
    func resolve(_ request: VaultResolveRequest) async throws -> RouteChoice
    func export(_ id: String, _ request: VaultExportRequest) async throws -> VaultJob
    func job(_ id: String) async throws -> VaultJob
    /// Files the file in (Overlay only); the same bytes give back the clip already there.
    func intake(file: URL, provenance: VaultIntakeProvenance) async throws -> VaultIntakeResult
    func recordUse(_ id: String, _ use: VaultUsageRequest) async throws -> VaultUsageResult
    func suggest(_ id: String, _ suggestion: VaultSuggestion) async throws -> VaultSuggestResult
}

/// The base's work, apart from HTTP: reads the libraries through FindGoodKit (`Library`, `SearchCatalog`), writes only
/// what the API allows (a use, an intake, a suggestion line), and keeps its own state (jobs, the change feed, known
/// hashes) in its state folder.
public final class VaultService: VaultCalls, @unchecked Sendable {
    /// One library this base serves.
    struct Entry {
        var id: String
        var library: Library
        var info: LibraryInfo?
        var kind: LibraryInfo.Kind { info?.kind ?? .broll }
        var name: String { info?.name ?? library.root.lastPathComponent }
    }

    public let configuration: VaultServer.Configuration
    let adapter: VaultIdentityAdapter
    let changes: VaultChangeLog
    let jobs: VaultJobs
    /// The name suggestions and uses are made under when no token is behind them (in-process MCP).
    var actor = "FindGood"
    private let lock = NSLock()
    private var catalogs: [String: SearchCatalog] = [:]
    /// Intakes one at a time, so the same bytes sent twice at once are still one clip.
    private let intakeLock = NSLock()
    private let suggestLock = NSLock()

    public init(configuration: VaultServer.Configuration) {
        self.configuration = configuration
        try? FileManager.default.createDirectory(at: configuration.stateFolder, withIntermediateDirectories: true)
        adapter = VaultIdentityAdapter(stateFolder: configuration.stateFolder)
        changes = VaultChangeLog(stateFolder: configuration.stateFolder)
        jobs = VaultJobs(folder: configuration.stateFolder.appendingPathComponent("jobs", isDirectory: true))
    }

    var entries: [Entry] {
        configuration.libraries.map { Entry(id: adapter.libraryId($0), library: $0, info: $0.info()) }
    }

    // MARK: Health and libraries

    public func health(scopes: [VaultScope]?) async -> VaultHealth {
        var health = VaultHealth(name: configuration.name, version: configuration.version, time: Date())
        guard let scopes, !scopes.isEmpty else { return health }
        health.scopes = scopes
        health.libraries = (try? await libraries()) ?? []
        health.locationsOnline = entries.filter { FileManager.default.fileExists(atPath: $0.library.root.path) }.map { adapter.hereLocation($0.library).id }
        var queues = ["jobs": jobs.waiting]
        if let backup = configuration.backup, let statuses = try? await backup.backupStatus() {
            queues["backupFilesWaiting"] = statuses.reduce(0) { $0 + max(0, $1.filesTotal - $1.filesBackedUp) }
        }
        health.queues = queues
        health.features = features
        return health
    }

    var features: [String] {
        var list: [String] = []
        if configuration.uploads != nil { list.append("uploads") }
        if configuration.journal != nil { list.append("journal") }
        if configuration.backup != nil { list.append("backup") }
        if configuration.previews != nil { list.append("previews") }
        return list
    }

    public func libraries() async throws -> [VaultLibrarySummary] {
        entries.map { entry in
            let online = FileManager.default.fileExists(atPath: entry.library.root.path)
            let onDrive = online ? onDriveRecords(entry) : []
            return VaultLibrarySummary(id: entry.id, kind: entry.kind.rawValue, name: entry.name, org: adapter.org(entry.library),
                                       clips: onDrive.count, bytes: onDrive.reduce(0) { $0 + $1.source.byteSize }, online: online,
                                       locations: adapter.locations(entry.library), formerNames: adapter.formerNames(entry.library))
        }
    }

    /// A library by id, name, kind (`broll`, `overlay`, `music`), `<kind>:<name>` or a former name.
    func entry(_ key: String) throws -> Entry {
        let all = entries
        let lower = key.lowercased()
        if let found = all.first(where: { $0.id == key }) ?? all.first(where: { $0.name.lowercased() == lower })
            ?? all.first(where: { "\($0.kind.rawValue):\($0.name)".lowercased() == lower })
            ?? all.first(where: { $0.kind.rawValue == lower })
            ?? all.first(where: { (adapter.formerNames($0.library) ?? []).contains { $0.lowercased() == lower || lower.hasSuffix(":" + $0.lowercased()) } }) {
            return found
        }
        throw VaultError.notFound("This base has no library “\(key)”.")
    }

    // MARK: Search

    /// The clips on the drive: kept (a library copy) or found (an origin), as the app's Search shows them.
    func onDriveRecords(_ entry: Entry) -> [ClipRecord] {
        entry.library.loadRecords().filter { ($0.library != nil || $0.origin != nil) && !$0.isMusic }
    }

    private func catalog(_ entry: Entry, records: [ClipRecord]) -> SearchCatalog {
        let brief = entry.library.savedBrief()
        return lock.withLock {
            let catalog = SearchCatalog(records: records, brief: brief, reusing: catalogs[entry.library.root.path])
            catalogs[entry.library.root.path] = catalog
            return catalog
        }
    }

    public func search(_ request: VaultSearchRequest) async throws -> VaultSearchResult {
        let mode = request.mode ?? .hybrid
        let chosen = try request.libraries.map { try $0.map(entry) } ?? entries.filter { $0.kind.isFootage }
        let libraries = chosen.filter { $0.kind.isFootage }
        if libraries.isEmpty, !chosen.isEmpty { throw VaultError.badRequest("Music isn't footage: search the footage libraries.") }
        let limit = min(max(request.limit ?? 20, 1), 200)
        let offset = request.cursor.flatMap(Int.init) ?? 0
        var query = SearchQuery()
        query.text = request.text
        query.chosen = (request.filters ?? [:]).mapValues(Set.init)
        query.minimumQuality = min(max(request.minimumQuality ?? 0, 0), 5)
        query.heroOnly = request.heroOnly ?? false
        query.from = request.from
        query.to = request.to
        let words = ClipSearch.words(request.text)

        var ranked: [(score: Double, hit: SearchHit, entry: Entry, spoken: Bool)] = []
        var facets: [VaultFacet] = []
        for entry in libraries where FileManager.default.fileExists(atPath: entry.library.root.path) {
            let records = onDriveRecords(entry)
            let catalog = catalog(entry, records: entry.library.loadRecords())
            let classifiedOnly = entry.kind == .broll
            if mode == .facets {
                let result = catalog.run(records, query, kind: .search, shots: false, order: .best, classifiedOnly: classifiedOnly, counting: true)
                facets += Self.facets(result, catalog: catalog)
                continue
            }
            var seen = Set<String>()
            if mode != .spoken {
                let hits = catalog.run(records, query, kind: .search, shots: true, order: .best, classifiedOnly: classifiedOnly, counting: false).hits
                for (i, hit) in hits.enumerated() {
                    seen.insert(hit.record.id)
                    ranked.append((Double(hits.count - i) / Double(hits.count), hit, entry, false))
                }
            }
            if mode == .spoken || (mode == .hybrid && !words.isEmpty) {
                let spokenBase = records.filter { $0.hasTranscript }
                let hits = catalog.run(spokenBase, query, kind: .spoken, shots: false, order: .best, classifiedOnly: false, counting: false).hits
                    .filter { mode == .spoken || !seen.contains($0.record.id) }
                // In a hybrid search, what was said ranks under what is seen.
                let weight = mode == .spoken ? 1.0 : 0.5
                for (i, hit) in hits.enumerated() { ranked.append((weight * Double(hits.count - i) / Double(hits.count), hit, entry, true)) }
            }
        }
        if mode == .facets { return VaultSearchResult(hits: [], total: 0, nextCursor: nil, facets: facets) }
        ranked.sort { $0.score > $1.score }
        let page = ranked.dropFirst(offset).prefix(limit)
        let hits = page.map { hit(from: $0.hit, entry: $0.entry, score: $0.score, words: words) }
        let next = offset + page.count < ranked.count ? String(offset + page.count) : nil
        return VaultSearchResult(hits: hits, total: ranked.count, nextCursor: next, facets: nil)
    }

    static func facets(_ result: SearchCatalog.Result, catalog: SearchCatalog) -> [VaultFacet] {
        catalog.facets.compactMap { facet in
            guard let counts = result.counts[facet.id], !counts.isEmpty else { return nil }
            return VaultFacet(id: facet.id, title: facet.title, values: counts.map { VaultFacet.Value(value: $0.value, count: $0.count) })
        }
    }

    private func hit(from hit: SearchHit, entry: Entry, score: Double, words: [String]) -> VaultSearchHit {
        let record = hit.record
        let duration = record.media?.durationSeconds ?? 0
        var start = 0.0, end = duration, why: String, description: String, shotId: String?
        if let quote = hit.quote {
            start = quote.start; end = quote.end
            description = quote.text
            why = "Said: “\(quote.text.prefix(120))”"
        } else if let shot = hit.shot {
            start = shot.start; end = shot.end
            description = shot.description
            shotId = Self.shotId(shot, in: record, root: entry.library.root)
            let own = ClipSearch.shotText(shot)
            let inShot = words.filter { own.contains($0) }
            let inClip = words.filter { !own.contains($0) }
            why = words.isEmpty ? "Fits the filters" : [inShot.isEmpty ? nil : "shot shows " + inShot.joined(separator: ", "),
                                                         inClip.isEmpty ? nil : "clip has " + inClip.joined(separator: ", ")].compactMap { $0 }.joined(separator: "; ")
        } else {
            description = record.classification?.description ?? record.origin?.title ?? record.source.filename
            why = words.isEmpty ? "Fits the filters" : "Clip has " + words.joined(separator: ", ")
        }
        let id = record.id
        return VaultSearchHit(clipId: id, libraryId: entry.id, shotId: shotId, startSec: start, endSec: end, score: (score * 1000).rounded() / 1000,
                              why: why, description: description, path: record.library?.relativePath ?? record.source.relativePath,
                              thumbUrl: "/v1/clips/\(id)/sheet/1.jpg", sheetUrl: "/v1/clips/\(id)/sheet/1.jpg",
                              previewUrl: "/v1/clips/\(id)/preview?start=\(Self.seconds(start))&end=\(Self.seconds(end))")
    }

    static func seconds(_ value: Double) -> String { String(format: "%.3f", value) }

    /// The shot index's id for the span (`s7`, `s7w2`), else the shot's place in the clip's list (`c3`).
    static func shotId(_ shot: ClipRecord.ShotSpan, in record: ClipRecord, root: URL) -> String? {
        if record.hasShotIndex, let match = record.shotIndex?.shots.first(where: { abs($0.start - shot.start) < 0.05 && abs($0.end - shot.end) < 0.05 }) {
            return match.id
        }
        let spans = ClipSearch.shots(record, root: root)
        return spans.firstIndex(where: { abs($0.start - shot.start) < 0.001 && abs($0.end - shot.end) < 0.001 }).map { "c\($0 + 1)" }
    }

    public func facets(library key: String?) async throws -> VaultFacets {
        guard let entry = try key.map(entry) ?? entries.first(where: { $0.kind.isFootage }) else {
            throw VaultError.notFound("This base has no footage library.")
        }
        guard entry.kind.isFootage else { throw VaultError.badRequest("\(entry.name) is the Music library: it has no footage filters.") }
        let request = VaultSearchRequest(text: "", mode: .facets, libraries: [entry.id])
        return VaultFacets(libraryId: entry.id, facets: try await search(request).facets ?? [])
    }

    // MARK: Clips

    /// The record with this id, and the library it's in.
    func find(_ id: String) throws -> (Entry, ClipRecord) {
        guard GoodJunkWorker.isClipId(id) else { throw VaultError.badRequest("“\(id.prefix(80))” isn't a clip id.") }
        for entry in entries where FileManager.default.fileExists(atPath: entry.library.root.path) {
            do {
                if let record = try entry.library.record(id) { return (entry, record) }
            } catch {
                throw VaultError.unprocessable("The record for \(id) can't be read, so it was left alone.")
            }
        }
        throw VaultError.notFound("No clip \(id) on this base (or its drive isn't attached).")
    }

    public func clip(_ id: String, detail: Bool) async throws -> VaultClip {
        let (entry, record) = try find(id)
        let file = try? originalFile(record, entry: entry)
        let here = adapter.hereLocation(entry.library)
        let hash = try? adapter.sha256(clipId: id, file: file, compute: false)
        var location = ClipLocation(at: here.id, path: record.library?.relativePath, role: .original, sha256: hash, bytes: record.source.byteSize)
        if record.library == nil { location.path = record.source.relativePath }
        let shots = ClipSearch.shots(record, root: entry.library.root).enumerated().map { index, span in
            VaultClip.Shot(id: Self.shotId(span, in: record, root: entry.library.root) ?? "c\(index + 1)", startSec: span.start, endSec: span.end,
                           description: span.description, size: span.size.isEmpty ? nil : span.size, quality: span.quality)
        }
        let c = record.classification
        return VaultClip(id: id, libraryId: entry.id, rev: changes.rev(of: id), sha256: hash, path: record.library?.relativePath ?? record.source.relativePath,
                         bytes: record.source.byteSize, durationSec: record.media?.durationSeconds, width: record.media?.width, height: record.media?.height,
                         fps: record.media?.fps, codec: record.media?.codec, recorded: record.media?.recorded,
                         description: c?.description ?? record.origin?.title, tags: c?.tags, tier: c?.tier.rawValue, review: record.review?.decision.rawValue,
                         rating: record.rating, camera: record.facts?.camera, places: record.places.map { [$0.airport, $0.city, $0.countryName].compactMap { $0 }.joined(separator: ", ") },
                         origin: record.origin, usage: record.usage, shots: shots, sheetPages: record.sheet?.pages ?? (FileManager.default.fileExists(atPath: entry.library.sheetURL(id).path) ? 1 : 0),
                         hasTranscript: record.hasTranscript, locations: [VaultClip.Where(location: location, name: here.name, online: file != nil)],
                         record: detail ? record : nil)
    }

    /// The contact sheet page's file: in `.findgood/sheets`, else beside the library copy.
    func sheetFile(_ id: String, page: Int) throws -> URL {
        let (entry, record) = try find(id)
        let pages = max(1, record.sheet?.pages ?? 1)
        guard (1...pages).contains(page) else { throw VaultError.notFound("\(id) has \(pages) sheet page\(pages == 1 ? "" : "s").") }
        let url = entry.library.sheetURL(id, page: page)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        if page == 1, let copy = record.library?.relativePath, let beside = Self.inside(entry.library.root, copy + ".sheet.jpg"), FileManager.default.fileExists(atPath: beside.path) {
            return beside
        }
        throw VaultError.notFound("\(id) has no contact sheet yet.")
    }

    public func sheet(_ id: String, page: Int) async throws -> Data { try Data(contentsOf: try sheetFile(id, page: page)) }

    public func transcript(_ id: String) async throws -> VaultTranscript {
        let (_, record) = try find(id)
        guard let transcript = record.transcript else { throw VaultError.notFound("\(id) has no transcript (no voice was heard, or it isn't transcribed yet).") }
        return VaultTranscript(clipId: id, engine: transcript.engine, locale: transcript.locale, segments: transcript.segments)
    }

    // MARK: Files

    /// The clip's file on this base: the library copy, else the source. Only a regular media file whose real path (every
    /// symlink followed) is inside its root. A path that leads outside is refused (403), never read.
    func originalFile(_ record: ClipRecord, entry: Entry) throws -> URL {
        var escaped = false
        func check(_ root: URL, _ relative: String?) -> URL? {
            guard let relative, !relative.isEmpty else { return nil }
            guard let url = Self.inside(root, relative) else {
                if Self.pathEscapes(root, relative) { escaped = true }
                return nil
            }
            return url
        }
        if let file = check(entry.library.root, record.library?.relativePath) { return file }
        if let file = check(URL(fileURLWithPath: record.source.root, isDirectory: true), record.source.relativePath) { return file }
        if escaped { throw VaultError.forbidden("That clip's path leads outside its library, so it isn't sent.") }
        throw VaultError.notFound("\(record.source.filename) isn't on this base's drives right now.")
    }

    /// `relative` under `root` when its real place is inside the root's real place and it's a media file; else nil.
    static func inside(_ root: URL, _ relative: String) -> URL? {
        guard !relative.hasPrefix("/"), !relative.split(separator: "/").contains(".."),
              let realRoot = GoodJunkWorker.realPath(root), let real = GoodJunkWorker.realPath(root.appendingPathComponent(relative)),
              real.hasPrefix(realRoot.hasSuffix("/") ? realRoot : realRoot + "/"), isServable(real) else { return nil }
        return URL(fileURLWithPath: real)
    }

    /// Whether `relative` names something outside `root` (by `..`, an absolute path, or a symlink out).
    static func pathEscapes(_ root: URL, _ relative: String) -> Bool {
        if relative.hasPrefix("/") || relative.split(separator: "/").contains("..") { return true }
        guard let realRoot = GoodJunkWorker.realPath(root), let real = GoodJunkWorker.realPath(root.appendingPathComponent(relative)) else { return false }
        return !real.hasPrefix(realRoot.hasSuffix("/") ? realRoot : realRoot + "/")
    }

    /// A regular video, picture or sound file.
    static func isServable(_ path: String) -> Bool {
        if GoodJunkWorker.isMediaFile(path) { return true }
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return false }
        return UTType(filenameExtension: (path as NSString).pathExtension.lowercased())?.conforms(to: .audio) == true
    }

    static func contentType(_ url: URL) -> String {
        UTType(filenameExtension: url.pathExtension.lowercased())?.preferredMIMEType ?? "application/octet-stream"
    }

    /// The original, for `/original`.
    func original(_ id: String) throws -> URL {
        let (entry, record) = try find(id)
        return try originalFile(record, entry: entry)
    }

    /// A browse copy, for `/preview`: the preview maker's when it has one, else the original.
    func preview(_ id: String) async throws -> URL {
        let (entry, record) = try find(id)
        let original = try originalFile(record, entry: entry)
        if let maker = configuration.previews, let made = await maker.preview(for: record, original: original, in: entry.library) { return made }
        return original
    }

    // MARK: Routes

    public func resolve(_ request: VaultResolveRequest) async throws -> RouteChoice { try await resolve(request, baseAddress: nil) }

    /// Every way to the clip's bytes this base knows: the file on this Mac, and the base itself when it's asked over
    /// HTTP (`baseAddress`). With `sha256`, the bytes here must be those bytes, or it's refused.
    /// INTEGRATION: core's `RoutePlanner` adds the other locations (mirror, Drive) and measured speeds.
    func resolve(_ request: VaultResolveRequest, baseAddress: String?) async throws -> RouteChoice {
        let (entry, record) = try find(request.clipId)
        let file = try? originalFile(record, entry: entry)
        if let wanted = request.sha256?.lowercased() {
            guard VaultHash.isHex(wanted) else { throw VaultError.badRequest("sha256 must be 64 hex characters.") }
            guard let have = try adapter.sha256(clipId: record.id, file: file, compute: true) else {
                throw VaultError.unavailable("\(record.source.filename) isn't attached, so its bytes can't be checked against that sha256.")
            }
            guard have == wanted else {
                throw VaultError.conflict("Clip \(record.id) is here, but its bytes aren't the ones asked for (its sha256 is \(have.prefix(12))…, not \(wanted.prefix(12))…). It's a different file: nothing was sent.")
            }
        }
        let size = record.source.byteSize
        let duration = record.media?.durationSeconds ?? 0
        var sectionBytes = size
        if let start = request.startSec, let end = request.endSec, duration > 0, end > start {
            sectionBytes = Int64(Double(size) * min(1, (end - start) / duration))
        }
        let rendition = request.rendition ?? .original
        let here = adapter.hereLocation(entry.library)
        var routes: [VaultRoute] = []
        if let file, rendition == .original {
            routes.append(VaultRoute(kind: .local, locationId: here.id, address: file.path, canSendSection: false, bytes: size))
        }
        if file != nil, let baseAddress {
            let path = rendition == .original ? "original" : "preview"
            routes.append(VaultRoute(kind: .base, locationId: "base", address: "\(baseAddress)/v1/clips/\(record.id)/\(path)", canSendSection: true, bytes: sectionBytes))
        }
        return RouteChoice(clipId: record.id, routes: routes,
                           unavailable: routes.isEmpty ? "\(record.source.filename) is on \(entry.name), which isn't attached to this base right now." : nil)
    }

    // MARK: Exports

    public func export(_ id: String, _ request: VaultExportRequest) async throws -> VaultJob {
        let (entry, record) = try find(id)
        let file = try originalFile(record, entry: entry)
        guard SourceScan.videoExtensions.contains(file.pathExtension.lowercased()) || UTType(filenameExtension: file.pathExtension.lowercased())?.conforms(to: .movie) == true else {
            throw VaultError.unprocessable("\(file.lastPathComponent) isn't a video: fetch the original instead.")
        }
        if let start = request.start, let end = request.end, end <= start { throw VaultError.badRequest("end must come after start.") }
        if let handles = request.handles, handles < 0 || handles > 60 { throw VaultError.badRequest("handles must be 0–60 seconds.") }
        let codec = request.codec ?? .passthrough
        let stem = file.deletingPathExtension().lastPathComponent
        return jobs.start(kind: "export", clipId: id, request: request) { folder in
            try await Self.export(file, request: request, codec: codec, stem: stem, into: folder)
        }
    }

    static func export(_ file: URL, request: VaultExportRequest, codec: VaultExportRequest.Codec, stem: String, into folder: URL) async throws
        -> (file: URL, contentType: String, duration: Double?) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let asset = AVURLAsset(url: file)
        let length = try await asset.load(.duration).seconds
        guard length.isFinite, length > 0 else { throw VaultError.unprocessable("\(file.lastPathComponent) can't be read as a video.") }
        let handles = request.handles ?? 0
        let start = min(max(0, (request.start ?? 0) - handles), length)
        let end = min(length, (request.end ?? length) + handles)
        guard end - start >= 0.04 else { throw VaultError.badRequest("That stretch is past the clip's end (\(String(format: "%.1f", length)) s).") }
        let (preset, type, ext, mime): (String, AVFileType, String, String) = switch codec {
        case .passthrough: (AVAssetExportPresetPassthrough, .mov, "mov", "video/quicktime")
        case .h264: (AVAssetExportPreset1920x1080, .mp4, "mp4", "video/mp4")
        // The ProRes 422 preset; a true 422 HQ needs a writer of its own (later).
        case .prores422hq: (AVAssetExportPresetAppleProRes422LPCM, .mov, "mov", "video/quicktime")
        }
        let out = folder.appendingPathComponent("\(stem) \(String(format: "%.2f-%.2f", start, end)) \(codec.rawValue).\(ext)")
        try? FileManager.default.removeItem(at: out)
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw VaultError.unprocessable("This Mac can't export \(file.lastPathComponent) as \(codec.rawValue).")
        }
        session.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), end: CMTime(seconds: end, preferredTimescale: 600))
        do { try await session.export(to: out, as: type) } catch {
            throw VaultError.unprocessable("The export of \(file.lastPathComponent) failed: \(error.localizedDescription)")
        }
        return (out, mime, end - start)
    }

    public func job(_ id: String) async throws -> VaultJob {
        guard let job = jobs.job(id) else { throw VaultError.notFound("No job \(id.prefix(60)) on this base.") }
        return job
    }

    func jobResult(_ id: String) throws -> (URL, String) {
        guard let job = jobs.job(id) else { throw VaultError.notFound("No job \(id.prefix(60)) on this base.") }
        guard job.state == .done, let file = jobs.resultFile(id), let type = job.result?.contentType else {
            throw VaultError.conflict(job.state == .failed ? "That job failed: \(job.problem ?? "no reason given")." : "That job isn't finished yet.")
        }
        return (file, type)
    }

    // MARK: Writes the API allows

    public func recordUse(_ id: String, _ use: VaultUsageRequest) async throws -> VaultUsageResult {
        let project = use.project.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !project.isEmpty, project.count <= 300 else { throw VaultError.badRequest("Say which project used it (at most 300 characters).") }
        let (entry, found) = try find(id)
        var record = found
        let usage = ClipRecord.Usage(project: project, at: use.at ?? Date(), videoId: use.videoId, segmentId: use.segmentId, segmentTitle: use.segmentTitle, how: use.how)
        record.usage = (record.usage ?? []) + [usage]
        try entry.library.save(record)
        let modified = try? entry.library.recordURL(id).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let rev = changes.append(libraryId: entry.id, clipId: id, what: "usage", modified: modified)
        return VaultUsageResult(clipId: id, uses: record.usage?.count ?? 0, rev: rev)
    }

    public func suggest(_ id: String, _ suggestion: VaultSuggestion) async throws -> VaultSuggestResult { try suggest(id, suggestion, from: actor) }

    /// One line in the library's `.findgood/suggestions.jsonl`, for FindGood's review list. The record isn't touched.
    func suggest(_ id: String, _ suggestion: VaultSuggestion, from: String) throws -> VaultSuggestResult {
        let (entry, _) = try find(id)
        let tags = (suggestion.addTags ?? []) + (suggestion.removeTags ?? [])
        guard tags.count <= 50, tags.allSatisfy({ !$0.isEmpty && $0.count <= 80 }) else { throw VaultError.badRequest("Up to 50 tags, each 1–80 characters.") }
        if let review = suggestion.review, !["keep", "reject"].contains(review) { throw VaultError.badRequest("review is keep or reject.") }
        if let rating = suggestion.rating, !(1...5).contains(rating) { throw VaultError.badRequest("rating is 1 to 5.") }
        if (suggestion.note?.count ?? 0) > 2000 || (suggestion.by?.count ?? 0) > 200 { throw VaultError.badRequest("That note is too long (2,000 characters at most).") }
        guard !tags.isEmpty || suggestion.review != nil || suggestion.rating != nil || !(suggestion.note ?? "").isEmpty else {
            throw VaultError.badRequest("Suggest something: tags, a review, a rating or a note.")
        }
        let line = VaultSuggestionEntry(id: VaultID.make("sug"), clipId: id, at: Date(), from: suggestion.by.map { "\($0) (\(from))" } ?? from, suggestion: suggestion)
        let url = entry.library.workspace.appendingPathComponent("suggestions.jsonl")
        try suggestLock.withLock {
            try FileManager.default.createDirectory(at: entry.library.workspace, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: try VaultJSON.encoder.encode(line) + Data("\n".utf8))
        }
        return VaultSuggestResult(id: line.id, clipId: id, queued: true)
    }

    public func changes(since: Int, limit: Int) -> VaultChanges {
        changes.scan(entries.filter { FileManager.default.fileExists(atPath: $0.library.root.path) }.map { ($0.id, $0.library) })
        return changes.changes(since: max(0, since), limit: min(max(limit, 1), 5000))
    }

    // MARK: Intake

    public func intake(file: URL, provenance: VaultIntakeProvenance) async throws -> VaultIntakeResult {
        try intake(file: file, sha256: nil, provenance: provenance, from: actor)
    }

    /// Files found footage into the Overlay library under `Found/intake/`, never over anything (" 2" when a name is
    /// taken), checked by its SHA-256 once copied, with a minimal record so FindGood's own pipeline takes it in later.
    /// Bytes already there (same `Fingerprint.id` and full SHA-256) give back that clip and write nothing.
    func intake(file: URL, sha256 known: String?, provenance: VaultIntakeProvenance, from: String) throws -> VaultIntakeResult {
        let entry: Entry
        if let key = provenance.library { entry = try self.entry(key) } else {
            guard let overlay = entries.first(where: { $0.kind == .overlay }) else { throw VaultError.notFound("This base has no Overlay library to file it in.") }
            entry = overlay
        }
        guard entry.kind == .overlay else { throw VaultError.forbidden("Intake files into the Overlay library only; \(entry.name) is \(entry.kind.title).") }
        guard FileManager.default.fileExists(atPath: entry.library.root.path) else { throw VaultError.unavailable("\(entry.name) isn't attached to this base.") }
        let name = try Self.intakeName(provenance.fileName)
        let bytes = ((try? FileManager.default.attributesOfItem(atPath: file.path)[.size]) as? NSNumber)?.int64Value ?? 0
        guard bytes > 0 else { throw VaultError.badRequest("The file was empty.") }
        let hash = try known ?? VaultHash.file(file).hex

        return try intakeLock.withLock {
            let id = try Fingerprint.id(of: file, byteSize: bytes)
            if let existing = try entry.library.record(id) {
                let existingFile = try? originalFile(existing, entry: entry)
                guard let theirs = try adapter.sha256(clipId: id, file: existingFile, compute: true) else {
                    throw VaultError.conflict("\(id) is in \(entry.name), but its file isn't there to compare with. Nothing was written.")
                }
                guard theirs == hash else {
                    throw VaultError.conflict("A different file in \(entry.name) already has this file's id (\(id)). Nothing was written.")
                }
                return VaultIntakeResult(clipId: id, sha256: hash, bytes: bytes, libraryId: entry.id,
                                         path: existing.library?.relativePath ?? existing.source.relativePath, existed: true)
            }
            let folder = entry.library.root.appendingPathComponent("Found/intake", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = Self.freeName(name, in: folder)
            try FileManager.default.copyItem(at: file, to: destination)
            if let handle = try? FileHandle(forUpdating: destination) {
                _ = fcntl(handle.fileDescriptor, F_FULLFSYNC)
                try? handle.close()
            }
            // A copy only counts once its bytes are read back and match.
            let (copied, copiedBytes) = try VaultHash.file(destination)
            guard copied == hash, copiedBytes == bytes else {
                try? FileManager.default.trashItem(at: destination, resultingItemURL: nil)
                throw VaultError.unavailable("The copy into \(entry.name) didn't read back the same, so it was put in the Trash. Send it again.")
            }
            let relative = "Found/intake/" + destination.lastPathComponent
            let modified = (try? destination.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            var record = ClipRecord(id: id, source: ClipRecord.Source(root: entry.library.root.path, relativePath: relative, byteSize: bytes, modified: modified))
            record.library = ClipRecord.LibraryCopy(relativePath: relative, copiedAt: Date())
            var origin = ClipRecord.Origin(url: provenance.url ?? "", fetched: Date())
            origin.publisher = provenance.publisher
            origin.channel = provenance.channel
            origin.title = provenance.title
            origin.published = provenance.published
            origin.credit = provenance.credit
            origin.notes = provenance.notes
            origin.project = provenance.project
            origin.foundBy = "Sent to the base by \(from)"
            record.origin = origin
            try entry.library.prepare()
            try entry.library.save(record)
            adapter.remember(clipId: id, sha256: hash, bytes: bytes, modified: modified)
            let saved = try? entry.library.recordURL(id).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            changes.append(libraryId: entry.id, clipId: id, what: "added", modified: saved)
            return VaultIntakeResult(clipId: id, sha256: hash, bytes: bytes, libraryId: entry.id, path: relative, existed: false)
        }
    }

    /// A file name safe to keep: no folders, no leading dot, a media extension.
    static func intakeName(_ raw: String) throws -> String {
        var name = raw.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") { name.removeFirst() }
        let ext = (name as NSString).pathExtension.lowercased()
        let stem = String((name as NSString).deletingPathExtension.prefix(180)).trimmingCharacters(in: .whitespaces)
        let type = UTType(filenameExtension: ext)
        let media = SourceScan.videoExtensions.contains(ext) || OwnMedia.stillExtensions.contains(ext) || type?.conforms(to: .movie) == true || type?.conforms(to: .image) == true
        guard !ext.isEmpty, media else { throw VaultError.unprocessable("FindGood takes in videos and pictures: “\(raw.prefix(80))” isn't one (by its extension).") }
        return (stem.isEmpty ? "intake" : stem) + "." + ext
    }

    /// `name`, or `name 2`, `name 3`… : never a file that's there.
    static func freeName(_ name: String, in folder: URL) -> URL {
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) || FileManager.default.fileExists(atPath: candidate.path + ".findgood.json") {
            candidate = folder.appendingPathComponent("\(stem) \(n).\(ext)")
            n += 1
        }
        return candidate
    }
}
