#if canImport(SwiftUI) && os(macOS)
import SwiftUI
import AppKit

// The one status component both apps show for a long piece of work (`ProcessStatus`, its log in
// `ProcessLog`): calm when closed, complete one click away.
//
//   ◌ Transcribing the footage · Clip 7: GX010457.MP4                    2:14 · about 3 min left  ›
//     ▓▓▓▓▓▓▓▓░░░░░░░░  7 of 19 clips
//     21:40:05  Sent GX010457.MP4 to ElevenLabs Scribe (412 MB)
//     ! The transcription service said: quota exceeded. Wait for the quota to reset, then Try Again.
//   (open)  ElevenLabs Scribe · Started 9:38 pm · Recording 2 of 3 · Show Log…
//
// Only the time words tick (once a second, in their own small view), and only the last line and the
// log sheet watch the log, so a busy log never redraws the page around it.

/// The colours the component uses: by default the ink, muted grey, rule and orange both apps' palettes
/// share; `.processStatusColors` sets others for a dark place (FindGood's footage screen).
public struct ProcessStatusColors: Sendable {
    public var ink: Color
    public var muted: Color
    /// For a failure's mark (UI rule 6: orange on icons, the words stay ink).
    public var warning: Color
    public var track: Color
    public init(ink: Color = Color(red: 23/255, green: 24/255, blue: 19/255), muted: Color = Color(red: 95/255, green: 96/255, blue: 87/255),
                warning: Color = Color(red: 1, green: 75/255, blue: 35/255), track: Color = Color(red: 217/255, green: 216/255, blue: 204/255)) {
        self.ink = ink; self.muted = muted; self.warning = warning; self.track = track
    }
}

private struct ProcessStatusColorsKey: EnvironmentKey { static let defaultValue = ProcessStatusColors() }

public extension EnvironmentValues {
    var processStatusColors: ProcessStatusColors {
        get { self[ProcessStatusColorsKey.self] }
        set { self[ProcessStatusColorsKey.self] = newValue }
    }
}

/// A process's status: its mark, title and step, the time it has run and about how long is left, a
/// progress bar with its words, the last line of its log, a failure in full, and a disclosure with
/// what does the work, when it started, its other facts and Show Log.
public struct ProcessStatusView: View {
    let status: ProcessStatus
    let log: ProcessLog?
    /// Starts with the disclosure open.
    let startsOpen: Bool
    @State private var open: Bool?
    @Environment(\.processStatusColors) private var colors

    public init(_ status: ProcessStatus, log: ProcessLog? = nil, startsOpen: Bool = false) {
        self.status = status; self.log = log; self.startsOpen = startsOpen
    }

    private var isOpen: Bool { open ?? startsOpen }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                ProcessStateMark(state: status.state).frame(width: 14)
                (Text(status.title).fontWeight(.semibold)
                 + Text(status.step.map { $0.isEmpty ? "" : " · " + $0 } ?? "").foregroundColor(colors.ink))
                    .font(.system(size: 12)).foregroundStyle(colors.ink)
                    .lineLimit(2).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if status.isActive, status.startedAt != nil { ProcessTimeWords(status: status) }
                Button { withAnimation(.easeOut(duration: 0.15)) { open = !isOpen } } label: {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(isOpen ? 90 : 0)).foregroundStyle(colors.muted)
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isOpen ? "Hide the details" : "Show the details: what does the work, when it started and its log")
                .accessibilityLabel(isOpen ? "Hide details" : "Show details")
            }
            VStack(alignment: .leading, spacing: 4) {
                if let progress = status.progress {
                    HStack(spacing: 8) {
                        if let fraction = progress.fraction {
                            ProcessBar(fraction: fraction).frame(maxWidth: 220)
                        }
                        Text(progress.words).font(.system(size: 11)).monospacedDigit().foregroundStyle(colors.muted)
                    }
                }
                ProcessLastLine(log: log, fallback: status.lastLine)
                if let problem = status.problem {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(problem.reason).font(.system(size: 11)).foregroundStyle(colors.ink).textSelection(.enabled)
                        if let todo = problem.whatToDo { Text(todo).font(.system(size: 11)).foregroundStyle(colors.muted) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                if let retry = status.retry { Text(retry).font(.system(size: 11)).foregroundStyle(colors.muted) }
                if isOpen { details }
            }
            .padding(.leading, 21)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let engine = status.engine { fact("With", engine) }
            if let started = status.startedAt { fact("Started", started.formatted(date: .omitted, time: .standard)) }
            ForEach(Array(status.notes.enumerated()), id: \.offset) { _, note in
                Text(note).font(.system(size: 11)).foregroundStyle(colors.muted).fixedSize(horizontal: false, vertical: true)
            }
            if let log { ProcessLogButton(title: status.title, log: log) }
        }
        .padding(.top, 2)
    }

    private func fact(_ name: String, _ value: String) -> some View {
        (Text(name + " ").foregroundColor(colors.muted) + Text(value).foregroundColor(colors.ink))
            .font(.system(size: 11)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
}

/// The state's mark: a small spinner while it runs, a clock while it waits, pause, a tick, and the
/// warning colour's mark for a failure.
public struct ProcessStateMark: View {
    let state: ProcessStatus.State
    @Environment(\.processStatusColors) private var colors
    public init(state: ProcessStatus.State) { self.state = state }

    public var body: some View {
        switch state {
        case .running: ProgressView().controlSize(.mini)
        case .waiting: Image(systemName: "clock").font(.system(size: 11)).foregroundStyle(colors.muted)
        case .paused: Image(systemName: "pause.circle").font(.system(size: 11)).foregroundStyle(colors.muted)
        case .done: Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(colors.muted)
        case .failed: Image(systemName: "exclamationmark.circle.fill").font(.system(size: 11)).foregroundStyle(colors.warning)
        }
    }
}

/// "2:14 · about 3 min left", ticking once a second while the process runs.
struct ProcessTimeWords: View {
    let status: ProcessStatus
    @Environment(\.processStatusColors) private var colors

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(status.timeWords(now: context.date) ?? "")
                .font(.system(size: 11)).monospacedDigit().foregroundStyle(colors.muted).lineLimit(1).fixedSize()
        }
    }
}

