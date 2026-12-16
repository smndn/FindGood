import CutGoodCore
import Foundation

/// A beat's ask matched against described shots (docs/SHOT_LANGUAGE.md §5): hard rules first (every must-subject shown,
/// through the shared names' families and links, its livery when asked, the years when asked, nothing it avoids), then a
/// score (views, actions, sizes and nice subjects it wants, how sure the describer was, how good it looks). Runs before
/// the keyword search wherever FindGood searches its own libraries for a beat (`FindRun.ownFootage`).
public enum ShotMatch {
    /// The shot's score for `ask`; nil when it breaks a hard rule.
    public static func score(_ shot: ShotIndex.Shot, ask: ShotAsk, names: ShotNames) -> Double? {
        guard shot.isBroll, !shot.codeUnusable, shot.sameAs == nil, let about = shot.about else { return nil }
        var score = 0.0
        for wanted in ask.subjects {
            let best = about.subjects.compactMap { shown -> Double? in
                guard shown.sure != "guess" || !wanted.must else { return nil }
                let sure = shown.sure == "seen" ? 1.0 : 0.7
                if wanted.type == shown.type, names.answers(asked: wanted.name, shown: shown.name, type: wanted.type) {
                    // A livery asked for: the same one, or none read (a guess), never another.
                    if let livery = wanted.variant {
                        guard let seen = shown.variant else { return 2 * sure }
                        return same(livery, seen) ? 3 * sure : nil
                    }
                    return 3 * sure
                }
                // Linked names: a Boeing 314 answers "Pan Am" (its operator), an airline its old brand.
                let reach = names.searchWords(type: shown.type, name: shown.name).map(ShotNames.fold)
                return reach.contains(ShotNames.fold(wanted.name)) ? 1.5 * sure : nil
            }.max()
            if let best { score += wanted.must ? best : best / 2 } else if wanted.must { return nil }
        }
        if let era = ask.era {
            // A shot with no years read could be recent: only asked-for history rules it out.
            let shown = about.era.map { ($0.from, $0.to) } ?? (2015, Calendar.current.component(.year, from: Date()))
            guard shown.0 <= era.to, era.from <= shown.1 else { return nil }
            if about.era != nil { score += 1 }
        }
        if ask.avoid.contains(where: { about.problems.contains($0) || about.render == $0 }) { return nil }
        if let at = ask.views.firstIndex(of: about.view) { score += 2 - Double(at) * 0.5 }
        if let at = ask.actions.firstIndex(of: about.action) { score += 1.5 - Double(at) * 0.4 }
        if ask.sizes.contains(about.size) { score += 0.5 }
        return score + Double(about.quality) * 0.3
    }

    /// The best-matching described shot of each clip for `ask`, best clips first, at most `limit`.
    public static func hits(_ ask: ShotAsk, records: [ClipRecord], names: ShotNames, limit: Int) -> [SearchHit] {
        var scored: [(hit: SearchHit, score: Double)] = []
        for record in records where record.library != nil && record.review?.decision != .reject {
            guard let index = record.shotIndex, index.described != nil else { continue }
            let best = index.shots.compactMap { shot in score(shot, ask: ask, names: names).map { (shot, $0) } }.max { $0.1 < $1.1 }
            guard let best else { continue }
            scored.append((SearchHit(record: record, shot: best.0.span(names: names)), best.1))
        }
        return scored.sorted { $0.score > $1.score }.prefix(limit).map(\.hit)
    }

    /// Two livery or era words the same: one contains the other, ignoring case and punctuation.
    static func same(_ a: String, _ b: String) -> Bool {
        let (x, y) = (ShotNames.fold(a), ShotNames.fold(b))
        return !x.isEmpty && !y.isEmpty && (x.contains(y) || y.contains(x))
    }
}
