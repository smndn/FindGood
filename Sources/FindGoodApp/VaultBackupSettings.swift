import SwiftUI
import AppKit
import FindGoodKit

/// Settings › Backup: the RAID's RawFootage mirrored to Google Drive, slowly, within Google's 750 GB a day.
struct VaultBackupSettings: View {
    @ObservedObject var model: VaultBackupModel

    @MainActor init(model: VaultBackupModel? = nil) { self.model = model ?? .shared }

    var body: some View {
        Form {
            if let base = model.readOnlyFrom {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "macstudio").foregroundStyle(Tone.blue)
                        Text("The backup runs on \(base). Change it there, in Settings › Backup.").font(.system(size: 12))
                    }
                }
            }
            if let note = model.note {
                Section {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "info.circle").foregroundStyle(Tone.amber)
                        Text(note).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        Spacer(minLength: 0)
                        Button { model.note = nil } label: { Image(systemName: "xmark").font(.system(size: 10)) }
                            .buttonStyle(.borderless).accessibilityLabel("Close")
                    }
                }
            }
            if model.setup == .ready { holds }
            switch model.setup {
            case .notSetUp(let rclone, let connected):
                if model.readOnlyFrom == nil { setUp(rclone: rclone, connected: connected) }
            case .ready:
                if let progress = model.progress { running(progress).disabled(model.readOnlyFrom != nil) }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: What it holds

    /// What the backup is, and what it isn't: footage only, upload only, run by the home base.
    private var holds: some View {
        Section {
            ForEach(Array(zip(["film.stack", "books.vertical", "arrow.up.circle"], VaultWhereWords.driveHolds)), id: \.1) { symbol, words in
                HStack(spacing: 10) {
                    Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(Tone.blue).frame(width: 18)
                    Text(words).font(.system(size: 12))
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("What Google Drive holds")
        } footer: {
            VaultHint("The catalogue lives on the home base and its copy on your travel mirror. Good Junk holds none of it. "
                      + (model.readOnlyFrom == nil ? "The backup runs on the home base." : "This Mac only shows how it's going."))
        }
    }

    // MARK: Not set up

    @ViewBuilder private func setUp(rclone: String?, connected: Bool) -> some View {
        Section {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "externaldrive.badge.icloud").font(.system(size: 30, weight: .light)).foregroundStyle(Tone.blue)
                    .frame(width: 44)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Back up to Google Drive").font(Palette.display(24))
                    Text("A plain copy of the RAID's RawFootage folder, in the same folders, readable without FindGood. Footage only: the catalogue, ratings and tags stay on the home base and your travel mirror. Nothing is ever deleted from Drive or the RAID.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 6)
        }
        Section {
            step(1, "Install rclone", done: rclone != nil,
                 detail: rclone.map { "Installed (\($0))." } ?? "The free tool FindGood uploads with. In Terminal:") {
                if rclone == nil {
                    HStack(spacing: 8) {
                        Text("brew install rclone").font(.system(size: 12, design: .monospaced))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                            .textSelection(.enabled)
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("brew install rclone", forType: .string)
                        }
                        .controlSize(.small)
                        Button("Check Again") { model.service.checkAgain() }.controlSize(.small)
                    }
                }
            }
            step(2, "Connect Google Drive", done: connected,
                 detail: connected ? "Backs up to \(model.remote)." : "Once, in Terminal: rclone config makes a Google Drive remote. Then type the folder on Drive here.") {
                VStack(alignment: .leading, spacing: 8) {
                    if !connected {
                        Button("Open Terminal…") { model.service.connectDrive() }.disabled(rclone == nil)
                            .help("Copies rclone config and opens Terminal. FindGood never signs in to Google for you.")
                    }
                    HStack(spacing: 8) {
                        TextField("Folder on Drive", text: $model.remote, prompt: Text("gdrive:FlightFormula/RawFootage"))
                            .font(.system(size: 12, design: .monospaced))
                            .frame(maxWidth: 300)
                            .onSubmit { model.service.setRemote(model.remote) }
                        Button("Save") { model.service.setRemote(model.remote) }.controlSize(.small)
                            .disabled(rclone == nil || model.remote.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            step(3, "Start", done: false,
                 detail: "The first backup takes weeks: 13 TB over a 35–50 Mbps upload, and Google allows 750 GB a day. After that, a new trip catches up within a day.") {
                Button("Start the Backup") { model.service.start() }
                    .buttonStyle(.borderedProminent)
                    .disabled(rclone == nil || !connected)
            }
        } header: {
            Text("Three steps")
        } footer: {
            VaultHint("Runs on the home base. Overnight by default, so the home internet is free during the day.")
        }
    }

    private func step(_ n: Int, _ title: String, done: Bool, detail: String, @ViewBuilder action: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(done ? Tone.keep : Color.primary.opacity(0.07)).frame(width: 24, height: 24)
                if done { Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(Tone.onFill) }
                else { Text("\(n)").font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(.secondary) }
            }
            .accessibilityLabel(done ? "Step \(n), done" : "Step \(n)")
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                action()
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    // MARK: Running

    @ViewBuilder private func running(_ progress: BackupProgress) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    StatusDot(color: dot(progress.phase))
                    Text(progress.headline).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(progress.phase == .dailyLimit ? Tone.amber : .primary)
                    Spacer()
                    if case .idle = progress.phase {
                        Button("Start the Backup") { model.service.start() }.controlSize(.small)
                    } else if case .problem = progress.phase {
                        Button("Try Again") { model.service.start() }.controlSize(.small)
                    }
                    Button(progress.phase == .paused ? "Resume" : "Pause") { model.service.setPaused(progress.phase != .paused) }
                        .controlSize(.small)
                        .disabled(progress.phase == .caughtUp)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(VaultWords.size(progress.liveBackedUpBytes, of: progress.status.bytesTotal)).font(Palette.display(30)).monospacedDigit()
                    Text("on Google Drive").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Meter(fraction: progress.fraction, tint: Tone.blue, height: 6, track: Color.primary.opacity(0.08))
                    .accessibilityLabel("Backed up")
                Text([ "\(Format.count(progress.status.filesBackedUp)) of \(Format.count(progress.status.filesTotal)) files", progress.eta ]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                if let activity = progress.activityLine {
                    Text(activity)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .padding(.vertical, 6)
        }
        Section {
            LabeledContent("Sent today") {
                HStack(spacing: 10) {
                    Meter(fraction: progress.todayFraction, tint: progress.phase == .dailyLimit ? Tone.amber : Tone.blue, height: 5,
                          track: Color.primary.opacity(0.08))
                        .frame(width: 130)
                        .accessibilityLabel("Today's upload against Google's limit")
                    Text("\(VaultWords.size(progress.liveTodayBytes, of: BackupMath.dailyCap))").monospacedDigit()
                }
            }
        } footer: {
            VaultHint(progress.phase == .dailyLimit
                  ? "Google lets an account upload 750 GB a day. Today's is used up; the backup carries on by itself tomorrow."
                  : "Google lets an account upload 750 GB a day. FindGood stops just under it and carries on the next day.")
        }
        Section {
            Picker("Uploads", selection: Binding(get: { progress.schedule }, set: { model.service.setSchedule($0) })) {
                ForEach(BackupSchedule.allCases, id: \.self) { Text($0.words).tag($0) }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("When")
        } footer: {
            VaultHint(progress.schedule == .overnight ? "The home internet is left free during the day." : "Uploads whenever the home base is on. Overnight leaves the home internet free during the day.")
        }
        Section {
            ForEach(progress.folders) { folder in
                HStack(spacing: 10) {
                    Image(systemName: folder.included ? "checkmark.circle.fill" : "minus.circle")
                        .foregroundStyle(folder.included ? Tone.keep : Color.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(folder.name).font(.system(size: 13, weight: folder.included ? .semibold : .regular))
                        if let note = folder.note { Text(note).font(.system(size: 11)).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if let bytes = folder.bytes { Text(VaultWords.size(bytes)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(folder.name), \(folder.included ? "backed up" : "left off")")
            }
            LabeledContent("On Drive") { Text(progress.remote).font(.system(size: 11, design: .monospaced)).textSelection(.enabled) }
        } header: {
            Text("What's backed up")
        } footer: {
            VaultHint("A plain copy, in the same folders as the RAID. Nothing is ever deleted from Drive.")
        }
        if let problem = progress.status.lastProblem {
            Section {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(Tone.amber)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(problem).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                        if let at = progress.lastProblemAt { Text(VaultWords.ago(at).vaultSentence).font(.system(size: 11)).foregroundStyle(.secondary) }
                    }
                }
            } header: {
                Text("Last problem")
            }
        }
    }

    private func dot(_ phase: BackupProgress.Phase) -> Color {
        switch phase {
        case .running: Tone.blue
        case .dailyLimit, .waitingForWindow, .problem: Tone.amber
        case .caughtUp: Tone.keep
        case .paused, .idle: Color.secondary
        }
    }
}

/// The backup in a card, beside a trip on Ingest.
struct VaultBackupCard: View {
    @ObservedObject var model: VaultBackupModel
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "externaldrive.badge.icloud").font(.system(size: 11)).foregroundStyle(Tone.muted)
                VaultEyebrow("Google Drive backup")
            }
            switch model.setup {
            case .notSetUp:
                Text("Not set up").font(Palette.display(22))
                Text("Install rclone and connect Google Drive, and the RAID's footage is copied there, a little each night.")
                    .font(.system(size: 12)).foregroundStyle(Tone.muted).fixedSize(horizontal: false, vertical: true)
                Button("Set Up the Backup…", action: open).buttonStyle(.vault(.quiet, compact: true)).padding(.top, 2)
            case .ready:
                if let progress = model.progress {
                    Text(VaultWords.size(progress.liveBackedUpBytes, of: progress.status.bytesTotal)).font(Palette.display(24)).monospacedDigit()
                    Meter(fraction: progress.fraction, tint: Tone.blue, height: 4)
                    HStack(spacing: 6) {
                        StatusDot(color: progress.phase == .dailyLimit ? Tone.amber : progress.phase == .running ? Tone.blue : Tone.muted, size: 6)
                        Text(progress.headline).font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(progress.phase == .dailyLimit ? Tone.amber : Tone.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        Text("Today").font(.system(size: 11)).foregroundStyle(Tone.muted)
                        Meter(fraction: progress.todayFraction, tint: progress.phase == .dailyLimit ? Tone.amber : Tone.muted, height: 3).frame(width: 70)
                        Text(VaultWords.size(progress.liveTodayBytes, of: BackupMath.dailyCap)).font(Palette.mono(10)).foregroundStyle(Tone.muted)
                    }
                    if let eta = progress.eta { Text("Done in \(eta)").font(.system(size: 11)).foregroundStyle(Tone.muted) }
                    Button("Backup Settings…", action: open).buttonStyle(.vault(.quiet, compact: true)).padding(.top, 2)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// One plain line under a Settings section.
struct VaultHint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

extension String {
    var vaultSentence: String { prefix(1).uppercased() + dropFirst() }
}
