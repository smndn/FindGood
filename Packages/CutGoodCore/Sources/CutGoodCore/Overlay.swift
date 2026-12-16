import Foundation

// A voiceover segment's overlay (VIDEO_PROJECT_PHASE3.md §1): the beat sheet made from its script,
// where it is hunted in Good Junk, what came back, how it lines up with the cut, and what the editor
// picked. On disk inside `<Name>.cutgoodvideo/`:
//
//   overlay/<segmentId>/overlay.json   cutgood.overlay.v1 (this file)
//   cache/overlay-thumbs/<key hash>    the options' thumbnails, fetched once (rebuildable)
//
// Written apart from `video.json` and `voiceover.json`, like the voiceover's own state, so the
// overlay's background work never races the board's saves or the voiceover cut.

/// `overlay.json`.
public struct OverlayState: Codable, Equatable, Sendable {
    public static let schemaVersion = "cutgood.overlay.v1"

    /// The Good Junk production segment the hunts go under: a WriteGood script's own, or the one
    /// CutGood makes for a pasted script (`cutgood:<segmentId>`).
    public struct Target: Codable, Equatable, Hashable, Sendable {
        public var productionId: String
        public var segmentId: String
        /// The segment version the beats were made from; nil when Good Junk has not given one.
        public var segmentVersion: Int?
        public init(productionId: String, segmentId: String, segmentVersion: Int?) {
            self.productionId = productionId; self.segmentId = segmentId; self.segmentVersion = segmentVersion
        }
    }

    /// A hunt sent to Good Junk for this sheet.
    public struct Hunt: Codable, Equatable, Sendable, Identifiable {
        public enum Kind: String, Codable, Sendable {
            case full
            case topUp = "top-up"
            /// A kind a newer CutGood added reads as a full hunt.
            public init(from decoder: Decoder) throws {
                self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .full
            }
        }
        /// `GJHunt.id`.
        public var id: String
        public var kind: Kind
        /// The beats it hunts.
        public var beatIds: [String]
        public var at: Date
        public init(id: String, kind: Kind, beatIds: [String], at: Date) { self.id = id; self.kind = kind; self.beatIds = beatIds; self.at = at }
    }

    /// The last reconcile against the voiceover's cut.
    public struct ReconcileRecord: Codable, Equatable, Sendable {
        /// `VoiceoverStore.editHash` of the master's edit it ran over: another hash means the cut changed since.
        public var editHash: String
        public var at: Date
        /// Share of the cut's words a beat covers (0…1).
        public var covered: Double
        /// Off-script stretches no beat covers.
        public var offScriptCount: Int
        public init(editHash: String, at: Date, covered: Double, offScriptCount: Int) {
            self.editHash = editHash; self.at = at; self.covered = covered; self.offScriptCount = offScriptCount
        }
    }

    /// A clip picked for a gap by "Find in the B-roll…": from a library on a drive, not from a hunt.
    public struct GapPick: Codable, Equatable, Sendable {
        public var clipId: String
        /// broll | overlay
        public var libraryKind: String
        public var relativePath: String
        /// Where in the clip to start, in seconds.
        public var sourceStart: Double
        public init(clipId: String, libraryKind: String, relativePath: String, sourceStart: Double) {
            self.clipId = clipId; self.libraryKind = libraryKind; self.relativePath = relativePath; self.sourceStart = sourceStart
        }
    }

    /// The animation file a made beat plays (VIDEO_PROJECT_PHASE3.md §5): recorded when the animation
    /// sheet, opened for the beat from the Overlay tab, finishes a render or is told which version to
    /// use (`OverlayMade.records`), so playback and the Final Cut send read one file.
    public struct MadeAnimation: Codable, Equatable, Sendable {
        /// `AnimationIndex.id`.
        public var animationId: String
        /// The version used (`AnimationIndex.chosen`).
        public var version: Int
        /// The render, from the video package: `animations/<animation id>/v2/video.mp4`.
        public var path: String
        /// `AnimationStore.fingerprint(of:)` of the beat when recorded: another fingerprint now means
        /// the beat's words or picture changed since, and the file no longer belongs to it.
        public var beatFingerprint: String
        /// The render's sha256, read once when recorded: its identity when it is collected.
        public var sha256: String?
        public init(animationId: String, version: Int, path: String, beatFingerprint: String, sha256: String? = nil) {
            self.animationId = animationId; self.version = version; self.path = path; self.beatFingerprint = beatFingerprint; self.sha256 = sha256
        }
    }

