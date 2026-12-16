import SwiftUI
import FindGoodKit

/// The trip on its way, always at the foot of the page: Pause/Resume, how much of how much, how fast and how long
/// left, a speed limit and this Wi-Fi.
struct VaultTransferBar: View {
    @ObservedObject var model: VaultIngestModel
    var settings: (String) -> Void = { _ in }

    private var transfer: IngestTransfer { model.transfer }

    var body: some View {
        VStack(spacing: 0) {
            VaultRule()
            HStack(spacing: 18) {
                pauseButton
                progress
                VaultRule(vertical: true).frame(height: 40)
                VaultSpeedLimit(model: model)
                VaultWifiChip(model: model)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            .background(Tone.shelf)
        }
    }

    @ViewBuilder private var pauseButton: some View {
        switch transfer.phase {
        case .done:
            Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)).foregroundStyle(Tone.onFill)
                .frame(width: 40, height: 40).background(Circle().fill(Tone.keep))
                .accessibilityLabel("All sent")
        case .noBase:
            Button("Connect…") { settings(VaultSettingsTab.base) }.buttonStyle(.vault(.blue))
        default:
            Button { model.togglePause() } label: {
                Label(model.paused ? "Resume" : "Pause", systemImage: model.paused ? "play.fill" : "pause.fill")
                    .frame(width: 84)
            }
            .buttonStyle(.vault(model.paused ? .blue : .ink))
            .disabled(!model.canPause)
            .help(model.paused ? "Carry on sending (Space)" : "Stop sending for now; it picks up where it left off (Space)")
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                StatusDot(color: dot)
                Text(headline).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 8)
                Text(VaultWords.size(transfer.bytesSent, of: transfer.bytesTotal)).font(Palette.mono(11)).foregroundStyle(Tone.ink.opacity(0.85))
            }
            Meter(fraction: transfer.fraction, tint: meterTint, height: 6)
                .accessibilityLabel("Sent")
            Text(detail).font(.system(size: 11)).foregroundStyle(transfer.phase.isWaiting ? Tone.amber : Tone.muted)
                .lineLimit(transfer.phase.isFull ? 2 : 1)
        }
        .frame(maxWidth: .infinity)
    }

    private var dot: Color {
        switch transfer.phase {
        case .sending: Tone.blue
        case .paused, .idle, .noBase: Tone.muted
        case .waitingForConnection, .attention, .baseFull: Tone.amber
        case .done: Tone.keep
        }
    }

    private var meterTint: Color {
        switch transfer.phase {
        case .done: Tone.keep
        case .paused, .noBase: Tone.muted.opacity(0.7)
        case .waitingForConnection, .attention, .baseFull: Tone.amber
        default: Tone.blue
        }
    }

    private var headline: String {
        let to = transfer.base.map { " to \($0)" } ?? ""
        switch transfer.phase {
        case .idle: return "Nothing to send"
        case .sending: return "Sending" + to + (transfer.route.map { " \($0)" } ?? "")
        case .paused: return "Paused"
        case .waitingForConnection: return "Waiting for a better connection"
        case .done: return "Every recording arrived" + (transfer.base.map { " at \($0)" } ?? "")
        case .attention: return "Not all safe to clear yet"
        case .noBase: return "Not connected to a home base"
        case .baseFull: return (transfer.base.map { "\($0)'s drive" } ?? "The home base") + " is full"
        }
    }

    private var detail: String {
        switch transfer.phase {
        case .sending:
            var parts: [String] = []
            if let speed = transfer.bitsPerSecond { parts.append(VaultWords.speed(speed)) }
            if let left = transfer.secondsLeft { parts.append("\(VaultWords.duration(left)) left at this speed") }
            if let starred = model.trip?.starred, starred > 0 { parts.append(starred == 1 ? "1 starred goes first" : "\(starred) starred go first") }
            if let limit = transfer.speedLimit { parts.append("limited to \(limit) Mbps") }
            return parts.isEmpty ? "Starting…" : parts.joined(separator: " · ")
        case .paused:
            return "Nothing is lost. Resume, or press Space, and it carries on from here."
        case .waitingForConnection(let why):
            return [why, "Trying again every few minutes, on its own."].compactMap { $0 }.joined(separator: " ")
        case .done:
            return "Matched file by file. " + IngestTrip.allSafeWords
        case .attention(let why):
            return why
        case .baseFull(let why):
            return why + " The trip is paused: make room there, then Resume."
        case .noBase:
            return "Pair this Mac with your home base in Settings › Home base, then it sends on its own."
        case .idle:
            return ""
        }
    }
}

extension IngestTransfer.Phase {
    var isFull: Bool { if case .baseFull = self { true } else { false } }

    var isWaiting: Bool {
        switch self {
        case .waitingForConnection, .attention, .baseFull: true
        default: false
        }
    }
}

/// The optional speed limit, for sharing a slow connection.
struct VaultSpeedLimit: View {
    @ObservedObject var model: VaultIngestModel
    static let choices = [5, 10, 20, 50]

    var body: some View {
        Menu {
            Button("No Limit") { model.service.setSpeedLimit(nil) }
            Divider()
            ForEach(Self.choices, id: \.self) { mbps in
                Button("Up to \(mbps) Mbps") { model.service.setSpeedLimit(mbps) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "speedometer").font(.system(size: 11, weight: .semibold))
                Text(model.transfer.speedLimit.map { "Up to \($0) Mbps" } ?? "No speed limit")
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Tone.muted)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Tone.ink)
            .padding(.horizontal, 11).frame(height: 26)
            .overlay(Capsule().strokeBorder(Tone.ink.opacity(0.18)))
            .padding(1)
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Leave some of the connection for everyone else")
        .accessibilityLabel("Speed limit")
    }
}
