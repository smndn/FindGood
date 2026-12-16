import XCTest
import AVFoundation
import Darwin
@testable import FindGoodKit
@testable import FindGoodApp

/// Settings › Home base and Settings › Backup driving a real `HomeBase` on 127.0.0.1 over temporary folders: pairing
/// through the real tokens and `VaultClient`, Test This Wi-Fi and a section's Get It from the base, a saved trip carrying
/// on at launch, the backup's schedule kept on the base, and plain words when the base can't start. Never a real
/// drive, Google Drive, Good Junk or the Keychain; every base is stopped after each test.
@MainActor
final class VaultBaseLiveTests: XCTestCase {
    private var temp: URL!
    private var suites: [String] = []
    private var bases: [HomeBase] = []
    private var library: Library!
    private var master: URL!

    override func setUp() async throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-base-live-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        library = Library(root: temp.appendingPathComponent("Library", isDirectory: true))
        try library.label(.broll, name: "Flight Formula B-roll")
        master = temp.appendingPathComponent("RAID/RawFootage", isDirectory: true)
        try FileManager.default.createDirectory(at: master, withIntermediateDirectories: true)
        // Pairing names this Mac by its device; never the real Application Support.
        VaultDevice.remember(VaultDevice(name: "Travel Mac"))
    }

    override func tearDown() async throws {
        for base in bases { await base.stop() }
        bases = []
        VaultDevice.forgetCached()
        for suite in suites { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        suites = []
        try? FileManager.default.removeItem(at: temp)
    }

    // MARK: Helpers

    private func defaults() -> UserDefaults {
        let name = "findgood.base-live-tests.\(UUID().uuidString)"
        suites.append(name)
        return UserDefaults(suiteName: name)!
    }

    private func link() -> VaultLink { VaultLink(defaults: defaults(), secrets: VaultMemorySecrets()) }

    private func homeBase(_ name: String = "Base") -> HomeBase {
        let state = temp.appendingPathComponent(name, isDirectory: true)
        let base = HomeBase(stateFolder: state.appendingPathComponent("state", isDirectory: true),
                            tokens: VaultTokens(url: state.appendingPathComponent("tokens.json")), name: "Test base",
                            routeSpeeds: RouteSpeeds(url: state.appendingPathComponent("speeds.json")),
                            rclone: { throw FindGoodError.invalid("no rclone in tests") })
        bases.append(base)
        return base
    }

    /// Settings › Home base on the base Mac, its settings in a temporary file (port 0: any free one). `tailscale`: this
    /// Mac's own Tailscale addresses as the screen reads them (one stood in, so Add a device makes codes on any Mac; the
    /// other Mac then pairs over 127.0.0.1, which the base takes as this Mac itself).
    private func baseScreen(_ base: HomeBase, settings: HomeBaseSettings? = nil, libraries: [String]? = nil,
                            tailscale: [String] = ["100.101.102.103"]) throws -> (VaultBaseModel, VaultBaseLive, URL) {
        let url = temp.appendingPathComponent("settings-\(UUID().uuidString).json")
        try (settings ?? HomeBaseSettings(isOn: false, port: 0, listen: "local", masterRoot: master.path)).save(to: url)
        let chosen = libraries ?? [library.root.path]
        let service = VaultBaseLive(link: link(), homeBase: base, settingsURL: url, appLibraries: { chosen }, tailscale: { tailscale })
        return (VaultBaseModel(service: service), service, url)
    }

    private func wait(_ what: String = "", seconds: Double = 30, until done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            guard Date() < end else { XCTFail("Timed out \(what)"); return }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// A port nothing is using now (asked of the system, then let go).
    private func freePort() throws -> UInt16 {
        let (fd, port) = try listen(on: 0)
        Darwin.close(fd)
        return port
    }

    /// A socket listening on 127.0.0.1 (port 0: any). The caller closes it.
    private func listen(on port: UInt16) throws -> (Int32, UInt16) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw FindGoodError.invalid("socket") }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0, Darwin.listen(fd, 4) == 0 else { Darwin.close(fd); throw FindGoodError.invalid("bind") }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        return (fd, UInt16(bigEndian: address.sin_port))
    }

    /// A 3-second movie in the library, kept and classified, so the base can search it, send it and cut a section.
    private func clip() async throws -> ClipRecord {
        let file = library.root.appendingPathComponent("MAY-26/BOM-KUL/X4/VID_0001.mov")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let writer = try AVAssetWriter(outputURL: file, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180,
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<30 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            let pixels = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddress(pixels), Int32(40 + frame * 4), CVPixelBufferGetDataSize(pixels))
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)

        let bytes = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as! NSNumber).int64Value
        let relative = "MAY-26/BOM-KUL/X4/VID_0001.mov"
        var record = ClipRecord(id: try Fingerprint.id(of: file, byteSize: bytes),
                                source: .init(root: library.root.path, relativePath: relative, byteSize: bytes, modified: Date()))
        record.media = ClipRecord.Media(durationSeconds: 3, width: 320, height: 180)
        record.classification = ClipRecord.Classification(tier: .definitely, kind: .bRoll, confidence: 0.9, description: "Qantas A380 taking off at dusk",
                                                          tags: ["dusk"], facets: ["airlines": ["Qantas"]], quality: 4,
                                                          shot: .init(type: "wide", motion: "static", creatorInFrame: false), shots: [], reason: "",
                                                          model: "test", effort: nil, briefId: "test", at: Date())
        record.library = ClipRecord.LibraryCopy(relativePath: relative, copiedAt: Date())
        record.review = .init(decision: .keep)
        try library.save(record)
        return record
    }

    /// The base turned on from Settings › Home base, and another Mac paired with it through the same screen.
    private func pairedBase() async throws -> (base: HomeBase, baseModel: VaultBaseModel, url: URL, client: VaultLink) {
        let base = homeBase()
        let (baseModel, baseService, _) = try baseScreen(base)
        baseModel.service.setHomeBase(true)
        await baseService.settled()
        XCTAssertTrue(baseModel.running, baseModel.problem ?? "")
        XCTAssertNil(baseModel.problem)
        XCTAssertEqual(baseModel.addresses.first?.label, "On this Mac")
        XCTAssertEqual(baseModel.addresses.first?.host, "127.0.0.1")
        let port = baseModel.port
        XCTAssertGreaterThan(port, 0)

        baseModel.service.startPairing(for: .device)
        let code = try XCTUnwrap(baseModel.pairing?.code)

        let client = link()
        let clientService = VaultBaseLive(link: client, homeBase: homeBase("Other"), settingsURL: temp.appendingPathComponent("client-settings.json"),
                                          appLibraries: { [] })
        let clientModel = VaultBaseModel(service: clientService)
        clientModel.address = "127.0.0.1:\(port)"
        clientModel.service.connect(code: code)
        try await wait("pairing") { if case .connected = clientModel.connection { true } else { false } }
        if case .failed(let why) = clientModel.connection { XCTFail(why) }
        XCTAssertEqual(client.base?.name, "Test base")
        XCTAssertNotNil(client.client())
        baseService.refreshClients()
        XCTAssertEqual(baseModel.clients.map(\.name), ["Travel Mac"], "the token is named by this Mac's device")
        return (base, baseModel, try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)")), client)
    }

    // MARK: Item 5: the screens against a real base

    func testSettingsPairWithARealBaseThenTestWifiAndGetASection() async throws {
        let record = try await clip()
        let (_, _, url, client) = try await pairedBase()

        // Test This Wi-Fi, from Ingest on the paired Mac.
        let ingest = VaultIngestModel(service: VaultIngestLive.app(link: client, homeBase: homeBase("Unused"), isBase: { false },
                                                                    stateURL: temp.appendingPathComponent("queue/queue.json"),
                                                                    clearance: ClearanceBook(folder: temp.appendingPathComponent("receipts", isDirectory: true)),
                                                                    deviceId: { "dev_travel" }, watchConnection: false))
        ingest.service.testWifi()
        try await wait("wifi") { if case .testing = ingest.wifi { false } else { true } }
        guard case .measured(let mbps, _) = ingest.wifi else { return XCTFail("\(ingest.wifi)") }
        XCTAssertGreaterThan(mbps, 0)

        // Get It, a section, from the base: the Libraries page on the paired Mac (the same library, as a mirror holds it).
        let masterLocation = try XCTUnwrap(try library.locations().master, "the base registered the RAID as the master")
        let hash = try await ContentHash.sha256(of: library.root.appendingPathComponent(record.source.relativePath))
        var known = record
        known.locations = [ClipLocation(at: masterLocation.id, role: .original, sha256: hash,
                                        bytes: record.source.byteSize, verified: Date())]
        var inputs = VaultLibrariesInputs()
        let folders = [VaultLibraryFolder(root: library.root, kind: .broll, records: [known], chosen: true)]
        inputs.folders = { folders }
        inputs.defaults = defaults()
        inputs.base = { client.base }
        inputs.baseReachable = { true }
        inputs.client = { client.client() }
        inputs.fetched = temp.appendingPathComponent("Fetched", isDirectory: true)
        var revealed: [URL] = []
        inputs.reveal = { revealed.append($0) }
        let source = VaultLibrariesLive(inputs: inputs)
        let page = VaultLibrariesModel(source: source)
        try await wait("libraries") { !source.libraries.isEmpty }
        _ = page

        let whereabouts = try XCTUnwrap(source.whereIs(known, section: 0.5...1.5))
        let route = try XCTUnwrap(whereabouts.routes.routes.first { $0.kind == .base }, "\(whereabouts.routes)")
        XCTAssertTrue(route.canSendSection)
        XCTAssertEqual(route.address, url.absoluteString)
        try await source.get(route, clipId: record.id)
        let fetched = try XCTUnwrap(revealed.first)
        XCTAssertTrue(fetched.path.hasPrefix(inputs.fetched.path))
        let duration = try await AVURLAsset(url: fetched).load(.duration).seconds
        XCTAssertEqual(duration, 1.0, accuracy: 0.25, "just the section, not the whole clip")
    }

    func testThePortRaidAndLibraryChangesRestartTheBaseAndProblemsAreInPlainWords() async throws {
        let base = homeBase()
        let (model, service, settingsURL) = try baseScreen(base)
        model.service.setHomeBase(true)
        await service.settled()
        XCTAssertTrue(model.running, model.problem ?? "")

        // A new port: the base moves to it.
        let port = try freePort()
        model.service.setPort(Int(port))
        await service.settled()
        XCTAssertTrue(model.running, model.problem ?? "")
        XCTAssertEqual(model.port, Int(port))
        let running = await base.status()
        XCTAssertEqual(running.port, port)
        XCTAssertEqual(HomeBaseSettings.load(from: settingsURL).port, port)

        // A port another app has: said so, and the base is stopped (not left on the old port).
        let (taken, takenPort) = try listen(on: 0)
        defer { Darwin.close(taken) }
        model.service.setPort(Int(takenPort))
        await service.settled()
        XCTAssertFalse(model.running)
        XCTAssertEqual(model.problem, "Port \(takenPort) is already in use by another app. Choose another port, or quit the app using it.")
        let stopped = await base.status()
        XCTAssertFalse(stopped.running)

        // Back to a free port; then a RAID folder that isn't there.
        model.service.setPort(Int(try freePort()))
        await service.settled()
        XCTAssertTrue(model.running, model.problem ?? "")
        model.service.setMasterRoot(temp.appendingPathComponent("Unplugged/RawFootage").path)
        await service.settled()
        XCTAssertFalse(model.running)
        XCTAssertTrue(model.problem?.contains("isn't there. Is the drive connected?") == true, model.problem ?? "")
        model.service.setMasterRoot(master.path)
        await service.settled()
        XCTAssertTrue(model.running, model.problem ?? "")

        // Off stops it.
        model.service.setHomeBase(false)
        await service.settled()
        XCTAssertFalse(model.running)
        let off = await base.status()
        XCTAssertFalse(off.running)
        XCTAssertFalse(HomeBaseSettings.load(from: settingsURL).isOn)
    }

    func testAFolderThatIsntALibraryOrNoLibraryIsSaidPlainly() async throws {
        let notALibrary = temp.appendingPathComponent("Unplugged/B-Roll", isDirectory: true)
        let (model, service, _) = try baseScreen(homeBase(), libraries: [notALibrary.path])
        model.service.setHomeBase(true)
        await service.settled()
        XCTAssertFalse(model.running)
        XCTAssertEqual(model.problem, "The home base didn't start: \(notALibrary.path) is not a FindGood library. Is the drive connected?")

        let (empty, emptyService, _) = try baseScreen(homeBase("Empty"), libraries: [])
        empty.service.setHomeBase(true)
        await emptyService.settled()
        XCTAssertFalse(empty.running)
        XCTAssertEqual(empty.problem, "Choose a library first: the home base serves the B-roll, Overlay and Music libraries chosen in FindGood.")
    }

    func testTheBaseProblemIsShownWhileItRuns() async throws {
        // Drive backup asked for, rclone missing: the base runs and says what's wrong.
        let drive = temp.appendingPathComponent("Drive/RawFootage", isDirectory: true)
        let (model, service, _) = try baseScreen(homeBase(), settings: HomeBaseSettings(isOn: false, port: 0, listen: "local", masterRoot: master.path,
                                                                                         driveRemote: drive.path))
        model.service.setHomeBase(true)
        await service.settled()
        XCTAssertTrue(model.running)
        XCTAssertEqual(model.problem, "rclone isn't installed, so the Drive backup can't run (brew install rclone).")
    }

    func testTheAppsLibrariesAreTheChosenOnesThatAreLibraries() throws {
        let store = defaults()
        let plain = temp.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let unplugged = "/Volumes/NotMounted-\(UUID().uuidString)/Overlay"
        store.set(library.root.path, forKey: "library")
        store.set(unplugged, forKey: "overlay")
        store.set(plain.path, forKey: "music")
        store.set([library.root.path + "/"], forKey: VaultLibrariesLive.foldersKey)
        XCTAssertEqual(VaultBaseLive.appLibraries(defaults: store), [library.root.standardizedFileURL.path, unplugged],
                       "a folder that isn't a library is left out; one whose drive is off is kept, so the base says so")
    }

    // MARK: Round 4, H1: Add a Device asks who the code is for

    /// A code made for an app never pairs a Mac (and never gives mirror); one made for a Mac does, with mirror.
    func testAddADeviceAsksWhetherItsAMacOrAnApp() async throws {
        let base = homeBase()
        let (model, service, _) = try baseScreen(base)
        model.service.setHomeBase(true)
        await service.settled()
        model.service.startPairing(for: .app)
        let appCode = try XCTUnwrap(model.pairing)
        XCTAssertEqual(appCode.kind, .app)
        XCTAssertFalse(appCode.scopes.contains("mirror"), "\(appCode.scopes)")

        let mac = link()
        do {
            _ = try await mac.pair(address: "127.0.0.1:\(model.port)", code: appCode.code, deviceName: "Travel Mac")
            XCTFail("a code made for an app paired FindGood on a Mac")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("made for an app"), error.localizedDescription)
        }
        XCTAssertNil(mac.base)

        model.service.startPairing(for: .device)
        let macCode = try XCTUnwrap(model.pairing)
        XCTAssertEqual(macCode.kind, .device)
        XCTAssertTrue(macCode.scopes.contains("mirror"))
        XCTAssertThrowsError(try base.tokens.pair(code: appCode.code, deviceName: "Old"), "the app's code still worked after a new one was shown")
        _ = try await mac.pair(address: "127.0.0.1:\(model.port)", code: macCode.code, deviceName: "Travel Mac")
        let token = try XCTUnwrap(base.tokens.list().first)
        XCTAssertEqual(token.kind, .device)
        XCTAssertTrue(token.allows(.mirror))
    }

    // MARK: Item 4: a code hidden stops working

    func testHidingTheCodeCancelsIt() async throws {
        let base = homeBase()
        let (model, service, _) = try baseScreen(base)
        model.service.setHomeBase(true)
        await service.settled()
        model.service.startPairing(for: .device)
        let first = try XCTUnwrap(model.pairing?.code)
        // A new code replaces the one shown.
        model.service.startPairing(for: .device)
        let code = try XCTUnwrap(model.pairing?.code)
        XCTAssertThrowsError(try base.tokens.pair(code: first, deviceName: "Old"))
        model.service.cancelPairing()
        XCTAssertNil(model.pairing)

        let client = link()
        let clientModel = VaultBaseModel(service: VaultBaseLive(link: client, homeBase: homeBase("Other"),
                                                                settingsURL: temp.appendingPathComponent("client-settings.json"), appLibraries: { [] }))
        clientModel.address = "127.0.0.1:\(model.port)"
        clientModel.service.connect(code: code)
        try await wait("refused") { if case .failed = clientModel.connection { true } else { false } }
        XCTAssertEqual(clientModel.connection, .failed("That code doesn't work. Make a new one on the base."))
        XCTAssertNil(client.base)
        XCTAssertTrue(base.tokens.list().isEmpty)
    }

    // MARK: Item 3: a trip carries on at launch

    func testASavedTripCarriesOnAtLaunchWithoutOpeningIngest() async throws {
        let (_, _, _, client) = try await pairedBase()
        let trip = temp.appendingPathComponent("Trip SSD/MAY-26/BOM-KUL-ADL", isDirectory: true)
        for (path, size) in ["iPhone/IMG_7513.MOV": 250_000, "iPhone/IMG_7513.AAE": 900] {
            let url = trip.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ path.count) }).write(to: url)
        }
        let state = temp.appendingPathComponent("queue/queue.json")
        let receipts = temp.appendingPathComponent("receipts", isDirectory: true)

        // Before the quit: the trip queued while the base couldn't be reached.
        let away = UploadQueue(stateURL: state, endpoint: HTTPUploadEndpoint(base: URL(string: "http://127.0.0.1:9")!, token: "fgt_x"), deviceId: "dev_travel",
                               options: UploadQueue.Options(retryDelay: 30, retryDelayCap: 30))
        try await away.add(try IngestPlanner.plan(folder: trip, trip: TripName(month: "MAY-26", route: "BOM-KUL-ADL")))
        await away.shutdown()
        XCTAssertTrue(UploadQueue.hasUnfinishedWork(at: state))

        // Nothing to carry on, or nowhere to send it: nothing is made.
        var made = 0
        XCTAssertNil(VaultIngestLive.resumeAtLaunch(stateURL: temp.appendingPathComponent("none.json"), isBase: false, paired: { true },
                                                    make: { made += 1; return VaultIngestModel(service: VaultIngestFixture(.midUpload)) }))
        XCTAssertNil(VaultIngestLive.resumeAtLaunch(stateURL: state, isBase: false, paired: { false },
                                                    make: { made += 1; return VaultIngestModel(service: VaultIngestFixture(.midUpload)) }))
        XCTAssertEqual(made, 0)

        // At launch, paired: the queue starts (with its connection watcher) and the trip arrives. No window.
        var model: VaultIngestModel?
        let task = VaultIngestLive.resumeAtLaunch(stateURL: state, isBase: false, paired: { client.client() != nil }, make: {
            let made = VaultIngestModel(service: VaultIngestLive.app(link: client, homeBase: self.homeBase("Unused"), isBase: { false }, stateURL: state,
                                                                     clearance: ClearanceBook(folder: receipts), deviceId: { "dev_travel" }))
            model = made
            return made
        })
        await (try XCTUnwrap(task)).value
        let ingest = try XCTUnwrap(model)
        try await wait("trip", seconds: 60) { (ingest.trip?.count ?? 0) > 0 && ingest.trip?.safe == ingest.trip?.count }
        XCTAssertTrue(FileManager.default.fileExists(atPath: master.appendingPathComponent("MAY-26/BOM-KUL-ADL/iPhone/IMG_7513.MOV").path))
        XCTAssertFalse(UploadQueue.hasUnfinishedWork(at: state))
    }

    // MARK: Safe to clear end to end, with signed receipts

    /// The app's own Ingest (`VaultIngestLive.app`) on a paired Mac (HTTP, hello against the pinned base id, receipts signed
    /// with this Mac's token's key) and on the base itself (`LocalUploadEndpoint` into the base's receiver): each trip ends
    /// Safe to clear, and every receipt kept checks with the key of the endpoint that sent it, and no other.
    func testTheAppsIngestEndsSafeToClearWithSignedReceiptsOnAPairedMacAndOnTheBase() async throws {
        let (base, _, _, client) = try await pairedBase()
        XCTAssertNotNil(client.base?.baseId, "pairing pinned the base")
        let token = try XCTUnwrap(client.secrets.token())
        func trip(_ name: String) throws -> URL {
            let folder = temp.appendingPathComponent("\(name)/MAY-26/BOM-KUL-ADL", isDirectory: true)
            for (path, size) in ["\(name)/IMG_\(name.count)01.MOV": 220_000, "\(name)/IMG_\(name.count)01.AAE": 700] {
                let url = folder.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ path.count) }).write(to: url)
            }
            return folder
        }

        // Away: over HTTP to the paired base.
        let awayReceipts = temp.appendingPathComponent("away-receipts", isDirectory: true)
        let away = VaultIngestModel(service: VaultIngestLive.app(link: client, homeBase: homeBase("Unused"), isBase: { false },
                                                                 stateURL: temp.appendingPathComponent("away-queue/queue.json"),
                                                                 clearance: ClearanceBook(folder: awayReceipts), deviceId: { "dev_travel" },
                                                                 watchConnection: false))
        away.open(try trip("Laptop"))
        try await wait("the paired Mac's trip to be safe", seconds: 60) { (away.trip?.count ?? 0) == 1 && away.trip?.safe == 1 }
        let sent = ClearanceBook(folder: awayReceipts).receipts
        XCTAssertEqual(sent.count, 1, "kept across launches")
        for receipt in sent {
            XCTAssertTrue(receipt.signatureChecks(key: VaultTrust.key(token: token)), "signed with this Mac's token's key")
            XCTAssertFalse(receipt.signatureChecks(key: VaultTrust.key(token: "fgt_someoneelse")))
        }

        // At home: the base takes a trip plugged into itself.
        let homeReceipts = temp.appendingPathComponent("home-receipts", isDirectory: true)
        let home = VaultIngestModel(service: VaultIngestLive.app(link: link(), homeBase: base, isBase: { true },
                                                                 stateURL: temp.appendingPathComponent("home-queue/queue.json"),
                                                                 clearance: ClearanceBook(folder: homeReceipts), deviceId: { "dev_base" },
                                                                 watchConnection: false))
        home.open(try trip("Studio"))
        try await wait("the base's own trip to be safe", seconds: 60) { (home.trip?.count ?? 0) == 1 && home.trip?.safe == 1 }
        let filed = ClearanceBook(folder: homeReceipts).receipts
        XCTAssertEqual(filed.count, 1)
        XCTAssertNotNil(filed.first?.signature)
        XCTAssertFalse(filed.first?.signatureChecks(key: VaultTrust.key(token: token)) ?? true, "the base's own receipts aren't keyed to a Mac's token")
        for path in ["MAY-26/BOM-KUL-ADL/Laptop/IMG_601.MOV", "MAY-26/BOM-KUL-ADL/Studio/IMG_601.MOV"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: master.appendingPathComponent(path).path), path)
        }
    }

    // MARK: Item 2: the backup's schedule is the base's

    func testTheBackupScheduleIsSavedOnTheBaseAndTheRunningBackupTakesIt() async throws {
        let base = homeBase()
        let drive = temp.appendingPathComponent("Drive/RawFootage", isDirectory: true)
        let (baseModel, baseService, settingsURL) = try baseScreen(base, settings: HomeBaseSettings(isOn: false, port: 0, listen: "local",
                                                                                                    masterRoot: master.path, driveRemote: drive.path))
        baseModel.service.setHomeBase(true)
        await baseService.settled()
        XCTAssertTrue(baseModel.running)
        let firstBackup = await base.backup()
        var backup = try XCTUnwrap(firstBackup)
        XCTAssertEqual(backup.config.schedule, .overnight)
        XCTAssertEqual(backup.config.folders, [""], "the master is the RawFootage folder: all of it")

        // A choice an older build kept in the app's defaults moves onto the base, once.
        let store = defaults()
        store.set("anyTime", forKey: VaultBackupLive.scheduleKey)
        let live = VaultBackupLive(link: link(), defaults: store, settingsURL: settingsURL, homeBase: base)
        let page = VaultBackupModel(service: live)
        XCTAssertNil(store.string(forKey: VaultBackupLive.scheduleKey))
        XCTAssertEqual(HomeBaseSettings.load(from: settingsURL).backupSchedule, .anyTime)
        XCTAssertEqual(live.schedule, .anyTime)

        // Overnight, from the page: saved on the base, and the running backup restarts with it.
        page.service.setSchedule(.overnight)
        XCTAssertEqual(HomeBaseSettings.load(from: settingsURL).backupSchedule, .overnight)
        var schedule: FindGoodKit.BackupSchedule?
        let end = Date().addingTimeInterval(20)
        repeat {
            try await Task.sleep(for: .milliseconds(100))
            schedule = await base.backup()?.config.schedule
        } while schedule != .overnight && Date() < end
        XCTAssertEqual(schedule, .overnight)
        page.service.setSchedule(.anyTime)
        repeat {
            try await Task.sleep(for: .milliseconds(100))
            schedule = await base.backup()?.config.schedule
        } while schedule != .anyTime && Date() < end
        XCTAssertEqual(schedule, .anyTime)
        let status = await base.status()
        XCTAssertTrue(status.running)
        let laterBackup = await base.backup()
        backup = try XCTUnwrap(laterBackup)
        XCTAssertEqual(backup.config.remote, drive.path)
        // The Home base screen saving the port keeps the schedule the Backup screen saved.
        baseModel.service.setPort(Int(try freePort()))
        await baseService.settled()
        XCTAssertEqual(HomeBaseSettings.load(from: settingsURL).backupSchedule, .anyTime)
    }

    func testStartTheBackupInSettingsRunsDriveBackup() async throws {
        let drive = temp.appendingPathComponent("Drive/RawFootage", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        let clip = master.appendingPathComponent("MAY-26/SYD-MEL/from-settings.mov")
        try FileManager.default.createDirectory(at: clip.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 3, count: 1024).write(to: clip)

        let state = temp.appendingPathComponent("BaseBackupRun", isDirectory: true)
        let remote = drive
        let base = HomeBase(stateFolder: state.appendingPathComponent("state", isDirectory: true),
                            tokens: VaultTokens(url: state.appendingPathComponent("tokens.json")), name: "Test base",
                            routeSpeeds: RouteSpeeds(url: state.appendingPathComponent("speeds.json")),
                            rclone: { AppLocalRclone(remoteRoot: remote) },
                            backupPollInterval: 0.05, backupRecheckInterval: 0.05)
        bases.append(base)
        let settingsURL = temp.appendingPathComponent("backup-run-settings.json")
        let settings = HomeBaseSettings(isOn: true, port: 0, listen: "local", libraryFolders: [library.root.path],
                                        masterRoot: master.path, driveRemote: drive.path, backupSchedule: .anyTime)
        try settings.save(to: settingsURL)

        let live = VaultBackupLive(link: link(), defaults: defaults(), settingsURL: settingsURL, homeBase: base)
        let page = VaultBackupModel(service: live)
        page.service.start()

        let backedUp = drive.appendingPathComponent("MAY-26/SYD-MEL/from-settings.mov")
        try await wait("backup from Settings", seconds: 10) { FileManager.default.fileExists(atPath: backedUp.path) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: backedUp.path))
    }

    func testStateFolderSettingSavesMeasuresSizeAndRestartsBase() async throws {
        let base = homeBase("StateFolderBase")
        let (model, service, settingsURL) = try baseScreen(base)
        model.service.setHomeBase(true)
        await service.settled()
        XCTAssertTrue(model.running)

        let externalState = temp.appendingPathComponent("ExternalSSD/FindGoodState", isDirectory: true)
        try FileManager.default.createDirectory(at: externalState, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 8192).write(to: externalState.appendingPathComponent("sample.bin"))

        model.service.setStateFolder(externalState.path)
        await service.settled()
        XCTAssertEqual(model.stateFolder, externalState.path)
        XCTAssertEqual(HomeBaseSettings.load(from: settingsURL).stateFolder, externalState.path)
        let active = await base.currentStateFolder()
        XCTAssertEqual(active, externalState.standardizedFileURL)
        try await wait("state folder size") { (model.stateFolderBytes ?? 0) >= 8192 }
        XCTAssertGreaterThanOrEqual(model.stateFolderBytes ?? 0, 8192)

        model.service.setStateFolder(nil)
        await service.settled()
        XCTAssertNil(model.stateFolder)
        XCTAssertNil(HomeBaseSettings.load(from: settingsURL).stateFolder)
    }

    func testDevicesListShowsTravelDriveAndRebindsAdminOnly() async throws {
        let drive1 = VaultLocation(id: "loc_travelssdoneaaaaaaaaaaaaaa", name: "Travel SSD", kind: .volume, role: .mirror, root: "/Volumes/TravelSSD/B-roll")
        let drive2 = VaultLocation(id: "loc_backupssdtwoaaaaaaaaaaaaaa", name: "Backup SSD", kind: .volume, role: .mirror, root: "/Volumes/BackupSSD/B-roll")
        try library.saveLocations(LocationRegistry(locations: [drive1, drive2]))

        let (base, baseModel, _, _) = try await pairedBase()
        let token = try XCTUnwrap(base.tokens.list().first)
        XCTAssertEqual(try base.tokens.claimLocation(drive1.id, for: token.id), .bound(drive1.id))

        (baseModel.service as? VaultBaseLive)?.refreshClients()
        XCTAssertEqual(baseModel.mirrorDrives.map(\.id), [drive1.id, drive2.id])
        XCTAssertEqual(baseModel.clients.first?.driveId, drive1.id)
        XCTAssertEqual(baseModel.clients.first?.driveName, "Travel SSD")

        // Admin on home base moves the device to another travel drive.
        baseModel.service.rebind(client: token.id, to: drive2.id)
        XCTAssertNil(baseModel.problem)
        XCTAssertEqual(base.tokens.list().first?.locationId, drive2.id)
        XCTAssertEqual(baseModel.clients.first?.driveId, drive2.id)
        XCTAssertEqual(baseModel.clients.first?.driveName, "Backup SSD")

        // Admin frees it to take the next drive it syncs with.
        baseModel.service.rebind(client: token.id, to: nil)
        XCTAssertNil(base.tokens.list().first?.locationId)
        XCTAssertNil(baseModel.clients.first?.driveId)

        // Non-admin cannot rebind.
        baseModel.isAdmin = false
        baseModel.service.rebind(client: token.id, to: drive1.id)
        XCTAssertNil(base.tokens.list().first?.locationId, "Non-admin must not be able to rebind")
        XCTAssertNotNil(baseModel.problem)
    }
}

