import Foundation
import Darwin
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
/// what the API allows (a use, an intake, a suggestion line), and keeps its own state (jobs) in its state folder.
///
/// Identity is core's: a library is its `LibraryInfo.id` (with its org and former names), its places are its
/// `locations.json`, and a clip's revision, hash and copies are the record's own `rev`, `sha256` and `locations`.
public final class VaultService: VaultCalls, @unchecked Sendable {
    /// One library this base serves.
    struct Entry {
        var id: String
        var library: Library
        var info: LibraryInfo?
        var kind: LibraryInfo.Kind { info?.kind ?? .broll }
        var name: String { info?.name ?? library.root.lastPathComponent }
        /// `.findgood/locations.json`; empty before the library is in the vault.
        var registry: LocationRegistry { (try? library.locations()) ?? LocationRegistry() }
    }

    public let configuration: VaultServer.Configuration
    let jobs: VaultJobs
    /// Reads clips' bytes in the background for `resolve` (never on the request path).
    let verifier: VaultVerifier
    /// The name suggestions and uses are made under when no token is behind them (in-process MCP).
    var actor = "FindGood"
    private let lock = NSLock()
    private var catalogs: [String: SearchCatalog] = [:]
    /// Intakes one at a time, so the same bytes sent twice at once are still one clip.
    private let intakeLock = NSLock()
    private let suggestLock = NSLock()
    /// Tests: called with the staged file and the name it is about to be filed under.
    nonisolated(unsafe) static var intakeWillFile: ((_ staged: URL, _ destination: URL) -> Void)?

    public init(configuration: VaultServer.Configuration) {
        self.configuration = configuration
        try? FileManager.default.createDirectory(at: configuration.stateFolder, withIntermediateDirectories: true)
        jobs = VaultJobs(folder: configuration.stateFolder.appendingPathComponent("jobs", isDirectory: true))
        verifier = VaultVerifier()
        verifier.work = { [weak self] id in self?.checkBytes(id) }
    }

    var entries: [Entry] {
        configuration.libraries.map { library in
            let info = library.info()
            return Entry(id: info?.id ?? Self.standInId(library), library: library, info: info)
        }
    }

    /// A library from before the vault has no id until FindGood next writes `library.json` (the base gives it one when
    /// it starts). Read-only callers (`findgood mcp --library`) never write it, so they name it by its folder meanwhile.
    static func standInId(_ library: Library) -> String {
        "lib_" + VaultID.base32(Array(ContentHash.sha256(Data(("library:" + library.root.standardizedFileURL.path).utf8)).utf8.prefix(16)).map { $0 })
    }

    /// The location the library's own folder is: the registry's, else a stand-in for a library not in the vault yet.
    static func hereLocation(_ entry: Entry, registry: LocationRegistry) -> VaultLocation {
        registry.location(of: entry.library)
            ?? VaultLocation(id: "loc_" + String(entry.id.dropFirst(4)), name: entry.name, kind: .volume, role: .mirror, root: entry.library.root.path)
    }

    /// Gives each library its permanent id and makes this base the one that counts revisions in it, carrying on above
    /// `floor` (the change feed's revision from before the vault's own counter). The home base does this when it starts.
    func claim(floor: Int = 0) throws {
        for library in configuration.libraries where FileManager.default.fileExists(atPath: library.root.path) {
            guard library.info() != nil else { continue }
            try library.ensureIdentity()
            try library.claimRevisions(floor: floor)
        }
    }

    // MARK: Health and libraries

