import Foundation
import CoreServices
import CoreGraphics
import ImageIO
import Darwin
import FindGoodKit
import CutGoodCore

// FindGood's performance bench (docs/PERFORMANCE.md). Everything it reads and writes is under --dir: a synthetic
// Overlay, B-roll and Music library made by `gen`. Each scenario prints a human line and a `RESULT` line
// (key=value) for the tables. Build it in release through the lane:
//   xcode-lane.sh findgood-bench bash -c 'cd Benchmarks && swift build -c release --scratch-path "$XCODE_DD/new"'

// MARK: Options

setvbuf(stdout, nil, _IOLBF, 0)
var opts: [String: String] = [:]
let argv = CommandLine.arguments
let command = argv.count > 1 ? argv[1] : "help"
do {
    var i = 2
    while i < argv.count {
        if argv[i].hasPrefix("--"), i + 1 < argv.count, !argv[i + 1].hasPrefix("--") { opts[String(argv[i].dropFirst(2))] = argv[i + 1]; i += 2 }
        else if argv[i].hasPrefix("--") { opts[String(argv[i].dropFirst(2))] = "1"; i += 1 }
        else { i += 1 }
    }
}
func opt(_ k: String, _ d: String) -> String { opts[k] ?? d }
func optInt(_ k: String, _ d: Int) -> Int { Int(opt(k, String(d))) ?? d }
func optDouble(_ k: String, _ d: Double) -> Double { Double(opt(k, String(d))) ?? d }

let dir = URL(fileURLWithPath: opt("dir", "/tmp/findgood-bench-data"), isDirectory: true).resolvingSymlinksInPath()
let overlayRoot = dir.appendingPathComponent("Overlay", isDirectory: true)
let brollRoot = dir.appendingPathComponent("BRoll", isDirectory: true)
let musicRoot = dir.appendingPathComponent("Music", isDirectory: true)
let overlay = Library(root: overlayRoot)
let broll = Library(root: brollRoot)
let music = Library(root: musicRoot)
let fm = FileManager.default
let label = opt("label", "")

// MARK: Measuring

func cpuNow() -> Double { var ts = timespec(); clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &ts); return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9 }
func wallNow() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

struct Usage {
    var cpu = 0.0, wall = 0.0
    var logicalWrites: UInt64 = 0, diskRead: UInt64 = 0, diskWritten: UInt64 = 0
    static func now() -> Usage {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        var u = Usage(cpu: cpuNow(), wall: wallNow())
        if ok == 0 { u.logicalWrites = info.ri_logical_writes; u.diskRead = info.ri_diskio_bytesread; u.diskWritten = info.ri_diskio_byteswritten }
        return u
    }
    static func - (a: Usage, b: Usage) -> Usage {
        Usage(cpu: a.cpu - b.cpu, wall: a.wall - b.wall, logicalWrites: a.logicalWrites &- b.logicalWrites,
              diskRead: a.diskRead &- b.diskRead, diskWritten: a.diskWritten &- b.diskWritten)
    }
}

/// Physical footprint now and its peak, in MB.
func footprint() -> (now: Double, peak: Double) {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
    guard kr == KERN_SUCCESS else { return (0, 0) }
    return (Double(info.phys_footprint) / 1_048_576, Double(info.ledger_phys_footprint_peak) / 1_048_576)
}

func ms(_ s: Double) -> String { String(format: "%.2f", s * 1000) }
func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s : s + String(repeating: " ", count: n - s.count) }

func result(_ scenario: String, _ fields: [(String, String)]) {
    let line = fields.map { "\($0.0)=\($0.1)" }.joined(separator: " ")
    print("RESULT \(label.isEmpty ? "" : "label=\(label) ")scenario=\(scenario) \(line)")
}

/// Median of a few runs of `body`.
@discardableResult
func measure<T>(_ what: String, reps: Int, _ body: () throws -> T) rethrows -> (wall: Double, cpu: Double, p95: Double, value: T) {
    var walls: [Double] = [], cpus: [Double] = [], last: T?
    for _ in 0..<max(1, reps) {
        let before = Usage.now()
        last = try body()
        let used = Usage.now() - before
        walls.append(used.wall); cpus.append(used.cpu)
    }
    let w = walls.sorted()[walls.count / 2], c = cpus.sorted()[cpus.count / 2]
    let p95 = walls.sorted()[min(walls.count - 1, Int(Double(walls.count) * 0.95))]
    print("\(pad(what, 60)) wall \(pad(ms(w), 9)) ms  cpu \(pad(ms(c), 9)) ms  (median of \(walls.count))")
    return (w, c, p95, last!)
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    func bump(_ key: String = "n", by n: Int = 1) { lock.withLock { counts[key, default: 0] += n } }
    func value(_ key: String = "n") -> Int { lock.withLock { counts[key] ?? 0 } }
}

/// Every file-system change under a folder, from any process (FSEvents, file-level).
final class ChangeCounter: @unchecked Sendable {
    let counter = Counter()
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "bench.changes")
    let root: String
    init(_ root: URL) {
        self.root = root.path
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let me = Unmanaged<ChangeCounter>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            for path in list.prefix(count) {
                let relative = path.hasPrefix(me.root) ? String(path.dropFirst(me.root.count)) : path
                me.counter.bump("all")
                if relative.contains("/.findgood/catalog/") { me.counter.bump("catalog") }
                else if relative.hasSuffix(".findgood.json") || relative.contains(".findgood.json.sb-") { me.counter.bump("sidecar") }
                else if relative.contains("/.findgood/") { me.counter.bump("workspace") }
            }
        }
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        stream = FSEventStreamCreate(nil, callback, &context, [self.root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2, flags)
        if let stream { FSEventStreamSetDispatchQueue(stream, queue); FSEventStreamStart(stream) }
    }
    func stop() {
        guard let stream else { return }
        FSEventStreamFlushSync(stream); FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream)
        self.stream = nil
    }
}

