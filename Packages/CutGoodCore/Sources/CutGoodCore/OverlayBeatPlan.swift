import Foundation

// Beat review v2 (docs/OVERLAY_PIPELINE.md, "Beat review"): the locked transcript with each beat a
// highlighted stretch of words; per beat, which kinds to find or make, notes, and word fixes.

/// What a beat can get. Several can be ticked: the run makes options of each and the best goes on
/// the timeline; the rest are its alternatives.
public enum BeatKind: String, Codable, CaseIterable, Sendable {
    /// Found footage: Simon's own B-roll first, then FindGood's finds (a backup photo or two come with it).
    case footage
    /// A found photo, asked for as such (Simon, 2026-10-16: for the hardest or most interesting beats). Hunted
    /// like footage, stills only on its own; the judge is told he wants one.
    case photo
    /// A motion-graphics animation (timelines included).
    case animation
    case map
    case chart
}

/// One turn of Simon's talk with the AI about a beat ("How it'll find it", beat review 2026-10-16): what he
/// said, or what it understood and will look for.
public struct BeatTalk: Codable, Equatable, Sendable {
    public enum Who: String, Codable, Sendable { case simon, ai }
    public var who: Who
    public var text: String
}

/// Simon's plan for one beat. `kinds` empty = the AI's default (the beat's want), judged the cheap
/// way; kinds Simon ticked are all made, then judged.
public struct BeatPlan: Codable, Equatable, Sendable {
    public var kinds: [BeatKind]
    public var skip: Bool
    /// "Routes spreading out from Singapore, highlight Australia" (beat review's "What you want to see"): goes into
    /// the searches and the animation, map or chart brief.
    public var notes: String?
    /// "How it'll find it": Simon's words and the AI's answers, in turn, from his notes on (asked with Return). The AI
    /// rewrote the beat (what it shows, its readings and searches) from the whole of it. Nil: never asked.
    public var talk: [BeatTalk]?
    /// Simon said the AI's last answer is right ("That's right").
    public var agreed: Bool?
    /// How hard to look, as Simon set it ("How hard to look": Quick, Normal, Dig). Nil: the AI's guess (`Beat.effort`).
    public var effort: Beat.Effort?

    public init(kinds: [BeatKind] = [], skip: Bool = false, notes: String? = nil, talk: [BeatTalk]? = nil, agreed: Bool? = nil,
                effort: Beat.Effort? = nil) {
        self.kinds = kinds; self.skip = skip; self.notes = notes; self.talk = talk; self.agreed = agreed; self.effort = effort
    }
}

/// A transcript word spelled differently from how it was heard: the audio stays, the fixed text is
/// what beats, searches, animations and the Final Cut captions use.
public struct WordFix: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable {
        /// Matched to the script automatically (a sure thing).
        case script
        /// Typed by Simon.
        case user
    }
    public var wordId: String
    /// As transcribed.
    public var heard: String
    /// As it should be spelled (may be several words, or empty to drop it from the text).
    public var text: String
    public var source: Source
    public init(wordId: String, heard: String, text: String, source: Source) {
        self.wordId = wordId; self.heard = heard; self.text = text; self.source = source
    }
}

// MARK: - Search Again (the timeline's panel)
