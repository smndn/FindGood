import Foundation

// A shoot clip's transcript on clip time (CUTTING_ROOM_PLAN.md §4.2, §4.3). The WAV the
// server transcribed starts at the clip's zero, so a single transcript maps 1:1; a clip
// over the upload limit is transcribed in chunks, each shifted by its offset here and
// never on the server.

public enum ShootTranscript {
    /// A word from chunk k+1 this close to the end of chunk k's last word, with the same
    /// text, is the same word heard twice across the join.
    public static let joinToleranceUs: Int64 = 200_000
    public static let unusableTimingFlag = "unusable-timing"

    /// Projects transcripts onto clip time. Chunks are taken in offset order; with more
    /// than one, word ids are prefixed `c<k>-` so they stay unique across chunks. Timings
    /// that start at or past the clip's end, or are missing a bound, are dropped and the
    /// word flagged `unusable-timing` (it stays readable but cannot be cut), as
    /// `VideoCloudState.words` does; ends past the clip are clamped.
    public static func words(chunks: [(offsetUs: Int64, transcript: Transcript)], clipDurationUs: Int64) -> [TranscriptWord] {
        words(chunks: chunks.map { (offsetUs: $0.offsetUs, words: $0.transcript.words) }, clipDurationUs: clipDurationUs)
    }

    public static func words(chunks: [(offsetUs: Int64, words: [TranscriptWord])], clipDurationUs: Int64) -> [TranscriptWord] {
        let ordered = chunks.enumerated().sorted { $0.element.offsetUs == $1.element.offsetUs ? $0.offset < $1.offset : $0.element.offsetUs < $1.element.offsetUs }
        let prefixed = ordered.count > 1
        var result: [TranscriptWord] = []
        var previousLast: (endUs: Int64, text: String)?
        for (k, chunk) in ordered.map(\.element).enumerated() {
            var shifted = chunk.words.map { word -> TranscriptWord in
                var copy = word
                if prefixed { copy.id = "c\(k)-\(word.id)" }
                copy.startUs = word.startUs.map { $0 + chunk.offsetUs }; copy.endUs = word.endUs.map { $0 + chunk.offsetUs }
                return copy
            }
            if let previous = previousLast {
                shifted.removeAll { word in
                    guard !word.isSpacing, let start = word.startUs else { return false }
                    return abs(start - previous.endUs) <= joinToleranceUs && normalized(word.text) == previous.text
                }
            }
            if let last = shifted.last(where: { !$0.isSpacing && $0.endUs != nil }), let end = last.endUs {
                previousLast = (end, normalized(last.text))
            }
            result += shifted
        }
        return result.map { word in
            var mapped = word
            guard let start = word.startUs, let end = word.endUs, start >= 0, end > start, start < clipDurationUs else {
                mapped.startUs = nil; mapped.endUs = nil
                if !mapped.flags.contains(unusableTimingFlag) { mapped.flags.append(unusableTimingFlag) }
                return mapped
            }
            mapped.endUs = min(end, clipDurationUs)
            return mapped
        }
    }

    /// Sentences for the handoff's markers: each run of words up to sentence-ending
    /// punctuation (the rule `WordNavigation.sentence` uses in Script), starting at its
    /// first timed word. Spacing tokens are skipped; a sentence with no timed word is dropped.
    public static func sentences(in words: [TranscriptWord]) -> [(startUs: Int64, text: String)] {
        var result: [(startUs: Int64, text: String)] = []
        var start: Int64?; var texts: [String] = []
        func close() {
            if let start, !texts.isEmpty { result.append((start, texts.joined(separator: " "))) }
            start = nil; texts = []
        }
        for word in words where !word.isSpacing {
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if start == nil, word.interval != nil { start = word.startUs }
            if !text.isEmpty { texts.append(text) }
            if endsSentence(text) { close() }
        }
        close()
        return result
    }

    static func endsSentence(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'”’)]» ").union(.whitespacesAndNewlines))
        guard let last = trimmed.last else { return false }
        return ".?!…".contains(last)
    }

    private static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
