import SwiftUI
import AppKit
import FindGoodKit

/// Which Settings tab to open on (Settings › Home base, Settings › Backup).
enum VaultSettingsTab {
    static let key = "settingsTab"
    static let ai = "ai", libraries = "libraries", base = "base", backup = "backup"
}

/// Settings' tabs: AI (FindGood's `SettingsWindow`), Libraries, Home base and Backup. Ingest's links open the one they
/// name.
struct VaultSettingsTabs<AI: View>: View {
    @ViewBuilder let ai: () -> AI
    @AppStorage(VaultSettingsTab.key) private var tab = VaultSettingsTab.ai
    @EnvironmentObject private var review: ReviewModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        TabView(selection: $tab) {
            ai().tabItem { Label("AI", systemImage: "sparkles") }.tag(VaultSettingsTab.ai)
            VaultLibrariesSettings(model: .shared, open: { library in
                openWindow(id: "search")
                review.search.scope = library.kind.scope
            }, showTab: { tab = $0 })
                .frame(width: 560, height: SettingsWindow.fitted())
                .tabItem { Label("Libraries", systemImage: "books.vertical") }.tag(VaultSettingsTab.libraries)
            VaultBaseSettings().frame(width: 560, height: SettingsWindow.fitted())
                .tabItem { Label("Home base", systemImage: "house") }.tag(VaultSettingsTab.base)
            VaultBackupSettings().frame(width: 560, height: SettingsWindow.fitted())
                .tabItem { Label("Backup", systemImage: "externaldrive.badge.icloud") }.tag(VaultSettingsTab.backup)
        }
    }
}

/// Ingest › Send home: drop a trip folder, watch it go to the home base, and clear the cards once each recording is
/// Safe to clear. Space pauses and resumes.
struct VaultIngestPage: View {
    @ObservedObject var model: VaultIngestModel
    @ObservedObject var backup: VaultBackupModel
    @Environment(\.openSettings) private var openSettings
    @FocusState private var focused: Bool

    @MainActor init(model: VaultIngestModel? = nil, backup: VaultBackupModel? = nil) {
        self.model = model ?? .shared
        self.backup = backup ?? .shared
    }

    var body: some View {
        VStack(spacing: 0) {
            if let trip = model.trip {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        VaultTripHeader(model: model, trip: trip)
                        VaultRule()
                        VaultBundleList(model: model, trip: trip)
                    }
                    .frame(minWidth: 640)
                    VaultRule(vertical: true)
                    Group {
                        if let id = model.selection, let bundle = trip.bundle(id) {
                            VaultReceiptPanel(model: model, bundle: bundle, filedOn: trip.filedOn)
                        } else {
                            VaultTonightPanel(model: model, backup: backup, settings: settings)
                        }
                    }
                    .frame(width: 380)
                    .background(Tone.shelf)
                }
                VaultTransferBar(model: model, settings: settings)
            } else {
                VaultDropZone(model: model, settings: settings)
            }
        }
        .background(Tone.paper)
        .foregroundStyle(Tone.ink)
        .dropDestination(for: URL.self) { urls, _ in
            guard let folder = urls.first(where: { $0.hasDirectoryPath }) ?? urls.first else { return false }
            model.open(folder)
            return true
        } isTargeted: { model.dropTargeted = $0 }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.space) {
            guard model.canPause else { return .ignored }
            model.togglePause()
            return .handled
        }
        .onAppear { focused = true; model.refresh() }
        // Safe to clear is asked again whenever the page could be looked at: it appears, the app comes back to the front,
        // and every little while it is open (sizes and dates only, nothing is read whole).
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refresh() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: VaultIngestModel.recheckEvery)
                guard !Task.isCancelled else { break }
                model.refresh()
            }
        }
    }

    private func settings(_ tab: String) {
        UserDefaults.standard.set(tab, forKey: VaultSettingsTab.key)
        openSettings()
    }
}

// MARK: - Drop zone

