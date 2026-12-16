import Foundation

// Builds the `cutgood.handoff.v1` document from a shoot and its rough cut (CUTTING_ROOM_PLAN.md
// §7, WP-05, WP-16). Every rational decision is made here, through `FrameRate` and
// `HandoffPlanning`; `FCPXMLWriter` only serializes the result. The builder reads no files:
// media status and transcripts come in as closures, so it is pure and testable on Linux, and
// "Rewrite for this Mac" is this same call with the root the shoot resolves to now.

extension Handoff {
    /// The handoff for `shoot` as it sits under `root` now.
    ///
    /// - Event: one asset and one full-length event clip per usable clip, in camera order and
    ///   then as shot (on the corrected clock). Keywords are `FootageKeywords` (story phase,
    ///   kind, camera) over the whole clip, and each segment title over the part of the clip
    ///   that segment uses, unless it only repeats the clip's phase. Markers are one per
    ///   transcript sentence; the note is Codex's description and tags.
    /// - Project: one spine `asset-clip` per kept range, segments in order and placements in
    ///   order. Each spine clip gets its segment's title as a keyword, and the first clip of
    ///   each segment gets one `Segment: …` marker. The sequence takes the first spine clip's
    ///   rate, and its format if Final Cut has a preset for it, else the projected 16:9 preset.
    /// - Left out, with a note: offline, changed and unprobed clips. They appear in neither
    ///   the event nor the spine, and their placements are skipped.
    ///
    /// - Voiceovers (sections only; other presentations leave them out): each recording is an
    ///   audio-only asset and event clip, whole, after the camera files; each voiceover is one
    ///   more compound, named like the sections and placed in number order among them (before
    ///   the first section with a higher number, the rest at the end), holding one clip per kept
    ///   piece, in order. A piece starts on its first sample and plays whole frames, rounded up
    ///   (`HandoffPlanning.voiceoverPiece`). Where one piece is cut to the next, the first fades
    ///   out and the next fades in over `HandoffPlanning.voiceoverFade`, 5 ms each, as the render's
    ///   10 ms crossfade. A voiceover with nothing kept is left out. With no
    ///   voiceovers the document is exactly what it was before they existed.
    /// - Overlay (`HandoffVoiceover.overlay`): each item a connected clip on the piece its words are in,
    ///   both its ends through the pieces (`OverlayAnchor`), with a marker for its beat on that piece.
    ///   Found footage is trimmed to its moment (never past the file's end) and keeps its own sound as
    ///   `effects`; a still is a `<video>`; a made animation plays once from its start, cut at the item's
    ///   end or ending early, with a marker saying by how much; a placeholder is a Basic Title. Their
    ///   formats (a new picture shape or rate), the title effect and their assets, each file once, take
    ///   ids after the voiceovers' recordings, so no id before them moves; only the compounds' ids do.
    ///
    /// An empty or missing cut gives an event-only document (`sequence == nil`). An empty
    /// `<spine/>` would import as a blank project, which is only clutter. Asking for
    /// project-only with nothing in the cut throws.
    public static func make(shoot: Shoot, root: URL, cut: CutAssembly?, voiceovers: [HandoffVoiceover] = [], options: HandoffOptions,
                            words: (String) -> [TranscriptWord]?, mediaStatus: (ShootClip) -> ClipMediaStatus,
                            generator: String, generatedAt: Date) throws -> Handoff {
        try shoot.validate()
        let voiceovers = options.cutPresentation == .sections ? voiceovers : []
        for voiceover in voiceovers {
            let ids = Set(voiceover.recordings.map(\.id))
            try Contract.require(!voiceover.id.isEmpty && voiceover.number >= 1 && ids.count == voiceover.recordings.count
                                 && voiceover.recordings.allSatisfy { !$0.id.isEmpty && $0.file.isFileURL && $0.durationUs > 0 && $0.sampleRate > 0 && (1...64).contains($0.channels) }
                                 && voiceover.pieces.allSatisfy { ids.contains($0.recordingId) }, "A voiceover to hand off is not usable.")
            try Contract.require(Set(voiceover.overlay.map(\.id)).count == voiceover.overlay.count && voiceover.overlay.allSatisfy(Self.usable),
                                 "The overlay on a voiceover to hand off is not usable.")
        }
        // Phases and corrected times as the shoot stands now, whatever was stored.
        let shoot = ShootStory.refreshed(shoot)
        try cut?.validate()
        let rootPath = root.standardizedFileURL.path
        let (included, notes) = Self.includedClips(shoot, mediaStatus: mediaStatus)
        let byClip = Dictionary(included.map { ($0.clip.id, $0) }, uniquingKeysWith: { first, _ in first })

        // The sequence takes the size and rate most of the cut's placements are in (the first
        // wins a tie), as a 16:9 preset: one square 360 clip up front no longer makes it 2K.
        let segments = cut?.segments ?? []
        let spineItems: [Included] = segments.flatMap(\.clips).compactMap { placement -> Included? in
            guard let item = byClip[placement.clipId] else { return nil }
            let plan = HandoffPlanning.planRanges(placement.edit.ranges.map(Self.interval), sourceDurationUs: item.source.durationUs,
                                                  sourceRate: item.rate, sequenceRate: item.rate)
            return plan.ranges.isEmpty ? nil : item
        }

        // Resource ids: formats first (the sequence's last if it is new), then assets.
        var formatKeys: [FormatKey] = []
        for item in included where !formatKeys.contains(item.format) { formatKeys.append(item.format) }
        var sequenceKey: FormatKey?
        // A square clip counts as the 16:9 frame it fills, its height tall: a cut of 1080×1080
        // action-camera clips made a 720p project when its width was taken instead.
        if let size = Self.mostCommon(spineItems.map { item -> Size in
            item.source.isSquare ? Size(width: item.format.height * 16 / 9, height: item.format.height) : Size(width: item.format.width, height: item.format.height)
        }),
           let common = Self.mostCommon(spineItems.map(\.rate)) {
            let rate = FrameRate.standardRates[common] != nil ? common : FrameRate.nearestStandardRate(common)
            let preset = FrameRate.sequenceFormat(width: size.width, height: size.height, rate: rate)
            // Its own resource, so its colour space never describes a clip.
            let key = FormatKey(width: preset.width, height: preset.height, rate: rate, sequence: true)
            formatKeys.append(key)
            sequenceKey = key
        } else if !voiceovers.isEmpty {
            // Only voiceovers: their compounds still need a project format, 1080p at 30.
            let key = FormatKey(width: 1920, height: 1080, rate: RationalRate(num: 30, den: 1), sequence: true)
            formatKeys.append(key)
            sequenceKey = key
        }
        var formatIds: [FormatKey: String] = [:], formats: [HandoffFormat] = []
        for (index, key) in formatKeys.enumerated() {
            let id = "r\(index + 1)"
            formatIds[key] = id
            formats.append(HandoffFormat(id: id, width: key.width, height: key.height, rate: key.rate, colorSpace: key.sequence ? HandoffFormat.rec709 : nil))
        }
        var assetIds: [String: String] = [:]
        for (index, item) in included.enumerated() { assetIds[item.clip.id] = "r\(formatKeys.count + index + 1)" }

        // The spine.
        var spine: [HandoffSpineClip] = []
        var takes: [HandoffTake] = []
        var voiceoverAssets: [HandoffAsset] = []
        var overlayFormats: [HandoffFormat] = [], overlayEffects: [HandoffEffect] = [], overlayAssets: [HandoffAsset] = []
        var segmentSpans: [String: [HandoffKeyword]] = [:]
        if let sequenceKey {
            // Voiceover recordings follow the camera files (so no id moves when there are none), each
            // file once; a voiceover's compound plays its pieces back to back.
            var voiceoverTakes: [(number: Int, voiceover: HandoffVoiceover, sequence: HandoffSequence, map: HandoffTimeMap, sampleRates: [Int])] = []
            var recordingAssets: [String: String] = [:]
            let role = options.audioRole(camera: "Voiceover")
            for voiceover in voiceovers {
                guard let compound = Self.voiceoverCompound(voiceover, rate: sequenceKey.rate, role: role, asset: { recording, samples in
                    let path = recording.file.standardizedFileURL.path
                    if let known = recordingAssets[path] { return known }
                    let assetId = "r\(formatKeys.count + included.count + voiceoverAssets.count + 1)"
                    voiceoverAssets.append(Self.recordingAsset(id: assetId, recording: recording, samples: samples, voiceover: voiceover, role: role,
                                                               rootPath: rootPath, volumeUUID: shoot.root.volumeUUID))
                    recordingAssets[path] = assetId
                    return assetId
                }) else { continue }
                voiceoverTakes.append((voiceover.number, voiceover, HandoffSequence(formatId: formatIds[sequenceKey]!, spine: compound.spine),
                                       compound.map, compound.sampleRates))
            }
            voiceoverTakes = voiceoverTakes.enumerated().sorted { ($0.element.number, $0.offset) < ($1.element.number, $1.offset) }.map(\.element)
            // Their overlay, after every recording, so no recording's id depends on it.
            var overlay = OverlayResources(firstId: formatKeys.count + included.count + voiceoverAssets.count + 1, cameraFormats: formatIds,
                                           rootPath: rootPath, volumeUUID: shoot.root.volumeUUID)
            for index in voiceoverTakes.indices where !voiceoverTakes[index].voiceover.overlay.isEmpty {
                let take = voiceoverTakes[index]
                voiceoverTakes[index].sequence.spine = overlay.place(take.voiceover, on: take.sequence.spine, map: take.map, sampleRates: take.sampleRates)
            }
            overlayFormats = overlay.formats; overlayEffects = overlay.effects; overlayAssets = overlay.assets
            let planning = segments.map { segment in
                HandoffPlanning.Segment(name: segment.title, placements: segment.clips.compactMap { placement -> HandoffPlanning.Placement? in
                    guard let item = byClip[placement.clipId] else { return nil }
                    var planned = HandoffPlanning.Placement(assetId: assetIds[item.clip.id]!, formatId: formatIds[item.format]!, sourceRate: item.rate,
                                                            sourceDurationUs: item.source.durationUs, assetStartFrames: item.startFrames,
                                                            audioRole: item.audioRole(options), ranges: placement.edit.ranges.map(Self.interval))
                    planned.scale = options.fillSquareClips ? Self.fillScale(item.source, sequenceWidth: sequenceKey.width, sequenceHeight: sequenceKey.height) : nil
                    return planned
                })
            }
            // The take each part plays: the chosen one, else the first (as the Cut timeline plays).
            let inEdit = Self.editTakes(segments)
            let nextID = { "r\(formatKeys.count + included.count + voiceoverAssets.count + overlayFormats.count + overlayEffects.count + overlayAssets.count + takes.count + 1)" }
            if options.cutPresentation == .combinedProject {
                spine = HandoffPlanning.spine(segments.indices.filter { inEdit.contains(segments[$0].id) }.map { planning[$0] }, sequenceRate: sequenceKey.rate)
            } else if options.cutPresentation == .sections {
                // Runs of segments sharing a scene title are one section, in cut order.
                var runs: [(title: String, indices: [Int])] = []
                for (index, segment) in segments.enumerated() {
                    let title = segment.sceneTitle ?? segment.title
                    if let last = runs.last, last.title == title { runs[runs.count - 1].indices.append(index) } else { runs.append((title, [index])) }
                }
                var usedNames: [String: Int] = [:]
                func unique(_ base: String) -> String {
                    usedNames[base, default: 0] += 1
                    return usedNames[base] == 1 ? base : "\(base) · \(usedNames[base]!)"
                }
                // Voiceovers go in by number: each before the first section numbered above it.
                var pending = voiceoverTakes[...]
                func placeVoiceovers(below number: Int?) {
                    while let next = pending.first, number.map({ next.number < $0 }) ?? true {
                        takes.append(HandoffTake(id: nextID(), segmentId: next.voiceover.id, name: unique(next.voiceover.name), sequence: next.sequence))
                        pending.removeFirst()
                    }
                }
                for run in runs {
                    if let number = Self.sectionNumber(run.title) { placeVoiceovers(below: number) }
                    let edited = run.indices.filter { inEdit.contains(segments[$0].id) }
                    let sectionSpine = HandoffPlanning.spine(edited.map { planning[$0] }, sequenceRate: sequenceKey.rate)
                    if let first = edited.first, !sectionSpine.isEmpty {
                        takes.append(HandoffTake(id: nextID(), segmentId: segments[first].id, name: unique(HandoffPlanning.clean(run.title)),
                                                 sequence: HandoffSequence(formatId: formatIds[sequenceKey]!, spine: sectionSpine)))
                    }
                    for index in run.indices where !inEdit.contains(segments[index].id) {
                        let alternative = HandoffPlanning.spine([planning[index]], sequenceRate: sequenceKey.rate)
                        guard !alternative.isEmpty else { continue }
                        takes.append(HandoffTake(id: nextID(), segmentId: segments[index].id,
                                                 name: unique("\(HandoffPlanning.clean(run.title)) – \(HandoffPlanning.clean(segments[index].title)) (alternative)"),
                                                 sequence: HandoffSequence(formatId: formatIds[sequenceKey]!, spine: alternative)))
                    }
                }
                placeVoiceovers(below: nil)
            } else {
                let takeSpines = planning.map { HandoffPlanning.spine([$0], sequenceRate: sequenceKey.rate) }
                var usedTakeNames: [String: Int] = [:]
                for (index, segment) in segments.enumerated() {
                    // Preferred: only the take in the edit of each part (chosen, else its first).
                    if options.cutPresentation == .preferredTakes && !inEdit.contains(segment.id) { continue }
                    let takeSpine = takeSpines[index]
                    guard !takeSpine.isEmpty else { continue }
                    let title = HandoffPlanning.clean(segment.title)
                    let baseName = title.isEmpty ? "Take \(index + 1)" : title
                    usedTakeNames[baseName, default: 0] += 1
                    let count = usedTakeNames[baseName]!
                    let name = count == 1 ? baseName : "\(baseName) · \(count)"
                    takes.append(HandoffTake(id: "r\(formatKeys.count + included.count + takes.count + 1)", segmentId: segment.id,
                                             name: name, sequence: HandoffSequence(formatId: formatIds[sequenceKey]!, spine: takeSpine)))
                }
            }
            segmentSpans = Self.segmentSpans(segments, byClip: byClip, sequenceRate: sequenceKey.rate)
        }

        // Assets, carrying the event clip's keywords and markers.
        let assets = included.map { item -> HandoffAsset in
            Self.eventAsset(item, id: assetIds[item.clip.id]!, formatId: formatIds[item.format]!, rootPath: rootPath, volumeUUID: shoot.root.volumeUUID,
                            options: options, words: words, segmentSpans: segmentSpans[item.clip.id] ?? [])
        } + voiceoverAssets + overlayAssets

        let sequence = spine.isEmpty ? nil : HandoffSequence(formatId: formatIds[sequenceKey!]!, spine: spine)
        let handoff = Handoff(shootName: shoot.name, generatedAt: Self.timestamp(generatedAt), generator: generator, options: options,
                              formats: formats + overlayFormats, assets: assets, sequence: sequence, takes: takes, notes: notes,
                              effects: overlayEffects.isEmpty ? nil : overlayEffects)
        if options.projectOnly && sequence == nil && takes.isEmpty { throw CoreError.invalid("The rough cut is empty, so there is no edit to hand off.") }
        if options.cutPresentation == .preferredTakes && takes.isEmpty {
            throw CoreError.invalid("Choose a preferred take before exporting selected takes.")
        }
        if included.isEmpty { throw CoreError.invalid("None of this shoot's clips can be handed off. Check that the drive is connected.") }
        try handoff.validate()
        return handoff
    }

