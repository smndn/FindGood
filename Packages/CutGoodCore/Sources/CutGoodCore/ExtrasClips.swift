import Foundation
import AVFoundation
import Vision

// A long recording's clips (docs/OWN_MEDIA.md, "Extras"): a recording dropped on a video's Extras page is
// kept whole in the Overlay library's `Yours/Extras/`, and CutGood marks the clips in it, never cutting the
// file: `<name>.mp4.clips.json` beside it, CutGood's own (FindGood keeps its sidecar, and only reads this to
// show the clips as the recording's shots, `ExtrasShots`). The clips come from FFmpeg's scene cuts, black
// stretches left out, and anything longer than 30 s split near every 20 s: at a pause in what's said once
// FindGood has transcribed it, else evenly. Each clip carries the words said in it (each word in one clip
// only) and what Vision sees in its middle frame, and Quick Find offers it as a shot of the one file
// (`LibraryClip.init(sidecar:library:)`).

public struct ExtrasClips: Codable, Equatable, Sendable {
    public static let formatName = "cutgood.extras-clips.v1"
    public static let currentVersion = 1
    /// The folder in the Overlay library's `Yours/`.
    public static let folder = "Extras"
    /// Where CutGood Next keeps long found recordings (documentaries, downloads, news) whole in the Overlay library,
    /// with their pieces marked the same way (docs/NEXT_LONG_VIDEOS.md).
    public static let foundFolder = "Found/Recordings"
    /// The ending of the clips file, after the recording's own name.
    public static let suffix = ".clips.json"

    public var format: String
    public var version: Int
    /// `OverlayOwnMedia.fingerprint` of the recording these clips are of.
    public var sourceFingerprint: String
    /// The fingerprint of the file dropped, when it was converted to make the recording: a second drop
    /// of it is known.
    public var originalFingerprint: String?
    public var durationSeconds: Double
    /// FFmpeg's scene cuts, kept so the clips can be split again with the transcript without reading
    /// the whole file again.
    public var cuts: [Double]
    /// The black stretches FFmpeg found, left out of every clip.
    public var black: [Span]
    public var scenes: [Scene]
    /// Long stretches were split at pauses in FindGood's transcript (else evenly, until it has one).
    public var refinedWithTranscript: Bool
    public var madeAt: Date
    /// The rule the clips' words were given by: nil (1) for every segment that overlaps a clip, so a sentence
    /// across three clips was in all three; 2 for each word in the one clip it's said in (`timedWords`).
    /// A file from before is worded again from the scenes it has (`reworded`).
    public var wordsVersion: Int?

    /// Today's words rule.
    public static let currentWordsVersion = 2
    /// The words were given by today's rule.
    public var wordsAreCurrent: Bool { (wordsVersion ?? 1) >= Self.currentWordsVersion }

    public struct Span: Codable, Equatable, Sendable {
        public var start: Double
        public var end: Double
        public init(start: Double, end: Double) { self.start = start; self.end = end }
    }

    /// One clip: a marked range of the recording.
    public struct Scene: Codable, Equatable, Sendable, Identifiable {
        /// "x1", "x2"…, in order.
        public var id: String
        public var start: Double
        public var end: Double
        /// What's said in it, from FindGood's transcript (`withWords`); empty until there is one.
        public var words: String
        /// What Vision sees in its middle frame ("aircraft", "airport", "sky").
        public var labels: [String]
        /// What the shots AI said is in it, when the recording was described (Next's "shots" job, from the
        /// sidecar's `shotIndex`); nil until then. Older readers ignore it.
        public var description: String?
        public init(id: String, start: Double, end: Double, words: String = "", labels: [String] = [], description: String? = nil) {
            self.id = id; self.start = start; self.end = end; self.words = words; self.labels = labels; self.description = description
        }
        public var seconds: Double { end - start }
        /// Its words, else its description, else its labels: a line to show it by.
        public var summary: String {
            let said = words.trimmingCharacters(in: .whitespacesAndNewlines)
            if !said.isEmpty { return said.count > 160 ? String(said.prefix(157)) + "…" : said }
            if let description, !description.isEmpty { return description }
            return labels.joined(separator: ", ")
        }
        /// Everything it can be searched by, lower case.
        public var searchText: String { ([words, description ?? ""] + labels).joined(separator: " ").lowercased() }
    }

    /// One stretch of FindGood's transcript (the sidecar's `transcript.segments`).
    public struct Said: Codable, Equatable, Sendable {
        public var start: Double
        public var end: Double
        public var text: String
        public init(start: Double, end: Double, text: String) { self.start = start; self.end = end; self.text = text }
    }

