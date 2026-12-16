import Foundation

/// The shot language's fixed lists (docs/SHOT_LANGUAGE.md §3), aviation-specific for now, each with "other".
public enum ShotLanguage {
    public enum Use: String, CaseIterable, Sendable { case broll, talking, graphic, title, unusable }
    public static let views = ["aircraft-air", "aircraft-ground", "aircraft-water", "cabin", "cockpit", "window-view", "aerial", "terminal",
                               "apron", "event", "people", "document", "map", "graphic", "studio", "other"]
    public static let actions = ["takeoff", "landing", "taxi", "in-flight", "parked", "boarding", "onboard-service", "passengers-seated",
                                 "working", "speaking", "performing", "applauding", "none", "other"]
    public static let sizes = ["wide", "medium", "close", "detail", "pov"]
    public static let motions = ["static", "pan", "tilt", "handheld", "gimbal", "moving-vehicle", "zoom", "tracking"]
    public static let roles = ["establishing", "cutaway", "detail", "transition", "reveal", "atmosphere"]
    public static let renders = ["live-action", "cgi", "archive-film", "still", "screen", "animation"]
    public static let problems = ["captions", "logo-bug", "watermark", "text-in-picture", "presenter-in-frame", "bars", "low-res", "blur",
                                  "shake", "flicker", "cut-inside"]
    public static let subjectTypes = ["airline", "aircraft", "airport", "person", "organisation", "place", "vehicle", "object"]
    public static let sureness = ["seen", "likely", "guess"]

    /// `value` if it is on `list`, else `fallback`.
    public static func pick(_ value: Any?, _ list: [String], or fallback: String) -> String {
        guard let s = (value as? String)?.lowercased().trimmingCharacters(in: .whitespaces), list.contains(s) else { return fallback }
        return s
    }
}

/// What a beat asks of a shot, in the shot language (docs/SHOT_LANGUAGE.md §5): the subjects it must show and those that
/// would be nice, spelled from the shared list (`ShotNames`), with a livery or era where it matters; the views, actions and
/// sizes that suit it, best first; the years it must be from; and what would spoil it. Written by the beats' visual
/// director for beats made from 0.17, carried to FindGood in the beat's meta, and matched against indexed shots there.
public struct ShotAsk: Codable, Equatable, Hashable, Sendable {
    public struct Subject: Codable, Equatable, Hashable, Sendable {
        public var type: String
        public var name: String
        /// A livery or brand era ("2023 livery"), when the beat needs that one.
        public var variant: String?
        /// The shot must show it; false: nice to have.
        public var must: Bool
        public init(type: String, name: String, variant: String? = nil, must: Bool = true) {
            self.type = type; self.name = name; self.variant = variant; self.must = must
        }
    }
    public struct Era: Codable, Equatable, Hashable, Sendable {
        public var from: Int
        public var to: Int
        public init(from: Int, to: Int) { self.from = from; self.to = to }
    }

    public var subjects: [Subject]
    public var views: [String]
    public var actions: [String]
    public var sizes: [String]
    public var era: Era?
    /// Problems or renders that rule a shot out ("captions", "cgi").
    public var avoid: [String]

    public init(subjects: [Subject] = [], views: [String] = [], actions: [String] = [], sizes: [String] = [], era: Era? = nil, avoid: [String] = []) {
        self.subjects = subjects; self.views = views; self.actions = actions; self.sizes = sizes; self.era = era; self.avoid = avoid
    }
}
