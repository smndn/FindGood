import Foundation
import ImageIO

// The video's segments to Final Cut, a project each (2026-10-07; before it the whole video was one
// project of compounds, VIDEO_PROJECT_PHASE5_7.md Phase 5). Pure, like `Handoff.make`: files, probes
// and transcripts come in already read; `FCPXMLWriter` serializes. No compound clips: every clip is on
// a timeline the editor can open and change.
//
// What Final Cut gets, for a send of 01 Intro (on camera), 02 Why this route (a voiceover with
// overlay), 04 Take-off (a montage):
//
//   event "<Video> (CutGood)"
//     the camera files, whole, in place in the video folder (keywords, sentence markers, notes), all
//       of the shoot's usable clips, so the takes the cut left out are there too
//     each voiceover's recordings, whole, from `CutGood Media/Voiceover/`
//     the overlay's files, whole, from `CutGood Media/B-roll/`, `Overlay/`, `Animations/`
//     project "01 Intro · <yyyy-MM-dd HH.mm>"
//       the camera clips of the takes in the edit, on the main storyline; overlay over a sponsor read
//       or a section connected to the clip under it
//     project "02 Why this route · <yyyy-MM-dd HH.mm>"
//       gap "02 Why this route", the voiceover's length, a marker per beat
//         lane −1: the pieces, each its own clip so it moves on its own, starting on its first sample,
//           whole frames long
//         lane 1: found footage, stills; lane 2: animations, titles; sound effects under the voice
//     project "04 Take-off · <yyyy-MM-dd HH.mm>"
//       gap "04 Take-off", the montage's length
//         the music, lane −1, from frame 0
//         storyline "Pictures", lane 1: one clip per pick, frame-exact on its beats (a gap where one
//           is missing)
//
// Why a gap holds the voiceover: a piece starts between frames (sample-accurate sound), so an item
// connected to a piece cannot be on a frame both in the piece's time and in the project's, and
// Final Cut warns once per item, "The item is not on an edit frame boundary" (OverlayAnchor.swift).
// The gap starts on frame 0 at its own time 0, so an item's offset is `startFrames` of
// `OverlayAnchor.plan`, a whole frame in its parent's time and the project's: no warnings, as with
// the compound's ref-clip that held it before (imported into Final Cut 2026-09-30). The time map
// (`HandoffTimeMap`) is the same one, so each item still starts and ends on its words through the
// pieces. The pieces are exactly the sections export's, back to back where a storyline would hold
// them but each connected to the gap on its own (`HandoffStoryline.loose`), so one can be moved
// without dragging the rest (Simon, 2026-10-10).
//
// A voiceover with a time-lapse under it (`HandoffVoiceover.bed`, `OverlayBed`) has it on lane 1 from
// frame 0 to the end (a camera file of the footage, looped by further clips back to back only when it
// is shorter than the voiceover), its own sound at −96 dB on `effects`, and the overlay above it,
// found footage and stills on lane 2, animations and titles on lane 3. Every overlay item carries its
// size (`OverlayScale`: `adjust-transform scale="0.85 0.85"`), so the time-lapse shows around it.
//
// Rate and shape: every project is 30 fps, the video type's aspect at 1080 on its short side, or
// 2160 when the cut uses 4K footage (`HandoffVideo.projectShortSide`, `VideoFormat.sequenceSize`), so
// Final Cut shares it at the camera's size. Camera files keep their own formats.

/// A video, ready to hand off: its blocks in board order, each file already where the document
/// will name it (collected into `CutGood Media/`, or in place in the video folder).
public struct HandoffVideo {
    /// The shoot whose footage the video's on-camera sections and sponsor reads cut: the video
    /// folder's. Nil for a video with no footage (voiceovers only).
    public struct Footage {
        public var shoot: Shoot
        /// The cut the board follows (the Sections cut); nil or empty when nothing is cut.
        public var cut: CutAssembly?
        public var words: (String) -> [TranscriptWord]?
        public var mediaStatus: (ShootClip) -> ClipMediaStatus
        public init(shoot: Shoot, cut: CutAssembly?, words: @escaping (String) -> [TranscriptWord]? = { _ in nil },
                    mediaStatus: @escaping (ShootClip) -> ClipMediaStatus) {
            self.shoot = shoot; self.cut = cut; self.words = words; self.mediaStatus = mediaStatus
        }
    }

    /// An on-camera block or a sponsor read: some of the cut's segments.
    public struct Section: Equatable, Sendable {
        public enum Kind: String, Sendable { case onCamera, sponsorRead }
        /// The board segment's id.
        public var id: String
        /// Its place on the board, from 1.
        public var number: Int
        public var title: String
        public var kind: Kind
        /// The cut's `CutSegment.id`s that are this block (a section's parts and their takes). The
        /// takes in the edit make its project, in cut order; the others are left out.
        public var segmentIds: [String]
        /// What goes over it, times on its cut: its kept ranges back to back, in the edit's order, with
        /// its holds in (`CutAssembly.holdMap(ofSection:)`).
        public var overlay: [HandoffOverlayItem]
        /// A freeze hold's picture (`CutSegment.holds`, `picture == .freeze`) by the hold's id: the last frame
        /// before it, written as a still where the send can name it. A freeze hold with none goes as black.
        public var freezeFrames: [String: FreezeFrame]
        public struct FreezeFrame: Equatable, Sendable {
            public var file: URL
            public var width: Int
            public var height: Int
            public init(file: URL, width: Int, height: Int) { self.file = file; self.width = width; self.height = height }
        }
        public init(id: String, number: Int, title: String, kind: Kind = .onCamera, segmentIds: [String], overlay: [HandoffOverlayItem] = [],
                    freezeFrames: [String: FreezeFrame] = [:]) {
            self.id = id; self.number = number; self.title = title; self.kind = kind; self.segmentIds = segmentIds; self.overlay = overlay
            self.freezeFrames = freezeFrames
        }
        /// `01 Intro`, as the board labels it.
        public var name: String { EditorAgent.Section.label(number: number, title: HandoffPlanning.clean(title)) }
    }

