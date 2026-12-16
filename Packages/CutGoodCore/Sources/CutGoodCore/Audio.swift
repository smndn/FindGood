import Foundation
import AVFoundation
import CryptoKit

public enum AudioService {
    public static let maximumBytes: Int64 = 512 * 1024 * 1024
    public static let maximumDurationUs: Int64 = 4 * 60 * 60 * 1_000_000
    /// Nearest sample boundary; half ties round forward. Avoid floating-point drift and overflowing us*rate.
    public static func frame(us: Int64, sampleRate: Int64) -> Int64 {
        (us / 1_000_000) * sampleRate + ((us % 1_000_000) * sampleRate + 500_000) / 1_000_000
    }
    public static func microseconds(frames: Int64, sampleRate: Int64) -> Int64 {
        (frames / sampleRate) * 1_000_000 + ((frames % sampleRate) * 1_000_000 + sampleRate / 2) / sampleRate
    }
    public static func hashFile(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var hash = SHA256()
        while let bytes = try handle.read(upToCount: 1_048_576), !bytes.isEmpty { try Task.checkCancellation(); hash.update(data: bytes) }
        return hash.finalize().hex
    }
    public static func inspect(_ url: URL, id: String = UUID().uuidString, relativePath: String? = nil) throws -> LocalSource {
        let ext = url.pathExtension.lowercased()
        try Contract.require(["wav", "wave", "aif", "aiff", "m4a", "mp3", "flac", "caf"].contains(ext), "Choose an audio file (WAV, AIFF, M4A, MP3, FLAC or CAF). Use video import for MOV, MP4 or M4V.")
        let size = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        try Contract.require(size.isRegularFile == true && Int64(size.fileSize ?? 0) > 0 && Int64(size.fileSize ?? 0) <= maximumBytes, "Audio must be a regular file, up to 512 MiB.")
        let audio = try AVAudioFile(forReading: url)
        let rate = Int64(audio.processingFormat.sampleRate)
        try Contract.require(rate > 0 && rate <= 768_000 && Double(rate) == audio.processingFormat.sampleRate && audio.processingFormat.channelCount > 0 && audio.processingFormat.channelCount <= 2, "This increment supports mono/stereo audio with an integer sample rate.")
        let duration = microseconds(frames: audio.length, sampleRate: rate)
        try Contract.require(audio.length > 0 && duration <= maximumDurationUs, "Audio must be nonempty and no longer than four hours.")
        return LocalSource(id: id, filename: url.lastPathComponent, relativePath: relativePath ?? "Media/\(id).\(ext)", sha256: try hashFile(url), byteSize: Int64(size.fileSize!), durationUs: duration, sampleRateHz: rate, channels: audio.processingFormat.channelCount, frameCount: audio.length)
    }
    public static func verify(_ source: LocalSource, at url: URL) throws {
        try Contract.require(source.video == nil, "Video requires the local video pipeline.")
        let actual = try inspect(url, id: source.id, relativePath: source.relativePath)
        try Contract.require(actual.sha256 == source.sha256 && actual.byteSize == source.byteSize && actual.durationUs == source.durationUs && actual.sampleRateHz == source.sampleRateHz && actual.channels == source.channels && actual.frameCount == source.frameCount, "Media is missing or changed. Reopen a complete project copy with the original audio.")
    }
    public static func peaks(_ url: URL, bins: Int = 800) throws -> [Float] {
        let audio = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 16_384), audio.length > 0, bins > 0 else { return [] }
        var peaks = [Float](repeating: 0, count: bins), offset: Int64 = 0
        while offset < audio.length {
            try Task.checkCancellation(); try audio.read(into: buffer)
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            for i in 0..<Int(buffer.frameLength) {
                let bin = min(bins - 1, Int((offset + Int64(i)) * Int64(bins) / audio.length))
                for channel in 0..<Int(audio.processingFormat.channelCount) { peaks[bin] = max(peaks[bin], abs(channels[channel][i])) }
            }
            offset += Int64(buffer.frameLength)
        }
        return peaks
    }
}

