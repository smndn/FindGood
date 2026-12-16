import Foundation
import CryptoKit

// Beat sheets: shared by CutGood (which makes and keeps them per segment, and hunts from them) and
// FindGood (which hunts them, from its own pasted scripts or from CutGood's jobs). The JSON is the
// `goodjunk.beats.v1` contract (GoodJunk repo, docs/contracts/goodjunk.beats.v1.md).

/// What a script asks the viewer to see, one beat at a time: the pre-step before any hunting,
/// so the finder looks for the right things and every passage is covered. Made from the
/// script by the AI, then read and corrected by the creator.
public struct BeatSheet: Codable, Equatable, Sendable {
    public var beats: [Beat]
    /// The people the script names or refers to, found once so every beat searches them the same way.
    public var people: [Person]
    /// Languages worth searching in besides English: the airline's home, the places, the people.
    public var languages: [String]
    /// `BeatSheet.fingerprint` of the script it was made from, to tell when the script has moved on.
    public var script: String
    public var made: Date
    public var model: String?
    /// The Good Junk segment version this sheet was made from, when it came from a production.
    public var source: BeatSource?
    /// `goodjunk.beats.v1` when the sheet crosses between apps; nil inside FindGood's own files.
    public var contract: String?
    /// What the video is about, for a finder: the video (production) title and the segment's ("Qantas · The
    /// Kangaroo Route"). Set on a hunt's sheet (`BeatContext.attach`); not written when nil. Good Junk
    /// keeps only its own sheet fields, so FindGood fills it from the hunt's production and segment too.
    public var topic: String? = nil
    /// The shape of the video the hunt is for (its type's frame, `PictureShape`): a landscape video's hunt turns
    /// vertical videos away. Set on a hunt's sheet (`BeatContext.attach`); not written when nil. Good Junk keeps
    /// only its own sheet fields, so it also rides in each beat's `meta` (`ContractBeat`). A hunt without it
    /// (an older CutGood's) is for a landscape video.
    public var picture: PictureShape? = nil

    public static let contractName = "goodjunk.beats.v1"

    public init(beats: [Beat], people: [Person] = [], languages: [String] = [], script: String, made: Date = Date(), model: String? = nil,
                source: BeatSource? = nil, contract: String? = nil) {
        self.beats = beats; self.people = people; self.languages = languages; self.script = script; self.made = made; self.model = model
        self.source = source; self.contract = contract
    }

    private enum CodingKeys: String, CodingKey { case contract, beats, people, languages, script, made, model, source, topic, picture }