    /// One block of the board, a project of its own: a section's clips, a voiceover's pieces, or a
    /// montage's clips with its music underneath (`HandoffMontage`).
    public enum Block {
        case section(Section)
        case voiceover(HandoffVoiceover)
        case montage(HandoffMontage)

        public var id: String {
            switch self { case .section(let s): s.id; case .voiceover(let v): v.id; case .montage(let m): m.id }
        }
        public var name: String {
            switch self { case .section(let s): s.name; case .voiceover(let v): v.name; case .montage(let m): m.name }
        }
        /// A montage has none: its clips are its picture.
        public var overlay: [HandoffOverlayItem] {
            switch self { case .section(let s): s.overlay; case .voiceover(let v): v.overlay; case .montage: [] }
        }
    }

    public var name: String
    public var format: VideoFormat
    /// The root every path is written from: the shoot's root when there is footage.
    public var folder: URL
    /// The drive's volume UUID, for relinking; the shoot's when nil and there is footage.
    public var volumeUUID: String?
    public var footage: Footage?
    /// Board order.
    public var blocks: [Block]
    /// What was left out before the document was made (a block not cut yet, overlay not collected),
    /// carried into its notes.
    public var notes: [HandoffNote]

    public init(name: String, format: VideoFormat = .youTube, folder: URL, volumeUUID: String? = nil, footage: Footage? = nil, blocks: [Block],
                notes: [HandoffNote] = []) {
        self.name = name; self.format = format; self.folder = folder; self.volumeUUID = volumeUUID; self.footage = footage
        self.blocks = blocks; self.notes = notes
    }

    /// The rate of every segment's project.
    public static let rate = RationalRate(num: 30, den: 1)
}

/// A montage block (VIDEO_PROJECT_PHASE5_7.md, "Montage"), as the send hands it over: the compound its
/// state decided (`MontageState.exportCompound` at `HandoffVideo.rate`), its music's collected copy, and
/// each FindGood pick's collected copy, probed. A pick from the video's shoot plays the camera file in
/// place (the footage's asset). Not stored in the document; `Handoff.makeVideo` turns it into a
/// project:
///
///   "04 Take-off · <date>"
///     gap "04 Take-off", the montage's length
///       the music, lane −1, from its in point on frame 0, the whole montage long, on `music`, fading
///         out (linear) over its last second
///       storyline "Pictures", lane 1: one clip per pick, frame-exact on its beats, its own sound
///         silent (−96 dB) on `effects`
///
/// A pick whose clip is not there (its drive away, not collected, not in the footage) or runs out
/// before its beats is a gap in the storyline for what it cannot fill, marked with why, so every
/// later cut stays on its beat.
public struct HandoffMontage: Equatable, Sendable {
    /// The music asset's `clipId`: this and the block's id.
    public static let musicClipIdPrefix = "music:"

    /// A FindGood pick's collected copy and what was probed of it (a moving picture: the montage
    /// planner never picks a still).
    public struct Clip: Equatable, Sendable {
        public var file: URL
        public var media: HandoffOverlayItem.Media
        /// The event clip's name; nil: the file's.
        public var name: String?
    }

    /// The board segment's id.
    public var id: String
    /// Its place on the board, from 1.
    public var number: Int
    public var title: String
    public var compound: MontageCompound
    /// The music's collected copy: audio only, as a recording (`name` the name it was dragged in with).
    public var music: HandoffVoiceover.Recording
    /// By pick id: each FindGood pick's collected copy. A pick missing here is a gap.
    public var clips: [String: Clip]

    /// `04 Take-off`, as the board labels it.
    public var name: String { EditorAgent.Section.label(number: number, title: HandoffPlanning.clean(title)) }
}

extension VideoFormat {
    /// The project's frame for this video type: its aspect ratio at 1080 on the short side, the long
    /// side rounded to an even number. 16:9 is 1920×1080, 9:16 1080×1920, 4:5 1080×1350, 1:1 1080×1080.
    public var sequenceSize: (width: Int, height: Int) { sequenceSize(shortSide: 1080) }

    /// The same shape at `shortSide` on the short side: 16:9 at 2160 is 3840×2160.
    public func sequenceSize(shortSide: Int) -> (width: Int, height: Int) {
        let w = max(aspectWidth, 1), h = max(aspectHeight, 1)
        func long(_ ratio: Double) -> Int { Int((Double(shortSide) * ratio / 2).rounded()) * 2 }
        return w >= h ? (long(Double(w) / Double(h)), shortSide) : (shortSide, long(Double(h) / Double(w)))
    }
}

extension HandoffOptions {
    /// A video's send: the event named after the video, each segment's project after its block and the
    /// time it was sent (`02 Why this route · 2026-10-07 14.05`), so each send sits beside the last and
    /// Final Cut never offers to replace an earlier one (it asks when a name repeats: 2026-09-30).
    /// `projectName` names the send's file. `editsOnly` sends the projects without the event's clips,
    /// for a second send into the same event (`projectOnly`).
    public static func video(name: String, sentAt: Date, timeZone: TimeZone = .current, editsOnly: Bool = false,
                             roleStyle: RoleStyle = .cameraSubrole) -> HandoffOptions {
        let clean = HandoffPlanning.clean(name), stamp = dateStamp(sentAt, timeZone: timeZone)
        var options = HandoffOptions(roleStyle: roleStyle, projectOnly: editsOnly, eventName: "\(clean) (CutGood)",
                                     projectName: "\(clean) \(stamp)", cutPresentation: .segments)
        options.compoundSuffix = " · \(stamp)"
        return options
    }

