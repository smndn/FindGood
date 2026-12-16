import SwiftUI
import FindGoodKit

/// The Libraries screens' colours, from the app's Palette, with a dark side (the screen's warm black) for when the
/// window is dark. `VaultToneReader` picks it from the colour scheme; everything below draws from it.
struct VaultTone {
    let dark: Bool

    var paper: Color { dark ? Color(red: 24/255, green: 25/255, blue: 22/255) : Palette.paper }
    /// A card on the paper: a touch lighter in light, a touch lifted in dark.
    var card: Color { dark ? Color(red: 33/255, green: 34/255, blue: 30/255) : Color(red: 252/255, green: 250/255, blue: 245/255) }
    var shelf: Color { dark ? Color(red: 29/255, green: 30/255, blue: 27/255) : Palette.shelf }
    var ink: Color { dark ? Palette.onScreen : Palette.ink }
    var muted: Color { dark ? Palette.onScreen.opacity(0.58) : Palette.muted }
    var faint: Color { dark ? Palette.onScreen.opacity(0.36) : Palette.muted.opacity(0.7) }
    var rule: Color { dark ? Color.white.opacity(0.11) : Palette.rule }
    var accent: Color { dark ? Color(red: 0.45, green: 0.62, blue: 1.0) : Palette.blue }
    var good: Color { dark ? Color(red: 0.36, green: 0.78, blue: 0.52) : Palette.keep }
    /// Needs a look, not an error: an only copy, a backup not made.
    var caution: Color { dark ? Color(red: 0.95, green: 0.70, blue: 0.30) : Color(red: 0.70, green: 0.45, blue: 0.05) }
    var off: Color { dark ? Color.white.opacity(0.3) : Palette.muted.opacity(0.55) }
    var field: Color { dark ? Color.white.opacity(0.05) : Color.white.opacity(0.75) }

    var primary: PillButtonStyle.Tone { dark ? .blue : .ink }
    var quiet: PillButtonStyle.Tone { dark ? .screen : .quiet }
}

/// Reads the tone for the current colour scheme.
struct VaultToneReader<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder let content: (VaultTone) -> Content
    var body: some View { content(VaultTone(dark: scheme == .dark)) }
}

/// The library's kind as a small tracked label with its symbol.
struct VaultKindBadge: View {
    let kind: VaultLibrarySummary.Kind
    var body: some View {
        VaultToneReader { tone in
            HStack(spacing: 5) {
                Image(systemName: kind.symbol).font(.system(size: 9, weight: .semibold))
                Text(kind.badge.uppercased()).font(Palette.mono(9.5)).tracking(1.3)
            }
            .foregroundStyle(kind == .publicDomain ? tone.muted : tone.accent)
            .padding(.horizontal, 8).frame(height: 20)
            .background(Capsule().fill((kind == .publicDomain ? tone.muted : tone.accent).opacity(0.1)))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(kind.title)
        }
    }
}

/// A connected / off dot.
struct VaultDot: View {
    let on: Bool
    var dashed = false
    var body: some View {
        VaultToneReader { tone in
            ZStack {
                if dashed {
                    Circle().stroke(tone.off, style: StrokeStyle(lineWidth: 1, dash: [1.5, 1.5]))
                } else if on {
                    Circle().fill(tone.good)
                } else {
                    Circle().stroke(tone.off, lineWidth: 1.5)
                }
            }
            .frame(width: 7, height: 7)
        }
    }
}

/// One location of a library: "● LocalRAID · master". A backup on its way fills from the left.
struct VaultLocationPill: View {
    let summary: VaultLocationSummary

    var body: some View {
        VaultToneReader { tone in
            let notSetUp = summary.holds == .notSetUp
            HStack(spacing: 6) {
                VaultDot(on: summary.online, dashed: notSetUp)
                Image(systemName: symbol).font(.system(size: 10)).foregroundStyle(tone.muted)
                Text(summary.pillText).font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(summary.online && !notSetUp ? tone.ink : tone.muted)
            }
            .padding(.horizontal, 10).frame(height: 24)
            .background {
                GeometryReader { geometry in
                    if let share = summary.share, summary.online {
                        Rectangle().fill(tone.good.opacity(tone.dark ? 0.16 : 0.12)).frame(width: geometry.size.width * share)
                    }
                }
                .clipShape(Capsule())
            }
            .overlay(Capsule().stroke(tone.rule.opacity(notSetUp ? 0 : 1)))
            .overlay {
                if notSetUp { Capsule().stroke(tone.off, style: StrokeStyle(lineWidth: 1, dash: [3, 2])) }
            }
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(summary.spoken)
            .help(help)
        }
    }

