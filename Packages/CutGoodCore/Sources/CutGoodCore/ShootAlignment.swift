import Foundation
import AVFoundation
import Accelerate

// Local forced alignment of a clip's cloud transcript (apps/aligner). The aligner re-times every
// word against the audio and lists speech the transcript lacks. The cloud transcript files stay
// exactly as they came back; the alignment is a sidecar (`analysis/<clipId>.alignment.json`)
// applied when the words are loaded, and `ShootTranscriptRef.alignment` names the revision in use.

/// One clip's alignment: per transcript chunk, the re-timed words and the missed speech.
public struct ShootAlignment: Codable, Equatable, Sendable {
    public static let schema = "cutgood.shoot.alignment.v1"
    /// Flags on words the alignment added: a repeat the transcript skipped, a filler it dropped,
    /// and other speech it lacks, shown as an `[unclear: …]` mark for review.
    public static let repeatFlag = "aligner-repeat", fillerFlag = "aligner-filler", missedFlag = "aligner-missed"

    public struct Word: Codable, Equatable, Sendable {
        public var id: String
        public var startUs: Int64?
        public var endUs: Int64?
        /// "aligned", or "transcript"/"not_audible" when the aligner kept the transcript's times.
        public var basis: String
        public init(id: String, startUs: Int64?, endUs: Int64?, basis: String) {
            self.id = id; self.startUs = startUs; self.endUs = endUs; self.basis = basis
        }
    }
    public struct Missed: Codable, Equatable, Sendable {
        public var startUs: Int64
        public var endUs: Int64
        /// Spelled by sound ("come" may read "cam").
        public var heard: String
        public var confidence: Double
        public var afterWordId: String?
        public var beforeWordId: String?
        public var repeatOf: String?
        public var filler: Bool?
        public init(startUs: Int64, endUs: Int64, heard: String, confidence: Double, afterWordId: String? = nil, beforeWordId: String? = nil,
                    repeatOf: String? = nil, filler: Bool? = nil) {
            self.startUs = startUs; self.endUs = endUs; self.heard = heard; self.confidence = confidence
            self.afterWordId = afterWordId; self.beforeWordId = beforeWordId; self.repeatOf = repeatOf; self.filler = filler
        }
    }
    public struct Chunk: Codable, Equatable, Sendable {
        public var chunkIndex: Int
        /// The transcript this was aligned against; a different transcript ignores it.
        public var transcriptSha256: String
        public var words: [Word]
        public var missedSpeech: [Missed]
        public init(chunkIndex: Int, transcriptSha256: String, words: [Word], missedSpeech: [Missed]) {
            self.chunkIndex = chunkIndex; self.transcriptSha256 = transcriptSha256; self.words = words; self.missedSpeech = missedSpeech
        }
    }

    public var schemaVersion: String
    public var revision: String
    public var model: String
    public var createdAt: Date
    public var chunks: [Chunk]

    public init(revision: String = UUID().uuidString, model: String, createdAt: Date = Date(), chunks: [Chunk]) {
        schemaVersion = Self.schema; self.revision = revision; self.model = model; self.createdAt = createdAt; self.chunks = chunks
    }

    /// The sidecar's file id in `analysis/`.
    public static func fileID(clipId: String) -> String { clipId + ".alignment" }

    /// `transcript` with this alignment applied, when it was made for exactly that transcript and
    /// chunk; otherwise `transcript` unchanged.
    public func applied(to transcript: Transcript, chunkIndex: Int) -> Transcript {
        guard let chunk = chunks.first(where: { $0.chunkIndex == chunkIndex && $0.transcriptSha256 == transcript.transcriptSha256 }) else { return transcript }
        var out = transcript
        out.words = Self.apply(chunk, to: transcript.words)
        return out
    }

