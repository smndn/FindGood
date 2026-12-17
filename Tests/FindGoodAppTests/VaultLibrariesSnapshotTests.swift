import XCTest
import SwiftUI
import AppKit
@testable import FindGoodKit
@testable import FindGoodApp

/// The Libraries page, New Library's three steps, Rename, What to look for, Locations and "Where it is", drawn
/// offscreen from `VaultLibrariesFixture` in light and dark, as PNGs in `FINDGOOD_SNAPSHOT_DIR` (skipped when it isn't
/// set). Nothing reads a drive, the network or the AI.
@MainActor
final class VaultLibrariesSnapshotTests: XCTestCase {
    private func folder() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["FINDGOOD_SNAPSHOT_DIR"], !path.isEmpty else {
            throw XCTSkip("Set FINDGOOD_SNAPSHOT_DIR to draw the snapshots.")
        }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Draws `view` at `width` (and `height`, else its own), light and dark: `<name>-light.png`, `<name>-dark.png`.
    private func render<V: View>(_ view: V, width: CGFloat, height: CGFloat? = nil, _ name: String, darkToo: Bool = true) throws {
        let out = try folder()
        for dark in darkToo ? [false, true] : [false] {
            let root = view.environment(\.colorScheme, dark ? .dark : .light).tint(Palette.blue)
            let host = NSHostingView(rootView: AnyView(root.frame(width: width, height: height)))
            let fitted = height ?? host.fittingSize.height
            let size = NSSize(width: width, height: max(80, fitted))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let url = out.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        }
    }

    private func model(raidOnline: Bool = true, signedIn: Bool = true, driveReady: Bool = true, empty: Bool = false,
                       whereabouts: VaultLibrariesFixture.Whereabouts = .threeRoutes, role: VaultLibrariesFixture.Role = .base) -> VaultLibrariesModel {
        VaultLibrariesModel(source: VaultLibrariesFixture(raidOnline: raidOnline, signedIn: signedIn, googleDriveReady: driveReady,
                                                          whereabouts: whereabouts, empty: empty, role: role))
    }

    private var record: ClipRecord {
        ClipRecord(id: "fg1-snapshot", source: .init(root: "/nowhere", relativePath: "MAY-26/BOM-KUL-ADL/X4/VID_20260512_101500_00_012.mp4",
                                                     byteSize: 2_100_000_000, modified: Date(timeIntervalSince1970: 1_778_000_000)))
    }

    // MARK: Libraries page

    func testLibrariesPage() throws {
        // LocalRAID switched off: its pills say so and the B-roll card says what still works.
        try render(VaultLibrariesPage(model: model(raidOnline: false)), width: 1400, height: 1720, "libraries-raid-off")
        try render(VaultLibrariesPage(model: model()), width: 1100, height: 1500, "libraries-narrow", darkToo: false)
        try render(VaultLibrariesPage(model: model(empty: true, role: .standalone)), width: 1100, height: 900, "libraries-empty")
    }

    /// The page as each Mac sees it: the Studio (home base), the laptop with PNYSSD (travel Mac), a Mac on its own.
    func testLibrariesPageForEachRole() throws {
        try render(VaultLibrariesPage(model: model()), width: 1400, height: 1900, "libraries-role-base")
        try render(VaultLibrariesPage(model: model(role: .travel)), width: 1400, height: 1900, "libraries-role-travel")
        try render(VaultLibrariesPage(model: model(driveReady: false, role: .standalone)), width: 1400, height: 1900, "libraries-role-standalone", darkToo: false)
        try render(VaultStorageMapPanel(map: model(role: .travel).map).padding(20), width: 1200, "map-travel")
    }

    /// The page in the Search window, under the header's Libraries tab.
    func testLibrariesInTheSearchWindow() throws {
        let review = ReviewModel(startup: false)
        let libraries = model(raidOnline: false)
        libraries.isShowing = true
        let window = SearchWindow(libraries: libraries)
            .environmentObject(review)
            .environmentObject(review.search)
            .environmentObject(review.music)
            .environmentObject(review.publicDomain)
            .environmentObject(GoodJunkModel())
        try render(window, width: 1600, height: 980, "libraries-window", darkToo: false)
    }