    /// `made` reads as the decoder's dates, an ISO 8601 string or seconds since 2001, whichever it is,
    /// so a sheet from any app's file or from the wire reads the same.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        contract = try c.decodeIfPresent(String.self, forKey: .contract)
        beats = try c.decode([Beat].self, forKey: .beats)
        people = try c.decodeIfPresent([Person].self, forKey: .people) ?? []
        languages = try c.decodeIfPresent([String].self, forKey: .languages) ?? []
        script = try c.decodeIfPresent(String.self, forKey: .script) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model)
        source = try c.decodeIfPresent(BeatSource.self, forKey: .source)
        topic = try c.decodeIfPresent(String.self, forKey: .topic)
        picture = (try? c.decodeIfPresent(PictureShape.self, forKey: .picture)) ?? nil
        if let date = try? c.decode(Date.self, forKey: .made) { made = date }
        else if let text = try? c.decode(String.self, forKey: .made), let date = Self.iso(text) { made = date }
        else if let seconds = try? c.decode(Double.self, forKey: .made) { made = Date(timeIntervalSinceReferenceDate: seconds) }
        else { made = Date(timeIntervalSinceReferenceDate: 0) }
        // v8 fields a Good Junk that keeps only its own beat fields carried in each beat's `meta` (`ContractBeat`).
        if let carried = try? c.decode([ContractBeat.Carried].self, forKey: .beats), carried.count == beats.count {
            for (index, meta) in carried.enumerated() { meta.meta?.fill(&beats[index]) }
            if picture == nil { picture = carried.lazy.compactMap { $0.meta?.picture }.first }
        }
    }

    /// A beat as the contract sends it: the beat, and its v8 fields again in `meta` (docs/BEATS_V8.md),
    /// the one beat field Good Junk passes through as it is (`metaOf`, at most 4096 characters), so
    /// FindGood gets the readings from any Good Junk. Read back by `init(from:)` where the top-level
    /// fields are missing; written only for a beat that has any of them.
    struct ContractBeat: Encodable {
        let beat: Beat
        /// The sheet's `picture`, carried in every beat's meta.
        var picture: PictureShape? = nil

        struct Meta: Codable {
            var readings: [Beat.Reading]?
            var role: Beat.Role?
            var medium: Beat.Medium?
            var picture: PictureShape?
            /// A link job's link (docs/OWN_MEDIA.md, link contract v1): `meta.link`.
            var link: Beat.Link?
            /// What a shot must be (`Beat.ask`), for FindGood's shot index.
            var ask: ShotAsk?
            /// The research before the hunt (`BeatResearch`), trimmed to what fits beside the rest.
            var research: Beat.Research?
            /// How hard to look (`Beat.effort`), when not normal.
            var effort: Beat.Effort?

            /// Good Junk keeps a meta of at most 4096 characters and drops a bigger one whole: kept under this.
            static let budget = 3_900

            init?(_ beat: Beat, picture: PictureShape? = nil) {
                // Capped well inside Good Junk's 4096: four readings of a short subject and three searches.
                readings = beat.readings.map { list in
                    list.prefix(4).map { Beat.Reading(kind: $0.kind, subject: String($0.subject.prefix(200)),
                                                      queries: $0.queries.prefix(3).map { String($0.prefix(200)) }) }
                }
                role = beat.role; medium = beat.medium; self.picture = picture; link = beat.link; ask = beat.ask
                effort = beat.effort == .normal ? nil : beat.effort
                if readings == nil, role == nil, medium == nil, picture == nil, link == nil, ask == nil, effort == nil, beat.research == nil { return nil }
                // The research takes what is left of the budget, trimmed to fit, else stays home.
                if let research = beat.research {
                    let rest = (try? JSONEncoder().encode(self).count) ?? Self.budget
                    self.research = BeatResearch.fitted(research, budget: Self.budget - rest - 12)
                }
                if readings == nil, role == nil, medium == nil, picture == nil, link == nil, ask == nil, effort == nil, self.research == nil { return nil }
            }

            private enum CodingKeys: String, CodingKey { case readings, role, medium, picture, link, ask, research, effort }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                readings = try c.decodeIfPresent([Beat.Reading].self, forKey: .readings)
                role = try c.decodeIfPresent(Beat.Role.self, forKey: .role)
                medium = try c.decodeIfPresent(Beat.Medium.self, forKey: .medium)
                // An unknown shape is no shape, never an unreadable meta.
                picture = (try? c.decodeIfPresent(PictureShape.self, forKey: .picture)) ?? nil
                link = (try? c.decodeIfPresent(Beat.Link.self, forKey: .link)) ?? nil
                ask = (try? c.decodeIfPresent(ShotAsk.self, forKey: .ask)) ?? nil
                research = (try? c.decodeIfPresent(Beat.Research.self, forKey: .research)) ?? nil
                effort = (try? c.decodeIfPresent(Beat.Effort.self, forKey: .effort)) ?? nil
            }

            func fill(_ beat: inout Beat) {
                if beat.link == nil { beat.link = link }
                if beat.readings == nil { beat.readings = readings }
                if beat.role == nil { beat.role = role }
                if beat.medium == nil { beat.medium = medium }
                if beat.ask == nil { beat.ask = ask }
                if beat.research == nil { beat.research = research }
                if beat.effort == nil { beat.effort = effort }
            }
        }

        /// Only the meta of a beat on the wire, read leniently: anything unreadable is no meta.
        struct Carried: Decodable {
            var meta: Meta?
            private enum CodingKeys: String, CodingKey { case meta }
            init(from decoder: Decoder) throws {
                meta = try? decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Meta.self, forKey: .meta)
            }
        }

        private enum CodingKeys: String, CodingKey { case meta }
        func encode(to encoder: Encoder) throws {
            try beat.encode(to: encoder)
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeIfPresent(Meta(beat, picture: picture), forKey: .meta)
        }
    }

    /// The sheet with each beat as `ContractBeat`: the sheet's own fields, then `beats` written again over them.
    private struct ContractSheet: Encodable {
        let sheet: BeatSheet
        func encode(to encoder: Encoder) throws {
            try sheet.encode(to: encoder)
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(sheet.beats.map { ContractBeat(beat: $0, picture: sheet.picture) }, forKey: .beats)
        }
    }

    static func iso(_ text: String) -> Date? {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    /// The sheet as the `goodjunk.beats.v1` contract: `contract` set, dates in ISO 8601.
    public func contractJSON() throws -> Data {
        var copy = self; copy.contract = Self.contractName
        // Sound moments are CutGood's own (the Overlay tab's), not the contract's.
        for index in copy.beats.indices { copy.beats[index].moment = nil }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
        // v8 fields ride in each beat's `meta` too, which Good Junk passes through (`ContractBeat`).
        return try encoder.encode(ContractSheet(sheet: copy))
    }
    public static func fromContract(_ data: Data) throws -> BeatSheet {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(BeatSheet.self, from: data)
    }

    public static func fingerprint(_ script: String) -> String {
        SHA256.hash(data: Data(script.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    public func beat(_ id: String) -> Beat? { beats.first { $0.id == id } }
    public func person(_ id: String) -> Person? { people.first { $0.id == id } }
    /// Beats a finder should look for footage for (not skipped; found footage, or a made beat that
    /// may be footage too, `Beat.alsoFootage`).
    public var huntable: [Beat] { beats.filter(\.hunts) }
    /// Made beats (map, graphic, animation) a finder looks at lightly, for footage to offer beside
    /// the animation: your own B-roll only, a couple of options (`HuntCaps.fallback`).
    public var fallbacks: [Beat] { beats.filter(\.huntsFallback) }

    /// The sheet as a hunt sends it, for `beats` (huntable and fallback ones): a 50/50 beat goes as its
    /// footage half (`either`), so any Good Junk and any FindGood hunts it as an ordinary beat; a made
    /// beat goes as it is, only when `fallback` is on (an older Good Junk drops it, an older FindGood skips it).
    public func huntSheet(_ beats: [Beat], fallback: Bool) -> BeatSheet {
        var sheet = self
        sheet.beats = beats.compactMap { beat in
            if beat.hunts {
                var sent = beat
                if !beat.want.isFootage { sent.want = .either }
                return sent
            }
            return fallback && beat.huntsFallback ? beat : nil
        }
        return sheet
    }
}

/// How many options a hunt posts per beat (Simon, 2026-10-06): up to `own` from your own B-roll and
/// up to `found` from the found library (the Overlay library: clips downloaded for earlier videos),
/// both searched first; a beat with both filled is never searched for on the web. Otherwise the web
/// fills up to `total`. A made beat's footage fallback takes up to `fallback`, your own B-roll only
/// (then the Overlay library). Sent in the hunt's options; a hunt without them (an older CutGood)
/// posts every fit as before.
public struct HuntCaps: Codable, Equatable, Hashable, Sendable {
    public var own: Int
    /// From the found library before the web (an older CutGood or Good Junk leaves it out: 2).
    public var found: Int
    public var total: Int
    public var fallback: Int
    /// Ask for the next best: clips already offered for these beats are not offered again.
    public var more: Bool

    public static let standardFound = 2

    public init(own: Int = 2, found: Int = HuntCaps.standardFound, total: Int = 4, fallback: Int = 2, more: Bool = false) {
        self.own = own; self.found = found; self.total = total; self.fallback = fallback; self.more = more
    }
    public static let standard = HuntCaps()
    /// Found options beside your own B-roll: what is left of `total` once `own` were taken.
    public func others(afterOwn taken: Int) -> Int { max(0, total - min(taken, own)) }

    private enum CodingKeys: String, CodingKey { case own, found, total, fallback, more }

    /// Caps saved before `found` read with the standard 2.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        own = try c.decode(Int.self, forKey: .own)
        found = try c.decodeIfPresent(Int.self, forKey: .found) ?? Self.standardFound
        total = try c.decode(Int.self, forKey: .total)
        fallback = try c.decodeIfPresent(Int.self, forKey: .fallback) ?? 0
        more = try c.decodeIfPresent(Bool.self, forKey: .more) ?? false
    }
}

/// A beat's stretch of the edited voiceover, in microseconds from the voiceover's start.
public struct BeatTiming: Codable, Equatable, Hashable, Sendable {
    public var startUs: Int64
    public var endUs: Int64
    /// Share of the beat's words heard in the voiceover (0…1).
    public var matched: Double
    /// Where the beat's `anchor` is said, inside the stretch: worked out from the words each time
    /// (`Reconcile.run`, `OverlayPlayback.placedBeats`), never written, so the sheet holds no times of its own
    /// beyond the stretch. Nil for a beat with no anchor, or when the mention was not found.
    public var mentionStartUs: Int64? = nil
    public var mentionEndUs: Int64? = nil
    public init(startUs: Int64, endUs: Int64, matched: Double) { self.startUs = startUs; self.endUs = endUs; self.matched = matched }
    enum CodingKeys: String, CodingKey { case startUs, endUs, matched }
}

/// Where a sheet's script came from: a Good Junk production's segment, at one frozen version.
public struct BeatSource: Codable, Equatable, Hashable, Sendable {
    public var productionId: String
    public var segmentId: String
    /// The segment version (`n`) the beats were made from. A newer version means the beats are stale.
    public var segmentVersion: Int
    public init(productionId: String, segmentId: String, segmentVersion: Int) {
        self.productionId = productionId; self.segmentId = segmentId; self.segmentVersion = segmentVersion
    }
}

/// One thing the viewer should see while a stretch of narration plays.
public struct Beat: Codable, Equatable, Identifiable, Sendable {
    /// `B001`, in script order.
    public var id: String
    /// The script line (1-based) the narration starts on.
    public var line: Int
    /// The narration, word for word.
    public var words: String
    /// What should be on screen: "JRD Tata in the cockpit of a Puss Moth, 1932".
    public var see: String
    /// What must match for footage to count: aircraft variant, airline, livery or era, place, event.
    public var match: [String]
    /// `Person.id`s of the people in it.
    public var people: [String]
    public var want: Want
    /// Searches worth trying, in English and the languages that fit.
    public var queries: [String]
    /// On camera, existing footage, a meme or a production note: nothing to find.
    public var skip: Bool
    public var note: String?
    /// After reconcile (Phase 6): where the beat's words fall in the edited voiceover, in microseconds
    /// from its start. Nil before reconcile, or when the line was cut.
    public var timing: BeatTiming? = nil
    /// After reconcile: the line was cut from the voiceover, so the beat is kept but not placed.
    public var dropped: Bool? = nil
    /// Made from the edited voiceover where it went off script (not from the sent script).
    public var added: Bool? = nil
    /// One of the few beats whose picture lands with a sound effect on a word (`BeatMoment`,
    /// docs/ANIMATION_TIMING_AND_SOUND.md, "Overlay moments"): proposed when the beats are made, changed in the Overlay tab.
    /// CutGood's own: never sent to Good Junk (`contractJSON`).
    public var moment: BeatMoment? = nil
    /// v3 (`findgood.beats.v3`): the exact words of the mention the picture must land on, copied from
    /// `words` ("David Bonderman", "Boeing 747-400"). Nil for an illustrative beat. Placement starts
    /// the overlay on this word, not on the beat's first word.
    public var anchor: String? = nil
    /// v3: what the beat names, and whether the picture must be that exact thing.
    public var subject: BeatSubject? = nil
    /// v3: shared by mentions said together ("two guys, Bill Franke and David Bonderman"): one beat
    /// each, same group, so placement can cut on each name or show them as a pair.
    public var group: String? = nil
    /// How long its picture stays up (`ShotLength.rule(for:)`): quick for a passing mention, steady for
    /// most, linger for a map, an animation or a shot worth holding. Proposed when the beats are made,
    /// changed in the Overlay tab. Nil reads as the channel's shot length (quick), as before speeds.
    public var speed: Speed? = nil
    /// v5: a made beat (map, animation, graphic) that could honestly be footage too: both are made
    /// and hunted, and the owner picks. Only ever true or nil (nil is not written). Hunted as an
    /// ordinary beat (`hunts`, sent as its footage half); the animation plays once made, else the best footage.
    public var alsoFootage: Bool? = nil
    /// The script around the beat, for a finder: the sentence before, the beat's own sentence(s) and the
    /// sentence after (or its short paragraph), so it knows what this part of the video is about
    /// (`BeatContext`). Set only on a hunt's copy of the beat, never kept in the sheet; not written when nil.
    public var context: String? = nil
    /// For a finder: an acceptable substitute shot when the beat's own picture is hard to find ("any
    /// Qantas 747 at Sydney in the 1980s" for one named flight). Optional contract field; nil when absent.
    public var fallback: String? = nil
    /// For a finder: the plain subject, the last rung before giving up ("a Boeing 747 taking off").
    public var general: String? = nil
    /// For a finder: how likely footage of `see` exists at all. Nil reads as common.
    public var findability: Findability? = nil
    /// How hard the hunt should look for the beat's picture (Simon, 2026-10-17): the AI's guess when it made the beat,
    /// from how hard the picture is to find. Beat review can change it (`BeatPlan.effort`). Nil reads as normal.
    public var effort: Effort? = nil
    /// The AI's reason for its guess, in one line ("Simon's B-roll has plenty of Qantas A380s").
    public var effortReason: String? = nil
    /// v8 (docs/BEATS_V8.md): what the beat is for in the video, from the read of the whole segment.
    public var role: Role? = nil
    /// v8, the visual director's call: what the viewer should see here, and why in one line ("Map: the
    /// line is about routes, not the plane"). Shown and changed in beat review.
    public var medium: Medium? = nil
    public var mediumReason: String? = nil
    /// v8: the subject at a few widths, narrowest first, each with its own searches: names, not scenes
    /// ("Qantas A380", never "taking off" or a year unless the words make the era the point). The hunt
    /// takes the best of each, so a clip's alternatives mean different things; an `idea` goes to the
    /// animation maker, not the footage hunt. Nil on older sheets, which hunt `see`/`fallback`/`general`.
    public var readings: [Reading]? = nil

    /// v8: what a beat is for.
    public enum Role: String, Codable, CaseIterable, Sendable {
        /// Introduces or names a person, company, place or thing: show that thing.
        case name
        /// A fact or claim the picture should back up.
        case claim
        /// An idea or comparison with no single thing to film: usually made (a map, chart, animation).
        case idea
        /// A bridge between parts: a passing picture.
        case transition
        public init(from decoder: Decoder) throws {
            self = Role(rawValue: try decoder.singleValueContainer().decode(String.self).lowercased()) ?? .name
        }
    }

    /// v8: the kind of picture the visual director chose.
    public enum Medium: String, Codable, CaseIterable, Sendable {
        case ownBroll, archive, photo, map, chart, animation, nameCard
        public init(from decoder: Decoder) throws {
            self = Medium(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .archive
        }
    }

    /// v8: one width of the beat's subject.
    public struct Reading: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, CaseIterable, Sendable {
            /// The exact subject said: "Qantas A380".
            case literal
            /// Its parent: "Qantas plane", "Qantas".
            case broader
            /// Where or who it is about: "Sydney airport", "Alan Joyce".
            case context
            /// A made picture of the idea (a route map, a chart): for the animation maker.
            case idea
            /// An unknown kind from a newer contract reads as context (hunted, labelled as the widest
            /// found reading) rather than failing the whole sheet.
            public init(from decoder: Decoder) throws {
                self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self).lowercased()) ?? .context
            }
        }
        public var kind: Kind
        /// What it shows, a subject in a few words.
        public var subject: String
        /// Searches for it, 1–3, plain names in the languages that fit.
        public var queries: [String]
        public init(kind: Kind, subject: String, queries: [String]) { self.kind = kind; self.subject = subject; self.queries = queries }
    }

    /// How hard to look for a beat's picture (docs/HUNT_RULES.md, "How hard to look"; Simon, 2026-10-17: "there are
    /// certain beats that will take literally 3 minutes to find and then some that take like 20 minutes").
    public enum Effort: String, Codable, CaseIterable, Sendable {
        /// Simon's own B-roll or the found library surely has it: no research, the web only when they have nothing.
        case quick
        /// The hunt as it always was.
        case normal
        /// Hard to find and worth the time: the beat's real subject only, deeper research, more searches and a third
        /// round, options from different directions, never a substitute; when nothing real turns up, it says so.
        case dig
        /// Unknown values from a newer contract read as normal rather than failing the whole sheet.
        public init(from decoder: Decoder) throws {
            let text = try decoder.singleValueContainer().decode(String.self).lowercased().trimmingCharacters(in: .whitespaces)
            self = Effort(rawValue: text) ?? .normal
        }
    }

    /// How likely footage of a beat exists: a finder spends less on a rare beat before dropping to its
    /// `fallback` or `general` subject.
    public enum Findability: String, Codable, CaseIterable, Sendable {
        case common, rare, unlikely
        /// Unknown values from a newer contract read as common rather than failing the whole sheet.
        public init(from decoder: Decoder) throws {
            self = Findability(rawValue: try decoder.singleValueContainer().decode(String.self).lowercased()) ?? .common
        }
    }
    /// A link job's one beat (docs/OWN_MEDIA.md, "Pasting a link"; link contract v1): the link to fetch whole into the
    /// Overlay library, the time asked for and the shelf. Rides in the beat's `meta.link` (`ContractBeat`), which Good
    /// Junk passes through; read back from there by `BeatSheet.fromContract`. Nil on every other beat, and not written then.
    public var link: Link? = nil

    /// A link to fetch (link contract v1): `{url, start_s, end_s, shelf}`, the times null when not asked.
    public struct Link: Codable, Equatable, Sendable {
        public var url: String
        public var start_s: Double?
        public var end_s: Double?
        /// "overlay" (into `Yours/`) or "meme" (into `Memes/`).
        public var shelf: String
        private enum CodingKeys: String, CodingKey { case url, start_s, end_s, shelf }
        /// The times are written as null when not asked, as the contract has them.
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(url, forKey: .url)
            try c.encode(start_s, forKey: .start_s)
            try c.encode(end_s, forKey: .end_s)
            try c.encode(shelf, forKey: .shelf)
        }
    }

    /// v7: Simon's direction for the beat, from beat review's notes (`OverlayEditSeed.withNotes`): given to the
    /// finder (and, through the note, the judge) as context, never added to `see`. Set on a hunt's copy of the beat.
    public var direction: String? = nil
    /// What a shot must be, in the shot language (`ShotAsk`): the visual director's, for beats made from 0.17. Nil before.
    public var ask: ShotAsk? = nil

    /// What a researcher found before the hunt (`BeatResearch`, Simon 2026-10-12): what happened, the pictures that
    /// could carry it best first, leads and lookalikes. Rides to FindGood in the beat's meta. Nil: not researched.
    public var research: Research? = nil

    /// How long a beat's picture stays up: each has its range in the channel's guidelines (`ShotLength`).
    public enum Speed: String, Codable, CaseIterable, Sendable {
        /// A passing mention (an airline, a person): something fresh on screen.
        case quick
        /// Most beats.
        case steady
        /// Worth the time: a map or an animation that plays out, or a great shot.
        case linger

        /// Unknown values from a newer contract read as steady rather than failing the whole sheet.
        public init(from decoder: Decoder) throws {
            self = Speed(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .steady
        }
    }

    public enum Want: String, Codable, CaseIterable, Sendable {
        /// Moving footage. Most beats.
        case video
        /// A photograph or document: for moments no camera filmed.
        case still
        case either
        /// A map made in CutGood's Map workspace (places and routes), not found footage.
        case map
        /// A number, a timeline or a chart made in CutGood (never a quotation written out: `BeatBreaker.wantRule`).
        case graphic
        /// A motion-graphics animation made in CutGood's Animation workspace.
        case animation

        public var title: String {
            switch self {
            case .video: "Video"
            case .still: "Still"
            case .either: "Either"
            case .map: "Map"
            case .graphic: "Graphic"
            case .animation: "Animation"
            }
        }
        /// Found footage: what a finder hunts. The rest are made in CutGood.
        public var isFootage: Bool { self == .video || self == .still || self == .either }
        public static let footage: [Want] = [.video, .still, .either]
        /// Unknown values from a newer contract read as video rather than failing the whole sheet.
        public init(from decoder: Decoder) throws {
            self = Want(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .video
        }
    }

    public init(id: String, line: Int, words: String, see: String, match: [String] = [], people: [String] = [], want: Want = .video,
                queries: [String] = [], skip: Bool = false, note: String? = nil, moment: BeatMoment? = nil) {
        self.id = id; self.line = line; self.words = words; self.see = see; self.match = match; self.people = people
        self.want = want; self.queries = queries; self.skip = skip; self.note = note; self.moment = moment
    }

    /// A finder looks for footage for it: found footage, or a 50/50 made beat (`alsoFootage`).
    public var hunts: Bool { !skip && (want.isFootage || alsoFootage == true) }
    /// A made beat a finder looks at lightly, for a couple of your own clips beside its animation.
    public var huntsFallback: Bool { !skip && !want.isFootage && alsoFootage != true }
    /// Whether the beat is both made and hunted.
    public var isFiftyFifty: Bool { !want.isFootage && alsoFootage == true }
    /// v3: the picture must be the named thing, landed on its word (`anchor`).
    public var isSpecific: Bool { subject?.mustShow == .specific && !(anchor ?? "").isEmpty }
}

/// What a v3 beat names: the thing the narration says, which the picture must show.
public struct BeatSubject: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case person, company, airline, aircraft, place, airport, event, product, document, number, generic
        /// Unknown kinds from a newer contract read as generic rather than failing the whole sheet.
        public init(from decoder: Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .generic
        }
    }
    public enum MustShow: String, Codable, Sendable {
        /// The narration names it: the picture must be that person, aircraft, airport…
        case specific
        /// The narration only describes it: footage of the kind of thing will do.
        case illustrative
        public init(from decoder: Decoder) throws {
            self = MustShow(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .illustrative
        }
    }
    public var kind: Kind
    /// The name as it should be searched: "Bill Franke", "Qantas", "Boeing 747-400".
    public var name: String
    /// `Person.id`s when `kind` is person.
    public var personIds: [String]? = nil
    public var mustShow: MustShow

    public init(kind: Kind, name: String, personIds: [String]? = nil, mustShow: MustShow) {
        self.kind = kind; self.name = name; self.personIds = personIds; self.mustShow = mustShow
    }

    /// From a reply without schema enforcement: nil without a name; an unknown kind reads as generic,
    /// an unknown mustShow as illustrative.
    public static func reading(_ value: Any?) -> BeatSubject? {
        guard let item = value as? [String: Any],
              let name = (item["name"] as? String)?.split(whereSeparator: \.isWhitespace).joined(separator: " "), !name.isEmpty else { return nil }
        let kind = (item["kind"] as? String).flatMap { Kind(rawValue: $0.lowercased()) } ?? .generic
        let mustShow = (item["mustShow"] as? String).flatMap { MustShow(rawValue: $0.lowercased()) } ?? .illustrative
        let ids = BeatText.strings(item["personIds"]).map(BeatText.slug)
        return BeatSubject(kind: kind, name: name, personIds: ids.isEmpty ? nil : ids, mustShow: mustShow)
    }
}

