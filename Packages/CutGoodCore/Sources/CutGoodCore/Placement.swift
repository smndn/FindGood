import Foundation

// Placing footage (GoodJunk repo, DESIGN.md section 8). After reconcile, every kept beat has its stretch
// of the edited voiceover. Placement lays one option per beat over it on a connected lane: the best fit
// first (the others one click away), trimmed to its moment but pointing at the whole original file.
// Beats that want a map, graphic or animation get a placeholder where they ask for it; stretches with
// nothing on them get a free local search (B-roll, then the Overlay library). Pure: no files are read.
//
// A v3 beat that names its subject (`Beat.isSpecific`) is placed on the word (docs/OVERLAY_ON_THE_WORDS.md):
// it starts just before its mention is said, not on its first word, and stays that one picture.

/// A clip placed over the voiceover.
public struct PlacedClip: Equatable, Sendable {
    public var clipId: String
    public var libraryName: String?
    /// broll | overlay
    public var libraryKind: String
    public var relativePath: String?
    public var title: String
    public var isStill: Bool
    /// Where in the clip to start, in seconds.
    public var sourceStart: Double
    /// The clip's own length, when known (placing never runs past it).
    public var sourceDuration: Double?
    public var fit: String?
    public var thumbKey: String?
    /// Which of the beat's options this is (0 = best), and how many it has.
    public var option: Int
    public var options: Int
    /// A small photo FindGood made bigger without inventing anything: "Upscaled 2.5× from 640×480" (`GJResultMeta.upscaled`).
    public var upscaled: String? = nil
    /// A photo from a site of its own (a press page, or the open web): the page it is on and the site ("airliners.net"),
    /// for its marker in Final Cut (`GJResultMeta.source_page`, `source_site`). Nil for everything else.
    public var sourcePage: String? = nil
    public var sourceSite: String? = nil
    /// The shot's crop and id (`OverlayEdit.Found.crop`, `.shotId`); nil without a shot index.
    public var crop: OverlayCrop? = nil
    public var shotId: String? = nil
    public init(clipId: String, libraryName: String?, libraryKind: String, relativePath: String?, title: String, isStill: Bool, sourceStart: Double,
                sourceDuration: Double?, fit: String?, thumbKey: String? = nil, option: Int = 0, options: Int = 1) {
        self.clipId = clipId; self.libraryName = libraryName; self.libraryKind = libraryKind; self.relativePath = relativePath; self.title = title
        self.isStill = isStill; self.sourceStart = sourceStart; self.sourceDuration = sourceDuration; self.fit = fit; self.thumbKey = thumbKey
        self.option = option; self.options = options
    }
}

public struct PlacementSlot: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        /// A hunted option for the beat.
        case footage(PlacedClip)
        /// A map, graphic or animation the beat asks for, made in CutGood: a titled placeholder.
        case made(Beat.Want)
        /// A beat that wants footage but has no options yet.
        case missing
        /// A stretch no beat covers, with what the free search found (nil when nothing agreed).
        case gap(PlacedClip?)
    }
    public var id: String
    public var beatId: String?
    public var startUs: Int64
    public var endUs: Int64
    public var kind: Kind
    /// What should be on screen (the beat's `see`), or the words over a gap.
    public var label: String
    /// The editor chose nothing for this beat: the slot is `.missing` and stays empty.
    public var nothingHere: Bool = false
    /// Which shot of its beat this is (1 for the first) and how many shots the beat was cut into by
    /// the channel's shot length (`ShotPacing`); a later shot's id is `<beat id>-shot<n>`.
    public var shot: Int = 1
    public var shots: Int = 1
    /// How many more shots the beat needs to change shots as often as the shot length asks: it has
    /// too few options.
    public var shortOfShots: Int = 0
    /// Beats too short for a shot of their own that this slot's shot also covers (`ShotPacing`).
    public var covers: [String] = []
    /// A v3 beat that must show the thing it names (`Beat.isSpecific`): it starts on the word, and is
    /// never split, merged or padded with other options (`Placement.plan`, `ShotPacing`).
    public var specific: Bool = false
    /// A specific beat with no exact or close option: nothing stands in for it (the bed shows), and
    /// it needs a hunt or a made name card.
    public var noExactMatch: Bool = false
    public var durationUs: Int64 { max(0, endUs - startUs) }
    public var clip: PlacedClip? {
        switch kind {
        case .footage(let clip): clip
        case .gap(let clip): clip
        default: nil
        }
    }
}

