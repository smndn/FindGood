import Foundation

public enum CoreError: LocalizedError {
    case invalid(String)
    public var errorDescription: String? { if case let .invalid(message) = self { return message }; return nil }
}

public enum Contract {
    public static let maxSafeInteger: Int64 = 9_007_199_254_740_991
    public static func identifier(_ value: String) -> Bool {
        value.range(of: "^[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}$", options: .regularExpression) != nil
    }
    public static func hash(_ value: String) -> Bool {
        value.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil
    }
    public static func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw CoreError.invalid(message) }
    }
    /// Decode known v1 fields strictly; silently dropping future operations could corrupt audio.
    static func keys(_ decoder: Decoder, allowed: Set<String>) throws {
        let container = try decoder.container(keyedBy: AnyKey.self)
        try require(Set(container.allKeys.map(\.stringValue)).isSubset(of: allowed), "Unsupported document fields.")
    }
    struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }
}

public struct SourceRange: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var assetId: String
    public var sourceSha256: String
    public var sourceDurationUs: Int64
    public var startUs: Int64
    public var endUs: Int64
    public var transcriptId: String?
    public var transcriptSha256: String?
    public var correctionRevision: Int64?
    public init(id: String = UUID().uuidString, assetId: String, sourceSha256: String, sourceDurationUs: Int64,
                startUs: Int64, endUs: Int64, transcriptId: String? = nil, transcriptSha256: String? = nil, correctionRevision: Int64? = nil) {
        self.id = id; self.assetId = assetId; self.sourceSha256 = sourceSha256; self.sourceDurationUs = sourceDurationUs
        self.startUs = startUs; self.endUs = endUs; self.transcriptId = transcriptId
        self.transcriptSha256 = transcriptSha256; self.correctionRevision = correctionRevision
    }
    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, assetId, sourceSha256, sourceDurationUs, startUs, endUs, transcriptId, transcriptSha256, correctionRevision
    }
    public init(from decoder: Decoder) throws {
        try Contract.keys(decoder, allowed: Set(CodingKeys.allCases.map(\.rawValue)))
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id); assetId = try c.decode(String.self, forKey: .assetId)
        sourceSha256 = try c.decode(String.self, forKey: .sourceSha256)
        sourceDurationUs = try c.decode(Int64.self, forKey: .sourceDurationUs)
        startUs = try c.decode(Int64.self, forKey: .startUs); endUs = try c.decode(Int64.self, forKey: .endUs)
        transcriptId = try c.decodeIfPresent(String.self, forKey: .transcriptId)
        transcriptSha256 = try c.decodeIfPresent(String.self, forKey: .transcriptSha256)
        correctionRevision = try c.decodeIfPresent(Int64.self, forKey: .correctionRevision)
        try validate()
    }
    public func validate() throws {
        try Contract.require(Contract.identifier(id) && Contract.identifier(assetId) && Contract.hash(sourceSha256), "Invalid source identity.")
        try Contract.require(sourceDurationUs > 0 && sourceDurationUs <= Contract.maxSafeInteger && startUs >= 0 && startUs < endUs && endUs <= sourceDurationUs, "Invalid source bounds.")
        try Contract.require((transcriptId == nil) == (transcriptSha256 == nil), "Incomplete transcript identity.")
        if let transcriptId { try Contract.require(Contract.identifier(transcriptId), "Invalid transcript ID.") }
        if let transcriptSha256 { try Contract.require(Contract.hash(transcriptSha256), "Invalid transcript hash.") }
        if let correctionRevision { try Contract.require(transcriptId != nil && correctionRevision > 0 && correctionRevision <= Contract.maxSafeInteger, "Invalid correction revision.") }
    }
}

