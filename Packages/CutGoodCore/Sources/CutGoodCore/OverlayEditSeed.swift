import Foundation

/// Lays a new-flow segment's picks out once into an `OverlayEdit` (docs/OVERLAY_PIPELINE.md, the
/// placing stage), and the pure parts of the run around it: what beat review's plans do to a beat,
/// the review text and word fixes, own-first options, and clip edges on words. Pure: no files are read.
public enum OverlayEditSeed {
    // MARK: Beat review plans

    // MARK: Review text and word fixes

    // MARK: Options

    /// A beat's found options as the new flow ranks them: `Placement.ranked`, which puts Simon's own
    /// B-roll first wherever it fits (an own close counts as exact) and never a creator's clip first.
    /// `picture`: the video's frame; a landscape video's vertical videos are left out (`PictureShape`).
    public static func ownFirst(_ results: [GJHuntResult], specific: Bool = false, picture: PictureShape? = nil) -> [GJHuntResult] {
        Placement.ranked(results, specific: specific, picture: picture)
    }

    // MARK: The judge's decision order (Simon, 2026-10-07)

    /// Where an option stands in the judge's decision order, 0 best. A specific beat (it names the thing it
    /// must show): exact from any source (0) > your own close (1) > the web's close (2) > loose (3). An
    /// illustrative beat: your own exact or close (0) > the web's exact (1) > the web's close (2) > loose (3).
    /// "The web" is everything not your own B-roll (the found library included).
    public static func decisionTier(_ result: GJHuntResult, specific: Bool) -> Int {
        let own = result.library_kind == "broll"
        switch result.fit {
        case "exact": return specific ? 0 : own ? 0 : 1
        case "close": return own ? (specific ? 1 : 0) : 2
        default: return 3
        }
    }

    /// The seconds of a found clip worth using: its moment's stretch, else the clip's length; nil for a
    /// still or when nothing says.
    public static func usableSeconds(_ result: GJHuntResult) -> Double? {
        guard result.media != "still" else { return nil }
        if let moment = result.moments.first, let start = moment.start, let end = moment.end, end > start { return end - start }
        return result.duration.flatMap { $0 > 0 ? $0 : nil }
    }

    /// The pace a found clip is cut to (3–5 s each): a clip should give at least this much, or the beat's
    /// whole length when that is shorter.
    public static let minClipSeconds = 3.0

    /// The usable stretch is shorter than the beat needs (`minClipSeconds`, or the beat's length when shorter).
    public static func tooShort(_ result: GJHuntResult, beatSeconds: Double?) -> Bool {
        guard let usable = usableSeconds(result) else { return false }
        let needed = min(minClipSeconds, beatSeconds ?? minClipSeconds)
        return usable + 0.05 < needed
    }

    /// A beat's found options in the judge's decision order: by `decisionTier`, any decent video (exact or
    /// close) before a still, a still before a loose video; at the same place a counted source before a
    /// creator's clip, one long enough before one too short, then as `ownFirst` ranks them. With `picture`
    /// (the video's frame), a landscape video's vertical videos are never among them, and a video of another
    /// shape (square) comes after the decent videos of its own shape (Simon, 2026-10-08).
    public static func decisionOrder(_ results: [GJHuntResult], specific: Bool, beatSeconds: Double? = nil,
                                     picture: PictureShape? = nil) -> [GJHuntResult] {
        let ranked = ownFirst(results, specific: specific, picture: picture)
        func key(_ index: Int) -> (Int, Int, Int, Int, Int, Int) {
            let r = ranked[index]
            let tier = decisionTier(r, specific: specific)
            let still = r.media == "still"
            let bucket = tier < 3 ? (still ? 1 : 0) : (still ? 3 : 2)
            return (bucket, picture?.rank(r) ?? 0, tier, r.isCreator ? 1 : 0, tooShort(r, beatSeconds: beatSeconds) ? 1 : 0, index)
        }
        return ranked.indices.sorted { key($0) < key($1) }.map { ranked[$0] }
    }

    // MARK: Repeats (Simon, 2026-10-07)

    /// A found clip is used at most this often in one segment...
    public static let usesPerSegment = 1
    /// ...and this often in the whole video. By clip id: a wide and a tight shot from the same tape are
    /// different clips.
    public static let usesPerVideo = 2

