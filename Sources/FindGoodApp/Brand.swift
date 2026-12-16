import SwiftUI
import AppKit

/// FindGood's look: CutGood's editorial language (ivory paper, ink, fine rules, the tall serif,
/// small tracked monospace labels, capsule controls, no shadows) with FindGood blue in place of
/// CutGood's orange. Footage sits on a dark screen, because pictures read wrong on paper.
enum Palette {
    static let paper = Color(red: 247/255, green: 244/255, blue: 236/255)
    static let ink = Color(red: 23/255, green: 24/255, blue: 19/255)
    static let blue = Color(red: 0.14, green: 0.34, blue: 0.89)
    static let muted = Color(red: 95/255, green: 96/255, blue: 87/255)
    static let rule = Color(red: 217/255, green: 216/255, blue: 204/255)
    /// A sidebar or panel one step off the paper.
    static let shelf = Color(red: 240/255, green: 237/255, blue: 227/255)
    static let danger = Color(red: 186/255, green: 26/255, blue: 32/255)
    static let keep = Color(red: 0.16, green: 0.55, blue: 0.33)

    /// The footage side: the screen, a card on it, and a line between cards.
    static let screen = Color(red: 20/255, green: 21/255, blue: 18/255)
    static let onScreen = Color(red: 236/255, green: 233/255, blue: 224/255)

    static func display(_ size: CGFloat) -> Font { .custom("Baskerville", size: size) }
    static func displayItalic(_ size: CGFloat) -> Font { .custom("Baskerville-Italic", size: size) }
    static func mono(_ size: CGFloat = 11) -> Font { .system(size: size, weight: .medium, design: .monospaced) }
}

enum Metrics {
    static let radius: CGFloat = 6
    static let gutter: CGFloat = 24
    static let hover = Animation.easeOut(duration: 0.12)
    static let move = Animation.snappy(duration: 0.28)
}

/// The supplied wordmark, cut from its artwork (brand/) onto a clear background.
/// Never retyped, as in CutGood.
struct Wordmark: View {
    var height: CGFloat = 22
    static let artwork = Bundle.module.image(forResource: "FindGoodWordmarkClear") ?? NSImage()

    var body: some View {
        Image(nsImage: Self.artwork)
            .resizable()
            .aspectRatio(872 / 216, contentMode: .fit)
            .frame(height: height)
            .accessibilityLabel("FindGood")
    }
}

/// Small tracked monospaced caption above a section.
struct Eyebrow: View {
    let text: String
    var tone: Color = Palette.muted
    init(_ text: String, tone: Color = Palette.muted) { self.text = text; self.tone = tone }
    var body: some View { Text(text.uppercased()).font(Palette.mono(10)).tracking(1.6).foregroundStyle(tone) }
}

/// A thin rule, the only divider FindGood uses.
struct Rule: View {
    var color = Palette.rule
    var vertical = false
    var body: some View {
        Rectangle().fill(color).frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

/// A capsule button. `.ink` is the primary action, `.blue` the one thing to do next, `.quiet`
/// (an outline) everything else.
struct PillButtonStyle: ButtonStyle {
    enum Tone { case ink, blue, quiet, danger, screen }
    var tone: Tone = .ink
    var compact = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, tone: tone, compact: compact, enabled: enabled)
    }

    struct PillBody: View {
        let configuration: ButtonStyleConfiguration
        let tone: Tone
        let compact: Bool
        let enabled: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: compact ? 12 : 13, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, compact ? 11 : 15)
                .frame(minHeight: compact ? 26 : 32)
                .foregroundStyle(foreground)
                .background(background, in: Capsule())
                .overlay(Capsule().stroke(outline))
                .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
                .animation(Metrics.hover, value: hovering)
                .onHover { hovering = $0 && enabled }
                .contentShape(Capsule())
        }

        private var foreground: Color {
            switch tone {
            case .ink, .blue, .danger: Palette.paper
            case .quiet: Palette.ink
            case .screen: Palette.onScreen
            }
        }

        private var background: Color {
            let lift = hovering ? 0.86 : 1
            switch tone {
            case .ink: return Palette.ink.opacity(lift)
            case .blue: return Palette.blue.opacity(lift)
            case .danger: return Palette.danger.opacity(lift)
            case .quiet: return Palette.ink.opacity(hovering ? 0.05 : 0)
            case .screen: return Color.white.opacity(hovering ? 0.12 : 0.06)
            }
        }

        private var outline: Color {
            switch tone {
            case .quiet: Palette.ink.opacity(hovering ? 0.7 : 0.3)
            case .screen: Color.white.opacity(hovering ? 0.3 : 0.14)
            default: .clear
            }
        }
    }
}

extension ButtonStyle where Self == PillButtonStyle {
    static func pill(_ tone: PillButtonStyle.Tone, compact: Bool = false) -> PillButtonStyle { PillButtonStyle(tone: tone, compact: compact) }
}

/// One outlined capsule with a sliding ink thumb: CutGood's mode switch.
struct CapsuleSwitch<Value: Hashable>: View {
    struct Option {
        var title: String
        var value: Value
        var help: String = ""
    }
    let options: [Option]
    @Binding var selection: Value
    var onScreen = false
    @Namespace private var thumb

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                let selected = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.title).font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 14).frame(height: 26)
                        .foregroundStyle(selected ? (onScreen ? Palette.ink : Palette.paper) : (onScreen ? Palette.onScreen : Palette.ink).opacity(0.65))
                        .background {
                            if selected { Capsule().fill(onScreen ? Palette.onScreen : Palette.ink).matchedGeometryEffect(id: "thumb", in: thumb) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(option.help)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .overlay(Capsule().stroke((onScreen ? Palette.onScreen : Palette.ink).opacity(0.3)))
        .animation(Metrics.move, value: selection)
    }
}

/// A removable filter chip, or (dashed) a suggested one.
struct Chip: View {
    let text: String
    var suggested = false
    var onScreen = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if suggested { Image(systemName: "plus").font(.system(size: 9, weight: .bold)) }
                Text(text).lineLimit(1)
                if !suggested { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).opacity(0.7) }
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 10).frame(height: 24)
            .foregroundStyle(suggested ? (onScreen ? Palette.onScreen : Palette.ink) : Palette.paper)
            .background(Capsule().fill(suggested ? Color.clear : Palette.blue.opacity(hovering ? 0.85 : 1)))
            .overlay {
                if suggested {
                    Capsule().stroke((onScreen ? Palette.onScreen : Palette.ink).opacity(hovering ? 0.8 : 0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Metrics.hover, value: hovering)
    }
}

/// An empty state: a serif line and a quiet explanation, centred.
struct EmptyState: View {
    let title: String
    let detail: String
    var onScreen = false
    var action: (title: String, run: () -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Text(title).font(Palette.display(24)).foregroundStyle(onScreen ? Palette.onScreen : Palette.ink)
            Text(detail).font(.system(size: 13)).foregroundStyle(onScreen ? Palette.onScreen.opacity(0.6) : Palette.muted)
                .multilineTextAlignment(.center).frame(maxWidth: 380)
            if let action { Button(action.title, action: action.run).buttonStyle(.pill(onScreen ? .screen : .ink)).padding(.top, 6) }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