/// Someone the script is about: searched by every name they go by.
public struct Person: Codable, Equatable, Identifiable, Sendable {
    /// `jrd-tata`.
    public var id: String
    public var name: String
    /// Other names, spellings and native scripts: "JRD", "जहाँगीर रतनजी दादाभाई टाटा".
    public var aliases: [String]
    /// Who they are at the time of the story.
    public var role: String

    public init(id: String, name: String, aliases: [String] = [], role: String = "") {
        self.id = id; self.name = name; self.aliases = aliases; self.role = role
    }
}

/// How much a beat should end up with: options to choose from, not one pick. Mostly video;
/// stills where no camera was there.
public struct CoverageTarget: Codable, Equatable, Sendable {
    public var videos: Int
    public var stills: Int

    public init(videos: Int = 3, stills: Int = 2) { self.videos = videos; self.stills = stills }

    /// What one beat needs: video beats want `videos` videos; still beats `stills` stills;
    /// either wants `videos` of any.
    public func need(_ beat: Beat) -> (videos: Int, stills: Int, any: Int) {
        guard !beat.skip else { return (0, 0, 0) }
        if beat.isFiftyFifty { return (0, 0, videos) }
        switch beat.want {
        case .video: return (videos, 0, 0)
        case .still: return (0, stills, 0)
        case .either: return (0, 0, videos)
        case .map, .graphic, .animation: return (0, 0, 0)
        }
    }
}