    /// The shot rule (beats made from 0.17, `OverlayState.countsShots`): an indexed shot once in the whole video
    /// (Simon, 10 October 2026).
    public static let shotUsesPerVideo = 1

    /// What a use is counted by: under the shot rule an indexed shot (`<clip>#<shot>`), so two shots of one long tape
    /// are two; otherwise, and for a clip without a shot index, the clip.
    public static func useKey(clipId: String, shotId: String?, byShot: Bool) -> String {
        guard byShot, let shotId, !shotId.isEmpty else { return clipId }
        return clipId + "#" + shotId
    }

    /// Whether `key` (`useKey`) may be used once more, given its uses in this segment and in the whole video (this
    /// segment's included). A shot key once a video; a clip key once a segment and twice a video.
    public static func allows(_ key: String, segment: [String: Int], video: [String: Int]) -> Bool {
        (segment[key] ?? 0) < usesPerSegment && (video[key] ?? 0) < (key.contains("#") ? shotUsesPerVideo : usesPerVideo)
    }

    /// The timeline with the repeat rule kept: in time order, a found clip used once in the segment already
    /// (or twice in the video with `elsewhere`, the other segments' uses) gives way to its beat's next
    /// option the rule allows (`options`, best first); with none allowed it stays and its clip id is in
    /// `repeated`. A clip carried on into the next shot of the same beat is not a repeat.
    /// `byShot`: the shot rule (`OverlayState.countsShots`), uses counted by `useKey`.
    public static func withoutRepeats(_ edit: OverlayEdit, options: (String) -> [GJHuntResult], elsewhere: [String: Int] = [:], byShot: Bool = false)
        -> (edit: OverlayEdit, repeated: [String]) {
        var next = edit
        var segment: [String: Int] = [:], video = elsewhere, repeated: [String] = []
        // The clip before, as it was and as it is now: a carried-on shot follows its swap.
        var last: (beat: String?, clip: String, index: Int)?
        for index in next.clips.indices.sorted(by: { next.clips[$0].start.atUs < next.clips[$1].start.atUs }) {
            let clip = next.clips[index]
            guard case let .found(found) = clip.source else { continue }
            if let last, last.clip == found.clipId, last.beat != nil, last.beat == clip.beatId {
                let before = next.clips[last.index]
                if case let .found(now) = before.source, now.clipId != found.clipId {
                    // Its shot before was swapped: this one carries on the swapped clip, from where that one ended.
                    next.clips[index].source = before.source
                    let on = before.sourceStart + Double(before.durationUs) / 1_000_000
                    next.clips[index].sourceStart = now.sourceDuration.map { min(on, max(0, $0 - 1)) } ?? on
                }
                continue
            }
            let key = useKey(clipId: found.clipId, shotId: found.shotId, byShot: byShot)
            var used = key
            if !allows(key, segment: segment, video: video) {
                let keyOf = { (r: GJHuntResult) in useKey(clipId: r.clip_id, shotId: r.media == "still" ? nil : r.meta?.shot, byShot: byShot) }
                if let beatId = clip.beatId,
                   let other = options(beatId).first(where: { keyOf($0) != key && $0.withdrawn == nil && allows(keyOf($0), segment: segment, video: video) }) {
                    let swapped = self.found(other)
                    next.clips[index].source = .found(swapped.found)
                    next.clips[index].sourceStart = swapped.sourceStart
                    used = keyOf(other)
                } else if !repeated.contains(found.clipId) {
                    repeated.append(found.clipId)
                }
            }
            segment[used, default: 0] += 1
            video[used, default: 0] += 1
            last = (clip.beatId, found.clipId, index)
        }
        return (next, repeated)
    }

    /// A found option as the timeline keeps it, at its own moment.
    public static func found(_ result: GJHuntResult) -> (found: OverlayEdit.Found, sourceStart: Double) {
        let still = result.media == "still"
        var found = OverlayEdit.Found(clipId: result.clip_id, libraryName: result.library_name, libraryKind: result.library_kind,
                                      relativePath: result.relative_path, title: result.title ?? result.clip_id, isStill: still,
                                      sourceDuration: result.duration, fit: result.fit, thumbKey: result.thumb_key)
        found.upscaled = result.meta?.upscaled
        found.sourcePage = result.meta?.source_page
        found.sourceSite = result.meta?.source_site
        if !still { found.crop = result.meta?.crop; found.shotId = result.meta?.shot }
        return (found, still ? 0 : max(0, result.moments.first?.start ?? 0))
    }

