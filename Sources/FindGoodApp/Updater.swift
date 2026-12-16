import SwiftUI
import Combine
import Sparkle

/// Sparkle updates. Only builds made by scripts/release.sh carry a feed (`SUFeedURL`, with `SUPublicEDKey`) in
/// Info.plist, so `swift run` and local `make-app.sh` builds never check or get offered a release. The feed is
/// https://updates.cutgood.org/findgood/appcast.xml; Sparkle checks at launch and every 6 hours.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()
    static let isEnabled = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil
    @Published private(set) var canCheckForUpdates = false
    private let controller: SPUStandardUpdaterController

    private init() {
        controller = SPUStandardUpdaterController(startingUpdater: Self.isEnabled, updaterDelegate: nil, userDriverDelegate: nil)
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheckForUpdates)
    }

    func checkForUpdates() { controller.checkForUpdates(nil) }
}

/// "Check for Updates…" in the app menu, under About FindGood. Absent from builds that don't update.
struct CheckForUpdatesCommand: Commands {
    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if Updater.isEnabled { CheckForUpdatesButton(updater: .shared) }
        }
    }
}

private struct CheckForUpdatesButton: View {
    @ObservedObject var updater: Updater

    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!updater.canCheckForUpdates)
    }
}