    /// Re-times the words the aligner placed, then adds what the transcript missed: a skipped
    /// repeat spelled like the word it repeats, a dropped filler, and anything else as an
    /// `[unclear: …]` audio-event mark. Original word ids, text and order never change, so
    /// edits, pins and overlays that name words still find them.
    public static func apply(_ chunk: Chunk, to words: [TranscriptWord]) -> [TranscriptWord] {
        let placed = Dictionary(chunk.words.filter { $0.basis == "aligned" }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var out = words.map { word -> TranscriptWord in
            guard let at = placed[word.id], let start = at.startUs, let end = at.endUs, end > start, start >= 0 else { return word }
            var moved = word; moved.startUs = start; moved.endUs = end
            return moved
        }
        let byID = Dictionary(out.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let spaced = out.contains { $0.type == "spacing" }
        var taken = Set(out.map(\.id))
        for (k, miss) in chunk.missedSpeech.sorted(by: { $0.startUs < $1.startUs }).enumerated() where miss.endUs > miss.startUs {
            // A word already covering most of the spot means it is accounted for after all.
            let length = miss.endUs - miss.startUs
            if out.contains(where: { w in
                guard !w.isSpacing, let s = w.startUs, let e = w.endUs else { return false }
                return min(e, miss.endUs) - max(s, miss.startUs) > length / 2
            }) { continue }
            let anchor = (miss.repeatOf ?? miss.beforeWordId ?? miss.afterWordId).flatMap { byID[$0] }
            var id = (anchor?.id ?? "aligned") + ":m\(k)"
            while taken.contains(id) { id += "x" }
            taken.insert(id)
            var word = TranscriptWord(id: id, text: "", startUs: miss.startUs, endUs: miss.endUs, sourceIndex: anchor?.sourceIndex ?? 0)
            word.confidence = miss.confidence
            if let repeated = miss.repeatOf.flatMap({ byID[$0] }) {
                word.text = repeated.text.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:…\"”“")); word.type = "word"; word.flags = [repeatFlag]
                word.speaker = repeated.speaker
            } else if miss.filler == true {
                word.text = miss.heard; word.type = "word"; word.flags = [fillerFlag]
            } else {
                word.text = "[unclear: \(miss.heard)]"; word.type = "audio_event"; word.flags = [missedFlag]
            }
            if word.text.isEmpty { continue }
            // Before the first word that starts after it, with a space after it when the transcript has spacing tokens.
            let index = out.firstIndex { !$0.isSpacing && ($0.startUs ?? .max) >= miss.startUs } ?? out.endIndex
            var insert = [word]
            if spaced {
                var space = TranscriptWord(id: id + "s", text: " ", startUs: miss.endUs, endUs: miss.endUs, sourceIndex: word.sourceIndex)
                space.type = "spacing"; insert.append(space); taken.insert(space.id)
            }
            out.insert(contentsOf: insert, at: index)
        }
        return out
    }
}

/// Runs the local aligner on one voiceover recording (a 48 kHz mono WAV in its own package) and
/// keeps the result beside it, so the master is joined from transcripts that hold what the cloud
/// transcript missed: a fluffed word or a false start that was said again correctly.
public enum VoiceoverAligner {
    /// The sidecar in the recording's package. The cloud transcript in the manifest never changes.
    public static let fileName = "alignment.json"

    public static func read(inPackage package: URL) -> ShootAlignment? {
        let url = package.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        guard let alignment = try? decoder.decode(ShootAlignment.self, from: data), alignment.schemaVersion == ShootAlignment.schema else { return nil }
        return alignment
    }

    /// `transcript` as the cut reads it: the alignment applied when it was made for exactly this
    /// transcript, its revision kept in `provenance["alignment"]` so a joined master can tell
    /// whether it was joined from it. Nil when there is no alignment for this transcript.
    public static func applied(_ alignment: ShootAlignment?, to transcript: Transcript) -> Transcript? {
        guard let alignment, alignment.chunks.contains(where: { $0.chunkIndex == 0 && $0.transcriptSha256 == transcript.transcriptSha256 }) else { return nil }
        var out = alignment.applied(to: transcript, chunkIndex: 0)
        out.provenance["alignment"] = .string(alignment.revision)
        return out
    }
}

// MARK: - Missed speech, from the audio's loudness

/// Speech the transcript doesn't hold, found from loudness alone: a fluffed line the transcription
/// left out ("His name was John Dog. Oh, nope.") sits in a gap between words that is as loud as
/// speech, or inside one word stretched over it. Each becomes a `[missed speech]` mark the cut can
/// remove and the transcript can strike. It works with or without the local aligner; where the
/// aligner already put a word, the spot is accounted for.
public enum MissedSpeech {
    /// Part of a master transcript's provenance: a new version marks masters joined before it again.
    public static let version = "cutgood.missed-speech.v2"
    public static let flag = "untranscribed-speech"
    public static let text = "[missed speech]"
    /// Every flag on a word the first transcript didn't have.
    public static let flags: Set<String> = [flag, ShootAlignment.repeatFlag, ShootAlignment.fillerFlag, ShootAlignment.missedFlag]
    public static func isMark(_ word: TranscriptWord) -> Bool { word.flags.contains(where: flags.contains) }