    /// Where the overlay's work is.
    public enum Phase: Equatable, Sendable {
        /// Beats made (or being made), not hunted yet.
        case beats
        /// A hunt is out.
        case hunting
        /// Options are in; the voiceover has no checked cut to lay them over yet.
        case waitingForCut
        /// Matched against the cut: ready to choose.
        case reconciled
        /// The editor chose.
        case chosen
        case failed(String)

        public var name: String {
            switch self {
            case .beats: "beats"
            case .hunting: "hunting"
            case .waitingForCut: "waitingForCut"
            case .reconciled: "reconciled"
            case .chosen: "chosen"
            case .failed: "failed"
            }
        }
        public var message: String? { if case .failed(let message) = self { message } else { nil } }
        /// `failed` needs its message; a phase a newer CutGood added reads as `beats`, so the work starts over from what is here.
        public init(name: String, message: String?) {
            switch name {
            case "hunting": self = .hunting
            case "waitingForCut": self = .waitingForCut
            case "reconciled": self = .reconciled
            case "chosen": self = .chosen
            case "failed": self = .failed(message ?? "")
            default: self = .beats
            }
        }
    }

    public var schemaVersion: String
    public var segmentId: String
    /// The beats; nil before any were made.
    public var sheet: BeatSheet?
    /// `VoiceoverStore.scriptHash` of the script text the sheet was made from.
    public var scriptSha256: String?
    /// `BeatBreaker.promptVersion` the sheet was made with; nil for sheets made before this was kept
    /// (v2 or older). The Overlay tab offers Remake Beats for such a sheet; it is never made again by itself.
    public var beatsPrompt: String?
    /// Beats made from CutGood 0.17 count uses by shot (docs/SHOT_LANGUAGE.md): an indexed shot once in the whole
    /// video, and two shots of one long tape are two shots (`OverlayEditSeed.useKey`). Nil (and absent) for beats made
    /// before, which keep the clip rule: a clip once a segment and twice a video.
    public var countsShots: Bool?
    public var target: Target?
    /// Oldest first.
    public var hunts: [Hunt]
    /// The last options fetched, by beat id, best first: kept so options show with no network.
    public var results: [String: [GJHuntResult]]
    public var reconcile: ReconcileRecord?
    /// What the editor chose, by beat id. A beat with none gets its best-ranked option.
    public var picks: [String: OverlayPick]
    /// Clips chosen for gaps, by `Placement.gapKey`.
    public var gapPicks: [String: GapPick]
    /// The words each placed beat covers, by beat id (`OverlayAnchors.make` after a reconcile), so the
    /// overlay stays on its words when the cut changes (`OverlayPlayback.plan`). Written only when set.
    public var anchors: [String: OverlayWordAnchor]
    public var phase: Phase
    /// `VoiceoverStore.editHash` of the cut the editor chose the overlay over: when the cut moves on,
    /// the overlay is re-matched to its words but the block says the cut changed since it was chosen.
    public var chosenEditHash: String?
    /// Each made beat's animation file, by beat id (`OverlayMade`). Written only when set.
    public var made: [String: MadeAnimation]
    /// Sizes the editor set, by item key (`OverlayScale.key`): the rest take the rule's
    /// (`OverlayScale.rule`). Written only when set.
    public var scales: [String: ScaleChoice]
    /// Each moment's sounds and the editor's choices, by beat id (`MomentChoice`, OverlayMoments.swift).
    /// Written only when set.
    public var moments: [String: MomentChoice]
    /// What the editor chose about each beat's shots, by beat id (`ShotChoice`, ShotPacing.swift):
    /// one shot for the beat, or picks for its later shots. Written only when set.
    public var shots: [String: ShotChoice] = [:]
    /// The words each placed beat's mention (its `anchor`, v3) is said on, by beat id
    /// (`OverlayAnchors.mentions` after a reconcile), so the picture stays on the name when the cut
    /// changes. Written only when set.
    public var mentions: [String: OverlayWordAnchor] = [:]
    /// Options FindGood took back after sending them (`GJResultMeta.withdrawn`), by beat id: gone from
    /// the beat's options and its picks, and never taken again from any hunt. The Overlay tab says so
    /// on the beat. Written only when set.
    public var withdrawn: [String: [WithdrawnOption]] = [:]
    /// Pause Hunting: no hunt is sent and no animation queued by itself until Resume. Written only when set.
    public var paused = false
    /// The cut (`VoiceoverStore.editHash`, as `ReconcileRecord.editHash`) the beats were made from: another
    /// cut now means it changed since, and the Overlay tab offers Remake Beats. Nil for beats made from
    /// the script, before beats waited for the checked cut.
    public var beatsEditHash: String?
    /// After Clear and Start Again: nothing is made by itself until Start (Make Beats Now). Written only when set.
    public var waitForStart = false
    /// New flow: the animations, maps and charts made for each beat as options, by beat id
    /// (`OverlayMadeOptions`): the one playing is also in `made`; the rest are the clip's alternatives.
    /// Written only when set.
    public var madeOptions: [String: [OverlayMadeOption]] = [:]