public enum Placement {
    /// Gaps shorter than this are left for the neighbours to cover in the edit.
    public static let minimumGapUs: Int64 = 2_000_000
    /// A specific beat's picture comes up this long before its mention is said...
    public static let mentionLeadUs: Int64 = 150_000
    /// ...but never more than this before the clause it is in starts.
    public static let clauseLeadUs: Int64 = 300_000
    /// A specific beat is up at least this long (into what follows, up to the next mention); the new flow
    /// passes its shortest beat instead (`plan(…specificMinUs:)`).
    public static let specificMinUs: Int64 = 1_500_000
    /// Nothing found is up for less than this.
    public static let floorUs: Int64 = 1_000_000

    /// The plan with the editor's picks by clip: a picked option wherever it now ranks, at its slipped
    /// in-point when it has one; the best-ranked option where there is no pick, or the picked clip is
    /// no longer among the options; nothing where the editor said so (a `.missing` slot with
    /// `nothingHere` set, so no gap search fills it). `gapFill` is also given the gap's key
    /// (`gapKey`), to put back a clip chosen for it.
    ///
    /// With `shotLength` (the channel's, on), found footage is paced as `ShotPacing` says: a long beat
    /// becomes several shots (its later shots' picks in `shots`), a short one is extended or merged;
    /// `words` are the cut's, where the cuts between shots land. A beat set to one shot in `shots` is
    /// left as it is.
    ///
    /// A made beat plays its animation (`animated`: the made beats whose animation is chosen) unless
    /// the editor picked one of its footage options; a 50/50 beat (`Beat.alsoFootage`) with no
    /// animation yet plays its best footage meanwhile.
    ///
    /// `picture`: the video's frame (`PictureShape`); a landscape video's vertical clips are never placed,
    /// even picked (the slot takes the best option allowed). Nil: any shape, as before.
    public static func plan(beats: [Beat], results: [String: [GJHuntResult]], picks: [String: OverlayPick], shots: [String: ShotChoice] = [:],
                            shotLength: ShotLength? = nil, words: [EditedWord] = [], voiceoverUs: Int64, animated: Set<String> = [],
                            specificMinUs: Int64 = Placement.specificMinUs, picture: PictureShape? = nil,
                            gapFill: (_ startUs: Int64, _ endUs: Int64, _ key: String) -> (label: String, clip: PlacedClip?)) -> [PlacementSlot] {
        var results = sharingPeople(beats: beats, results: results)
        if let picture { results = results.mapValues { picture.split($0).allowed } }
        let beats = beats.map { beat -> Beat in
            guard !beat.want.isFootage, playsFootage(beat, options: results[beat.id] ?? [], pick: picks[beat.id], animated: animated) else { return beat }
            var footage = beat
            footage.want = .video
            return footage
        }
        let pacing = shotLength.flatMap { rule in
            rule.on ? ShotPacing.Context(rule: rule, words: words, voiceoverUs: voiceoverUs, options: { ranked(results[$0] ?? [], picture: picture) },
                                         picked: { picks[$0]?.clipId != nil }, choice: { shots[$0] },
                                         speed: { id in beats.first { $0.id == id }?.speed }) : nil
        }
        return plan(beats: beats, voiceoverUs: voiceoverUs, pacing: pacing, words: words, specificMinUs: specificMinUs, footage: { beat in
            let options = ranked(results[beat.id] ?? [], picture: picture)
            if case .nothing? = picks[beat.id] { return nil }
            if case let .clip(id, start)? = picks[beat.id], let index = options.firstIndex(where: { $0.answers(clipId: id, sourceStart: start, among: options) }) {
                var placed = clip(options[index], option: index, options: options.count)
                if let start { placed.sourceStart = max(0, placed.sourceDuration.map { min(start, $0) } ?? start) }
                return .footage(placed)
            }
            // A specific beat is never given a loose option the editor did not pick.
            guard let best = options.first, !beat.isSpecific || best.fit != "loose" else { return .missing }
            return .footage(clip(best, option: 0, options: options.count))
        }, handSet: { picks[$0] != nil || !(shots[$0]?.picks.isEmpty ?? true) }, gapFill: gapFill)
    }