// MARK: - Making the sheet

/// Asks the AI to break a script into beats. Long scripts go in parts (with the whole script
/// alongside for context) so no reply is too long to finish; the parts are joined and numbered
/// here. Line numbers are checked against the script, not trusted.
public enum BeatBreaker {
    /// v2: the channel's shot length can shorten the beats (`shotLengthRule`).
    /// v3: planned on the words: a named thing gets a beat of its own, with `anchor`, `subject` and `group`
    /// (docs/OVERLAY_ON_THE_WORDS.md).
    /// v4: each beat has a speed (`Beat.Speed`, `speedRule`); maps and animations take longer stretches;
    /// no quotes or narration written out on screen.
    /// v5: reasoned from what is said (`inferenceRule`): a summary of the whole video in every part, the
    /// picture inferred from the meaning, places and routes said together as one map beat, a reason in
    /// `note`, `alsoFootage` for a moment that could be either; and planned from the edited voiceover's
    /// own words when there is one (`run(transcript:…)`), the script only as context.
    /// v6: a mention beat's words begin on the name, not at its sentence's start; beats split on names.
    /// v7: findable beats (docs/OVERLAY_ON_THE_WORDS.md, "v7"): at most about 8 footage beats a minute, no beat for a
    /// name said again, never two beats with the same `see` (`deduplicated`, `thinned`); the fallback ladder
    /// (`fallback`, `general`, `findability`, PR #104's fields); `match` agrees with `see` (`agreedMatch`); a screenshot, transcript,
    /// headline or list is a made graphic (`agreeWantWithSee`). Older sheets stay as they are (`replanBelow`).
    /// v8 (`BeatsV8.promptVersion`, docs/BEATS_V8.md) is the new flow's: the same prompt with the video's brief and
    /// the segment's cast (`v8Rule`), a `role` per beat, then passes of its own. The old flow stays on v7.
    public static let promptVersion = "findgood.beats.v7"
    /// Words of narration asked for in one request: a part ends at the first paragraph gap past this...
    public static let partWords = 700
    /// ...or here, gap or not, so no part is too long to answer in time.
    static let maxPartWords = 900
    /// How long one part may take on the runner, in seconds.
    public static let partTimeoutSeconds = 1_200

