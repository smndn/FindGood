import Foundation

/// A starting point for a library's "what to look for": a few plain words and the brief they make.
/// Aviation is the brief Flight Formula has always used (`Brief.aviation`); the rest are written the same way.
public struct BriefPreset: Identifiable, Equatable, Sendable {
    public enum ID: String, CaseIterable, Codable, Sendable { case aviation, tech, wildlife, events, general }

    public var id: ID
    /// "Aviation & travel".
    public var title: String
    /// What it looks for, as a person would say it: "Aircraft type and airline, the airport, cabin class".
    public var words: String
    /// The brief's text (what the footage is about); its facets come from the drafter or, for aviation, as they are.
    public var text: String
    /// Facets the preset knows by name, so its words land on well-written hints. Order is the order shown.
    public var facets: [Brief.Facet]
    /// Other ways people say each facet (`facets[i].key` → phrases), beside its title and key.
    public var synonyms: [String: [String]]
    /// SF Symbol for the preset's tile.
    public var symbol: String

    /// The whole brief as the preset stands, before anyone changes the words.
    public var brief: Brief {
        id == .aviation ? .aviation : Brief(name: title, text: text, facets: facets)
    }
}

public enum BriefPresets {
    public static let all: [BriefPreset] = [aviation, tech, wildlife, events, general]

    public static func preset(_ id: BriefPreset.ID) -> BriefPreset {
        all.first { $0.id == id } ?? general
    }

    public static let aviation = BriefPreset(
        id: .aviation, title: "Aviation & travel",
        words: "Aircraft type and airline, registration, the airport, the city, cabin class, seat, flight phase, setting, signs and screens, named people",
        text: Brief.aviation.text,
        facets: Brief.aviation.facets,
        synonyms: [
            "airlines": ["airline", "airlines", "carrier", "livery"],
            "aircraft": ["aircraft", "aircraft type", "type of aircraft", "plane", "planes", "aeroplane", "airplane", "jet", "aircraft model", "plane type"],
            "registrations": ["registration", "rego", "tail number", "tail"],
            "airports": ["airport", "airports", "iata"],
            "location": ["city", "town", "location"],
            "cabin_class": ["cabin class", "class", "cabin", "travel class"],
            "seat_product": ["seat", "seat product", "seat type", "suite"],
            "flight_phase": ["flight phase", "phase", "phase of flight", "stage of the flight"],
            "setting": ["setting", "where the camera is", "scene"],
            "visible_text": ["signs and screens", "signs", "signage", "screens", "visible text", "text", "flight number", "gate"],
            "named_people": ["named people", "people", "who", "person", "faces"],
        ],
        symbol: "airplane")

    public static let tech = BriefPreset(
        id: .tech, title: "Tech",
        words: "Brand, product, model, setting",
        text: """
        Footage of technology: products and devices, the people who make them, launches, labs, factories and the places \
        they're used. Name brands and products exactly as written on the device, its box, a screen or signage, never from \
        a guess at the shape. Name the model as precisely as the frames allow (iPhone 17 Pro, not just iPhone).
        Valuable B-roll: products in hand and on a desk, close-ups of screens and ports, unboxings, keynote stages, \
        offices, labs, data centres, factories and shops.
        """,
        facets: [
            .init("brands", "Brand", "the maker's brand as written on the product, box or signage: Apple, Nvidia, Samsung, OpenAI"),
            .init("products", "Product", "the product line, as its maker names it: iPhone, GeForce RTX, Galaxy S, ChatGPT"),
            .init("models", "Model", "the exact model when it can be read or plainly told apart: iPhone 17 Pro, RTX 5090, Galaxy S26 Ultra. Empty rather than a guess"),
            .init("setting", "Setting", "where the product is shown",
                  values: ["desk", "studio", "hands-on", "keynote-stage", "office", "lab", "data-centre", "factory", "shop", "outdoors", "screen-recording", "other"]),
            .init("visible_text", "Visible text", "legible text on screens, boxes, slides and signs"),
            Brief.namedPeople,
        ],
        synonyms: [
            "brands": ["brand", "brands", "maker", "manufacturer", "company", "companies", "logo"],
            "products": ["product", "products", "device", "devices", "gadget", "gadgets", "product line"],
            "models": ["model", "models", "model number", "version", "exact model"],
            "setting": ["setting", "where", "scene", "place it's shown"],
            "visible_text": ["visible text", "text", "screens", "slides", "signs", "on-screen text"],
            "named_people": ["named people", "people", "who", "person", "founders", "speakers"],
        ],
        symbol: "cpu")