    /// `2026-09-30 14.05`: a project name's date, sortable, with no `:` or `/`.
    public static func dateStamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH.mm"
        return formatter.string(from: date)
    }
}

extension Handoff {
    /// The segments' document (see the top of this file): a project per block, in board order.
    /// Resource ids run: the camera files' formats, the projects' format, the camera files, the
    /// recordings, then the overlay's formats, title and files. Throws when none of the blocks can go.
    public static func makeVideo(_ video: HandoffVideo, options: HandoffOptions, generator: String, generatedAt: Date) throws -> Handoff {
        try Contract.require(options.cutPresentation == .segments, "A video's handoff is sent as its segments.")
        try Contract.require(Set(video.blocks.map(\.id)).count == video.blocks.count, "A block is on the board twice.")
        for block in video.blocks {
            try Contract.require(!block.id.isEmpty && Set(block.overlay.map(\.id)).count == block.overlay.count && block.overlay.allSatisfy(Self.usable),
                                 "The overlay on “\(block.name)” is not usable.")
            if case .voiceover(let voiceover) = block {
                let ids = Set(voiceover.recordings.map(\.id))
                try Contract.require(voiceover.number >= 1 && ids.count == voiceover.recordings.count
                                     && voiceover.recordings.allSatisfy { !$0.id.isEmpty && $0.file.isFileURL && $0.durationUs > 0 && $0.sampleRate > 0 && (1...64).contains($0.channels) }
                                     && voiceover.pieces.allSatisfy { ids.contains($0.recordingId) }, "The voiceover “\(voiceover.name)” is not usable.")
            }
            if case .montage(let montage) = block {
                let music = montage.music
                try montage.compound.validate()
                try Contract.require(montage.number >= 1 && montage.compound.rate.reduced == HandoffVideo.rate.reduced
                                     && music.file.isFileURL && music.durationUs > 0 && music.sampleRate > 0 && (1...64).contains(music.channels)
                                     && montage.clips.values.allSatisfy { $0.file.isFileURL && $0.media.rate != nil && $0.media.frames > 0 && $0.media.width > 0 && $0.media.height > 0 },
                                     "The montage “\(montage.name)” is not usable.")
            }
        }
        let rate = HandoffVideo.rate
        let rootPath = video.folder.standardizedFileURL.path
        var notes = video.notes

        // The footage: the shoot as it stands now, its usable clips in event order.
        var included: [Included] = [], cut: CutAssembly?
        let footageShoot = try video.footage.map { footage -> Shoot in
            try footage.shoot.validate()
            try footage.cut?.validate()
            cut = footage.cut
            let shoot = ShootStory.refreshed(footage.shoot)
            let found = Self.includedClips(shoot, mediaStatus: footage.mediaStatus)
            included = found.included; notes += found.notes
            return shoot
        }
        let volumeUUID = video.volumeUUID ?? footageShoot?.root.volumeUUID
        let byClip = Dictionary(included.map { ($0.clip.id, $0) }, uniquingKeysWith: { first, _ in first })

        // Formats: each camera file's shape and rate, then the project's.
        var formatKeys: [FormatKey] = []
        for item in included where !formatKeys.contains(item.format) { formatKeys.append(item.format) }
        let size = video.format.sequenceSize(shortSide: Self.projectShortSide(cut: cut, byClip: byClip))
        let sequenceKey = FormatKey(width: size.width, height: size.height, rate: rate, sequence: true)
        formatKeys.append(sequenceKey)
        var formatIds: [FormatKey: String] = [:], formats: [HandoffFormat] = []
        for (index, key) in formatKeys.enumerated() {
            let id = "r\(index + 1)"
            formatIds[key] = id
            var format = HandoffFormat(id: id, width: key.width, height: key.height, rate: key.rate, colorSpace: key.sequence ? HandoffFormat.rec709 : nil)
            if key.sequence, format.name == nil { format.name = Self.projectFormatName(width: key.width, height: key.height, rate: rate) }
            formats.append(format)
        }
        let sequenceFormat = formatIds[sequenceKey]!
        var assetIds: [String: String] = [:]
        for (index, item) in included.enumerated() { assetIds[item.clip.id] = "r\(formatKeys.count + index + 1)" }

        // Each block's cut: its spine on the project's grid, and the map its overlay goes through.
        struct Built {
            var block: HandoffVideo.Block
            var spine: [HandoffSpineClip]
            var map: HandoffTimeMap
            /// A montage's length (its map is empty) and its music's asset; its spine is made once the
            /// overlay's resources are there, as its FindGood clips are among them.
            var montageFrames: Int64?
            var musicAssetId: String?
            /// A section's holds: each its gap's place on the spine and what it shows.
            var holdGaps: [HoldGap] = []
            var frames: Int64 { montageFrames ?? map.frames }
        }
        let segments = cut?.segments ?? []
        let inEdit = Self.editTakes(segments)
        func placement(_ segment: CutSegment) -> HandoffPlanning.Segment {
            HandoffPlanning.Segment(name: segment.title, placements: segment.clips.compactMap { placement -> HandoffPlanning.Placement? in
                guard let item = byClip[placement.clipId] else { return nil }
                var planned = HandoffPlanning.Placement(assetId: assetIds[item.clip.id]!, formatId: formatIds[item.format]!, sourceRate: item.rate,
                                                        sourceDurationUs: item.source.durationUs, assetStartFrames: item.startFrames,
                                                        audioRole: item.audioRole(options), ranges: placement.edit.ranges.map(Self.interval))
                planned.scale = options.fillSquareClips ? Self.fillScale(item.source, sequenceWidth: size.width, sequenceHeight: size.height) : nil
                return planned
            })
        }
        var recordingAssets: [HandoffAsset] = [], recordingIds: [String: String] = [:]
        let voiceRole = options.audioRole(camera: "Voiceover")
        var built: [Built] = [], usedSegments: [CutSegment] = []
        for block in video.blocks {
            switch block {
            case .section(let section):
                let wanted = Set(section.segmentIds)
                let mine = segments.filter { wanted.contains($0.id) }
                usedSegments += mine
                let edited = mine.filter { inEdit.contains($0.id) }
                let spine = HandoffPlanning.spine(edited.map(placement), sequenceRate: rate)
                guard !spine.isEmpty else {
                    notes.append(HandoffNote(kind: .leftOut, clipId: section.id, text: "“\(section.name)” has nothing to play: its clips are offline or not cut. It is left out."))
                    continue
                }
                // The takes the edit didn't use stay out: the choice was made in CutGood. Their footage is
                // still in the event, named as the block.
                // Its holds (`CutSegment.holds`): a gap each after the range it follows; a freeze frame on it below.
                let (sectionMap, pieceIds) = Self.sectionMapAndIds(edited, byClip: byClip, rate: rate)
                let held = Self.holding(spine, map: sectionMap, pieceIds: pieceIds, holds: edited.map(\.holds), rate: rate)
                var entry = Built(block: block, spine: held.spine, map: held.map)
                entry.holdGaps = held.gaps
                built.append(entry)
            case .voiceover(let voiceover):
                guard let compound = Self.voiceoverCompound(voiceover, rate: rate, role: voiceRole, asset: { recording, samples in
                    let path = recording.file.standardizedFileURL.path
                    if let known = recordingIds[path] { return known }
                    let id = "r\(formatKeys.count + included.count + recordingAssets.count + 1)"
                    recordingAssets.append(Self.recordingAsset(id: id, recording: recording, samples: samples, voiceover: voiceover, role: voiceRole,
                                                               rootPath: rootPath, volumeUUID: volumeUUID))
                    recordingIds[path] = id
                    return id
                }) else {
                    notes.append(HandoffNote(kind: .leftOut, clipId: voiceover.id, text: "“\(voiceover.name)” keeps nothing of its recordings. It is left out."))
                    continue
                }
                built.append(Built(block: block, spine: compound.spine, map: compound.map))
            case .montage(let montage):
                // The music beside the recordings: audio only, whole, on `music`.
                let id = "r\(formatKeys.count + included.count + recordingAssets.count + 1)"
                recordingAssets.append(Self.musicAsset(id: id, montage: montage, rootPath: rootPath, volumeUUID: volumeUUID))
                var entry = Built(block: block, spine: [], map: HandoffTimeMap(pieces: [], rate: rate))
                entry.montageFrames = montage.compound.frameCount
                entry.musicAssetId = id
                built.append(entry)
            }
        }

        // The overlay, on whole frames of its block (`attach` moves a section's onto its camera clips).
        var overlay = OverlayResources(firstId: formatKeys.count + included.count + recordingAssets.count + 1, cameraFormats: formatIds,
                                       rootPath: rootPath, volumeUUID: volumeUUID)
        // Each montage's clips: the footage's camera files in place, its FindGood clips among the overlay's files.
        for index in built.indices {
            guard case .montage(let montage) = built[index].block, let musicId = built[index].musicAssetId,
                  let music = recordingAssets.first(where: { $0.id == musicId }) else { continue }
            built[index].spine = Self.montageSpine(montage, music: music, rate: rate, notes: &notes) { pick -> MontageClipSource? in
                switch pick.source {
                case .shoot(let shootId, let clipId):
                    guard shootId == footageShoot?.shootId, let item = byClip[clipId] else { return nil }
                    var picture = MontageClipSource(assetId: assetIds[clipId]!, formatId: formatIds[item.format]!, rate: item.rate,
                                                    assetStartFrames: item.startFrames, frames: item.durationFrames, hasAudio: item.source.audio != nil)
                    picture.scale = options.fillSquareClips ? Self.fillScale(item.source, sequenceWidth: size.width, sequenceHeight: size.height) : nil
                    return picture
                case .library(let clipId, _, _, _):
                    guard let clip = montage.clips[pick.pickId], let clipRate = clip.media.rate?.reduced else { return nil }
                    let asset = overlay.makeAsset(HandoffOverlayItem(id: pick.pickId, kind: .footage, startUs: 0, endUs: 1, file: clip.file, media: clip.media,
                                                                     label: montage.name, assetName: clip.name, foundClipId: clipId),
                                                  owner: (montage.id, montage.name))
                    return MontageClipSource(assetId: asset.id, formatId: asset.formatId!, rate: clipRate, assetStartFrames: 0, frames: clip.media.frames,
                                             hasAudio: asset.hasAudio)
                }
            }
        }
        let connections = built.map { block -> [OverlayResources.Connection] in
            overlay.connect(block.block.overlay, owner: (block.block.id, block.block.name), map: block.map,
                            canvas: CGSize(width: size.width, height: size.height)) { anchored in
                FrameRate.timeString(frames: anchored.startFrames, rate: rate)
            }
        }
        // Each voiceover's time-lapse, under its overlay: a camera file of the footage, in the event.
        var beds: [[HandoffConnected]] = []
        for block in built {
            guard case .voiceover(let voiceover) = block.block, let bed = voiceover.bed else { beds.append([]); continue }
            guard let item = byClip[bed.clipId], let assetId = assetIds[bed.clipId] else {
                notes.append(HandoffNote(kind: .leftOut, clipId: voiceover.id,
                                         text: "The time-lapse under “\(voiceover.name)” is not in the video folder or its drive is away. It is left out."))
                beds.append([])
                continue
            }
            var scale = options.fillSquareClips ? Self.fillScale(item.source, sequenceWidth: size.width, sequenceHeight: size.height) : nil
            if scale.flatMap(Double.init) == 1 { scale = nil }
            beds.append(Self.bedClips(bed, item: item, assetId: assetId, formatId: formatIds[item.format]!, frames: block.frames, rate: rate, scale: scale))
        }

        // A project per block, flat, in board order (see the top of this file).
        var projects: [HandoffProject] = [], usedNames: [String: Int] = [:]
        func unique(_ base: String) -> String {
            usedNames[base, default: 0] += 1
            return usedNames[base] == 1 ? base : "\(base) · \(usedNames[base]!)"
        }
        for ((block, connected), bed) in zip(zip(built, connections), beds) {
            let length = FrameRate.timeString(frames: block.frames, rate: rate)
            let spine: [HandoffSpineClip]
            switch block.block {
            case .section(let section):
                // The camera clips are the main storyline; the overlay hangs off the clip under it.
                var clips = Self.attach(connected, to: block.spine, rate: rate)
                // A freeze hold: its frame as a still over its gap, the gap's length.
                for gap in block.holdGaps where gap.picture == .freeze {
                    guard let frame = section.freezeFrames[gap.id] else {
                        notes.append(HandoffNote(kind: .leftOut, clipId: section.id,
                                                 text: "A freeze frame in “\(section.name)” couldn’t be made from its clip, so that hold is black."))
                        continue
                    }
                    let asset = overlay.makeAsset(HandoffOverlayItem(id: gap.id, kind: .still, startUs: 0, endUs: 1, file: frame.file,
                                                                     media: .still(width: frame.width, height: frame.height), label: "Freeze frame",
                                                                     assetName: frame.file.deletingPathExtension().lastPathComponent),
                                                  owner: (section.id, section.name))
                    let still = HandoffConnected(kind: .still, ref: asset.id, lane: 1, offset: "0s", name: "Freeze frame", duration: clips[gap.index].duration)
                    clips[gap.index].connected = [still] + (clips[gap.index].connected ?? [])
                }
                spine = clips
            case .voiceover:
                // A gap the voiceover's length: the pieces under it, each connected on its own so it moves
                // without the others, the time-lapse and the overlay above, sound effects under the voice.
                var holder = HandoffSpineClip.gap(offset: "0s", duration: length, name: block.block.name)
                let lift = bed.isEmpty ? 0 : 1
                let items = bed + connected.map { connection -> HandoffConnected in
                    var element = connection.element
                    element.lane += element.lane > 0 ? lift : -1
                    return element
                }
                holder.connected = items.isEmpty ? nil : items
                holder.markers = connected.compactMap(\.marker)
                holder.storylines = [HandoffStoryline(lane: -1, offset: "0s", name: "Voice", spine: block.spine, loose: true)]
                spine = [holder]
            case .montage:
                // A gap the montage's length: its music under it, its clips (and gaps) in a storyline above.
                var clips = block.spine
                let music = clips.first?.connected?.map { item -> HandoffConnected in
                    var item = item
                    item.offset = "0s"
                    return item
                }
                if !clips.isEmpty { clips[0].connected = nil }
                var holder = HandoffSpineClip.gap(offset: "0s", duration: length, name: block.block.name)
                holder.connected = music
                holder.storylines = clips.isEmpty ? nil : [HandoffStoryline(lane: 1, offset: "0s", name: "Pictures", spine: clips)]
                spine = [holder]
            }
            projects.append(HandoffProject(name: unique(block.block.name + (options.compoundSuffix ?? "")),
                                           sequence: HandoffSequence(formatId: sequenceFormat, spine: spine)))
        }
        guard !projects.isEmpty else { throw CoreError.invalid("Nothing picked can go to Final Cut yet: cut a segment first.") }

        var blockNames: [String: String] = [:]
        for case .section(let section) in video.blocks { section.segmentIds.forEach { blockNames[$0] = section.name } }
        let spans = Self.segmentSpans(usedSegments, byClip: byClip, sequenceRate: rate) { blockNames[$0.id] ?? $0.title }
        let assets = included.map { item in
            Self.eventAsset(item, id: assetIds[item.clip.id]!, formatId: formatIds[item.format]!, rootPath: rootPath, volumeUUID: volumeUUID,
                            options: options, words: video.footage?.words ?? { _ in nil }, segmentSpans: spans[item.clip.id] ?? [])
        } + recordingAssets + overlay.assets
        // The sidebar: a collection per block that has clips, then the footage's kinds, phases, subjects and cameras.
        let used = Set(assets.flatMap(\.keywords).map { $0.value.lowercased() })
        let folders = FootageKeywords.folders(segments: video.blocks.map(\.name).filter { used.contains(HandoffPlanning.clean($0).lowercased()) },
                                              clips: included.map { ($0.clip, $0.camera?.name) })
        let handoff = Handoff(shootName: video.name, generatedAt: Self.timestamp(generatedAt), generator: generator, options: options,
                              formats: formats + overlay.formats, assets: assets, notes: notes,
                              effects: overlay.effects.isEmpty ? nil : overlay.effects, projects: projects,
                              collections: folders.isEmpty ? nil : folders)
        try handoff.validate()
        return handoff
    }

