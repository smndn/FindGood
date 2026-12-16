import SwiftUI
import AppKit
import FindGoodKit

@main
struct FindGoodApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model: ReviewModel
    @StateObject private var goodJunk = GoodJunkModel()

    init() {
        Self.carryOverSettings()
        _model = StateObject(wrappedValue: ReviewModel())
    }

    var body: some Scene {
        // Search: the footage on the drives, which is what you use FindGood for.
        WindowGroup("FindGood", id: "search") {
            SearchWindow()
                .environmentObject(model)
                .environmentObject(model.search)
                .environmentObject(model.music)
                .environmentObject(model.publicDomain)
                .environmentObject(goodJunk)
                // CutGood's Open in FindGood, and the optional Good Junk sign-in returning (hunts from
                // CutGood start once it's back). Links come to this window rather than a new one.
                .modifier(OpensLinks(model: model, goodJunk: goodJunk, inSearch: true))
                .modifier(SnapshotOpensSettings())
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .task {
                    goodJunk.attach(model)
                    if !VaultFixtures.isOn { VaultLibrariesModel.connect(model) }
                    if GatherFixture.isOn { GatherFixture.install(model, goodJunk) } else { await goodJunk.restore() }
                }
                .onChange(of: model.overlayURL) { goodJunk.restartWorker() }
                .onChange(of: model.libraryURL) { goodJunk.restartWorker() }
                .frame(minWidth: 1100, minHeight: 700)
                .preferredColorScheme(.light)
                .tint(Palette.blue)
        }
        .defaultSize(width: 1600, height: 980)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CheckForUpdatesCommand()
            GoCommands(model: model)
        }

        // Gather: bringing footage in, from the archive into B-roll and from the web into Overlay.
        // Runs belong to the app, so closing this window doesn't stop them.
        Window("Gather", id: "gather") {
            GatherWindow()
                .environmentObject(model)
                .environmentObject(model.review)
                .environmentObject(model.music)
                .environmentObject(goodJunk)
                .modifier(OpensLinks(model: model, goodJunk: goodJunk, inSearch: false))
                .frame(minWidth: 1200, minHeight: 720)
                .preferredColorScheme(.light)
                .tint(Palette.blue)
        }
        .defaultSize(width: 1560, height: 960)
        .windowStyle(.hiddenTitleBar)

        // Settings (⌘,): which AI does each job.
        Settings {
            // AI (which AI does each job), Home base and Backup.
            VaultSettingsTabs { SettingsWindow() }
                .environmentObject(model)
                .environmentObject(goodJunk)
                .preferredColorScheme(.light)
        }
    }

    /// Builds before 0.1.0 were `com.cutgood.findgood`; bring their library, source and AI settings across once.
    private static func carryOverSettings() {
        let defaults = UserDefaults.standard
        guard Bundle.main.bundleIdentifier == "org.cutgood.findgood", !defaults.bool(forKey: "carriedOverSettings"),
              let old = UserDefaults(suiteName: "com.cutgood.findgood") else { return }
        for key in ["library", "source", "overlay", "model", "effort", "sheetPlan", "useFallback", "jobs"] where defaults.object(forKey: key) == nil {
            if let value = old.object(forKey: key) { defaults.set(value, forKey: key) }
        }
        defaults.set(true, forKey: "carriedOverSettings")
    }
}