    private var symbol: String {
        switch summary.location.kind {
        case .volume: summary.location.role == .mirror ? "externaldrive" : "externaldrive.fill"
        case .googleDrive: "icloud"
        case .base: "macstudio"
        case .remote: "server.rack"
        }
    }

    private var help: String {
        switch (summary.location.role, summary.holds) {
        case (_, .notSetUp): "Google Drive isn't set up on this Mac yet."
        case (.master, _): summary.online ? "The master copy: every original. FindGood only ever adds files here." : "The master copy, switched off right now."
        case (.mirror, _): "A travel copy: the whole catalogue, and the files you chose to carry."
        case (.backup, .backup(let done, let total)): "Backed up so far: \(LibraryWords.size(done)) of \(LibraryWords.size(total)). Google allows 750 GB a day."
        default: summary.pillText
        }
    }
}

/// A filter a brief makes, or (fixed) one FindGood works out anyway.
struct VaultFacetChip: View {
    let title: String
    var fixed = false
    var new = false
    var body: some View {
        VaultToneReader { tone in
            HStack(spacing: 4) {
                if fixed { Image(systemName: "lock.fill").font(.system(size: 7.5)).opacity(0.7) }
                Text(title).lineLimit(1)
                if new { Text("NEW").font(Palette.mono(8)).tracking(0.8).foregroundStyle(tone.accent) }
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(fixed ? tone.muted : tone.ink)
            .padding(.horizontal, 9).frame(height: 22)
            .background(Capsule().fill(fixed ? tone.ink.opacity(0.05) : tone.accent.opacity(tone.dark ? 0.16 : 0.09)))
            .overlay(Capsule().stroke(fixed ? tone.rule : tone.accent.opacity(0.25)))
            .fixedSize()
        }
    }
}

/// A labelled text field in the app's look: a quiet tracked label over a soft rounded box.
struct VaultField: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    var note: String?
    var mono = false

    var body: some View {
        VaultToneReader { tone in
            VStack(alignment: .leading, spacing: 6) {
                Eyebrow(label, tone: tone.muted)
                TextField(placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .font(mono ? Palette.mono(12) : .system(size: 14))
                    .foregroundStyle(tone.ink)
                    .padding(.horizontal, 11).frame(height: 34)
                    .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(tone.field))
                    .overlay(RoundedRectangle(cornerRadius: Metrics.radius).stroke(tone.rule))
                    .accessibilityLabel(label)
                if let note { Text(note).font(.system(size: 11.5)).foregroundStyle(tone.muted) }
            }
        }
    }
}

/// A plain-words note with a symbol, tinted: what will happen, or what's off.
struct VaultNote: View {
    let symbol: String
    let text: String
    var caution = false
    var body: some View {
        VaultToneReader { tone in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(caution ? tone.caution : tone.muted)
                Text(text).font(.system(size: 12)).foregroundStyle(tone.ink.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 11).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(caution ? tone.caution.opacity(tone.dark ? 0.12 : 0.08) : tone.ink.opacity(0.04)))
            .accessibilityElement(children: .combine)
        }
    }
}

/// A sheet's frame: tracked label and serif title over the content, the actions on a shelf below.
struct VaultSheet<Content: View, Actions: View>: View {
    let eyebrow: String
    let title: String
    var width: CGFloat = 560
    @ViewBuilder let content: () -> Content
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VaultToneReader { tone in
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Eyebrow(eyebrow, tone: tone.muted)
                    Text(title).font(Palette.display(28)).foregroundStyle(tone.ink)
                        .accessibilityAddTraits(.isHeader)
                }
                .padding(.horizontal, 28).padding(.top, 24).padding(.bottom, 16)
                content()
                    .padding(.horizontal, 28).padding(.bottom, 22)
                Rule(color: tone.rule)
                HStack(spacing: 8) { actions() }
                    .padding(.horizontal, 28).padding(.vertical, 14)
                    .background(tone.shelf)
            }
            .frame(width: width)
            .background(tone.paper)
            .foregroundStyle(tone.ink)
        }
    }
}