    /// The name a time-lapse clip under a voiceover has in the timeline.
    static func bedName(_ item: Included) -> String { "Time-lapse · \((item.clip.filename as NSString).deletingPathExtension)" }

    /// A voiceover's time-lapse (`OverlayBed`) under its overlay, `frames` long on the compound's grid:
    /// the camera file from its start frame to its end, then from its first frame again, as often as it
    /// has to, each clip whole frames long and inside its file; its sound at −96 dB on `effects`.
    static func bedClips(_ bed: OverlayBed, item: Included, assetId: String, formatId: String, frames: Int64, rate: RationalRate,
                         scale: String?) -> [HandoffConnected] {
        let clipRate = item.rate.reduced, fileFrames = item.durationFrames
        var clips: [HandoffConnected] = [], at: Int64 = 0
        var from = min(max(FrameRate.floorFrames(us: bed.startUs, rate: clipRate), 0), max(0, fileFrames - 1))
        let hasAudio = item.source.audio != nil
        while at < frames, clips.count < 1_000 {
            let playable = FrameRate.sequenceFrames(sourceFrames: fileFrames - from, source: clipRate, sequence: rate)
            let length = min(playable, frames - at)
            guard length >= 1 else {
                if from == 0 { break }
                from = 0
                continue
            }
            var clip = HandoffConnected(kind: .clip, ref: assetId, lane: 1, offset: FrameRate.timeString(frames: at, rate: rate), name: bedName(item),
                                        start: FrameRate.timeString(frames: item.startFrames + from, rate: clipRate),
                                        duration: FrameRate.timeString(frames: length, rate: rate), formatId: formatId,
                                        tcFormat: item.source.timecodeStart?.dropFrame == true ? .df : .ndf, audioRole: hasAudio ? "effects" : nil)
            clip.volume = hasAudio ? Handoff.volume(dB: MontageCompound.clipMutedDB) : nil
            clip.scale = scale
            clips.append(clip)
            at += length
            from = 0
        }
        return clips
    }