/// A change made by another process, as CutGood or Finder would make it (FindGood may ignore its own writes).
func external(_ tool: String, _ args: [String]) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    try? p.run()
    p.waitUntilExit()
}

// MARK: Synthetic records

let iso: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
let isoEncoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
let pretty: JSONEncoder = {
    let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]; e.dateEncodingStrategy = .iso8601; return e
}()
func decode<T: Decodable>(_ t: T.Type, _ json: String) -> T { try! iso.decode(t, from: Data(json.utf8)) }

let vocabulary = ("the aircraft taxis past the terminal in late afternoon light while ground crew load bags under a clear sky over the harbour "
    + "city wing view climb departure landing gate apron jet bridge cabin seat window sunset dawn runway rain storm fog engine reverse thrust "
    + "galley meal lounge boarding pushback tug tower cloud mountains coast desert snow night lights city skyline").split(separator: " ").map(String.init)
func lorem(_ chars: Int, seed: Int) -> String {
    var out = "", i = seed
    while out.count < chars { out += vocabulary[i % vocabulary.count] + " "; i = i &* 31 &+ 7; if i < 0 { i = -i } }
    return String(out.prefix(chars))
}
let airlines = ["Qantas", "Qantas Airways", "Singapore Airlines", "Emirates", "IndiGo", "Air India", "British Airways", "Cathay Pacific", "Virgin Australia", "Jetstar",
                "Malaysia Airlines", "Thai Airways", "Air New Zealand", "ANA", "JAL", "United Airlines", "Delta", "American Airlines", "Lufthansa", "KLM"]
let aircraft = ["Airbus A380", "Airbus A380-800", "Boeing 787-9", "Boeing 787", "Airbus A350-900", "Boeing 777-300ER", "Boeing 737-800", "Airbus A320neo",
                "Airbus A321", "Boeing 747-400", "ATR 72", "Embraer E190"]
let airports = ["SYD", "MEL", "BNE", "SIN", "DXB", "BOM", "DEL", "LHR", "HKG", "KUL", "BKK", "AKL", "NRT", "HND", "LAX", "JFK", "FRA", "AMS", "ADL", "PER"]
let cabins = ["economy", "premium economy", "business", "first"]
let phases = ["taxi", "takeoff", "climb", "cruise", "descent", "landing", "parked", "boarding"]

let shotStyle = decode(ClipRecord.Shot.self, #"{"type":"wide","motion":"static","creatorInFrame":false}"#)
let transcript = decode(ClipTranscript.self, #"{"version":1,"engine":"apple-speechtranscriber","locale":"en_AU","at":"2026-11-01T00:00:00Z","segments":["# + (0..<24).map { i in
    #"{"start":\#(i * 2),"end":\#(Double(i * 2) + 1.8),"text":"\#(lorem(70, seed: i))"}"#
}.joined(separator: ",") + "]}")

