import XCTest
@testable import FindGoodKit
@testable import FindGoodApp

/// Where everything lives: this Mac's part, the map's three places, each library's four parts and the setup steps,
/// from `VaultLibrariesFixture` (the Studio, the laptop with PNYSSD, a Mac on its own). Nothing reads a drive.
@MainActor
final class VaultStorageMapTests: XCTestCase {
    private func map(_ role: VaultLibrariesFixture.Role, driveReady: Bool = true, raidOnline: Bool = true) -> VaultStorageMap {
        VaultLibrariesModel(source: VaultLibrariesFixture(raidOnline: raidOnline, googleDriveReady: driveReady, role: role)).map
    }

    private func parts(_ role: VaultLibrariesFixture.Role, library: Int = 0) -> [VaultLibraryPart] {
        let fixture = VaultLibrariesFixture(role: role)
        return VaultLibraryPart.parts(of: fixture.libraries[library], role: fixture.thisMac.role)
    }

    func testTheHomeBaseHoldsTheMasterCataloguesAndState() throws {
        let map = map(.base)
        XCTAssertEqual(map.role, .homeBase(running: true))
        XCTAssertEqual(map.places.map(\.kind), [.travelMirror, .homeBase, .driveBackup])
        let base = try XCTUnwrap(map.place(.homeBase))
        XCTAssertTrue(base.isThisMac)
        XCTAssertEqual(base.subtitle, "This Mac · answering")
        let names = base.drives.map(\.name)
        XCTAssertTrue(names.contains("LocalRAID"), "the master archive")
        XCTAssertTrue(names.contains("SimonBotStudioSSD"), "the catalogues and the base's state")
        XCTAssertTrue(base.drives.contains { $0.holds == "Master archive (add-only) for Flight Formula B-roll and Tech B-roll" })
        XCTAssertEqual(base.drives.filter { $0.name == "LocalRAID" }.count, 1, "one line per drive, whatever libraries use it")
        XCTAssertNil(base.drives.first { $0.name == "LocalRAID" }?.path, "two folders on it: no single path")
        XCTAssertTrue(base.drives.contains { $0.holds.hasPrefix("Base state") && $0.path == "/Volumes/SimonBotStudioSSD/FindGoodBase" })
        // PNYSSD is with the laptop: away, not off.
        let mirror = try XCTUnwrap(map.place(.travelMirror))
        XCTAssertFalse(mirror.isThisMac)
        XCTAssertEqual(mirror.drives.first?.state, .away("with your travel Mac"))
        XCTAssertTrue(map.isSetUp)
        XCTAssertEqual(map.steps.first { $0.id == "pair" }?.state, .done)
    }

    func testTheRaidSwitchedOffOnTheBaseIsANote() throws {
        let base = try XCTUnwrap(map(.base, raidOnline: false).place(.homeBase))
        XCTAssertEqual(base.drives.first { $0.name == "LocalRAID" }?.state, .off("switched off"))
        XCTAssertTrue(base.notes.contains { $0.caution && $0.text.hasPrefix("LocalRAID is switched off") })
    }

    func testTheTravelMacSaysWhatIsOnlyOnItsDriveAndWhatWaitsToSync() throws {
        let map = map(.travel)
        XCTAssertEqual(map.role, .travelMac(base: "Studio", reachable: false))
        let mirror = try XCTUnwrap(map.place(.travelMirror))
        XCTAssertTrue(mirror.isThisMac)
        XCTAssertEqual(mirror.subtitle, "PNYSSD")
        XCTAssertEqual(mirror.drives.first?.state, .here)
        XCTAssertEqual(mirror.notes.map(\.text), [
            "12 changes on PNYSSD waiting to sync to the Studio.",
            "4 clips are only on PNYSSD: not on the Studio or Google Drive yet.",
        ])
        // The RAID is at home, as it should be: never "switched off" on a laptop.
        let base = try XCTUnwrap(map.place(.homeBase))
        XCTAssertFalse(base.isThisMac)
        XCTAssertEqual(base.drives.first { $0.name == "LocalRAID" }?.state, .away("at the Studio"))
        XCTAssertTrue(base.notes.isEmpty)
        XCTAssertEqual(map.steps.first { $0.id == "sync" }?.state, .next)
        XCTAssertFalse(map.isSetUp)

        let broll = parts(.travel)
        XCTAssertEqual(broll.map(\.kind), [.footage, .catalogue, .mirror, .backup])
        XCTAssertEqual(broll[0].health, .away)
        XCTAssertTrue(broll[0].status.hasPrefix("At the Studio, not on this Mac"))
        XCTAssertEqual(broll[1].place, "PNYSSD")
        XCTAssertTrue(broll[1].status.hasPrefix("A copy"))
        XCTAssertEqual(broll[2].badges, [.init(text: "12 to sync", caution: false), .init(text: "4 only here", caution: true)])
        XCTAssertEqual(broll[2].health, .caution)
        // The Overlay's catalogue is on the Studio's SSD: at home, not switched off.
        let overlay = parts(.travel, library: 1)
        XCTAssertEqual(overlay[1].health, .away)
        XCTAssertTrue(overlay[1].status.hasPrefix("At the Studio, not on this Mac"))
    }