    public init(sourceFingerprint: String, originalFingerprint: String? = nil, durationSeconds: Double, cuts: [Double], black: [Span] = [],
                scenes: [Scene], refinedWithTranscript: Bool, madeAt: Date = Date()) {
        format = Self.formatName; version = Self.currentVersion
        self.sourceFingerprint = sourceFingerprint; self.originalFingerprint = originalFingerprint; self.durationSeconds = durationSeconds
        self.cuts = cuts; self.black = black; self.scenes = scenes; self.refinedWithTranscript = refinedWithTranscript; self.madeAt = madeAt
        wordsVersion = Self.currentWordsVersion
    }

    // MARK: The file beside the recording

    /// `<name>.mp4.clips.json` beside `media`.
    public static func url(beside media: URL) -> URL {
        media.deletingLastPathComponent().appendingPathComponent(media.lastPathComponent + suffix)
    }

    /// FindGood's sidecar beside `media`: `<name>.mp4.findgood.json`.
    public static func sidecarURL(beside media: URL) -> URL {
        media.deletingLastPathComponent().appendingPathComponent(media.lastPathComponent + ".findgood.json")
    }

    /// Whether a file at `relativePath` in an Overlay library may have a clips file beside it: Simon's own files in
    /// `Yours/`, and the long found recordings in `Found/Recordings/`. Nothing else is looked for, so a walk of
    /// the rest of the found footage costs nothing more.
    public static func mayHaveClips(relativePath: String) -> Bool {
        relativePath.hasPrefix(OverlayOwnMedia.yoursFolder + "/") || relativePath.hasPrefix(foundFolder + "/")
    }

    /// The clips beside `media`; nil when there are none (or they are of another format).
    public static func read(beside media: URL) -> ExtrasClips? {
        guard let data = try? Data(contentsOf: url(beside: media)) else { return nil }
        return decode(data)
    }

    public static func decode(_ data: Data) -> ExtrasClips? {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        guard let clips = try? decoder.decode(ExtrasClips.self, from: data), clips.format == formatName else { return nil }
        return clips
    }