/// Uses absolute PCM peaks, never display-normalized waveform bars. Quiet speech
/// above the quiet level (-48 dBFS) in either channel protects the entire analysis window.
public enum AudioGapCleanup {
    /// What counts as a gap and how much of it stays.
    public struct Settings: Equatable, Sendable {
        /// A 10 ms window whose peak is below this is quiet.
        public var quietLevel: Float
        /// Shorter quiet stretches are left alone.
        public var minimumGapUs: Int64
        /// Kept on both sides of a shortened gap, to protect consonants and leave a short breath.
        public var pauseUs: Int64
        /// With the transcript (`tightening(_:assetID:durationUs:peaks:words:paragraphStarts:settings:)`):
        /// at a sentence or paragraph break whose gap holds a breath just before the next line, this
        /// much of it, centred on its loudest part, is kept with the line, running on into it. 0
        /// keeps none. Mid-sentence gaps never keep one.
        public var breathUs: Int64
        public init(quietLevel: Float = 0.003981072, minimumGapUs: Int64 = 220_000, pauseUs: Int64 = 50_000, breathUs: Int64 = 0) {
            self.quietLevel = quietLevel; self.minimumGapUs = minimumGapUs; self.pauseUs = pauseUs; self.breathUs = breathUs
        }
        /// The take editor's tight pacing: -48 dBFS, gaps of 220 ms or more, 50 ms kept each side.
        public static let standard = Settings()
        /// A voiceover read to a script. Narration over picture needs a beat between lines: 100 ms
        /// each side leaves at least 200 ms, where 100 ms sounds rushed. Close-miked reads fade out
        /// slowly, and 100 ms keeps soft word endings that 50 ms can clip. Only gaps of 300 ms or
        /// more are touched, so short pauses inside a sentence keep their rhythm, and fewer pieces
        /// keep a long master's edit well inside its 500 ranges. Same -48 dBFS level. Between
        /// sentences a breath of up to 150 ms is kept: enough to be heard as a breath taken, so the
        /// next line doesn't start out of nowhere; a whole breath (300 to 600 ms) drags.
        public static let voiceover = Settings(minimumGapUs: 300_000, pauseUs: 100_000, breathUs: 150_000)
    }


    /// The voiceover's pacing: the silence pass below, and every gap between two of `words` of at
    /// least `minimumGapUs` shortened to `pauseUs` after the word before and before the word after,
    /// whatever its level: a gap holding a breath or room noise is not quiet, and the silence pass
    /// leaves it whole. The words' edges are the forced aligner's, so they are trusted. At a sentence
    /// break (the word before ends in . ? ! : or …) or before a word in `paragraphStarts`, a breath
    /// taken before the next line stays with it (`breathCut`). Only what the edit keeps is cut,
    /// never inside a word's own time, and the result stays within the edit's range limit: past
    /// it, the shortest cuts are left out.
    public static func tightening(_ document: EditDocument, assetID: String, durationUs: Int64, peaks: [Float],
                                  words: [TranscriptWord], paragraphStarts: Set<String> = [], settings: Settings) throws -> EditDocument {
        try document.validate()
        try validate(settings)
        guard durationUs > 0 else { return document }
        try Contract.require(peaks.allSatisfy { $0.isFinite && $0 >= 0 }, "Invalid audio analysis.")
        // Only the words the edit keeps bound a gap: a word already cut (a fluff, a retake) is not
        // there to keep a margin after, so its margin would be a sliver of breath between two cuts.
        let kept = words.filter { word in
            guard let start = word.startUs, let end = word.endUs, end > start else { return false }
            let middle = (start + end) / 2
            return document.ranges.contains { $0.assetId == assetID && $0.startUs <= middle && middle < $0.endUs }
        }
        let keptAudio = document.ranges.filter { $0.assetId == assetID }.map { TimeIntervalUs(startUs: $0.startUs, endUs: $0.endUs) }
        let gaps = transcriptCuts(words: kept, paragraphStarts: paragraphStarts, durationUs: durationUs, peaks: peaks, settings: settings, keptAudio: keptAudio)
        let quiet = peaks.contains(where: { $0 > 0.012 }) ? quietStretches(durationUs: durationUs, peaks: peaks, settings: settings) : []
        // Each range's cuts: the silence pass's and the transcript's, merged.
        var plans: [(range: SourceRange, cuts: [TimeIntervalUs])] = []
        for range in document.ranges {
            try Task.checkCancellation()
            guard range.assetId == assetID else { plans.append((range, [])); continue }
            var cuts = silenceCuts(in: range, quiet: quiet, durationUs: durationUs, settings: settings)
            for gap in gaps {
                let low = max(range.startUs, gap.startUs), high = min(range.endUs, gap.endUs)
                if high > low { cuts.append(TimeIntervalUs(startUs: low, endUs: high)) }
            }
            plans.append((range, merged(cuts)))
        }
        // Each cut strictly inside what a range keeps adds a range. Past the limit, the shortest go.
        func pieces(_ plan: (range: SourceRange, cuts: [TimeIntervalUs])) -> Int {
            var cursor = plan.range.startUs, count = 0
            for cut in plan.cuts { if cut.startUs > cursor { count += 1 }; cursor = cut.endUs }
            return count + (cursor < plan.range.endUs ? 1 : 0)
        }
        let over = plans.reduce(0) { $0 + pieces($1) } - document.rangeLimit
        if over > 0 {
            var interior: [(plan: Int, cut: Int, length: Int64)] = []
            for (p, plan) in plans.enumerated() {
                for (c, cut) in plan.cuts.enumerated() where cut.startUs > plan.range.startUs && cut.endUs < plan.range.endUs
                    && (c == 0 || plan.cuts[c - 1].endUs < cut.startUs) && (c + 1 == plan.cuts.count || plan.cuts[c + 1].startUs > cut.endUs) {
                    interior.append((p, c, cut.endUs - cut.startUs))
                }
            }
            let dropped = Set(interior.sorted { $0.length < $1.length }.prefix(over).map { "\($0.plan)-\($0.cut)" })
            for p in plans.indices {
                plans[p].cuts = plans[p].cuts.enumerated().filter { !dropped.contains("\(p)-\($0.offset)") }.map(\.element)
            }
        }
        var ranges: [SourceRange] = []
        for plan in plans {
            if plan.cuts.isEmpty { ranges.append(plan.range); continue }
            ranges += try EditDocument.cutSourceRange(plan.range, cuts: plan.cuts).ranges.map { part in
                var copy = part; copy.id = UUID().uuidString; return copy
            }
        }
        let result = EditDocument(ranges: ranges, rangeLimit: document.rangeLimit)
        try result.validate()
        return result
    }