/// No trip yet: a big place to drop one.
struct VaultDropZone: View {
    @ObservedObject var model: VaultIngestModel
    let settings: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Spacer()
                VaultBaseBadge(transfer: model.transfer) { settings(VaultSettingsTab.base) }
                VaultWifiChip(model: model)
            }
            .padding(.horizontal, 20).padding(.top, 14)
            Spacer(minLength: 20)
            zone
            facts.padding(.top, 26)
            Spacer(minLength: 30)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var targeted: Bool { model.dropTargeted }

    private var zone: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                step("sdcard", "Cards")
                arrow
                step("externaldrive", "Trip SSD")
                arrow
                step("house", "Home base")
            }
            .padding(.bottom, 26)
            Text("Drop a trip folder").font(Palette.display(38))
            Text("The folder on your trip SSD. FindGood sends it to your home base, overnight if it has to, and tells you when each recording is safe to clear from the cards.")
                .font(.system(size: 14)).foregroundStyle(Tone.muted)
                .multilineTextAlignment(.center).lineSpacing(2)
                .frame(maxWidth: 470)
                .padding(.top, 8)
            Button("Choose a Folder…") { model.chooseFolder() }
                .buttonStyle(.vault(.ink))
                .padding(.top, 22)
        }
        .padding(.vertical, 46).padding(.horizontal, 60)
        .frame(width: 720)
        .background(RoundedRectangle(cornerRadius: 18).fill(targeted ? Tone.blue.opacity(0.07) : Tone.card))
        .overlay(RoundedRectangle(cornerRadius: 18)
            .strokeBorder(targeted ? Tone.blue : Tone.ink.opacity(0.22), style: StrokeStyle(lineWidth: targeted ? 2 : 1.2, dash: [7, 5])))
        .scaleEffect(targeted ? 1.012 : 1)
        .animation(Metrics.move, value: targeted)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Drop a trip folder here, or choose one")
    }

    private func step(_ symbol: String, _ title: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 26, weight: .light))
                .foregroundStyle(symbol == "house" ? Tone.blue : Tone.ink.opacity(0.75))
                .frame(width: 58, height: 58)
                .background(Circle().fill(symbol == "house" ? Tone.blue.opacity(0.09) : Tone.ink.opacity(0.04)))
            Text(title.uppercased()).font(Palette.mono(9)).tracking(1.2).foregroundStyle(Tone.muted)
        }
    }

    private var arrow: some View {
        Image(systemName: "arrow.right").font(.system(size: 13, weight: .medium)).foregroundStyle(Tone.muted.opacity(0.7)).padding(.bottom, 20)
    }

    private var facts: some View {
        HStack(alignment: .top, spacing: 34) {
            fact("pause.circle", "Pause any time", "It picks up where it left off, after sleep or a dropped Wi-Fi.")
            fact("checkmark.seal", "Checked file by file", "Safe to clear only once the base's receipt matches every file.")
            fact("lock", "Your SSD is only read", "Nothing on it is moved or deleted, and nothing is copied back to it.")
        }
        .frame(width: 720)
    }

    private func fact(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(Tone.blue).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(Tone.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Which home base a trip goes to, or that there isn't one yet.
struct VaultBaseBadge: View {
    let transfer: IngestTransfer
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 7) {
                StatusDot(color: transfer.base == nil ? Tone.rule : Tone.keep)
                Text("HOME BASE").font(Palette.mono(9)).tracking(1.2).foregroundStyle(Tone.muted)
                Text(transfer.base.map { [$0, transfer.route].compactMap { $0 }.joined(separator: " · ") } ?? "Not connected · Connect…")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(transfer.base == nil ? Tone.blue : Tone.ink)
            }
            .padding(.horizontal, 11).frame(height: 26)
            .overlay(Capsule().strokeBorder(Tone.ink.opacity(0.18)))
            .padding(1)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Settings › Home base")
    }
}

/// "Test this Wi-Fi", or what the last test found.
struct VaultWifiChip: View {
    @ObservedObject var model: VaultIngestModel