    /// Written beside `media`, whole or not at all.
    public func write(beside media: URL) throws {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: Self.url(beside: media), options: .atomic)
    }

    // MARK: FindGood's transcript

    /// The transcript in a FindGood sidecar (`transcript.segments`); nil when it has none yet.
    public static func transcript(sidecar data: Data) -> [Said]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let transcript = object["transcript"] as? [String: Any], let segments = transcript["segments"] as? [[String: Any]] else { return nil }
        let said: [Said] = segments.compactMap { segment in
            guard let start = (segment["start"] as? NSNumber)?.doubleValue, let end = (segment["end"] as? NSNumber)?.doubleValue else { return nil }
            return Said(start: start, end: end, text: (segment["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return said.sorted { $0.start < $1.start }
    }

    /// The transcript in the FindGood sidecar beside `media`; nil when there's no sidecar or no transcript in it.
    public static func transcript(beside media: URL) -> [Said]? {
        (try? Data(contentsOf: sidecarURL(beside: media))).flatMap { transcript(sidecar: $0) }
    }

    /// One word of the transcript at the moment it is reckoned to be said.
    public struct TimedWord: Equatable, Sendable {
        public var at: Double
        public var word: String
    }

    /// Every word of the transcript at the moment it is reckoned to be said. FindGood's segments are sentences
    /// with only a start and an end, so each segment's words are taken to be spread evenly over it by their
    /// letters (a long word takes longer than a short one), and each word is said at its own middle.
    public static func timedWords(_ transcript: [Said]) -> [TimedWord] {
        var out: [TimedWord] = []
        for said in transcript where said.end > said.start {
            let words = said.text.split(whereSeparator: \.isWhitespace).map(String.init)
            // A word's share is its letters and the space after it.
            let total = Double(words.reduce(0) { $0 + $1.count + 1 })
            guard total > 0 else { continue }
            var before = 0.0
            for word in words {
                let share = Double(word.count + 1)
                out.append(TimedWord(at: said.start + (said.end - said.start) * (before + share / 2) / total, word: word))
                before += share
            }
        }
        return out.sorted { $0.at < $1.at }
    }

    /// The words of `timed` (in time order) said from `start` up to `end`.
    static func words(from start: Double, to end: Double, in timed: [TimedWord]) -> String {
        // The first word at or after the start, found by halving.
        var low = 0, high = timed.count
        while low < high { let mid = (low + high) / 2; if timed[mid].at < start { low = mid + 1 } else { high = mid } }
        var said: [String] = []
        while low < timed.count, timed[low].at < end { said.append(timed[low].word); low += 1 }
        return said.joined(separator: " ")
    }

    // MARK: Splitting

    /// Cuts closer together than this make one clip.
    public static let shortestBetweenCuts = 1.5
    /// A stretch longer than this is split.
    public static let longest = 30.0
    /// Where a long stretch is split: near every this many seconds.
    public static let step = 20.0
    /// A pause this far from a step's mark may be split at instead.
    public static let pauseReach = 8.0
    /// A gap between two transcript segments at least this long is a pause.
    public static let shortestPause = 0.25
    /// Pieces shorter than this are left out.
    public static let shortest = 1.0

    /// The recording's clips, from FFmpeg's `cuts` and `black` stretches over its `duration`: one clip between
    /// cuts (a cut under 1.5 s after the last is dropped), black left out, a stretch over 30 s split near
    /// every 20 s at the nearest pause in `transcript` (else on the mark), and pieces under 1 s dropped.
    /// Ids x1…xn in order; words and labels are left empty.
    public static func split(cuts: [Double], black: [Span] = [], duration: Double, transcript: [Said]? = nil) -> [Scene] {
        guard duration.isFinite, duration > 0 else { return [] }
        // Cuts, close ones merged, none hard against either end.
        var bounds: [Double] = [0]
        for cut in cuts.filter({ $0.isFinite && $0 > 0 && $0 < duration }).sorted() where cut - bounds.last! >= shortestBetweenCuts {
            bounds.append(cut)
        }
        if bounds.count > 1, duration - bounds.last! < shortestBetweenCuts { bounds.removeLast() }
        bounds.append(duration)
        // Each span with its black taken out.
        var pieces: [Span] = []
        let dark = black.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        for i in 0..<(bounds.count - 1) {
            var rest = [Span(start: bounds[i], end: bounds[i + 1])]
            for stretch in dark {
                rest = rest.flatMap { piece -> [Span] in
                    guard stretch.end > piece.start, stretch.start < piece.end else { return [piece] }
                    return [Span(start: piece.start, end: stretch.start), Span(start: stretch.end, end: piece.end)].filter { $0.end > $0.start }
                }
            }
            pieces += rest
        }
        // Long ones split near every 20 s, at a pause when the transcript has one.
        let pauses = Self.pauses(in: transcript ?? [])
        var spans: [Span] = []
        for piece in pieces {
            let length = piece.end - piece.start
            guard length > longest else { spans.append(piece); continue }
            let count = max(2, Int((length / step).rounded()))
            var at = piece.start
            for k in 1..<count {
                let mark = piece.start + length * Double(k) / Double(count)
                let room = (at + shortestBetweenCuts)...(piece.end - shortestBetweenCuts)
                let near = pauses.filter { abs($0 - mark) <= pauseReach && room.contains($0) }.min { abs($0 - mark) < abs($1 - mark) }
                let point = near ?? mark
                guard room.contains(point) else { continue }
                spans.append(Span(start: at, end: point))
                at = point
            }
            spans.append(Span(start: at, end: piece.end))
        }
        return spans.filter { $0.end - $0.start >= shortest }.enumerated().map { Scene(id: "x\($0.offset + 1)", start: r($0.element.start), end: r($0.element.end)) }
    }

    /// The middle of every gap between transcript segments of at least `shortestPause`.
    static func pauses(in transcript: [Said]) -> [Double] {
        let said = transcript.sorted { $0.start < $1.start }
        guard said.count > 1 else { return [] }
        return (1..<said.count).compactMap { i in
            let gap = said[i].start - said[i - 1].end
            return gap >= shortestPause ? (said[i - 1].end + said[i].start) / 2 : nil
        }
    }

    static func r(_ seconds: Double) -> Double { (seconds * 1000).rounded() / 1000 }

    // MARK: Words and labels

    /// `scenes` with the words said over each from `transcript`: each word goes to the one clip it is reckoned
    /// to be said in (`timedWords`), so neighbouring clips don't repeat a sentence.
    public static func withWords(_ scenes: [Scene], transcript: [Said]?) -> [Scene] {
        guard let transcript else { return scenes }
        let timed = timedWords(transcript)
        return scenes.map { var scene = $0; scene.words = words(from: scene.start, to: scene.end, in: timed); return scene }
    }

    /// How sure Vision must be of a label.
    public static let labelConfidence: Float = 0.3
    /// At most this many labels a clip.
    public static let labelCount = 5

    /// `scenes` with what Vision sees in each one's middle frame: the top labels it is at least 30% sure of,
    /// underscores as spaces. Scenes in `keep` (same start and end as one labelled before) keep those labels.
    public static func labelled(_ scenes: [Scene], in url: URL, keep: [Scene] = []) async -> [Scene] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 512, height: 512)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        var out: [Scene] = []
        for var scene in scenes {
            if Task.isCancelled { return out + scenes.dropFirst(out.count) }
            if let old = keep.first(where: { abs($0.start - scene.start) < 0.05 && abs($0.end - scene.end) < 0.05 }) {
                scene.labels = old.labels
            } else if let image = try? await generator.image(at: CMTime(seconds: (scene.start + scene.end) / 2, preferredTimescale: 600)).image {
                scene.labels = labels(of: image)
            }
            out.append(scene)
        }
        return out
    }

    /// What Vision sees in a picture.
    public static func labels(of image: CGImage) -> [String] {
        let request = VNClassifyImageRequest()
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return [] }
        return (request.results ?? []).filter { $0.confidence >= labelConfidence }.sorted { $0.confidence > $1.confidence }
            .prefix(labelCount).map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
    }

    #if os(macOS)
    // MARK: Finding them

    /// A video's length in seconds, from AVFoundation.
    public static func seconds(_ url: URL) async throws -> Double {
        let seconds = try await AVURLAsset(url: url).load(.duration).seconds
        guard seconds.isFinite, seconds > 0 else { throw CoreError.invalid("\(url.lastPathComponent) has no length.") }
        return seconds
    }

    /// What FFmpeg's detectors found.
    public struct Detection: Equatable, Sendable {
        public var cuts: [Double]
        public var black: [ClosedRange<Double>]
    }

    /// Every frame at 320 px through FFmpeg's scene and black detectors (as FindGood's shot finder reads
    /// them): many times real time on Apple silicon, so an hour takes a few minutes. Cancelling stops FFmpeg.
    public static func detectCuts(_ url: URL) async throws -> Detection {
        guard let ffmpeg = LocalVideoExport.executable else { throw CoreError.invalid(VideoConversion.missingFFmpeg) }
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("cutgood-extras-cuts-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: log) }
        let arguments = ["-nostdin", "-hide_banner", "-nostats", "-hwaccel", "videotoolbox", "-i", url.path, "-an",
                         "-vf", "scale=320:-2,scdet=threshold=8,blackdetect=d=0.2:pix_th=0.10", "-f", "null", "-"]
        try await run(ffmpeg, arguments, stderr: log, name: url.lastPathComponent)
        return parse((try? String(contentsOf: log, encoding: .utf8)) ?? "")
    }

    /// The detectors' lines from FFmpeg's log.
    public static func parse(_ log: String) -> Detection {
        func numbers(_ pattern: String) -> [Double] {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
            return re.matches(in: log, range: NSRange(log.startIndex..., in: log)).compactMap { m in
                Range(m.range(at: 1), in: log).flatMap { Double(log[$0]) }
            }
        }
        let starts = numbers(#"black_start:([0-9.]+)"#), ends = numbers(#"black_end:([0-9.]+)"#)
        return Detection(cuts: numbers(#"lavfi\.scd\.time: ([0-9.]+)"#), black: zip(starts, ends).filter { $0 <= $1 }.map { $0...$1 })
    }

    /// FFmpeg run with its log to a file (never a pipe that could fill), stopped when the task is cancelled.
    private static func run(_ executable: URL, _ arguments: [String], stderr: URL, name: String) async throws {
        FileManager.default.createFile(atPath: stderr.path, contents: nil)
        let handle = try FileHandle(forWritingTo: stderr)
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = handle
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try Task.checkCancellation()
        try process.run()
        let box = Stoppable(process)
        try await BlockingWork.run(onCancel: { box.stop() }) { cancellation in
            // Exit is signalled from Process's own queue; cancellation is looked at every second.
            while exited.wait(timeout: .now() + 1) == .timedOut { try cancellation.check() }
        }
        try Task.checkCancellation()
        if process.terminationStatus != 0 { throw CoreError.invalid("FFmpeg couldn’t read the pictures in \(name).") }
    }

    private final class Stoppable: @unchecked Sendable {
        let process: Process
        init(_ process: Process) { self.process = process }
        func stop() { if process.isRunning { process.terminate() } }
    }
    #endif
}