    /// A gap is speech when a run of it this long is louder than `voicedShare` of a typical word's
    /// peak (dips up to `bridgeUs` inside it don't break it) and somewhere reaches `loudShare` of it.
    /// A click is too short; a breath too quiet.
    static let shortestSpeechUs: Int64 = 200_000
    static let bridgeUs: Int64 = 60_000
    static let voicedShare: Float = 0.25
    static let loudShare: Float = 0.5
    /// Sound this close to a word belongs to it: transcript times are loose at the edges.
    static let edgeUs: Int64 = 60_000
    /// A word lasting longer than this and `stretch` times what its letters take at the reader's pace…
    static let ordinaryWordUs: Int64 = 1_000_000
    static let stretch = 2.5
    /// …holds another attempt when a pause this long, under `quietShare` of a typical word's peak,
    /// splits it: the word is the part after the last such pause.
    static let pauseInsideUs: Int64 = 80_000
    static let quietShare: Float = 0.1
    /// Speech this close to a number that is under `numberShortShare` of how long it takes to say
    /// (`SpokenLength`), and that with it lasts no more than `numberLongShare` of that, is the number's
    /// own sound the transcript timed short ("triple sev" before a 60 ms "777s"): the number is
    /// widened over it, so the cut can't clip the number's front or back as a fluff.
    static let numberNearUs: Int64 = 120_000
    static let numberShortShare = 0.75
    static let numberLongShare = 1.6

    /// `words` with a mark wherever speech has no word, and a stretched word re-timed to the reading
    /// after the pause inside it. `peaks` are the audio's levels in even bins over `durationUs`
    /// (`JoinSnapping.levels`). Word ids, text and order never change.
    public static func marking(_ words: [TranscriptWord], peaks: [Float], durationUs: Int64) -> [TranscriptWord] {
        guard durationUs > 0, !peaks.isEmpty, peaks.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return words }
        let level = Level(peaks: peaks, durationUs: durationUs)
        func spoken(_ word: TranscriptWord) -> Bool {
            guard !word.isSpacing, word.type != "audio_event", !isMark(word), let s = word.startUs, let e = word.endUs else { return false }
            return e > s
        }
        let typicalPeaks = words.filter(spoken).map { level.peak($0.startUs!, $0.endUs!) }.sorted()
        guard typicalPeaks.count >= 3 else { return words }
        let typical = typicalPeaks[typicalPeaks.count / 2]
        let voiced = max(JoinSnapping.quietLevel * 4, typical * voicedShare), loud = typical * loudShare
        let quiet = max(JoinSnapping.quietLevel, typical * quietShare)

        var out = words
        var marks: [(startUs: Int64, endUs: Int64)] = []

        // 1. A word stretched over another attempt.
        let letterTimes = words.filter(spoken).compactMap { word -> Double? in
            let letters = letterCount(word.text), length = word.endUs! - word.startUs!
            guard letters >= 2, length < ordinaryWordUs else { return nil }
            return Double(length) / Double(letters)
        }.sorted()
        if !letterTimes.isEmpty {
            let letterUs = letterTimes[letterTimes.count / 2]
            for index in out.indices where spoken(out[index]) {
                let start = out[index].startUs!, end = out[index].endUs!
                // A number is measured by how it is said: "787-10" is five characters but nine syllables.
                let expected = SpokenLength.hasDigit(out[index].text) ? max(150_000, SpokenLength.us(out[index].text))
                    : max(150_000, Int64(Double(max(1, letterCount(out[index].text))) * letterUs))
                guard end - start > max(ordinaryWordUs, Int64(stretch * Double(expected))) else { continue }
                let pauses = level.runs(from: start + edgeUs, to: end - expected / 2, bridgeUs: 0) { $0 < quiet }
                guard let pause = pauses.last(where: { $0.endUs - $0.startUs >= pauseInsideUs }) else { continue }
                out[index].startUs = pause.endUs
                if level.runs(from: start, to: pause.startUs, bridgeUs: bridgeUs, where: { $0 >= voiced })
                    .contains(where: { $0.endUs - $0.startUs >= shortestSpeechUs / 2 }) {
                    marks.append((start, pause.startUs))
                }
            }
        }