private final class AppLocalRclone: RcloneRunning, @unchecked Sendable {
    let remoteRoot: URL
    init(remoteRoot: URL) { self.remoteRoot = remoteRoot.standardizedFileURL }

    func run(arguments: [String], onProgress: (@Sendable (RcloneProgress) -> Void)?) async throws -> RcloneRunResult {
        try Self.validateSafeCommand(arguments)
        switch arguments.first {
        case "lsjson":
            let target = URL(fileURLWithPath: arguments.last ?? "").standardizedFileURL
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory) else { return RcloneRunResult(exitStatus: 3, stderr: "directory not found") }
            var items: [RcloneListItem] = []
            func item(_ url: URL, path: String) throws -> RcloneListItem {
                let size = Int64((try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0)
                return RcloneListItem(path: path, name: url.lastPathComponent, size: size, isDir: false, id: "drive-\(path.hashValue)",
                                      hashes: ["sha256": try ContentHash.sha256(of: url)])
            }
            if isDirectory.boolValue {
                let walker = FileManager.default.enumerator(at: target, includingPropertiesForKeys: [.isRegularFileKey])
                while let url = walker?.nextObject() as? URL {
                    guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
                    items.append(try item(url, path: RclonePath.normalize(String(url.standardizedFileURL.path.dropFirst(target.path.count)))))
                }
            } else {
                items.append(try item(target, path: target.lastPathComponent))
            }
            return RcloneRunResult(exitStatus: 0, stdout: String(decoding: try JSONEncoder().encode(items), as: UTF8.self))
        case "copy":
            guard let dash = arguments.firstIndex(of: "--"), dash + 2 < arguments.count,
                  let at = arguments.firstIndex(of: "--files-from-raw"), at + 1 < arguments.count else {
                return RcloneRunResult(exitStatus: 1, stderr: "bad args")
            }
            let source = URL(fileURLWithPath: arguments[dash + 1], isDirectory: true)
            let destination = URL(fileURLWithPath: arguments[dash + 2], isDirectory: true)
            let list = try String(contentsOfFile: arguments[at + 1], encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            var total: Int64 = 0
            for path in list where !path.isEmpty {
                let to = destination.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = try Data(contentsOf: source.appendingPathComponent(path))
                try data.write(to: to, options: .atomic)
                total += Int64(data.count)
            }
            onProgress?(RcloneProgress(bytesTransferred: total, totalBytes: total, bytesPerSecond: 5_000_000, currentFile: nil))
            return RcloneRunResult(exitStatus: 0)
        default:
            return RcloneRunResult(exitStatus: 1, stderr: "unsupported")
        }
    }
}

// MARK: - Fix 6 (round 4, C1): pairing only over Tailscale or on the base itself

extension VaultBaseLiveTests {
    /// Add a device shows the base's Tailscale address beside the code; the code still pairs another Mac (here over
    /// 127.0.0.1, the base itself).
    func testAddADeviceShowsTheTailscaleAddressBesideTheCode() async throws {
        let base = homeBase()
        let (model, service, _) = try baseScreen(base, tailscale: ["100.101.102.103"])
        model.service.setHomeBase(true)
        await service.settled()
        XCTAssertEqual(model.pairingAddress, "100.101.102.103")
        XCTAssertEqual(model.addDevice, .ready(address: "100.101.102.103"))
        model.service.startPairing(for: .device)
        let pairing = try XCTUnwrap(model.pairing)
        XCTAssertEqual(pairing.address, "100.101.102.103")
        XCTAssertEqual(model.addDevice, .showing(pairing))
        let mac = link()
        let paired = try await mac.pair(address: "127.0.0.1:\(model.port)", code: pairing.code, deviceName: "Travel Mac")
        XCTAssertNotNil(paired.baseId)
        XCTAssertEqual(base.tokens.list().map(\.name), ["Travel Mac"])
    }

