import Foundation
import CryptoKit

/// The Cut stage's editor (docs/CUTTING_ROOM_EDITOR_AGENT.md). It reads the whole shoot and
/// proposes an outline of sections against an optional brief, then cuts each section on its
/// own: talking sections from their original transcripts, montage sections from B-roll.
/// Prompts, schemas and parsers live here; the Mac model runs them through the chosen CLI.
public enum EditorAgent {
    public enum SectionKind: String, Codable, Sendable { case talking, montage }

    /// How much of what's said a talking section keeps. The rule reaches both AI passes (which
    /// passages, then the trims) and the pauses the local tidy-up leaves between sentences.
    public enum CutStyle: String, Codable, CaseIterable, Sendable {
        /// Only what serves the point; short pauses.
        case tight
        /// The point plus the small stories, reactions, people met and shout-outs that belong to it.
        case natural
        /// Everything said on camera, in order: only gaps, mistakes, repeats and bickering go.
        case relaxed
    }
    public enum SectionStatus: String, Codable, Sendable {
        /// In the outline, not cut yet.
        case proposed
        case cutting
        /// Cut, waiting for Keep or Redo.
        case review
        case kept
        case failed
    }

    /// A sponsor read: a talking section read to a script (docs/VIDEO_PROJECT_PHASE5_7.md). Its
    /// takes are camera clips of the shoot; the script cut (`ScriptCut`) runs across them and its
    /// kept words become the section's one scene (`ScriptCut.sponsorReadScene`). The section stays
    /// `kind: .talking`, and this rides in an optional key, so a CutGood that predates sponsor
    /// reads ignores it and reads the section as an ordinary talking one.
    public struct ScriptedCut: Codable, Equatable, Sendable {
        /// `VideoScript.id` of the video whose sponsor read this is.
        public var scriptId: String
        /// The script's text as it was cut to (`sha256` of its UTF-8), so a changed script can offer a re-cut.
        public var scriptSha256: String
        public var adherence: ScriptAIAdherence
        /// The pauses the Cutting Room's cleaning leaves (`ScriptCut.tighteningOptions(pacing:)`).
        public var pacing: VoiceoverPacing
        /// Lines the check against the script flagged for re-shooting (`ScriptCheck.flags`); nil
        /// until the cut was checked.
        public var flags: [ScriptCheck.Flag]?
        /// Flags he said are fine ("It’s Fine"), by `ScriptCheck.Flag.key`: kept through every
        /// check, listed apart and not counted. Nil when none.
        public var fine: [String]?
        public init(scriptId: String, scriptSha256: String, adherence: ScriptAIAdherence = .strict, pacing: VoiceoverPacing = .standard,
                    flags: [ScriptCheck.Flag]? = nil, fine: [String]? = nil) {
            self.scriptId = scriptId; self.scriptSha256 = scriptSha256; self.adherence = adherence; self.pacing = pacing; self.flags = flags
            self.fine = fine
        }
        enum CodingKeys: String, CodingKey { case scriptId, scriptSha256, adherence, pacing, flags, fine }
        /// An adherence or pacing a newer CutGood added reads as the standard one, as the
        /// voiceover's settings do, so one unknown value never loses the whole session.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            scriptId = try c.decode(String.self, forKey: .scriptId)
            scriptSha256 = try c.decode(String.self, forKey: .scriptSha256)
            let adherence: String? = try? c.decodeIfPresent(String.self, forKey: .adherence)
            self.adherence = adherence.flatMap(ScriptAIAdherence.init(rawValue:)) ?? .strict
            let pacing: String? = try? c.decodeIfPresent(String.self, forKey: .pacing)
            self.pacing = pacing.flatMap(VoiceoverPacing.init(rawValue:)) ?? .standard
            flags = try c.decodeIfPresent([ScriptCheck.Flag].self, forKey: .flags)
            fine = try c.decodeIfPresent([String].self, forKey: .fine)
        }
    }

    /// One moment of a montage section, in seconds within its clip.
    public struct MontagePick: Codable, Equatable, Sendable {
        public var clipID: String
        public var start: Double
        public var end: Double
        public var reason: String
    }

    /// A stretch of one clip, in seconds from its start: what the outline gives a section.
    public struct ClipRange: Codable, Equatable, Sendable {
        public var clipID: String
        public var start: Double
        public var end: Double
    }

    public struct Section: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        /// One sentence on what the section is for.
        public var purpose: String
        /// The part of the brief it answers; empty when none.
        public var briefPoint: String
        public var kind: SectionKind
        /// Every clip the section may use, in filming order. A long clip can feed several sections.
        public var clipIDs: [String]
        /// The stretches of those clips the section uses, in playing order; nil (older outlines)
        /// means whole clips.
        public var ranges: [ClipRange]?
        /// This section's cut style; nil uses the session's.
        public var style: CutStyle?
        /// The style it was last cut with, so a changed style can offer a re-cut.
        public var cutStyle: CutStyle?
        public var estimatedSeconds: Int
        /// Your note for the next cut of this section ("keep it short").
        public var note: String
        public var status: SectionStatus
        /// What the editor did and why, newest last.
        public var log: [String]
        /// A talking section's takes, as spans of original words.
        public var scenes: [SceneAnalysis.Scene]?
        public var montage: [MontagePick]?
        /// A talking section's cleaned takes, keyed like `SceneAnalysis.partKey`; a part without
        /// one plays its original words.
        public var cleaned: [String: CutSegmentClip]?
        /// The CLI and model that cut it: `Claude Code · opus`.
        public var cutBy: String?
        public var cutAt: Date?
        public var error: String?
        /// Set when the section is a sponsor read, read to a script; nil for every other section.
        public var scripted: ScriptedCut?
        /// Whole clips you added to the section by hand (Add to This Segment), in the order added.
        /// The editor never cuts them: they are not in `clipIDs`, and each plays as a part of its
        /// own, whole, where it was filmed among the section's parts (`addedPartIndex`). Nil when none.
        public var added: [String]?
        /// The video's Gems segment: whole clips set aside to place in Final Cut, always the last
        /// segment of the video. Nil for every other section.
        public var gems: Bool?

        public init(id: String = UUID().uuidString, title: String, purpose: String = "", briefPoint: String = "",
                    kind: SectionKind, clipIDs: [String], estimatedSeconds: Int = 0) {
            self.id = id; self.title = title; self.purpose = purpose; self.briefPoint = briefPoint; self.kind = kind
            self.clipIDs = clipIDs; self.estimatedSeconds = estimatedSeconds
            note = ""; status = .proposed; log = []
        }
        /// `03 Food review`: numbered so Final Cut's browser sorts in outline order.
        public func label(_ index: Int) -> String { Self.label(number: index + 1, title: title) }
        /// `03 Food review`, for a section numbered `number` from 1 by something other than its
        /// place in the outline (its place on a video's board, say).
        public static func label(number: Int, title: String) -> String { String(format: "%02d ", number) + title }
        public var isCut: Bool { status == .review || status == .kept }
    }

    /// Saved in the shoot's analysis store: the brief, the outline and every section's cut.
    public struct Session: Codable, Equatable, Sendable {
        public static let fileID = "editor-session"
        public static let schemaVersion = "cutgood.editor.v1"
        public var schemaVersion: String
        public var brief: String
        public var sections: [Section]
        public var outlinedAt: Date?
        public var outlinedBy: String?
        /// Build every section in a row instead of pausing after each one.
        public var buildAll: Bool
        /// The cut the sections are assembled into.
        public var cutId: String?
        /// The assembled cut as it was saved; a different fingerprint means it was changed by hand.
        public var cutFingerprint: String?
        /// Each section's `cutAt` when its takes were last put into the cut. A section cut again
        /// since is replaced there; every other section keeps what you did to it (trims, choices).
        public var assembledAt: [String: Date]?
        /// The cut style sections use unless they set their own; nil (older sessions) is `CutStyle.standard`.
        public var defaultStyle: CutStyle?
        public init() {
            schemaVersion = Self.schemaVersion; brief = ""; sections = []; buildAll = false
        }
    }

    // MARK: - Outline

    // MARK: - A talking section

    // MARK: - A montage section

    // MARK: - Assembly

    /// The take group of part `part` of a section: `section-<id>:<part>`. A section's parts play
    /// one after another; only retakes of the same lines share a part (and so are takes).
    public static func partGroup(section id: String, part: String) -> String { "section-\(id):\(part)" }
    /// The section a take group belongs to, for groups from `partGroup` (and older `section-<id>` ones).
    public static func sectionID(ofGroup group: String?) -> String? {
        guard let group, group.hasPrefix("section-") else { return nil }
        let rest = group.dropFirst("section-".count)
        return String(rest.split(separator: ":", maxSplits: 1).first ?? rest)
    }

    // MARK: Clips added by hand
}
