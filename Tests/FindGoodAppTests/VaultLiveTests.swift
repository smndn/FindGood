import XCTest
import SwiftUI
import AppKit
import Security
@testable import FindGoodKit
@testable import FindGoodApp

/// The real vault services driving the pages, on temporary folders only: a library made and set up for the vault, a
/// trip sent into an `IngestReceiver` through `LocalUploadEndpoint` until every recording is Safe to clear, and the
/// empty, no-base states. Never a real drive, the network, Google Drive or Good Junk. With `FINDGOOD_SNAPSHOT_DIR` set,
/// the pages are drawn too.
@MainActor
final class VaultLiveTests: XCTestCase {
    private var temp: URL!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() async throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-vault-live-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        suite = "findgood.vault-live-tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: temp)
        defaults.removePersistentDomain(forName: suite)
    }

    // MARK: Drawing

    private func render<V: View>(_ name: String, width: CGFloat, height: CGFloat, @ViewBuilder _ view: () -> V) throws {
        guard let path = ProcessInfo.processInfo.environment["FINDGOOD_SNAPSHOT_DIR"], !path.isEmpty else { return }
        let out = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let root = view().frame(width: width, height: height).background(Tone.paper).environment(\.colorScheme, .light).tint(Tone.blue)
        let host = NSHostingView(rootView: root)
        let size = NSSize(width: width, height: height)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("\(name)-light.png"))
    }

    private func wait(_ seconds: Double = 30, until done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            guard Date() < end else { XCTFail("Timed out"); return }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    // MARK: Libraries

    private func live(_ folders: [VaultLibraryFolder]) -> (VaultLibrariesModel, VaultLibrariesLive) {
        var inputs = VaultLibrariesInputs()
        inputs.folders = { folders }
        inputs.defaults = defaults
        inputs.fetched = temp.appendingPathComponent("Fetched", isDirectory: true)
        let source = VaultLibrariesLive(inputs: inputs)
        return (VaultLibrariesModel(source: source), source)
    }

    /// A B-roll library from before the vault: one clip in its catalog, no `library.json`.
    private func oldLibrary() throws -> (Library, ClipRecord) {
        let root = temp.appendingPathComponent("B-Roll", isDirectory: true)
        let library = Library(root: root)
        try library.prepare()
        let record = ClipRecord(id: "fg1-0123456789abcdef01234567",
                                source: .init(root: temp.appendingPathComponent("Archive").path, relativePath: "MAY-26/BOM-KUL-ADL/X4/VID_0001.mp4",
                                              byteSize: 2_100_000_000, modified: Date(timeIntervalSince1970: 1_778_000_000)))
        try library.save(record, sidecar: false)
        return (library, record)
    }

    func testLibrariesReadWithoutWritingThenSetUpAndRename() async throws {
        let (library, _) = try oldLibrary()
        let (model, source) = live([VaultLibraryFolder(root: library.root, kind: .broll, records: nil, chosen: true)])
        await source.settle()

        let card = try XCTUnwrap(model.libraries.first)
        XCTAssertEqual(card.kind, .ownFootage)
        XCTAssertEqual(card.total?.count, 1)
        XCTAssertTrue(card.needsSetUp, "A library from before the vault offers Set Up for the Vault")
        XCTAssertEqual(card.locations.first?.pillText, "\(card.locations.first!.location.name) · master")
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.infoURL.path), "Reading a library never writes to it")
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.locationsURL.path))

        await model.setUp(card.id)
        await source.settle()
        XCTAssertNil(model.problem)
        let info = try XCTUnwrap(library.info())
        XCTAssertNotNil(info.id)
        XCTAssertFalse(try library.locations().locations.isEmpty)
        let set = try XCTUnwrap(model.libraries.first)
        XCTAssertEqual(set.id, info.id)
        XCTAssertFalse(set.needsSetUp)
        XCTAssertNil(try library.locations().master, "A B-roll library without a known archive stays a mirror, never an add-only master")
        XCTAssertEqual(try library.locations().location(of: library)?.role, .mirror)

        await model.rename(set.id, to: "Flight Formula B-roll")
        await source.settle()
        let renamed = try XCTUnwrap(model.libraries.first)
        XCTAssertEqual(renamed.name, "Flight Formula B-roll")
        XCTAssertEqual(renamed.formerNames, ["B-Roll"])
        XCTAssertEqual(library.info()?.id, info.id, "Renaming keeps the permanent id")

        try render("live-libraries", width: 560, height: 700) { VaultLibrariesSettings(model: model, expanded: Set(model.libraries.map(\.id))) }
    }

    func testNewLibraryWritesIdentityBriefAndLocations() async throws {
        let (model, source) = live([])
        await source.settle()
        XCTAssertTrue(model.libraries.isEmpty)
        try render("live-libraries-empty", width: 560, height: 560) { VaultLibrariesSettings(model: model) }

        var draft = NewLibraryDraft()
        draft.kind = .foundOnline
        draft.name = "Tech Overlay"
        draft.org = "Simon Dean (Tech)"
        draft.masterPath = temp.appendingPathComponent("Tech Overlay").path
        draft.brief = BriefDrafter.draft(words: BriefPresets.tech.words, preset: .tech)
        await model.create(draft)
        await source.settle()
        XCTAssertNil(model.problem)

        let library = Library(root: URL(fileURLWithPath: draft.masterPath))
        let info = try XCTUnwrap(library.info())
        XCTAssertEqual(info.kind, .overlay)
        XCTAssertEqual(info.org?.name, "Simon Dean (Tech)")
        XCTAssertTrue(VaultID.isValid(info.id ?? "", prefix: "lib"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.briefURL.path))
        XCTAssertEqual(try library.locations().master?.root, library.root.standardizedFileURL.path)
        XCTAssertEqual(defaults.stringArray(forKey: VaultLibrariesLive.foldersKey), [library.root.standardizedFileURL.path])
        XCTAssertEqual(source.suggestedOrganisation, "Simon Dean (Tech)")
        let card = try XCTUnwrap(model.libraries.first)
        XCTAssertEqual(card.name, "Tech Overlay")
        XCTAssertEqual(card.kind, .foundOnline)
        XCTAssertFalse(card.needsSetUp)
    }

    /// A travel drive's library, read as the laptop reads it: its catalogue is on the drive, two changes wait in its
    /// journal (one once the base has taken the first), and one clip is only on the drive. Reading writes nothing new.
    func testTravelDriveLibraryShowsItsCatalogueWhatWaitsToSyncAndWhatIsOnlyThere() async throws {
        let raid = temp.appendingPathComponent("LocalRAID/RawFootage", isDirectory: true)
        let root = temp.appendingPathComponent("PNYSSD/FlightFormula-B-roll", isDirectory: true)
        try FileManager.default.createDirectory(at: raid, withIntermediateDirectories: true)
        let library = Library(root: root)
        try library.prepare()
        _ = try library.label(.broll, name: "Flight Formula B-roll")
        let master = VaultLocation(name: "LocalRAID", kind: .volume, role: .master, root: raid.path, addOnly: true)
        let mirror = VaultLocation(name: "PNYSSD", kind: .volume, role: .mirror, root: root.path)
        try library.saveLocations(LocationRegistry(locations: [master, mirror]))
        func record(_ n: Int, alsoOnTheRaid: Bool) -> ClipRecord {
            var record = ClipRecord(id: "fg1-\(n)123456789abcdef0123456",
                                    source: .init(root: raid.path, relativePath: "MAY-26/BOM-KUL-ADL/X4/VID_000\(n).mp4",
                                                  byteSize: 1_000, modified: Date(timeIntervalSince1970: 1_778_000_000)))
            let hash = String(repeating: "\(n)", count: 64)
            record.sha256 = hash
            record.locations = [ClipLocation(at: mirror.id, role: .original, sha256: hash, bytes: 1_000, verified: Date())]
            if alsoOnTheRaid { record.locations?.append(ClipLocation(at: master.id, role: .original, sha256: hash, bytes: 1_000, verified: Date())) }
            return record
        }
        try library.save(record(1, alsoOnTheRaid: false), sidecar: false)
        try library.save(record(2, alsoOnTheRaid: true), sidecar: false)
        // A clip linked to the RAID by vault-init (not SHA-256 verified yet) is on the RAID, not "only on PNYSSD".
        var unverifiedOnRaid = ClipRecord(id: "fg1-3123456789abcdef0123456",
                                          source: .init(root: raid.path, relativePath: "MAY-26/BOM-KUL-ADL/X4/VID_0003.mp4",
                                                        byteSize: 1_000, modified: Date(timeIntervalSince1970: 1_778_000_000)))
        unverifiedOnRaid.locations = [
            ClipLocation(at: mirror.id, role: .original, bytes: 1_000),
            ClipLocation(at: master.id, role: .original, bytes: 1_000)
        ]
        try library.save(unverifiedOnRaid, sidecar: false)
        XCTAssertEqual(LibraryWords.spoken("SimonBot’s Mac Studio", kind: .base), "SimonBot’s Mac Studio")
        XCTAssertEqual(LibraryWords.spoken("Studio", kind: .base), "the Studio")
        let journal = MirrorJournal(library: library, deviceId: "dev_laptop")
        _ = try journal.append(libraryId: "lib_x", clipId: "fg1-1123456789abcdef0123456", baseRev: nil, op: .setRating(4))
        _ = try journal.append(libraryId: "lib_x", clipId: "fg1-2123456789abcdef0123456", baseRev: nil, op: .addTags(["A380"]))

        var inputs = VaultLibrariesInputs()
        inputs.folders = { [VaultLibraryFolder(root: root, kind: .broll, records: nil, chosen: true)] }
        inputs.defaults = defaults
        inputs.base = { PairedBase(url: URL(string: "http://studio.tail2b4c.ts.net:7788")!, name: "Studio") }
        let source = VaultLibrariesLive(inputs: inputs)
        let model = VaultLibrariesModel(source: source)
        await source.settle()
        let shown = try XCTUnwrap(model.libraries.first)
        XCTAssertEqual(model.thisMac.role, .travelMac(base: "Studio", reachable: false))
        XCTAssertEqual(shown.catalogue?.path, root.standardizedFileURL.path)
        XCTAssertEqual(shown.catalogue?.online, true)
        XCTAssertEqual(shown.pendingSync, 2)
        XCTAssertEqual(shown.onlyOnMirror, 1)
        XCTAssertEqual(model.map.place(.travelMirror)?.notes.first?.text, "2 changes on PNYSSD waiting to sync to the Studio.")

        _ = try journal.acknowledge(seq: 1)
        source.refresh()
        await source.settle()
        XCTAssertEqual(model.libraries.first?.pendingSync, 1)
        try render("live-travel-libraries", width: 560, height: 900) { VaultLibrariesSettings(model: model, expanded: Set(model.libraries.map(\.id))) }
    }

    func testWhereIsFromTheClipsLocations() async throws {
        let (library, record) = try oldLibrary()
        let (model, source) = live([VaultLibraryFolder(root: library.root, kind: .broll, records: nil, chosen: true)])
        await source.settle()
        // A clip from before the vault has no locations: no panel.
        XCTAssertNil(source.whereIs(record, section: nil))

        await model.setUp(try XCTUnwrap(model.libraries.first).id)
        await source.settle()
        let here = try XCTUnwrap(try library.locations().locations.first)
        let file = library.root.appendingPathComponent(record.source.relativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not really a video".utf8).write(to: file)
        var located = record
        located.locations = [ClipLocation(at: here.id, role: .original)]
        let found = try XCTUnwrap(source.whereIs(located, section: 2...4))
        XCTAssertTrue(found.isHere)
        XCTAssertEqual(found.routes.routes.first?.kind, .local)
        XCTAssertEqual(found.routes.routes.first?.address, file.path)
        try render("live-where-here", width: 380, height: 120) { VaultClipWhere(record: located, model: model) }
    }

    // MARK: Ingest

    /// A trip folder: an Insta360 recording (lens file + preview) and an iPhone video with its edits.
    private func trip() throws -> URL {
        let root = temp.appendingPathComponent("Trip SSD/MAY-26/BOM-KUL-ADL", isDirectory: true)
        let files = ["X4/VID_20260512_101233_00_004.insv": 300_000, "X4/LRV_20260512_101233_01_004.lrv": 40_000,
                     "iPhone/IMG_7513.MOV": 250_000, "iPhone/IMG_7513.AAE": 900]
        for (path, size) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ path.count) }).write(to: url)
        }
        return root
    }

    func testTripSentToALocalBaseIsSafeToClear() async throws {
        let folder = try trip()
        let master = temp.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        try FileManager.default.createDirectory(at: master, withIntermediateDirectories: true)
        let receiver = IngestReceiver(masterRoot: master, libraryId: "lib_test", locationId: "loc_test")
        let service = VaultIngestLive(
            destination: { .init(endpoint: LocalUploadEndpoint(receiver: receiver), name: "Studio", route: "on this network", client: nil) },
            stateURL: temp.appendingPathComponent("queue/queue.json"),
            clearance: ClearanceBook(folder: temp.appendingPathComponent("receipts", isDirectory: true)),
            deviceId: { "dev_test" }, watchConnection: false)
        let model = VaultIngestModel(service: service)
        model.open(folder)
        try await wait { (model.trip?.count ?? 0) > 0 && model.trip?.safe == model.trip?.count }

        let trip = try XCTUnwrap(model.trip)
        XCTAssertEqual(trip.name, "MAY-26 · BOM-KUL-ADL")
        XCTAssertEqual(trip.count, 2)
        XCTAssertEqual(Set(trip.cameras.map(\.name)), ["Insta360 X4", "iPhone"])
        XCTAssertEqual(model.transfer.phase, .done)
        XCTAssertNotNil(trip.bundles.first?.receipt)
        XCTAssertTrue(FileManager.default.fileExists(atPath: master.appendingPathComponent("MAY-26/BOM-KUL-ADL/X4/VID_20260512_101233_00_004.insv").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: master.appendingPathComponent("MAY-26/BOM-KUL-ADL/iPhone/IMG_7513.AAE").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("iPhone/IMG_7513.MOV").path), "Nothing is cleared for you")

        // Dropped again: nothing is queued or filed twice.
        model.open(folder)
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: master.appendingPathComponent("MAY-26/BOM-KUL-ADL/iPhone/IMG_7513 2.MOV").path))
        XCTAssertEqual(model.trip?.safe, 2)

        let backup = VaultBackupModel(service: VaultBackupFixture(.notInstalled))
        try render("live-ingest-safe", width: 1440, height: 860) { VaultIngestPage(model: model, backup: backup) }
    }

    /// Round 4, L4: the Keychain can't give the receipts key right now (locked, access refused): the Ingest page says so,
    /// nothing is Safe to clear, and nothing kept is written over; once it reads again, the receipts count. Never the
    /// real Keychain (a store in memory that fails on purpose).
    func testAnUnreadableReceiptsKeyIsShownNotASilentEmptyBook() async throws {
        let folder = try trip()
        let master = temp.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        try FileManager.default.createDirectory(at: master, withIntermediateDirectories: true)
        let receiver = IngestReceiver(masterRoot: master, libraryId: "lib_test", locationId: "loc_test")
        let secrets = VaultMemorySecrets()
        secrets.receiptsKeyProblem = "FindGood can't read its key for arrival receipts in the Keychain right now (locked)."
        let link = VaultLink(defaults: defaults, secrets: secrets)
        let book = link.clearanceBook(folder: temp.appendingPathComponent("receipts", isDirectory: true))
        XCTAssertEqual(book.problem, secrets.receiptsKeyProblem)
        let service = VaultIngestLive(
            destination: { .init(endpoint: LocalUploadEndpoint(receiver: receiver), name: "Studio", route: "on this network", client: nil) },
            stateURL: temp.appendingPathComponent("queue/queue.json"), clearance: book, deviceId: { "dev_test" }, watchConnection: false)
        let model = VaultIngestModel(service: service)
        model.open(folder)
        try await wait { model.trip?.note == secrets.receiptsKeyProblem && model.transfer.phase == .attention(secrets.receiptsKeyProblem!) }
        XCTAssertEqual(model.trip?.safe, 0, "Safe to clear without a way to check the receipts")
        XCTAssertTrue(((try? FileManager.default.contentsOfDirectory(atPath: book.folder.path)) ?? []).isEmpty, "a receipt was written without the key")

        // The Keychain reads again: the receipts the base signed meanwhile are kept and count, and the page says no more.
        secrets.receiptsKeyProblem = nil
        try await wait { book.problem == nil }
        XCTAssertFalse(((try? FileManager.default.contentsOfDirectory(atPath: book.folder.path)) ?? []).isEmpty, "the receipts that came meanwhile weren't kept")
        model.service.refresh()
        try await wait { (model.trip?.count ?? 0) > 0 && model.trip?.safe == model.trip?.count }
        XCTAssertFalse(model.trip?.note?.contains("Keychain") ?? false, model.trip?.note ?? "")
    }

    /// Only "not in the Keychain at all" makes a new receipts key; a locked keychain, a refusal or a damaged item never
    /// replaces it (that would void every receipt kept).
    func testOnlyAMissingReceiptsKeyIsMadeAgain() {
        XCTAssertEqual(VaultKeychain.receiptsKeyRead(status: errSecItemNotFound, data: nil), .missing)
        let key = Data(repeating: 3, count: 32)
        XCTAssertEqual(VaultKeychain.receiptsKeyRead(status: errSecSuccess, data: key), .found(key))
        for status in [errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled, errSecNotAvailable] {
            XCTAssertNotNil(VaultKeychain.receiptsKeyRead(status: status, data: nil).failure, "status \(status) made a new key")
        }
        XCTAssertNotNil(VaultKeychain.receiptsKeyRead(status: errSecSuccess, data: Data(count: 5)).failure)
    }

    /// The screen uses the kit's one rule (`ClearanceBook.status`): a recording whose card file changed or went after
    /// it was hashed and sent is never shown Safe to clear, receipt or not.
    func testCardFileChangedOrRemovedAfterSendingIsNotSafeToClear() async throws {
        let folder = try trip()
        let master = temp.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        try FileManager.default.createDirectory(at: master, withIntermediateDirectories: true)
        let receiver = IngestReceiver(masterRoot: master, libraryId: "lib_test", locationId: "loc_test")
        let service = VaultIngestLive(
            destination: { .init(endpoint: LocalUploadEndpoint(receiver: receiver), name: "Studio", route: "on this network", client: nil) },
            stateURL: temp.appendingPathComponent("queue/queue.json"),
            clearance: ClearanceBook(folder: temp.appendingPathComponent("receipts", isDirectory: true)),
            deviceId: { "dev_test" }, watchConnection: false)
        let model = VaultIngestModel(service: service)
        model.open(folder)
        try await wait { (model.trip?.count ?? 0) == 2 && model.trip?.safe == 2 }

        // The iPhone video rewritten in place (same size, new date); the Insta360 preview gone from the card.
        let video = folder.appendingPathComponent("iPhone/IMG_7513.MOV")
        try Data(repeating: 7, count: 250_000).write(to: video)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: video.path)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("X4/LRV_20260512_101233_01_004.lrv"))

        // Dropped again: the page asks again (the trip cleared first so the wait sees the new answer, not the old).
        model.trip = nil
        model.open(folder)
        try await wait { (model.trip?.count ?? 0) == 2 && model.trip?.bundles.allSatisfy { $0.state != .waiting } == true }
        let trip = try XCTUnwrap(model.trip)
        XCTAssertEqual(trip.safe, 0, "\(trip.bundles.map { "\($0.id): \($0.state)" })")
        let iphone = try XCTUnwrap(trip.bundles.first { $0.kind == .iphone })
        XCTAssertTrue(iphone.state.isProblem, "changed since it was sent: \(iphone.state)")
        let x4 = try XCTUnwrap(trip.bundles.first { $0.kind == .insta360 })
        XCTAssertEqual(x4.state, .arrived, "a file gone from the card can't be compared")
        XCTAssertNotEqual(model.transfer.phase, .done)
    }

    func testNoBaseListsTheTripAndSendsNothing() async throws {
        let folder = try trip()
        let state = temp.appendingPathComponent("queue/queue.json")
        let service = VaultIngestLive(destination: { nil }, stateURL: state,
                                      clearance: ClearanceBook(folder: temp.appendingPathComponent("receipts", isDirectory: true)),
                                      deviceId: { "dev_test" }, watchConnection: false)
        let model = VaultIngestModel(service: service)
        XCTAssertEqual(model.transfer.phase, .idle)
        model.open(folder)
        try await wait { model.transfer.phase == .noBase }
        XCTAssertEqual(model.trip?.count, 2)
        XCTAssertTrue(model.trip?.bundles.allSatisfy { $0.state == .waiting } ?? false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.path), "Nothing queued without a base")
        try render("live-ingest-no-base", width: 1440, height: 860) {
            VaultIngestPage(model: model, backup: VaultBackupModel(service: VaultBackupFixture(.notInstalled)))
        }
    }

    // MARK: Words

    func testTripAndCameraWords() {
        XCTAssertEqual(VaultIngestLive.trip("may-26 · mel-mle"), TripName(month: "MAY-26", route: "MEL-MLE"))
        XCTAssertEqual(VaultIngestLive.trip("MAY-26 / BOM KUL ADL"), TripName(month: "MAY-26", route: "BOM-KUL-ADL"))
        XCTAssertNil(VaultIngestLive.trip("holiday"))
        XCTAssertEqual(VaultIngestLive.cameraName(folder: "X4", kind: .insta360), "Insta360 X4")
        XCTAssertEqual(VaultIngestLive.cameraName(folder: "DJI_Mini", kind: .dji), "DJI_Mini")
        XCTAssertEqual(VaultIngestLive.cameraName(folder: "", kind: .iphone), "iPhone")
        XCTAssertEqual(VaultLink.baseURL("studio.local")?.absoluteString, "http://studio.local:7788")
        XCTAssertEqual(VaultLink.baseURL("https://studio.tail2b4c.ts.net:9000/x")?.absoluteString, "https://studio.tail2b4c.ts.net:9000")
        XCTAssertEqual(VaultLink.route(URL(string: "http://100.101.2.3:7788")!), "over Tailscale")
        XCTAssertEqual(VaultLink.route(URL(string: "http://192.168.1.20:7788")!), "on this network")
        XCTAssertEqual(VaultBaseLive.label("simons-mac-studio.tail2b4c.ts.net"), "Over Tailscale")
    }

    func testBackupProgressPhases() {
        let night = Calendar.current.date(bySettingHour: 2, minute: 0, second: 0, of: Date())!
        let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
        let status = BackupStatus(locationId: "loc_x", filesTotal: 10, filesBackedUp: 3, bytesTotal: 1_000, bytesBackedUp: 300)
        var active = status; active.running = true
        XCTAssertEqual(VaultBackupLive.progress(active, schedule: .overnight, kitSchedule: .overnight, remote: "r", folders: ["RawFootage"], now: night).phase, .running)
        XCTAssertEqual(VaultBackupLive.progress(status, schedule: .overnight, kitSchedule: .overnight, remote: "r", folders: ["RawFootage"], now: night).phase, .idle)
        XCTAssertEqual(VaultBackupLive.progress(status, schedule: .overnight, kitSchedule: .overnight, remote: "r", folders: ["RawFootage"], now: noon).phase,
                       .waitingForWindow("11 pm"))
        var paused = status; paused.paused = true
        XCTAssertEqual(VaultBackupLive.progress(paused, schedule: .anyTime, kitSchedule: nil, remote: "r", folders: [], now: noon).phase, .paused)
        var done = status; done.bytesBackedUp = 1_000
        XCTAssertEqual(VaultBackupLive.progress(done, schedule: .anyTime, kitSchedule: nil, remote: "r", folders: [], now: noon).phase, .caughtUp)
    }

    func testBackupPageShowsBackingUpOnlyWhileRunning() {
        let night = Calendar.current.date(bySettingHour: 2, minute: 0, second: 0, of: Date())!
        let idle = BackupStatus(locationId: "loc_x", filesTotal: 10, filesBackedUp: 3, bytesTotal: 1_000, bytesBackedUp: 300, running: false)
        let idleProgress = VaultBackupLive.progress(idle, schedule: .overnight, kitSchedule: .overnight, remote: "r", folders: ["RawFootage"], now: night)
        XCTAssertNotEqual(idleProgress.phase, .running, "Must not claim Backing up when no run is active")
        XCTAssertFalse(idleProgress.headline.lowercased().contains("backing up"), "Headline must not say Backing up while idle: \(idleProgress.headline)")

        var active = idle; active.running = true
        let activeProgress = VaultBackupLive.progress(active, schedule: .overnight, kitSchedule: .overnight, remote: "r", folders: ["RawFootage"], now: night)
        XCTAssertEqual(activeProgress.phase, .running)
        XCTAssertTrue(activeProgress.headline.hasPrefix("Backing up"))

        var broken = idle; broken.lastProblem = "Google Drive didn't answer."
        let brokenProgress = VaultBackupLive.progress(broken, schedule: .overnight, kitSchedule: .overnight, remote: "r", folders: ["RawFootage"], now: night)
        XCTAssertNotEqual(brokenProgress.phase, .running)
        XCTAssertEqual(brokenProgress.headline, "Google Drive didn't answer.")
    }

    func testSetUpForTheVaultNeverMakesTravelBrollCopyIntoAMaster() async throws {
        let (library, _) = try oldLibrary()
        // No archive folder (e.g. a travel SSD copy on a laptop): Set Up must leave it as a mirror, never an add-only master.
        let (model, source) = live([VaultLibraryFolder(root: library.root, kind: .broll, records: nil, chosen: true, master: nil)])
        await source.settle()
        let card = try XCTUnwrap(model.libraries.first)

        await model.setUp(card.id)
        await source.settle()
        XCTAssertNil(model.problem)
        let registry = try library.locations()
        XCTAssertNil(registry.master, "A B-roll copy without an archive folder must never become an add-only master")
        let here = try XCTUnwrap(registry.location(of: library))
        XCTAssertEqual(here.role, .mirror)
        XCTAssertFalse(here.addOnly)

        // Setting up B-roll with a confirmed archive registers the archive as add-only master and keeps library as mirror.
        let broll2 = Library(root: temp.appendingPathComponent("B-Roll-2", isDirectory: true))
        try broll2.label(.broll, name: "B-Roll 2")
        let archive = temp.appendingPathComponent("LocalRAID/RawFootage", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let (model2, source2) = live([VaultLibraryFolder(root: broll2.root, kind: .broll, records: nil, chosen: true, master: archive)])
        await source2.settle()
        let card2 = try XCTUnwrap(model2.libraries.first)
        XCTAssertEqual(card2.setUpMasterPath, archive.standardizedFileURL.path)

        // Refuses a master equal to library, inside library, or containing .findgood.
        await model2.setUp(card2.id, master: broll2.root.path)
        XCTAssertNotNil(model2.problem)
        model2.problem = nil
        let nested = broll2.root.appendingPathComponent("Nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        await model2.setUp(card2.id, master: nested.path)
        XCTAssertNotNil(model2.problem)
        model2.problem = nil
        await model2.setUp(card2.id, master: library.root.path)
        XCTAssertNotNil(model2.problem)
        model2.problem = nil

        // Valid archive succeeds.
        await model2.setUp(card2.id, master: archive.path)
        await source2.settle()
        XCTAssertNil(model2.problem)
        let reg2 = try broll2.locations()
        XCTAssertEqual(reg2.master?.root, archive.standardizedFileURL.path)
        XCTAssertEqual(reg2.master?.addOnly, true)
        XCTAssertEqual(reg2.location(of: broll2)?.role, .mirror)

        // Overlay library becomes its own master (not add-only).
        let overlay = Library(root: temp.appendingPathComponent("Overlay", isDirectory: true))
        try overlay.label(.overlay, name: "Overlay")
        let (model3, source3) = live([VaultLibraryFolder(root: overlay.root, kind: .overlay, records: nil, chosen: true)])
        await source3.settle()
        let card3 = try XCTUnwrap(model3.libraries.first)
        await model3.setUp(card3.id, master: nil)
        await source3.settle()
        XCTAssertNil(model3.problem)
        XCTAssertEqual(try overlay.locations().master?.root, overlay.root.standardizedFileURL.path)
        XCTAssertEqual(try overlay.locations().master?.addOnly, false)
    }

    func testNeedsALookLoadsAndResolvesInLibrariesModel() async throws {
        let (library, record) = try oldLibrary()
        let info = try library.label(.broll, name: "Flight Formula B-roll")
        try library.saveLocations(LocationRegistry(locations: [
            VaultLocation(name: "Travel SSD", kind: .volume, role: .mirror, root: library.root.path)
        ]))
        let stamp = VaultStamp(ms: 1_778_000_000_000, counter: 1, device: "dev_laptop")
        try FileIO.writeAtomically(try FileIO.encoder.encode(NeedsALookList(items: [
            NeedsALookItem(id: "nal_app1", libraryId: info.id ?? "", clipId: record.id, field: .rating,
                           masterValue: "3", mirrorValue: "5", fromDevice: "dev_laptop",
                           entrySeq: 1, entryStamp: stamp, entryBaseRev: 0, masterRev: 1,
                           reason: "Rated 3 on base, 5 on laptop.")
        ])), to: VaultNeedsALook.needsALookURL(in: library))
        try FileIO.writeAtomically(try FileIO.encoder.encode(PendingDeleteList(requests: [
            DeleteRequest(id: "del_app1", libraryId: info.id ?? "", clipId: record.id, fromDevice: "dev_laptop",
                          entrySeq: 2, stamp: stamp, reason: "Shaky shot")
        ])), to: VaultNeedsALook.pendingDeletesURL(in: library))

        let (model, source) = live([VaultLibraryFolder(root: library.root, kind: .broll, records: nil, chosen: true)])
        await source.settle()
        let card = try XCTUnwrap(model.libraries.first)
        XCTAssertEqual(card.needsALookCount, 2)

        await model.loadNeedsALook(card.id)
        XCTAssertEqual(model.needsALook.conflicts.count, 1)
        XCTAssertEqual(model.needsALook.conflicts.first?.clipName, "VID_0001.mp4")
        XCTAssertEqual(model.needsALook.deletes.count, 1)

        await model.resolveConflict(card.id, itemId: "nal_app1", takeMirror: true)
        await model.resolveDelete(card.id, requestId: "del_app1", delete: false)
        await source.settle()
        XCTAssertTrue(model.needsALook.isEmpty)
        XCTAssertEqual(model.libraries.first?.needsALookCount, 0)
        XCTAssertEqual(try library.record(record.id)?.rating, 5)
    }
}

private extension VaultKeychain.ReceiptsKeyRead {
    var failure: String? { if case .failed(let words) = self { words } else { nil } }
}