    // MARK: New library

    func testNewLibrarySteps() throws {
        let m = model()
        var draft = NewLibraryDraft()
        try render(VaultNewLibrarySheet(model: m, step: .what, draft: draft), width: 700, "new-1-what-empty", darkToo: false)
        draft.name = "Tech B-roll"
        draft.org = "Simon Dean (Tech)"
        draft.orgId = VaultLibrariesFixture.tech.id
        try render(VaultNewLibrarySheet(model: m, step: .what, draft: draft), width: 700, "new-1-what")
        try render(VaultNewLibrarySheet(model: model(signedIn: false), step: .what, draft: NewLibraryDraft(name: "Birds")), width: 700, "new-1-signed-out", darkToo: false)

        var editing = VaultBriefEditing(preset: .tech, words: "The brand and product, exact model, where it's filmed, the date, packaging")
        editing.hints["models"] = "the exact model when it can be read: iPhone 17 Pro, RTX 5090. Empty rather than a guess"
        try render(VaultNewLibrarySheet(model: m, step: .lookFor, draft: draft, editing: editing), width: 700, "new-2-look-for")
        try render(VaultNewLibrarySheet(model: m, step: .lookFor, draft: draft, editing: VaultBriefEditing(preset: .aviation, words: "Aircraft type and airline, the airport, cabin class")),
                   width: 700, "new-2-aviation", darkToo: false)
        try render(VaultNewLibrarySheet(model: m, step: .lookFor, draft: draft, editing: VaultBriefEditing(preset: .wildlife)), width: 700, "new-2-wildlife", darkToo: false)

        draft.masterPath = "/Volumes/LocalRAID/SimonDeanTech/RawFootage"
        draft.googleDrive = true
        draft.drivePath = "gdrive:SimonDeanTech/RawFootage"
        try render(VaultNewLibrarySheet(model: m, step: .files, draft: draft, editing: editing), width: 700, "new-3-files")
        try render(VaultNewLibrarySheet(model: model(driveReady: false), step: .files, draft: NewLibraryDraft(name: "Tech B-roll", org: "Simon Dean (Tech)"), editing: editing),
                   width: 700, "new-3-files-no-drive", darkToo: false)
    }

    // MARK: Rename, what to look for, locations

    func testLibrarySheets() throws {
        let m = model(raidOnline: false)
        let broll = try XCTUnwrap(m.libraries.first)
        var old = broll
        old.name = "B-Roll"; old.formerNames = []
        try render(VaultLibrariesRenameSheet(model: m, library: old, name: "Flight Formula B-roll"), width: 500, "rename")

        var editing = VaultBriefEditing(brief: .aviation)
        XCTAssertEqual(editing.draft.brief, Brief.aviation, "opened as saved: no change, no reading again")
        editing.words += ", lounge brand"
        try render(VaultLibrariesBriefSheet(model: m, library: broll, editing: editing), width: 680, "what-to-look-for")

        try render(VaultLibrariesLocationsSheet(model: m, library: broll), width: 580, "locations")
        let overlay = try XCTUnwrap(m.libraries.first { $0.kind == .foundOnline })
        try render(VaultLibrariesLocationsSheet(model: m, library: overlay), width: 580, "locations-drive-not-set-up", darkToo: false)

        m.needsALook = VaultLibrariesFixture.defaultNeedsALook()
        try render(VaultNeedsALookSheet(model: m, library: broll), width: 620, "needs-a-look")

        var preVault = broll
        preVault.needsSetUp = true
        preVault.setUpMasterPath = "/Volumes/LocalRAID/FlightFormula/RawFootage"
        try render(VaultLibrariesSetUpSheet(model: m, library: preVault), width: 540, "setup-vault", darkToo: false)
    }

    // MARK: Where it is

