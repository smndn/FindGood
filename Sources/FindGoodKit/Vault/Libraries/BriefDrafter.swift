import Foundation
import CutGoodCore
import CutGoodShots

/// What a library's plain words ("Aircraft type and airline, the airport, cabin class") make: a brief whose facets
/// become its filters, what the words named that FindGood works out anyway, and which facets are new.
public struct BriefDraft: Equatable, Sendable {
    public var brief: Brief
    /// Basics the words named (`BriefBasic.title`: "Date", "Camera"): always worked out, so no facet was made.
    public var basics: [String]
    /// Keys of facets made from words no preset knows; their hints are plain and may want a line of their own.
    public var newFacets: [String]

    public init(brief: Brief, basics: [String] = [], newFacets: [String] = []) {
        self.brief = brief; self.basics = basics; self.newFacets = newFacets
    }
}

/// Turns a library's plain words into a `Brief`, on this Mac, with no AI: each phrase is matched to a facet its
/// preset knows (then one any preset knows), to a basic, or else made into a new free-text facet. `BriefRefiner`
/// can then ask the AI to sharpen the hints; it never has to.
public enum BriefDrafter {
    /// "Aircraft type and airline, the airport; cabin class" → ["Aircraft type", "airline", "the airport", "cabin class"].
    /// "or" stays inside a phrase ("place or park" is one thing).
    public static func phrases(_ words: String) -> [String] {
        var text = words.replacingOccurrences(of: "\n", with: ",")
        for separator in [";", " and ", " & ", " + ", " / ", ". ", "|", " plus ", " also "] {
            text = text.replacingOccurrences(of: separator, with: ",", options: .caseInsensitive)
        }
        return text.split(separator: ",").map { phrase in
            var p = phrase.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ".:!?\"“”")))
            for lead in ["and ", "also ", "plus "] where p.lowercased().hasPrefix(lead) { p = String(p.dropFirst(lead.count)) }
            if p.lowercased().hasSuffix(" etc") { p = String(p.dropLast(4)) }
            return p.trimmingCharacters(in: .whitespaces)
        }
        .filter { !$0.isEmpty && !["etc", "etc.", "and so on"].contains($0.lowercased()) }
    }

    public static func draft(words: String, preset id: BriefPreset.ID = .general) -> BriefDraft {
        let preset = BriefPresets.preset(id)
        var known: [String] = [], made: [Brief.Facet] = [], basics: [String] = [], newPhrases: [String] = []
        var borrowed: [Brief.Facet] = []
        for phrase in phrases(words) {
            switch match(phrase, preset: preset) {
            case .facet(let key):
                if !known.contains(key) { known.append(key) }
            case .borrowed(let facet):
                if !borrowed.contains(where: { $0.key == facet.key }) && !preset.facets.contains(where: { $0.key == facet.key }) {
                    borrowed.append(facet)
                }
            case .basic(let title):
                if !basics.contains(title) { basics.append(title) }
            case .new(let facet):
                let taken = Set(preset.facets.map(\.key) + borrowed.map(\.key) + made.map(\.key))
                var facet = facet
                var n = 2
                while taken.contains(facet.key) { facet.key = Self.key(phrase) + "_\(n)"; n += 1 }
                // The same words twice make one facet.
                if !made.contains(where: { $0.title.lowercased() == facet.title.lowercased() }) {
                    made.append(facet); newPhrases.append(phrase)
                }
            }
        }
        // Facets the preset knows keep the preset's order, so the same words always make the same brief (and the
        // same brief id: clips aren't read again for a reordering). Borrowed and new ones follow, as written.
        let facets = preset.facets.filter { known.contains($0.key) } + borrowed + made
        let extra = borrowed.map(\.title) + newPhrases
        var text = preset.id == .aviation ? Brief.aviation.text : preset.text
        if !extra.isEmpty { text += "\nAlso look out for: " + extra.joined(separator: ", ") + "." }
        let name = preset.id == .aviation ? Brief.aviation.name : preset.title
        return BriefDraft(brief: Brief(name: name, text: text, facets: facets), basics: basics, newFacets: made.map(\.key))
    }

    /// A brief back into words, for editing an existing library's: its facets' titles, in order.
    public static func words(for brief: Brief) -> String {
        guard let first = brief.facets.first else { return "" }
        return ([first.title] + brief.facets.dropFirst().map { $0.title.lowercased() }).joined(separator: ", ")
    }

    // MARK: - Matching

    enum Match: Equatable { case facet(String), borrowed(Brief.Facet), basic(String), new(Brief.Facet) }

    static func match(_ phrase: String, preset: BriefPreset) -> Match {
        let plain = normalise(phrase)
        let bare = stripFillers(plain)
        let forms = Array(Set([plain, bare])).filter { !$0.isEmpty }
        // 1. Exactly a name the preset knows, 2. a basic, 3. a name another preset knows.
        if let key = exact(forms, in: preset) { return .facet(key) }
        if let basic = BriefBasic.all.first(where: { b in forms.contains { basicNames(b).contains($0) } }) {
            return .basic(basic.title)
        }
        for other in BriefPresets.all where other.id != preset.id {
            if let key = exact(forms, in: other), let facet = other.facets.first(where: { $0.key == key }) {
                return preset.facets.contains(where: { $0.key == key }) ? .facet(key) : .borrowed(facet)
            }
        }
        // 4. Contains a name the preset knows as whole words ("the airline's livery" → Airline), the longest first.
        if let key = containing(bare, in: preset) { return .facet(key) }
        if let basic = BriefBasic.all.first(where: { b in basicNames(b).contains { contains(bare, $0) } }) { return .basic(basic.title) }
        for other in BriefPresets.all where other.id != preset.id {
            if let key = containing(bare, in: other), let facet = other.facets.first(where: { $0.key == key }) {
                return preset.facets.contains(where: { $0.key == key }) ? .facet(key) : .borrowed(facet)
            }
        }
        return .new(newFacet(phrase))
    }

    /// Every name a facet goes by in a preset: its synonyms, its title and its key in words.
    static func names(_ facet: Brief.Facet, in preset: BriefPreset) -> [String] {
        ((preset.synonyms[facet.key] ?? []) + [facet.title, facet.key.replacingOccurrences(of: "_", with: " ")]).map(normalise)
    }

    static func basicNames(_ basic: BriefBasic) -> [String] { (basic.words + [basic.title]).map(normalise) }

    static func exact(_ forms: [String], in preset: BriefPreset) -> String? {
        preset.facets.first { facet in names(facet, in: preset).contains { forms.contains($0) } }?.key
    }

    static func containing(_ phrase: String, in preset: BriefPreset) -> String? {
        var best: (key: String, length: Int)?
        for facet in preset.facets {
            for name in names(facet, in: preset) where contains(phrase, name) && name.count > (best?.length ?? 0) {
                best = (facet.key, name.count)
            }
        }
        return best?.key
    }

    /// Whether `phrase` has `name` in it as whole words.
    static func contains(_ phrase: String, _ name: String) -> Bool {
        guard !name.isEmpty, phrase.count >= name.count else { return false }
        return (" " + phrase + " ").contains(" " + name + " ")
    }

    /// Lowercase, possessives and plurals of the last word left alone, punctuation gone, single spaces.
    static func normalise(_ phrase: String) -> String {
        let lowered = phrase.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "'s ", with: " ")
        let kept = lowered.map { $0.isLetter || $0.isNumber || $0 == "'" || $0 == "-" ? $0 : " " }
        var text = String(kept).split(separator: " ").joined(separator: " ")
        if text.hasSuffix("'s") { text = String(text.dropLast(2)) }
        return text
    }

    static let fillers = ["the ", "a ", "an ", "any ", "its ", "their ", "which ", "what ", "whose ", "every ", "each ", "name the ", "names of ", "name of "]

    static func stripFillers(_ text: String) -> String {
        var text = text
        var changed = true
        while changed {
            changed = false
            for filler in fillers.sorted(by: { $0.count > $1.count }) where text.hasPrefix(filler) {
                text = String(text.dropFirst(filler.count)); changed = true
            }
        }
        return text
    }

    /// `snake_case` from words: ascii letters and digits, at most four words.
    static func key(_ phrase: String) -> String {
        let words = stripFillers(normalise(phrase))
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "en"))
            .split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
            .prefix(4)
        let key = words.joined(separator: "_")
        return key.isEmpty ? "facet" : key
    }

    static func newFacet(_ phrase: String) -> Brief.Facet {
        let bare = stripFillers(normalise(phrase))
        let original = phrase.trimmingCharacters(in: .whitespaces)
        // The title keeps the person's own spelling, minus a leading "the".
        var title = original
        for filler in fillers where title.lowercased().hasPrefix(filler) { title = String(title.dropFirst(filler.count)) }
        title = title.prefix(1).uppercased() + title.dropFirst()
        return Brief.Facet(key(phrase), title, "\(bare) shown or named in the clip, in its usual English name. Empty rather than a guess")
    }
}

