import Foundation
import CutGoodCore

/// v8 beats hunted by their readings (docs/BEATS_V8.md item 6, docs/HUNT_RULES.md "Readings"): the
/// subject at a few widths, narrowest first ("Qantas A380", "Qantas", "Sydney airport"), each with
/// its own searches. The hunt looks reading by reading, and the best of each becomes an option
/// labelled with it, so a clip's alternatives mean different things. An `idea` reading is the
/// animation maker's, never hunted. A beat without readings hunts exactly as before.
public enum HuntReadings {
    public typealias Kind = Beat.Reading.Kind

    /// The readings a hunt looks for, narrowest first, one of each kind: literal, broader, context, as
    /// the beat orders them. Empty for a beat without readings (or with only an idea).
    public static func footage(_ beat: Beat) -> [Beat.Reading] {
        var seen = Set<Kind>()
        return (beat.readings ?? []).filter { reading in
            reading.kind != .idea && !reading.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && seen.insert(reading.kind).inserted
        }
    }

    /// The kinds a hunt looks for, narrowest first.
    public static func kinds(_ beat: Beat) -> [Kind] { footage(beat).map(\.kind) }

    /// A reading a found clip can be labelled with: literal, broader or context (never idea).
    public static func kind(_ text: String?) -> Kind? {
        guard let text, let kind = Kind(rawValue: text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()), kind != .idea else { return nil }
        return kind
    }