    /// The key a gap is known by: the beats either side of it (`start` and `end` at the voiceover's
    /// ends), which stay the same when the cut moves the gap.
    public static func gapKey(after: String?, before: String?) -> String { "\(after ?? "start")~\(before ?? "end")" }

    /// Whether a made beat plays footage in place of its animation: one of its options picked by the
    /// editor, or a 50/50 beat whose animation isn't made yet and has an option. Picking nothing again
    /// (`pick(nil)`) goes back to the animation.
    public static func playsFootage(_ beat: Beat, options: [GJHuntResult], pick: OverlayPick?, animated: Set<String>) -> Bool {
        if beat.want.isFootage { return true }
        if case let .clip(id, _)? = pick { return options.contains { $0.clip_id == id } }
        if pick != nil { return false }
        return beat.isFiftyFifty && !animated.contains(beat.id) && !ranked(options, specific: beat.isSpecific).isEmpty
    }

    /// `footage` gives a footage beat's slot kind, or nil for nothing here. `words` are the cut's, where
    /// a specific beat's mention is looked for when its timing does not say. `handSet`: the editor picked
    /// for the beat, so the floor leaves it as it is.
    static func plan(beats: [Beat], voiceoverUs: Int64, pacing: ShotPacing.Context? = nil, words: [EditedWord] = [],
                     specificMinUs: Int64 = Placement.specificMinUs, footage: (Beat) -> PlacementSlot.Kind?,
                     handSet: (String) -> Bool = { _ in false },
                     gapFill: (_ startUs: Int64, _ endUs: Int64, _ key: String) -> (label: String, clip: PlacedClip?)) -> [PlacementSlot] {
        var slots: [PlacementSlot] = []
        let kept = beats.filter { $0.timing != nil && !$0.skip && $0.dropped != true }.sorted { $0.timing!.startUs < $1.timing!.startUs }
        let mentions = kept.map { mentionUs($0, words: words) }
        /// Where a specific beat wants to start: just before its mention, not long before its clause.
        func wanted(_ index: Int) -> Int64? {
            mentions[index].map { max($0 - mentionLeadUs, kept[index].timing!.startUs - clauseLeadUs) }
        }
        var cursor: Int64 = 0
        for (index, beat) in kept.enumerated() {
            guard let timing = beat.timing else { continue }
            // Beats don't overlap on the lane: a beat starts where the one before it ends.
            let start = max(wanted(index) ?? timing.startUs, cursor)
            var end = max(start, timing.endUs)
            if beat.isSpecific {
                // On the word: the next specific beat's start bounds it; one named with it cuts on its name.
                var next = index + 1 < kept.count && kept[index + 1].isSpecific ? wanted(index + 1).map { max($0, start + floorUs) } : nil
                if let at = next, kept[index + 1].group != nil, kept[index + 1].group == beat.group { end = at; next = at }
                end = max(end, start + specificMinUs)
                if let next { end = min(end, next) }
                if let maxUs = pacing?.rule.rule(for: beat.speed).maxUs { end = min(end, start + max(maxUs, specificMinUs)) }
                end = min(end, max(start, voiceoverUs))
            } else if index + 1 < kept.count, let next = wanted(index + 1), next > start {
                // Before a mention: hand the words before it on to the mention's own picture.
                end = min(end, next)
            } else if !beat.want.isFootage, let rule = pacing?.rule {
                // A made beat runs past its words to its speed's shortest, over the found footage after it,
                // never over the next made or specific beat, nor past the voiceover: it never moves the words.
                let next = kept.indices.dropFirst(index + 1).first { !kept[$0].want.isFootage || kept[$0].isSpecific }
                    .map { wanted($0) ?? kept[$0].timing!.startUs } ?? voiceoverUs
                end = max(end, min(start + rule.madeUs(spokenUs: end - start, speed: beat.speed), next, max(end, voiceoverUs)))
            }
            guard end > start else { continue }
            cursor = end
            var slot = PlacementSlot(id: beat.id, beatId: beat.id, startUs: start, endUs: end, kind: .missing, label: beat.see)
            slot.specific = beat.isSpecific
            if !beat.want.isFootage {
                slot.kind = .made(beat.want)
            } else if let kind = footage(beat) {
                slot.kind = kind
                slot.noExactMatch = beat.isSpecific && kind == .missing
            } else {
                slot.nothingHere = true
            }
            slots.append(slot)
        }
        slots = closeAroundMentions(slots, maxUs: pacing?.rule.maxUs ?? .max)
        if let pacing { slots = ShotPacing.apply(slots, pacing) }
        slots = floored(slots, handSet: handSet)
        // Stretches with nothing on them, including before the first beat and after the last.
        var gaps: [PlacementSlot] = []
        var covered: Int64 = 0
        var previous: String?
        for slot in slots + [PlacementSlot(id: "end", beatId: nil, startUs: voiceoverUs, endUs: voiceoverUs, kind: .missing, label: "")] {
            if slot.startUs - covered >= minimumGapUs {
                let fill = gapFill(covered, slot.startUs, gapKey(after: previous, before: slot.beatId))
                gaps.append(PlacementSlot(id: "gap-\(gaps.count + 1)", beatId: nil, startUs: covered, endUs: slot.startUs, kind: .gap(fill.clip), label: fill.label))
            }
            covered = max(covered, slot.endUs)
            previous = slot.beatId
        }
        return (slots + gaps).sorted { $0.startUs < $1.startUs }
    }

