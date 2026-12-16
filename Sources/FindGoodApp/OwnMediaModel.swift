import SwiftUI
import AppKit
import FindGoodKit

/// Your own files in the Overlay library (docs/OWN_MEDIA.md): what CutGood drops into `Yours/` and `Memes/`
/// is taken in here on its own (`TakeIn`), on launch and whenever those folders change, and Paste a Link
/// saves a link straight into `Memes/`.
extension ReviewModel {
    /// Starts taking in the Overlay library's own files (again, when the library changed), and looks now.
    /// A look is cheap when nothing changed (`TakeIn`), and asks while one runs are merged into it.
    func startTakeIn(because trigger: LookTrigger = .launch) {
        guard let overlay = overlayLibrary, overlayInfo?.kind == .overlay, FileManager.default.fileExists(atPath: overlay.root.path) else {
            stopTakeIn()
            return
        }
        if takeInRoot == overlay.root, let takeIn {
            Task { await takeIn.look(overlay, because: trigger) }
            return
        }
        stopTakeIn()
        takeInRoot = overlay.root
        Task { [weak self] in
            // The classifier as Settings has it; without one, the free work is done and the file waits until one is there
            // (`refreshTakeInDescriber`), rather than being taken in again on every look.
            let ask = await OwnMedia.classifierAsk()
            guard let model = self, model.takeInRoot == overlay.root else { return }
            let takeIn = TakeIn(ask: ask) { event in Task { @MainActor [weak self] in self?.takeInEvent(event) } }
            model.takeIn = takeIn
            model.ownMediaWatch = OwnMediaWatch(library: overlay) { Task { await takeIn.look(overlay, because: .watch) } }
            await takeIn.look(overlay, because: trigger)
        }
    }

    /// The describer may have come or gone (Settings changed, a CLI signed in, the models were checked): the take-in
    /// uses it from now on, and files left waiting for one are described.
    func refreshTakeInDescriber() {
        guard let takeIn, let overlay = overlayLibrary else { return }
        Task {
            let ask = await OwnMedia.classifierAsk()
            await takeIn.describe(with: ask, library: overlay)
        }
    }

    func stopTakeIn() {
        ownMediaWatch?.stop()
        ownMediaWatch = nil
        takeIn = nil
        takeInRoot = nil
    }

    private func takeInEvent(_ event: TakeIn.Event) {
        switch event {
        case .status(let words):
            if takeInStatus != words { takeInStatus = words }
        case .done(let record, let root):
            guard overlayURL.map(Library.init(root:))?.root == root else { return }
            took(record)
        case .failed(let name, let reason):
            // Said for a while in Gather's button, never as an alert: it's tried again on the next launch.
            let words = "Couldn't take in \(name): \(reason)"
            takeInStatus = words
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(12))
                if self?.takeInStatus == words { self?.takeInStatus = nil }
            }
        }
    }

    /// A record of the Overlay library, new or changed, shown at once (search, the Memes tab, the counts). The same
    /// record again changes nothing (no search, count or catalog is redone).
    func took(_ record: ClipRecord) {
        changing(.overlay, [record.id]) {
            if let index = overlayRecords.firstIndex(where: { $0.id == record.id }) {
                guard overlayRecords[index] != record else { return }
                overlayRecords[index] = record
            } else { overlayRecords.append(record) }
        }
    }

    /// A link saved for CutGood by the link lane: shown, then described. FindGood's own writes don't wake the folder
    /// watch, so it asks for the look itself.
    func tookLink(_ record: ClipRecord) {
        took(record)
        if let overlay = overlayLibrary, let takeIn { Task { await takeIn.look(overlay, because: .saved) } }
    }

    /// Paste a Link on the Memes tab (and ⌥⌘V): the link on the clipboard, fetched here (no Good Junk) into the
    /// Overlay library's `Memes/`, then described like a drop.
    func pasteLink() {
        guard let overlay = overlayLibrary, FileManager.default.fileExists(atPath: overlay.root.path) else {
            alert = "Connect the Overlay drive first: links are saved into its Memes folder."
            return
        }
        guard let url = OwnMedia.link(in: NSPasteboard.general.string(forType: .string)) else {
            alert = "Copy a link first (https://…), then Paste a Link."
            return
        }
        let options = findOptions()
        let site = FindRun.siteName(HostGate.site(url))
        takeInStatus = "Downloading a meme from \(site)…"
        Task { [weak self] in
            do {
                let tools = try await FetchTools.shared.paths()
                let fetcher = Fetcher(tools: tools, gate: options.gate, options: options.fetch)
                let record = try await LinkSave.save(url, shelf: ClipRecord.Shelf.meme, into: overlay, fetcher: fetcher)
                guard let self else { return }
                self.takeInStatus = nil
                self.tookLink(record)
            } catch {
                self?.takeInStatus = nil
                self?.alert = "Couldn't save the link: \(LinkJob.failure(error))."
            }
        }
    }
}

/// Paste a Link, for the Memes tab's header: only while the Overlay drive is there to save into.
struct PasteLinkButton: View {
    @EnvironmentObject private var model: ReviewModel

    var body: some View {
        if model.drives.overlay {
            Button { model.pasteLink() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "link")
                    Text("Paste a Link")
                }
            }
            .buttonStyle(.pill(.quiet, compact: true))
            .help("Save the link on the clipboard into Memes; FindGood describes it after (⌥⌘V)")
        }
    }
}