/// A slim progress bar.
struct ProcessBar: View {
    let fraction: Double
    @Environment(\.processStatusColors) private var colors

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(colors.track)
                Capsule().fill(colors.ink.opacity(0.75)).frame(width: max(3, geometry.size.width * fraction))
            }
        }
        .frame(height: 4)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
    }
}

/// The last thing that happened: the log's last line with its time, else what the process said.
/// The only part of the component that watches the log.
public struct ProcessLastLine: View {
    let log: ProcessLog?
    let fallback: String?
    public init(log: ProcessLog?, fallback: String? = nil) { self.log = log; self.fallback = fallback }

    public var body: some View {
        if let log { Watching(log: log, fallback: fallback) } else if let fallback, !fallback.isEmpty { Line(time: nil, text: fallback, level: .info) }
    }

    private struct Watching: View {
        @ObservedObject var log: ProcessLog
        let fallback: String?
        var body: some View {
            if let last = log.last {
                Line(time: last.at, text: last.text, level: last.level)
            } else if let fallback, !fallback.isEmpty {
                Line(time: nil, text: fallback, level: .info)
            }
        }
    }

    private struct Line: View {
        let time: Date?
        let text: String
        let level: ProcessLog.Level
        @Environment(\.processStatusColors) private var colors
        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let time {
                    Text(time.formatted(date: .omitted, time: .standard)).font(.system(size: 10, design: .monospaced)).foregroundStyle(colors.muted)
                }
                Text(text).font(.system(size: 11)).foregroundStyle(level == .info ? colors.muted : colors.ink).lineLimit(2).truncationMode(.middle)
                    .help(text)
            }
        }
    }
}

/// "Show Log…": opens the whole log with its times in a sheet.
public struct ProcessLogButton: View {
    let title: String
    let log: ProcessLog
    @State private var showing = false
    public init(title: String, log: ProcessLog) { self.title = title; self.log = log }

    public var body: some View {
        Button("Show Log…") { showing = true }
            .buttonStyle(.link).font(.system(size: 11))
            .help("Every step of this work with its time")
            .sheet(isPresented: $showing) { ProcessLogSheet(title: title, log: log) }
    }
}

/// The whole log of a process, newest at the bottom and kept in view as lines arrive, with Copy Log.
public struct ProcessLogSheet: View {
    let title: String
    @ObservedObject var log: ProcessLog
    @Environment(\.dismiss) private var dismiss
    @Environment(\.processStatusColors) private var colors

    public init(title: String, log: ProcessLog) { self.title = title; self.log = log }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title + " · Log").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(log.entries.count == 1 ? "1 line" : "\(log.entries.count) lines").font(.system(size: 11)).foregroundStyle(colors.muted)
            }
            .padding(14)
            Divider()
            if log.entries.isEmpty {
                Text("Nothing logged yet.").font(.system(size: 12)).foregroundStyle(colors.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(log.entries) { entry in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(entry.at.formatted(date: .omitted, time: .standard))
                                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(colors.muted)
                                    if entry.level != .info {
                                        Image(systemName: entry.level == .error ? "exclamationmark.circle.fill" : "exclamationmark.triangle")
                                            .font(.system(size: 10)).foregroundStyle(entry.level == .error ? colors.warning : colors.muted)
                                    }
                                    Text(entry.text).font(.system(size: 11, design: .monospaced)).foregroundStyle(colors.ink)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .id(entry.id)
                            }
                        }
                        .textSelection(.enabled)
                        .padding(14)
                    }
                    .onAppear { if let last = log.last { reader.scrollTo(last.id, anchor: .bottom) } }
                    .onChange(of: log.last?.id) { _, id in if let id { reader.scrollTo(id, anchor: .bottom) } }
                }
            }
            Divider()
            HStack {
                Button("Copy Log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(log.text(), forType: .string)
                }
                .disabled(log.entries.isEmpty)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(minWidth: 560, idealWidth: 640, minHeight: 360, idealHeight: 460)
    }
}
#endif
