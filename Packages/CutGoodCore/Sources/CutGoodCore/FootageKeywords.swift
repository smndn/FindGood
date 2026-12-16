import Foundation

// What makes the whole pile of footage searchable in Final Cut without drowning its keyword
// list: every event clip carries full-length keywords for its story phase, numbered for sort
// order (`02 Boarding`), its kind, what a B-roll clip shows (`Subject`, one of a dozen) and its
// camera. What the pictures show in detail, Codex's description and its tags, goes in the clip's
// note, which Final Cut searches too. Pure; `Handoff.make` calls it on a shoot
// `ShootStory.refresh` has placed.

public enum FootageKeywords {
    /// The clip's keywords, in order: the phase (`01 Pre-boarding`, `03 City walk`), the kind
    /// (`Talking to camera`, `B-roll`, `Time-lapse`…), the subject of a clip that is not talking
    /// (`Aircraft`, `Food & drink`…) and the camera. Empty values and repeats (ignoring case) are
    /// dropped. Codex's tags are not keywords: every tag became its own entry in Final Cut's list,
    /// hundreds of them (154 over the Qantas shoot's 66 B-roll clips); they are in the note
    /// instead, and pick the subject.
    public static func keywords(for clip: ShootClip, camera: String?) -> [String] {
        grouped(for: clip, camera: camera).map(\.value)
    }

    /// The sidebar folder each kind of keyword is filed in (`HandoffCollectionFolder`), in sidebar order.
    public enum Group: String, CaseIterable, Sendable {
        case segments = "Segments", kind = "Kind", story = "Story", subject = "Subject", camera = "Camera"
    }

    /// `keywords(for:camera:)`, each with its folder.
    public static func grouped(for clip: ShootClip, camera: String?) -> [(group: Group, value: String)] {
        var values: [(Group, String)] = []
        if let phase = clip.phaseKeyword { values.append((.story, phase)) }
        if let kind = kindKeyword(for: clip) { values.append((.kind, kind)) }
        if let subject = subject(for: clip) { values.append((.subject, subject.label)) }
        if let camera { values.append((.camera, camera)) }
        var seen = Set<String>()
        return values.map { ($0.0, HandoffPlanning.clean($0.1)) }.filter { !$0.1.isEmpty && seen.insert($0.1.lowercased()).inserted }
    }

    /// The event's folders: each segment's name (a block of the board, `01 Intro`), then each clip's
    /// keywords in its group, each keyword in the first folder that has it (ignoring case), in
    /// first-seen order; empty folders are left out. Segments sort as their numbers do; the
    /// rest keep the order the clips came in, but the story's phases are numbered and sort too.
    public static func folders(segments: [String], clips: [(clip: ShootClip, camera: String?)]) -> [HandoffCollectionFolder] {
        var seen = Set<String>(), byGroup: [Group: [String]] = [:]
        func add(_ group: Group, _ value: String) {
            let value = HandoffPlanning.clean(value)
            if !value.isEmpty, seen.insert(value.lowercased()).inserted { byGroup[group, default: []].append(value) }
        }
        segments.forEach { add(.segments, $0) }
        for item in clips { grouped(for: item.clip, camera: item.camera).forEach { add($0.group, $0.value) } }
        byGroup[.story]?.sort()
        byGroup[.subject]?.sort { Subject.order($0) < Subject.order($1) }
        return Group.allCases.compactMap { group in byGroup[group].map { HandoffCollectionFolder(name: group.rawValue, keywords: $0) } }
    }

    /// What a B-roll clip shows, from a short fixed list so Final Cut gets a dozen collections, not a
    /// keyword per tag. Picked from Codex's tags (two points a match) and its description and notes
    /// (one point), the highest score winning and a tie going to the earlier subject. Nil for a
    /// talking or mixed clip, before Codex looked, or when nothing matches.
    public enum Subject: String, CaseIterable, Sendable {
        case window, aircraft, cabin, food, airport, screens, graphics, sky, city, people

        public var label: String {
            switch self {
            case .window: "Out the window"
            case .aircraft: "Aircraft"
            case .cabin: "Cabin & seats"
            case .food: "Food & drink"
            case .airport: "Airport & lounge"
            case .screens: "Screens & apps"
            case .graphics: "Graphics"
            case .sky: "Sky & weather"
            case .city: "City & streets"
            case .people: "People"
            }
        }