func facts(_ n: Int) -> Facts {
    let month = String(format: "2026-%02d", 1 + n % 12), day = month + String(format: "-%02d", 1 + n % 28)
    let route = [airports[n % airports.count], airports[(n * 7 + 3) % airports.count]]
    return decode(Facts.self, #"{"version":2,"camera":"\#(["iPhone 17 Pro", "DJI Osmo Action 4", "Sony FX3"][n % 3])","month":"\#(month)","day":"\#(day)","orientation":"\#(n % 9 == 0 ? "vertical" : "horizontal")","slowMotion":\#(n % 11 == 0),"routeAirports":["\#(route[0])","\#(route[1])"],"speech":{"share":0.1,"longestRunSeconds":2,"ranges":[],"sounds":["aircraft"\#(n % 4 == 0 ? ",\"rain\"" : "")]}}"#)
}

func makeRecord(root: URL, id: String, rel: String, size: Int64, shelf: String?, n: Int, found: Bool) -> ClipRecord {
    var r = ClipRecord(id: id, source: .init(root: root.path, relativePath: rel, byteSize: size, modified: Date(timeIntervalSince1970: 1_790_000_000 + Double(n))))
    r.media = .init(durationSeconds: 10 + Double(n % 50), width: n % 9 == 0 ? 1080 : 1920, height: n % 9 == 0 ? 1920 : 1080)
    r.media?.recorded = Date(timeIntervalSince1970: 1_780_000_000 + Double(n) * 3600)
    r.facts = facts(n)
    r.sheet = .init(layoutVersion: 3, columns: 4, rows: 3, timesSeconds: (0..<12).map { Double($0) * 3.5 })
    let spans = decode([ClipRecord.ShotSpan].self, "[" + (0..<4).map { i in
        #"{"start":\#(i * 8),"end":\#(i * 8 + 8),"description":"\#(lorem(140, seed: n + i))","subjects":["\#(airlines[(n + i) % airlines.count])","\#(aircraft[(n + i) % aircraft.count])"],"size":"wide","motion":"static","role":"cutaway","quality":\#(1 + (n + i) % 5),"hero":\#((n + i) % 13 == 0)}"#
    }.joined(separator: ",") + "]")
    let facets: [String: [String]] = ["airlines": [airlines[n % airlines.count]], "aircraft": [aircraft[n % aircraft.count], aircraft[(n * 3) % aircraft.count]],
                                      "airports": [airports[n % airports.count]], "cabin_class": [cabins[n % cabins.count]], "flight_phase": [phases[n % phases.count]],
                                      "location": n % 5 == 0 ? ["Sydney"] : []]
    r.classification = .init(tier: [.definitely, .likely, .unsure, .unlikely][n % 4], kind: .bRoll, confidence: 0.86, description: lorem(380, seed: n),
                             tags: (0..<12).map { "tag\(($0 + n) % 40)" }, facets: facets, quality: 1 + n % 5, hero: n % 17 == 0, light: ["golden hour", "day", "night"][n % 3],
                             weather: ["clear", "cloudy", "rain"][n % 3], issues: n % 3 == 0 ? ["reflections"] : [], shot: shotStyle, shots: spans,
                             reason: lorem(160, seed: n + 3), model: "gpt-6.1-sol", effort: "medium", briefId: "aviation", promptVersion: "v9", tokens: 9000, costUSD: 0.01,
                             at: Date(timeIntervalSince1970: 1_790_000_000))
    if n % 2 == 0 { r.transcript = transcript }
    r.shotIndex = ShotIndex(version: ShotFinder.version, method: "ffmpeg", cuts: [8, 16, 24, 32], picture: .init(aspect: 16 / 9, active: .whole, bugs: [], captioned: 0),
                            shots: (0..<5).map { ShotIndex.Shot(id: "s\($0)", start: Double($0) * 8, end: Double($0) * 8 + 8, hash: "abcdef0123456789", use: "broll",
                                                                about: ShotIndex.About(description: lorem(120, seed: $0 + n))) },
                            described: .init(model: "claude-sonnet-5-5", promptVersion: ShotDescriber.promptVersion))
    r.library = decode(ClipRecord.LibraryCopy.self, #"{"relativePath":"\#(rel)","copiedAt":"2026-11-01T00:00:00Z"}"#)
    if found {
        var origin = ClipRecord.Origin(url: "https://example.com/watch?v=\(id)", fetched: Date(timeIntervalSince1970: 1_790_000_000))
        origin.title = lorem(60, seed: n); origin.publisher = "Example"
        r.origin = origin
        r.foundFor = [.init(productionId: "p1", segmentId: "s1", beatId: "b\(n % 50)", at: Date(timeIntervalSince1970: 1_790_000_000))]
    }
    r.shelf = shelf
    return r
}

let media = Data(repeating: 7, count: 2048)
func writeMedia(_ root: URL, _ rel: String, bytes: Data = media) throws {
    let url = root.appendingPathComponent(rel)
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try bytes.write(to: url)
}
func setMtime(_ root: URL, _ rel: String, _ date: Date) throws { try fm.setAttributes([.modificationDate: date], ofItemAtPath: root.appendingPathComponent(rel).path) }
func fid(_ prefix: String, _ n: Int) -> String { "fg1-\(prefix)\(String(format: "%06d", n))" }

/// A small PNG with no words on it.
func png(_ url: URL, shade: Double) throws {
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let ctx = CGContext(data: nil, width: 320, height: 180, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: shade, green: 0.5, blue: 0.8, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil); CGImageDestinationFinalize(dest)
}

func generate() throws {
    let catalogN = optInt("catalog", 2000), nextN = optInt("next", 1000), nextFolders = max(1, optInt("next-folders", 4))
    let usesPer = optInt("uses", 2), ownN = optInt("own", 60), brollN = optInt("broll", 0), tracks = optInt("tracks", 40)
    if fm.fileExists(atPath: dir.path) { try fm.removeItem(at: dir) }
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let started = wallNow()
    try overlay.label(.overlay)
    try overlay.prepare()
    let past = Date().addingTimeInterval(-3600)
    for n in 0..<catalogN {
        let rel = "Found/site\(n % 12)/clip\(n).mp4"
        try writeMedia(overlayRoot, rel)
        try overlay.save(makeRecord(root: overlayRoot, id: fid("c", n), rel: rel, size: Int64(media.count), shelf: nil, n: n, found: true))
    }
    // CutGood's finds: a receipt, a sidecar and usage notes beside each file; half of them catalogued by FindGood.
    for n in 0..<nextN {
        let folder = "Found/next-proj\(n % nextFolders)"
        let rel = "\(folder)/next\(n).mp4"
        try writeMedia(overlayRoot, rel)
        let record = makeRecord(root: overlayRoot, id: fid("n", n), rel: rel, size: Int64(media.count), shelf: nil, n: n, found: true)
        if n % 2 == 0 { try overlay.save(record) }
        else { try pretty.encode(record).write(to: overlayRoot.appendingPathComponent(rel + ".findgood.json"), options: .atomic) }
        let receipt = NextLibrarySidecars.Receipt(id: record.id, relativePath: rel, fetched: Date(timeIntervalSince1970: 1_790_000_000),
                                                  projectId: "proj\(n % nextFolders)", project: "Project \(n % nextFolders)", originalPath: "/tmp/x/next\(n).mp4")
        try isoEncoder.encode(receipt).write(to: overlayRoot.appendingPathComponent(rel + NextLibrarySidecars.receiptSuffix))
        for u in 0..<usesPer {
            let use = NextLibrarySidecars.Use(id: record.id, projectId: "video\(u)", project: "Video \(u)", at: Date(timeIntervalSince1970: 1_790_000_000))
            try isoEncoder.encode(use).write(to: overlayRoot.appendingPathComponent(rel + ".next-use-video\(u).json"))
        }
    }
    // Your own files, already taken in and described.
    for n in 0..<ownN {
        let isMeme = n % 3 == 0
        let rel = isMeme ? "Memes/meme\(n).gif" : "Yours/own\(n).jpg"
        try writeMedia(overlayRoot, rel, bytes: Data(repeating: UInt8(n % 250), count: 4096 + n))
        try overlay.save(makeRecord(root: overlayRoot, id: fid("o", n), rel: rel, size: Int64(4096 + n), shelf: isMeme ? ClipRecord.Shelf.meme : ClipRecord.Shelf.yours, n: n, found: false))
        try setMtime(overlayRoot, rel, past)
    }
    _ = overlay.loadRecords(refreshingSnapshot: true)
    if brollN > 0 {
        try broll.label(.broll)
        try broll.prepare()
        for n in 0..<brollN {
            let rel = "MAY-26/TRIP\(n % 40)/\(["iPhone17P", "ACTION4", "FX3"][n % 3])/IMG_\(n).MOV"
            try broll.save(makeRecord(root: brollRoot, id: fid("b", n), rel: rel, size: Int64(50_000_000 + n), shelf: nil, n: n, found: false))
        }
        _ = broll.loadRecords(refreshingSnapshot: true)
    }
    if tracks > 0 {
        try music.label(.music, name: "Music")
        let note = #"{"schema":"cutgood.music-note.v1","provider":"lyria","providerName":"Lyria 3.5","vibe":"light and curious","made":"2026-10-31T00:00:00Z","uses":[]}"#
        for n in 0..<tracks {
            let rel = "Made/2026-10/track\(n).m4a"
            try writeMedia(musicRoot, rel, bytes: Data(repeating: UInt8(n), count: 8192 + n))
            try Data(note.utf8).write(to: musicRoot.appendingPathComponent(rel + ".cutgood.json"))
            var record = ClipRecord(id: fid("m", n), source: .init(root: musicRoot.path, relativePath: rel, byteSize: Int64(8192 + n), modified: past))
            record.media = .init(durationSeconds: 60, width: 0, height: 0)
            record.library = decode(ClipRecord.LibraryCopy.self, #"{"relativePath":"\#(rel)","copiedAt":"2026-11-01T00:00:00Z"}"#)
            var m = ClipRecord.Music()
            m.vibe = "light and curious"
            let stamp = try musicRoot.appendingPathComponent(rel + ".cutgood.json").resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            m.noteRead = decode(ClipRecord.Music.NoteRead.self, #"{"modified":"\#(ISO8601DateFormatter().string(from: stamp.contentModificationDate!))","bytes":\#(stamp.fileSize!)}"#)
            record.music = m
            try music.save(record)
            try setMtime(musicRoot, rel, past)
            try setMtime(musicRoot, rel + ".cutgood.json", past)
        }
    }
    print("generated \(dir.path) in \(String(format: "%.1f", wallNow() - started)) s: overlay catalog=\(catalogN) next=\(nextN) in \(nextFolders) folders (\(usesPer) uses each) own=\(ownN) broll=\(brollN) tracks=\(tracks)")
}

/// The take-in's troublemakers, as the Studio's library may have them: an own picture never described (no describer
/// signed in), one dated tomorrow, and the same bytes at two own paths.
func addAnomalies() throws {
    let rel = "Yours/undescribed.png"
    try png(overlayRoot.appendingPathComponent(rel), shade: 0.2)
    try setMtime(overlayRoot, rel, Date().addingTimeInterval(-3600))
    let future = "Yours/future-dated.jpg"
    try writeMedia(overlayRoot, future, bytes: Data(repeating: 201, count: 5000))
    try setMtime(overlayRoot, future, Date().addingTimeInterval(86_400))
    // Same bytes twice, both described once already (the record points at the first).
    let a = "Yours/dup-a.png", b = "Memes/dup-b.png"
    try png(overlayRoot.appendingPathComponent(a), shade: 0.7)
    try fm.copyItem(at: overlayRoot.appendingPathComponent(a), to: overlayRoot.appendingPathComponent(b))
    for path in [a, b] { try setMtime(overlayRoot, path, Date().addingTimeInterval(-3600)) }
}

// MARK: Scenarios

/// The app's wiring, as `ReviewModel.startTakeIn` and `MusicShelf.startTakeIn` set it up, left alone for a while.
func soak() async throws {
    let seconds = optDouble("seconds", 120)
    if opt("anomalies", "1") == "1" { try addAnomalies() }
    let describer = opt("describer", "0") == "1"
    let stub: OwnMedia.Ask = { record, _, brief in
        ClipRecord.Classification(tier: .likely, kind: .mixed, confidence: 0.9, description: "stub \(record.source.filename)", tags: [], facets: [:], quality: 3,
                                  shot: shotStyle, reason: "", model: "stub", effort: nil, briefId: brief.id, at: Date())
    }
    // The Music library's first take-in (the fixture's notes are newer than its records) done before the clock starts.
    let musicEvents = Counter()
    let musicTakeIn = MusicTakeIn { event in if case .done = event { musicEvents.bump("done") } }
    await musicTakeIn.look(music)
    await musicTakeIn.settle()
    // Let the set-up's own file events pass.
    try await Task.sleep(for: .seconds(3))
    let changes = ChangeCounter(dir)
    let events = Counter()
    let fp0 = footprint()
    let before = Usage.now()
    let takeIn = TakeIn(ask: describer ? stub : nil, transcribe: false) { event in
        switch event {
        case .status(nil): events.bump("idle")
        case .status: events.bump("status")
        case .done: events.bump("done")
        case .failed: events.bump("failed")
        }
    }
    let watch = OwnMediaWatch(library: overlay) { events.bump("watch"); Task { await takeIn.look(overlay) } }
    let musicBefore = musicEvents.value("done")
    let musicWatch = OwnMediaWatch(library: music, folders: [MusicTracks.madeFolder]) { events.bump("music-watch"); Task { await musicTakeIn.look(music) } }
    await takeIn.look(overlay)
    await musicTakeIn.look(music)
    let warm = Usage.now()
    try await Task.sleep(for: .seconds(seconds))
    watch.stop(); musicWatch.stop()
    try await Task.sleep(for: .milliseconds(500))
    changes.stop()
    let after = Usage.now()
    let idle = after - warm, total = after - before
    let fp = footprint()
    print("soak \(Int(seconds)) s after the first look: cpu \(String(format: "%.3f", idle.cpu)) s (\(String(format: "%.2f", 100 * idle.cpu / idle.wall))% of a core); "
          + "first look \(ms((warm - before).cpu)) ms cpu; watch callbacks \(events.value("watch")), take-ins \(events.value("done")), music take-ins \(musicEvents.value("done") - musicBefore); "
          + "file events \(changes.counter.value("all")) (catalog \(changes.counter.value("catalog")), sidecar \(changes.counter.value("sidecar"))); logical writes \(idle.logicalWrites) B")
    result("idle-soak", [("seconds", "\(Int(seconds))"), ("describer", describer ? "1" : "0"), ("idle_cpu_s", String(format: "%.4f", idle.cpu)),
                         ("idle_core_pct", String(format: "%.3f", 100 * idle.cpu / idle.wall)), ("first_look_cpu_ms", ms((warm - before).cpu)),
                         ("total_cpu_s", String(format: "%.3f", total.cpu)), ("watch_callbacks", "\(events.value("watch"))"), ("takeins", "\(events.value("done"))"),
                         ("music_takeins", "\(musicEvents.value("done") - musicBefore)"), ("music_watch_callbacks", "\(events.value("music-watch"))"), ("file_events", "\(changes.counter.value("all"))"),
                         ("catalog_events", "\(changes.counter.value("catalog"))"), ("sidecar_events", "\(changes.counter.value("sidecar"))"),
                         ("logical_write_bytes", "\(idle.logicalWrites)"), ("footprint_mb", String(format: "%.0f", fp.now)), ("footprint_start_mb", String(format: "%.0f", fp0.now)),
                         ("peak_mb", String(format: "%.0f", fp.peak))])
    _ = takeIn; _ = musicTakeIn
}

/// What one look costs when nothing changed (a spurious event, a hunt ending, the app coming back).
func noChangeLook() async throws {
    let reps = optInt("reps", 5)
    let takeIn = TakeIn(ask: nil, transcribe: false)
    await takeIn.look(overlay)
    await takeIn.settle()
    var walls: [Double] = [], cpus: [Double] = []
    for _ in 0..<reps {
        let before = Usage.now()
        await takeIn.look(overlay)
        await takeIn.settle()
        let used = Usage.now() - before
        walls.append(used.wall); cpus.append(used.cpu)
    }
    let w = walls.sorted()[walls.count / 2], c = cpus.sorted()[cpus.count / 2]
    print("no-change TakeIn.look: wall \(ms(w)) ms, cpu \(ms(c)) ms (median of \(reps))")
    result("no-change-look", [("wall_ms", ms(w)), ("cpu_ms", ms(c)), ("reps", "\(reps)")])
}

/// One `loadRecords(refreshingSnapshot: true)` in this process, as the app does at launch. Run it in a fresh process
/// for a cold (no snapshot or index: `--cold`) or warm open.
func open() throws {
    let which = opt("library", "overlay") == "broll" ? broll : overlay
    if opt("cold", "0") == "1" {
        try? fm.removeItem(at: which.snapshotURL)
        try? fm.removeItem(at: which.workspace.appendingPathComponent("cache"))
    }
    let before = Usage.now()
    let records = autoreleasepool { which.loadRecords(refreshingSnapshot: true) }
    let used = Usage.now() - before
    #if FG_NEW
    // The record index is written in the background; a short-lived process waits for it before it goes.
    let flushStart = Usage.now()
    RecordIndex.shared.flush()
    let flushed = Usage.now() - flushStart
    print("record index written in the background: wall \(ms(flushed.wall)) ms, cpu \(ms(flushed.cpu)) ms, \(flushed.logicalWrites / 1024) KB")
    #endif
    let fp = footprint()
    print("open \(which.root.lastPathComponent)\(opt("cold", "0") == "1" ? " cold" : " warm"): \(records.count) records, wall \(ms(used.wall)) ms, cpu \(ms(used.cpu)) ms, "
          + "read \(used.diskRead / 1024) KB, wrote \(used.logicalWrites / 1024) KB, footprint \(String(format: "%.0f", fp.now)) MB (peak \(String(format: "%.0f", fp.peak)))")
    result("open", [("library", which.root.lastPathComponent), ("cold", opt("cold", "0")), ("records", "\(records.count)"), ("wall_ms", ms(used.wall)), ("cpu_ms", ms(used.cpu)),
                    ("disk_read_kb", "\(used.diskRead / 1024)"), ("logical_write_kb", "\(used.logicalWrites / 1024)"),
                    ("footprint_mb", String(format: "%.0f", fp.now)), ("peak_mb", String(format: "%.0f", fp.peak))])
    // And the same again in this process: what a second caller (a hunt, the take-in, a sweep) pays.
    let again = measure("open again in the same process", reps: 3) { which.loadRecords() }
    result("reload", [("library", which.root.lastPathComponent), ("wall_ms", ms(again.wall)), ("cpu_ms", ms(again.cpu))])
}

/// `Library.record(id)` for a catalogued clip, one of CutGood's finds FindGood hasn't catalogued, and one that isn't there.
func lookup() throws {
    let reps = optInt("reps", 5)
    _ = overlay.loadRecords()
    let a = measure("record(id): catalogued hunt find", reps: reps) { try? overlay.record(fid("c", 7)) }
    precondition(a.value?.id == fid("c", 7))
    let b = measure("record(id): catalogued CutGood find (usage merged)", reps: reps) { try? overlay.record(fid("n", 8)) }
    precondition(b.value?.usage?.count == optInt("uses", 2), "usage not merged: \(String(describing: b.value?.usage))")
    let c = measure("record(id): CutGood find with only a receipt", reps: reps) { try? overlay.record(fid("n", 9)) }
    precondition(c.value?.id == fid("n", 9))
    let d = measure("record(id): missing", reps: reps) { try? overlay.record("fg1-missing") }
    precondition(d.value == nil)
    result("lookup", [("catalogued_ms", ms(a.wall)), ("next_catalogued_ms", ms(b.wall)), ("receipt_only_ms", ms(c.wall)), ("missing_ms", ms(d.wall)),
                      ("catalogued_cpu_ms", ms(a.cpu))])
}

/// One clip changed by another process, then the library read again in a process that had read it before.
func oneChange() throws {
    let which = overlay
    _ = which.loadRecords(refreshingSnapshot: true)
    _ = which.loadRecords()
    // Another program updates one record (a review in the other app, the command line).
    let id = fid("c", 11)
    var record = try which.record(id)!
    record.rating = (record.rating ?? 0) + 1
    let staged = dir.appendingPathComponent("staged.json")
    try pretty.encode(record).write(to: staged)
    try? fm.removeItem(at: dir.appendingPathComponent("staged2.json"))
    external("/bin/cp", [staged.path, which.recordURL(id).path])
    let before = Usage.now()
    let records = which.loadRecords()
    let used = Usage.now() - before
    precondition(records.first { $0.id == id }?.rating == record.rating, "the change wasn't seen")
    // A usage note added by CutGood beside one of its finds.
    let use = NextLibrarySidecars.Use(id: fid("n", 4), projectId: "video-new", project: "Video New", at: Date())
    let note = dir.appendingPathComponent("note.json")
    try isoEncoder.encode(use).write(to: note)
    external("/bin/cp", [note.path, overlayRoot.appendingPathComponent("Found/next-proj0/next4.mp4.next-use-video-new.json").path])
    let before2 = Usage.now()
    let again = which.loadRecords()
    let used2 = Usage.now() - before2
    precondition(again.first { $0.id == fid("n", 4) }?.usage?.contains { $0.project == "Video New" } == true, "the usage note wasn't seen")
    print("one changed clip: load wall \(ms(used.wall)) ms cpu \(ms(used.cpu)) ms; one new usage note: wall \(ms(used2.wall)) ms cpu \(ms(used2.cpu)) ms")
    result("one-change", [("record_wall_ms", ms(used.wall)), ("record_cpu_ms", ms(used.cpu)), ("use_note_wall_ms", ms(used2.wall)), ("use_note_cpu_ms", ms(used2.cpu))])
}

/// A burst from another process: files dropped into Yours/ and Memes/ while records change, with the app's wiring.
func burst() async throws {
    let files = optInt("files", 30), edits = optInt("edits", 60)
    let stub: OwnMedia.Ask = { record, _, brief in
        ClipRecord.Classification(tier: .likely, kind: .mixed, confidence: 0.9, description: "stub \(record.source.filename)", tags: [], facets: [:], quality: 3,
                                  shot: shotStyle, reason: "", model: "stub", effort: nil, briefId: brief.id, at: Date())
    }
    let events = Counter()
    let takeIn = TakeIn(ask: stub, transcribe: false) { event in
        switch event {
        case .status(nil): events.bump("idle")
        case .done: events.bump("done")
        case .failed(let name, let reason): events.bump("failed"); print("failed \(name): \(reason)")
        default: break
        }
    }
    await takeIn.look(overlay)
    await takeIn.settle()
    let watch = OwnMediaWatch(library: overlay) { events.bump("watch"); Task { await takeIn.look(overlay) } }
    try await Task.sleep(for: .seconds(1))
    let staging = dir.appendingPathComponent("staging", isDirectory: true)
    try? fm.removeItem(at: staging)
    try fm.createDirectory(at: staging, withIntermediateDirectories: true)
    for n in 0..<files { try png(staging.appendingPathComponent("drop\(n).png"), shade: Double(n) / Double(files)) }
    let before = Usage.now()
    for n in 0..<files {
        external("/bin/cp", [staging.appendingPathComponent("drop\(n).png").path, overlayRoot.appendingPathComponent(n % 2 == 0 ? "Yours/drop\(n).png" : "Memes/drop\(n).png").path])
        if n < edits / 2 { external("/usr/bin/touch", [overlay.recordURL(fid("c", n)).path]) }
    }
    for n in (edits / 2)..<edits { external("/usr/bin/touch", [overlay.recordURL(fid("c", n)).path]) }
    // Quiet once everything dropped is taken in (or nothing more has been for 15 s) and nothing is going on.
    let deadline = wallNow() + 120
    var lastCount = -1, lastChange = wallNow(), quietAt = wallNow()
    while wallNow() < deadline {
        try await Task.sleep(for: .milliseconds(250))
        let count = events.value("done")
        if count != lastCount { lastCount = count; lastChange = wallNow() }
        let busy = await takeIn.busy
        if !busy, count >= files || wallNow() - lastChange > 15 { quietAt = lastChange; break }
    }
    let toQuiet = quietAt - (before.wall)
    let used = Usage.now() - before
    let paths = Set(overlay.loadRecords().compactMap { $0.library?.relativePath })
    let missing = (0..<files).filter { n in !paths.contains(n % 2 == 0 ? "Yours/drop\(n).png" : "Memes/drop\(n).png") }
    if !missing.isEmpty { print("not taken in: \(missing.map { "drop\($0).png" })") }
    #if FG_NEW
    print("take-in: \(await takeIn.stats)")
    #endif
    watch.stop()
    print("burst of \(files) drops + \(edits) record touches: \(events.value("done")) take-ins, \(events.value("watch")) watch callbacks, "
          + "last take-in \(String(format: "%.1f", toQuiet)) s after the burst began, cpu \(String(format: "%.2f", used.cpu)) s, logical writes \(used.logicalWrites / 1024) KB")
    result("burst", [("files", "\(files)"), ("edits", "\(edits)"), ("takeins", "\(events.value("done"))"), ("watch_callbacks", "\(events.value("watch"))"),
                     ("failed", "\(events.value("failed"))"), ("to_last_takein_s", String(format: "%.2f", toQuiet)), ("wall_s", String(format: "%.2f", used.wall)), ("cpu_s", String(format: "%.3f", used.cpu)),
                     ("logical_write_kb", "\(used.logicalWrites / 1024)")])
}

/// Typing a search and picking filters, as the Search window runs them (`Results.refresh`).
func search() throws {
    let which = opt("library", "broll") == "broll" ? broll : overlay
    let records = which.loadRecords()
    let base = records.filter { $0.library != nil || $0.origin != nil }
    let brief = which.savedBrief()
    let build = measure("SearchCatalog build (\(records.count) records)", reps: 1) { () -> SearchCatalog in
        let catalog = SearchCatalog(records: records, brief: brief)
        #if FG_NEW
        catalog.prepareSearch()
        #endif
        return catalog
    }
    let catalog = build.value
    var queries: [SearchQuery] = []
    for text in ["q", "qa", "qan", "qant", "qanta", "qantas", "qantas a", "qantas a3", "qantas a38", "qantas a380", "sunset", "sunset wing", "787", "rain runway"] {
        var q = SearchQuery(); q.text = text; queries.append(q)
    }
    var filtered = SearchQuery(); filtered.chosen = ["airlines": ["Qantas"]]; queries.append(filtered)
    filtered.chosen["cabin_class"] = ["business"]; queries.append(filtered)
    filtered.text = "window"; queries.append(filtered)
    var empty = SearchQuery(); empty.text = ""; queries.append(empty)
    var walls: [Double] = []
    var hits = 0
    for query in queries {
        let used = measure("  search \"\(query.text)\" \(query.chosen.map { "\($0.key)=\($0.value.sorted().joined(separator: ","))" }.joined(separator: " "))", reps: 3) {
            catalog.run(base, query, kind: .search, shots: true, order: .best, classifiedOnly: true)
        }
        walls.append(used.wall)
        hits += used.value.hits.count
    }
    let sorted = walls.sorted()
    let p50 = sorted[sorted.count / 2], p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
    print("search with counts: p50 \(ms(p50)) ms, p95 \(ms(p95)) ms over \(queries.count) queries (\(hits) hits in all)")
    #if FG_NEW
    // The plain pass the index stands in for, in this same build, and a check that both answer the same.
    var legacyWalls: [Double] = []
    for query in queries {
        let used = measure("  legacy \"\(query.text)\"", reps: 1) { catalog.legacyRun(base, query, kind: .search, shots: true, order: .best, classifiedOnly: true) }
        legacyWalls.append(used.wall)
        let new = catalog.run(base, query, kind: .search, shots: true, order: .best, classifiedOnly: true)
        precondition(new.hits.map(\.id) == used.value.hits.map(\.id), "index and plain pass disagree on \"\(query.text)\"")
    }
    let ls = legacyWalls.sorted()
    print("plain pass in this build: p50 \(ms(ls[ls.count / 2])) ms, p95 \(ms(ls[min(ls.count - 1, Int(Double(ls.count) * 0.95))])) ms (same answers)")
    #endif
    result("search", [("records", "\(records.count)"), ("build_ms", ms(build.wall)), ("p50_ms", ms(p50)), ("p95_ms", ms(p95)), ("max_ms", ms(sorted.last ?? 0)),
                      ("hits", "\(hits)")])
}

#if FG_NEW
/// The app's opening of a library as `ReviewModel.reload` does it: records, the search catalog, the filter hints, then
/// the first search. Run it in a fresh process after an `open --cold` (so the record index is there).
func appOpen() throws {
    let which = opt("library", "broll") == "broll" ? broll : overlay
    let before = Usage.now()
    let (records, catalog) = autoreleasepool { () -> ([ClipRecord], SearchCatalog) in
        let records = which.loadRecords(refreshingSnapshot: true)
        let catalog = SearchCatalog(records: records, brief: which.savedBrief())
        catalog.prepareSearch()
        #if FG_LAZY
        _ = QueryVocabulary(catalog: catalog)
        #else
        _ = QueryVocabulary(records: records, facets: catalog.prepared)
        #endif
        return (records, catalog)
    }
    let opened = Usage.now() - before
    var q = SearchQuery(); q.text = "qantas"
    let base = records.filter { $0.library != nil || $0.origin != nil }
    let first = measure("first search after opening", reps: 1) { catalog.run(base, q, kind: .search, shots: true, order: .best, classifiedOnly: true) }
    let fp = footprint()
    #if FG_LAZY
    let decoded = records.filter { $0.detailsRead }.count
    #else
    let decoded = records.count
    #endif
    print("app open \(which.root.lastPathComponent): \(records.count) records, wall \(ms(opened.wall)) ms, cpu \(ms(opened.cpu)) ms, footprint \(String(format: "%.0f", fp.now)) MB (peak \(String(format: "%.0f", fp.peak))), details decoded \(decoded)")
    result("app-open", [("library", which.root.lastPathComponent), ("records", "\(records.count)"), ("wall_ms", ms(opened.wall)), ("cpu_ms", ms(opened.cpu)),
                        ("first_search_ms", ms(first.wall)), ("footprint_mb", String(format: "%.0f", fp.now)), ("peak_mb", String(format: "%.0f", fp.peak)),
                        ("details_decoded", "\(decoded)")])
}

/// The search catalog kept up to date as clips change (the app's `rebuildCatalog`): one changed clip, a burst of changes,
/// typing meanwhile, and the spoken search.
func catalogUpdates() throws {
    let which = opt("library", "broll") == "broll" ? broll : overlay
    var records = which.loadRecords()
    let brief = which.savedBrief()
    var catalog = SearchCatalog(records: records, brief: brief)
    catalog.prepareSearch()
    func vocabulary() {
        #if FG_LAZY
        _ = QueryVocabulary(catalog: catalog)
        #else
        _ = QueryVocabulary(records: records, facets: catalog.prepared)
        #endif
    }
    // One clip at a time, as the take-in or a review lands.
    var oneWalls: [Double] = [], oneCPU: [Double] = []
    for n in 0..<5 {
        let i = (n * 3_917) % records.count
        records[i].classification?.description = "Changed \(n): a glider over the ridge"
        let before = Usage.now()
        #if FG_LAZY
        catalog.update(records, changed: [records[i].id])
        #else
        catalog = SearchCatalog(records: records, brief: brief, reusing: catalog)
        catalog.prepareSearch()
        #endif
        vocabulary()
        let used = Usage.now() - before
        oneWalls.append(used.wall); oneCPU.append(used.cpu)
    }
    let one = (oneWalls.sorted()[2], oneCPU.sorted()[2])
    // A burst: 200 clips changed at once (a classify run's batch, a sweep).
    for n in 0..<200 { let i = (n * 97) % records.count; records[i].classification?.tags.append("burst\(n)") }
    let before = Usage.now()
    #if FG_LAZY
    catalog.update(records, changed: nil)
    #else
    catalog = SearchCatalog(records: records, brief: brief, reusing: catalog)
    catalog.prepareSearch()
    #endif
    vocabulary()
    let burst = Usage.now() - before
    var q = SearchQuery(); q.text = "glider"
    let hits = catalog.run(records, q, kind: .search, shots: true, order: .best, classifiedOnly: true).hits.count
    precondition(hits > 0, "the changes weren't searched")
    // The spoken search: the first one reads the transcripts' lines, the next ones don't.
    #if FG_LAZY
    let spokenBase = records.filter { ($0.library != nil || $0.origin != nil) && $0.hasTranscript }
    #else
    let spokenBase = records.filter { ($0.library != nil || $0.origin != nil) && $0.transcript != nil }
    #endif
    q.text = "the"
    let spokenFirst = measure("spoken search, first", reps: 1) { catalog.run(spokenBase, q, kind: .spoken, shots: false, order: .best, classifiedOnly: false) }
    q.text = "terminal"
    let spokenNext = measure("spoken search, next", reps: 3) { catalog.run(spokenBase, q, kind: .spoken, shots: false, order: .best, classifiedOnly: false) }
    let fp = footprint()
    print("catalog: one changed clip \(ms(one.0)) ms (cpu \(ms(one.1))), 200 at once \(ms(burst.wall)) ms (cpu \(ms(burst.cpu))); spoken first \(ms(spokenFirst.wall)) ms, next \(ms(spokenNext.wall)) ms; footprint \(String(format: "%.0f", fp.now)) MB")
    result("catalog-update", [("records", "\(records.count)"), ("one_clip_ms", ms(one.0)), ("one_clip_cpu_ms", ms(one.1)), ("burst200_ms", ms(burst.wall)),
                              ("burst200_cpu_ms", ms(burst.cpu)), ("spoken_first_ms", ms(spokenFirst.wall)), ("spoken_next_ms", ms(spokenNext.wall)),
                              ("spoken_hits", "\(spokenNext.value.hits.count)"), ("footprint_mb", String(format: "%.0f", fp.now))])
}
#endif

// MARK: Run

let done = DispatchSemaphore(value: 0)
Task.detached {
    do {
        switch command {
        case "gen": try generate()
        case "anomalies": try addAnomalies()
        case "soak": try await soak()
        case "look": try await noChangeLook()
        case "open": try open()
        case "lookup": try lookup()
        case "change": try oneChange()
        case "burst": try await burst()
        case "search": try search()
        #if FG_NEW
        case "app-open": try appOpen()
        case "catalog": try catalogUpdates()
        #endif
        default:
            print("findgood-bench gen|anomalies|soak|look|open|lookup|change|burst|search --dir <folder> [options]; see docs/PERFORMANCE.md")
        }
    } catch { print("error: \(error)") }
    done.signal()
}
done.wait()
