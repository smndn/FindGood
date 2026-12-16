import XCTest
import SwiftUI
import AppKit
@testable import FindGoodApp

/// Settings fits the screen it opens on and scrolls inside (Simon, 2026-10-17: on a laptop its foot was under the Dock
/// and couldn't be scrolled to). With `FINDGOOD_SNAPSHOT_DIR` set, it is drawn at a laptop's height too.
@MainActor
final class SettingsWindowTests: XCTestCase {
    func testItOpensNoTallerThanTheScreenHasRoomFor() {
        XCTAssertEqual(SettingsWindow.fitted(screen: NSRect(x: 0, y: 0, width: 2_560, height: 1_400)), SettingsWindow.tallest, "a big screen: its usual height")
        XCTAssertEqual(SettingsWindow.fitted(screen: NSRect(x: 0, y: 0, width: 1_470, height: 830)), 830 - 28 - 32, "a laptop: the title bar and a margin off")
        XCTAssertEqual(SettingsWindow.fitted(screen: NSRect(x: 0, y: 0, width: 1_024, height: 300)), 360, "never squashed to nothing")
        XCTAssertEqual(SettingsWindow.fitted(screen: nil), SettingsWindow.tallest)
    }

    func testTheFormScrollsToItsFootInAShortWindow() throws {
        let host = NSHostingView(rootView: settings(height: 600))
        XCTAssertEqual(host.fittingSize.height, 600, accuracy: 1, "the height it's given, not the whole form's")
        let size = NSSize(width: 560, height: 600)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let scroll = try XCTUnwrap(Self.scrollView(in: host), "the form scrolls")
        let document = try XCTUnwrap(scroll.documentView)
        XCTAssertGreaterThan(document.frame.height, scroll.contentView.bounds.height + 200, "more form than window")
        try draw(host, "settings-600.png")
        // Scrolled to the foot: the last section, "Take hunts from CutGood", is there to reach.
        let foot = document.isFlipped ? document.frame.height - scroll.contentView.bounds.height : 0
        scroll.contentView.scroll(to: NSPoint(x: 0, y: foot))
        scroll.reflectScrolledClipView(scroll.contentView)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(scroll.contentView.bounds.maxY, document.isFlipped ? document.frame.height : scroll.contentView.bounds.height, accuracy: 1)
        try draw(host, "settings-600-foot.png")
    }

    /// The first scroll view inside `view`, outermost first.
    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews { if let found = scrollView(in: child) { return found } }
        return nil
    }

    /// Writes `view` to `FINDGOOD_SNAPSHOT_DIR` when it is set.
    private func draw(_ view: NSView, _ name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["FINDGOOD_SNAPSHOT_DIR"], !path.isEmpty else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent(name))
    }

    private func settings(height: CGFloat) -> some View {
        SettingsWindow(height: height).environmentObject(ReviewModel(startup: false)).environmentObject(GoodJunkModel())
            .environment(\.colorScheme, .light)
    }
}