    /// Without Tailscale on the base, Add a device says to turn it on and offers no code (none is made either).
    func testWithoutTailscaleAddADeviceSaysSoAndOffersNoCode() async throws {
        let base = homeBase()
        let (model, service, _) = try baseScreen(base, tailscale: [])
        model.service.setHomeBase(true)
        await service.settled()
        XCTAssertTrue(model.running, model.problem ?? "")
        XCTAssertNil(model.pairingAddress)
        XCTAssertEqual(model.addDevice, .needsTailscale)
        XCTAssertEqual(VaultBaseModel.turnOnTailscale, "Turn on Tailscale on this Mac to pair another device.")
        model.service.startPairing(for: .device)
        model.service.startPairing(for: .app)
        XCTAssertNil(model.pairing)
        XCTAssertEqual(model.addDevice, .needsTailscale)
        XCTAssertEqual(try base.tokens.cancelPairCodes(), 0, "a code was made with no way to use it")
    }

    /// The base's Tailscale name (MagicDNS) is preferred to its address; this Mac's own Tailscale address otherwise; nil
    /// without Tailscale. A 100.x address that isn't Tailscale's own never stands in.
    func testThePairingAddressPrefersTheTailscaleName() {
        let own = ["100.101.102.103", "fd7a:115c:a1e0::abcd"]
        let running = ["http://192.168.1.20:7788", "http://simons-mac-studio.tail2b4c.ts.net:7788", "http://100.101.102.103:7788"]
        XCTAssertEqual(HomeBase.pairingHost(ownTailscale: own, addresses: running), "simons-mac-studio.tail2b4c.ts.net")
        XCTAssertEqual(HomeBase.pairingHost(ownTailscale: own, addresses: ["http://192.168.1.20:7788", "http://100.101.102.103:7788"]), "100.101.102.103")
        XCTAssertEqual(HomeBase.pairingHost(ownTailscale: own, addresses: ["http://127.0.0.1:7788"]), "100.101.102.103")
        XCTAssertEqual(HomeBase.pairingHost(ownTailscale: ["fd7a:115c:a1e0::abcd"], addresses: []), "fd7a:115c:a1e0::abcd")
        XCTAssertNil(HomeBase.pairingHost(ownTailscale: [], addresses: running), "Tailscale isn't running now")
        XCTAssertNil(HomeBase.pairingHost(ownTailscale: ["192.168.1.5"], addresses: []))
    }

