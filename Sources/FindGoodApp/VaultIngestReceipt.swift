import SwiftUI
import AppKit
import FindGoodKit

/// One recording's receipt, beside the list: whether it is safe to clear, what arrived where, and (folded) each file's
/// fingerprint.
struct VaultReceiptPanel: View {
    @ObservedObject var model: VaultIngestModel
    let bundle: IngestBundle
    let filedOn: String?
    @State private var showFingerprints: Bool

    init(model: VaultIngestModel, bundle: IngestBundle, filedOn: String?, showFingerprints: Bool = false) {
        self.model = model
        self.bundle = bundle
        self.filedOn = filedOn
        _showFingerprints = State(initialValue: showFingerprints)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            top.padding(20)
            VaultRule()
            verdict.padding(20)
            VaultRule()
            files.padding(20)
            Spacer(minLength: 0)
        }
    }

    private var top: some View {
        HStack(alignment: .top, spacing: 12) {
            KindTile(kind: bundle.kind, size: 40)
            VStack(alignment: .leading, spacing: 4) {
                Text(bundle.title).font(.system(size: 12, weight: .semibold, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    .help(bundle.title)
                Text("\(bundle.contents) · \(VaultWords.size(bundle.bytes))").font(.system(size: 11)).foregroundStyle(Tone.muted)
                StateChip(state: bundle.state).padding(.top, 2)
            }
            Spacer(minLength: 0)
            Button { model.selection = nil } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Tone.muted)
                    .frame(width: 22, height: 22).background(Circle().fill(Tone.ink.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close the receipt")
        }
    }

    @ViewBuilder private var verdict: some View {
        switch bundle.state {
        case .safeToClear:
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "checkmark.seal.fill").font(.system(size: 20)).foregroundStyle(Tone.keep)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Safe to clear").font(Palette.display(22)).foregroundStyle(Tone.keep)
                    Text("Every file arrived whole\(filedOn.map { " on \($0)" } ?? ""), and its fingerprint matches the one worked out from the trip SSD.")
                        .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    if let receipt = bundle.receipt {
                        Text("Checked \(receipt.verifiedAt.formatted(.dateTime.day().month(.wide).hour().minute()))")
                            .font(.system(size: 11)).foregroundStyle(Tone.muted)
                    }
                }
            }
        case .problem(let why):
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 18)).foregroundStyle(Tone.danger)
                VStack(alignment: .leading, spacing: 6) {
                    Text(bundle.sendsAgain ? "Not safe to clear" : "Not sent").font(Palette.display(22)).foregroundStyle(Tone.danger)
                    Text(why).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    Button(bundle.sendsAgain ? "Send Again" : "Try Again") { model.service.retry(bundle: bundle.id) }
                        .buttonStyle(.vault(.quiet, compact: true)).padding(.top, 2)
                }
            }
        default:
            VStack(alignment: .leading, spacing: 4) {
                Text("No receipt yet").font(Palette.display(22))
                Text(waitingWords).font(.system(size: 12)).foregroundStyle(Tone.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var waitingWords: String {
        switch bundle.state {
        case .arrived: "It's on the base. The receipt comes back once every file has been read back and matched; keep the cards until then."
        case .checking: "The base is reading it back to check it. Keep the cards until it says safe to clear."
        case .sending, .paused: "On its way. Keep the cards until it says safe to clear."
        case .unsent: "New on the trip drive since the folder was dropped, so it hasn't been sent. Drop the folder again, or press Send New. Keep the cards until it says safe to clear."
        default: "Waiting its turn\(bundle.starred ? ", at the front of the queue" : ""). Keep the cards until it says safe to clear."
        }
    }

    private var files: some View {
        VStack(alignment: .leading, spacing: 12) {
            VaultEyebrow(bundle.receipt == nil ? "Its files" : "What arrived where")
            ForEach(bundle.bundle.members, id: \.relativePath) { member in
                let filed = bundle.receipt?.files.first { $0.sentPath == member.relativePath }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(member.role.words.uppercased()).font(Palette.mono(9)).tracking(1).foregroundStyle(Tone.muted)
                        Spacer()
                        Text(VaultWords.size(member.bytes)).font(Palette.mono(10)).foregroundStyle(Tone.muted)
                    }
                    Text((member.relativePath as NSString).lastPathComponent).font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .lineLimit(1).truncationMode(.middle)
                    if let filed {
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: "arrow.turn.down.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Tone.keep).padding(.top, 2)
                            Text((filed.filedPath as NSString).deletingLastPathComponent + "/")
                                .font(.system(size: 11, design: .monospaced)).foregroundStyle(Tone.ink.opacity(0.8))
                                .lineLimit(2).truncationMode(.middle)
                        }
                        if showFingerprints {
                            Text(filed.sha256).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(Tone.muted)
                                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                .accessibilityLabel("SHA-256 fingerprint")
                        }
                    }
                }
            }
            if bundle.receipt != nil {
                Button {
                    withAnimation(Metrics.move) { showFingerprints.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: showFingerprints ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .bold))
                        Text(showFingerprints ? "Hide fingerprints" : "Show fingerprints (SHA-256)")
                    }
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Tone.blue)
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
    }
}

extension CaptureBundle.Member.Role {
    var words: String {
        switch self {
        case .primary: "Clip"
        case .lens: "Lens"
        case .preview: "Preview"
        case .telemetry: "Flight log"
        case .sidecar: "Notes"
        case .photo: "Photo"
        }
    }
}
