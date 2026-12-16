import Foundation

/// Finds editorial scenes and alternative takes from the original transcripts. Word indices
/// refer to `Clip.words`, before any silence, filler or retake removal.
public enum SceneAnalysis {
    public struct Part: Codable, Equatable, Sendable {
        public var clipID: String
        public var firstWord: Int
        public var lastWord: Int
    }
    public struct Scene: Codable, Equatable, Sendable {
        /// Common title shared by alternative takes, e.g. "Economy Plus pricing".
        public var title: String
        /// Distinct attempt identifier inside one response; equal identifiers join a continuation.
        public var takeKey: String
        /// First scene in a batch continues the preceding batch's final performance.
        public var continuesPrevious: Bool
        public var parts: [Part]
        /// The editor's pick among the takes sharing this title: it plays until you choose another.
        public var preferred: Bool
        enum CodingKeys: String, CodingKey { case title, takeKey, parts, continuesPrevious, preferred }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = try c.decode(String.self, forKey: .title)
            takeKey = try c.decode(String.self, forKey: .takeKey)
            parts = try c.decode([Part].self, forKey: .parts)
            continuesPrevious = try c.decodeIfPresent(Bool.self, forKey: .continuesPrevious) ?? false
            preferred = try c.decodeIfPresent(Bool.self, forKey: .preferred) ?? false
        }
        /// `preferred` only when set, so a scene without a pick is written as before.
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(title, forKey: .title)
            try c.encode(takeKey, forKey: .takeKey)
            try c.encode(parts, forKey: .parts)
            try c.encode(continuesPrevious, forKey: .continuesPrevious)
            if preferred { try c.encode(true, forKey: .preferred) }
        }
    }
}