    /// The connect screen asks for the Tailscale address: anything else says so and keeps Connect off.
    func testTheConnectScreenAsksForATailscaleAddress() {
        let model = VaultBaseModel(service: VaultBaseFixture(.connectNotTailscale))
        XCTAssertEqual(model.address, "studio.local")
        XCTAssertEqual(model.addressProblem, "That isn't a Tailscale address. Type the one Add a device shows on the home base (….ts.net or 100.x.x.x).")
        XCTAssertFalse(model.canConnect)
        for typed in ["192.168.1.20", "http://10.0.0.5:7788", "studio", "8.8.8.8", "ts.net.evil.example"] {
            model.address = typed
            XCTAssertNotNil(model.addressProblem, typed)
            XCTAssertFalse(model.canConnect, typed)
        }
        for typed in ["simons-mac-studio.tail2b4c.ts.net", "http://simons-mac-studio.tail2b4c.ts.net:7788", "100.101.102.103", "100.101.102.103:7788",
                      "[fd7a:115c:a1e0::5]:7788", "localhost:7788", "127.0.0.1:7788"] {
            model.address = typed
            XCTAssertNil(model.addressProblem, typed)
            XCTAssertTrue(model.canConnect, typed)
        }
        model.address = ""
        XCTAssertNil(model.addressProblem, "nothing typed yet isn't a problem")
        XCTAssertFalse(model.canConnect)
        XCTAssertEqual(VaultBaseModel.connectWhy, "Pairing goes only over Tailscale, so no one else on the network can catch the code.")
        XCTAssertEqual(VaultPairingRoute.exampleAddress, "simons-mac-studio.tail2b4c.ts.net", "the field's placeholder")
        XCTAssertEqual(VaultBaseModel(service: VaultBaseFixture(.connect)).addressProblem, nil)
    }