    // MARK: Parts shared with the video's handoff (`makeVideo`)

    /// The shoot's usable clips in event order (camera, then as shot on the corrected clock), and a
    /// note for each clip left out or to check.
    static func includedClips(_ shoot: Shoot, mediaStatus: (ShootClip) -> ClipMediaStatus) -> (included: [Included], notes: [HandoffNote]) {
        let cameras = Dictionary(shoot.cameras.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        // Which clips go in, in event order.
        let ordered = shoot.clips.enumerated().sorted { a, b in
            let ca = cameras[a.element.cameraId]?.sortOrder ?? .max, cb = cameras[b.element.cameraId]?.sortOrder ?? .max
            if ca != cb { return ca < cb }
            let ka = a.element.captureOrderKey, kb = b.element.captureOrderKey
            return ka < kb ? true : kb < ka ? false : a.offset < b.offset
        }.map(\.element)
        var included: [Included] = [], notes: [HandoffNote] = []
        for clip in ordered {
            let leftOut = " It is left out of the handoff."
            guard let source = clip.source else {
                notes.append(HandoffNote(kind: .unprobed, clipId: clip.id, text: "\(clip.filename) has not been probed yet." + leftOut)); continue
            }
            switch mediaStatus(clip) {
            case .offline:
                notes.append(HandoffNote(kind: .offline, clipId: clip.id, text: "\(clip.filename) cannot be found on the drive." + leftOut)); continue
            case let .changed(message):
                notes.append(HandoffNote(kind: .changed, clipId: clip.id, text: message + leftOut)); continue
            case .unprobed:
                notes.append(HandoffNote(kind: .unprobed, clipId: clip.id, text: "\(clip.filename) has not been probed yet." + leftOut)); continue
            case .available: break
            }
            let rate = FrameRate.placementRate(source.frameRate, variable: source.isVariableFrameRate)
            let durationFrames = FrameRate.floorFrames(us: source.durationUs, rate: rate)
            guard (try? source.validate()) != nil, durationFrames >= 1 else {
                notes.append(HandoffNote(kind: .unprobed, clipId: clip.id, text: "\(clip.filename) is too short or its probe is unusable." + leftOut)); continue
            }
            if source.isVariableFrameRate {
                notes.append(HandoffNote(kind: .vfr, clipId: clip.id, text: "\(clip.filename) has a variable frame rate; its times were placed on the \(Self.rateText(rate)) fps grid. Check it in Final Cut."))
            }
            if source.timecodeStart == nil {
                notes.append(HandoffNote(kind: .noTimecode, clipId: clip.id, text: "\(clip.filename) has no embedded timecode, so it starts at 0s."))
            }
            included.append(Included(clip: clip, source: source, camera: cameras[clip.cameraId], rate: rate,
                                     format: FormatKey(width: source.width, height: source.height, rate: rate),
                                     startFrames: Self.startFrames(source, at: rate), durationFrames: durationFrames))
        }
        return (included, notes)
    }

    /// One camera file's asset and event clip: its `FootageKeywords` over the whole clip, then
    /// `segmentSpans` (each segment's title over the part of the clip it uses), a marker per
    /// transcript sentence, Codex's description as its note.
    static func eventAsset(_ item: Included, id: String, formatId: String, rootPath: String, volumeUUID: String?, options: HandoffOptions,
                           words: (String) -> [TranscriptWord]?, segmentSpans: [HandoffKeyword]) -> HandoffAsset {
        let start = FrameRate.timeString(frames: item.startFrames, rate: item.rate)
        let duration = FrameRate.timeString(frames: item.durationFrames, rate: item.rate)
        let audio = item.source.audio
        let sentences = words(item.clip.id).map(ShootTranscript.sentences(in:)) ?? []
        return HandoffAsset(
            id: id, name: item.clip.filename,
            src: HandoffPlanning.fileURI(absolutePath: rootPath + "/" + item.clip.relativePath),
            formatId: formatId, start: start, duration: duration, hasVideo: true, hasAudio: audio != nil,
            audioSources: audio.map { _ in 1 }, audioChannels: audio?.channels, audioRate: audio.flatMap { FrameRate.audioRateLabel(hz: $0.sampleRateHz) },
            tcFormat: item.source.timecodeStart?.dropFrame == true ? .df : .ndf, audioRole: item.audioRole(options),
            clipId: item.clip.id, fingerprint: item.source.fingerprint, relativePath: item.clip.relativePath, volumeUUID: volumeUUID,
            keywords: HandoffPlanning.keywords(FootageKeywords.keywords(for: item.clip, camera: item.camera?.name), start: start, duration: duration)
                + segmentSpans,
            markers: HandoffPlanning.sentenceMarkers(sentences, clipStartFrames: item.startFrames, clipDurationFrames: item.durationFrames, rate: item.rate),
            note: FootageKeywords.description(for: item.clip))
    }

    /// Each segment's title over the span of the clip it uses, for the event clip, by clip id.
    /// `title` names it otherwise: the video's export names it after its block (`01 Intro`), as
    /// the block's overlay is, so both are in one collection.
    static func segmentSpans(_ segments: [CutSegment], byClip: [String: Included], sequenceRate: RationalRate,
                             title: (CutSegment) -> String = \.title) -> [String: [HandoffKeyword]] {
        var segmentSpans: [String: [HandoffKeyword]] = [:]
        for segment in segments {
            let title = HandoffPlanning.clean(title(segment))
            for placement in segment.clips {
                guard let item = byClip[placement.clipId] else { continue }
                // The rough cut's segments are the phases: the full-length phase keyword says it already.
                if let phase = item.clip.phase, HandoffPlanning.clean(phase).lowercased() == title.lowercased() { continue }
                let plan = HandoffPlanning.planRanges(placement.edit.ranges.map(Self.interval), sourceDurationUs: item.source.durationUs,
                                                      sourceRate: item.rate, sequenceRate: sequenceRate)
                guard let first = plan.ranges.map(\.sourceStartFrame).min(),
                      let end = plan.ranges.map({ $0.sourceStartFrame + $0.sourceFrames }).max() else { continue }
                let keyword = HandoffKeyword(start: FrameRate.timeString(frames: item.startFrames + first, rate: item.rate),
                                             duration: FrameRate.timeString(frames: end - first, rate: item.rate), value: title)
                if !(segmentSpans[item.clip.id] ?? []).contains(keyword) { segmentSpans[item.clip.id, default: []].append(keyword) }
            }
        }
        return segmentSpans
    }

    /// A voiceover's compound: one clip per kept piece, back to back, and where each piece's words
    /// are on the voiceover's cut (its time map, for the overlay), with each piece's recording's rate.
    struct VoiceoverCompound {
        var spine: [HandoffSpineClip]
        var map: HandoffTimeMap
        var sampleRates: [Int]
    }

    /// `asset` gives the id of a recording's asset, making it the first time: it is asked only for a
    /// piece that is placed, in playing order. Nil when nothing is kept.
    ///
    /// Holds (`HandoffVoiceover.holds`): each a `<gap>` named "Hold" at its place, its length in whole
    /// frames (rounded), a piece it falls inside split there on the recording's sample; the sound fades
    /// out before it and in after it as at a cut. The map has the gap as a piece of its own (from its own
    /// time 0), so an overlay item in the hold is connected to the gap, and every piece after it is
    /// later by the holds before it: the overlay's times have them in. With no holds, as before.
    static func voiceoverCompound(_ voiceover: HandoffVoiceover, rate: RationalRate, role: String,
                                  asset: (HandoffVoiceover.Recording, _ samples: Int64) -> String) -> VoiceoverCompound? {
        var clips: [HandoffSpineClip] = [], offset: Int64 = 0
        // Each clip's recording and its kept samples, to tell a cut from a piece that goes straight on; nil for a hold.
        var kept: [(recording: String, first: Int64, end: Int64)?] = []
        // Where each clip's words are on the voiceover's cut, for its overlay; and its recording's rate.
        var mapPieces: [HandoffTimeMap.Piece] = [], sampleRates: [Int] = [], cut: Int64 = 0
        // The holds in order on the cut, and how much later they make what follows.
        let holds = voiceover.holds.enumerated().filter { $0.element.durationUs > 0 }
            .sorted { ($0.element.atUs, $0.offset) < ($1.element.atUs, $1.offset) }.map(\.element)
        var nextHold = 0, shift: Int64 = 0
        func gap(_ hold: HandoffVoiceover.Hold) {
            let frames = max(1, Int64((Double(hold.durationUs) * rate.fps / 1_000_000).rounded()))
            clips.append(.gap(offset: FrameRate.timeString(frames: offset, rate: rate), duration: FrameRate.timeString(frames: frames, rate: rate), name: "Hold"))
            kept.append(nil)
            mapPieces.append(HandoffTimeMap.Piece(cutStartUs: hold.atUs + shift, cutEndUs: hold.atUs + shift + hold.durationUs, recordingStartUs: 0,
                                                  clipStart: .zero, offsetFrames: offset, frames: frames))
            sampleRates.append(Int(VoiceoverPlan.sampleRate))
            offset += frames; shift += hold.durationUs
        }
        func place(_ recording: HandoffVoiceover.Recording, startUs: Int64, endUs: Int64, cutStart: Int64, cutEnd: Int64) {
            let samples = HandoffPlanning.samples(us: recording.durationUs, sampleRate: recording.sampleRate)
            guard let planned = HandoffPlanning.voiceoverPiece(startUs: startUs, endUs: endUs, recordingSamples: samples,
                                                               sampleRate: recording.sampleRate, sequenceRate: rate) else { return }
            let assetId = asset(recording, samples)
            clips.append(HandoffSpineClip(assetId: assetId, offset: FrameRate.timeString(frames: offset, rate: rate), start: planned.start,
                                          duration: FrameRate.timeString(frames: planned.frames, rate: rate), formatId: nil, audioRole: role))
            let hz = Int64(recording.sampleRate)
            kept.append((recording.id, FrameRate.mulDivFloor(startUs, hz, 1_000_000), -FrameRate.mulDivFloor(-endUs, hz, 1_000_000)))
            mapPieces.append(HandoffTimeMap.Piece(cutStartUs: cutStart + shift, cutEndUs: cutEnd + shift, recordingStartUs: startUs,
                                                  clipStart: RationalTime(fcpxml: planned.start)!, offsetFrames: offset, frames: planned.frames))
            sampleRates.append(recording.sampleRate)
            offset += planned.frames
        }
        for piece in voiceover.pieces {
            let cutStart = cut
            cut += max(piece.endUs - piece.startUs, 0)
            while nextHold < holds.count, holds[nextHold].atUs <= cutStart { gap(holds[nextHold]); nextHold += 1 }
            guard let recording = voiceover.recordings.first(where: { $0.id == piece.recordingId }) else { continue }
            // A hold inside the piece splits it there, on the recording's sample.
            var from = piece.startUs, fromCut = cutStart
            while nextHold < holds.count, holds[nextHold].atUs < cut {
                let hold = holds[nextHold], hz = Int64(recording.sampleRate)
                let split = AudioService.microseconds(frames: AudioService.frame(us: piece.startUs + (hold.atUs - cutStart), sampleRate: hz), sampleRate: hz)
                if split > from {
                    place(recording, startUs: from, endUs: split, cutStart: fromCut, cutEnd: hold.atUs)
                    from = split; fromCut = hold.atUs
                }
                gap(hold); nextHold += 1
            }
            if piece.endUs > from { place(recording, startUs: from, endUs: piece.endUs, cutStart: fromCut, cutEnd: cut) }
        }
        while nextHold < holds.count { gap(holds[nextHold]); nextHold += 1 }
        guard kept.contains(where: { $0 != nil }) else { return nil }
        // A fade out and in on every cut, as the render crossfades it (`JoinPass`), so no join
        // clicks in Final Cut. A piece that goes straight on from the one before needs none; one
        // beside a hold fades into it and out of it.
        for index in clips.indices.dropLast() {
            switch (kept[index], kept[index + 1]) {
            case let (before?, after?):
                guard before.recording != after.recording || before.end != after.first else { continue }
                clips[index].fadeOut = HandoffPlanning.voiceoverFade
                clips[index + 1].fadeIn = HandoffPlanning.voiceoverFade
            case (.some, nil): clips[index].fadeOut = HandoffPlanning.voiceoverFade
            case (nil, .some): clips[index + 1].fadeIn = HandoffPlanning.voiceoverFade
            case (nil, nil): continue
            }
        }
        return VoiceoverCompound(spine: clips, map: HandoffTimeMap(pieces: mapPieces, rate: rate), sampleRates: sampleRates)
    }

    /// A voiceover recording's asset: audio only, whole, its length in samples, the voiceover's name as
    /// a keyword over it; named as its take is, else as its file. `relativePath` is from the root when
    /// the file is inside it.
    static func recordingAsset(id: String, recording: HandoffVoiceover.Recording, samples: Int64, voiceover: HandoffVoiceover, role: String,
                               rootPath: String, volumeUUID: String?) -> HandoffAsset {
        let path = recording.file.standardizedFileURL.path
        let duration = FrameRate.timeString(frames: samples, rate: RationalRate(num: Int64(recording.sampleRate), den: 1))
        return HandoffAsset(
            id: id, name: recording.name ?? recording.file.lastPathComponent, src: HandoffPlanning.fileURI(absolutePath: path), formatId: nil,
            start: "0s", duration: duration, hasVideo: false, hasAudio: true, audioSources: 1, audioChannels: recording.channels,
            audioRate: FrameRate.audioRateLabel(hz: recording.sampleRate), audioRole: role,
            clipId: "\(HandoffVoiceover.clipIdPrefix)\(voiceover.id)/\(recording.id)", fingerprint: "",
            relativePath: Self.relativePath(path, root: rootPath), volumeUUID: volumeUUID,
            keywords: HandoffPlanning.keywords([voiceover.name], start: "0s", duration: duration))
    }

    struct FormatKey: Hashable { var width: Int; var height: Int; var rate: RationalRate; var sequence = false }

    /// An overlay item the builder can place: a file and what was probed of it, except a placeholder.
    static func usable(_ item: HandoffOverlayItem) -> Bool {
        guard Contract.identifier(item.id), item.endUs > item.startUs, item.startUs >= 0, item.sourceStartUs >= 0, item.lane != 0,
              !HandoffPlanning.clean(item.label).isEmpty else { return false }
        if item.kind == .placeholder { return true }
        if item.kind == .sound {
            guard item.sounds.count == 1, let sound = item.sounds.first else { return false }
            return item.lane < 0 && sound.file.isFileURL && sound.sampleRate > 0 && FrameRate.audioRateLabel(hz: sound.sampleRate) != nil
                && (1...64).contains(sound.channels) && sound.durationUs > 0 && sound.level.isFinite
        }
        guard let file = item.file, file.isFileURL, let media = item.media, media.width > 0, media.height > 0, media.width <= 16_384, media.height <= 16_384
        else { return false }
        if item.kind == .still { return media.isStill }
        guard let rate = media.rate?.reduced, rate.num > 0, rate.den > 0, media.frames > 0 else { return false }
        return item.kind == .made ? media.audioChannels == nil : media.audioChannels.map { (1...64).contains($0) && media.audioSampleRate.flatMap(FrameRate.audioRateLabel) != nil } ?? true
    }

    /// The overlay's resources as they are made, ids running on from `firstId`, and each block's
    /// overlay connected: on its voiceover's pieces (the sections export), or on its compound's
    /// ref-clip (the video's, `makeVideo`).
    struct OverlayResources {
        var next: Int
        let cameraFormats: [FormatKey: String]
        let rootPath: String
        let volumeUUID: String?
        var formats: [HandoffFormat] = []
        var effects: [HandoffEffect] = []
        var assets: [HandoffAsset] = []
        var styles = 0
        private var formatIds: [String: String] = [:], assetIds: [String: String] = [:]
        init(firstId: Int, cameraFormats: [FormatKey: String], rootPath: String, volumeUUID: String?) {
            next = firstId; self.cameraFormats = cameraFormats; self.rootPath = rootPath; self.volumeUUID = volumeUUID
        }
        mutating func nextId() -> String { defer { next += 1 }; return "r\(next)" }

        /// Basic Title's effect id, made the first time a title needs it.
        mutating func basicTitle() -> String {
            if let known = effects.first(where: { $0.name == "Basic Title" }) { return known.id }
            let effect = HandoffEffect.basicTitle(id: nextId())
            effects.append(effect)
            return effect.id
        }

        /// A picture shape's format: a camera file's when one matches, else its own.
        mutating func format(_ media: HandoffOverlayItem.Media) -> String {
            if let rate = media.rate?.reduced, let known = cameraFormats[FormatKey(width: media.width, height: media.height, rate: rate)] { return known }
            let key = "\(media.width)x\(media.height)@\(media.rate?.reduced.description ?? "still")"
            if let known = formatIds[key] { return known }
            let id = nextId()
            formats.append(media.rate.map { HandoffFormat(id: id, width: media.width, height: media.height, rate: $0.reduced) }
                           ?? HandoffFormat.still(id: id, width: media.width, height: media.height))
            formatIds[key] = id
            return id
        }

        /// Each file once. `owner` is the block the item is over: its id names a made animation's
        /// clip (`animation:<id>/<item>`), its name is the keyword over the event clip, one per
        /// block a file is used in.
        mutating func makeAsset(_ item: HandoffOverlayItem, owner: (id: String, name: String)) -> HandoffAsset {
            let file = item.file!, media = item.media!, path = file.standardizedFileURL.path
            if let known = assetIds[path] { return addOwner(owner.name, to: known) }
            let formatId = format(media), id = nextId()
            let made = item.kind == .made
            let duration = media.rate.map { FrameRate.timeString(frames: media.frames, rate: $0.reduced) } ?? "0s"
            let audio = media.isStill ? nil : media.audioChannels
            let relativePath = Handoff.relativePath(path, root: rootPath)
            let asset = HandoffAsset(
                id: id, name: item.assetName ?? file.lastPathComponent, src: HandoffPlanning.fileURI(absolutePath: path), formatId: formatId,
                start: "0s", duration: duration, hasVideo: true, hasAudio: audio != nil, audioSources: audio.map { _ in 1 }, audioChannels: audio,
                audioRate: audio == nil ? nil : media.audioSampleRate.flatMap(FrameRate.audioRateLabel), audioRole: audio == nil ? nil : "effects",
                clipId: made ? "\(HandoffOverlayItem.animationClipIdPrefix)\(owner.id)/\(item.id)" : "\(HandoffOverlayItem.foundClipIdPrefix)\(item.foundClipId ?? item.id)",
                // Inside the root (a copy in its exports or `CutGood Media`), it moves with the root's drive.
                fingerprint: "", relativePath: relativePath, volumeUUID: relativePath.hasPrefix("/") ? nil : volumeUUID,
                keywords: media.isStill ? [] : HandoffPlanning.keywords([owner.name], start: "0s", duration: duration))
            assets.append(asset)
            assetIds[path] = id
            return asset
        }

        /// A made animation's sound effect: audio only, whole, its length in samples, on `effects`
        /// (`HandoffOverlayItem.Sound`). Each file once.
        mutating func makeSoundAsset(_ sound: HandoffOverlayItem.Sound, clipId: String, owner: (id: String, name: String)) -> HandoffAsset {
            let path = sound.file.standardizedFileURL.path
            if let known = assetIds[path] { return addOwner(owner.name, to: known) }
            let id = nextId()
            let samples = HandoffPlanning.samples(us: sound.durationUs, sampleRate: sound.sampleRate)
            let duration = FrameRate.timeString(frames: samples, rate: RationalRate(num: Int64(sound.sampleRate), den: 1))
            let relativePath = Handoff.relativePath(path, root: rootPath)
            let asset = HandoffAsset(
                id: id, name: sound.file.lastPathComponent, src: HandoffPlanning.fileURI(absolutePath: path), formatId: nil,
                start: "0s", duration: duration, hasVideo: false, hasAudio: true, audioSources: 1, audioChannels: sound.channels,
                audioRate: FrameRate.audioRateLabel(hz: sound.sampleRate), audioRole: "effects", clipId: clipId, fingerprint: "",
                relativePath: relativePath, volumeUUID: relativePath.hasPrefix("/") ? nil : volumeUUID,
                keywords: HandoffPlanning.keywords([owner.name], start: "0s", duration: duration))
            assets.append(asset)
            assetIds[path] = id
            return asset
        }

        /// The asset `id`, with `name` over the whole of it as well, unless it is a still (no event
        /// clip) or has it already.
        mutating func addOwner(_ name: String, to id: String) -> HandoffAsset {
            let index = assets.firstIndex { $0.id == id }!
            let asset = assets[index]
            guard !asset.isStill, let whole = asset.keywords.first else { return asset }
            assets[index].keywords = HandoffPlanning.keywords(asset.keywords.map(\.value) + [name], start: whole.start, duration: whole.duration)
            return assets[index]
        }

        /// One item placed: the piece of the map it is anchored on and where it starts in the
        /// compound, the connected element, and its beat's marker (at the same offset) when it has a beat.
        struct Connection {
            var anchored: OverlayAnchor.AnchoredItem
            var element: HandoffConnected
            var marker: HandoffMarker?
        }

        /// `items` through `map`, in order: each connected item and its beat's marker, their offsets
        /// given by `offset` (in the time of the parent they will be connected to).
        /// `canvas`: the project's frame, for footage shown cropped (`HandoffOverlayItem.crop`); without it a crop is left off.
        mutating func connect(_ items: [HandoffOverlayItem], owner: (id: String, name: String), map: HandoffTimeMap, canvas: CGSize? = nil,
                              offset offsetText: (OverlayAnchor.AnchoredItem) -> String) -> [Connection] {
            let rate = map.rate, oneFrame = FrameRate.frameDurationString(rate)
            var result: [Connection] = []
            // Lanes under the picture for sound effects, each with the frames its sounds take (compound frames):
            // a sound goes on the first lane it overlaps nothing on.
            var soundLanes: [[Range<Int64>]] = []
            // The stills take turns: the first pushes in, the next pulls out (`HandoffConnected.stillZoom`).
            let stills = items.filter { $0.kind == .still }.sorted { ($0.startUs, $0.id) < ($1.startUs, $1.id) }.map(\.id)
            func soundLane(_ frames: Range<Int64>) -> Int {
                let lane = soundLanes.firstIndex { $0.allSatisfy { !$0.overlaps(frames) } } ?? soundLanes.count
                if lane == soundLanes.count { soundLanes.append([]) }
                soundLanes[lane].append(frames)
                return lane
            }
            for anchored in OverlayAnchor.plan(map: map, items: items.map { TimeIntervalUs(startUs: $0.startUs, endUs: $0.endUs) }) {
                let item = items[anchored.item]
                let offset = offsetText(anchored)
                let label = HandoffPlanning.clean(item.label)
                var frames = anchored.durationFrames
                let connected: HandoffConnected
                if item.kind == .sound {
                    // A moment's sound effect: where its word is in the compound (through the pieces, on a
                    // frame), whole frames of it, under the picture, at its level. No marker: its beat has one.
                    guard let sound = item.sounds.first else { continue }
                    let length = min(FrameRate.floorFrames(us: sound.durationUs, rate: rate), map.frames - anchored.startFrames)
                    guard length >= 1 else { continue }
                    var placed = anchored
                    placed.endFrames = placed.startFrames + length
                    let lane = soundLane(placed.startFrames..<placed.endFrames)
                    let asset = makeSoundAsset(sound, clipId: "\(HandoffOverlayItem.soundClipIdPrefix)\(owner.id)/\(item.id)/\(sound.id)", owner: owner)
                    var clip = HandoffConnected(kind: .clip, ref: asset.id, lane: -(lane + 1), offset: offset, name: label,
                                                start: "0s", duration: FrameRate.timeString(frames: length, rate: rate), tcFormat: .ndf, audioRole: "effects")
                    clip.volume = Handoff.volume(dB: sound.level)
                    result.append(Connection(anchored: placed, element: clip, marker: nil))
                    continue
                }
                switch item.kind {
                case .sound:
                    continue
                case .placeholder:
                    styles += 1
                    connected = HandoffConnected(kind: .title, ref: basicTitle(), lane: item.lane, offset: offset, name: label,
                                                 duration: FrameRate.timeString(frames: frames, rate: rate), text: label, textStyleId: "ts\(styles)")
                case .still:
                    let asset = makeAsset(item, owner: owner)
                    var still = HandoffConnected(kind: .still, ref: asset.id, lane: item.lane, offset: offset, name: label,
                                                 duration: FrameRate.timeString(frames: frames, rate: rate))
                    // A still slowly zooms around its size, in or out in turn, as the preview shows it.
                    still.zoom = HandoffConnected.stillZoom(scale: item.scale, pushIn: (stills.firstIndex(of: item.id) ?? 0) % 2 == 0)
                    connected = still
                case .footage:
                    // Trimmed to its moment, never past the end of the file: slid earlier when it would be.
                    let asset = makeAsset(item, owner: owner), media = item.media!, source = media.rate!.reduced
                    frames = min(frames, FrameRate.sequenceFrames(sourceFrames: media.frames, source: source, sequence: rate))
                    guard frames >= 1 else { continue }
                    let needed = -FrameRate.mulDivFloor(-frames, source.num * rate.den, source.den * rate.num)
                    let start = min(FrameRate.floorFrames(us: item.sourceStartUs, rate: source), max(0, media.frames - needed))
                    var clip = HandoffConnected(kind: .clip, ref: asset.id, lane: item.lane, offset: offset, name: label,
                                                start: FrameRate.timeString(frames: start, rate: source), duration: FrameRate.timeString(frames: frames, rate: rate),
                                                formatId: asset.formatId, tcFormat: .ndf, audioRole: asset.audioRole)
                    // Its own sound turned off (`HandoffOverlayItem.volumeDB`): kept, at −96 dB, to turn up in Final Cut.
                    if asset.audioRole != nil, let level = item.volumeDB { clip.volume = Handoff.volume(dB: level) }
                    connected = clip
                case .made where item.speed != 1:
                    // Sped up or slowed down to fill its clip (`HandoffOverlayItem.speed`): the whole
                    // animation over the clip's frames, a straight-line retime from its start to its end
                    // (the file's end when that is within a frame of it, else as far as the speed reaches).
                    let asset = makeAsset(item, owner: owner), media = item.media!, source = media.rate!.reduced
                    // In the file's own frames: as far as the clip's frames reach at its speed.
                    let reached = Int64((Double(frames) * item.speed * Double(source.num * rate.den) / Double(source.den * rate.num)).rounded())
                    let played = abs(media.frames - reached) <= 1 ? media.frames : min(media.frames, reached)
                    var retimed = HandoffConnected(kind: .clip, ref: asset.id, lane: item.lane, offset: offset, name: label, start: "0s",
                                                   duration: FrameRate.timeString(frames: frames, rate: rate), formatId: asset.formatId, tcFormat: .ndf)
                    retimed.timeMap = [HandoffTimePoint(time: "0s", value: "0s"),
                                       HandoffTimePoint(time: FrameRate.timeString(frames: frames, rate: rate), value: FrameRate.timeString(frames: played, rate: source))]
                    connected = retimed
                case .made:
                    // Played once from its start: cut at the item's end when longer; when shorter it ends
                    // early and nothing holds or loops. A marker on the clip says by how much.
                    let asset = makeAsset(item, owner: owner), media = item.media!
                    let fileFrames = max(1, FrameRate.sequenceFrames(sourceFrames: media.frames, source: media.rate!.reduced, sequence: rate))
                    let length = min(frames, fileFrames), beat = item.beatId ?? item.id
                    var markers: [HandoffMarker] = []
                    if fileFrames != frames {
                        let by = PlacementFCPXML.amount(abs(fileFrames - frames), rate: rate)
                        let (value, note) = fileFrames > frames
                            ? ("\(beat) · animation trimmed", "The animation is \(by) longer than the beat, so its last \(by) are cut off.")
                            : ("\(beat) · animation short", "The animation is \(by) shorter than the beat: it ends \(by) early and nothing holds after it.")
                        markers.append(HandoffMarker(start: FrameRate.timeString(frames: length - 1, rate: rate), duration: oneFrame, value: value, note: note))
                    }
                    connected = HandoffConnected(kind: .clip, ref: asset.id, lane: item.lane, offset: offset, name: label, start: "0s",
                                                 duration: FrameRate.timeString(frames: length, rate: rate), formatId: asset.formatId, tcFormat: .ndf,
                                                 markers: markers)
                }
                var element = connected
                // A zooming still's size is its zoom's keyframes.
                element.scale = element.zoom == nil ? OverlayScale.fcpxml(item.scale) : nil
                // Footage shown clear of a logo bug or captions: trimmed, then scaled and moved to fill its fit as in the
                // preview, all Final Cut's own adjustments so the crop can be undone there. The transform carries the scale.
                if item.kind == .footage, let crop = item.crop, let canvas, let media = item.media, media.width > 0, media.height > 0,
                   let transform = crop.transform(picture: CGSize(width: media.width, height: media.height), canvas: canvas, scale: item.scale) {
                    element.transform = transform
                    element.scale = nil
                }
                var marker: HandoffMarker?
                if let leave = item.leaveForFinalCut {
                    // Left for Final Cut: a to-do marker in place of the beat's, to find in the timeline index.
                    // Its note: what the clip is (its label), or a placeholder's beat (its title reads the note already).
                    let about = item.kind == .placeholder ? (item.beatId.map(HandoffPlanning.clean) ?? "") : label
                    marker = HandoffMarker(start: offset, duration: oneFrame, value: HandoffPlanning.truncated(OverlayEditExport.leaveText(leave)),
                                           note: about.isEmpty ? nil : HandoffPlanning.truncated(about), completed: "0")
                } else if let beat = item.beatId.map(HandoffPlanning.clean), !beat.isEmpty {
                    marker = HandoffMarker(start: offset, duration: oneFrame, value: HandoffPlanning.truncated(beat), note: HandoffPlanning.truncated(label))
                }
                result.append(Connection(anchored: anchored, element: element, marker: marker))
                // A made animation's sound effects: each its own clip on `effects`, under the picture, at its
                // time in the animation (on a frame), at its level. Those after the clip is cut off are left out.
                guard item.kind == .made else { continue }
                // Sped up or slowed down, the whole animation shows and each sound comes at its time at that speed.
                let speed = item.speed > 0 ? item.speed : 1
                let shownFrames = speed != 1 ? frames
                    : item.media?.rate.map { min(frames, max(1, FrameRate.sequenceFrames(sourceFrames: item.media!.frames, source: $0.reduced, sequence: rate))) } ?? frames
                for sound in item.sounds where sound.sampleRate > 0 && (1...64).contains(sound.channels) && sound.file.isFileURL {
                    let at = speed == 1 ? FrameRate.floorFrames(us: max(0, sound.offsetUs), rate: rate)
                        : Int64((Double(max(0, sound.offsetUs)) / speed * Double(rate.num) / (Double(rate.den) * 1_000_000)).rounded())
                    let length = FrameRate.floorFrames(us: sound.durationUs, rate: rate)
                    guard at < shownFrames, length >= 1,
                          let offset = anchored.offset.adding(RationalTime(num: at * rate.den, den: rate.num)) else { continue }
                    var placed = anchored
                    placed.startFrames += at; placed.endFrames = placed.startFrames + length; placed.offset = offset
                    let lane = soundLane(placed.startFrames..<placed.endFrames)
                    let asset = makeSoundAsset(sound, clipId: "\(HandoffOverlayItem.soundClipIdPrefix)\(owner.id)/\(item.id)/\(sound.id)", owner: owner)
                    var clip = HandoffConnected(kind: .clip, ref: asset.id, lane: -(lane + 1), offset: offsetText(placed), name: HandoffPlanning.clean(sound.name),
                                                start: "0s", duration: FrameRate.timeString(frames: length, rate: rate), tcFormat: .ndf, audioRole: "effects")
                    clip.volume = Handoff.volume(dB: sound.level)
                    result.append(Connection(anchored: placed, element: clip, marker: nil))
                }
            }
            return result
        }

        /// `spine` (the voiceover's pieces) with its overlay connected: each item on the piece its
        /// start's words are in, at its offset in the piece's own time (on the sample), and its beat's
        /// marker there. Final Cut warns once per item here (OverlayAnchor.swift); the video's handoff
        /// connects to a compound that starts on a frame instead.
        mutating func place(_ voiceover: HandoffVoiceover, on spine: [HandoffSpineClip], map: HandoffTimeMap, sampleRates: [Int]) -> [HandoffSpineClip] {
            var spine = spine
            let connections = connect(voiceover.overlay, owner: (voiceover.id, voiceover.name), map: map) { anchored in
                OverlayAnchor.text(anchored.offset, rate: map.rate, sampleRate: sampleRates[anchored.piece])
            }
            for connection in connections {
                let piece = connection.anchored.piece
                spine[piece].connected = (spine[piece].connected ?? []) + [connection.element]
                if let marker = connection.marker { spine[piece].markers.append(marker) }
            }
            return spine
        }
    }

    /// The board number a section's title starts with (`04` in "04 Boarding"); nil without one.
    static func sectionNumber(_ title: String) -> Int? {
        let digits = HandoffPlanning.clean(title).prefix { $0.isASCII && $0.isNumber }
        return digits.isEmpty ? nil : Int(digits)
    }

    /// `path` from the shoot's root when it is inside it (a voiceover recording copied into the
    /// sidecar's exports), so "Rewrite for this Mac" can move it with the root; else `path` itself.
    static func relativePath(_ path: String, root rootPath: String) -> String {
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    /// The ids of the takes in the edit: per take group the chosen take, else its first;
    /// every segment outside a group. The Cut timeline plays exactly these.
    public static func editTakes(_ segments: [CutSegment]) -> Set<String> {
        var seen: [String: String] = [:], chosen: [String: String] = [:], result = Set<String>()
        for segment in segments {
            guard let group = segment.takeGroupID else { result.insert(segment.id); continue }
            if seen[group] == nil { seen[group] = segment.id }
            if segment.isPreferredTake, chosen[group] == nil { chosen[group] = segment.id }
        }
        for (group, first) in seen { result.insert(chosen[group] ?? first) }
        return result
    }

    /// The scale that makes a square picture fill a landscape project's width once Final Cut
    /// has fitted it to the height: the project's width over its height (`1.7778` in 16:9).
    /// Nil for any other picture or project shape.
    static func fillScale(_ source: ReferencedSource, sequenceWidth: Int, sequenceHeight: Int) -> String? {
        let size = source.displaySize
        guard size.width > 0, size.height > 0, sequenceHeight > 0, sequenceWidth > sequenceHeight,
              abs(size.width - size.height) <= max(size.width, size.height) / 50 else { return nil }
        return String(format: "%.4f", Double(sequenceWidth) / Double(sequenceHeight))
    }
    struct Size: Hashable { var width: Int; var height: Int }

    /// The value that occurs most often; the first to reach that count wins a tie.
    static func mostCommon<T: Hashable>(_ values: [T]) -> T? {
        var counts: [T: Int] = [:], best: T?, bestCount = 0
        for value in values {
            counts[value, default: 0] += 1
            if counts[value]! > bestCount { best = value; bestCount = counts[value]! }
        }
        return best
    }

    /// The timecode start in frames at the placement rate. Snapping a variable rate can change
    /// the nominal frames per second (27.6 → 29.97), so the frames are counted again.
    static func startFrames(_ source: ReferencedSource, at rate: RationalRate) -> Int64 {
        guard let start = source.timecodeStart else { return 0 }
        let from = Int64(source.frameRate.fps.rounded(.toNearestOrEven)), to = Int64(rate.fps.rounded(.toNearestOrEven))
        guard from > 0, to > 0, from != to else { return start.frames }
        return start.frames * to / from
    }

    struct Included {
        var clip: ShootClip
        var source: ReferencedSource
        var camera: CameraGroup?
        var rate: RationalRate
        var format: FormatKey
        var startFrames: Int64
        var durationFrames: Int64
        /// Nil without audio: a role on a silent clip is an import warning.
        func audioRole(_ options: HandoffOptions) -> String? {
            source.audio == nil ? nil : options.audioRole(camera: camera?.name ?? "")
        }
    }

    static func interval(_ range: SourceRange) -> TimeIntervalUs { TimeIntervalUs(startUs: range.startUs, endUs: range.endUs) }

    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    /// `29.97`, `30`, `23.976`.
    static func rateText(_ rate: RationalRate) -> String {
        if rate.den == 1 { return "\(rate.num)" }
        var text = String(format: "%.3f", rate.fps)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}

/// What the Handoff tab shows before export, derived from the document alone.
public struct HandoffReport: Equatable, Sendable {
    public struct Group: Equatable, Sendable {
        public var title: String
        /// `(label, count)` in a fixed kind order, e.g. `("offline", 2)`.
        public var items: [Item]
        public struct Item: Equatable, Sendable { public var kind: HandoffNote.Kind; public var label: String; public var count: Int }
    }
    public var assetCount: Int
    public var spineClipCount: Int
    /// Segments with at least one clip on the spine (one `Segment: …` marker each).
    public var segmentCount: Int
    public var takeCount: Int
    /// The sequence format's preset name, or its size and rate when it has none; nil for event-only.
    public var sequenceFormat: String?
    public var duration: RationalTime
    public var projectOnly: Bool
    public var groups: [Group]

    public init(_ handoff: Handoff) {
        assetCount = handoff.assets.count
        let projects = handoff.projects ?? []
        let spine = handoff.sequence?.spine ?? (projects.isEmpty ? handoff.takes.flatMap(\.sequence.spine) : projects.flatMap(\.sequence.spine))
        spineClipCount = spine.count
        takeCount = handoff.takes.count
        if handoff.options.cutPresentation == .video {
            // The video's project: one compound per block on its spine.
            segmentCount = spine.filter(\.isRefClip).count
        } else if handoff.options.cutPresentation == .reels || handoff.options.cutPresentation == .segments {
            // One project per reel, or per segment.
            segmentCount = projects.count
        } else {
            segmentCount = takeCount > 0 ? takeCount : spine.filter { $0.markers.contains { $0.value.hasPrefix("Segment: ") } }.count
        }
        if let sequence = handoff.sequence ?? handoff.takes.first?.sequence ?? projects.first?.sequence, let format = handoff.format(sequence.formatId) {
            let rate = format.frameDuration.flatMap { RationalTime(fcpxml: $0) }.map { RationalRate(num: $0.den, den: $0.num) }
            sequenceFormat = format.name ?? "\(format.width)×\(format.height)" + (rate.map { " at \(Handoff.rateText($0)) fps" } ?? "")
        } else { sequenceFormat = nil }
        duration = spine.reduce(RationalTime.zero) { total, clip in RationalTime(fcpxml: clip.duration).flatMap { total.adding($0) } ?? total }
        projectOnly = handoff.options.projectOnly
        let layout: [(String, [(HandoffNote.Kind, String)])] = [
            ("Left out", [(.offline, "offline"), (.changed, "changed"), (.unprobed, "not probed"), (.leftOut, "of the video")]),
            ("Check in Final Cut", [(.vfr, "VFR")]),
            ("Starts at 0s", [(.noTimecode, "without timecode")]),
        ]
        groups = layout.compactMap { title, kinds in
            let items = kinds.compactMap { kind, label -> Group.Item? in
                let count = Set(handoff.notes.filter { $0.kind == kind }.map(\.clipId)).count
                return count == 0 ? nil : Group.Item(kind: kind, label: label, count: count)
            }
            return items.isEmpty ? nil : Group(title: title, items: items)
        }
    }
}

/// Writing an export into the shoot's exports folder without replacing an earlier one.
public enum HandoffExport {
    /// Writes `<baseName>.fcpxmld` and `<baseName>.fcpxml` into `directory`. If either name
    /// is taken, `<baseName> 2`, `<baseName> 3`, and so on are tried until both are free.
    /// `/` and `:` in the name become `-`.
    @discardableResult
    public static func write(handoff: Handoff, to directory: URL, baseName: String) throws -> (bundle: URL, flat: URL) {
        try handoff.validate()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var base = baseName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasPrefix(".") { base.removeFirst() }
        if base.isEmpty { base = "Handoff" }
        base = String(base.prefix(200))
        for attempt in 1...10_000 {
            let name = attempt == 1 ? base : "\(base) \(attempt)"
            let bundle = directory.appendingPathComponent("\(name).fcpxmld", isDirectory: true)
            let flat = directory.appendingPathComponent("\(name).fcpxml")
            let fm = FileManager.default
            guard !fm.fileExists(atPath: bundle.path), !fm.fileExists(atPath: flat.path) else { continue }
            try FCPXMLWriter.write(handoff, bundleURL: bundle, flatURL: flat)
            return (bundle, flat)
        }
        throw CoreError.invalid("Too many exports with this name. Remove some old ones and try again.")
    }
}