    /// A piece of a gap shorter than this is not worth a cut of its own (beside a kept breath).
    static let smallestCutUs: Int64 = 20_000

    /// The transcript's gaps to cut, in source time, before they meet the edit. A breath is looked
    /// for only in `keptAudio` (nil: anywhere): a word the edit cut is not a breath.
    static func transcriptCuts(words: [TranscriptWord], paragraphStarts: Set<String>, durationUs: Int64, peaks: [Float],
                               settings: Settings, keptAudio: [TimeIntervalUs]? = nil) -> [TimeIntervalUs] {
        let timed = words.filter { !$0.isSpacing && $0.startUs != nil && $0.endUs != nil && $0.endUs! > $0.startUs! }
            .sorted { $0.startUs! < $1.startUs! }
        var cuts: [TimeIntervalUs] = []
        var reach: Int64?, before = ""
        for word in timed {
            let start = word.startUs!, end = word.endUs!
            if let reach, start - reach >= settings.minimumGapUs {
                let cut = TimeIntervalUs(startUs: reach + settings.pauseUs, endUs: start - settings.pauseUs)
                if cut.endUs > cut.startUs {
                    let breakHere = endsSentence(before) || paragraphStarts.contains(word.id)
                    if settings.breathUs > 0, breakHere,
                       let breath = loudest(in: cut, durationUs: durationUs, peaks: peaks, above: settings.quietLevel, within: keptAudio) {
                        let piece = breathCut(cut, breathAtUs: breath, breathUs: settings.breathUs)
                        if piece.endUs - piece.startUs >= smallestCutUs { cuts.append(piece) }
                    } else {
                        cuts.append(cut)
                    }
                }
            }
            if end > (reach ?? .min) { reach = end; before = word.text }
        }
        return cuts
    }

    /// What is cut of a sentence break's gap `cut` with a breath loudest at `breathAtUs`. Kept, the
    /// breath runs on into the next line: `breathUs` round its loudest part, and whatever lies
    /// between it and the pause before the line, when that is no more than `breathUs`; the cut is
    /// what comes before it. A breath further out (one let out after the last line, or taken in the
    /// middle of a long pause) is cut with the rest: kept, it would be a blip alone between two
    /// joins (measured 2026-10-10: every voiceover had 20 to 30 of them).
    static func breathCut(_ cut: TimeIntervalUs, breathAtUs breath: Int64, breathUs: Int64) -> TimeIntervalUs {
        var keepStart = max(cut.startUs, breath - breathUs / 2)
        let keepEnd = min(cut.endUs, keepStart + breathUs)
        keepStart = max(cut.startUs, keepEnd - breathUs)
        guard cut.endUs - keepEnd <= breathUs else { return cut }
        return TimeIntervalUs(startUs: cut.startUs, endUs: keepStart)
    }

    /// The word ends a sentence: its last letter, past closing quotes and brackets, is . ? ! : or ….
    static func endsSentence(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'”’)]» ").union(.whitespacesAndNewlines))
        guard let last = trimmed.last else { return false }
        return ".?!:…".contains(last)
    }