    var body: some View {
        Button { model.service.testWifi() } label: {
            HStack(spacing: 6) {
                switch model.wifi {
                case .notTested:
                    Image(systemName: "wifi").font(.system(size: 11, weight: .semibold))
                    Text("Test this Wi-Fi")
                case .testing:
                    ProgressView().controlSize(.mini)
                    Text("Testing this Wi-Fi…")
                case .measured(let mbps, _):
                    Image(systemName: "wifi").font(.system(size: 11, weight: .semibold)).foregroundStyle(Tone.keep)
                    Text("\(VaultWords.speed(mbps * 1e6)) · \(VaultWords.night(mbps: mbps))")
                case .failed:
                    Image(systemName: "wifi.exclamationmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Tone.amber)
                    Text("Couldn't test")
                }
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 11).frame(height: 26)
            .overlay(Capsule().strokeBorder(Tone.ink.opacity(0.18)))
            .padding(1)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(model.wifi == .testing)
        .help(help)
    }

    private var help: String {
        switch model.wifi {
        case .measured(_, let at): "Measured \(VaultWords.ago(at)) by sending a little to the home base. Click to test again."
        case .failed(let why): why
        default: "Sends a little to the home base for about 20 seconds, and says how much a night would carry."
        }
    }
}

// MARK: - Trip header

struct VaultTripHeader: View {
    @ObservedObject var model: VaultIngestModel
    let trip: IngestTrip
    @State private var name = ""

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    VaultEyebrow("Trip · from \(trip.folder.path)")
                    Spacer(minLength: 0)
                }
                TextField("Trip name", text: $name)
                    .textFieldStyle(.plain)
                    .font(Palette.display(32))
                    .onSubmit { model.service.rename(name) }
                    .accessibilityLabel("Trip name")
                    .help("Filed on the base as RawFootage/\(name.replacingOccurrences(of: " · ", with: "/"))/")
                Text(trip.name == trip.suggestedName ? "Suggested from the dates and folders. Click to change it." : "Suggested: \(trip.suggestedName)")
                    .font(.system(size: 11)).foregroundStyle(Tone.muted)
                HStack(spacing: 14) {
                    ForEach(trip.cameras) { camera in
                        HStack(spacing: 6) {
                            KindTile(kind: camera.kind, size: 20)
                            Text(camera.name).font(.system(size: 12, weight: .medium))
                            Text("\(camera.bundles.count)").font(Palette.mono(10)).foregroundStyle(Tone.muted)
                        }
                    }
                    Text("·").foregroundStyle(Tone.muted)
                    Text("\(Format.count(trip.count)) \(trip.count == 1 ? "recording" : "recordings") · \(VaultWords.size(trip.bytes))").font(Palette.mono(10)).foregroundStyle(Tone.muted)
                }
                .padding(.top, 6)
                if trip.safe < trip.count {
                    HStack(spacing: 5) {
                        Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(Tone.amber)
                        Text("Star a recording to send it first. Click one to see its receipt.")
                    }
                    .font(.system(size: 11)).foregroundStyle(Tone.muted)
                    .padding(.top, 10)
                }
            }
            Spacer(minLength: 10)
            clearance
        }
        .padding(.horizontal, 22).padding(.top, 16).padding(.bottom, 16)
        .onAppear { name = trip.name }
        .onChange(of: trip.name) { name = trip.name }
    }

    /// "Safe to clear: 188 of 220". "Every recording FindGood found on this folder is safe to clear" and Reveal in Finder only when the kit says every recording
    /// on the folder now is Safe to clear (`IngestTrip.clearable`); Reveal asks it again first.
    private var clearance: some View {
        let all = trip.clearable
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                if all { Image(systemName: "checkmark.circle.fill").foregroundStyle(Tone.keep).font(.system(size: 11)) }
                Eyebrow("Safe to clear", tone: all ? Tone.keep : Tone.muted)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Format.count(trip.safe)).font(Palette.display(34)).foregroundStyle(Tone.keep)
                Text("of \(Format.count(trip.count))").font(Palette.display(20)).foregroundStyle(Tone.muted)
            }
            Meter(fraction: Double(trip.safe) / Double(max(1, trip.count)), tint: Tone.keep, height: 5)
                .frame(width: 250)
                .accessibilityLabel("Safe to clear")
            Text(all ? IngestTrip.allSafeWords
                     : trip.notYet ?? trip.note ?? "Not every recording here is safe to clear yet. Keep the cards.")
                .font(.system(size: 11)).foregroundStyle(Tone.muted)
                .frame(width: 250, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if all {
                    Button { Task { await model.reveal() } } label: { Label("Reveal in Finder", systemImage: "folder") }
                        .buttonStyle(.vault(.keep, compact: true))
                        .help("Checks once more, then shows the trip folder on the trip SSD")
                }
                if trip.unsent > 0 {
                    Button(trip.unsent == 1 ? "Send 1 New" : "Send \(trip.unsent) New") { model.sendNew() }
                        .buttonStyle(.vault(.blue, compact: true))
                        .help("New on the trip drive since the folder was dropped: send it home")
                }
                Button("Another Trip…") { model.chooseFolder() }
                    .buttonStyle(.vault(.quiet, compact: true))
            }
            .padding(.top, 3)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 12).fill(all ? Tone.keep.opacity(0.07) : Tone.card))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(all ? Tone.keep.opacity(0.35) : Tone.rule))
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Recordings