    public init(segmentId: String, sheet: BeatSheet? = nil, scriptSha256: String? = nil, target: Target? = nil, hunts: [Hunt] = [],
                results: [String: [GJHuntResult]] = [:], reconcile: ReconcileRecord? = nil, picks: [String: OverlayPick] = [:],
                gapPicks: [String: GapPick] = [:], anchors: [String: OverlayWordAnchor] = [:], phase: Phase = .beats, chosenEditHash: String? = nil,
                made: [String: MadeAnimation] = [:], scales: [String: ScaleChoice] = [:], moments: [String: MomentChoice] = [:]) {
        schemaVersion = Self.schemaVersion; self.segmentId = segmentId; self.sheet = sheet; self.scriptSha256 = scriptSha256; self.target = target
        self.hunts = hunts; self.results = results; self.reconcile = reconcile; self.picks = picks; self.gapPicks = gapPicks; self.anchors = anchors; self.phase = phase
        self.chosenEditHash = chosenEditHash; self.made = made; self.scales = scales; self.moments = moments
    }

    enum CodingKeys: String, CodingKey { case schemaVersion, segmentId, sheet, scriptSha256, beatsPrompt, countsShots, target, hunts, results, reconcile, picks, gapPicks, anchors, phase, message, chosenEditHash, made, scales, moments, shots, mentions, withdrawn, paused, beatsEditHash, waitForStart, madeOptions }