    public func health(scopes: [VaultScope]?) async -> VaultHealth {
        var health = VaultHealth(name: configuration.name, version: configuration.version, time: Date())
        guard let scopes, !scopes.isEmpty else { return health }
        health.scopes = scopes
        health.libraries = (try? await libraries()) ?? []
        var online: [String] = []
        for entry in entries where FileManager.default.fileExists(atPath: entry.library.root.path) {
            let registry = entry.registry
            for id in [Self.hereLocation(entry, registry: registry).id] + registry.attached(volumes: configuration.volumes).map(\.location.id) where !online.contains(id) {
                online.append(id)
            }
        }
        health.locationsOnline = online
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
            let registry = entry.registry
            return VaultLibrarySummary(id: entry.id, kind: entry.kind.rawValue, name: entry.name, org: entry.info?.org,
                                       clips: onDrive.count, bytes: onDrive.reduce(0) { $0 + $1.source.byteSize }, online: online,
                                       locations: registry.locations.isEmpty ? nil : registry.locations, formerNames: entry.info?.formerNames)
        }
    }

    /// A library by id, name, kind (`broll`, `overlay`, `music`), `<kind>:<name>` or a former name.
    func entry(_ key: String) throws -> Entry {
        let all = entries
        let lower = key.lowercased()
        if let found = all.first(where: { $0.id == key }) ?? all.first(where: { $0.name.lowercased() == lower })
            ?? all.first(where: { "\($0.kind.rawValue):\($0.name)".lowercased() == lower })
            ?? all.first(where: { $0.kind.rawValue == lower })
            ?? all.first(where: { ($0.info?.formerNames ?? []).contains { $0.lowercased() == lower || lower.hasSuffix(":" + $0.lowercased()) } }) {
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
        let offset = try Self.offset(request.cursor)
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
        let from = min(offset, ranked.count)
        let page = ranked.dropFirst(from).prefix(limit)
        let hits = page.map { hit(from: $0.hit, entry: $0.entry, score: $0.score, words: words) }
        let next = from + page.count < ranked.count ? String(from + page.count) : nil
        return VaultSearchResult(hits: hits, total: ranked.count, nextCursor: next, facets: nil)
    }

    /// Where a page starts: a `nextCursor` this base gave (a whole number, 0 or more), or the start. Anything else is
    /// refused (400), never used.
    static func offset(_ cursor: String?) throws -> Int {
        guard let cursor, !cursor.isEmpty else { return 0 }
        guard cursor.allSatisfy(\.isASCII), let offset = Int(cursor), offset >= 0 else {
            throw VaultError.badRequest("cursor is the nextCursor from the last answer (a whole number, 0 or more).")
        }
        return offset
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
        let wheres = whereabouts(record, entry: entry, file: file)
        let shots = ClipSearch.shots(record, root: entry.library.root).enumerated().map { index, span in
            VaultClip.Shot(id: Self.shotId(span, in: record, root: entry.library.root) ?? "c\(index + 1)", startSec: span.start, endSec: span.end,
                           description: span.description, size: span.size.isEmpty ? nil : span.size, quality: span.quality)
        }
        let c = record.classification
        return VaultClip(id: id, libraryId: entry.id, rev: record.rev, sha256: record.sha256, path: record.library?.relativePath ?? record.source.relativePath,
                         bytes: record.source.byteSize, durationSec: record.media?.durationSeconds, width: record.media?.width, height: record.media?.height,
                         fps: record.media?.fps, codec: record.media?.codec, recorded: record.media?.recorded,
                         description: c?.description ?? record.origin?.title, tags: c?.tags, tier: c?.tier.rawValue, review: record.review?.decision.rawValue,
                         rating: record.rating, camera: record.facts?.camera, places: record.places.map { [$0.airport, $0.city, $0.countryName].compactMap { $0 }.joined(separator: ", ") },
                         origin: record.origin, usage: record.usage, shots: shots, sheetPages: record.sheet?.pages ?? (FileManager.default.fileExists(atPath: entry.library.sheetURL(id).path) ? 1 : 0),
                         hasTranscript: record.hasTranscript, locations: wheres,
                         record: detail ? record : nil)
    }

    /// Where the clip's bytes are, from the record's `locations` and the library's registry, each with whether this
    /// base can reach it now. A record from before the vault lists only the file here.
    func whereabouts(_ record: ClipRecord, entry: Entry, file: URL?) -> [VaultClip.Where] {
        let registry = entry.registry
        let attached = Dictionary(registry.attached(volumes: configuration.volumes).map { ($0.location.id, $0.root) }, uniquingKeysWith: { a, _ in a })
        var out: [VaultClip.Where] = (record.locations ?? []).map { copy in
            let location = registry.location(copy.at)
            var online = false
            switch location?.kind {
            case .volume?:
                if let location, let root = attached[location.id], let url = try? location.url(for: record, root: root) {
                    online = FileManager.default.fileExists(atPath: url.path)
                }
            case .googleDrive?: online = configuration.backup != nil
            case .base?: online = true
            case .remote?, nil: online = false
            }
            return VaultClip.Where(location: copy, name: location?.name, online: online)
        }
        if out.isEmpty {
            let here = Self.hereLocation(entry, registry: registry)
            out.append(VaultClip.Where(location: ClipLocation(at: here.id, path: record.library?.relativePath ?? record.source.relativePath, role: .original,
                                                              sha256: record.sha256, bytes: record.source.byteSize),
                                       name: here.name, online: file != nil))
        }
        return out
    }

    /// The contact sheet page's file: in `.findgood/sheets`, else beside the library copy. Only a plain file whose real
    /// place (every link followed) is in the library's own `.findgood/sheets`; one that a link leads out of is refused
    /// (403), never read.
    func sheetFile(_ id: String, page: Int) throws -> URL {
        let (entry, record) = try find(id)
        let pages = max(1, record.sheet?.pages ?? 1)
        guard (1...pages).contains(page) else { throw VaultError.notFound("\(id) has \(pages) sheet page\(pages == 1 ? "" : "s").") }
        let url = entry.library.sheetURL(id, page: page)
        var info = stat()
        if lstat(url.path, &info) == 0 {
            guard let file = Self.sheet(url, of: entry.library) else {
                throw VaultError.forbidden("\(id)'s contact sheet isn't a file in its library's sheets folder, so it isn't sent.")
            }
            return file
        }
        if page == 1, let copy = record.library?.relativePath, let beside = Self.inside(entry.library.root, copy + ".sheet.jpg"), FileManager.default.fileExists(atPath: beside.path) {
            return beside
        }
        throw VaultError.notFound("\(id) has no contact sheet yet.")
    }

    /// `url` (a page in `.findgood/sheets`) as its real path, when that is a plain file inside the library's real
    /// `.findgood/sheets` folder (neither the sheet, the sheets folder nor `.findgood` a link out); else nil.
    static func sheet(_ url: URL, of library: Library) -> URL? {
        guard let realRoot = GoodJunkWorker.realPath(library.root), let real = GoodJunkWorker.realPath(url) else { return nil }
        let folder = URL(fileURLWithPath: realRoot, isDirectory: true).appendingPathComponent(".findgood/sheets", isDirectory: true).path
        var info = stat()
        guard real.hasPrefix(folder + "/"), lstat(real, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return URL(fileURLWithPath: real)
    }

    public func sheet(_ id: String, page: Int) async throws -> Data { try Data(contentsOf: try sheetFile(id, page: page)) }

    public func transcript(_ id: String) async throws -> VaultTranscript {
        let (_, record) = try find(id)
        guard let transcript = record.transcript else { throw VaultError.notFound("\(id) has no transcript (no voice was heard, or it isn't transcribed yet).") }
        return VaultTranscript(clipId: id, engine: transcript.engine, locale: transcript.locale, segments: transcript.segments)
    }

    // MARK: Files

    /// The clip's file on this base, only ever from the library's own places: the library copy (in the library's folder),
    /// else the source, else a copy the record lists, each only when it lies in the library's folder or in a drive its
    /// `locations.json` registers that is attached here (`servableRoots`). A record's paths are never trusted as places:
    /// a source root anywhere else (a mirror's `addClip` never makes one, but an older build could) is refused (403),
    /// and so is a path that leads outside. Only a regular media file whose real path (every symlink followed) is inside.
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
        let places = servableRoots(entry)
        if record.source.root.hasPrefix("/") {
            let sourceRoot = URL(fileURLWithPath: record.source.root, isDirectory: true)
            if let file = check(sourceRoot, record.source.relativePath) {
                if places.contains(where: { Self.isInside(file, $0.root) }) { return file }
                escaped = true
            }
        }
        for place in places {
            guard let location = place.location, record.location(at: location.id, role: .original) != nil else { continue }
            if let file = check(place.root, location.relativePath(for: record)) { return file }
        }
        if escaped { throw VaultError.forbidden("That clip's file isn't in its library or on a drive the library lists, so it isn't sent.") }
        throw VaultError.notFound("\(record.source.filename) isn't on this base's drives right now.")
    }

    /// The folders a clip's file may be sent from: the library's own folder, and each drive location its
    /// `locations.json` lists that is attached here now (the master, a mirror plugged into the base), found by the
    /// registry alone.
    func servableRoots(_ entry: Entry) -> [(location: VaultLocation?, root: URL)] {
        [(nil, entry.library.root)] + entry.registry.attached(volumes: configuration.volumes).map { (Optional($0.location), $0.root) }
    }

    /// `file` (a real path) is inside `root`'s real place.
    static func isInside(_ file: URL, _ root: URL) -> Bool {
        guard let realRoot = GoodJunkWorker.realPath(root) else { return false }
        return file.path.hasPrefix(realRoot.hasSuffix("/") ? realRoot : realRoot + "/")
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

    /// Every way to the clip's bytes this base knows (`RoutePlanner`, ordered by the speeds measured on this Mac,
    /// `RouteSpeeds`): its copies on drives attached here, the base itself when asked over HTTP (`baseAddress`), and the
    /// Google Drive mirror when the base backs up to it. With `sha256`, the bytes must be those bytes, or it's refused
    /// (409) and nothing is offered.
    ///
    /// Only hashes already known decide (the record's, or what the base's own background check found for the file as it
    /// is now): a reader's call never reads an original and never writes the catalogue. A clip not checked yet is asked
    /// for (`VaultVerifier`) and answered 409 `not_checked_yet`: ask again in a few minutes.
    func resolve(_ request: VaultResolveRequest, baseAddress: String?) async throws -> RouteChoice {
        let (entry, found) = try find(request.clipId)
        var record = found
        let file = try? originalFile(record, entry: entry)
        if let wanted = request.sha256?.lowercased() {
            guard VaultHash.isHex(wanted) else { throw VaultError.badRequest("sha256 must be 64 hex characters.") }
            let have: String
            if let known = record.sha256 {
                have = known
            } else {
                guard let file else {
                    throw VaultError.unavailable("\(record.source.filename) isn't attached, so its bytes can't be checked against that sha256.")
                }
                guard let checked = verifier.known(record.id, file: file) else {
                    let asked = verifier.ask(record.id)
                    throw VaultError(status: 409, code: "not_checked_yet", message: asked
                        ? "\(record.source.filename) hasn't been checked yet: the base is reading it now. Ask again in a few minutes."
                        : "\(record.source.filename) hasn't been checked yet, and the base has many files to read first. Ask again later.")
                }
                have = checked
            }
            guard have == wanted else {
                throw VaultError.conflict("Clip \(record.id) is here, but its bytes aren't the ones asked for (its sha256 is \(have.prefix(12))…, not \(wanted.prefix(12))…). It's a different file: nothing was sent.")
            }
        }
        let rendition = request.rendition ?? .original
        var registry = entry.registry
        let here = Self.hereLocation(entry, registry: registry)
        if registry.location(here.id) == nil { registry.upsert(here) }
        // A record from before the vault lists no copies: the file here stands for its copy.
        if record.location(at: here.id) == nil, let copy = record.library, file != nil {
            record.setLocation(ClipLocation(at: here.id, path: copy.relativePath == record.source.relativePath ? nil : copy.relativePath, role: .original))
        }
        var locations = registry.locations
        if let baseAddress {
            var base = registry.base ?? VaultLocation(id: configuration.baseLocationId, name: configuration.name, kind: .base, role: .master)
            base.addresses = [baseAddress] + (base.addresses ?? []).filter { $0 != baseAddress }
            locations.removeAll { $0.kind == .base }
            locations.append(base)
        } else {
            locations.removeAll { $0.kind == .base }
        }
        if rendition != .original {
            // Only the base makes browse copies: no file route stands in for one.
            locations.removeAll { $0.kind != .base }
        }
        let section: ClosedRange<Double>? = request.startSec.flatMap { start in request.endSec.flatMap { end in end > start ? start...end : nil } }
        var choice = RoutePlanner.routes(for: record, section: section, locations: locations, attached: registry.attached(volumes: configuration.volumes),
                                         baseReachable: baseAddress != nil, driveAvailable: configuration.backup != nil,
                                         speeds: configuration.routeSpeeds.table, baseHasCopy: file != nil)
        // The base's route is its API: the original (or browse copy) of this clip. A file's is its real path.
        choice.routes = choice.routes.map { route in
            var route = route
            if route.kind == .local {
                route.address = GoodJunkWorker.realPath(URL(fileURLWithPath: route.address)) ?? route.address
            } else if route.kind == .base, let address = route.address.isEmpty ? baseAddress : route.address {
                route.address = "\(address)/v1/clips/\(record.id)/\(rendition == .original ? "original" : "preview")"
            }
            return route
        }
        if choice.routes.isEmpty, choice.unavailable == nil {
            choice.unavailable = "\(record.source.filename) is on \(entry.name), which isn't attached to this base right now."
        }
        return choice
    }

    /// The base's background check for `resolve` (`VaultVerifier`, never on a request): reads the clip's file here in
    /// full and notes what it learns on the record (`hashHere`). Returns the hash of the file it read.
    func checkBytes(_ id: String) -> (sha256: String, file: URL)? {
        guard let (entry, found) = try? find(id), let file = try? originalFile(found, entry: entry) else { return nil }
        var record = found
        guard let hash = (try? hashHere(&record, entry: entry, file: file)) ?? nil else { return nil }
        return (hash, file)
    }

    /// The SHA-256 of the clip's bytes here, for a record that has none yet: read in full by `LocationVerifier` at the
    /// drive location that holds it, and noted on the record (the base writes its catalogue, through the catalogue's
    /// lock: only what the check learned is laid over the record as it is then). From the master's copy that is the
    /// record's own hash; any other copy's is only noted. A library not in the vault yet is just read. Slow: only ever
    /// on a background queue (`checkBytes`) or an intake's own thread, never on a reader's request.
    func hashHere(_ record: inout ClipRecord, entry: Entry, file: URL?) throws -> String? {
        guard let file else { return nil }
        let read = record
        let registry = entry.registry
        let all = registry.attached(volumes: configuration.volumes)
        for attached in all {
            guard let url = try? attached.location.url(for: record, root: attached.root),
                  url.resolvingSymlinksInPath() == file.resolvingSymlinksInPath() else { continue }
            let outcome = try LocationVerifier.verify(record, at: attached.location, root: attached.root, alongside: all)
            guard outcome.result != .missing else { break }
            // Another location's file reached another way: that location speaks for it.
            if outcome.result == .sameFile { continue }
            if outcome.record != record { record = try entry.library.save(outcome.record, changedFrom: read, sidecar: outcome.result == .firstHash) }
            return outcome.entry.sha256
        }
        // Not at a registered location. When the file is the clip's own source (the original it was found as), read in
        // full with its fingerprint checked, its hash is the clip's.
        let source = URL(fileURLWithPath: record.source.root, isDirectory: true)
        if record.sha256 == nil, let original = try? VaultPath.file(record.source.relativePath, under: source),
           original.resolvingSymlinksInPath() == file.resolvingSymlinksInPath() {
            let origin = VaultLocation(id: "loc_source", name: entry.name, kind: .volume, role: .master, root: source.path)
            let outcome = try LocationVerifier.verify(record, at: origin, root: source, alongside: all)
            if outcome.result == .firstHash, let hash = outcome.record.sha256 {
                record.sha256 = hash
                record = try entry.library.save(record, changedFrom: read)
                return hash
            }
            return outcome.entry.sha256
        }
        return try ContentHash.sha256(of: file)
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

    /// A finished export's file, its content type, and the SHA-256 the job worked out for it.
    func jobResult(_ id: String) throws -> (URL, String, String?) {
        guard let job = jobs.job(id) else { throw VaultError.notFound("No job \(id.prefix(60)) on this base.") }
        guard job.state == .done, let file = jobs.resultFile(id), let type = job.result?.contentType else {
            throw VaultError.conflict(job.state == .failed ? "That job failed: \(job.problem ?? "no reason given")." : "That job isn't finished yet.")
        }
        // Results expire a day after they were made: say so, rather than "not finished" (which a client might wait on).
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw VaultError(status: 410, code: "gone", message: "That export has expired (results are kept for a day). Ask for it again.")
        }
        return (file, type, job.result?.sha256)
    }

    /// The SHA-256 the base already knows for clip `id`'s original at `file`, without reading it: what its background
    /// check found for the file as it is now, else the record's own when the file is the size the record says. Nil when
    /// neither (the file is then read once to sign the answer, `VaultFileHashes`).
    func knownSHA256(_ id: String, file: URL) -> String? {
        if let checked = verifier.known(id, file: file) { return checked }
        guard let (_, record) = try? find(id), let sha = record.sha256, VaultHash.isHex(sha),
              let size = VaultVerifier.stamp(file)?.bytes, size == record.source.byteSize else { return nil }
        return sha.lowercased()
    }

    // MARK: Writes the API allows

    public func recordUse(_ id: String, _ use: VaultUsageRequest) async throws -> VaultUsageResult {
        let project = use.project.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !project.isEmpty, project.count <= 300 else { throw VaultError.badRequest("Say which project used it (at most 300 characters).") }
        let (entry, _) = try find(id)
        let usage = ClipRecord.Usage(project: project, at: use.at ?? Date(), videoId: use.videoId, segmentId: use.segmentId, segmentTitle: use.segmentTitle, how: use.how)
        // Read and written as one step under the catalog's lock: two uses at once (here, or from the app or the CLI)
        // are both kept.
        guard let saved = try entry.library.update(id, { $0.usage = ($0.usage ?? []) + [usage] }) else {
            throw VaultError.notFound("No clip \(id) on this base (or its drive isn't attached).")
        }
        return VaultUsageResult(clipId: id, uses: saved.usage?.count ?? 0, rev: saved.rev)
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
        let data = try VaultJSON.encoder.encode(line) + Data("\n".utf8)
        try suggestLock.withLock {
            try FileManager.default.createDirectory(at: entry.library.workspace, withIntermediateDirectories: true)
            try Self.append(data, to: url)
        }
        return VaultSuggestResult(id: line.id, clipId: id, queued: true)
    }

    /// One whole line at the end of `url` (made if it isn't there; never through a link), holding an exclusive `flock`
    /// on it, so lines from this process and another (the app beside `findgood serve`) never land over each other.
    static func append(_ data: Data, to url: URL) throws {
        let fd = Darwin.open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw VaultError.unavailable("FindGood couldn't add to \(url.lastPathComponent): \(String(cString: strerror(errno))).") }
        defer { Darwin.close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw VaultError.unavailable("FindGood couldn't lock \(url.lastPathComponent).") }
        }
        defer { flock(fd, LOCK_UN) }
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var done = 0
            while done < bytes.count {
                let wrote = Darwin.write(fd, bytes.baseAddress! + done, bytes.count - done)
                if wrote < 0 {
                    if errno == EINTR { continue }
                    throw VaultError.unavailable("FindGood couldn't add to \(url.lastPathComponent): \(String(cString: strerror(errno))).")
                }
                done += wrote
            }
        }
    }

    /// The change feed: records whose revision is after `since`, oldest first. Each library counts its own revisions
    /// (`ClipRecord.rev`, given by the base as it saves), so a mirror follows one library (`library`); without it,
    /// `since` is compared with each library's own revisions. A record from before the base counted has revision 0, so
    /// `since` 0 lists every record. A long answer goes on from `after` (the last change's library and clip) at the
    /// same `since`. `detail` puts each record in the answer, whole, so a mirror needs no second call.
    ///
    /// Never skips a revision: each library's newest revision whose record is written (`committedRevision`, the counter
    /// read under the catalog's lock) is read *before* its records, and nothing past it is sent or promised. A record
    /// saved meanwhile comes with the next ask.
    public func changes(since: Int, limit: Int, library key: String? = nil, after: String? = nil, detail: Bool = false) throws -> VaultChanges {
        let chosen = try key.map { [try entry($0)] } ?? entries
        let limit = min(max(limit, 1), detail ? 500 : 5000)
        let mark = after.flatMap { text -> (String, String)? in
            let parts = text.split(separator: "/", maxSplits: 1).map(String.init)
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }
        var all: [(rev: Int, record: ClipRecord, entry: Entry)] = []
        var latest = 0
        for entry in chosen where FileManager.default.fileExists(atPath: entry.library.root.path) {
            let committed = entry.library.committedRevision()
            latest = max(latest, committed)
            for record in entry.library.loadRecords() {
                let rev = record.rev ?? 0
                // Saved after the counter was read: it comes next time, with every revision before it.
                guard rev <= committed else { continue }
                let take = rev > since || (rev == since && (mark.map { (entry.id, record.id) > $0 } ?? (since <= 0)))
                if take { all.append((rev, record, entry)) }
            }
        }
        all.sort { ($0.rev, $0.entry.id, $0.record.id) < ($1.rev, $1.entry.id, $1.record.id) }
        let page = all.prefix(limit).map { item in
            var change = VaultChange(rev: item.rev, at: Self.saved(item.entry.library, item.record.id) ?? item.record.source.modified,
                                     libraryId: item.entry.id, clipId: item.record.id, what: item.record.rev == nil ? "added" : "changed")
            if detail { change.record = (try? item.entry.library.record(item.record.id)) ?? item.record }
            return change
        }
        guard all.count > limit, let last = page.last else {
            return VaultChanges(since: since, rev: max(latest, since), changes: page, more: false)
        }
        return VaultChanges(since: since, rev: last.rev, changes: page, more: true, after: "\(last.libraryId)/\(last.clipId)")
    }

    /// When the record's catalog entry was last written.
    static func saved(_ library: Library, _ id: String) -> Date? {
        try? library.recordURL(id).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    // MARK: Intake

    public func intake(file: URL, provenance: VaultIntakeProvenance) async throws -> VaultIntakeResult {
        try await intakeInBackground(file: file, sha256: nil, provenance: provenance, from: actor)
    }

    /// `intake`, on a thread of its own: a big copy and its read-back never hold one of Swift's few shared threads.
    func intakeInBackground(file: URL, sha256: String?, provenance: VaultIntakeProvenance, from: String) async throws -> VaultIntakeResult {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<VaultIntakeResult, Error>) in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try self.intake(file: file, sha256: sha256, provenance: provenance, from: from) })
            }
        }
    }

    /// The 507 for an intake of `bytes` the library it goes to (`library`, else the Overlay library) has no room for,
    /// with the reserve kept free (`Configuration.space`); nil when it fits, or when there's no such library (the intake
    /// itself says so).
    func intakeSpaceProblem(bytes: Int64, library key: String?) -> VaultError? {
        let target: Entry?
        if let key { target = try? entry(key) } else { target = entries.first { $0.kind == .overlay } }
        guard let target, target.kind == .overlay else { return nil }
        return configuration.space.refusal(bytes, at: target.library.root)
    }

    /// Files found footage into the Overlay library under `Found/intake/`, never over anything (" 2" when a name is
    /// taken), with a minimal record so FindGood's own pipeline takes it in later. The copy is made as a hidden
    /// `.partial` in the library's real `Found/intake` (neither folder may be a link), flushed to the disk, read back past
    /// the file cache, and filed under its name only once its SHA-256 matches (`file(_:as:into:…)`). The record carries
    /// that hash and a verified copy here. Bytes already there (same `Fingerprint.id` and full SHA-256) give back that
    /// clip and write nothing. One intake at a time, in this process and any other (`withWorkspaceLock`).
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
        // Room for the copy on the library's drive, with the reserve still free; asked before anything is read or made.
        if let full = configuration.space.refusal(bytes, at: entry.library.root) { throw full }
        let hash = try known ?? VaultHash.file(file).hex
        try entry.library.prepare()

        // The same bytes sent twice at once (here, or to the app's base and `findgood serve`) are still one clip, and two
        // files never take one name.
        return try intakeLock.withLock { try entry.library.withWorkspaceLock {
            let id = try Fingerprint.id(of: file, byteSize: bytes)
            if let existing = try entry.library.record(id) {
                var known = existing
                let existingFile = try? originalFile(existing, entry: entry)
                guard let theirs = try existing.sha256 ?? hashHere(&known, entry: entry, file: existingFile) else {
                    throw VaultError.conflict("\(id) is in \(entry.name), but its file isn't there to compare with. Nothing was written.")
                }
                guard theirs == hash else {
                    throw VaultError.conflict("A different file in \(entry.name) already has this file's id (\(id)). Nothing was written.")
                }
                return VaultIntakeResult(clipId: id, sha256: hash, bytes: bytes, libraryId: entry.id,
                                         path: existing.library?.relativePath ?? existing.source.relativePath, existed: true)
            }
            let folder = try Self.intakeFolder(in: entry.library.root)
            let destination = try Self.file(file, as: name, into: folder, sha256: hash, bytes: bytes, library: entry.name)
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
            // Read back in full just now: the copy in the library is the original, and its hash is the clip's.
            record.sha256 = hash
            if let here = entry.registry.location(of: entry.library) {
                record.setLocation(ClipLocation(at: here.id, role: .original, sha256: hash, bytes: bytes, verified: Date()))
            }
            // Made new: laid over one that appeared meanwhile (another process), keeping what it has.
            try entry.library.save(record, changedFrom: nil)
            return VaultIntakeResult(clipId: id, sha256: hash, bytes: bytes, libraryId: entry.id, path: relative, existed: false)
        } }
    }

    /// `Found/intake` in the library's real folder, made if it isn't there. Neither `Found` nor `intake` may be a link (or
    /// a file): a link could send the copy anywhere, so it is refused (403) and nothing is written.
    static func intakeFolder(in root: URL) throws -> URL {
        guard let realRoot = GoodJunkWorker.realPath(root) else { throw VaultError.unavailable("\(root.path) isn't there.") }
        var folder = URL(fileURLWithPath: realRoot, isDirectory: true)
        for part in ["Found", "intake"] {
            folder.appendPathComponent(part, isDirectory: true)
            var info = stat()
            if lstat(folder.path, &info) != 0 {
                guard errno == ENOENT, mkdir(folder.path, 0o755) == 0 || errno == EEXIST, lstat(folder.path, &info) == 0 else {
                    throw VaultError.unavailable("FindGood couldn't make \(folder.path): \(String(cString: strerror(errno))).")
                }
            }
            guard info.st_mode & S_IFMT == S_IFDIR else {
                throw VaultError.forbidden("\(folder.path) is a link or a file, not a folder, so nothing was filed through it.")
            }
        }
        return folder
    }

    /// Copies `source` into `folder` as a hidden `.partial` (made new, never through a link), flushed to the disk
    /// (`F_FULLFSYNC`) and read back past the file cache (`ContentHash`, `F_NOCACHE`). Only bytes that match `sha256` are
    /// filed, by a rename that never replaces anything (`renamex_np` with `RENAME_EXCL`): as `name`, else `name 2`,
    /// `name 3`… (a name with a sidecar left beside it is taken too). A copy that doesn't match was never filed: it is
    /// removed and nothing else is written. Returns where it was filed.
    static func file(_ source: URL, as name: String, into folder: URL, sha256: String, bytes: Int64, library: String) throws -> URL {
        func failed(_ what: String) -> VaultError {
            VaultError.unavailable("FindGood couldn't \(what) in \(library): \(String(cString: strerror(errno))). Nothing was filed.")
        }
        let staged = folder.appendingPathComponent(".\(name).\(UUID().uuidString.prefix(8)).partial")
        let out = Darwin.open(staged.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard out >= 0 else { throw failed("start the copy") }
        var filed = false
        defer { if !filed { unlink(staged.path) } }
        do {
            defer { Darwin.close(out) }
            let input = Darwin.open(source.path, O_RDONLY | O_CLOEXEC)
            guard input >= 0 else { throw failed("read what was sent") }
            defer { Darwin.close(input) }
            _ = fcntl(input, F_NOCACHE, 1)
            let size = ContentHash.readSize
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: Int(getpagesize()))
            defer { buffer.deallocate() }
            var copied: Int64 = 0
            while true {
                let count = Darwin.read(input, buffer, size)
                if count < 0 { if errno == EINTR { continue }; throw failed("read what was sent") }
                if count == 0 { break }
                var done = 0
                while done < count {
                    let wrote = Darwin.write(out, buffer + done, count - done)
                    if wrote < 0 { if errno == EINTR { continue }; throw failed("write the copy") }
                    done += wrote
                }
                copied += Int64(count)
            }
            guard copied == bytes else { throw VaultError.unavailable("What was sent changed while it was copied into \(library). Nothing was filed: send it again.") }
            guard fcntl(out, F_FULLFSYNC) == 0 || fsync(out) == 0 else { throw failed("flush the copy to the disk") }
        }
        // A copy only counts once its bytes are read back from the disk and match.
        let readBack = try ContentHash.digest(of: staged)
        guard readBack.sha256 == sha256, readBack.bytes == bytes else {
            throw VaultError.unavailable("The copy into \(library) didn't read back the same, so it wasn't filed. Send it again.")
        }
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var told = false
        for n in 1...10_000 {
            let candidate = folder.appendingPathComponent(n == 1 ? name : (ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"))
            var info = stat()
            if lstat(candidate.path + ".findgood.json", &info) == 0 { continue }
            if !told { told = true; intakeWillFile?(staged, candidate) }
            if renamex_np(staged.path, candidate.path, UInt32(RENAME_EXCL)) == 0 {
                filed = true
                return candidate
            }
            guard errno == EEXIST else { throw failed("file the copy") }
        }
        throw VaultError.conflict("Every name like \(name) is taken in \(library)'s Found/intake. Nothing was filed.")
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
}