struct VaultBundleList: View {
    @ObservedObject var model: VaultIngestModel
    let trip: IngestTrip

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                ForEach(trip.cameras) { camera in
                    Section {
                        let (active, safe) = Self.split(camera.bundles)
                        ForEach(active) { bundle in
                            VaultBundleRow(model: model, bundle: bundle)
                            VaultRule().padding(.leading, 62)
                        }
                        if !safe.isEmpty {
                            if model.openSafe.contains(camera.id) {
                                ForEach(safe) { bundle in
                                    VaultBundleRow(model: model, bundle: bundle)
                                    VaultRule().padding(.leading, 62)
                                }
                            }
                            foldedSafe(camera, count: safe.count, open: model.openSafe.contains(camera.id), alone: active.isEmpty)
                        }
                    } header: {
                        header(camera)
                    }
                }
            }
            .padding(.bottom, 20)
        }
    }

    /// What still needs attention first (problems, what's moving, starred), then the rest waiting; safe to clear apart.
    static func split(_ bundles: [IngestBundle]) -> (active: [IngestBundle], safe: [IngestBundle]) {
        func rank(_ b: IngestBundle) -> Int {
            switch b.state {
            case .problem: 0
            case .unsent: 1
            case .sending, .paused, .checking: 1
            case .waiting: b.starred ? 2 : 4
            case .arrived: 3
            case .safeToClear: 5
            }
        }
        let active = bundles.enumerated().filter { $0.element.state != .safeToClear }
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
        return (active, bundles.filter { $0.state == .safeToClear })
    }

    private func header(_ camera: IngestCamera) -> some View {
        HStack(spacing: 12) {
            KindTile(kind: camera.kind, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(camera.name).font(Palette.display(20))
                Text("\(camera.bundles.count) \(camera.bundles.count == 1 ? "recording" : "recordings") · \(VaultWords.size(camera.bytes))").font(Palette.mono(10)).foregroundStyle(Tone.muted)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text(camera.safe == camera.bundles.count ? "All safe to clear" : "\(camera.safe) of \(camera.bundles.count) safe to clear")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(camera.safe == camera.bundles.count ? Tone.keep : Tone.muted)
                Meter(fraction: Double(camera.safe) / Double(max(1, camera.bundles.count)), tint: Tone.keep, height: 3).frame(width: 140)
            }
        }
        .padding(.horizontal, 22).padding(.top, 16).padding(.bottom, 10)
        .background(Tone.paper)
        .overlay(alignment: .bottom) { VaultRule() }
    }

    private func foldedSafe(_ camera: IngestCamera, count: Int, open: Bool, alone: Bool) -> some View {
        Button {
            withAnimation(Metrics.move) {
                if open { model.openSafe.remove(camera.id) } else { model.openSafe.insert(camera.id) }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 14)).foregroundStyle(Tone.keep).frame(width: 30)
                Text(alone ? "All \(count) safe to clear" : "\(count) more, safe to clear").font(.system(size: 12, weight: .medium))
                Text(VaultWords.size(camera.bundles.filter { $0.state == .safeToClear }.reduce(0) { $0 + $1.bytes }))
                    .font(Palette.mono(10)).foregroundStyle(Tone.muted)
                Spacer()
                Text(open ? "Hide" : "Show").font(.system(size: 11, weight: .medium)).foregroundStyle(Tone.blue)
                Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Tone.blue)
            }
            .padding(.leading, 40).padding(.trailing, 22).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(open ? "Hide the \(count) safe to clear" : "Show the \(count) safe to clear")
    }
}

/// One recording: star, kind, name and what's in it, size, and where it has got to.
struct VaultBundleRow: View {
    @ObservedObject var model: VaultIngestModel
    let bundle: IngestBundle
    @State private var hovering = false