    /// The picture a montage pick plays: a camera file of the footage, or a FindGood clip's copy.
    struct MontageClipSource {
        var assetId: String
        var formatId: String
        var rate: RationalRate
        /// The asset's start timecode, in its frames.
        var assetStartFrames: Int64
        /// The file's length in its frames.
        var frames: Int64
        var hasAudio: Bool
        var scale: String?
    }

    /// A montage's music: audio only, whole, its length in samples, the block's name as a keyword over
    /// it; named as it was dragged in.
    static func musicAsset(id: String, montage: HandoffMontage, rootPath: String, volumeUUID: String?) -> HandoffAsset {
        let music = montage.music, path = music.file.standardizedFileURL.path
        let samples = HandoffPlanning.samples(us: music.durationUs, sampleRate: music.sampleRate)
        let duration = FrameRate.timeString(frames: samples, rate: RationalRate(num: Int64(music.sampleRate), den: 1))
        let relativePath = Self.relativePath(path, root: rootPath)
        return HandoffAsset(
            id: id, name: music.name ?? montage.compound.music.name, src: HandoffPlanning.fileURI(absolutePath: path), formatId: nil,
            start: "0s", duration: duration, hasVideo: false, hasAudio: true, audioSources: 1, audioChannels: music.channels,
            audioRate: FrameRate.audioRateLabel(hz: music.sampleRate), audioRole: montage.compound.music.audioRole,
            clipId: "\(HandoffMontage.musicClipIdPrefix)\(montage.id)", fingerprint: "", relativePath: relativePath,
            volumeUUID: relativePath.hasPrefix("/") ? nil : volumeUUID,
            keywords: HandoffPlanning.keywords([montage.name], start: "0s", duration: duration))
    }