    /// Fields this version does not know are ignored, so a newer CutGood's additions do not stop an
    /// older one reading the overlay; a newer schema is refused plainly.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(String.self, forKey: .schemaVersion)
        try Contract.require(schemaVersion == Self.schemaVersion, "This overlay was written by a newer CutGood.")
        segmentId = try c.decode(String.self, forKey: .segmentId)
        sheet = try c.decodeIfPresent(BeatSheet.self, forKey: .sheet)
        scriptSha256 = try c.decodeIfPresent(String.self, forKey: .scriptSha256)
        beatsPrompt = try c.decodeIfPresent(String.self, forKey: .beatsPrompt)
        countsShots = (try? c.decodeIfPresent(Bool.self, forKey: .countsShots)) ?? nil
        target = try c.decodeIfPresent(Target.self, forKey: .target)
        hunts = try c.decodeIfPresent([Hunt].self, forKey: .hunts) ?? []
        results = try c.decodeIfPresent([String: [GJHuntResult]].self, forKey: .results) ?? [:]
        reconcile = try c.decodeIfPresent(ReconcileRecord.self, forKey: .reconcile)
        picks = try c.decodeIfPresent([String: OverlayPick].self, forKey: .picks) ?? [:]
        gapPicks = try c.decodeIfPresent([String: GapPick].self, forKey: .gapPicks) ?? [:]
        anchors = try c.decodeIfPresent([String: OverlayWordAnchor].self, forKey: .anchors) ?? [:]
        phase = Phase(name: try c.decodeIfPresent(String.self, forKey: .phase) ?? "beats", message: try c.decodeIfPresent(String.self, forKey: .message))
        chosenEditHash = try c.decodeIfPresent(String.self, forKey: .chosenEditHash)
        made = try c.decodeIfPresent([String: MadeAnimation].self, forKey: .made) ?? [:]
        scales = try c.decodeIfPresent([String: ScaleChoice].self, forKey: .scales) ?? [:]
        moments = try c.decodeIfPresent([String: MomentChoice].self, forKey: .moments) ?? [:]
        shots = try c.decodeIfPresent([String: ShotChoice].self, forKey: .shots) ?? [:]
        mentions = try c.decodeIfPresent([String: OverlayWordAnchor].self, forKey: .mentions) ?? [:]
        withdrawn = try c.decodeIfPresent([String: [WithdrawnOption]].self, forKey: .withdrawn) ?? [:]
        paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        beatsEditHash = try c.decodeIfPresent(String.self, forKey: .beatsEditHash)
        waitForStart = try c.decodeIfPresent(Bool.self, forKey: .waitForStart) ?? false
        madeOptions = try c.decodeIfPresent([String: [OverlayMadeOption]].self, forKey: .madeOptions) ?? [:]
        try validate()
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion); try c.encode(segmentId, forKey: .segmentId)
        try c.encodeIfPresent(sheet, forKey: .sheet); try c.encodeIfPresent(scriptSha256, forKey: .scriptSha256)
        try c.encodeIfPresent(beatsPrompt, forKey: .beatsPrompt)
        if countsShots == true { try c.encode(true, forKey: .countsShots) }
        try c.encodeIfPresent(target, forKey: .target); try c.encode(hunts, forKey: .hunts); try c.encode(results, forKey: .results)
        try c.encodeIfPresent(reconcile, forKey: .reconcile); try c.encode(picks, forKey: .picks); try c.encode(gapPicks, forKey: .gapPicks)
        if !anchors.isEmpty { try c.encode(anchors, forKey: .anchors) }
        try c.encode(phase.name, forKey: .phase); try c.encodeIfPresent(phase.message, forKey: .message)
        try c.encodeIfPresent(chosenEditHash, forKey: .chosenEditHash)
        if !made.isEmpty { try c.encode(made, forKey: .made) }
        if !scales.isEmpty { try c.encode(scales, forKey: .scales) }
        if !moments.isEmpty { try c.encode(moments, forKey: .moments) }
        let shots = self.shots.filter { !$0.value.isEmpty }
        if !shots.isEmpty { try c.encode(shots, forKey: .shots) }
        if !mentions.isEmpty { try c.encode(mentions, forKey: .mentions) }
        if !withdrawn.isEmpty { try c.encode(withdrawn, forKey: .withdrawn) }
        if paused { try c.encode(paused, forKey: .paused) }
        try c.encodeIfPresent(beatsEditHash, forKey: .beatsEditHash)
        if waitForStart { try c.encode(waitForStart, forKey: .waitForStart) }
        let madeOptions = self.madeOptions.filter { !$0.value.isEmpty }
        if !madeOptions.isEmpty { try c.encode(madeOptions, forKey: .madeOptions) }
    }

    public static let textLimit = 2_000
    public static let huntLimit = 1_000

    public func validate() throws {
        try Contract.require(schemaVersion == Self.schemaVersion, "Unsupported overlay version.")
        try Contract.require(Contract.identifier(segmentId), "Invalid overlay segment id.")
        try Contract.require(scriptSha256.map(Contract.hash) ?? true, "Invalid script identity on the overlay.")
        func key(_ value: String) -> Bool { !value.isEmpty && value.utf8.count <= 200 && !value.contains(where: \.isNewline) }
        if let sheet {
            let ids = sheet.beats.map(\.id)
            try Contract.require(ids.allSatisfy(key) && Set(ids).count == ids.count, "The overlay's beats need distinct ids.")
        }
        if let target {
            try Contract.require(key(target.productionId) && key(target.segmentId) && (target.segmentVersion ?? 0) >= 0, "Invalid hunt target on the overlay.")
        }
        try Contract.require(hunts.count <= Self.huntLimit && hunts.allSatisfy { key($0.id) && $0.beatIds.allSatisfy(key) }, "Invalid hunts on the overlay.")
        try Contract.require(results.keys.allSatisfy(key) && results.values.allSatisfy { $0.allSatisfy { key($0.clip_id) } }, "Invalid options on the overlay.")
        if let reconcile {
            try Contract.require(key(reconcile.editHash) && reconcile.covered.isFinite && (0...1).contains(reconcile.covered) && reconcile.offScriptCount >= 0,
                                 "Invalid reconcile on the overlay.")
        }
        for (beatId, pick) in picks {
            try Contract.require(key(beatId), "Invalid pick on the overlay.")
            if case .clip(let clipId, let start) = pick {
                try Contract.require(key(clipId) && (start.map { $0.isFinite && $0 >= 0 } ?? true), "Invalid pick on the overlay.")
            }
        }
        for (gap, pick) in gapPicks {
            let parts = pick.relativePath.split(separator: "/", omittingEmptySubsequences: false)
            try Contract.require(key(gap) && key(pick.clipId) && ["broll", "overlay"].contains(pick.libraryKind)
                                 && !pick.relativePath.isEmpty && !pick.relativePath.hasPrefix("/") && !parts.contains("..")
                                 && pick.sourceStart.isFinite && pick.sourceStart >= 0, "Invalid gap pick on the overlay.")
        }
        try Contract.require(anchors.allSatisfy { key($0.key) && key($0.value.firstWordId) && key($0.value.lastWordId) }, "Invalid word anchors on the overlay.")
        try Contract.require(mentions.allSatisfy { key($0.key) && key($0.value.firstWordId) && key($0.value.lastWordId) }, "Invalid mention anchors on the overlay.")
        try Contract.require((phase.message?.count ?? 0) <= Self.textLimit, "The overlay's message is too long.")
        try Contract.require(chosenEditHash.map(key) ?? true, "Invalid chosen cut on the overlay.")
        try Contract.require(beatsEditHash.map(key) ?? true, "Invalid beats cut on the overlay.")
        func validFile(_ file: MadeAnimation) -> Bool {
            let parts = file.path.split(separator: "/", omittingEmptySubsequences: false)
            return Contract.identifier(file.animationId) && file.version >= 1 && Contract.hash(file.beatFingerprint)
                && file.path.hasPrefix(VideoPackageFolder.animations.rawValue + "/") && !parts.contains("..") && !parts.contains("")
                && (file.sha256.map { Contract.hash($0.lowercased()) } ?? true)
        }
        for (beatId, file) in made {
            try Contract.require(key(beatId) && validFile(file), "Invalid made animation on the overlay.")
        }
        try Contract.require(madeOptions.allSatisfy { key($0.key) && $0.value.count <= 8 && $0.value.allSatisfy {
            $0.kind != .footage && validFile($0.animation) && ($0.reason?.count ?? 0) <= Self.textLimit } }, "Invalid made options on the overlay.")
        try Contract.require(scales.allSatisfy { key($0.key) && OverlayScale.isValid($0.value.scale) && ($0.value.clipId.map(key) ?? true) },
                             "Invalid item size on the overlay.")
        try Contract.require(shots.allSatisfy { key($0.key) && $0.value.isValid }, "Invalid shot choice on the overlay.")
        try Contract.require(withdrawn.allSatisfy { key($0.key) && $0.value.count <= 100 && $0.value.allSatisfy { key($0.clipId) && $0.reason.count <= Self.textLimit } },
                             "Invalid withdrawn options on the overlay.")
        let soundsFolder = OverlayStore.relativeFolder(segmentId: segmentId) + "/" + OverlayStore.soundsName + "/"
        for (beatId, choice) in moments {
            try Contract.require(key(beatId) && choice.sounds.count <= 8 && (choice.level.map { $0.isFinite && (-40...0).contains($0) } ?? true)
                                 && (choice.sound.map(key) ?? true) && (choice.problem?.count ?? 0) <= Self.textLimit && (choice.search?.count ?? 0) <= 200
                                 && choice.sounds.allSatisfy { sound in
                                     key(sound.id) && (sound.file.map { file in
                                         file.hasPrefix(soundsFolder) && !file.split(separator: "/", omittingEmptySubsequences: false).contains("..")
                                             && !file.dropFirst(soundsFolder.count).contains("/") && file.count > soundsFolder.count
                                     } ?? true)
                                 }, "Invalid sound moment on the overlay.")
        }
    }

    /// Whether FindGood took this clip back for this beat.
    public func isWithdrawn(beat beatId: String, clip clipId: String) -> Bool {
        withdrawn[beatId]?.contains { $0.clipId == clipId } ?? false
    }
}

