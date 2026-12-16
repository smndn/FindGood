import Foundation

/// What kind of video a found clip is, as an editor sorts it (Simon, 2026-10-15, on a beat filled with spotters'
/// clips: "surely there are 50 million different Tiger Airways ads and news clips"). The found check says it from
/// the frames, the title and the uploader; CutGood shows it in the options list and the judges choose by it before
/// how sharp a clip is: the subject's own commercials and films, news of the moment and the person speaking first.
/// A spotter's clip and a creator's own video are never used.
public enum FootageKind: String, Codable, CaseIterable, Sendable {
    /// An advert or a promo.
    case commercial
    /// The subject's own film that isn't an advert: press b-roll, a launch, delivery or corporate film.
    case official
    /// A news report, TV coverage, a news agency's footage.
    case news
    /// Newsreel, archive or documentary footage of the period.
    case archive
    /// Someone interviewed on camera: on TV, in a podcast's video, at a fireside chat.
    case interview
    /// A speech, keynote, panel or press conference.
    case talk
    /// Plain footage of the subject with no maker to speak of: b-roll someone put up.
    case footage
    /// An enthusiast filming aircraft from outside the airport: take-offs, landings, taxiing. Never used.
    case spotter
    /// A creator's own video: a vlog, trip report, review, walkaround, reaction or explainer. Never used.
    case personal
    /// A still.
    case photo

    /// Unknown kinds from a newer FindGood read as plain footage rather than failing.
    public init(from decoder: Decoder) throws {
        self = FootageKind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .footage
    }

    /// A reply's or a meta value's kind: its raw value, any case, with a few spellings the AI uses; nil for none.
    public init?(reading value: String?) {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else { return nil }
        let words = raw.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        switch words {
        case "ad", "advert", "advertisement", "promo", "commercial": self = .commercial
        case "official", "official film", "press film", "press", "corporate": self = .official
        case "news", "news report": self = .news
        case "archive", "newsreel", "documentary": self = .archive
        case "interview": self = .interview
        case "talk", "speech", "keynote", "panel", "press conference": self = .talk
        case "spotter", "spotting", "plane spotting": self = .spotter
        case "personal", "vlog", "creator", "review", "trip report": self = .personal
        case "photo", "still": self = .photo
        default:
            guard let kind = FootageKind(rawValue: words) else { return nil }
            self = kind
        }
    }

    /// Never offered, counted or chosen.
    public var isUsable: Bool { self != .spotter && self != .personal }

    /// The kinds the found check chooses from, with what each means, as the check reads them.
    public static let checkChoices: [(FootageKind, String)] = [
        (.commercial, "an advert or promo"),
        (.official, "the subject's own film that isn't an advert: press b-roll, a launch, delivery or corporate film"),
        (.news, "a news report, TV coverage or a news agency's footage"),
        (.archive, "newsreel, archive or documentary footage of the period"),
        (.interview, "someone interviewed on camera: on TV, in a podcast's video, at a fireside chat"),
        (.talk, "a speech, keynote, panel or press conference"),
        (.footage, "plain footage of the subject with no maker to speak of"),
        (.spotter, "an enthusiast filming aircraft from outside the airport or from the terminal: take-offs, landings, taxiing, a spotting compilation"),
        (.personal, "a creator's own video: a vlog, trip report, review, walkaround, reaction or explainer"),
    ]

    /// An editor's order for a beat, best first (lower is better): for a beat about a person, that person on camera
    /// (an interview, a talk, the news); for anything else, the subject's own commercials and films and the news,
    /// then archive; then plain footage; a photo last. Ties are left to the fit and the picture.
    public func rank(forPerson person: Bool) -> Int {
        switch self {
        case .news: 0
        case .interview, .talk: person ? 0 : 2
        case .commercial, .official: person ? 2 : 0
        case .archive: 1
        case .footage: 3
        case .photo: 4
        case .spotter, .personal: 9
        }
    }
}