    /// The middle of the loudest 10 ms window inside `interval` (and inside one of `within`, when
    /// given), when one is above `level`.
    static func loudest(in interval: TimeIntervalUs, durationUs: Int64, peaks: [Float], above level: Float,
                        within: [TimeIntervalUs]? = nil) -> Int64? {
        guard !peaks.isEmpty, durationUs > 0 else { return nil }
        let count = Int64(peaks.count)
        var best: (Int64, Float)?
        for index in 0..<peaks.count {
            let middle = (Int64(index) * durationUs / count + Int64(index + 1) * durationUs / count) / 2
            guard middle >= interval.startUs, middle < interval.endUs, peaks[index] >= level else { continue }
            if let within, !within.contains(where: { $0.startUs <= middle && middle < $0.endUs }) { continue }
            if best == nil || peaks[index] > best!.1 { best = (middle, peaks[index]) }
        }
        return best?.0
    }

    /// Cuts sorted, overlapping and touching ones joined.
    static func merged(_ cuts: [TimeIntervalUs]) -> [TimeIntervalUs] {
        var result: [TimeIntervalUs] = []
        for cut in cuts.sorted(by: { $0.startUs < $1.startUs }) where cut.endUs > cut.startUs {
            if let last = result.last, cut.startUs <= last.endUs { result[result.count - 1].endUs = max(last.endUs, cut.endUs) }
            else { result.append(cut) }
        }
        return result
    }

    static func validate(_ settings: Settings) throws {
        try Contract.require(settings.quietLevel.isFinite && settings.quietLevel > 0 && settings.pauseUs >= 0 && settings.breathUs >= 0
                             && settings.minimumGapUs > 2 * settings.pauseUs, "Invalid gap cleanup settings.")
    }

    /// The stretches whose 10 ms peaks stay below `quietLevel`.
    static func quietStretches(durationUs: Int64, peaks: [Float], settings: Settings) -> [TimeIntervalUs] {
        var quiet: [TimeIntervalUs] = []
        var start: Int?
        for index in 0...peaks.count {
            if index < peaks.count && peaks[index] < settings.quietLevel {
                if start == nil { start = index }
            } else if let first = start {
                quiet.append(TimeIntervalUs(startUs: Int64(first) * durationUs / Int64(peaks.count),
                                            endUs: Int64(index) * durationUs / Int64(peaks.count)))
                start = nil
            }
        }
        return quiet
    }

    /// The silence pass's cuts in one kept range: each quiet stretch of `minimumGapUs` or more in
    /// it, less `pauseUs` each side. A side that is the range's own edge inside the recording is a
    /// cut already, with no word to protect: no margin there, so no sliver is left beside the cut.
    static func silenceCuts(in range: SourceRange, quiet: [TimeIntervalUs], durationUs: Int64 = .max, settings: Settings) -> [TimeIntervalUs] {
        quiet.compactMap { gap -> TimeIntervalUs? in
            let low = max(range.startUs, gap.startUs), high = min(range.endUs, gap.endUs)
            guard high - low >= settings.minimumGapUs else { return nil }
            let atCutBefore = low == range.startUs && range.startUs > 0
            let atCutAfter = high == range.endUs && range.endUs < durationUs
            return TimeIntervalUs(startUs: atCutBefore ? low : low + settings.pauseUs, endUs: atCutAfter ? high : high - settings.pauseUs)
        }
    }
}

/// How a voiceover's pauses are paced, as the on-camera cut has its styles (`EditorAgent.CutStyle`).
/// Pacing changes only the silences: mistakes, restarts and repeats go in the AI cut before it
/// (`ScriptCut`), at every pacing, Relaxed included. Each is gap settings at the same -48 dBFS
/// level: the shortest gap that is shortened, what is kept on each side of it, so the longest
/// pause left is about twice that, and the breath kept at a sentence break. The gaps are the
/// transcript's (the aligner's word edges) as well as the waveform's silences, so a gap holding a
/// breath or room noise is shortened too. Stored by raw value, so the names never change.
public enum VoiceoverPacing: String, Codable, CaseIterable, Sendable {
    /// A podcast or a slow read.
    case relaxed
    /// Narration over picture.
    case natural
    /// A brisk explainer.
    case tight
    /// A fast social edit.
    case ultraTight