    /// A montage's spine: each pick frame-exact where the compound puts it, starting where it was
    /// picked (slid earlier when it would run past its file's end), its own sound at the compound's
    /// level; a gap for what a pick cannot fill, marked with why; the music connected under the first
    /// item. `source` finds a pick's picture (making its asset the first time); nil when it is not there.
    static func montageSpine(_ montage: HandoffMontage, music: HandoffAsset, rate: RationalRate, notes: inout [HandoffNote],
                             source: (MontageCompound.Clip) -> MontageClipSource?) -> [HandoffSpineClip] {
        let compound = montage.compound, oneFrame = FrameRate.frameDurationString(rate)
        var spine: [HandoffSpineClip] = []
        func gap(at offset: Int64, frames: Int64, why: String, pick: MontageCompound.Clip) {
            var gap = HandoffSpineClip.gap(offset: FrameRate.timeString(frames: offset, rate: rate), duration: FrameRate.timeString(frames: frames, rate: rate),
                                           name: "Missing clip")
            gap.markers = [HandoffMarker(start: "0s", duration: oneFrame, value: HandoffPlanning.truncated("Missing: \(pick.pickId)"), note: HandoffPlanning.truncated(why))]
            spine.append(gap)
        }
        var missing = 0
        for pick in compound.clips {
            guard let picture = source(pick) else {
                missing += 1
                gap(at: pick.offsetFrame, frames: pick.frameCount, why: "Its clip is not in the video folder or CutGood Media: bring its drive and send again.", pick: pick)
                continue
            }
            let clipRate = picture.rate.reduced
            // The source frames that cover the pick's sequence frames, rounded up.
            let needed = -FrameRate.mulDivFloor(-pick.frameCount, clipRate.num * rate.den, clipRate.den * rate.num)
            let playable = picture.frames >= needed ? pick.frameCount
                : FrameRate.sequenceFrames(sourceFrames: picture.frames, source: clipRate, sequence: rate)
            guard playable >= 1 else {
                missing += 1
                gap(at: pick.offsetFrame, frames: pick.frameCount, why: "Its clip is too short to play.", pick: pick)
                continue
            }
            let start = playable == pick.frameCount ? min(FrameRate.floorFrames(us: pick.sourceStartUs, rate: clipRate), picture.frames - needed) : 0
            var clip = HandoffSpineClip(assetId: picture.assetId, offset: FrameRate.timeString(frames: pick.offsetFrame, rate: rate),
                                        start: FrameRate.timeString(frames: picture.assetStartFrames + start, rate: clipRate),
                                        duration: FrameRate.timeString(frames: playable, rate: rate), formatId: picture.formatId,
                                        audioRole: picture.hasAudio ? pick.audioRole : nil)
            clip.volume = picture.hasAudio ? Handoff.volume(dB: pick.gainDB) : nil
            clip.scale = picture.scale
            spine.append(clip)
            if playable < pick.frameCount {
                missing += 1
                gap(at: pick.offsetFrame + playable, frames: pick.frameCount - playable,
                    why: "Its clip ends \(PlacementFCPXML.amount(pick.frameCount - playable, rate: rate)) before its beats do.", pick: pick)
            }
        }
        if missing > 0 {
            notes.append(HandoffNote(kind: .leftOut, clipId: montage.id,
                                     text: "“\(montage.name)” has \(missing == 1 ? "a gap" : "\(missing) gaps") where a clip is missing or too short; every other cut stays on its beat."))
        }

        // The music: from its in point on the sample, the compound's length, slid earlier by what it
        // would run past the file's end. In units of 1/(hz·num) s: a sample is `num`, a frame `den·hz`.
        let hz = Int64(montage.music.sampleRate), samples = HandoffPlanning.samples(us: montage.music.durationUs, sampleRate: montage.music.sampleRate)
        let seq = rate.reduced, sample = seq.num, frame = seq.den * hz
        var frames = compound.music.frameCount
        var start = min(max(FrameRate.mulDivFloor(compound.music.sourceStartUs, hz, 1_000_000), 0), samples) * sample
        let end = samples * sample
        if start + frames * frame > end { start = max(0, end - frames * frame); frames = min(frames, end / frame) }
        guard frames >= 1, !spine.isEmpty else { return spine }
        let startText = start % sample == 0 ? FrameRate.timeString(frames: start / sample, rate: RationalRate(num: hz, den: 1))
            : RationalTime(num: start, den: hz * seq.num).description
        let fade = min(compound.music.fadeOutFrames, frames)
        var underneath = HandoffConnected(kind: .clip, ref: music.id, lane: compound.music.lane, offset: spine[0].start, name: music.name, start: startText,
                                          duration: FrameRate.timeString(frames: frames, rate: rate), tcFormat: .ndf, audioRole: compound.music.audioRole)
        underneath.volume = Handoff.volume(dB: compound.music.gainDB)
        underneath.fadeOut = fade > 0 ? FrameRate.timeString(frames: fade, rate: rate) : nil
        spine[0].connected = [underneath]
        return spine
    }

