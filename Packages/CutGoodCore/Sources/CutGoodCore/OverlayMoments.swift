import Foundation

// Sound effects on overlay moments (docs/ANIMATION_TIMING_AND_SOUND.md, "Overlay moments"). A few beats of a voiceover are
// moments: "and then came the A380", and the A380 clip appears with a whoosh. The beat maker proposes
// them (`Beat.moment`: a kind and the word it lands on), sparingly; the editor switches each on or off
// in the Overlay tab, picks between the sounds found for it, listens, and sets its level.
//
// The sounds come from the owner's Epidemic Sound library through the animation worker on this Mac
// (`animate sounds find`, apps/animate/src/sounds.ts: the same client and key as the animation agent's
// `find_sounds`; the key never leaves the worker), or, on a Mac with no worker, through Good Junk's
// queue to the Mac mini (`QueuedMomentSoundFinder`, a sounds job). Two are kept per moment, in the video package:
//
//   overlay/<segmentId>/sounds/<library id>.wav     the files
//   overlay/<segmentId>/overlay.json  "moments"      what was found and chosen (`MomentChoice`), by beat
//
// Placed by words, like the overlay: the moment's word is looked for in the beat's stretch of the
// current cut, so the sound follows the cut (`OverlayMoments.placed`). The Overlay tab's picture
// plays it (`OverlayPlan.sounds`) and the Final Cut send connects it as its own audio clip on the
// `effects` role at its level (`HandoffOverlayPick`'s `.sound`), collected into `CutGood Media/Sound Effects/`.

/// A beat's moment: the kind of sound and the word it lands on.
public struct BeatMoment: Codable, Equatable, Hashable, Sendable {
    public var kind: AnimationTimings.SoundKind
    /// The word (or two) the sound lands on, from the beat's words: "A380".
    public var word: String
    /// What to search the library for; nil: the kind's own search (`OverlayMoments.search`).
    public var search: String?

    public init(kind: AnimationTimings.SoundKind, word: String, search: String? = nil) { self.kind = kind; self.word = word; self.search = search }

    enum CodingKeys: String, CodingKey { case kind, word, search }
    /// Lenient: a kind a newer CutGood (or the AI) names reads as its nearest, else `other`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = Self.kind(named: (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? "") ?? .other
        word = ((try? c.decodeIfPresent(String.self, forKey: .word)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let own: String? = (try? c.decodeIfPresent(String.self, forKey: .search)) ?? nil
        let trimmed = own?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        search = trimmed.isEmpty ? nil : trimmed
    }

    /// The kinds the beat maker may propose, and the Overlay tab offers.
    public static let proposedKinds: [AnimationTimings.SoundKind] = [.whoosh, .hit, .pop, .riser, .stamp]

    /// A kind by name, with the names the AI reaches for: `impact` and `boom` are a hit, `sweep` a whoosh.
    public static func kind(named name: String) -> AnimationTimings.SoundKind? {
        let name = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let kind = AnimationTimings.SoundKind(rawValue: name) { return kind }
        switch name {
        case "impact", "boom", "thud", "slam", "reveal", "sting": return .hit
        case "sweep", "swish", "woosh", "whooshes": return .whoosh
        case "build", "rise", "buildup", "build-up": return .riser
        case "ding", "blip", "bubble": return .pop
        default: return nil
        }
    }

    /// The moment in a beat maker's reply (`{"kind", "word", "search"}`), or nil when there is none or
    /// it names no word. A word not in the beat's words is kept: the sound then lands where the beat starts.
    static func reading(_ value: Any?, words: String) -> BeatMoment? {
        guard let item = value as? [String: Any] else { return nil }
        let word = (item["word"] as? String ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !word.isEmpty, word.count <= 60 else { return nil }
        let search = (item["search"] as? String)?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return BeatMoment(kind: kind(named: item["kind"] as? String ?? "") ?? .whoosh, word: word,
                          search: search.flatMap { $0.isEmpty ? nil : String($0.prefix(80)) })
    }

    /// Sparingly, whatever the reply did: no moment on a beat with nothing to show (skipped), none on
    /// two beats in a row, and at most one in six beats (at least one), the first ones kept.
    static func fewest(_ beats: [Beat]) -> [Beat] {
        var beats = beats
        let limit = max(1, beats.count / 6)
        var kept = 0, previous = false
        for index in beats.indices {
            guard beats[index].moment != nil else { previous = false; continue }
            if beats[index].skip || previous || kept >= limit {
                beats[index].moment = nil
                previous = false
                continue
            }
            kept += 1
            previous = true
        }
        return beats
    }
}

extension OverlayState {
    /// A moment's sounds and what the editor chose, by beat id in `moments`.
    public struct MomentChoice: Codable, Equatable, Sendable {
        /// Left out: switched off in the Overlay tab.
        public var off: Bool
        /// The library id of the sound chosen; nil: the first.
        public var sound: String?
        /// dB; nil: the kind's (`SoundKind.defaultLevel`: whoosh −12, pop −18).
        public var level: Double?
        /// What the library found, best first: `file` relative to the video package.
        public var sounds: [AnimationTimings.SoundPick]
        /// The search they were found with: another search (the kind changed) finds them again.
        public var search: String?
        /// Why none were found, in words.
        public var problem: String?

        public init(off: Bool = false, sound: String? = nil, level: Double? = nil, sounds: [AnimationTimings.SoundPick] = [], search: String? = nil,
                    problem: String? = nil) {
            self.off = off; self.sound = sound; self.level = level; self.sounds = sounds; self.search = search; self.problem = problem
        }
        enum CodingKeys: String, CodingKey { case off, sound, level, sounds, search, problem }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            off = try c.decodeIfPresent(Bool.self, forKey: .off) ?? false
            sound = try c.decodeIfPresent(String.self, forKey: .sound); level = try c.decodeIfPresent(Double.self, forKey: .level)
            sounds = try c.decodeIfPresent([AnimationTimings.SoundPick].self, forKey: .sounds) ?? []
            search = try c.decodeIfPresent(String.self, forKey: .search); problem = try c.decodeIfPresent(String.self, forKey: .problem)
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            if off { try c.encode(off, forKey: .off) }
            try c.encodeIfPresent(sound, forKey: .sound); try c.encodeIfPresent(level, forKey: .level)
            try c.encode(sounds, forKey: .sounds)
            try c.encodeIfPresent(search, forKey: .search); try c.encodeIfPresent(problem, forKey: .problem)
        }

        /// The sound that plays: the one chosen, else the first found.
        public var chosen: AnimationTimings.SoundPick? { sound.flatMap { id in sounds.first { $0.id == id } } ?? sounds.first }
    }
}

public enum OverlayMoments {
    /// A riser or swell builds up to the word, so it ends there; the rest start on it.
    public static func endsOnWord(_ kind: AnimationTimings.SoundKind) -> Bool { kind == .riser || kind == .swell }