    public static let standard = VoiceoverPacing.natural
    public var title: String {
        switch self {
        case .relaxed: "Relaxed"
        case .natural: "Natural"
        case .tight: "Tight"
        case .ultraTight: "Ultra-tight"
        }
    }
    public var summary: String {
        switch self {
        case .relaxed: "Keeps long pauses; mistakes still go"
        case .natural: "A beat between lines; long pauses shortened"
        case .tight: "Short pauses; keeps moving"
        case .ultraTight: "No breaths between lines, for fast social edits"
        }
    }
    /// Breaths (2026-10-06): kept only at a sentence or paragraph break that holds one, and only a
    /// little of it, round its loudest part: relaxed 200 ms, natural 150 ms, tight 100 ms (a quick
    /// intake still heard), ultra-tight none. Mid-sentence gaps keep none at any pacing. Since
    /// 2026-10-10 only a breath taken just before the next line is kept, running on into it
    /// (`AudioGapCleanup.breathCut`); one alone in the gap was a blip between two joins.
    ///
    /// Measured on a real 9-minute read, after its AI cut (6:04 of words; 2026-09-30). These
    /// numbers predate the transcript's gaps and the breath rule (silences only), so every pacing
    /// now shortens more gaps and saves more than they say:
    /// - relaxed: pauses under a second stay whole (most of a read's sentence breaks and thinking
    ///   pauses are 300 to 900 ms); longer ones become 600 ms. 5 pauses shortened, 3 s saved.
    /// - natural: `AudioGapCleanup.Settings.voiceover`, 300 ms and 100 ms: 200 ms left between
    ///   lines. 70 shortened, 24 s saved, none inside a word.
    /// - tight: from 200 ms, 60 ms each side: 120 ms left, about the take editor's tight pacing
    ///   (`AudioGapCleanup.Settings.standard`) with a little more kept for close-miked word endings.
    ///   117 shortened, 35 s saved, 1 a quiet stop inside a word.
    /// - ultraTight: from 150 ms, 40 ms each side: 80 ms left. 162 shortened, 44 s saved, 3 of
    ///   them stops inside words (heard as a word said quickly); a soft ending can lose its tail.
    public var settings: AudioGapCleanup.Settings {
        switch self {
        case .relaxed: AudioGapCleanup.Settings(minimumGapUs: 1_000_000, pauseUs: 300_000, breathUs: 200_000)
        case .natural: .voiceover
        case .tight: AudioGapCleanup.Settings(minimumGapUs: 200_000, pauseUs: 60_000, breathUs: 100_000)
        case .ultraTight: AudioGapCleanup.Settings(minimumGapUs: 150_000, pauseUs: 40_000, breathUs: 0)
        }
    }
}

extension VoiceoverPacing {
    /// What a sliver left after pacing may be: a kept piece this short, wordless, with a cut each
    /// side, is a crumb the gaps' arithmetic left, never a breath kept on purpose (those are
    /// `breathUs` long, 100 ms or more).
    public static let crumbUs: Int64 = 60_000

    /// The AI's word cut, paced: its slivers dropped (`EditDocument.droppingSlivers`), the
    /// transcript's gaps and the waveform's silences shortened, a short breath kept at a sentence
    /// or paragraph break (`AudioGapCleanup`), the silence left beside a snapped join dropped
    /// (`JoinSnapping.droppingSilentPieces`), and any crumb pacing left. `peaks` are
    /// `JoinSnapping.levels` (5 ms bins). A new paragraph is where the master's piece changes
    /// (word ids are r<k>-<its own id>, `VoiceoverStitch.transcript`).
    public func pace(_ edit: EditDocument, source: LocalSource, words: [TranscriptWord], peaks: [Float]) throws -> EditDocument {
        let clean = try edit.droppingSlivers(assetId: source.id, words: words)
        // The gap cleanup reads 10 ms windows; `peaks` are 5 ms bins.
        let bins = max(1, Int((source.durationUs + 9_999) / 10_000))
        var coarse = [Float](repeating: 0, count: bins)
        for (index, peak) in peaks.enumerated() {
            let bin = min(bins - 1, index * bins / max(1, peaks.count))
            coarse[bin] = max(coarse[bin], peak)
        }
        let spoken = words.filter { !$0.isSpacing }
        func piece(_ id: String) -> Substring? { id.first == "r" ? id.firstIndex(of: "-").map { id[id.startIndex..<$0] } : nil }
        let paragraphs = Set(zip(spoken, spoken.dropFirst()).filter { piece($0.id) != piece($1.id) }.map(\.1.id))
        let tightened = try AudioGapCleanup.tightening(clean, assetID: source.id, durationUs: source.durationUs, peaks: coarse,
                                                       words: words, paragraphStarts: paragraphs, settings: settings)
        let quiet = try JoinSnapping.droppingSilentPieces(tightened, words: words, assetID: source.id, durationUs: source.durationUs, peaks: peaks)
        return try quiet.droppingSlivers(assetId: source.id, words: words, limitUs: Self.crumbUs)
    }