    /// Pairing from this Mac to a home network address is refused before anything is sent, in FindGood's words, and
    /// nothing is kept.
    func testPairingAtAHomeNetworkAddressIsRefusedBeforeAnythingIsSent() async throws {
        let base = homeBase()
        let (model, service, _) = try baseScreen(base)
        model.service.setHomeBase(true)
        await service.settled()
        model.service.startPairing(for: .device)
        let code = try XCTUnwrap(model.pairing?.code)
        let mac = link()
        for address in ["192.168.1.20", "studio.local:\(model.port)", "10.0.0.5"] {
            do {
                _ = try await mac.pair(address: address, code: code, deviceName: "Travel Mac")
                XCTFail("paired at \(address)")
            } catch {
                XCTAssertTrue(error.localizedDescription.hasPrefix("Pair over Tailscale"), error.localizedDescription)
            }
        }
        XCTAssertNil(mac.base)
        XCTAssertTrue(base.tokens.list().isEmpty)
        // The connect screen says the same when Connect is pressed anyway.
        let client = VaultBaseModel(service: VaultBaseLive(link: mac, homeBase: homeBase("Other"), settingsURL: temp.appendingPathComponent("client-settings.json"),
                                                           appLibraries: { [] }, tailscale: { [] }))
        client.address = "192.168.1.20"
        client.service.connect(code: code)
        try await wait("refused") { if case .failed = client.connection { true } else { false } }
        guard case .failed(let why) = client.connection else { return XCTFail("\(client.connection)") }
        XCTAssertTrue(why.hasPrefix("Pair over Tailscale"), why)
        XCTAssertNoThrow(try base.tokens.pair(code: code, deviceName: "Travel Mac"), "the code wasn't used up")
    }
}