/// An option FindGood took back after sending it: which clip, its title, and why, in its words.
public struct WithdrawnOption: Codable, Equatable, Hashable, Sendable {
    public var clipId: String
    public var title: String?
    /// "Thrown out: a stock library's watermark is in the picture".
    public var reason: String
    /// It was the editor's pick (for the beat or one of its shots) when it was taken back.
    public var wasPicked: Bool

    public init(clipId: String, title: String? = nil, reason: String, wasPicked: Bool = false) {
        self.clipId = clipId; self.title = title; self.reason = reason; self.wasPicked = wasPicked
    }

    enum CodingKeys: String, CodingKey { case clipId, title, reason, wasPicked }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clipId = try c.decode(String.self, forKey: .clipId)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        reason = try c.decode(String.self, forKey: .reason)
        wasPicked = try c.decodeIfPresent(Bool.self, forKey: .wasPicked) ?? false
    }
}

/// What the editor chose for a beat: an option, by clip (positions move when a top-up adds results),
/// with the in-point slipped or not; or nothing here.
public enum OverlayPick: Codable, Equatable, Hashable, Sendable {
    /// `sourceStart` in seconds; nil keeps the option's own moment.
    case clip(id: String, sourceStart: Double?)
    case nothing

    enum CodingKeys: String, CodingKey { case clipId, sourceStart, nothing }
    /// `{"clipId": "…", "sourceStart": 1.5}` or `{"nothing": true}`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let clipId = try c.decodeIfPresent(String.self, forKey: .clipId) {
            self = .clip(id: clipId, sourceStart: try c.decodeIfPresent(Double.self, forKey: .sourceStart))
        } else if try c.decodeIfPresent(Bool.self, forKey: .nothing) == true {
            self = .nothing
        } else {
            throw CoreError.invalid("A pick needs a clip or nothing.")
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .clip(id, start): try c.encode(id, forKey: .clipId); try c.encodeIfPresent(start, forKey: .sourceStart)
        case .nothing: try c.encode(true, forKey: .nothing)
        }
    }
    public var clipId: String? { if case .clip(let id, _) = self { id } else { nil } }
}

// MARK: - Carrying beats over