    /// A section's overlay on its camera clips: each item, and its beat's marker, on the clip its first
    /// frame is in, at that frame in the clip's own time (its in point plus the frames since it began).
    /// A camera clip at the project's rate (or a multiple of it) starts on a project frame, so the item
    /// sits on frames in both; at another rate Final Cut may warn that it is off an edit frame boundary.
    static func attach(_ connections: [OverlayResources.Connection], to spine: [HandoffSpineClip], rate: RationalRate) -> [HandoffSpineClip] {
        var spine = spine
        let reduced = rate.reduced
        // Where each clip begins on the project, frames.
        var begins: [Int64] = [], cursor: Int64 = 0
        for clip in spine {
            begins.append(cursor)
            let duration = RationalTime(fcpxml: clip.duration) ?? .zero
            cursor += duration.num * reduced.num / max(duration.den * reduced.den, 1)
        }
        let frame = RationalTime(num: reduced.den, den: reduced.num)
        func local(_ frames: Int64, in index: Int) -> String {
            let into = RationalTime(num: (frames - begins[index]) * reduced.den, den: reduced.num)
            guard let at = (RationalTime(fcpxml: spine[index].start) ?? .zero).adding(into) else { return spine[index].start }
            // On the project's frames, written as its frames (`90/30s`); else as it is.
            if at.isMultiple(of: frame) { return FrameRate.timeString(frames: at.num * reduced.num / (at.den * reduced.den), rate: reduced) }
            return at.den == 1 ? "\(at.num)s" : at.description
        }
        for connection in connections {
            let at = connection.anchored.startFrames
            guard let index = begins.lastIndex(where: { $0 <= at }) else { continue }
            var element = connection.element
            element.offset = local(at, in: index)
            spine[index].connected = (spine[index].connected ?? []) + [element]
            if var marker = connection.marker {
                marker.start = element.offset
                spine[index].markers.append(marker)
            }
        }
        return spine
    }

    /// `sectionMap`, and each piece's range by its combined id (`CutAssembly.combinedRangeID`).
    static func sectionMapAndIds(_ segments: [CutSegment], byClip: [String: Included], rate: RationalRate) -> (map: HandoffTimeMap, ids: [String]) {
        var pieces: [HandoffTimeMap.Piece] = [], ids: [String] = [], offset: Int64 = 0, cut: Int64 = 0
        for segment in segments {
            for placement in segment.clips {
                guard let item = byClip[placement.clipId] else { continue }
                let duration = max(item.source.durationUs, 0)
                for range in placement.edit.ranges {
                    let start = min(max(range.startUs, 0), duration), end = min(max(range.endUs, 0), duration)
                    let cutStart = cut
                    cut += max(end - start, 0)
                    let plan = HandoffPlanning.planRanges([Self.interval(range)], sourceDurationUs: item.source.durationUs, sourceRate: item.rate,
                                                          sequenceRate: rate, startingAt: offset)
                    guard let planned = plan.ranges.first else { continue }
                    let clipStart = RationalTime(num: planned.sourceStartFrame * item.rate.den, den: item.rate.num)
                    pieces.append(HandoffTimeMap.Piece(cutStartUs: cutStart, cutEndUs: cut, recordingStartUs: start, clipStart: clipStart,
                                                       offsetFrames: planned.offsetFrames, frames: planned.spineFrames))
                    ids.append(CutAssembly.combinedRangeID(placementID: placement.id, rangeID: range.id))
                    offset = plan.endOffsetFrames
                }
            }
        }
        return (HandoffTimeMap(pieces: pieces, rate: rate), ids)
    }