    /// `pace`, then every join on a zero crossing (`JoinPass.onZeroCrossings`) of the master at `media`.
    public func pace(_ edit: EditDocument, source: LocalSource, words: [TranscriptWord], peaks: [Float], media: URL) throws -> EditDocument {
        try JoinPass.onZeroCrossings(pace(edit, source: source, words: words, peaks: peaks), words: words, source: source, url: media)
    }
}

/// The last pass over a cut's joins, so none clicks or cuts sound off hard:
///
/// 1. `onZeroCrossings`: every join's boundaries move to the nearest zero crossing, at most
///    `zeroCrossingReachUs` away, never into a word they were outside. After `JoinSnapping` the
///    boundary sits in a pause already; this takes the last small step off it.
/// 2. `render`: the cut played with a short equal-power crossfade at every join, centred on it,
///    using the recording's own audio past each side (the handles), so a join can't click even
///    where the two sides are not quiet. The output is exactly as long as `AudioService.render`'s,
///    and every sample more than half a crossfade from a join is the same.
/// 3. `inspect`: each join measured on the rendered audio: a click (a sample-to-sample step far
///    above the steps around it), sound cut off (loud before, much quieter straight after), or a
///    level jump inside running sound. Snapped joins in pauses pass; a word starting after a pause
///    is not a jump.
///
/// `AudioService.render`, which the take editor plays and exports, butts pieces together with no
/// fade at all; the voiceover renders with this crossfade. An export that places the pieces as
/// clips can match it with a `crossfadeUs / 2` fade out and fade in on each side of every join.
public enum JoinPass {
    /// 10 ms, 5 ms each side of the join. A butt join is a step in the waveform, heard as a click;
    /// a raised-cosine ramp of a few milliseconds removes it (a step spread over 5 ms has almost
    /// nothing left above a few hundred hertz). Much longer and the crossfade would bring in the
    /// sound past each cut, and blur the consonant at a join inside speech; 10 ms is below the
    /// ~20 ms at which two overlapping sounds start to be heard as two, and after snapping the
    /// handles are pause anyway.
    public static let crossfadeUs: Int64 = 10_000
    /// How far a boundary may move to reach a zero crossing: a 180 Hz voice crosses zero every
    /// 2.8 ms, so 2 ms each way finds one; it is less than a tenth of the shortest pause pacing leaves.
    public static let zeroCrossingReachUs: Int64 = 2_000

    // MARK: 1. Zero crossings

    /// The same, reading only the few milliseconds around each boundary from the source file.
    public static func onZeroCrossings(_ document: EditDocument, words: [TranscriptWord], source: LocalSource, url: URL,
                                       reachUs: Int64 = zeroCrossingReachUs) throws -> EditDocument {
        let file = try AVAudioFile(forReading: url)
        return try onZeroCrossings(document, words: words, assetID: source.id, sampleRate: source.sampleRateHz, reachUs: reachUs) { start, count in
            try read(file, from: start, count: count)
        }
    }

    static func onZeroCrossings(_ document: EditDocument, words: [TranscriptWord], assetID: String, sampleRate: Int64, reachUs: Int64,
                                window: (Int64, Int) throws -> [Float]) throws -> EditDocument {
        try document.validate()
        let spoken = JoinSnapping.timedWords(words)
        let reach = max(1, AudioService.frame(us: reachUs, sampleRate: sampleRate))
        func inside(_ t: Int64) -> Bool { spoken.contains { $0.0 < t && t < $0.1 } }
        var ranges = document.ranges
        let original = ranges
        let order = ranges.indices.filter { ranges[$0].assetId == assetID }.sorted { ranges[$0].startUs < ranges[$1].startUs }
        /// The crossing nearest `us`, from `low` to `high` (microseconds), not inside a word unless `us` is.
        func crossing(_ us: Int64, low: Int64, high: Int64) throws -> Int64 {
            let frame = AudioService.frame(us: us, sampleRate: sampleRate)
            let samples = try window(frame - reach - 1, Int(2 * reach + 2))
            let wasInside = inside(us)
            for distance in 0...reach {
                for candidate in distance == 0 ? [frame] : [frame - distance, frame + distance] {
                    let i = Int(candidate - (frame - reach - 1))
                    guard i >= 1, i < samples.count else { continue }
                    let a = samples[i - 1], b = samples[i]
                    guard (a <= 0 && b >= 0) || (a >= 0 && b <= 0) else { continue }
                    let t = AudioService.microseconds(frames: candidate, sampleRate: sampleRate)
                    guard t > low, t < high, wasInside || !inside(t) else { continue }
                    return t
                }
            }
            return us
        }
        for (k, i) in order.enumerated() {
            let range = original[i]
            let previousEnd = k > 0 ? original[order[k - 1]].endUs : 0
            let nextStart = k + 1 < order.count ? original[order[k + 1]].startUs : range.sourceDurationUs
            var start = range.startUs, end = range.endUs
            if start > 0, !(k > 0 && previousEnd == start) { start = try crossing(start, low: previousEnd - 1, high: end) }
            if end < range.sourceDurationUs, !(k + 1 < order.count && nextStart == end) { end = try crossing(end, low: start, high: nextStart + 1) }
            ranges[i].startUs = start; ranges[i].endUs = end
        }
        let result = EditDocument(ranges: ranges)
        try result.validate()
        return result
    }