    /// A moment's level in dB: the editor's, else its kind's starting level.
    public static func level(_ moment: BeatMoment, _ choice: OverlayState.MomentChoice?) -> Double { choice?.level ?? moment.kind.defaultLevel }

    /// The package path a moment's sound is kept at: `overlay/<segmentId>/sounds/<file>`.
    public static func relativePath(file name: String, segmentId: String) -> String {
        OverlayStore.relativeFolder(segmentId: segmentId) + "/" + OverlayStore.soundsName + "/" + name
    }

    /// Where the moment's word starts in the cut: the first run of the cut's words inside the beat's
    /// stretch that spells it (case, accents, punctuation and spaces ignored, so "A380" is found as
    /// "A-380" or "A 380"); the beat's start when the word is not there.
    public static func wordStartUs(_ moment: BeatMoment, timing: BeatTiming, words: [EditedWord]) -> Int64 {
        let wanted = Reconcile.tokens(moment.word).joined()
        guard !wanted.isEmpty else { return timing.startUs }
        let inside = words.filter { $0.endUs > timing.startUs && $0.startUs < timing.endUs }.sorted { $0.startUs < $1.startUs }
        let spelled = inside.map { Reconcile.normalise($0.text) }
        for start in spelled.indices {
            var joined = ""
            for index in start..<min(start + 4, spelled.count) {
                joined += spelled[index]
                if joined == wanted { return max(timing.startUs, inside[start].startUs) }
                if !wanted.hasPrefix(joined) { break }
            }
        }
        // A word said with a suffix ("A380s", "Qantas'") still counts.
        if let at = spelled.firstIndex(where: { $0.count > wanted.count && $0.hasPrefix(wanted) }) { return max(timing.startUs, inside[at].startUs) }
        return timing.startUs
    }

    /// One moment's sound as it plays.
    public struct Placed: Equatable, Sendable, Identifiable {
        public var beatId: String
        public var kind: AnimationTimings.SoundKind
        public var word: String
        /// Where the word starts on the cut.
        public var wordUs: Int64
        /// Where the sound starts on the cut: on the word, or ending on it for a riser.
        public var startUs: Int64
        public var level: Double
        public var sound: AnimationTimings.SoundPick
        /// Its file in the video package; nil when it has none.
        public var file: URL?
        public var id: String { beatId }
        /// The clip's name: `Whoosh · A380`.
        public var name: String { "\(kind.rawValue.capitalized) · \(word.isEmpty ? sound.title : word)" }
    }

    /// The moments that play over `beats` (placed on the cut, `OverlayPlayback.placedBeats`): switched
    /// on, the beat on the cut and not skipped, with a sound found whose file is in `package`, in
    /// order on the cut. `durationUs` leaves out a sound that would start after the cut's end.
    public static func placed(state: OverlayState, beats: [Beat], words: [EditedWord], package: URL?, durationUs: Int64? = nil,
                              exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> [Placed] {
        guard let package else { return [] }
        var placed: [Placed] = []
        for beat in beats {
            guard let moment = beat.moment, !beat.skip, beat.dropped != true, let timing = beat.timing, timing.endUs > timing.startUs else { continue }
            let choice = state.moments[beat.id]
            guard choice?.off != true, let sound = choice?.chosen, let rel = sound.file else { continue }
            let file = package.appendingPathComponent(rel)
            guard exists(file) else { continue }
            let wordUs = wordStartUs(moment, timing: timing, words: words)
            var startUs = wordUs
            if endsOnWord(moment.kind), let seconds = sound.seconds, seconds > 0 { startUs = max(0, wordUs - Int64((seconds * 1_000_000).rounded())) }
            if let durationUs, startUs >= durationUs { continue }
            placed.append(Placed(beatId: beat.id, kind: moment.kind, word: moment.word, wordUs: wordUs, startUs: startUs, level: level(moment, choice),
                                 sound: sound, file: file))
        }
        return placed.sorted { ($0.startUs, $0.beatId) < ($1.startUs, $1.beatId) }
    }
}

// MARK: - Finding the sounds