        /// Words and phrases that mean it, matched as whole words, a plural `s` allowed.
        var terms: [String] {
            switch self {
            // An engine is nearly always seen past the wing; `jet` would match `jet bridge`.
            case .window: ["window", "window view", "wing view", "wing", "winglet", "porthole", "engine"]
            case .aircraft: ["aircraft", "plane", "airplane", "airliner", "boeing", "airbus", "a320", "a321", "a330", "a350", "a380",
                             "737", "747", "777", "787", "dash 8", "tail", "livery", "fuselage", "landing gear", "takeoff",
                             "landing", "taxiing", "taxiway", "runway", "apron", "pushback", "tug", "plane spotting", "cockpit"]
            case .cabin: ["cabin", "seat", "legroom", "seat pitch", "aisle", "overhead bin", "tray table", "blanket", "pillow", "safety card",
                          "ife", "seatback", "seatback screen", "amenities", "amenity kit", "mood lighting", "galley", "lavatory",
                          "economy", "business class", "first class", "seatbelt sign", "headphones", "aircraft door"]
            case .food: ["food", "meal", "drink", "cocktail", "mocktail", "coffee", "tea", "wine", "beer", "champagne", "burger", "steak", "chips",
                         "dessert", "snack", "breakfast", "lunch", "dinner", "dining", "menu", "tim tam", "cup", "fairy floss", "energy drink"]
            case .airport: ["airport", "terminal", "gate", "lounge", "check-in", "security", "departure board", "split flap", "aerobridge",
                            "jet bridge", "airbridge", "corridor", "airside", "baggage", "carousel", "duty free", "suitcase", "carry-on",
                            "ground crew", "catering truck", "ground vehicle", "boarding pass", "armchair"]
            case .screens: ["screen recording", "app", "website", "wifi", "laptop", "phone", "youtube", "booking", "speed test", "social media",
                            "moving map", "flight map", "flight info", "captive portal", "video editing"]
            case .graphics: ["animation", "explainer", "diagram", "doodle", "hand-drawn", "illustration", "graphic", "captions", "chart",
                             "abstract graphics", "altitude diagram", "airliner doodle"]
            case .sky: ["sky", "cloud", "sunset", "sunrise", "rain", "storm", "thunderstorm", "weather", "fog", "snow", "lightning"]
            case .city: ["city", "street", "road", "car", "car ride", "taxi", "train", "bus", "traffic", "architecture", "building", "billboard",
                         "mural", "hotel", "beach", "skyline", "market", "windscreen", "road sign"]
            case .people: ["companion", "traveller", "traveler", "reaction", "cheers", "selfie", "friend", "family", "crowd", "passenger"]
            }
        }

        /// Sidebar position of a subject's label; anything else last.
        static func order(_ label: String) -> Int { allCases.firstIndex { $0.label == label } ?? allCases.count }

        /// `text`'s score: one per term found in it as whole words.
        func matches(_ text: String) -> Int {
            let words = Subject.words(text)
            return terms.filter { term in
                let want = Subject.words(term)
                guard !want.isEmpty, want.count <= words.count else { return false }
                return (0...(words.count - want.count)).contains { start in
                    want.indices.allSatisfy { i in
                        let word = words[start + i]
                        return word == want[i] || (i == want.count - 1 && word == want[i] + "s")
                    }
                }
            }.count
        }

        /// Lowercased words: letters, digits and `-` kept together, anything else between them.
        static func words(_ text: String) -> [String] {
            text.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "-") }.map(String.init)
        }
    }

    /// The clip's `Subject` (see there).
    public static func subject(for clip: ShootClip) -> Subject? {
        guard let vision = clip.vision else { return nil }
        let kind = clip.effectiveKind ?? vision.kind
        guard kind == .bRoll || kind == .montage else { return nil }
        var best: (subject: Subject, score: Int)?
        for subject in Subject.allCases {
            let score = vision.tags.reduce(0) { $0 + 2 * min(subject.matches($1), 1) }
                + min(subject.matches(vision.description), 2) + min(subject.matches(vision.notes), 1)
            if score > (best?.score ?? 0) { best = (subject, score) }
        }
        return best?.subject
    }

    /// The kind as Final Cut shows it, one of `Talking to camera`, `Talking off camera`,
    /// `B-roll`, `Time-lapse`, `Montage` and `Mixed`: a montage or B-roll Codex saw as a
    /// time-lapse is `Time-lapse`. Without a classification Codex's kind stands in; with
    /// neither, a time-lapse is still `Time-lapse` and anything else has none.
    public static func kindKeyword(for clip: ShootClip) -> String? {
        let timelapse = clip.isTimelapse
        guard let kind = clip.effectiveKind ?? clip.vision?.kind else { return timelapse ? "Time-lapse" : nil }
        switch kind {
        case .montage: return timelapse ? "Time-lapse" : "Montage"
        case .bRoll: return timelapse ? "Time-lapse" : kind.label
        case .talkingToCamera, .talkingOffCamera, .mixed: return kind.label
        }
    }

    /// The clip's note, as Final Cut's Notes column shows it: Codex's description, its clip
    /// notes when they add something, then its tags (`… · boarding soon · departure board,
    /// airline staff`). Nil before Codex looked.
    public static func description(for clip: ShootClip) -> String? {
        guard let vision = clip.vision else { return nil }
        let description = HandoffPlanning.clean(vision.description), notes = HandoffPlanning.clean(vision.notes)
        var parts = [description] + (notes.isEmpty || description.lowercased().contains(notes.lowercased()) ? [] : [notes])
        var seen = Set<String>()
        let tags = vision.tags.map(HandoffPlanning.clean).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        if !tags.isEmpty { parts.append(tags.joined(separator: ", ")) }
        let text = parts.filter { !$0.isEmpty }.joined(separator: " · ")
        return text.isEmpty ? nil : HandoffPlanning.truncated(text, limit: noteLimit)
    }

    /// Characters in a clip note, ellipsis included.
    public static let noteLimit = 500
}