        // 2. Speech between words.
        let splitCount = marks.count
        var taken = out.compactMap { word -> (Int64, Int64)? in
            guard !word.isSpacing, let s = word.startUs, let e = word.endUs, e > s else { return nil }
            return (s, e)
        } + marks.map { ($0.startUs, $0.endUs) }
        taken.sort { $0.0 < $1.0 }
        var cursor: Int64 = 0
        for (s, e) in taken + [(durationUs, durationUs)] {
            if s > cursor {
                let low = cursor == 0 ? 0 : cursor + edgeUs, high = s == durationUs ? durationUs : s - edgeUs
                for run in level.runs(from: low, to: high, bridgeUs: bridgeUs, where: { $0 >= voiced })
                where run.endUs - run.startUs >= shortestSpeechUs && level.peak(run.startUs, run.endUs) >= loud {
                    marks.append((max(cursor, run.startUs - 20_000), min(s, run.endUs + 20_000)))
                }
            }
            cursor = max(cursor, e)
        }

        // 2b. Speech against a number timed short is the number's own: widen it instead.
        if marks.count > splitCount {
            var keep = Array(marks.prefix(splitCount))
            for mark in marks[splitCount...] {
                let index = out.indices.first { index in
                    guard spoken(out[index]), SpokenLength.hasDigit(out[index].text) else { return false }
                    let s = out[index].startUs!, e = out[index].endUs!
                    guard (0...numberNearUs).contains(s - mark.endUs) || (0...numberNearUs).contains(mark.startUs - e) else { return false }
                    let need = Double(SpokenLength.us(out[index].text))
                    return Double(e - s) < numberShortShare * need && Double(max(e, mark.endUs) - min(s, mark.startUs)) <= numberLongShare * need
                }
                guard let index else { keep.append(mark); continue }
                out[index].startUs = min(out[index].startUs!, mark.startUs)
                out[index].endUs = max(out[index].endUs!, mark.endUs)
            }
            marks = keep
        }
        guard !marks.isEmpty else { return out }

        // 3. The marks, each before the first word that starts after it.
        let spaced = out.contains { $0.type == "spacing" }
        var ids = Set(out.map(\.id))
        for (k, mark) in marks.sorted(by: { $0.startUs < $1.startUs }).enumerated() {
            let index = out.firstIndex { !$0.isSpacing && ($0.startUs ?? .max) >= mark.startUs } ?? out.endIndex
            let anchor = index < out.endIndex ? out[index] : out.last { !$0.isSpacing }
            var id = (anchor?.id ?? "speech") + ":u\(k)"
            while ids.contains(id) { id += "x" }
            ids.insert(id)
            var word = TranscriptWord(id: id, text: text, startUs: mark.startUs, endUs: mark.endUs, sourceIndex: anchor?.sourceIndex ?? 0, flags: [flag])
            word.type = "audio_event"; word.speaker = anchor?.speaker
            var insert = [word]
            if spaced {
                var space = TranscriptWord(id: id + "s", text: " ", startUs: mark.endUs, endUs: mark.endUs, sourceIndex: word.sourceIndex)
                space.type = "spacing"; insert.append(space); ids.insert(space.id)
            }
            out.insert(contentsOf: insert, at: index)
        }
        return out
    }

    static func letterCount(_ text: String) -> Int { text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count }

    struct Level {
        let peaks: [Float]
        let durationUs: Int64
        var count: Int64 { Int64(peaks.count) }
        func bin(_ us: Int64) -> Int { Int(min(count - 1, max(0, us * count / durationUs))) }
        func us(_ bin: Int) -> Int64 { Int64(bin) * durationUs / count }
        func peak(_ start: Int64, _ end: Int64) -> Float {
            let first = bin(start), last = max(first, bin(max(start, end - 1)))
            return peaks[first...last].max() ?? 0
        }
        /// Runs of whole bins inside `from..<to` where `test` holds; a gap up to `bridgeUs` joins two.
        func runs(from: Int64, to: Int64, bridgeUs: Int64, where test: (Float) -> Bool) -> [(startUs: Int64, endUs: Int64)] {
            guard to > from else { return [] }
            let first = Int((from * count + durationUs - 1) / durationUs), last = Int(min(count, to * count / durationUs)) - 1
            guard first <= last else { return [] }
            var runs: [(startUs: Int64, endUs: Int64)] = []
            var start: Int?
            for b in first...last {
                if test(peaks[b]) { if start == nil { start = b } } else if let s = start {
                    runs.append((us(s), us(b))); start = nil
                }
            }
            if let s = start { runs.append((us(s), us(last + 1))) }
            var joined: [(startUs: Int64, endUs: Int64)] = []
            for run in runs {
                if let previous = joined.last, run.startUs - previous.endUs <= bridgeUs { joined[joined.count - 1].endUs = run.endUs }
                else { joined.append(run) }
            }
            return joined
        }
    }
}