    // MARK: 2. The render

    // MARK: 3. The check

    // MARK: Reading

    /// `count` frames of the first channel from `start`, silence outside the file.
    static func read(_ file: AVAudioFile, from start: Int64, count: Int) throws -> [Float] {
        try readChannels(file, from: start, count: count)[0]
    }

    static func readChannels(_ file: AVAudioFile, from start: Int64, count: Int) throws -> [[Float]] {
        let channels = Int(file.processingFormat.channelCount)
        var result = [[Float]](repeating: [Float](repeating: 0, count: count), count: channels)
        let first = max(0, start), last = min(file.length, start + Int64(count))
        guard first < last else { return result }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(last - first)) else {
            throw CoreError.invalid("Cannot allocate audio buffer.")
        }
        file.framePosition = first
        try file.read(into: buffer, frameCount: AVAudioFrameCount(last - first))
        guard let data = buffer.floatChannelData else { return result }
        for c in 0..<channels {
            for n in 0..<Int(buffer.frameLength) { result[c][Int(first - start) + n] = data[c][n] }
        }
        return result
    }
}

/// Joins moved into the quiet. A word cut is made at word times, and a cloud transcript's word
/// starts run late: measured on a real 9-minute read (2026-09-30), the sound begins a median 50 ms
/// (90th percentile 120 ms) before a word's start, so a cut made at a removed word's start kept the
/// first sound of that word, and 27 of 32 joins had sound right beside them (a clipped breath, the
/// start of a cut word). The fix is here, not in the AI: each boundary of a word cut moves to the
/// quietest point of the gap it sits in, measured on the audio.
///
/// A boundary's gap runs between the words either side of it: for the end of a kept stretch, from
/// the end of the last word before it to the start of the next word (the removed one); for a start,
/// from the end of the word before (removed) to the start of the first kept word. It never reaches
/// into another kept stretch, and a boundary inside a word (a hand edit) is left alone. In that gap
/// the boundary goes to the middle of the longest quiet run (5 ms bins under -48 dBFS, the level
/// `AudioGapCleanup` calls quiet), or, where nothing is that quiet, to the quietest bin. Word ends
/// sit near the sound and starts are late, so the quiet run is the real pause, before the late word's
/// true start: the boundary moves away from the next word's sound and never into a kept word's timing.
///
/// Run on the word cut before pacing (`AudioGapCleanup`): pacing's own joins are made in the quiet
/// already, and snapping them would undo it. Pacing then leaves a short piece of pure silence at a
/// snapped join; `droppingSilentPieces` takes those out, so a join keeps the pacing's pause each
/// side and no more.
public enum JoinSnapping {
    /// The resolution the audio is measured at.
    public static let binUs: Int64 = 5_000
    /// -48 dBFS, `AudioGapCleanup.Settings.standard.quietLevel`.
    public static let quietLevel: Float = 0.003981072
    /// Only pieces this short can be dropped as silence.
    public static let silentPieceLimitUs: Int64 = 500_000