/// Run from a plain executable (not a bundled .app), so it asks to be a regular app with a
/// Dock icon and key windows.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // `--render-settings <file.png>` (with `--settings-height <points>`): draws Settings offscreen, never brought
        // forward, then quits (for a Mac whose screen another app is using).
        if let at = CommandLine.arguments.firstIndex(of: "--render-settings"), at + 1 < CommandLine.arguments.count {
            NSApp.setActivationPolicy(.accessory)
            Self.renderSettings(to: URL(fileURLWithPath: CommandLine.arguments[at + 1]))
            return
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if Updater.isEnabled { _ = Updater.shared }   // checks at launch, then every 6 hours
        // The home base starts with the app only when it was left on (Settings › Home base); nothing else at launch.
        if !VaultFixtures.isOn, !CommandLine.arguments.contains("--snapshot"), HomeBaseSettings.load().isOn {
            MainActor.assumeIsolated { _ = VaultBaseModel.shared }
        }
        // A trip left sending carries on (to the paired base, or into this one), without opening Ingest.
        if !VaultFixtures.isOn, !CommandLine.arguments.contains("--snapshot") {
            MainActor.assumeIsolated { _ = VaultIngestLive.resumeAtLaunch() }
        }
        // `--snapshot <file.png>`: draws the window into a PNG once it has settled, then quits.
        // Checks the layout without needing screen-recording permission.
        let arguments = CommandLine.arguments
        if let at = arguments.firstIndex(of: "--snapshot"), at + 1 < arguments.count {
            let output = URL(fileURLWithPath: arguments[at + 1])
            let settings = arguments.contains("--settings")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                // `--settings`: opens Settings and draws it, at its own size.
                if settings { return }   // `SnapshotOpensSettings` opens it
                Self.snapshotWindow?.setFrame(NSRect(x: 40, y: 40, width: 1720, height: 1040), display: true)
            }
            let delay = arguments.firstIndex(of: "--snapshot-delay").flatMap { Double(arguments[$0 + 1]) } ?? 5
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if let view = Self.snapshotWindow?.contentView,
                   let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    try? bitmap.representation(using: .png, properties: [:])?.write(to: output)
                }
                NSApp.terminate(nil)
                // An open sheet can hold terminate off; the snapshot is written, so leave anyway.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { exit(0) }
            }
        }
    }

    @MainActor static func renderSettings(to output: URL) {
        let model = ReviewModel(), goodJunk = GoodJunkModel()
        let arguments = CommandLine.arguments
        let height = arguments.firstIndex(of: "--settings-height").flatMap { $0 + 1 < arguments.count ? Double(arguments[$0 + 1]) : nil }
        let host = NSHostingView(rootView: SettingsWindow(height: height.map { CGFloat($0) }).environmentObject(model).environmentObject(goodJunk)
            .preferredColorScheme(.light))
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            let size = NSSize(width: 560, height: host.fittingSize.height)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: output)
            }
            exit(0)
        }
    }

    /// The window a `--snapshot` draws: Gather's with `--gather`, else Search's.
    static var snapshotWindow: NSWindow? {
        // `--open-picker Finder --snapshot-popover`: draws the open model picker instead.
        if CommandLine.arguments.contains("--snapshot-sheet"), let sheet = NSApp.windows.first(where: \.isSheet) { return sheet }
        if CommandLine.arguments.contains("--snapshot-popover"), let popover = NSApp.windows.first(where: { $0.className.contains("Popover") }) {
            return popover
        }
        if CommandLine.arguments.contains("--settings") {
            return NSApp.windows.first { $0.isVisible && ($0.identifier?.rawValue.contains("Settings") == true || $0.title.contains("Settings")) }
                ?? NSApp.keyWindow
        }
        let gather = CommandLine.arguments.contains("--gather")
        return NSApp.windows.first { $0.isVisible && ($0.title == "Gather") == gather }
    }

    /// Run before quitting (at most a few seconds): the Good Junk worker gives its hunt back to the queue.
    @MainActor static var beforeQuit: (@Sendable () async -> Void)?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let work = Self.beforeQuit else { return .terminateNow }
        Self.beforeQuit = nil
        var replied = false
        let reply = { if !replied { replied = true; NSApp.reply(toApplicationShouldTerminate: true) } }
        Task { @MainActor in await work(); reply() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { reply() }
        return .terminateLater
    }

    // Stays open with no windows, like other Mac apps: a Gather run carries on in the background.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct GoCommands: Commands {
    @ObservedObject var model: ReviewModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandMenu("Go") {
            Button("B-roll") { openWindow(id: "search"); model.search.scope = .broll; VaultLibrariesModel.shared.isShowing = false }.keyboardShortcut("1")
            Button("Overlay") { openWindow(id: "search"); model.search.scope = .overlay; VaultLibrariesModel.shared.isShowing = false }.keyboardShortcut("2")
            Button("Memes") { openWindow(id: "search"); model.search.scope = .memes; VaultLibrariesModel.shared.isShowing = false }.keyboardShortcut("3")
            Button("Music") { openWindow(id: "search"); model.search.scope = .music; VaultLibrariesModel.shared.isShowing = false }.keyboardShortcut("4")
            Button("Public Domain") { openWindow(id: "search"); model.search.scope = .publicDomain; VaultLibrariesModel.shared.isShowing = false }.keyboardShortcut("5")
            Button("Libraries") { openWindow(id: "search"); VaultLibrariesModel.shared.isShowing = true }.keyboardShortcut("6")
            Divider()
            Button("Gather…") { openWindow(id: "gather") }.keyboardShortcut("g", modifiers: [.command, .shift])
        }
        // The shot index (docs/SHOT_LANGUAGE.md): its progress, and Stop, are in Gather's job bar.
        CommandMenu("Shots") {
            Button("Index Overlay Shots") { openWindow(id: "gather"); model.indexShots(.overlay) }
                .disabled(model.overlayURL == nil || model.job != nil)
            Button("Index B-roll Shots") { openWindow(id: "gather"); model.indexShots(.broll) }
                .disabled(model.libraryURL == nil || model.job != nil)
            Divider()
            Button("Find Overlay Shots Without the AI") { openWindow(id: "gather"); model.indexShots(.overlay, describe: false) }
                .disabled(model.overlayURL == nil || model.job != nil)
            Button("Find B-roll Shots Without the AI") { openWindow(id: "gather"); model.indexShots(.broll, describe: false) }
                .disabled(model.libraryURL == nil || model.job != nil)
        }
        // A link on the clipboard, saved into the Overlay library's Memes folder (docs/OWN_MEDIA.md section 2).
        CommandGroup(after: .pasteboard) {
            Button("Paste Link into Memes") { openWindow(id: "search"); model.search.scope = .memes; model.pasteLink() }
                .keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(model.overlayURL == nil)
        }
    }
}

/// `--snapshot … --settings`: opens Settings for the snapshot to draw.
struct SnapshotOpensSettings: ViewModifier {
    @Environment(\.openSettings) private var openSettings
    func body(content: Content) -> some View {
        content.task {
            guard CommandLine.arguments.contains("--settings") else { return }
            try? await Task.sleep(for: .seconds(1))
            openSettings()
        }
    }
}

/// The app's links: a clip (`org.cutgood.findgood://clip?…`, `ClipLink`) opens in Search, brought
/// forward; `org.cutgood.findgood://settings` opens Settings (CutGood's Models settings link here);
/// anything else is Clerk's sign-in returning.
struct OpensLinks: ViewModifier {
    let model: ReviewModel
    let goodJunk: GoodJunkModel
    let inSearch: Bool
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    func body(content: Content) -> some View {
        content.onOpenURL { url in
            if url.scheme == ClipLink.scheme, url.host == "settings" {
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
                return
            }
            guard let link = ClipLink.parse(url) else { Task { await goodJunk.handle(url) }; return }
            // Only Gather is open: Search opens beside it.
            if !inSearch { openWindow(id: "search") }
            NSApp.activate(ignoringOtherApps: true)
            model.open(link)
        }
    }
}
