import SwiftUI
import AVKit
import FindGoodKit

/// A clip playing, with the picture kept clear: a small play/pause button bottom-left, the time
/// bottom-right and a thin scrub bar along the bottom edge, shown on hover (faintly while paused).
/// Clicking the picture or Space plays and pauses. AVKit's own floating panel covered most of the picture.
struct PlayerView: View {
    let player: AVPlayer
    @StateObject private var clock = PlayerClock()
    @State private var hovering = false
    @State private var overBar = false
    @State private var scrub: Double?
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .bottom) {
            PlayerSurface(player: player)
            Color.clear.contentShape(Rectangle())
                .onTapGesture { focused = true; clock.toggle() }
            controls.opacity(hovering || scrub != nil ? 1 : clock.playing ? 0 : 0.55)
                .animation(Metrics.hover, value: hovering)
        }
        .onHover { hovering = $0 }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.space) { clock.toggle(); return .handled }
        .task(id: ObjectIdentifier(player)) { clock.attach(player) }
        .onDisappear { clock.detach() }
    }

    private var controls: some View {
        VStack(spacing: 6) {
            HStack(alignment: .center) {
                Button { focused = true; clock.toggle() } label: {
                    Image(systemName: clock.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(.black.opacity(0.55)))
                        .overlay(Circle().stroke(.white.opacity(0.18)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(clock.playing ? "Pause (Space)" : "Play (Space)")
                Spacer()
                Text("\(Self.clock(scrub ?? clock.time)) / \(Self.clock(clock.duration))")
                    .font(Palette.mono(10)).foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Capsule().fill(.black.opacity(0.55)))
            }
            .padding(.horizontal, 10)
            scrubBar
        }
    }

    /// "0:42", "12:40", "1:02:05".
    static func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds.isFinite ? seconds : 0).rounded(.down))
        let h = total / 3600, m = total % 3600 / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// Thin along the very bottom; a little thicker under the pointer, with room to grab it.
    private var scrubBar: some View {
        GeometryReader { proxy in
            let share = clock.duration > 0 ? min(1, max(0, (scrub ?? clock.time) / clock.duration)) : 0
            let height: CGFloat = overBar || scrub != nil ? 6 : 3
            ZStack(alignment: .bottomLeading) {
                Color.clear
                Rectangle().fill(.white.opacity(0.25)).frame(height: height)
                Rectangle().fill(Palette.blue).frame(width: proxy.size.width * share, height: height)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard clock.duration > 0 else { return }
                    let seconds = min(1, max(0, value.location.x / max(1, proxy.size.width))) * clock.duration
                    scrub = seconds
                    clock.seek(seconds)
                }
                .onEnded { _ in scrub = nil })
            .onHover { overBar = $0 }
            .animation(Metrics.hover, value: overBar)
        }
        .frame(height: 14)
    }
}

/// The player's time, length and whether it plays, for the controls.
@MainActor final class PlayerClock: ObservableObject {
    @Published private(set) var time: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var playing = false
    private weak var player: AVPlayer?
    private var observer: Any?
    private var status: NSKeyValueObservation?

    func attach(_ player: AVPlayer) {
        detach()
        self.player = player
        time = 0; duration = 0; playing = false
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.time = time.seconds.isFinite ? time.seconds : 0
                if let length = self.player?.currentItem?.duration.seconds, length.isFinite, length > 0, length != self.duration { self.duration = length }
            }
        }
        status = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            let playing = player.timeControlStatus != .paused
            Task { @MainActor in
                guard self?.player === player else { return }
                self?.playing = playing
            }
        }
        time = player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0
        if let asset = player.currentItem?.asset {
            Task { [weak self, weak player] in
                guard let length = try? await asset.load(.duration).seconds, length.isFinite,
                      let self, let player, self.player === player else { return }
                self.duration = length
            }
        }
    }

    func detach() {
        if let observer { player?.removeTimeObserver(observer) }
        observer = nil; status = nil; player = nil
    }

    func toggle() {
        guard let player else { return }
        if player.timeControlStatus == .paused {
            if duration > 0, time >= duration - 0.05 { player.seek(to: .zero) }
            player.play()
        } else {
            player.pause()
        }
    }

    func seek(_ seconds: Double) {
        time = seconds
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
}

/// AppKit's player view without its controls (`PlayerView` draws its own). SwiftUI's `VideoPlayer`
/// cannot load its AVKit overlay when FindGood runs as a plain executable rather than a bundled app.
struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    var controls: AVPlayerViewControlsStyle = .none

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = controls
        view.showsFrameSteppingButtons = controls != .none
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}