    /// A beat's options, best first (Simon, 2026-10-06: "lean into our own footage first"): your own
    /// B-roll first wherever it fits (its close counts as exact, so only a clearly worse fit, a loose
    /// own clip beside an exact or close one, gives way), then by fit; at the same fit the found library
    /// (Overlay clips from earlier videos) before fresh web finds, a creator's clip after the others,
    /// then as ranked by FindGood (not by who posted it: 2026-10-17, any channel's real footage is as good). The best is never
    /// a creator's clip while a counted one (exact or close, not a creator's) is there: an exact creator
    /// clip gives way to a close one from a broadcaster.
    /// `specific`: a beat that must show the thing it names takes no loose option at all.
    /// `picture`: the video's frame (`PictureShape`): a landscape video's vertical videos are left out, and the
    /// options of another shape (square, in a landscape video) come after all those of its own. Nil: any shape.
    public static func ranked(_ results: [GJHuntResult], specific: Bool = false, picture: PictureShape? = nil) -> [GJHuntResult] {
        func key(_ r: GJHuntResult) -> (Int, Int, Int, Int, Int) {
            let fit = r.sourceOrder == 0 && r.fit == "close" ? 0 : r.fitRank
            // The shape first (tens), then the fit.
            return ((picture?.rank(r) ?? 0) * 10 + fit, r.isCreator ? 1 : 0, r.sourceOrder, r.fitRank, r.rank)
        }
        let results = picture.map { picture in results.filter(picture.allows) } ?? results
        var list = results.filter { $0.fit != "loose" || (!specific && results.allSatisfy { $0.fit == "loose" }) }
            .sorted { key($0) < key($1) }
        if list.first?.isCreator == true, let counted = list.firstIndex(where: { isCounted($0) && (picture?.rank($0) ?? 0) == (picture?.rank(list[0]) ?? 0) }) {
            list.insert(list.remove(at: counted), at: 0)
        }
        return list
    }

    /// An option that counts as found: exact or close, and not a creator's clip.
    public static func isCounted(_ result: GJHuntResult) -> Bool { (result.fit == "exact" || result.fit == "close") && !result.isCreator }