    public struct Part: Sendable {
        public var first: Int
        public var last: Int
        public init(first: Int, last: Int) { self.first = first; self.last = last }
    }

    /// The script's lines grouped into parts of about `partWords` words, split at paragraph gaps.
    public static func parts(_ script: String) -> [Part] {
        let lines = script.components(separatedBy: "\n")
        var parts: [Part] = [], start = 1, words = 0
        for (index, line) in lines.enumerated() {
            words += line.split(whereSeparator: \.isWhitespace).count
            let number = index + 1
            let gap = line.trimmingCharacters(in: .whitespaces).isEmpty
            if words >= partWords, gap || words >= maxPartWords {
                parts.append(Part(first: start, last: number)); start = number + 1; words = 0
            }
        }
        if start <= lines.count, lines[(start - 1)...].contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            parts.append(Part(first: start, last: lines.count))
        }
        return parts
    }

    public struct Reply: Codable, Equatable, Sendable {
        public var beats: [Beat]
        public var people: [Person]
        public var languages: [String]
        public init(beats: [Beat], people: [Person] = [], languages: [String] = []) { self.beats = beats; self.people = people; self.languages = languages }
    }

    /// `wants`: what a beat may ask for. FindGood's own sheets are footage only; CutGood's may also
    /// ask for a map, a graphic or an animation it makes itself.
    /// `shotLength`: the channel's (`ShotLength`); on, the beats are asked to be shorter (`shotLengthRule`).
    /// `summary`: what the whole video is about (`summary(of:title:)`), sent with every part; nil sends none.
    /// `voiceover`: planning from the edited voiceover (`TranscriptLines`); `script` is then its lines.
    /// `v8`: the video's brief and the segment's cast (`BeatsV8.Brief`): the prompt asks for v8 beats (`v8Rule`).
    public static func task(script: String, part: Part, instructions: String, wants: [Beat.Want] = Beat.Want.footage,
                            shotLength: ShotLength? = nil, summary: String? = nil, voiceover: Voiceover? = nil, v8: BeatsV8.Brief? = nil) -> CodexTask<Reply> {
        CodexTask(prompt: prompt(script: script, part: part, instructions: instructions, wants: wants, shotLength: shotLength, summary: summary,
                                 voiceover: voiceover, v8: v8),
                  schema: v8 == nil ? schema(wants: wants) : BeatsV8.beatSchema(wants: wants)) { text in
            var reply = try parse(text, script: script, part: part)
            if wants != Beat.Want.footage {
                reply.beats = BeatMoment.fewest(reply.beats.map { withSpeed(agreeWantWithSee($0, wants: wants)) })
            } else {
                for index in reply.beats.indices { reply.beats[index].moment = nil; reply.beats[index].alsoFootage = nil }
            }
            return reply
        }.job(.findGoodBeats)
    }

    /// Planning from the recorded voiceover: its lines as the prompt shows them (numbered, with the time
    /// each starts), and the script it was read from, for context only.
    public struct Voiceover: Sendable {
        public var numbered: String
        public var scriptContext: String?
        /// The new flow's shortest beat, in seconds (`lingered`): the prompt asks for beats at least this long.
        public var minBeatSeconds: Double?
        public init(numbered: String, scriptContext: String? = nil, minBeatSeconds: Double? = nil) {
            self.numbered = numbered; self.scriptContext = scriptContext; self.minBeatSeconds = minBeatSeconds
        }
    }

    public static func numbered(_ script: String) -> String {
        script.components(separatedBy: "\n").enumerated().map { "\($0.offset + 1)| \($0.element)" }.joined(separator: "\n")
    }

    /// The rule lines the channel's shot length adds under "Rules for beats", or nil when it is off: each
    /// beat's speed, with its range, and how long an illustrative stretch should be before it is split.
    public static func shotLengthRule(_ shotLength: ShotLength?) -> String? {
        guard let rule = shotLength, rule.on else { return nil }
        func span(_ speed: Beat.Speed) -> String {
            let range = rule.range(speed)
            return "\(ShotLength.seconds(range.minSeconds))–\(ShotLength.seconds(range.maxSeconds)) s"
        }
        let low = ShotLength.seconds(rule.minSeconds), high = ShotLength.seconds(rule.range(.steady).maxSeconds)
        return PromptBook.text(PromptParts.beatsSpeeds, ["quick": span(.quick), "steady": span(.steady), "linger": span(.linger), "low": low, "high": high])
    }

    /// The new flow's rule for the shortest beat: at least `seconds` on screen (about 2.5 words a second).
    public static func minBeatRule(_ seconds: Double) -> String {
        let words = Int((seconds * 2.5).rounded())
        return PromptBook.text(PromptParts.beatsShortest, ["seconds": ShotLength.seconds(seconds), "words": "\(words)"])
    }

    /// v7: how many beats, and the fallback ladder: never a picture that exists in only one place.
    static func findabilityRule(_ wants: [Beat.Want]) -> String {
        let made = wants.contains(where: { !$0.isFootage })
        return PromptBook.text(PromptParts.beatsFindability, ["perMinute": "\(maxFootagePerMinute)",
                                                              "madeLength": made ? "; a map or an animation that plays out takes 10 to 20 seconds" : ""])
    }

    public static func prompt(script: String, part: Part, instructions: String, wants: [Beat.Want] = Beat.Want.footage,
                              shotLength: ShotLength? = nil, summary: String? = nil, voiceover: Voiceover? = nil, v8: BeatsV8.Brief? = nil) -> String {
        var shotRule = shotLengthRule(shotLength).map { "\n" + $0 } ?? ""
        if let seconds = voiceover?.minBeatSeconds {
            shotRule = shotRule.replacingOccurrences(of: " to where the next beat begins, however short.", with: " to where the next beat begins.")
            shotRule += "\n" + minBeatRule(seconds)
        }
        if let v8 { shotRule += "\n" + BeatsV8.beatRule(v8) }
        var findability = findabilityRule(wants)
        if v8 != nil { findability = findability.replacingOccurrences(of: BeatsV8.v7MadeLength, with: BeatsV8.v8MadeLength) }
        let whole = script.components(separatedBy: "\n").count
        let noun = voiceover == nil ? "script" : "voiceover"
        let scope = part.first == 1 && part.last >= whole ? "the whole \(noun)" : "lines \(part.first) to \(part.last) only (the rest is context)"
        let opening = voiceover == nil
            ? "Below is the narration script, with line numbers."
            : "Below is the recorded voiceover, as edited and transcribed: one sentence or phrase per numbered line, with the time it starts in [minutes:seconds]."
        var summaryText = summary.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
            .map { "\n\nWhat the whole video is about, so every part keeps the topic in mind:\n\($0)" } ?? ""
        if let v8 { summaryText += "\n\n" + BeatsV8.briefText(v8) }
        let wordsRule = voiceover == nil
            ? "- words: the narration for the beat, copied exactly from the script."
            : "- words: the narration for the beat, copied exactly from the voiceover lines as transcribed (even where a name is misspelled there; spell it right in subject, match and queries). Never the time in brackets."
        let role = PromptBook.text(PromptParts.beatsRole, ["opening": opening, "scope": scope])
        let rules = PromptBook.text(PromptParts.beatsRules, ["beatRules": shotRule, "wordsRule": wordsRule, "findability": findability,
                                                             "want": wantRule(wants), "inference": inferenceRule(wants), "moment": momentRule(wants)])
        return """
        \(role)\(summaryText)

        \(rules)

        The creator's instructions for finding footage, for context:
        \(instructions)

        \(voiceover.map(voiceoverText) ?? "The script:\n" + numbered(script))
        """
    }

    /// The voiceover's numbered lines, then the script it was read from, for context only.
    static func voiceoverText(_ voiceover: Voiceover) -> String {
        var text = "The voiceover:\n" + voiceover.numbered
        if let script = voiceover.scriptContext?.trimmingCharacters(in: .whitespacesAndNewlines), !script.isEmpty {
            text += "\n\nThe script it was read from, for context only: the right spelling of names, and what was meant. " +
                "Plan only what the voiceover says: a script line that was not said gets no beat, and words said off script get beats like any other.\n"
            text += String(script.prefix(maxScriptContext))
        }
        return text
    }
    /// Characters of script sent as context with a voiceover.
    static let maxScriptContext = 40_000

    /// v5: reasoning from what is said, and the note that says why. CutGood's sheets also get the
    /// made-picture inferences and `alsoFootage`.
    static func inferenceRule(_ wants: [Beat.Want]) -> String {
        var lines = [PromptBook.text(PromptParts.beatsInference)]
        if wants.contains(where: { !$0.isFootage }) {
            lines.append(PromptBook.text(PromptParts.beatsInferenceMade))
        }
        return lines.joined(separator: "\n")
    }

    /// How to choose `want`. FindGood's own sheets are footage only (its wording, unchanged); CutGood's may
    /// also ask for something the editor makes, and must choose it whenever that's what `see` describes.
    static func wantRule(_ wants: [Beat.Want]) -> String {
        let footage = PromptBook.text(PromptParts.beatsStills)
        let made = wants.filter { !$0.isFootage }
        guard !made.isEmpty else { return "- want: video for almost everything. " + footage }
        var kinds: [String] = []
        if made.contains(.animation) {
            kinds.append("animation: anything no camera filmed that has to be rendered or explained: a satellite in orbit, how a system works, a cutaway, a process, a diagram")
        }
        if made.contains(.map) { kinds.append("map: where something is or how it moved: a route, a flight path, a country, a coverage area") }
        if made.contains(.graphic) { kinds.append("graphic: a number, a timeline or a comparison best shown as a chart or a figure; a headline, a document or a list") }
        let neverFilmed = made.contains(.graphic) ? "Those are made in CutGood: want graphic, never a footage hunt." : "Ask for the most literal filmed thing instead."
        return PromptBook.text(PromptParts.beatsWant, ["kinds": kinds.joined(separator: "; "), "stills": footage, "neverFilmed": neverFilmed])
    }

    /// A beat whose `see` describes something made (an animation, a map, a chart) wants that, whatever the AI put in `want`.
    /// v7: so does one whose `see` is never filmed (`unfilmable`): a screenshot, a transcript, a headline, a list… is a
    /// graphic made in CutGood, never a footage hunt (and not a 50/50 either). Run again whenever `see` changes.
    public static func agreeWantWithSee(_ beat: Beat, wants: [Beat.Want]) -> Beat {
        guard !beat.skip else { return beat }
        var fixed = beat
        if wants.contains(.graphic), madeIfUnfilmable(beat) != beat { return madeIfUnfilmable(beat) }
        guard beat.want.isFootage else { return beat }
        // Only how see opens counts ("Animation of…", "A map of…"): "footage of a map on the wall" stays video.
        let opening = " " + beat.see.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).prefix(4).joined(separator: " ") + " "
        func says(_ words: [String]) -> Bool { words.contains { opening.contains(" \($0) ") } }
        // A quotation is shown as its speaker, not written out on screen: anywhere in see.
        if quotes(beat.see) { return beat }
        if wants.contains(.animation), says(["animation", "animated", "rendering", "render of", "3d render", "cgi", "diagram", "cutaway", "explainer"]) {
            fixed.want = .animation
        } else if wants.contains(.map), says(["map", "route map", "animated map"]) {
            fixed.want = .map
        } else if wants.contains(.graphic), says(["graphic", "chart", "on-screen text", "text on screen", "title card", "lower third", "counter", "number on screen"]) {
            fixed.want = .graphic
        }
        return fixed
    }

    /// What no camera films, anywhere in `see`: a screenshot, a transcript or document page, a headline, a statistic, a
    /// list, a highlighted passage. Not a quotation: that is shown as its speaker (v4), never written out.
    public static func unfilmable(_ beat: Beat) -> Bool {
        let whole = " " + beat.see.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ") + " "
        let never = ["screenshot", "screenshots", "screen grab", "screengrab", "transcript", "transcripts", "document page", "page of the document",
                     "headline", "headlines", "statistic", "statistics", "list of", "bulleted list", "bullet list", "highlighted passage",
                     "passage highlighted", "passage is highlighted"]
        return never.contains(where: { whole.contains(" \($0) ") })
    }

    /// Only the v7 half of `agreeWantWithSee`, for a `see` made of two (a merge): unfilmable is a graphic, never hunted.
    public static func madeIfUnfilmable(_ beat: Beat) -> Beat {
        guard !beat.skip, beat.want != .graphic || beat.alsoFootage == true, unfilmable(beat) else { return beat }
        var fixed = beat
        fixed.want = .graphic
        fixed.alsoFootage = nil
        return fixed
    }

    static func quotes(_ see: String) -> Bool {
        let whole = " " + see.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ") + " "
        return ["quote", "quotes", "quotation", "quoted"].contains(where: { whole.contains(" \($0) ") })
    }

    /// A map or animation the reply gave no speed lingers; a graphic is steady. Footage is left as it came.
    public static func withSpeed(_ beat: Beat) -> Beat {
        guard beat.speed == nil, !beat.want.isFootage else { return beat }
        var fixed = beat
        fixed.speed = beat.want == .graphic ? .steady : .linger
        return fixed
    }

    public static func schema(wants: [Beat.Want]) -> String {
        guard wants != Beat.Want.footage else { return schema }
        let list = wants.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        let kinds = BeatMoment.proposedKinds.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        return schema.replacingOccurrences(of: #""want":{"enum":["video","still","either"]}"#, with: #""want":{"enum":["# + list + "]}")
            .replacingOccurrences(of: #""note":{"type":"string"}}}},"#,
                                  with: #""note":{"type":"string"},"moment":{"type":"object","required":["kind","word"],"properties":{"kind":{"enum":["#
                                    + kinds + #"]},"word":{"type":"string"},"search":{"type":"string"}}}}}},"#)
    }

    /// CutGood's sheets only: the few beats worth a sound effect. FindGood's never have any.
    static func momentRule(_ wants: [Beat.Want]) -> String {
        guard wants != Beat.Want.footage else { return "" }
        return "\n" + PromptBook.text(PromptParts.beatsMoments)
    }

    static let schema = """
    {"type":"object","required":["beats","people","languages"],"properties":{\
    "beats":{"type":"array","items":{"type":"object","required":["line","words","see","match","people","want","queries","skip"],"properties":{\
    "line":{"type":"integer"},"words":{"type":"string"},"see":{"type":"string"},"match":{"type":"array","items":{"type":"string"}},\
    "people":{"type":"array","items":{"type":"string"}},"want":{"enum":["video","still","either"]},\
    "queries":{"type":"array","items":{"type":"string"}},"skip":{"type":"boolean"},"anchor":{"type":"string"},\
    "subject":{"type":"object","required":["kind","name","mustShow"],"properties":{"kind":{"enum":["person","company","airline","aircraft",\
    "place","airport","event","product","document","number","generic"]},"name":{"type":"string"},"personIds":{"type":"array","items":{"type":"string"}},\
    "mustShow":{"enum":["specific","illustrative"]}}},"group":{"type":"string"},"speed":{"enum":["quick","steady","linger"]},"alsoFootage":{"type":"boolean"},\
    "fallback":{"type":"string"},"general":{"type":"string"},"findability":{"enum":["common","rare","unlikely"]},"note":{"type":"string"}}}},\
    "people":{"type":"array","items":{"type":"object","required":["id","name","aliases","role"],"properties":{\
    "id":{"type":"string"},"name":{"type":"string"},"aliases":{"type":"array","items":{"type":"string"}},"role":{"type":"string"}}}},\
    "languages":{"type":"array","items":{"type":"string"}}}}
    """

    public static func parse(_ text: String, script: String, part: Part) throws -> Reply {
        let object = try replyObject(text)
        guard let items = (object["beats"] as? [Any])?.compactMap({ $0 as? [String: Any] }), !items.isEmpty else { throw CodexVisionError.invalidReply("there are no beats") }
        let lines = script.components(separatedBy: "\n")
        var beats: [Beat] = []
        for item in items {
            let words = (item["words"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let see = (item["see"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty, !see.isEmpty else { continue }
            let claimed = BeatText.number(item["line"]).flatMap { $0.isFinite && abs($0) < 1e9 ? Int($0) : nil } ?? part.first
            var beat = Beat(id: "", line: anchor(words, near: claimed, lines: lines, part: part), words: words, see: see,
                            match: BeatText.unique(BeatText.strings(item["match"])),
                            people: BeatText.strings(item["people"]).map(BeatText.slug),
                            want: (item["want"] as? String).flatMap(Beat.Want.init(rawValue:)) ?? .video,
                            queries: BeatText.unique(BeatText.strings(item["queries"])),
                            skip: BeatText.flag(item["skip"]),
                            note: (item["note"] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 },
                            moment: BeatMoment.reading(item["moment"], words: words))
            beat.anchor = (item["anchor"] as? String).map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.flatMap { $0.isEmpty ? nil : $0 }
            beat.subject = BeatSubject.reading(item["subject"])
            beat.group = (item["group"] as? String).map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
            beat.speed = (item["speed"] as? String).flatMap { Beat.Speed(rawValue: $0.lowercased().trimmingCharacters(in: .whitespaces)) }
            beat.alsoFootage = BeatText.flag(item["alsoFootage"]) && !beat.want.isFootage && !beat.skip ? true : nil
            beat.fallback = BeatText.text(item["fallback"], limit: 400)
            beat.general = BeatText.text(item["general"], limit: 200)
            beat.findability = (item["findability"] as? String).flatMap { Beat.Findability(rawValue: $0.lowercased().trimmingCharacters(in: .whitespaces)) }
            beat.role = (item["role"] as? String).flatMap { Beat.Role(rawValue: $0.lowercased().trimmingCharacters(in: .whitespaces)) }
            beats.append(checkedMention(beat))
        }
        guard !beats.isEmpty else { throw CodexVisionError.invalidReply("no beat had both words and what to see") }
        let people = ((object["people"] as? [[String: Any]]) ?? []).compactMap { item -> Person? in
            guard let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
            let id = BeatText.slug((item["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? name)
            return Person(id: id, name: name, aliases: BeatText.unique(BeatText.strings(item["aliases"])), role: item["role"] as? String ?? "")
        }
        return Reply(beats: beats, people: people, languages: BeatText.unique(BeatText.strings(object["languages"])))
    }

    /// The reply's JSON object, however it came: alone, in a code fence (any language, or none), with
    /// prose around it, after other bracketed text, with trailing commas or comments. Replies through
    /// the runner arrive without the CLI's schema enforcement, so any of these can happen. The first
    /// object with a `beats` array wins; a bare array of beats is read as the beats.
    public static func replyObject(_ text: String) throws -> [String: Any] {
        var candidates: [String] = [text]
        let fence = try NSRegularExpression(pattern: "```[A-Za-z0-9_-]*[ \\t]*\\n?(.*?)```", options: [.dotMatchesLineSeparators])
        let ns = text as NSString
        candidates += fence.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
        // Every balanced {…} or […] in the reply, left to right; inside one that reads, nothing more is looked for.
        let characters = Array(text)
        var index = 0
        while index < characters.count {
            if characters[index] == "{" || characters[index] == "[", let end = balancedEnd(characters, from: index) {
                let candidate = String(characters[index...end])
                candidates.append(candidate)
                if value(candidate) != nil { index = end + 1; continue }
            }
            index += 1
        }
        for candidate in candidates {
            guard let parsed = value(candidate.trimmingCharacters(in: .whitespacesAndNewlines)) else { continue }
            if let object = parsed as? [String: Any], object["beats"] is [Any] { return object }
            if let list = parsed as? [Any], !list.isEmpty, list.allSatisfy({ ($0 as? [String: Any])?["words"] != nil }) { return ["beats": list] }
        }
        let cutOff = characters.firstIndex(of: "{").map { balancedEnd(characters, from: $0) == nil } ?? false
        throw CodexVisionError.invalidReply(cutOff ? "the reply was cut off before its JSON closed" : "the reply held no JSON object with beats")
    }

    /// The JSON value in `text`: strict, then with JSON5's allowances (trailing commas, comments).
    static func value(_ text: String) -> Any? {
        let data = Data(text.utf8)
        for options in [JSONSerialization.ReadingOptions(), .json5Allowed] {
            if let value = try? JSONSerialization.jsonObject(with: data, options: options), value is [Any] || value is [String: Any] { return value }
        }
        return nil
    }

    /// Where the value opening at `start` closes, strings and escapes respected; nil when it never does.
    static func balancedEnd(_ characters: [Character], from start: Int) -> Int? {
        guard start < characters.count, characters[start] == "{" || characters[start] == "[" else { return nil }
        var stack: [Character] = [characters[start]]
        var inString = false, escaped = false
        for index in (start + 1)..<characters.count {
            let character = characters[index]
            if inString {
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
                continue
            }
            switch character {
            case "\"": inString = true
            case "{", "[": stack.append(character)
            case "}", "]":
                guard stack.last == (character == "}" ? "{" : "[") else { return nil }
                stack.removeLast()
                if stack.isEmpty { return index }
            default: break
            }
        }
        return nil
    }

    /// The line the words really start on: the first few words searched for in the script,
    /// nearest the line the model gave. Keeps the model's line when the words aren't found.
    public static func anchor(_ words: String, near claimed: Int, lines: [String], part: Part) -> Int {
        let key = simplified(words.split(whereSeparator: \.isWhitespace).prefix(6).joined(separator: " "))
        guard !key.isEmpty else { return claimed }
        let found = lines.indices.filter { simplified(lines[$0]).contains(key) }.map { $0 + 1 }
        return found.min { abs($0 - claimed) < abs($1 - claimed) } ?? min(max(claimed, part.first), max(part.first, part.last))
    }

    /// A v3 beat's mention, checked: the anchor must be in the beat's words (case and punctuation
    /// ignored), else it is dropped, and a beat that had to show that exact thing shows something like
    /// it instead, with a note saying why. A specific beat with no anchor has no word to land on, so it
    /// is illustrative too. A person subject's ids are the beat's people as well.
    public static func checkedMention(_ beat: Beat) -> Beat {
        var checked = beat
        if let anchor = beat.anchor, !contains(beat.words, anchor) {
            checked.anchor = nil
            checked.note = [beat.note, "The anchor \"\(anchor)\" is not in the words."].compactMap { $0 }.joined(separator: " ")
        }
        if checked.anchor == nil, checked.subject?.mustShow == .specific { checked.subject?.mustShow = .illustrative }
        if let ids = checked.subject?.personIds {
            let slugs = BeatText.unique(ids.map(BeatText.slug))
            checked.subject?.personIds = slugs.isEmpty ? nil : slugs
            checked.people = BeatText.unique(checked.people + slugs)
        }
        return checked
    }

    /// `part` is in `whole`, case, accents and punctuation ignored ("boeing 747-400" in "The Boeing 747-400s").
    public static func contains(_ whole: String, _ part: String) -> Bool {
        let wanted = Reconcile.tokens(part).joined(separator: " ")
        return !wanted.isEmpty && (" " + Reconcile.tokens(whole).joined(separator: " ") + " ").contains(wanted)
    }

    public static func simplified(_ text: String) -> String {
        text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }
            .map(String.init).joined().split(separator: " ").joined(separator: " ")
    }

    /// The parts' replies as one sheet: beats in script order and numbered, people merged by id.
    public static func join(_ replies: [Reply], script: String, model: String?, source: BeatSource? = nil) -> BeatSheet {
        var beats = replies.flatMap(\.beats).sorted { $0.line < $1.line }
        for index in beats.indices { beats[index].id = String(format: "B%03d", index + 1) }
        var people: [Person] = []
        for person in replies.flatMap(\.people) {
            if let at = people.firstIndex(where: { $0.id == person.id }) {
                people[at].aliases = BeatText.unique(people[at].aliases + person.aliases)
            } else {
                people.append(person)
            }
        }
        let known = Set(people.map(\.id))
        for index in beats.indices {
            beats[index].people = beats[index].people.filter(known.contains)
            guard var subject = beats[index].subject else { continue }
            // A person named by the subject alone is found in the people list by name.
            var ids = (subject.personIds ?? []).filter(known.contains)
            if subject.kind == .person, ids.isEmpty {
                let name = simplified(subject.name)
                ids = people.filter { ([$0.name] + $0.aliases).contains { simplified($0) == name } }.map(\.id)
            }
            subject.personIds = ids.isEmpty ? nil : ids
            beats[index].subject = subject
            beats[index].people = BeatText.unique(beats[index].people + ids)
        }
        beats = regrouped(beats, parts: replies.map(\.beats))
        let languages = BeatText.unique(replies.flatMap(\.languages)).filter { $0.lowercased() != "english" }
        return BeatSheet(beats: beats, people: people, languages: languages, script: BeatSheet.fingerprint(script), model: model, source: source)
    }

    /// Groups as the joined sheet knows them: `G001`… in order, one id per part's group (two parts may
    /// both say "g1"), and only where two or more beats share it.
    static func regrouped(_ beats: [Beat], parts: [[Beat]]) -> [Beat] {
        // Which part each beat came from, by its words and line (ids are not given yet).
        var partOf: [String: Int] = [:]
        for (index, part) in parts.enumerated() { for beat in part { partOf["\(beat.line)|\(beat.words)"] = index } }
        let keys = beats.map { beat in beat.group.map { "\(partOf["\(beat.line)|\(beat.words)"] ?? 0)|\($0)" } }
        var counts: [String: Int] = [:]
        for key in keys.compactMap({ $0 }) { counts[key, default: 0] += 1 }
        var names: [String: String] = [:]
        var out = beats
        for index in out.indices {
            guard let key = keys[index], counts[key, default: 0] >= 2 else { out[index].group = nil; continue }
            if names[key] == nil { names[key] = String(format: "G%03d", names.count + 1) }
            out[index].group = names[key]
        }
        return out
    }

    // MARK: Over the runner

    // MARK: What the video is about

    // MARK: Timed from the words

    // MARK: Started on the name

    // MARK: Lingering

    // MARK: Findable (v7)

    /// Footage beats a minute of voiceover, at most (Simon: footage cuts every 3 to 5 s, a beat's footage is cut into shots).
    public static let maxFootagePerMinute = 8
}

/// Small text helpers for reading the AI's reply (FindGood's Classifier has the same ones).
public enum BeatText {
    public static func strings(_ value: Any?) -> [String] {
        ((value as? [Any]) ?? []).compactMap { ($0 as? String)?.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.filter { !$0.isEmpty }
    }
    public static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0.lowercased()).inserted }
    }
    /// A reply's text field, its white space folded, at most `limit` characters; nil when empty.
    public static func text(_ value: Any?, limit: Int) -> String? {
        guard let text = (value as? String)?.split(whereSeparator: \.isWhitespace).joined(separator: " "), !text.isEmpty else { return nil }
        return String(text.prefix(limit))
    }
    public static func number(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    }
    /// `true`, `1` or `"true"`/`"yes"`: a reply without schema enforcement may send any of them.
    public static func flag(_ value: Any?) -> Bool {
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.boolValue }
        return ["true", "yes", "1"].contains((value as? String)?.lowercased().trimmingCharacters(in: .whitespaces) ?? "")
    }
    /// `JRD Tata` → `jrd-tata`.
    public static func slug(_ name: String) -> String {
        let words = name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        return words.isEmpty ? "untitled" : words.joined(separator: "-")
    }
}