    func testWhereIsThisClip() throws {
        let record = self.record
        func panel(_ whereabouts: VaultLibrariesFixture.Whereabouts) throws -> some View {
            let m = model(raidOnline: false, whereabouts: whereabouts)
            let found = try XCTUnwrap(m.source.whereIs(record, section: 12...31))
            return VaultToneReader { tone in
                VStack(alignment: .leading, spacing: 12) {
                    Text("A Malaysia Airlines A330 pushes back at Kuala Lumpur at dusk").font(Palette.display(18))
                    VaultClipWhere(record: record, section: 12...31, model: m, whereabouts: found)
                }
                .padding(20)
                .background(tone.paper)
            }
        }
        try render(try panel(.threeRoutes), width: 400, "where-three-routes")
        try render(try panel(.none), width: 400, "where-no-route")
        try render(try panel(.here), width: 400, "where-here")
    }

    // MARK: Words

    func testWords() {
        XCTAssertEqual(LibraryWords.size(9_700_000_000_000), "9.7 TB")
        XCTAssertEqual(LibraryWords.size(148_000_000_000), "148 GB")
        XCTAssertEqual(LibraryWords.hours(403 * 3600), "403 hours")
        XCTAssertEqual(LibraryWords.time(5), "5 s")
        XCTAssertEqual(LibraryWords.time(40), "about 40 s")
        XCTAssertEqual(LibraryWords.time(125), "about 2 min")
        let section = VaultRoute(kind: .base, locationId: "loc_studio", address: "", canSendSection: true, bytes: 1, estimatedSeconds: 5)
        XCTAssertEqual(LibraryWords.route(section, name: "Studio", section: 12...31), "Just 0:12–0:31 from the Studio")
        let drive = VaultRoute(kind: .drive, locationId: "loc_gdrive", address: "", canSendSection: false, bytes: 1, estimatedSeconds: 40)
        XCTAssertEqual(LibraryWords.route(drive, name: "Google Drive", section: 12...31), "From Google Drive")

        let fixture = VaultLibrariesFixture(raidOnline: false)
        let broll = fixture.libraries[0]
        XCTAssertEqual(broll.locations.map(\.pillText), ["LocalRAID · off", "PNYSSD · off", "Google Drive · 32% backed up"])
        XCTAssertEqual(VaultLibrariesFixture(role: .travel).libraries[0].locations[1].pillText, "PNYSSD · 1.9 TB here")
        XCTAssertEqual(VaultLibrariesFixture().libraries[0].locations[0].pillText, "LocalRAID · master")
        let groups = VaultLibrariesModel(source: fixture).groups.map(\.title)
        XCTAssertEqual(groups, ["Flight Formula", "Simon Dean (Tech)", "Every organisation"])
    }

    /// Rename, a new brief and a new library reach the source and the page.
    func testActionsReachTheSource() async throws {
        let m = model()
        let id = m.libraries[0].id
        await m.rename(id, to: "  FF B-roll ")
        XCTAssertEqual(m.library(id)?.name, "FF B-roll")
        XCTAssertEqual(m.library(id)?.formerNames, ["B-Roll", "Flight Formula B-roll"])

        let brief = BriefDrafter.draft(words: "airline, aircraft", preset: .aviation).brief
        await m.setBrief(id, brief)
        XCTAssertEqual(m.library(id)?.brief, brief)

        var draft = NewLibraryDraft(kind: .ownFootage, name: "Birds", org: "Simon Dean (Tech)", masterPath: "/Volumes/LocalRAID/Birds/RawFootage")
        draft.brief = BriefDrafter.draft(words: "species, park", preset: .wildlife)
        XCTAssertTrue(draft.canCreate)
        await m.create(draft)
        let made = try XCTUnwrap(m.libraries.last)
        XCTAssertEqual(made.name, "Birds")
        XCTAssertTrue(VaultID.isValid(made.id, prefix: "lib"))
        XCTAssertEqual(made.brief?.facets.map(\.key), ["species", "park"])
        XCTAssertEqual(made.master?.location.name, "LocalRAID")
        XCTAssertNil(m.sheet)
    }
}