    /// One person, one hunt's worth of faces: a specific beat naming a person that came back with no exact
    /// or close option (or only a creator's) also offers the exact and close options found for the other beats naming the
    /// same person (`BeatSubject.personIds`), after its own. The face found for Bill Franke on his first
    /// mention serves the later ones.
    public static func sharingPeople(beats: [Beat], results: [String: [GJHuntResult]]) -> [String: [GJHuntResult]] {
        func good(_ list: [GJHuntResult]) -> [GJHuntResult] { list.filter { $0.fit == "exact" || $0.fit == "close" } }
        var out = results
        for beat in beats where beat.isSpecific && beat.subject?.kind == .person {
            let people = Set(beat.subject?.personIds ?? [])
            // Only a creator's clip of its own still borrows: a counted face from another mention ranks first.
            guard !people.isEmpty, !(results[beat.id] ?? []).contains(where: isCounted) else { continue }
            var seen = Set((results[beat.id] ?? []).map(\.clip_id))
            let borrowed = beats.filter { $0.id != beat.id && !people.isDisjoint(with: $0.subject?.personIds ?? []) }
                .flatMap { good(results[$0.id] ?? []) }.filter { seen.insert($0.clip_id).inserted }
            if !borrowed.isEmpty { out[beat.id] = (results[beat.id] ?? []) + borrowed }
        }
        return out
    }

    /// Where a specific beat's mention is said: its timing's, else found in `words` by spelling, else
    /// the beat's start. Nil for a beat that is not specific.
    public static func mentionUs(_ beat: Beat, words: [EditedWord]) -> Int64? {
        guard beat.isSpecific, let timing = beat.timing else { return nil }
        if let at = timing.mentionStartUs { return at }
        return beat.anchor.flatMap { Reconcile.said($0, from: timing.startUs, to: timing.endUs, words: words)?.startUs } ?? timing.startUs
    }

    /// A hole too short to be a gap, beside a specific beat, goes to found footage beside it: the words
    /// before a mention to the shot before it, what follows a mention past its max to the shot after
    /// it. Between two specific beats, the first stays up to the second's name while within `maxUs`.
    static func closeAroundMentions(_ slots: [PlacementSlot], maxUs: Int64) -> [PlacementSlot] {
        var list = slots
        for index in list.indices.dropLast() {
            let hole = list[index + 1].startUs - list[index].endUs
            guard hole > 0, hole < minimumGapUs, list[index].specific || list[index + 1].specific else { continue }
            if list[index].specific && list[index + 1].specific {
                if list[index].durationUs + hole <= maxUs { list[index].endUs = list[index + 1].startUs }
            } else if !list[index].specific, case .footage = list[index].kind { list[index].endUs = list[index + 1].startUs }
            else if !list[index + 1].specific, case .footage = list[index + 1].kind { list[index + 1].startUs = list[index].endUs }
        }
        return list
    }

    /// Nothing found is up for under `floorUs`: a shorter one is taken in by the found footage it
    /// touches before it, else after it (never a specific beat, which shows only its own thing), else
    /// left to the bed. The editor's own picks stay as he set them.
    static func floored(_ slots: [PlacementSlot], handSet: (String) -> Bool) -> [PlacementSlot] {
        var list = slots, index = 0
        func takes(_ other: PlacementSlot) -> Bool {
            guard !other.specific, case .footage = other.kind else { return false }
            return true
        }
        while index < list.count {
            let slot = list[index]
            guard case .footage = slot.kind, slot.durationUs < floorUs, !(slot.beatId.map(handSet) ?? false) else { index += 1; continue }
            if index > 0, list[index - 1].endUs == slot.startUs, takes(list[index - 1]) {
                list[index - 1].endUs = slot.endUs
                list[index - 1].covers += [slot.beatId].compactMap { $0 } + slot.covers
            } else if index + 1 < list.count, list[index + 1].startUs == slot.endUs, takes(list[index + 1]) {
                list[index + 1].startUs = slot.startUs
                list[index + 1].covers += [slot.beatId].compactMap { $0 } + slot.covers
            }
            list.remove(at: index)
        }
        return list
    }

    static func clip(_ result: GJHuntResult, option: Int, options: Int) -> PlacedClip {
        var placed = PlacedClip(clipId: result.clip_id, libraryName: result.library_name, libraryKind: result.library_kind, relativePath: result.relative_path,
                                title: result.title ?? result.clip_id, isStill: result.media == "still", sourceStart: result.moments.first?.start ?? 0,
                                sourceDuration: result.duration, fit: result.fit, thumbKey: result.thumb_key, option: option, options: options)
        placed.upscaled = result.meta?.upscaled
        placed.sourcePage = result.meta?.source_page
        placed.sourceSite = result.meta?.source_site
        if result.media != "still" { placed.crop = result.meta?.crop; placed.shotId = result.meta?.shot }
        return placed
    }
}
