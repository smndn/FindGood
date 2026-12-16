import Foundation

/// A new-flow segment's Final Cut picks, read from its `OverlayEdit` instead of `Placement.plan`
/// (docs/OVERLAY_PIPELINE.md, step 6). Clips are where Simon left them: each edge on its word in the
/// cut as it is now (plus its offset), or where it was last written when the word has gone. Each
/// timeline layer is its own connected-clip lane, lane 0 on lane 1.
public enum OverlayEditExport {
    /// Where an edge plays in the cut `clock` is made from: a start edge on its word's start, an end
    /// edge on its word's end, plus the offset; `atUs` when the edge has no word or its word is cut.
    public static func place(_ edge: OverlayEdit.Edge, isStart: Bool, clock: OverlayWordClock) -> Int64 {
        guard let wordId = edge.wordId, let word = playing(wordId, clock: clock) else { return edge.atUs }
        return (isStart ? word.startUs : word.endUs) + edge.offsetUs
    }

    /// What a clip left for Final Cut is called there (its marker, a placeholder's title): `LEAVE FOR FCP: <note>`,
    /// to find in the timeline index.
    public static func leaveText(_ note: String) -> String {
        let note = HandoffPlanning.clean(note)
        return note.isEmpty ? "LEAVE FOR FCP" : "LEAVE FOR FCP: \(note)"
    }

    /// Where a master word plays in this cut; nil when it is not in the transcript or the cut drops it.
    public static func playing(_ wordId: String, clock: OverlayWordClock) -> EditedWord? {
        guard let source = clock.masterStart[wordId] else { return nil }
        var low = 0, high = clock.kept.count
        while low < high { let mid = (low + high) / 2; if clock.kept[mid].sourceStartUs < source { low = mid + 1 } else { high = mid } }
        return low < clock.kept.count && clock.kept[low].sourceStartUs == source ? clock.kept[low] : nil
    }

    /// The segment's picks from `edit`, in order on the cut. A made clip's animation is its file
    /// (from `package`); one with none yet is a titled placeholder. With `state` (its `overlay.json`),
    /// each moment switched on with a sound found is a pick of its own after the others, as today.
    public static func picks(segmentId: String, edit: OverlayEdit, clock: OverlayWordClock, package: URL?,
                             state: OverlayState? = nil) -> [HandoffOverlayPick] {
        let cutUs = clock.durationUs
        var used = Set<String>(), picks: [HandoffOverlayPick] = []
        for (index, clip) in edit.clips.enumerated() {
            let startUs = min(max(0, place(clip.start, isStart: true, clock: clock)), cutUs)
            let endUs = min(max(0, place(clip.end, isStart: false, clock: clock)), cutUs)
            guard endUs > startUs else { continue }
            var id = Contract.identifier(clip.id) ? clip.id : "clip-\(index + 1)"
            while !used.insert(id).inserted { id += "-\(index + 1)" }
            let source: HandoffOverlayPick.Source
            switch clip.source {
            case .found(let found):
                var placed = PlacedClip(clipId: found.clipId, libraryName: found.libraryName, libraryKind: found.libraryKind,
                                        relativePath: found.relativePath, title: found.title, isStill: found.isStill,
                                        sourceStart: clip.sourceStart, sourceDuration: found.sourceDuration, fit: found.fit, thumbKey: found.thumbKey)
                placed.upscaled = found.upscaled
                placed.sourcePage = found.sourcePage
                placed.sourceSite = found.sourceSite
                placed.crop = found.crop
                placed.shotId = found.shotId
                source = .found(placed)
            case .made(let want, _):
                source = .made(want)
            }
            var pick = HandoffOverlayPick(id: id, beatId: clip.beatId, startUs: startUs, endUs: endUs, see: HandoffPlanning.clean(clip.see),
                                          source: source, collectKey: "overlay:\(segmentId)/\(id)")
            pick.scaleKey = clip.id
            pick.scale = clip.scale
            pick.lane = max(0, clip.lane) + 1
            pick.leaveForFinalCut = clip.leaveForFinalCut.map(HandoffPlanning.clean)
            if case .found(let found) = clip.source {
                // Its own sound as the timeline plays it (docs/OWN_MEDIA.md): 0 dB on, −96 dB off.
                pick.sound = clip.playsSound
                // A file kept with the video: in the package, collected as a file.
                if found.isProject, let package {
                    pick.projectFile = OverlayPlayback.resolver(libraries: [], package: package)(found.placed(sourceStart: 0))
                }
            }
            if case .made(_, let animation?) = clip.source, let package {
                pick.animation = animation
                pick.animationFile = package.appendingPathComponent(animation.path)
                pick.sounds = OverlayMade.sounds(for: animation, package: package).filter { $0.file != nil }
                // Sped up or slowed down to fill the clip as the timeline plays it.
                pick.speed = clip.playbackSpeed(over: endUs - startUs)
            }
            picks.append(pick)
        }
        picks.sort { ($0.startUs, $0.lane ?? 0) < ($1.startUs, $1.lane ?? 0) }
        guard let state else { return picks }
        for moment in OverlayMoments.placed(state: state, beats: state.sheet?.beats ?? [], words: clock.edited, package: package, durationUs: cutUs) {
            var id = Contract.identifier("\(moment.beatId)-sound") ? "\(moment.beatId)-sound" : "sound-\(picks.count + 1)"
            while !used.insert(id).inserted { id += "-\(picks.count + 1)" }
            let lengthUs = moment.sound.seconds.map { max(1, Int64(($0 * 1_000_000).rounded())) } ?? 1_000_000
            picks.append(HandoffOverlayPick(id: id, beatId: moment.beatId, startUs: moment.startUs, endUs: min(cutUs, moment.startUs + lengthUs),
                                            see: moment.name, source: .sound(moment), collectKey: "overlay:\(segmentId)/\(id)"))
        }
        return picks
    }
}

// MARK: - Captions with the fixed words
