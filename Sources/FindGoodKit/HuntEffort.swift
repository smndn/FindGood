import Foundation
import CutGoodCore

// How hard to look (docs/HUNT_RULES.md, "How hard to look"; Simon, 2026-10-17: "there are certain beats that will take
// literally 3 minutes to find and then some that take like 20 minutes"). CutGood sends each beat's effort in its meta
// (`Beat.effort`): the AI's guess from how hard the picture is to find, as Simon left it on the beats page. Normal is the
// hunt as it always was.
//
// - Quick (your own B-roll or the found library has it): CutGood doesn't research it; the web only when your own and the
//   found library have nothing, one round, no backup photos beside its footage.
// - Dig (worth twenty minutes): the real thing only, never a substitute ("they'll be bad options"): no fallback or
//   general rung, no broader or context reading, no early drop for a rare beat. More searches a round, one each down the
//   research's roads first, more proposals, and a round more; it aims for eight good options, two from each direction
//   (a kind of footage: him interviewed, the news, the subject's own film) and is sent them in that order. Your own
//   B-roll's unchecked or loose clips don't pad it. When nothing real turns up it is reported as found nothing, with
//   what it tried, and CutGood leaves it empty for Simon instead of animating it.
public enum HuntEffort {
    /// Good options a dig beat aims for while the rounds go on: two from each of four directions (Simon, 2026-10-17: "for
    /// harder beats… we want a lot more of the clips").
    public static let digGood = 8
    /// The most a dig beat is ever sent (others: the hunt's `total`).
    public static let digTotal = 8
    /// A direction's share of a dig beat's first options.
    public static let perDirection = 2
    /// YouTube searches a dig beat gets a round (others: `FindRun.searchesPerRound`).
    public static let digSearches = 5
    /// Proposals the finder may make for a dig beat (others: `Hunter.perBeat`).
    public static let digProposals = 8
    /// Rounds a hunt with a dig beat adds after its usual ones, for its dig beats only.
    public static let extraRounds = 1

    public static func effort(_ beat: Beat?) -> Beat.Effort { beat?.effort ?? .normal }

    /// The hunt's copy of a beat as its effort asks: a dig beat keeps only its real subject (its literal readings, no
    /// fallback or general rung, no findability to drop on early). Any other beat as it is.
    public static func prepared(_ beat: Beat) -> Beat {
        guard beat.effort == .dig else { return beat }
        var out = beat
        out.fallback = nil
        out.general = nil
        out.findability = nil
        if let readings = beat.readings {
            let literal = readings.filter { $0.kind == .literal }
            // With no literal reading, the beat's own show and searches are the subject (not a wider one).
            out.readings = literal.isEmpty ? nil : literal + readings.filter { $0.kind == .idea }
        }
        return out
    }

    /// The most a beat is ever sent and counted: a dig beat's eight, else the hunt's `total`.
    public static func total(_ beat: Beat?, _ total: Int) -> Int { effort(beat) == .dig ? max(total, digTotal) : total }

    /// The proposals the finder may make for a beat.
    public static func proposals(_ beat: Beat?) -> Int { effort(beat) == .dig ? digProposals : Hunter.perBeat }

    /// A dig beat's options in the order they go: each direction's first, then each one's second (`perDirection`), then
    /// the rest as they were. So its room goes to different kinds of footage before a third of one. `kind` names an
    /// option's direction.
    public static func directions<T>(_ items: [T], kind: (T) -> String) -> [T] {
        var taken: [String: Int] = [:], first: [Int] = []
        for pass in 0..<perDirection {
            for (index, item) in items.enumerated() where !first.contains(index) {
                let direction = kind(item)
                guard taken[direction, default: 0] == pass else { continue }
                taken[direction] = pass + 1
                first.append(index)
            }
        }
        let chosen = Set(first)
        return first.map { items[$0] } + items.indices.filter { !chosen.contains($0) }.map { items[$0] }
    }

    /// A dig beat's research searches one road at a time: each picture of footage's first search, then each one's
    /// second, so a round goes down every direction the researcher saw. Any other beat's, best picture first.
    public static func researchSearches(_ beat: Beat) -> [String] {
        guard beat.effort == .dig else { return FindProject.researchSearches(beat) }
        let roads = (beat.research?.pictures ?? []).filter { FindProject.researchFootage.contains($0.kind.lowercased()) }.map { picture in
            picture.searches.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        var out: [String] = []
        for step in 0..<(roads.map(\.count).max() ?? 0) {
            for road in roads where step < road.count { out.append(road[step]) }
        }
        return out
    }

    /// FindGood's note for a dig beat it found nothing real for: what it tried, within `GJGaveUp`'s 200 characters.
    static func nothingNote(tried: [String]) -> String {
        let head = "Dug through every round and found nothing real."
        let searches = tried.filter { !$0.contains(": ") }.suffix(4)
        guard !searches.isEmpty else { return head }
        var note = head + " Tried: " + searches.joined(separator: " | ")
        if note.count > 200 { note = String(note.prefix(199)) + "…" }
        return note
    }
}
