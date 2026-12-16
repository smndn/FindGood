import Foundation

// Research before the hunt (Simon, 2026-10-12): "each beat should get quite a deep analysis, like a full AI run on
// the topic. If we're saying in 2007 the CEO of X declared they would grow 10×, can we get a clip of him saying that,
// a general interview of him, or do we just go to a picture of a plane or one of our B-roll shots? It does take me
// quite a lot of context and research, so we need to give this to the model too."
//
// After the beats are made and directed, each footage beat is researched on the web, a few beats a call: what
// actually happened (who, when, where), the pictures that could carry it best first and where each likely is, leads
// found while looking, and the lookalikes to avoid. The research rides with the beat to FindGood in its meta (capped
// to Good Junk's 4096 characters beside the readings), where the finder reads it first; the found check reads what
// to avoid and the era; the judge reads the story. It never changes what a beat shows or wants.

extension Beat {
    /// What a researcher found out before the hunt (`BeatResearch`). Nil: not researched.
    public struct Research: Codable, Equatable, Sendable {
        /// One picture that could carry the beat, best first.
        public struct Picture: Codable, Equatable, Sendable {
            /// archive, interview, commercial, footage, photo, own, animation, map, chart or hold (as the model said it).
            public var kind: String
            /// What it shows: "Branson at the 2007 A380 order press conference, Paris Air Show".
            public var what: String
            /// Where it most likely is: "Reuters / AP archive, June 2007; Virgin's own YouTube".
            public var source: String?
            /// One or two short searches to find it.
            public var searches: [String]
            public init(kind: String, what: String, source: String? = nil, searches: [String] = []) {
                self.kind = kind; self.what = what; self.source = source; self.searches = searches
            }
        }
        /// A page or video found while researching that shows it.
        public struct Lead: Codable, Equatable, Sendable {
            public var url: String
            public var what: String
            public init(url: String, what: String) { self.url = url; self.what = what }
        }
        /// What actually happened, the facts the picture must respect.
        public var story: String
        /// The year or years the picture should come from, when it matters ("2007", "1971–1974").
        public var era: String?
        public var pictures: [Picture]
        public var leads: [Lead]
        /// Lookalikes that would make the picture wrong ("Virgin Australia, a different airline").
        public var avoid: [String]
        /// Researched as a beat to dig for (`Beat.Effort.dig`): deeper, its pictures from different directions. A beat
        /// moved to Dig in beat review after plainer research is researched again.
        public var dug: Bool?
        /// The countries whose news covered it, two-letter codes, most likely first ("IE"): FindGood searches inside their
        /// broadcasters' channels (Simon, 2026-10-17). Nil: not said.
        public var countries: [String]?
        public init(story: String, era: String? = nil, pictures: [Picture] = [], leads: [Lead] = [], avoid: [String] = [], dug: Bool? = nil,
                    countries: [String]? = nil) {
            self.story = story; self.era = era; self.pictures = pictures; self.leads = leads; self.avoid = avoid; self.dug = dug
            self.countries = countries
        }
    }
}

public enum BeatResearch {
    // MARK: The question

    // MARK: The answer

    // MARK: What the others read

    /// The research as the finder reads it, under a beat; nil when there is none.
    public static func finderLines(_ beat: Beat, indent: String = "  ") -> String? {
        guard let r = beat.research else { return nil }
        var lines = ["\(indent)research: \(r.story)" + (r.era.map { " (era: \($0))" } ?? "")]
        if !r.pictures.isEmpty {
            lines.append("\(indent)pictures that would carry it, best first:")
            for (index, p) in r.pictures.enumerated() {
                var line = "\(indent)  \(index + 1). \(p.kind): \(p.what)"
                if let source = p.source { line += " (likely at: \(source))" }
                if !p.searches.isEmpty { line += "; search: \(p.searches.joined(separator: " | "))" }
                lines.append(line)
            }
        }
        if !r.leads.isEmpty { lines.append("\(indent)leads to look at first: " + r.leads.map { $0.what.isEmpty ? $0.url : "\($0.url) (\($0.what))" }.joined(separator: " | ")) }
        if !r.avoid.isEmpty { lines.append("\(indent)avoid: " + r.avoid.joined(separator: "; ")) }
        return lines.joined(separator: "\n")
    }

    /// What the found check needs from it: the era and the lookalikes. Nil when neither.
    public static func checkLine(_ beat: Beat) -> String? {
        guard let r = beat.research else { return nil }
        var parts: [String] = []
        if let era = r.era { parts.append("the picture should be from \(era)") }
        if !r.avoid.isEmpty { parts.append("not to be confused with: " + r.avoid.joined(separator: "; ")) }
        return parts.isEmpty ? nil : "research says " + parts.joined(separator: "; ")
    }

    // MARK: Riding in meta

    /// The research trimmed to fit `budget` characters of JSON, dropping the least useful first: lead descriptions,
    /// then leads, then the third and fourth pictures, then searches, then the story's tail. Nil when even a short
    /// story won't fit.
    public static func fitted(_ research: Beat.Research, budget: Int) -> Beat.Research? {
        var r = research
        func size() -> Int { (try? JSONEncoder().encode(r).count) ?? .max }
        if size() <= budget { return r }
        r.leads = r.leads.map { .init(url: $0.url, what: String($0.what.prefix(60))) }
        if size() <= budget { return r }
        r.leads = Array(r.leads.prefix(1))
        if size() <= budget { return r }
        // A dug beat keeps three pictures, its directions (`dug`); the others two.
        r.pictures = Array(r.pictures.prefix(r.dug == true ? 3 : 2))
        if size() <= budget { return r }
        r.leads = []
        if size() <= budget { return r }
        r.pictures = r.pictures.map { .init(kind: $0.kind, what: String($0.what.prefix(120)), source: $0.source.map { String($0.prefix(60)) }, searches: Array($0.searches.prefix(1))) }
        if size() <= budget { return r }
        r.story = String(r.story.prefix(200))
        r.avoid = Array(r.avoid.prefix(1))
        return size() <= budget ? r : nil
    }
}