/// The optional second pass: the AI reads the plain words and the local draft and sharpens each facet's hint (and,
/// where a short list fits, its values). Never needed; never called in tests (`parse` is what's tested).
public enum BriefRefiner {
    public static func task(words: String, draft: BriefDraft, library: String) -> CodexTask<[Brief.Facet]> {
        let current = draft.brief.facets.map { facet -> [String: Any] in
            var object: [String: Any] = ["key": facet.key, "title": facet.title, "hint": facet.hint]
            if let values = facet.values { object["values"] = values }
            return object
        }
        let json = (try? JSONSerialization.data(withJSONObject: current, options: [.sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let basics = BriefBasic.all.map(\.title).joined(separator: ", ")
        let prompt = """
        A video library called "\(library)" is being set up. Its owner said what FindGood should look out for in every clip:
        "\(words)"
        From those words, a first draft of the lists the AI fills for each clip (each becomes a filter in the app):
        \(json)
        Improve the draft. Keep the owner's meaning and order; keep each key unless it is wrong. For each list write a one-line \
        hint the way a careful picture editor would brief an assistant: what goes in it, how to name things (with two or three \
        examples), and "Empty rather than a guess" where guessing would mislead. Give `values` only when a short fixed set of \
        answers fits (at most 12, lowercase-with-dashes). Leave out anything FindGood already works out for every clip: \(basics).
        """
        let schema = """
        {"type":"object","required":["facets"],"properties":{"facets":{"type":"array","items":{"type":"object","required":["key","title","hint"],\
        "properties":{"key":{"type":"string"},"title":{"type":"string"},"hint":{"type":"string"},"values":{"type":["array","null"],"items":{"type":"string"}}}}}}}
        """
        return CodexTask(prompt: prompt, schema: schema) { text in try parse(text) }
    }

    /// The reply's facets, cleaned: snake_case keys, no basics, no duplicates, at most 16.
    public static func parse(_ text: String) throws -> [Brief.Facet] {
        guard let object = try CodexVision.extractJSON(text) as? [String: Any], let list = object["facets"] as? [[String: Any]] else {
            throw CodexVisionError.invalidReply("the reply had no facets list")
        }
        let basicWords = Set(BriefBasic.all.flatMap { $0.words + [$0.title.lowercased()] })
        var facets: [Brief.Facet] = []
        for item in list {
            guard let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespaces), !title.isEmpty,
                  let hint = (item["hint"] as? String)?.trimmingCharacters(in: .whitespaces), !hint.isEmpty else { continue }
            let key = BriefDrafter.key((item["key"] as? String).map { $0.replacingOccurrences(of: "_", with: " ") } ?? title)
            guard !basicWords.contains(title.lowercased()), !facets.contains(where: { $0.key == key }) else { continue }
            let values = (item["values"] as? [String])?.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            facets.append(Brief.Facet(key, title, hint, values: values?.isEmpty == false ? Array(values!.prefix(12)) : nil))
        }
        guard !facets.isEmpty else { throw CodexVisionError.invalidReply("the reply's facets list was empty") }
        return Array(facets.prefix(16))
    }

    /// The draft with the AI's facets in place of its own; the text and basics stay.
    public static func refine(_ draft: BriefDraft, words: String, library: String, ai: some ShotAI) async throws -> BriefDraft {
        let (facets, _) = try await ai.perform(task(words: words, draft: draft, library: library))
        var refined = draft
        refined.brief.facets = facets
        refined.newFacets = facets.map(\.key).filter { key in !BriefPresets.all.contains { $0.facets.contains { $0.key == key } } }
        return refined
    }
}