    /// `document`'s ranges of `assetID` with their joins moved into the quiet of `peaks` (levels
    /// over `durationUs`, evenly binned). `words` are the transcript's words on the same clock.
    public static func snapping(_ document: EditDocument, words: [TranscriptWord], assetID: String, durationUs: Int64,
                                peaks: [Float], quietLevel: Float = quietLevel) throws -> EditDocument {
        try document.validate()
        guard durationUs > 0, !peaks.isEmpty else { return document }
        try Contract.require(peaks.allSatisfy { $0.isFinite && $0 >= 0 }, "Invalid audio analysis.")
        let spoken = timedWords(words)
        let level = Levels(peaks: peaks, durationUs: durationUs, quietLevel: quietLevel)
        func inside(_ t: Int64) -> Bool { spoken.contains { $0.0 < t && t < $0.1 } }
        func lastEnd(atOrBefore t: Int64) -> Int64? { spoken.lazy.map(\.1).filter { $0 <= t }.max() }
        func firstStart(atOrAfter t: Int64) -> Int64? { spoken.lazy.map(\.0).filter { $0 >= t }.min() }

        var ranges = document.ranges
        let original = ranges
        let order = ranges.indices.filter { ranges[$0].assetId == assetID }.sorted { ranges[$0].startUs < ranges[$1].startUs }
        for (k, i) in order.enumerated() {
            let range = original[i]
            let previousEnd = k > 0 ? original[order[k - 1]].endUs : 0
            let nextStart = k + 1 < order.count ? original[order[k + 1]].startUs : durationUs
            var start = range.startUs, end = range.endUs
            if start > 0, !(k > 0 && previousEnd == start), !inside(start) {
                let low = max(previousEnd, lastEnd(atOrBefore: start) ?? previousEnd)
                let high = min(end, firstStart(atOrAfter: start) ?? end)
                if low <= start, start <= high, let point = level.quietest(low, high, near: start), point < end { start = point }
            }
            if end < durationUs, !(k + 1 < order.count && nextStart == end), !inside(end) {
                let low = max(start, lastEnd(atOrBefore: end) ?? start)
                let high = min(nextStart, firstStart(atOrAfter: end) ?? nextStart, durationUs)
                if low <= end, end <= high, let point = level.quietest(low, high, near: end), point > start { end = point }
            }
            ranges[i].startUs = start; ranges[i].endUs = end
        }
        let result = EditDocument(ranges: ranges)
        try result.validate()
        return result
    }

    /// `document` without its short pieces of `assetID` (up to `silentPieceLimitUs`) that hold no
    /// word and no sound above the quiet level: the silence pacing leaves beside a snapped join.
    /// Never drops every piece.
    public static func droppingSilentPieces(_ document: EditDocument, words: [TranscriptWord], assetID: String, durationUs: Int64,
                                            peaks: [Float], quietLevel: Float = quietLevel) throws -> EditDocument {
        try document.validate()
        guard durationUs > 0, !peaks.isEmpty else { return document }
        let spoken = timedWords(words)
        let level = Levels(peaks: peaks, durationUs: durationUs, quietLevel: quietLevel)
        let kept = document.ranges.filter { range in
            guard range.assetId == assetID, range.endUs - range.startUs <= silentPieceLimitUs else { return true }
            if spoken.contains(where: { $0.0 < range.endUs && $0.1 > range.startUs }) { return true }
            return !level.silent(range.startUs, range.endUs)
        }
        guard !kept.isEmpty, kept.count != document.ranges.count else { return document }
        let result = EditDocument(ranges: kept)
        try result.validate()
        return result
    }

    static func timedWords(_ words: [TranscriptWord]) -> [(Int64, Int64)] {
        words.compactMap { word -> (Int64, Int64)? in
            guard !word.isSpacing, let start = word.startUs, let end = word.endUs, end >= start else { return nil }
            return (start, end)
        }
    }

    struct Levels {
        let peaks: [Float]
        let durationUs: Int64
        let quietLevel: Float
        var count: Int64 { Int64(peaks.count) }
        func us(_ bin: Int) -> Int64 { Int64(bin) * durationUs / count }

        /// The middle of the longest quiet run of bins wholly inside `low...high`; where no bin is
        /// under the quiet level, the quietest bin. Ties go to the run nearest `near`.
        func quietest(_ low: Int64, _ high: Int64, near: Int64) -> Int64? {
            let first = Int((low * count + durationUs - 1) / durationUs)
            let last = Int(min(count, high * count / durationUs)) - 1
            guard first >= 0, first <= last else { return nil }
            let floor = peaks[first...last].min()!
            func quiet(_ bin: Int) -> Bool { floor < quietLevel ? peaks[bin] < quietLevel : peaks[bin] <= floor }
            var best: (start: Int, end: Int)?
            var run: Int?
            for bin in first...(last + 1) {
                if bin <= last && quiet(bin) { if run == nil { run = bin }; continue }
                guard let start = run else { continue }
                run = nil
                let end = bin - 1
                guard let current = best else { best = (start, end); continue }
                let length = end - start, bestLength = current.end - current.start
                let middle = (us(start) + us(end + 1)) / 2, bestMiddle = (us(current.start) + us(current.end + 1)) / 2
                if length > bestLength || (length == bestLength && abs(middle - near) < abs(bestMiddle - near)) { best = (start, end) }
            }
            guard let best else { return nil }
            return (us(best.start) + us(best.end + 1)) / 2
        }

        /// Every bin touching `start..<end` is under the quiet level.
        func silent(_ start: Int64, _ end: Int64) -> Bool {
            let first = Int(max(0, start * count / durationUs))
            let last = Int(min(count - 1, max(0, (end * count - 1) / durationUs)))
            guard first <= last else { return true }
            return peaks[first...last].allSatisfy { $0 < quietLevel }
        }
    }
}