    func testAMacOnItsOwnIsAskedToChooseItsPart() throws {
        let map = map(.standalone, driveReady: false)
        XCTAssertEqual(map.role, .standalone)
        XCTAssertEqual(map.steps.first?.id, "role")
        XCTAssertEqual(map.steps.first?.action, .settings(VaultSettingsTab.base))
        let setUp = try XCTUnwrap(map.steps.first { $0.id == "libraries" })
        XCTAssertEqual(setUp.state, .next)
        XCTAssertEqual(setUp.action, .setUp("lib_simondeantechbroll000000"))
        XCTAssertEqual(map.steps.last?.state, .later, "the backup is set up on the home base")
        XCTAssertFalse(try XCTUnwrap(map.place(.homeBase)).isSetUp)
        XCTAssertFalse(try XCTUnwrap(map.place(.driveBackup)).isSetUp)
    }

    func testTheDriveBackupIsFootageOnlyAndNeverHoldsTheCatalogue() throws {
        XCTAssertTrue(VaultWhereWords.driveHolds.contains("Footage only: no catalogue, ratings or tags."))
        XCTAssertTrue(VaultWhereWords.goodJunk.hasPrefix("Good Junk holds none of your library"))
        let backup = try XCTUnwrap(map(.base).place(.driveBackup))
        XCTAssertEqual(backup.subtitle, "32% of 13 TB copied")
        XCTAssertTrue(backup.notes.contains { $0.text == "Tech B-roll isn't in the backup." })
        let overlay = parts(.base, library: 1)
        XCTAssertEqual(overlay.last?.status, "Asked for, not set up yet (Settings › Backup, on the home base)")
        XCTAssertEqual(parts(.base).last?.share.map { ($0 * 100).rounded() }, 32)
    }

    func testPublicDomainIsOneReadOnlyRowAndNotOnTheMap() throws {
        let fixture = VaultLibrariesFixture()
        let publicDomain = try XCTUnwrap(fixture.libraries.first { $0.kind == .publicDomain })
        let parts = VaultLibraryPart.parts(of: publicDomain, role: fixture.thisMac.role)
        XCTAssertEqual(parts.map(\.kind), [.footage])
        XCTAssertEqual(parts.first?.role, "read only")
        XCTAssertFalse(map(.base).places.flatMap(\.drives).contains { $0.name == "Warehouse" })
    }

    func testThisMacFromTheHomeBaseSettingsAndThePairing() {
        let base = VaultLibrariesLive.thisMac(settings: HomeBaseSettings(isOn: true, masterRoot: "/x/RawFootage", driveRemote: "gdrive:x"),
                                              running: true, paired: nil, reachable: false, pairedMacs: ["Laptop"], driveReady: true, backup: nil)
        XCTAssertEqual(base.role, .homeBase(running: true))
        XCTAssertEqual(base.tripsGoTo, "/x/RawFootage")
        XCTAssertEqual(base.backup, .ready(done: 0, total: 0, remote: "gdrive:x"))
        let travel = VaultLibrariesLive.thisMac(settings: HomeBaseSettings(), running: false,
                                                paired: PairedBase(url: URL(string: "http://studio.tail2b4c.ts.net:7788")!, name: "Studio"),
                                                reachable: true, pairedMacs: [], driveReady: false, backup: nil)
        XCTAssertEqual(travel.role, .travelMac(base: "Studio", reachable: true))
        XCTAssertNil(travel.tripsGoTo)
        XCTAssertEqual(travel.backup, .notSetUp)
        let alone = VaultLibrariesLive.thisMac(settings: HomeBaseSettings(), running: false, paired: nil, reachable: false, pairedMacs: [],
                                               driveReady: false, backup: nil)
        XCTAssertEqual(alone.role, .standalone)
    }

    func testSettingsRoleSectionFollowsTheBaseModel() {
        XCTAssertEqual(VaultRoleSection.role(VaultBaseModel(service: VaultBaseFixture(.base))), .homeBase(running: true))
        XCTAssertEqual(VaultRoleSection.role(VaultBaseModel(service: VaultBaseFixture(.connected))), .travelMac(base: GatherFixture.thisMac, reachable: true))
        XCTAssertEqual(VaultRoleSection.role(VaultBaseModel(service: VaultBaseFixture(.connect))), .standalone)
        let lines = VaultRoleSection.lines(VaultBaseModel(service: VaultBaseFixture(.base)))
        XCTAssertEqual(lines.map(\.title), ["Master archive", "Catalogues", "Base state", "Travel Macs"])
        XCTAssertEqual(lines.last?.detail, "Simon's MacBook Pro (PNYSSD)")
    }
}
