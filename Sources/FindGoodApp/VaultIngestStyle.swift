import SwiftUI
import AppKit
import FindGoodKit

/// The vault pages' colours: FindGood's Palette on paper, and a warm dark for dark mode. The rest of the app is light
/// only (`preferredColorScheme(.light)`); these pages are drawn both ways so they're ready when it isn't.
enum Tone {
    private static func pair(_ light: (CGFloat, CGFloat, CGFloat), _ dark: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> (CGFloat, CGFloat, CGFloat) { (r / 255, g / 255, b / 255) }

    static let paper = pair(rgb(247, 244, 236), rgb(25, 25, 22))
    static let ink = pair(rgb(23, 24, 19), rgb(236, 233, 224))
    static let muted = pair(rgb(95, 96, 87), rgb(160, 158, 148))
    static let rule = pair(rgb(217, 216, 204), rgb(56, 56, 50))
    /// A panel one step off the paper.
    static let shelf = pair(rgb(240, 237, 227), rgb(32, 32, 28))
    /// A card that sits a little forward of the paper.
    static let card = pair(rgb(252, 250, 245), rgb(36, 36, 32))
    static let blue = pair((0.14, 0.34, 0.89), (0.45, 0.62, 1.0))
    static let keep = pair((0.16, 0.55, 0.33), (0.38, 0.78, 0.53))
    static let danger = pair(rgb(186, 26, 32), (0.96, 0.44, 0.42))
    static let amber = pair((0.70, 0.46, 0.04), (0.95, 0.72, 0.32))
    /// Text on a filled ink, blue, keep or danger capsule.
    static let onFill = pair(rgb(247, 244, 236), rgb(25, 25, 22))
}

/// A capsule button in the vault's tones (FindGood's pill, readable in dark mode too).
struct VaultPill: ButtonStyle {
    enum Kind { case ink, blue, keep, quiet, danger }
    var kind: Kind = .ink
    var compact = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, kind: kind, compact: compact, enabled: enabled)
    }

    struct PillBody: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        let compact: Bool
        let enabled: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: compact ? 12 : 13, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, compact ? 11 : 16)
                .frame(minHeight: compact ? 26 : 32)
                .foregroundStyle(kind == .quiet ? Tone.ink : Tone.onFill)
                .background(fill.opacity(kind == .quiet ? (hovering ? 0.06 : 0) : (hovering ? 0.86 : 1)), in: Capsule())
                .overlay(Capsule().strokeBorder(kind == .quiet ? Tone.ink.opacity(hovering ? 0.6 : 0.28) : .clear))
                // A point of room, so the capsule's ends aren't clipped flat at the edge of the view.
                .padding(1)
                .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
                .animation(Metrics.hover, value: hovering)
                .onHover { hovering = $0 && enabled }
                .contentShape(Capsule())
        }

        private var fill: Color {
            switch kind {
            case .ink, .quiet: Tone.ink
            case .blue: Tone.blue
            case .keep: Tone.keep
            case .danger: Tone.danger
            }
        }
    }
}

extension ButtonStyle where Self == VaultPill {
    static func vault(_ kind: VaultPill.Kind, compact: Bool = false) -> VaultPill { VaultPill(kind: kind, compact: compact) }
}

/// A recording's kind as a small square: 360, DJI, iPhone or a plain file.
struct KindTile: View {
    let kind: CaptureBundle.Kind
    var size: CGFloat = 30

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24)
            .fill(kind == .insta360 ? Tone.blue.opacity(0.1) : Tone.ink.opacity(0.05))
            .overlay(RoundedRectangle(cornerRadius: size * 0.24).strokeBorder(kind == .insta360 ? Tone.blue.opacity(0.35) : Tone.rule))
            .overlay { glyph.foregroundStyle(kind == .insta360 ? Tone.blue : Tone.ink.opacity(0.8)) }
            .frame(width: size, height: size)
            .accessibilityElement()
            .accessibilityLabel(kind.words)
    }

    @ViewBuilder private var glyph: some View {
        switch kind {
        case .insta360: Text("360").font(.system(size: size * 0.33, weight: .heavy, design: .rounded)).tracking(-0.3)
        case .dji: Text("DJI").font(.system(size: size * 0.31, weight: .heavy, design: .rounded))
        case .iphone: Image(systemName: "iphone").font(.system(size: size * 0.46, weight: .regular))
        case .single, .withSidecar: Image(systemName: "film").font(.system(size: size * 0.42, weight: .regular))
        }
    }
}

extension CaptureBundle.Kind {
    /// "360 camera", "DJI", "iPhone", "Other camera".
    var words: String {
        switch self {
        case .insta360: "360 camera"
        case .dji: "DJI"
        case .iphone: "iPhone"
        case .single, .withSidecar: "Other camera"
        }
    }
}

/// Where a recording has got to, as a small capsule: Waiting, Sending 43%, Checking, Arrived, Safe to clear, Problem.
struct StateChip: View {
    let state: IngestBundleState

    var body: some View {
        HStack(spacing: 5) {
            switch state {
            case .safeToClear: Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy))
            case .problem: Image(systemName: "exclamationmark").font(.system(size: 8, weight: .heavy))
            case .checking: Image(systemName: "ellipsis").font(.system(size: 8, weight: .heavy))
            default: EmptyView()
            }
            Text(state.chip.uppercased()).font(Palette.mono(9)).tracking(0.9).lineLimit(1)
        }
        .padding(.horizontal, 8).frame(height: 20)
        .foregroundStyle(state == .safeToClear ? Tone.onFill : color)
        .background {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(state == .safeToClear ? color : color.opacity(0.06))
                    if let fraction = state.fraction {
                        Rectangle().fill(color.opacity(0.18)).frame(width: geometry.size.width * fraction)
                    }
                }
                .clipShape(Capsule())
            }
        }
        .overlay(Capsule().strokeBorder(state == .safeToClear ? .clear : color.opacity(0.45)))
        .padding(1)
        .fixedSize()
        .accessibilityElement()
        .accessibilityLabel(state.spoken)
    }

    private var color: Color {
        switch state {
        case .waiting, .paused: Tone.muted
        case .sending, .checking: Tone.blue
        case .arrived, .safeToClear: Tone.keep
        case .problem: Tone.danger
        case .unsent: Tone.amber
        }
    }
}

/// A thin meter: how much of something is done.
struct Meter: View {
    let fraction: Double
    var tint: Color = Tone.blue
    var height: CGFloat = 4
    var track: Color = Tone.rule

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule().fill(tint).frame(width: max(fraction > 0 ? height : 0, geometry.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityValue("\(Int((min(1, max(0, fraction)) * 100).rounded())) percent")
    }
}

/// A status dot.
struct StatusDot: View {
    let color: Color
    var size: CGFloat = 7
    var body: some View { Circle().fill(color).frame(width: size, height: size).accessibilityHidden(true) }
}

/// The vault pages' small tracked caption.
struct VaultEyebrow: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Eyebrow(text, tone: Tone.muted) }
}

/// The vault pages' thin rule.
struct VaultRule: View {
    var vertical = false
    var body: some View { Rule(color: Tone.rule, vertical: vertical) }
}