    var body: some View {
        let selected = model.selection == bundle.id
        HStack(spacing: 12) {
            Button { model.toggleStar(bundle) } label: {
                Image(systemName: bundle.starred ? "star.fill" : "star")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(bundle.starred ? Tone.amber : Tone.muted.opacity(hovering ? 0.8 : 0.35))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(bundle.state == .safeToClear)
            .opacity(bundle.state == .safeToClear ? 0 : 1)
            .help(bundle.starred ? "Sent first. Click to send in order." : "Send this first")
            .accessibilityLabel(bundle.starred ? "Sent first" : "Send first")
            KindTile(kind: bundle.kind, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(bundle.title).font(.system(size: 12.5, weight: .semibold, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.system(size: 11)).foregroundStyle(Tone.muted).lineLimit(1)
                if case .problem(let why) = bundle.state {
                    Text(why).font(.system(size: 11)).foregroundStyle(Tone.danger).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if case .problem = bundle.state {
                Button(bundle.sendsAgain ? "Send Again" : "Try Again") { model.service.retry(bundle: bundle.id) }
                    .buttonStyle(.vault(.quiet, compact: true))
            }
            Text(VaultWords.size(bundle.bytes)).font(Palette.mono(11)).foregroundStyle(Tone.muted).frame(width: 70, alignment: .trailing)
            StateChip(state: bundle.state).frame(width: 118, alignment: .leading)
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Tone.muted.opacity(hovering || selected ? 0.9 : 0.3))
        }
        .padding(.leading, 18).padding(.trailing, 22).padding(.vertical, 9)
        .background(selected ? Tone.blue.opacity(0.09) : hovering ? Tone.ink.opacity(0.03) : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { model.selection = selected ? nil : bundle.id }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }

    private var detail: String {
        var parts = [bundle.contents]
        if let at = bundle.takenAt { parts.append(at.formatted(.dateTime.day().month(.abbreviated).hour().minute())) }
        if let seconds = bundle.seconds { parts.append(Format.length(seconds)) }
        if bundle.starred && bundle.state != .safeToClear { parts.append("goes first") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Tonight

/// Beside the trip, when no recording is chosen: this Wi-Fi, where the trip is filed, and the Drive backup.
struct VaultTonightPanel: View {
    @ObservedObject var model: VaultIngestModel
    @ObservedObject var backup: VaultBackupModel
    let settings: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            wifi.padding(20)
            VaultRule()
            whereItGoes.padding(20)
            VaultRule()
            VaultBackupCard(model: backup) { settings(VaultSettingsTab.backup) }.padding(20)
            Spacer(minLength: 0)
        }
    }

    private var wifi: some View {
        VStack(alignment: .leading, spacing: 8) {
            VaultEyebrow("This Wi-Fi")
            switch model.wifi {
            case .measured(let mbps, let at):
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(VaultWords.speed(mbps * 1e6)).font(Palette.display(30))
                    Text("to the base").font(.system(size: 12)).foregroundStyle(Tone.muted)
                }
                Text(nightWords(mbps)).font(.system(size: 12)).foregroundStyle(Tone.ink.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text("Measured \(VaultWords.ago(at))").font(.system(size: 11)).foregroundStyle(Tone.muted)
                    Spacer()
                    Button("Test Again") { model.service.testWifi() }.buttonStyle(.vault(.quiet, compact: true))
                }
            case .testing:
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Sending a little to the base…").font(.system(size: 12)) }
            case .failed(let why):
                Text(why).font(.system(size: 12)).foregroundStyle(Tone.muted)
                Button("Try Again") { model.service.testWifi() }.buttonStyle(.vault(.quiet, compact: true))
            case .notTested:
                Text("See how much a night here would carry before you start.").font(.system(size: 12)).foregroundStyle(Tone.muted)
                Button("Test This Wi-Fi") { model.service.testWifi() }.buttonStyle(.vault(.quiet, compact: true))
            }
        }
    }

    private func nightWords(_ mbps: Double) -> String {
        let night = VaultWords.night(mbps: mbps).replacingOccurrences(of: "about ", with: "")
        let left = model.transfer.bytesTotal - model.transfer.bytesSent
        guard left > 0 else { return "About \(night). This trip is all sent." }
        let nights = Double(left) / Double(VaultWords.perNight(mbps: mbps))
        let fit = nights <= 1 ? "The \(VaultWords.size(left)) left fits in one night." : "The \(VaultWords.size(left)) left takes about \(Int(nights.rounded(.up))) nights."
        return "About \(night). \(fit)"
    }

    private var whereItGoes: some View {
        VStack(alignment: .leading, spacing: 8) {
            VaultEyebrow("Where it's filed")
            if let trip = model.trip {
                Text(trip.filedOn ?? "The home base's RAID").font(.system(size: 13, weight: .semibold))
                Text("RawFootage/\(trip.name.replacingOccurrences(of: " · ", with: "/"))/<camera>/")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Tone.muted)
                Text("Added beside what's there, never over it. Each recording comes back with a receipt listing every file's fingerprint.")
                    .font(.system(size: 11.5)).foregroundStyle(Tone.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