    public static let wildlife = BriefPreset(
        id: .wildlife, title: "Wildlife",
        words: "Species, place or park, behaviour",
        text: """
        Wildlife footage: animals and birds in the wild and the places they live. Name each species by its common English \
        name as precisely as the frames allow (Rainbow lorikeet, not just parrot); when it can't be told, the group (a \
        heron). Name the park or reserve from signage, GPS or the folder names, never from the look of the land alone.
        Valuable B-roll: animals close and in their landscape, feeding, flying, hunting, calling, with young, and the \
        habitat itself at good light.
        """,
        facets: [
            .init("species", "Species", "each animal or bird by its common English name as precisely as visible: Rainbow lorikeet, African bush elephant. When unclear, the group: heron, gecko"),
            .init("park", "Place or park", "the national park, reserve or named place: Kruger National Park, Kakadu, Daintree. Empty rather than a guess"),
            .init("behaviour", "Behaviour", "what the animal is doing",
                  values: ["feeding", "flying", "hunting", "resting", "moving", "calling", "grooming", "with-young", "fighting", "courtship", "other"]),
            .init("habitat", "Habitat", "the kind of place",
                  values: ["forest", "rainforest", "grassland", "wetland", "river", "coast", "ocean", "desert", "mountain", "urban", "other"]),
            .init("count", "How many", "how many animals are in the shot", values: ["one", "pair", "few", "group", "herd-or-flock"]),
        ],
        synonyms: [
            "species": ["species", "animal", "animals", "bird", "birds", "wildlife", "kind of animal", "what animal"],
            "park": ["place or park", "park", "parks", "national park", "reserve", "sanctuary"],
            "behaviour": ["behaviour", "behavior", "what it's doing", "what they're doing", "activity", "action"],
            "habitat": ["habitat", "landscape", "environment", "terrain"],
            "count": ["how many", "number", "count", "group size"],
        ],
        symbol: "bird")

    public static let events = BriefPreset(
        id: .events, title: "Events",
        words: "Event, venue, who's on stage, moment",
        text: """
        Footage from events: conferences, launches, shows, festivals and ceremonies. Name the event and venue from \
        signage, screens, badges or the folder names. Name people on stage only from a caption, a slide, a name badge or \
        when plainly recognisable; otherwise describe them.
        Valuable B-roll: the stage and speakers, the crowd and its reactions, arrivals, the venue outside and in, \
        backstage, signage, and the moments people came for.
        """,
        facets: [
            .init("event", "Event", "the event's name as billed: WWDC 2026, Farnborough Airshow, CES"),
            .init("venue", "Venue", "the venue and city: Moscone Center, San Francisco"),
            .init("named_people", "On stage", "people on stage who can be named: from a caption, a slide, a badge, or plainly recognisable. Empty rather than a guess"),
            .init("moment", "Moment", "what part of the event the clip shows",
                  values: ["arrival", "crowd", "stage", "keynote", "panel", "demo", "performance", "backstage", "show-floor", "outside", "other"]),
            .init("visible_text", "Visible text", "legible signage, slides and screens"),
        ],
        synonyms: [
            "event": ["event", "events", "event name", "show", "conference", "festival"],
            "venue": ["venue", "hall", "where it is"],
            "named_people": ["who's on stage", "on stage", "speaker", "speakers", "performer", "performers", "artist", "band", "named people", "people", "who"],
            "moment": ["moment", "moments", "part of the event", "stage of the event", "what's happening"],
            "visible_text": ["visible text", "text", "signs", "signage", "slides", "screens"],
        ],
        symbol: "ticket")

    public static let general = BriefPreset(
        id: .general, title: "General",
        words: "Subject, setting, people",
        text: """
        General footage. Describe what is shown plainly, naming things exactly when the frames or signage show them and \
        describing them otherwise.
        Valuable B-roll: clear, steady shots of the subject, establishing shots of places, people at work and close-ups \
        of details.
        """,
        facets: [
            .init("subjects", "Subject", "the main things the clip is of, in a word or two each: bicycle, coffee machine, harbour"),
            .init("setting", "Setting", "where the camera is", values: ["indoors", "outdoors", "city", "nature", "home", "workplace", "vehicle", "other"]),
            Brief.namedPeople,
            .init("visible_text", "Visible text", "legible signage, screens and text"),
        ],
        synonyms: [
            "subjects": ["subject", "subjects", "what it shows", "what it is", "things", "objects", "topic"],
            "setting": ["setting", "where", "scene"],
            "named_people": ["people", "named people", "who", "person"],
            "visible_text": ["visible text", "text", "signs", "signage", "screens"],
        ],
        symbol: "square.grid.2x2")
}

/// What FindGood works out for every clip of every library without being asked, and without AI. Shown as fixed
/// chips beside a brief's facets; a library's words that name one of these don't make a facet.
public struct BriefBasic: Identifiable, Equatable, Sendable {
    public var id: String { title }
    public var title: String
    /// What it is, in a few words, for hover help.
    public var detail: String
    /// Words that mean it.
    public var words: [String]

    public static let all: [BriefBasic] = [
        .init(title: "Place", detail: "The country and city, from GPS and the folder names", words: ["place", "places", "country", "where it was filmed"]),
        .init(title: "Date", detail: "When it was filmed, from the camera", words: ["date", "dates", "day", "time", "when", "year", "month", "time of day"]),
        .init(title: "Camera", detail: "Which camera filmed it", words: ["camera", "cameras", "lens", "gear"]),
        .init(title: "GPS", detail: "Where the camera was, when it recorded GPS", words: ["gps", "coordinates", "map"]),
        .init(title: "Light", detail: "Day, golden hour or night, from the sun's height", words: ["light", "lighting", "sun", "golden hour", "daylight", "night"]),
        .init(title: "Speech", detail: "Whether someone is talking, and what was said", words: ["speech", "talking", "voice", "voices", "what was said", "words", "dialogue", "audio"]),
    ]
}
