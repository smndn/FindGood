import XCTest
import Foundation
@testable import FindGoodKit

/// Review round 2, the home base's side (journal, change feed, resolve, revision counter): N4, N5, N6, N9, N12, N13,
/// N17. Temporary folders only; servers on 127.0.0.1 ephemeral ports, stopped after each test.
final class VaultBaseSafetyTests: XCTestCase {
    var root: URL!
    let session = URLSession(configuration: .ephemeral)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("vault-base-safety-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        LibraryStore.shared.forget()
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: Helpers

    func library(_ name: String, kind: LibraryInfo.Kind = .broll) throws -> Library {
        let library = Library(root: root.appendingPathComponent(name, isDirectory: true))
        try library.label(kind, name: name)
        return library
    }

    func entry(_ seq: Int, _ clipId: String, lib: String, baseRev: Int? = nil, ms: Int64 = 1_000, device: String = "dev_m", _ op: JournalEntry.Op) -> JournalEntry {
        JournalEntry(seq: seq, stamp: VaultStamp(ms: ms, counter: 0, device: device), libraryId: lib, clipId: clipId, baseRev: baseRev, op: op)
    }

    func token(_ name: String, _ scopes: [VaultScope]) -> VaultTokens.Token {
        VaultTokens.Token(id: VaultID.make("tok"), name: name, scopes: scopes, hash: String(repeating: "0", count: 64), created: Date())
    }

    func configuration(_ libraries: [Library], tokens: VaultTokens? = nil) -> VaultServer.Configuration {
        var configuration = VaultServer.Configuration(libraries: libraries, name: "Test base", version: "test", port: 0, listen: .local,
                                                      stateFolder: root.appendingPathComponent("state", isDirectory: true),
                                                      tokens: tokens ?? VaultTokens(url: root.appendingPathComponent("tokens.json")))
        configuration.routeSpeeds = RouteSpeeds(url: root.appendingPathComponent("speeds.json"))
        return configuration
    }

    @discardableResult
    func file(_ url: URL, _ text: String) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// A record for a file inside the library, kept there (a library copy), with no hash yet.
    @discardableResult
    func kept(_ library: Library, _ relative: String, bytes text: String, rating: Int? = nil) throws -> ClipRecord {
        let url = try file(library.root.appendingPathComponent(relative), text)
        let size = Int64(Data(text.utf8).count)
        var record = ClipRecord(id: try Fingerprint.id(of: url, byteSize: size),
                                source: .init(root: library.root.path, relativePath: relative, byteSize: size, modified: Date()))
        record.library = ClipRecord.LibraryCopy(relativePath: relative, copiedAt: Date())
        record.rating = rating
        try library.save(record)
        return try XCTUnwrap(try library.record(record.id))
    }

    func vaultError(_ error: Error) -> VaultError? { error as? VaultError }

    // MARK: N4. A journal's location id never becomes a path the base serves

    func testAJournalsLocationNeverBecomesAPathTheBaseServes() throws {
        let base = try library("base")
        let libraryId = try XCTUnwrap(base.info()?.id)
        let secret = try file(root.appendingPathComponent("Private/Pictures/secret.mov"), "private bytes, not in any library")
        let service = VaultService(configuration: configuration([base]))
        let applier = JournalApplier(library: base)

        // The reviewer's repro: a folder path as the location. Refused: it isn't a location id.
        let byPath = try applier.apply(entries: [
            entry(1, "fg1-planted", lib: libraryId, .addClip(ClipLocation(at: root.path, path: "Private/Pictures/secret.mov", role: .original))),
        ], from: "dev_stranger", mirrorLocationId: root.path)
        XCTAssertEqual(byPath.applied, [], "\(byPath.refused)")
        XCTAssertNil(try base.record("fg1-planted"))
        let slash = try applier.apply(entries: [
            entry(2, "fg1-planted", lib: libraryId, .addClip(ClipLocation(at: "/", path: "Users/someone/Pictures/x.heic", role: .original))),
        ], from: "dev_stranger", mirrorLocationId: "/")
        XCTAssertEqual(slash.applied, [])
        XCTAssertNil(try base.record("fg1-planted"))

        // A well-formed mirror id the base has never seen: the clip is noted (only copy, on the road), but its place is
        // no folder on the base, and the base serves nothing for it.
        let road = VaultID.make("loc")
        let noted = try applier.apply(entries: [
            entry(3, "fg1-planted", lib: libraryId, .addClip(ClipLocation(at: road, path: "Private/Pictures/secret.mov", role: .original))),
        ], from: "dev_stranger", mirrorLocationId: road)
        XCTAssertEqual(noted.applied, [3], "\(noted.refused)")
        let planted = try XCTUnwrap(try base.record("fg1-planted"))
        XCTAssertFalse(planted.source.root.hasPrefix("/"), planted.source.root)
        XCTAssertThrowsError(try service.original("fg1-planted"))
        do { _ = try service.original("fg1-planted") } catch { XCTAssertNotEqual(vaultError(error)?.status, 200) }

        // A record whose source is a folder outside the library's own places (as an older build could leave): not served.
        var elsewhere = ClipRecord(id: "fg1-elsewhere", source: .init(root: root.path, relativePath: "Private/Pictures/secret.mov", byteSize: 33, modified: Date()))
        elsewhere.rating = 2
        try base.save(elsewhere)
        XCTAssertThrowsError(try service.original("fg1-elsewhere")) { error in
            XCTAssertTrue([403, 404].contains(self.vaultError(error)?.status ?? 0), "\(error)")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: secret.path))
    }