public struct EditDocument: Codable, Equatable, Sendable {
    /// The edit contract's cap (`edit-v1`, `tests/conformance/edit-v1.json`): the most ranges one
    /// take's edit may hold, as the API, the iPhone and every stored edit document read it.
    public static let contractRangeLimit = 500
    public var schemaVersion = "cutgood.engine.edit.v1"
    public var ranges: [SourceRange]
    /// The most ranges `validate()` allows: the contract's cap, except in a Cutting Room cut's
    /// combined document (`CutAssembly.combinedDocument()`), which is derived for playback and
    /// the handoff and is never stored or sent as an edit. Not encoded: a decoded document always
    /// has the contract's cap, and encoding always checks it.
    public var rangeLimit = EditDocument.contractRangeLimit
    public init(ranges: [SourceRange]) { self.ranges = ranges }
    public init(ranges: [SourceRange], rangeLimit: Int) { self.ranges = ranges; self.rangeLimit = rangeLimit }
    /// The same edit, whatever its cap.
    public static func == (a: EditDocument, b: EditDocument) -> Bool { a.schemaVersion == b.schemaVersion && a.ranges == b.ranges }
    enum CodingKeys: String, CodingKey { case schemaVersion, ranges, settings }
    public init(from decoder: Decoder) throws {
        try Contract.keys(decoder, allowed: ["schemaVersion", "ranges", "settings"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(String.self, forKey: .schemaVersion)
        ranges = try c.decode([SourceRange].self, forKey: .ranges)
        if c.contains(.settings) {
            let settings = try c.decode([String: JSONValue].self, forKey: .settings)
            try Contract.require(settings.isEmpty, "Rendering settings are not supported by edit v1.")
        }
        try validate()
    }
    public func encode(to encoder: Encoder) throws {
        try validate(rangeLimit: Self.contractRangeLimit)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion); try c.encode(ranges, forKey: .ranges)
    }
    public func validate() throws { try validate(rangeLimit: rangeLimit) }
    /// Every check of the contract, with `rangeLimit` in place of the document's own cap.
    public func validate(rangeLimit: Int) throws {
        try Contract.require(schemaVersion == "cutgood.engine.edit.v1", "Unsupported edit version.")
        try Contract.require(ranges.count <= rangeLimit && Set(ranges.map(\.id)).count == ranges.count, "Too many clips or duplicate clip IDs.")
        var total: Int64 = 0
        for range in ranges {
            try range.validate()
            let duration = range.endUs - range.startUs
            try Contract.require(total <= Contract.maxSafeInteger - duration, "Edit duration overflow.")
            total += duration
        }
    }
    public var durationUs: Int64 { ranges.reduce(0) { $0 + $1.endUs - $1.startUs } }
    /// Cut a source interval from all occurrences of that source. Existing transcript pins never move.
    public func removing(assetId: String, interval: TimeIntervalUs) throws -> EditDocument {
        try validate(); try interval.validate()
        var result: [SourceRange] = []
        for range in ranges {
            guard range.assetId == assetId, interval.startUs < range.endUs, interval.endUs > range.startUs else { result.append(range); continue }
            let cut = TimeIntervalUs(startUs: max(range.startUs, interval.startUs), endUs: min(range.endUs, interval.endUs))
            result += try Self.cutSourceRange(range, cuts: [cut]).ranges.map { range in
                var copy = range; copy.id = UUID().uuidString; return copy
            }
        }
        let document = EditDocument(ranges: result); try document.validate(); return document
    }
    /// A wordless kept piece this short, with a cut on each side, is only the gap between two cuts.
    public static let sliverLimitUs: Int64 = 2_000_000

    /// Every sliver of `assetId` dropped, wherever it is: a kept piece at most `limitUs` long, with
    /// a cut on each side, holding no word of `words` (more than half of a word in it counts).
    /// The AI cut strikes words, and two strikes a few words apart leave what lies between them:
    /// a breath, a click, the tail of a cut word, a sound the transcript gave no word. A piece
    /// that holds sound is a sliver too: what a sliver holds is heard as a blip between two joins.
    /// Audio events (a `[missed speech]` mark, a "(breath)") are sounds, not words: one left
    /// alone between two cuts is the rest of an attempt the cut took out. Before the first word
    /// and after the last, a wordless piece with a cut on its inner side is a sliver too: a blip
    /// before the read starts, or after it ends. The last piece left always stays.
    public func droppingSlivers(assetId: String, words: [TranscriptWord], limitUs: Int64 = sliverLimitUs) throws -> EditDocument {
        try validate()
        let spoken = Self.spokenIntervals(words, countingSounds: false)
        let order = order(of: assetId)
        return try dropping(Set(order.indices.filter { isSliver(at: $0, in: order, spoken: spoken, limitUs: limitUs, ends: true) }.map { order[$0] }))
    }

    /// The indices of `assetId`'s ranges, in source order.
    func order(of assetId: String) -> [Int] {
        ranges.indices.filter { ranges[$0].assetId == assetId }.sorted { ranges[$0].startUs < ranges[$1].startUs }
    }

    /// The timed words, not spacing, as source intervals; audio events too when `countingSounds`.
    static func spokenIntervals(_ words: [TranscriptWord], countingSounds: Bool) -> [(Int64, Int64)] {
        words.compactMap { word -> (Int64, Int64)? in
            guard !word.isSpacing, countingSounds || word.type != "audio_event", let s = word.startUs, let e = word.endUs, e > s else { return nil }
            return (s, e)
        }
    }

    /// The `k`th piece of `order` is a sliver: a cut each side, at most `limitUs`, and no word with
    /// more than half of it inside. The first and last pieces only when `ends`, with a cut on their
    /// inner side, and no word before (the first) or after (the last) them either.
    func isSliver(at k: Int, in order: [Int], spoken: [(Int64, Int64)], limitUs: Int64, ends: Bool = false) -> Bool {
        guard order.count > 1, ends || (k > 0 && k + 1 < order.count) else { return false }
        let range = ranges[order[k]]
        guard range.endUs - range.startUs <= limitUs else { return false }
        if k > 0 { guard ranges[order[k - 1]].endUs < range.startUs else { return false } }
        else { guard !spoken.contains(where: { $0.0 < range.startUs }) else { return false } }
        if k + 1 < order.count { guard ranges[order[k + 1]].startUs > range.endUs else { return false } }
        else { guard !spoken.contains(where: { $0.1 > range.endUs }) else { return false } }
        return !spoken.contains { s, e in min(e, range.endUs) - max(s, range.startUs) > (e - s) / 2 }
    }

    /// Without the ranges at `indices`; unchanged when that is none of them or all of them.
    func dropping(_ indices: Set<Int>) throws -> EditDocument {
        guard !indices.isEmpty, indices.count < ranges.count else { return self }
        var document = self
        document.ranges = ranges.enumerated().filter { !indices.contains($0.offset) }.map(\.element)
        try document.validate()
        return document
    }
    /// Phrase cuts from timed word IDs. Consecutive selected words share one source
    /// interval so the unspoken gap between them cannot survive as its own clip.
    /// Untimed tokens do not split a phrase; an unselected timed word does.
    public func removing(wordIDs: Set<String>, from words: [TranscriptWord]) throws -> EditDocument {
        try validate()
        try Contract.require(!wordIDs.isEmpty && Set(wordIDs).count == wordIDs.count, "Choose distinct proposed words before applying cuts.")
        try Contract.require(!ranges.isEmpty, "This edit is empty.")
        try Contract.require(Set(words.map(\.id)).count == words.count, "AI cuts require uniquely identified transcript words.")
        let lookup = Dictionary(uniqueKeysWithValues: words.map { ($0.id, $0) })
        for id in wordIDs {
            guard let word = lookup[id], word.startUs != nil, word.endUs != nil else {
                throw CoreError.invalid("The AI proposal references an unknown or untimed word. Nothing was applied.")
            }
        }
        var document = self
        for phrase in Self.wordPhrases(wordIDs: wordIDs, in: words) {
            document = try document.removing(assetId: ranges[0].assetId, interval: phrase)
        }
        try document.validate()
        return document
    }
    static func wordPhrases(wordIDs: Set<String>, in words: [TranscriptWord]) -> [TimeIntervalUs] {
        var phrases: [TimeIntervalUs] = []
        var current: TimeIntervalUs?
        var grouping = false
        for word in words {
            let selected = wordIDs.contains(word.id)
            if selected, let start = word.startUs, let end = word.endUs {
                if grouping, let phrase = current {
                    current = TimeIntervalUs(startUs: phrase.startUs, endUs: end)
                } else {
                    current = TimeIntervalUs(startUs: start, endUs: end)
                }
                grouping = true
            } else if word.startUs != nil, word.endUs != nil {
                if let phrase = current { phrases.append(phrase); current = nil }
                grouping = false
            }
        }
        if let phrase = current { phrases.append(phrase) }
        return phrases
    }
    public static func cutSourceRange(_ range: SourceRange, cuts: [TimeIntervalUs]) throws -> EditDocument {
        try range.validate(); var cursor = range.startUs; var result: [SourceRange] = []
        for cut in cuts.sorted(by: { $0.startUs < $1.startUs }) {
            try cut.validate()
            try Contract.require(cut.startUs >= cursor && cut.endUs <= range.endUs, "Invalid or overlapping cut.")
            if cursor < cut.startUs { var clip = range; clip.id = "cut-\(result.count)"; clip.startUs = cursor; clip.endUs = cut.startUs; result.append(clip) }
            cursor = cut.endUs
        }
        if cursor < range.endUs { var clip = range; clip.id = "cut-\(result.count)"; clip.startUs = cursor; result.append(clip) }
        let document = EditDocument(ranges: result); try document.validate(); return document
    }
}
public struct TimeIntervalUs: Codable, Equatable, Sendable {
    public var startUs: Int64
    public var endUs: Int64
    public init(startUs: Int64, endUs: Int64) { self.startUs = startUs; self.endUs = endUs }
    public func validate() throws { try Contract.require(startUs >= 0 && endUs > startUs && endUs <= Contract.maxSafeInteger, "Choose a nonempty, bounded time range.") }
}
