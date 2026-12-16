import Foundation

// Beats v8 (docs/BEATS_V8.md, agreed with Simon 2026-10-08): "think about this visually … put a bit more visual
// trust into the agents." A new-flow segment's beats are made in passes, each over the runner with its own model
// (`RunnerRole`):
//
//   read      once per segment, before any beat: the video's brief, the segment's note, a line on each segment
//             before it, and the whole checked transcript, read into the cast (`BeatCast`): the people,
//             companies, places, products and numbers that matter, and what each would look like on screen.
//             Kept in `pipeline.json`, so a remake of the same cut and the segments after it reuse it;
//   beats     `BeatBreaker.run(transcript:…, v8:)`: the v7 beat maker told the brief and the cast, still started
//             on the prominent names, each beat given a `role`; a made picture's beat runs 5 to 10 s
//             (`madeLengths`), on the words around it, never over the next beat;
//   director  `direct`, about `batchSize` beats a call: for each, the most representative picture right then
//             (`medium`, `mediumReason`), as an editor choosing an overlay would; a made one (map, chart,
//             animation) is made as one by the pipeline that is there (`directed`);
//   readings  `addReadings`, about `batchSize` beats a call, in parallel, on a light model by default: the
//             subject narrow to wide (Literal → Broader → Context → Idea), names not scenes, checked here too
//             (`validated`: no years, actions or settings the words don't say), then the v7 ladder filled from
//             them for older finders (`filledLadder`).
//
// A pass that can't be asked, or whose answer doesn't read, leaves the beats as the pass before made them, and
// says so in the log: the beats are never lost to a later pass. Only beats made now are v8; sheets made before
// stay as they are.

/// v8: what matters in a segment, read from the whole of it before any beat (`BeatsV8.read`).
public struct BeatCast: Codable, Equatable, Sendable {
    public struct Member: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, CaseIterable, Sendable {
            case person, company, place, product, number, other
            /// Unknown kinds read as other rather than failing the cast.
            public init(from decoder: Decoder) throws {
                self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self).lowercased()) ?? .other
            }
        }
        /// "Qantas", "Alan Joyce", "the A380", "$2.8 billion".
        public var name: String
        public var kind: Kind
        /// Why it matters in this segment, in a few words.
        public var why: String?
        /// What it would look like on screen: "a Qantas A380 in the flying-kangaroo livery", "a chart of the loss".
        public var looks: String
    }
    public var members: [Member]
    /// One line on what the segment covers: what the read of a later segment is told of it.
    public var summary: String?
    /// The cut it was read from (`VoiceoverStore.editHash`) and `BeatSheet.fingerprint` of the brief it was told
    /// (`BeatsV8.briefText`): a remake of the same cut with the same brief and note reuses it.
    public var editHash: String?
    public var brief: String?
    /// `BeatsV8.readVersion`.
    public var prompt: String
    public var made: Date
}

public enum BeatsV8 {
    /// What every pass is told about the video: Simon's brief, the segment's note, a line on each segment before,
    /// and (after the read) the cast. Each part is left out when there is none.
    public struct Brief: Equatable, Sendable {
        public var video: String?
        public var note: String?
        /// "Segment 1, The Kangaroo Route: …" for each earlier segment that has been read.
        public var earlier: String?
        public var cast: BeatCast?
        /// How Simon changed beats before, from Good Junk's beat feedback (`BeatHabits.lines`); nil with none read.
        public var habits: String?
    }

    // MARK: The brief, as every pass reads it

    public static func briefText(_ brief: Brief) -> String {
        var parts: [String] = []
        if let video = clean(brief.video) { parts.append("What this video is about, in Simon’s words:\n\(video)") }
        if let note = clean(brief.note) { parts.append("Simon’s note for this segment’s overlay:\n\(note)") }
        if let earlier = clean(brief.earlier) { parts.append("The segments before this one:\n\(earlier)") }
        if let cast = brief.cast, !cast.members.isEmpty { parts.append("Who and what matters in this segment, and how each looks on screen:\n" + castLines(cast)) }
        if let habits = clean(brief.habits) { parts.append("How Simon changed the AI’s beats on earlier videos (lean his way):\n\(habits)") }
        return parts.joined(separator: "\n\n")
    }

    static func castLines(_ cast: BeatCast) -> String {
        var lines = cast.members.map { member in
            "- \(member.name) (\(member.kind.rawValue))" + (clean(member.why).map { ": \($0)" } ?? "") + ". On screen: \(member.looks)"
        }
        if let summary = clean(cast.summary) { lines.insert("In short: \(summary)", at: 0) }
        return lines.joined(separator: "\n")
    }

    static func clean(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    // MARK: 1. The read

    // MARK: 2. The beat pass's rules

    /// The beat maker's own rules in v8: roles, the made picture's length, subjects not scenes.
    public static func beatRule(_ brief: Brief) -> String {
        PromptBook.text(PromptParts.beatsV8)
    }
    /// What v7's findability rule says of a made beat's length, and what v8 says instead.
    static let v7MadeLength = "; a map or an animation that plays out takes 10 to 20 seconds"
    static let v8MadeLength = "; a map, a chart or an animation takes 5 to 10 seconds, on the words around it"

    /// v7's schema with a beat's `role`.
    public static func beatSchema(wants: [Beat.Want]) -> String {
        BeatBreaker.schema(wants: wants).replacingOccurrences(of: #""note":{"type":"string"}"#,
                                                              with: #""note":{"type":"string"},"role":{"enum":["name","claim","idea","transition"]}"#)
    }

    // MARK: 3. The visual director

    // MARK: 4. Readings

    // MARK: Subjects, not scenes

    // MARK: The made picture's length

    // MARK: Asking in batches
}