    /// The beat's searches, narrowest first, a reading at a time: each reading's first search, then
    /// each one's second, and so on. So the two YouTube searches a round makes cover the literal and
    /// the broader reading, not two ways of saying the literal. Each once.
    public static func queries(_ beat: Beat) -> [String] {
        let lists = footage(beat).map { reading in reading.queries.isEmpty ? [reading.subject] : reading.queries }
        var out: [String] = [], seen = Set<String>()
        for index in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where index < list.count {
                let query = list[index].trimmingCharacters(in: .whitespacesAndNewlines)
                if !query.isEmpty, seen.insert(query.lowercased()).inserted { out.append(query) }
            }
        }
        return out
    }

    /// The beat as one reading, for the free search over a library: it shows the reading's subject,
    /// searched by its words. Only the literal keeps the beat's must-match details and people: a
    /// broader or context picture needn't have them ("Qantas" is any Qantas aircraft).
    public static func probe(_ beat: Beat, _ reading: Beat.Reading) -> Beat {
        var probe = beat
        probe.see = ([reading.subject] + reading.queries).joined(separator: " ")
        probe.queries = reading.queries
        if reading.kind != .literal {
            probe.match = []
            probe.people = []
            probe.subject = nil
            // The ask is the literal picture's; a broader or context reading isn't held to its subjects.
            probe.ask = nil
        }
        return probe
    }

    /// Where a kind sits in the beat's order, 0 the narrowest; an unknown or missing kind sorts with
    /// the first (an option found before readings is taken as the beat's own picture).
    public static func rank(_ kind: Kind?, in kinds: [Kind]) -> Int {
        kind.flatMap { kinds.firstIndex(of: $0) } ?? 0
    }

    /// Good options per reading, with those of no known reading (or of a kind the beat doesn't have)
    /// counted for the first: `counted` in all, `tagged` those whose reading is known.
    public static func good(_ kinds: [Kind], counted: Int, tagged: [Kind: Int]) -> [Kind: Int] {
        guard let first = kinds.first else { return [:] }
        var good: [Kind: Int] = [:]
        for kind in kinds { good[kind] = tagged[kind] ?? 0 }
        good[first, default: 0] += max(0, counted - good.values.reduce(0, +))
        return good
    }

    /// How many good options each reading aims for (docs/HUNT_RULES.md, "Readings"). Simon hasn't settled
    /// it (2026-10-08), so it is one setting: CutGood's `overlay.hunt.readings` on this Mac, else `standard`.
    public enum Rule: String, CaseIterable, Sendable {
        /// The first reading that finds anything two good options, each other reading one: up to four.
        case varied
        /// Two in all: the first reading that finds anything one, the next reading that finds anything one.
        case two

        /// The rule when CutGood's setting is unset or unknown. Switching it is this one line.
        public static let standard: Rule = .varied
        public static let key = "overlay.hunt.readings"

        /// The rule set in `defaults` (CutGood's, where the other `overlay.hunt.*` keys live), else `standard`.
        public static func saved(_ defaults: UserDefaults?) -> Rule {
            (defaults?.string(forKey: key)).flatMap { Rule(rawValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) } ?? standard
        }
    }

    /// CutGood's settings on this Mac.
    private static let cutGood = UserDefaults(suiteName: "org.cutgood.mac")
    /// The rule a hunt uses: `overlay.hunt.readings`, else `Rule.standard`.
    public static var rule: Rule { Rule.saved(cutGood) }

    /// What each reading aims for. `varied` (Simon, 2026-10-08): the first reading that finds anything, two
    /// good options (`FindProject.goodEnough`); each other reading, its first good one. With three readings
    /// that is four, the hunt's cap. `two`: the first reading that finds anything one, and one more from the
    /// next reading that finds anything (until one does, the reading after the first); a beat with one
    /// reading aims for two of it. Before anything is found, the narrowest is taken as the first.
    public static func aims(_ kinds: [Kind], good: [Kind: Int], rule: Rule = HuntReadings.rule) -> [Kind: Int] {
        guard let first = kinds.first(where: { (good[$0] ?? 0) > 0 }) ?? kinds.first else { return [:] }
        switch rule {
        case .varied:
            return Dictionary(kinds.map { ($0, $0 == first ? FindProject.goodEnough : 1) }, uniquingKeysWith: { a, _ in a })
        case .two:
            var aims = Dictionary(kinds.map { ($0, 0) }, uniquingKeysWith: { a, _ in a })
            let rest = kinds.filter { $0 != first }
            let after = kinds.drop { $0 != first }.dropFirst()
            if let second = rest.first(where: { (good[$0] ?? 0) > 0 }) ?? after.first ?? rest.first {
                aims[first] = 1; aims[second] = 1
            } else {
                aims[first] = FindProject.goodEnough
            }
            return aims
        }
    }

    /// The done rule by readings: every reading has what it aims for.
    public static func done(_ kinds: [Kind], good: [Kind: Int], rule: Rule = HuntReadings.rule) -> Bool {
        guard !kinds.isEmpty else { return false }
        let aims = aims(kinds, good: good, rule: rule)
        return kinds.allSatisfy { (good[$0] ?? 0) >= (aims[$0] ?? 0) }
    }

    /// What each reading still wants, narrowest first, none for one that has its share.
    public static func wanted(_ kinds: [Kind], good: [Kind: Int], rule: Rule = HuntReadings.rule) -> [(kind: Kind, count: Int)] {
        let aims = aims(kinds, good: good, rule: rule)
        return kinds.compactMap { kind in
            let left = (aims[kind] ?? 0) - (good[kind] ?? 0)
            return left > 0 ? (kind, left) : nil
        }
    }

    /// Options in the order they are sent: each reading's share first (what it aims for, less what
    /// `have` already gives it, your own B-roll sent before), narrowest first, best first within a
    /// reading; then the rest as they were. So the room a beat has goes to different readings
    /// before a third of the same.
    public static func ordered<T>(_ items: [T], kinds: [Kind], have: [Kind: Int], counted: Int, rule: Rule = HuntReadings.rule,
                                  reading: (T) -> Kind?) -> [T] {
        guard !kinds.isEmpty else { return items }
        var good = HuntReadings.good(kinds, counted: counted, tagged: have)
        // What the options themselves would add decides which reading counts as the first to find anything.
        for item in items { good[kinds[rank(reading(item), in: kinds)], default: 0] += 1 }
        let aims = aims(kinds, good: good, rule: rule)
        let had = HuntReadings.good(kinds, counted: counted, tagged: have)
        var first: [Int] = []
        for kind in kinds {
            let share = max(0, (aims[kind] ?? 0) - (had[kind] ?? 0))
            first += items.indices.filter { kinds[rank(reading(items[$0]), in: kinds)] == kind }.prefix(share)
        }
        let taken = Set(first)
        return first.map { items[$0] } + items.indices.filter { !taken.contains($0) }.map { items[$0] }
    }

    /// The free search's hits for each reading, narrowest first, made into one shortlist of `size`:
    /// each reading gets its fair share (at least two) in turn, then what's left fills up in the same
    /// order. Each clip is labelled with the narrowest reading that found it.
    public static func merged(_ lists: [(kind: Kind, hits: [SearchHit])], size: Int) -> (hits: [SearchHit], readings: [String: Kind]) {
        guard !lists.isEmpty else { return ([], [:]) }
        let share = max(2, size / lists.count)
        var hits: [SearchHit] = [], readings: [String: Kind] = [:]
        func take(_ hit: SearchHit, _ kind: Kind) {
            guard hits.count < size, readings[hit.record.id] == nil else { return }
            readings[hit.record.id] = kind
            hits.append(hit)
        }
        for list in lists {
            var added = 0
            for hit in list.hits where added < share && readings[hit.record.id] == nil && hits.count < size {
                take(hit, list.kind); added += 1
            }
        }
        for list in lists { for hit in list.hits { take(hit, list.kind) } }
        // A clip another reading found first is still the narrowest's: relabel by order.
        for list in lists.reversed() { for hit in list.hits where readings[hit.record.id] != nil { readings[hit.record.id] = list.kind } }
        return (hits, readings)
    }

    /// The readings as a prompt gives them, one line each under the beat:
    /// `- literal: Qantas A380 · searches: qantas a380 | qantas superjumbo`. Nil without readings.
    public static func lines(_ beat: Beat, indent: String = "  ") -> String? {
        let list = footage(beat)
        guard !list.isEmpty else { return nil }
        return list.map { reading in
            "\(indent)- \(reading.kind.rawValue): \(reading.subject)" + (reading.queries.isEmpty ? "" : " · searches: \(reading.queries.joined(separator: " | "))")
        }.joined(separator: "\n")
    }
}