    /// A section's hold as its project has it: the gap's index on the spine, and black or a freeze frame.
    struct HoldGap: Equatable {
        var id: String
        var index: Int
        var picture: VoiceoverHold.Picture
    }

    /// A section's spine and map with its holds in (docs/OWN_MEDIA.md, "Holds"): a `<gap>` named "Hold"
    /// after the clip of the range each follows, its length in whole frames (rounded); the clips after
    /// it later by it. The map has the gap as a piece of its own (from its own time 0), and its cut times
    /// have the holds in (`CutAssembly.holdMap(ofSection:)`), so the overlay goes through it as it is.
    /// A hold after a range with no piece (too short to place, or gone) is left out. No holds: as given.
    static func holding(_ spine: [HandoffSpineClip], map: HandoffTimeMap, pieceIds: [String], holds: [[VoiceoverHold]], rate: RationalRate)
        -> (spine: [HandoffSpineClip], map: HandoffTimeMap, gaps: [HoldGap]) {
        let all = holds.flatMap { $0 }
        guard !all.isEmpty, pieceIds.count == map.pieces.count else { return (spine, map, []) }
        // Each hold after its piece, in the cut's order (holds after one range in their list order).
        var wanted: [(hold: VoiceoverHold, piece: Int)] = []
        for (index, id) in pieceIds.enumerated() {
            for hold in all where hold.afterRangeId == id && hold.durationUs > 0 { wanted.append((hold, index)) }
        }
        guard !wanted.isEmpty else { return (spine, map, []) }
        let reduced = rate.reduced
        func frames(of time: String) -> Int64 {
            let t = RationalTime(fcpxml: time) ?? .zero
            return t.num * reduced.num / max(t.den * reduced.den, 1)
        }
        func length(_ us: Int64) -> Int64 { max(1, Int64((Double(us) * reduced.fps / 1_000_000).rounded())) }
        let places = wanted.map { (hold: $0.hold, frame: map.pieces[$0.piece].offsetFrames + map.pieces[$0.piece].frames,
                                   cutUs: map.pieces[$0.piece].cutEndUs) }
        var out: [HandoffSpineClip] = [], gaps: [HoldGap] = [], shiftFrames: Int64 = 0, next = 0
        func emit(upTo frame: Int64?) {
            while next < places.count, frame.map({ places[next].frame <= $0 }) ?? true {
                let place = places[next], f = length(place.hold.durationUs)
                gaps.append(HoldGap(id: place.hold.id, index: out.count, picture: place.hold.picture ?? .black))
                out.append(.gap(offset: FrameRate.timeString(frames: place.frame + shiftFrames, rate: reduced), duration: FrameRate.timeString(frames: f, rate: reduced),
                                name: "Hold"))
                shiftFrames += f; next += 1
            }
        }
        for clip in spine {
            let at = frames(of: clip.offset)
            emit(upTo: at)
            var moved = clip
            moved.offset = FrameRate.timeString(frames: at + shiftFrames, rate: reduced)
            out.append(moved)
        }
        emit(upTo: nil)
        // The map: the same places, the pieces after each later by it on the cut and in frames.
        var pieces: [HandoffTimeMap.Piece] = [], shiftUs: Int64 = 0
        shiftFrames = 0; next = 0
        func emitPieces(upTo frame: Int64?) {
            while next < places.count, frame.map({ places[next].frame <= $0 }) ?? true {
                let place = places[next], f = length(place.hold.durationUs)
                pieces.append(HandoffTimeMap.Piece(cutStartUs: place.cutUs + shiftUs, cutEndUs: place.cutUs + shiftUs + place.hold.durationUs, recordingStartUs: 0,
                                                   clipStart: .zero, offsetFrames: place.frame + shiftFrames, frames: f))
                shiftUs += place.hold.durationUs; shiftFrames += f; next += 1
            }
        }
        for piece in map.pieces {
            emitPieces(upTo: piece.offsetFrames)
            var moved = piece
            moved.cutStartUs += shiftUs; moved.cutEndUs += shiftUs; moved.offsetFrames += shiftFrames
            pieces.append(moved)
        }
        emitPieces(upTo: nil)
        return (out, HandoffTimeMap(pieces: pieces, rate: rate), gaps)
    }

    /// The projects' short side: 2160 when any camera file the cut plays is 4K or larger on its short
    /// side, so a 4K shoot is edited and shared at 4K (Simon, 2026-10-11: every project was 1080);
    /// otherwise, and for a video with no footage, 1080.
    static func projectShortSide(cut: CutAssembly?, byClip: [String: Included]) -> Int {
        let placed = (cut?.segments ?? []).flatMap(\.clips).compactMap { byClip[$0.clipId] }
        return placed.contains { min($0.format.width, $0.format.height) >= 2160 } ? 2160 : 1080
    }

    /// The project's format name when Final Cut has no 16:9 preset for its shape: vertical, square and
    /// other shapes are named as Final Cut names its own (`FFVideoFormat1080x1920p30`).
    static func projectFormatName(width: Int, height: Int, rate: RationalRate) -> String? {
        guard let suffix = FrameRate.standardRates[rate.reduced] else { return nil }
        return "FFVideoFormat\(width)x\(height)p\(suffix)"
    }
}

// MARK: - Freeze frames for holds (docs/OWN_MEDIA.md, "Holds")