    // MARK: Seeding

    /// The timeline from `Placement.plan`'s slots on the cut `clock` was made from: one clip per slot
    /// that shows something, on lane 0, each edge on its nearest word. A beat cut into several shots
    /// (`ShotPacing`) keeps them as separate clips (`<beat id>-shot<n>`). Made slots wait for their
    /// animation (`.made(want, nil)`); slots with nothing found, and empty gaps, are left out. Each is
    /// the size `scales` gives (the editor's, `OverlayState.scaleOverride`), else `OverlayScale.standard`.
    public static func seed(segmentId: String, slots: [PlacementSlot], clock: OverlayWordClock, scales: (PlacementSlot) -> Double? = { _ in nil }) -> OverlayEdit {
        var clips: [OverlayEdit.Clip] = [], used = Set<String>()
        for (index, slot) in slots.enumerated() where slot.endUs > slot.startUs {
            let source: OverlayEdit.Source
            var sourceStart = 0.0
            switch slot.kind {
            case .footage(let placed), .gap(let placed?):
                source = .found(found(placed))
                sourceStart = placed.isStill ? 0 : max(0, placed.sourceStart)
            case .made(let want):
                source = .made(want: want, animation: nil)
            case .missing, .gap(nil):
                continue
            }
            var id = Contract.identifier(slot.id) ? slot.id : "clip-\(index + 1)"
            while !used.insert(id).inserted { id += "-\(index + 1)" }
            clips.append(OverlayEdit.Clip(id: id, beatId: slot.beatId, lane: 0, start: edge(atUs: slot.startUs, isStart: true, clock: clock),
                                          end: edge(atUs: slot.endUs, isStart: false, clock: clock), source: source, sourceStart: sourceStart,
                                          scale: scales(slot) ?? OverlayScale.standard, see: slot.label))
        }
        return OverlayEdit(segmentId: segmentId, editHash: clock.editHash, clips: clips)
    }

    /// A placed clip as the timeline keeps it.
    public static func found(_ clip: PlacedClip) -> OverlayEdit.Found {
        var found = OverlayEdit.Found(clipId: clip.clipId, libraryName: clip.libraryName, libraryKind: clip.libraryKind, relativePath: clip.relativePath,
                                      title: clip.title, isStill: clip.isStill, sourceDuration: clip.sourceDuration, fit: clip.fit, thumbKey: clip.thumbKey)
        found.upscaled = clip.upscaled
        found.sourcePage = clip.sourcePage
        found.sourceSite = clip.sourceSite
        found.crop = clip.crop
        found.shotId = clip.shotId
        return found
    }

    // MARK: Edges on words

    /// An edge at `atUs` on the cut: on the word whose start (a clip's start) or end (its end) is
    /// nearest, plus the offset from it. No word in the cut: no word, only the time.
    public static func edge(atUs: Int64, isStart: Bool, clock: OverlayWordClock) -> OverlayEdit.Edge {
        let words = clock.edited
        guard !words.isEmpty else { return OverlayEdit.Edge(wordId: nil, offsetUs: 0, atUs: atUs) }
        let point = { (word: EditedWord) in isStart ? word.startUs : word.endUs }
        // Inside a hold: on the word before it (`OverlayEditOps.edge`).
        if let hold = clock.holds.placed.first(where: { isStart ? ($0.heldStartUs <= atUs && atUs < $0.heldEndUs) : ($0.heldStartUs < atUs && atUs <= $0.heldEndUs) }),
           let id = hold.afterWordId, let master = clock.masterStart[id], let before = words.first(where: { $0.sourceStartUs == master }) {
            return OverlayEdit.Edge(wordId: id, offsetUs: atUs - point(before), atUs: atUs)
        }
        // Ties go to the earlier word for a start, the later for an end: the clip keeps its words inside.
        var best = words[0]
        for word in words.dropFirst() {
            let a = abs(point(word) - atUs), b = abs(point(best) - atUs)
            if a < b || (a == b && !isStart) { best = word }
        }
        guard let id = clock.wordAt[best.sourceStartUs] else { return OverlayEdit.Edge(wordId: nil, offsetUs: 0, atUs: atUs) }
        return OverlayEdit.Edge(wordId: id, offsetUs: atUs - point(best), atUs: atUs)
    }
}