    // MARK: N5. Only a mirror's token may post a journal

    func testATokenForFilingFootageInCantDecideRatings() async throws {
        let base = try library("base")
        let libraryId = try XCTUnwrap(base.info()?.id)
        let clip = try kept(base, "MAY-26/IMG_0001.MOV", bytes: "one", rating: 4)
        let journals = VaultJournals(appliers: [libraryId: JournalApplier(library: base)])
        let app = token("CutGood", [.read, .intake])
        let batch = VaultJournalBatch(deviceId: "dev_simons_laptop", entries: [entry(1, clip.id, lib: libraryId, baseRev: clip.rev, ms: 5_000, .setRating(1))])
        do {
            _ = try await journals.apply(batch, from: app)
            XCTFail("an intake token's journal was applied")
        } catch {
            XCTAssertEqual(vaultError(error)?.status, 403, "\(error)")
        }
        XCTAssertEqual(try base.record(clip.id)?.rating, 4)
    }

    func testTheJournalRouteNeedsMoreThanIntake() async throws {
        let base = try library("base")
        let libraryId = try XCTUnwrap(base.info()?.id)
        let clip = try kept(base, "MAY-26/IMG_0002.MOV", bytes: "two", rating: 4)
        let tokens = VaultTokens(url: root.appendingPathComponent("tokens.json"))
        var configuration = configuration([base], tokens: tokens)
        configuration.journal = VaultJournals(appliers: [libraryId: JournalApplier(library: base)], tokens: tokens)
        let server = VaultServer(configuration: configuration)
        let port = try await server.start()
        defer { server.stop() }
        let intake = try tokens.add(name: "CutGood", scopes: [.read, .preview, .original, .intake, .suggest]).secret
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/journal")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(intake)", forHTTPHeaderField: "Authorization")
        let body = try VaultJSON.encoder.encode(VaultJournalBatch(deviceId: "dev_x", entries: [entry(1, clip.id, lib: libraryId, baseRev: clip.rev, ms: 5_000, .setRating(1))]))
        let (_, response) = try await session.upload(for: request, from: body)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 403)
        XCTAssertEqual(try base.record(clip.id)?.rating, 4)
    }

    func testAMirrorTokenSpeaksForOneMacOnly() async throws {
        let base = try library("base")
        let libraryId = try XCTUnwrap(base.info()?.id)
        let clip = try kept(base, "MAY-26/IMG_0006.MOV", bytes: "six", rating: 2)
        let tokens = VaultTokens(url: root.appendingPathComponent("tokens.json"))
        let journals = VaultJournals(appliers: [libraryId: JournalApplier(library: base)], tokens: tokens)
        let laptop = try tokens.add(name: "Laptop", scopes: [.read, .mirror]).token
        let other = try tokens.add(name: "Old laptop", scopes: [.read, .mirror]).token
        let journalOf = ["dev_laptop": VaultID.make("jnl"), "dev_simons_studio": VaultID.make("jnl")]
        func rate(_ device: String, _ rating: Int, seq: Int) -> VaultJournalBatch {
            VaultJournalBatch(deviceId: device, entries: [entry(seq, clip.id, lib: libraryId, ms: 5_000 + Int64(seq), device: device, .setRating(rating))],
                              journalId: journalOf[device])
        }

        // The first journal binds the token to its Mac.
        let first = try await journals.apply(rate("dev_laptop", 3, seq: 1), from: laptop)
        XCTAssertEqual(first.applied, [1])
        XCTAssertEqual(tokens.list().first { $0.id == laptop.id }?.deviceId, "dev_laptop")
        // The same token naming another Mac: the whole batch is refused.
        do {
            _ = try await journals.apply(rate("dev_simons_studio", 1, seq: 2), from: laptop)
            XCTFail("one token spoke for two Macs")
        } catch { XCTAssertEqual(vaultError(error)?.status, 403, "\(error)") }
        // Another token naming the laptop's Mac: refused too, in words that say whose it is.
        do {
            _ = try await journals.apply(rate("dev_laptop", 1, seq: 3), from: other)
            XCTFail("a second token took the laptop's Mac")
        } catch {
            XCTAssertEqual(vaultError(error)?.status, 403)
            XCTAssertTrue(vaultError(error)?.message.contains("Laptop") == true, "\(error)")
        }
        XCTAssertEqual(try base.record(clip.id)?.rating, 3)
        // The laptop was paired again: an admin frees the old token's hold, and the new one takes the Mac.
        XCTAssertEqual(try tokens.rebindDevice("Laptop", to: nil), 1)
        let again = try await journals.apply(rate("dev_laptop", 4, seq: 4), from: other)
        XCTAssertEqual(again.applied, [4])
        XCTAssertEqual(tokens.list().first { $0.id == other.id }?.deviceId, "dev_laptop")

        // A drive named by a path or a made-up name is never bound to the token (nor used).
        for bad in ["/Volumes/SSD", "loc_ssd", "../loc"] {
            let named = try await journals.apply(VaultJournalBatch(deviceId: "dev_laptop", entries: [
                entry(10, clip.id, lib: libraryId, ms: 9_000, device: "dev_laptop", .renameLocal(from: "a.mov", to: "b.mov")),
            ], locationId: bad, journalId: VaultID.make("jnl")), from: other)
            XCTAssertEqual(named.applied ?? [], [], bad)
        }
        XCTAssertNil(tokens.list().first { $0.id == other.id }?.locationId)
        XCTAssertThrowsError(try tokens.rebind("Old laptop", to: "loc_ssd"))
    }

    func testPairingGivesTheMirrorScopeOnlyToADeviceThatAsksForIt() throws {
        let tokens = VaultTokens(url: root.appendingPathComponent("tokens.json"))
        let all: [VaultScope] = [.read, .preview, .original, .intake, .suggest, .mirror]
        // An app (CutGood) pairs with Add a Device's code and asks for nothing in particular: no mirror.
        let app = try tokens.pair(code: try tokens.makePairCode(scopes: all), deviceName: "CutGood").token
        XCTAssertEqual(app.scopes, [.read, .preview, .original, .intake, .suggest])
        XCTAssertFalse(app.allows(.mirror))
        // FindGood on a Mac asks for it by name.
        let mac = try tokens.pair(code: try tokens.makePairCode(scopes: all, kind: .device), deviceName: "Laptop", asking: all).token
        XCTAssertTrue(mac.allows(.mirror))
        // Never more than the code allows.
        let narrow = try tokens.pair(code: try tokens.makePairCode(scopes: [.read, .preview], kind: .device), deviceName: "iPad", asking: all).token
        XCTAssertEqual(narrow.scopes, [.read, .preview])
        let code = try tokens.makePairCode(scopes: [.read])
        XCTAssertThrowsError(try tokens.pair(code: code, deviceName: "x", asking: [.mirror]))
    }

    // MARK: N6. Two journals from one Mac are two journals

    func batchJSON(device: String, journal: String, seq: Int, libraryId: String, clipId: String, rating: Int, ms: Int64) -> Data {
        Data("""
        {"deviceId":"\(device)","journalId":"\(journal)","entries":[{"seq":\(seq),"stamp":{"ms":\(ms),"counter":0,"device":"\(device)"},
         "libraryId":"\(libraryId)","clipId":"\(clipId)","op":{"setRating":{"_0":\(rating)}}}]}
        """.utf8)
    }

    func testASecondJournalFromTheSameMacIsNotSwallowed() async throws {
        let base = try library("base")
        let libraryId = try XCTUnwrap(base.info()?.id)
        let clip = try kept(base, "MAY-26/IMG_0003.MOV", bytes: "three")
        let journals = VaultJournals(appliers: [libraryId: JournalApplier(library: base)])
        let me = token("Laptop", [.admin])
        // Check the batch shape this test writes by hand decodes the op it means.
        let old = try VaultJSON.decoder.decode(VaultJournalBatch.self, from: batchJSON(device: "dev_m", journal: VaultID.make("jnl"), seq: 1, libraryId: libraryId,
                                                                                         clipId: clip.id, rating: 3, ms: 1_000))
        XCTAssertEqual(old.entries.first?.op, .setRating(3))

        let first = try await journals.apply(old, from: me)
        XCTAssertEqual(first.applied, [1])
        XCTAssertEqual(try base.record(clip.id)?.rating, 3)

        // A second mirror drive on the same Mac: its own journal starts at seq 1 too.
        let other = VaultID.make("jnl")
        let second = try VaultJSON.decoder.decode(VaultJournalBatch.self, from: batchJSON(device: "dev_m", journal: other, seq: 1, libraryId: libraryId,
                                                                                            clipId: clip.id, rating: 5, ms: 9_000))
        let applied = try await journals.apply(second, from: me)
        XCTAssertEqual(applied.applied, [1], "the second journal's first entry was taken for the first's")
        XCTAssertEqual(try base.record(clip.id)?.rating, 5)
        // The same journal sent again is a duplicate.
        let again = try await journals.apply(second, from: me)
        XCTAssertEqual(again.applied ?? [], [])
        XCTAssertEqual(again.appliedThrough, 1)
    }

    func testEachMirrorJournalHasItsOwnIdAndACopyGetsANewOne() throws {
        let laptop = "dev_laptop"
        let first = MirrorJournal(directory: root.appendingPathComponent("SSD-A/.findgood/journal", isDirectory: true), deviceId: laptop)
        let second = MirrorJournal(directory: root.appendingPathComponent("SSD-B/.findgood/journal", isDirectory: true), deviceId: laptop)
        try first.append(libraryId: "lib_x", clipId: "fg1-a", baseRev: nil, op: .setRating(3))
        try second.append(libraryId: "lib_x", clipId: "fg1-a", baseRev: nil, op: .setRating(5))
        let a = try first.identity(), b = try second.identity()
        XCTAssertTrue(VaultID.isValid(a.id, prefix: "jnl"), a.id)
        XCTAssertNotEqual(a.id, b.id, "two drives' journals on one Mac share an id")
        XCTAssertFalse(a.continuesDevice)
        // The same journal opened again keeps its id.
        XCTAssertEqual(try MirrorJournal(directory: first.journalURL.deletingLastPathComponent(), deviceId: laptop).identity(), a)
        // A copy of the drive's folder (Migration Assistant, a cloned SSD) is a journal of its own.
        let copy = root.appendingPathComponent("NewMac/.findgood/journal", isDirectory: true)
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: first.journalURL.deletingLastPathComponent(), to: copy)
        let copied = try MirrorJournal(directory: copy, deviceId: laptop)
        XCTAssertNotEqual(try copied.identity().id, a.id)
        XCTAssertEqual(try copied.cursor().acknowledgedSeq, try first.cursor().acknowledgedSeq)
        // A journal from before ids gets one, marked as carrying on from the device's old seqs.
        let old = root.appendingPathComponent("OldSSD/.findgood/journal", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try FileIO.encoder.encode(JournalCursor(deviceId: laptop, acknowledgedSeq: 2)).write(to: old.appendingPathComponent("\(laptop).cursor.json"))
        let legacy = try MirrorJournal(directory: old, deviceId: laptop).identity()
        XCTAssertTrue(legacy.continuesDevice)
        XCTAssertEqual(try MirrorJournal(directory: old, deviceId: laptop).identity(), legacy)
    }

    func testOldPerDeviceSeqsCarryOverToTheJournalTheyCameFromOnly() async throws {
        let base = try library("base")
        let libraryId = try XCTUnwrap(base.info()?.id)
        let clip = try kept(base, "MAY-26/IMG_0007.MOV", bytes: "seven", rating: 1)
        // What an applier from before journal ids left: seqs 1 and 2 from dev_m.
        try FileManager.default.createDirectory(at: base.workspace.appendingPathComponent("mirror"), withIntermediateDirectories: true)
        try Data(#"{"schema":"findgood.applier-state.v1","appliedSeqs":{"dev_m":[1,2]},"acknowledgedSeq":{"dev_m":2},"clips":{}}"#.utf8)
            .write(to: base.workspace.appendingPathComponent("mirror/applier-state.json"))
        let journals = VaultJournals(appliers: [libraryId: JournalApplier(library: base)])
        let me = token("Laptop", [.mirror])
        let legacy = VaultID.make("jnl"), fresh = VaultID.make("jnl")
        var clock: Int64 = 10_000
        func rate(_ seq: Int, _ rating: Int, journal: String, continues: Bool) -> VaultJournalBatch {
            clock += 1_000
            return VaultJournalBatch(deviceId: "dev_m", entries: [entry(seq, clip.id, lib: libraryId, ms: clock, .setRating(rating))],
                                     journalId: journal, continuesDevice: continues)
        }
        // The old journal, now with an id, sends seq 2 again (its answer was lost) and then 3. The old per-device
        // numbers may have been another drive's, so 2 is applied again (harmless: the merges are stamped).
        let resent = try await journals.apply(rate(2, 2, journal: legacy, continues: true), from: me)
        XCTAssertEqual(resent.applied ?? [], [2])
        XCTAssertEqual(resent.appliedThrough, 2)
        let next = try await journals.apply(rate(3, 3, journal: legacy, continues: true), from: me)
        XCTAssertEqual(next.applied, [3])
        // A second drive's journal on the same Mac starts at 1, and is taken.
        let other = try await journals.apply(rate(1, 4, journal: fresh, continues: false), from: me)
        XCTAssertEqual(other.applied, [1])
        XCTAssertEqual(try base.record(clip.id)?.rating, 4)
        // No journal id: refused, in words.
        do {
            _ = try await journals.apply(VaultJournalBatch(deviceId: "dev_m", entries: [entry(9, clip.id, lib: libraryId, .setRating(5))]), from: me)
            XCTFail("a batch with no journal id was taken")
        } catch { XCTAssertEqual(vaultError(error)?.status, 400) }
    }

    // MARK: N9. The change feed never skips a revision

    func testTheChangeFeedNeverSkipsARevisionWhileWritersRace() async throws {
        let base = try library("base")
        try base.claimRevisions()
        let service = VaultService(configuration: configuration([base]))
        let count = 120
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        let writers = DispatchGroup()
        for w in 0..<4 {
            writers.enter()
            DispatchQueue.global().async {
                defer { writers.leave() }
                for i in 0..<(count / 4) {
                    let record = ClipRecord(id: "fg1-race-\(w)-\(i)", source: .init(root: base.root.path, relativePath: "r/\(w)-\(i).mov", byteSize: 1, modified: date))
                    try? base.write(record, sidecar: false)
                }
            }
        }
        var seen = Set<String>(), since = 0
        let deadline = Date().addingTimeInterval(60)
        repeat {
            let page = try service.changes(since: since, limit: 5000)
            for change in page.changes { seen.insert(change.clipId) }
            since = page.rev
        } while writers.wait(timeout: .now()) == .timedOut && Date() < deadline
        // Once the writers are done, one more ask from where the feed said to carry on.
        let last = try service.changes(since: since, limit: 5000)
        for change in last.changes { seen.insert(change.clipId) }
        XCTAssertEqual(seen.count, count, "the feed moved past revisions it never sent")
    }

    /// The race made certain: a save has written the counter and not yet its record when a mirror asks. The feed waits
    /// for it (or leaves it for next time), and never says it has sent a revision it hasn't.
    func testTheFeedWaitsForASaveThatHasTakenItsNumberButNotWrittenItsRecord() throws {
        let base = try library("base")
        try base.claimRevisions()
        let service = VaultService(configuration: configuration([base]))
        let start = try service.changes(since: 0, limit: 100).rev
        let taken = DispatchSemaphore(value: 0)
        let root = base.root
        Library.counterWritten = { library, _ in
            guard library.root == root else { return }
            taken.signal()
            Thread.sleep(forTimeInterval: 0.4)
        }
        defer { Library.counterWritten = nil }
        let written = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            let late = ClipRecord(id: "fg1-late", source: .init(root: root.path, relativePath: "r/late.mov", byteSize: 1, modified: Date()))
            _ = try? base.write(late, sidecar: false)
            written.signal()
        }
        XCTAssertEqual(taken.wait(timeout: .now() + 10), .success)
        let page = try service.changes(since: start, limit: 100)
        XCTAssertEqual(written.wait(timeout: .now() + 10), .success)
        let next = try service.changes(since: page.rev, limit: 100)
        XCTAssertTrue((page.changes + next.changes).contains { $0.clipId == "fg1-late" }, "rev \(page.rev) was promised without fg1-late")
    }

    // MARK: N12. Resolve with a read token never hashes on the request path, nor writes

    func testResolveNeverHashesAnOriginalOnTheRequestPathOrWritesTheCatalogue() async throws {
        let base = try library("base")
        let clip = try kept(base, "MAY-26/IMG_0004.MOV", bytes: "four four four")
        let before = try Data(contentsOf: base.recordURL(clip.id))
        let service = VaultService(configuration: configuration([base]))
        let hash = try VaultHash.file(base.root.appendingPathComponent("MAY-26/IMG_0004.MOV")).hex
        do {
            _ = try await service.resolve(VaultResolveRequest(clipId: clip.id, sha256: hash))
            XCTFail("resolve checked a hash it didn't have")
        } catch {
            XCTAssertEqual(vaultError(error)?.code, "not_checked_yet", "\(error)")
        }
        XCTAssertEqual(try Data(contentsOf: base.recordURL(clip.id)), before, "a reader's call wrote the catalogue")

        // The base checks it in the background, and writes what it learns itself; then the hash decides.
        service.verifier.waitUntilIdle()
        XCTAssertEqual(try base.record(clip.id)?.sha256, hash)
        let routes = try await service.resolve(VaultResolveRequest(clipId: clip.id, sha256: hash))
        XCTAssertFalse(routes.routes.isEmpty)
        do {
            _ = try await service.resolve(VaultResolveRequest(clipId: clip.id, sha256: String(repeating: "a", count: 64)))
            XCTFail("a different file's hash was taken")
        } catch { XCTAssertEqual(vaultError(error)?.code, "conflict") }
    }

    func testTheBackgroundCheckTakesOneFileAtATimeAndAFewAtMost() throws {
        let verifier = VaultVerifier(maxWaiting: 2, pause: 0)
        final class Count: @unchecked Sendable {
            let lock = NSLock()
            var now = 0, most = 0, done: [String] = []
        }
        let count = Count()
        verifier.work = { id in
            count.lock.withLock { count.now += 1; count.most = max(count.most, count.now) }
            Thread.sleep(forTimeInterval: 0.2)
            count.lock.withLock { count.now -= 1; count.done.append(id) }
            return nil
        }
        XCTAssertTrue(verifier.ask("fg1-one"))
        XCTAssertTrue(verifier.ask("fg1-two"))
        XCTAssertTrue(verifier.ask("fg1-two"), "asking again for one waiting is fine")
        XCTAssertFalse(verifier.ask("fg1-three"), "past the most waiting, the caller is told to ask later")
        verifier.waitUntilIdle()
        XCTAssertEqual(count.most, 1, "two files were read at once")
        XCTAssertEqual(count.done, ["fg1-one", "fg1-two"])
        XCTAssertTrue(verifier.ask("fg1-three"), "room again once they're done")
        verifier.waitUntilIdle()
    }

    // MARK: N13. Every read-modify-write of a record goes through the catalogue lock

    func testAMergeKeepsWhatOthersSavedAndTakesOnlyWhatThisWriterChanged() throws {
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        var read = ClipRecord(id: "fg1-merge", source: .init(root: "/m", relativePath: "a.mov", byteSize: 10, modified: date))
        read.classification = ClipRecord.Classification(tier: .likely, kind: .bRoll, confidence: 0.5, description: "old", tags: ["dusk"], facets: [:], quality: 3,
                                                        shot: .init(type: "wide", motion: "static", creatorInFrame: false), reason: "", model: "t", effort: nil,
                                                        briefId: "t", at: date)
        read.setLocation(ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", role: .original))
        // Meanwhile: a use, the master's verified copy and hash, and a tag, saved by others.
        var now = read
        now.usage = [ClipRecord.Usage(project: "Ep 12", at: date)]
        now.sha256 = String(repeating: "b", count: 64)
        now.setLocation(ClipLocation(at: "loc_raidzzzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: now.sha256, bytes: 10, verified: date))
        now.classification?.tags = ["dusk", "wing"]
        // This writer: a rating, a new description, its own copy's path, and one tag removed.
        var mine = read
        mine.rating = 5
        mine.classification?.description = "new"
        mine.classification?.tags = []
        mine.setLocation(ClipLocation(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz", path: "b.mov", role: .original))
        let merged = try RecordMerge.merge(original: read, mine: mine, current: now)
        XCTAssertEqual(merged.rating, 5)
        XCTAssertEqual(merged.classification?.description, "new")
        XCTAssertEqual(merged.classification?.tags, ["wing"])
        XCTAssertEqual(merged.usage?.map(\.project), ["Ep 12"])
        XCTAssertEqual(merged.sha256, now.sha256)
        XCTAssertNotNil(merged.location(at: "loc_raidzzzzzzzzzzzzzzzzzzzzzz")?.verified)
        XCTAssertEqual(merged.location(at: "loc_mirrorzzzzzzzzzzzzzzzzzzzz")?.path, "b.mov")
        // Nobody else changed it: exactly this writer's record.
        XCTAssertEqual(try RecordMerge.merge(original: read, mine: mine, current: read), try RecordMerge.merge(original: nil, mine: mine, current: mine))
    }

    func testALongRunsSaveKeepsAUseAndAnArrivalSavedWhileItWorked() throws {
        let base = try library("base")
        try base.claimRevisions()
        let clip = try kept(base, "MAY-26/IMG_0008.MOV", bytes: "eight")
        // The pipeline read it at the start of a long classification…
        let read = try XCTUnwrap(try base.record(clip.id))
        // …meanwhile the API recorded a use and an arrival gave it its verified master copy and hash…
        try base.update(clip.id) { $0.usage = [ClipRecord.Usage(project: "Ep 12", at: Date())] }
        try base.update(clip.id) { record in
            record.sha256 = String(repeating: "c", count: 64)
            record.setLocation(ClipLocation(at: "loc_raidzzzzzzzzzzzzzzzzzzzzzz", role: .original, sha256: record.sha256, bytes: 5, verified: Date()))
        }
        // …then the pipeline saves what it learned.
        var mine = read
        mine.problem = "Could not be opened"
        mine.rating = 4
        let saved = try base.save(mine, changedFrom: read)
        let onDisk = try XCTUnwrap(try base.record(clip.id))
        XCTAssertEqual(onDisk.usage?.map(\.project), ["Ep 12"])
        XCTAssertEqual(onDisk.sha256, String(repeating: "c", count: 64))
        XCTAssertNotNil(onDisk.location(at: "loc_raidzzzzzzzzzzzzzzzzzzzzzz")?.verified)
        XCTAssertEqual(onDisk.rating, 4)
        XCTAssertEqual(onDisk.problem, "Could not be opened")
        XCTAssertEqual(saved.rev, onDisk.rev)
        XCTAssertGreaterThan(onDisk.rev ?? 0, read.rev ?? 0)
    }

    /// A store that lets another writer save between the applier's read and its write (as the app or `findgood index`
    /// could): what that writer saved must survive the applier's save.
    final class InterleavingStore: MirrorRecordStore, @unchecked Sendable {
        let inner: FileMirrorRecordStore
        let meanwhile: () throws -> Void
        private var fired = false
        init(_ inner: FileMirrorRecordStore, meanwhile: @escaping () throws -> Void) { self.inner = inner; self.meanwhile = meanwhile }
        func get(clipId: String) throws -> VaultClipRecord? {
            let found = try inner.get(clipId: clipId)
            if !fired { fired = true; try meanwhile() }
            return found
        }
        func put(_ record: VaultClipRecord) throws { try inner.put(record) }
        func commit(_ record: VaultClipRecord) throws -> VaultClipRecord { try inner.commit(record) }
        func commit(_ record: VaultClipRecord, changedFrom original: VaultClipRecord?) throws -> VaultClipRecord { try inner.commit(record, changedFrom: original) }
        func all() throws -> [VaultClipRecord] { try inner.all() }
        func changes(since rev: Int) throws -> [VaultClipRecord] { try inner.changes(since: rev) }
        func nextRev() throws -> Int { try inner.nextRev() }
        func latestRev() throws -> Int { try inner.latestRev() }
        func noteMasterLocations(_ ids: Set<String>) { inner.noteMasterLocations(ids) }
    }

    func testTheApplierKeepsWhatAnotherWriterSavedBetweenItsReadAndItsWrite() throws {
        let base = try library("base")
        let libraryId = try XCTUnwrap(base.info()?.id)
        let clip = try kept(base, "MAY-26/IMG_0009.MOV", bytes: "nine", rating: 2)
        let store = InterleavingStore(FileMirrorRecordStore(library: base)) {
            try base.update(clip.id) { $0.usage = [ClipRecord.Usage(project: "Ep 13", at: Date())] }
        }
        let applier = JournalApplier(library: base, store: store)
        let result = try applier.apply(entries: [entry(1, clip.id, lib: libraryId, ms: 9_000, .setRating(5))], from: "dev_m", journal: VaultID.make("jnl"))
        XCTAssertEqual(result.applied, [1])
        let onDisk = try XCTUnwrap(try base.record(clip.id))
        XCTAssertEqual(onDisk.rating, 5)
        XCTAssertEqual(onDisk.usage?.map(\.project), ["Ep 13"], "the applier wrote its stale copy over a use")
    }

    func testTwoAppliersOnOneLibraryNeverLoseEachOthersSeqs() throws {
        let base = try library("base")
        let libraryId = try XCTUnwrap(base.info()?.id)
        let clip = try kept(base, "MAY-26/IMG_0010.MOV", bytes: "ten")
        // The app's base and `findgood serve` (two processes): two appliers on one state file.
        let one = JournalApplier(library: base), two = JournalApplier(library: base)
        let journals = (0..<6).map { _ in VaultID.make("jnl") }
        DispatchQueue.concurrentPerform(iterations: journals.count) { i in
            let applier = i.isMultiple(of: 2) ? one : two
            for seq in 1...5 {
                _ = try? applier.apply(entries: [entry(seq, clip.id, lib: libraryId, ms: Int64(1_000 + i * 100 + seq), .addTags(["t\(i)-\(seq)"]))],
                                       from: "dev_\(i)", journal: journals[i])
            }
        }
        // Sent again, every one is a duplicate: none was forgotten.
        for (i, journal) in journals.enumerated() {
            let again = try one.apply(entries: (1...5).map { entry($0, clip.id, lib: libraryId, ms: Int64(1_000 + i * 100 + $0), .addTags(["t\(i)-\($0)"])) },
                                      from: "dev_\(i)", journal: journal)
            XCTAssertEqual(again.applied, [], "journal \(i) lost seqs")
            XCTAssertEqual(again.skippedDuplicates, [1, 2, 3, 4, 5])
        }
        // Not classified yet, so the tags wait beside the record: every one of them.
        XCTAssertEqual(Set(try FileMirrorRecordStore(library: base).get(clipId: clip.id)?.extraTags ?? []).count, 30)
    }

    // MARK: N17. An unreadable revision counter stops the base

    func testAnUnreadableRevisionCounterStopsTheBaseAndEverySave() async throws {
        let base = try library("base")
        let clip = try kept(base, "MAY-26/IMG_0005.MOV", bytes: "five")
        try base.claimRevisions()
        try Data("{\"schema\":\"findgood.revision.v1\",\"rev\":".utf8).write(to: base.revisionURL)   // cut off by a power cut
        let server = VaultServer(configuration: configuration([base]))
        do {
            _ = try await server.start()
            server.stop()
            XCTFail("the base started with a counter it can't read")
        } catch {
            let words = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            XCTAssertTrue(words.contains("revision.json"), words)
        }
        var changed = clip
        changed.rating = 5
        XCTAssertThrowsError(try base.write(changed), "a save on the base went on without counting")
        XCTAssertNil(try base.record(clip.id)?.rating)
    }
}
