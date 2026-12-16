import XCTest
@testable import FindGoodKit
@testable import FindGoodApp

/// Safety review H13: a normal launch never shows made-up whereabouts ("On LocalRAID · the master copy", "On Google
/// Drive · backed up") on a real clip. The made-up libraries are only for `--vault-fixture` and snapshots.
@MainActor
final class VaultFixtureGateTests: XCTestCase {
    func testTheAppsWhereItIsIsRealUnlessAskedForTheFixture() throws {
        // This run wasn't started with --vault-fixture, as the app normally isn't.
        XCTAssertFalse(CommandLine.arguments.contains("--vault-fixture"))
        XCTAssertFalse(VaultFixtures.isOn)

        // The app's model (what ClipDetail's "Where it is" asks by default) reads the real libraries.
        let model = VaultLibrariesModel.shared
        XCTAssertTrue(model.source is VaultLibrariesLive, "\(type(of: model.source))")
        XCTAssertFalse(model.source is VaultLibrariesFixture)
        XCTAssertTrue(VaultClipWhere(record: realClip(locations: nil)).model === model)

        // A real clip: no whereabouts from before the vault, and none from location ids it doesn't know (the fixture's).
        XCTAssertNil(model.source.whereIs(realClip(locations: nil), section: nil))
        let madeUp = [VaultLibrariesFixture.raid, VaultLibrariesFixture.drive, VaultLibrariesFixture.travel].map {
            ClipLocation(at: $0.id, role: .original, sha256: String(repeating: "a", count: 64), verified: Date())
        }
        XCTAssertNil(VaultLibrariesLive().whereIs(realClip(locations: madeUp), section: nil))

        // The fixture, by contrast, answers for any clip at all: that is why it must never be the app's.
        XCTAssertNotNil(VaultLibrariesFixture().whereIs(realClip(locations: nil), section: nil))
    }

    private func realClip(locations: [ClipLocation]?) -> ClipRecord {
        var record = ClipRecord(id: "fg1-0123456789abcdef01234567",
                                source: .init(root: "/Volumes/Nowhere/Archive", relativePath: "MAY-26/BOM-KUL-ADL/X4/VID_0001.mp4",
                                              byteSize: 2_100_000_000, modified: Date(timeIntervalSince1970: 1_778_000_000)))
        record.locations = locations
        return record
    }
}
