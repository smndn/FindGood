import Foundation
import CutGoodCore

// Quotes from transcripts (Simon, 2026-10-17: "if we've got interviews and stuff, we can get the transcriptions… we can
// figure out quotes"). A clip found for a beat about someone speaking (a person, an interview, something said, told or
// announced) is transcribed on this Mac as it comes in (Apple's on-device transcriber, about 100× real time), and the
// found check is shown the transcript's lines nearest each beat with their times, so the stretch it picks is where they
// say it. The finder's own "the moment is about 3:12 in" for a long video goes to the check the same way.
public enum Quotes {
    /// Lines shown to the check for a beat.
    static let linesPerBeat = 3
    /// Seconds of transcript each line covers (neighbouring segments joined), and the most characters shown of it.
    static let window = 12.0
    static let lineLength = 240

    static let speaking = try! NSRegularExpression(pattern: #"(?i)\b(said|says|saying|told|tells|announc\w*|promis\w*|declar\w*|claim\w*|warn\w*|admit\w*|boast\w*|insist\w*|explain\w*|interview\w*|speech|quote[ds]?)\b|[“"]"#)

    /// A beat about someone speaking: its subject is a person, it names people, its research's pictures include an
    /// interview or a talk, or its words say someone said something.
    public static func wantsVoice(_ beat: Beat) -> Bool {
        if beat.subject?.kind == .person || !beat.people.isEmpty { return true }
        if (beat.research?.pictures ?? []).contains(where: { ["interview", "talk"].contains($0.kind.lowercased()) }) { return true }
        let words = beat.words as NSString
        return speaking.firstMatch(in: beat.words, range: NSRange(location: 0, length: words.length)) != nil
    }

    /// A clip found for any such beat is transcribed as it comes in.
    public static func wantsVoice(_ candidate: Candidate, sheet: BeatSheet?) -> Bool {
        candidate.media == .video && candidate.beats.contains { id in sheet?.beat(id).map(wantsVoice) ?? false }
    }

    /// The transcript's lines nearest a beat, best first: windows of about `window` seconds scored by the beat's words
    /// they share (its narration, subject, people, research story). Nil with no transcript or nothing in common.
    static func lines(_ transcript: ClipTranscript?, for beat: Beat, sheet: BeatSheet?) -> [(start: Double, text: String)]? {
        guard let segments = transcript?.segments, !segments.isEmpty else { return nil }
        var said = [beat.words, beat.see, beat.subject?.name ?? "", beat.research?.story ?? ""] + beat.match
        said += beat.people.compactMap { sheet?.person($0) }.flatMap { [$0.name] + $0.aliases }
        let wanted = keywords(said.joined(separator: " "))
        guard !wanted.isEmpty else { return nil }
        var windows: [(start: Double, text: String, score: Int)] = []
        for (index, segment) in segments.enumerated() {
            var text = segment.text
            var next = index + 1
            while next < segments.count, segments[next].start - segment.start < window {
                text += " " + segments[next].text
                next += 1
            }
            let score = keywords(text).intersection(wanted).count
            if score > 0 { windows.append((segment.start, text, score)) }
        }
        var chosen: [(start: Double, text: String)] = []
        for best in windows.sorted(by: { ($0.score, -$0.start) > ($1.score, -$1.start) }) where chosen.count < linesPerBeat {
            // Not two lines from the same stretch.
            guard !chosen.contains(where: { abs($0.start - best.start) < window }) else { continue }
            chosen.append((best.start, String(best.text.trimmingCharacters(in: .whitespaces).prefix(lineLength))))
        }
        return chosen.isEmpty ? nil : chosen.sorted { $0.start < $1.start }
    }

    /// What the check is told for the beats it judges: the finder's moment, and for a beat about someone speaking, the
    /// transcript's nearest lines with their times. Nil when there is nothing to say.
    static func checkText(record: ClipRecord, beats: [Beat], sheet: BeatSheet?, hint: Double?) -> String? {
        var out: [String] = []
        if let hint, hint > 0 { out.append("The finder says the moment is about \(ContactSheetMaker.timecode(hint)) (\(Int(hint)) s) in.") }
        for beat in beats where wantsVoice(beat) {
            guard let found = lines(record.transcript, for: beat, sheet: sheet) else { continue }
            out.append("Said in it nearest \(beat.id) (automatic transcript; seconds from the start):")
            out += found.map { "  [\(Int($0.start)) s] \($0.text)" }
        }
        guard !out.isEmpty else { return nil }
        return out.joined(separator: "\n") + "\nFor a beat about what someone said, the stretch is where they say it: start it at that line."
    }

    /// The words that carry meaning: four letters or more, not the commonest, lowercased; names kept.
    static func keywords(_ text: String) -> Set<String> {
        let words = text.lowercased().components(separatedBy: CharacterSet.letters.union(.decimalDigits).inverted)
        return Set(words.filter { $0.count >= 4 && !common.contains($0) })
    }

    static let common: Set<String> = ["that", "this", "with", "from", "they", "them", "their", "there", "then", "than", "have", "were", "would",
                                      "could", "should", "what", "when", "which", "will", "your", "about", "into", "just", "like", "over",
                                      "also", "been", "more", "most", "some", "only", "very", "much", "even", "after", "before", "while",
                                      "said", "says", "told", "know", "think", "going", "really", "actually", "because", "people", "year", "years"]
}
