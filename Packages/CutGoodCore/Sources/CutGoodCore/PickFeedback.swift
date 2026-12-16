import Foundation

// Pick feedback (Good Junk's goodjunk.hunts.v1, "Pick feedback"). Simon, 2026-10-15: "teach it as we test". When he
// turns an Overlay pick down he taps one reason, and CutGood posts what he did with the pick and why, so a hunt can be
// scored against him and FindGood can read them back to learn (an uploader he turned down is denied). A beat ticked
// Checked with the judge's first pick playing is posted as kept, with no reason.

/// Why Simon turned a pick down: one tap on the bar above the Overlay timeline.
public enum PickReason: String, Codable, CaseIterable, Sendable {
    /// A random uploader, or a spotter.
    case uploader
    /// Captions or text over it.
    case text
    /// The wrong person or thing.
    case wrong
    /// An ad, the news or an interview was wanted.
    case kind
    /// A poor picture.
    case picture
    case other
}

/// What Simon did with a pick.
public enum PickAction: String, Codable, CaseIterable, Sendable {
    /// Its beat ticked Checked with the judge's first pick playing.
    case kept
    /// Another of the beat's options used in its place.
    case swapped
    /// Taken off the timeline.
    case deleted
    /// Something that wasn't among its options put in its place: Replace… (Quick Find), a link, an animation.
    case replaced
}

/// A pick, or what took its place, as feedback tells it: CutGood's own object (at most 4000 characters as JSON, so
/// the text is clipped). Every field is optional; one of the wrong type reads as nil.
public struct GJPickRef: Codable, Sendable, Equatable {
    public var source_url: String?
    public var title: String?
    /// The uploader as FindGood named it: the channel, else the publisher.
    public var channel: String?
    /// The channel's handle ("@inselvideo").
    public var handle: String?
    /// What kind of video the found check saw (`GJResultMeta.video_kind`).
    public var kind: FootageKind?
    public var tier: Int?
    /// exact | close | loose
    public var fit: String?
    /// The finder's rank for the beat (0 its best).
    public var rank: Int?
    /// The reading of the beat's subject that found it (`Beat.Reading.Kind`).
    public var reading: String?
    /// video | still
    public var media: String?
    public var clip_id: String?
    /// broll | overlay | project
    public var library: String?
    /// Where the judge placed it among the beat's options (1 its first choice); nil when it didn't rank it.
    public var judge_place: Int?
    /// What CutGood put in its place when nothing found did: "animation", "link", "quickfind", "file".
    public var made: String?

    public init(source_url: String? = nil, title: String? = nil, channel: String? = nil, handle: String? = nil, kind: FootageKind? = nil,
                tier: Int? = nil, fit: String? = nil, rank: Int? = nil, reading: String? = nil, media: String? = nil, clip_id: String? = nil,
                library: String? = nil, judge_place: Int? = nil, made: String? = nil) {
        self.source_url = source_url; self.title = title; self.channel = channel; self.handle = handle; self.kind = kind; self.tier = tier
        self.fit = fit; self.rank = rank; self.reading = reading; self.media = media; self.clip_id = clip_id; self.library = library
        self.judge_place = judge_place; self.made = made
    }

    private enum CodingKeys: String, CodingKey {
        case source_url, title, channel, handle, kind, tier, fit, rank, reading, media, clip_id, library, judge_place, made
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String? { (try? c.decodeIfPresent(String.self, forKey: key)) ?? nil }
        func number(_ key: CodingKeys) -> Int? { (try? c.decodeIfPresent(Int.self, forKey: key)) ?? nil }
        self.init(source_url: text(.source_url), title: text(.title), channel: text(.channel), handle: text(.handle),
                  kind: FootageKind(reading: text(.kind)), tier: number(.tier), fit: text(.fit), rank: number(.rank), reading: text(.reading),
                  media: text(.media), clip_id: text(.clip_id), library: text(.library), judge_place: number(.judge_place), made: text(.made))
    }
}

/// What Simon did with one pick, and why: what CutGood posts (`POST /v1/feedback`) and what FindGood reads back
/// (`GET /v1/feedback`). `id`, `created_by` and `created_at` are Good Junk's, nil when posting and never sent.
/// Read leniently: an action or reason this CutGood doesn't know reads as nil rather than failing the list.
public struct GJPickFeedback: Codable, Sendable, Equatable {
    public var id: String?
    public var production_id: String
    public var segment_id: String
    public var hunt_id: String?
    public var beat_id: String
    public var action: PickAction?
    public var reason: PickReason?
    public var note: String?
    public var pick: GJPickRef
    /// What was used in its place: another option, or what CutGood made (`GJPickRef.made`); nil for a delete or a keep.
    public var instead: GJPickRef?
    public var created_by: String?
    public var created_at: String?

    private enum CodingKeys: String, CodingKey {
        case id, production_id, segment_id, hunt_id, beat_id, action, reason, note, pick, instead, created_by, created_at
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String? { (try? c.decodeIfPresent(String.self, forKey: key)) ?? nil }
        id = text(.id)
        production_id = text(.production_id) ?? ""
        segment_id = text(.segment_id) ?? ""
        hunt_id = text(.hunt_id)
        beat_id = text(.beat_id) ?? ""
        action = text(.action).flatMap(PickAction.init(rawValue:))
        reason = text(.reason).flatMap(PickReason.init(rawValue:))
        note = text(.note)
        pick = ((try? c.decodeIfPresent(GJPickRef.self, forKey: .pick)) ?? nil) ?? GJPickRef()
        instead = (try? c.decodeIfPresent(GJPickRef.self, forKey: .instead)) ?? nil
        created_by = text(.created_by)
        created_at = text(.created_at)
    }
}

extension GoodJunkClient {
    /// The feedback in the caller's organizations, newest first (`GET /v1/feedback`): of one reason, after `since`
    /// (Good Junk's `created_at`), at most `limit` (500 by default there, 2000 at most), for a production or a segment.
    public func feedback(reason: PickReason? = nil, since: String? = nil, limit: Int? = nil, productionId: String? = nil,
                         segmentId: String? = nil) async throws -> [GJPickFeedback] {
        struct R: Decodable {
            let feedback: [GJPickFeedback]
            enum CodingKeys: String, CodingKey { case feedback }
            init(from decoder: Decoder) throws {
                // One row that can't be read is left out, not the list.
                var rows = try decoder.container(keyedBy: CodingKeys.self).nestedUnkeyedContainer(forKey: .feedback)
                var list: [GJPickFeedback] = []
                while !rows.isAtEnd {
                    if let row = try? rows.decode(GJPickFeedback.self) { list.append(row) } else { _ = try rows.decode(JSONValue.self) }
                }
                feedback = list
            }
        }
        var query: [URLQueryItem] = []
        if let reason { query.append(URLQueryItem(name: "reason", value: reason.rawValue)) }
        if let since, !since.isEmpty { query.append(URLQueryItem(name: "since", value: since)) }
        if let limit { query.append(URLQueryItem(name: "limit", value: String(limit))) }
        if let productionId, !productionId.isEmpty { query.append(URLQueryItem(name: "production_id", value: productionId)) }
        if let segmentId, !segmentId.isEmpty { query.append(URLQueryItem(name: "segment_id", value: segmentId)) }
        let r: R = try await request("GET", "/v1/feedback", query: query)
        return r.feedback
    }
}
