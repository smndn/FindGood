import Foundation

/// Send to Final Cut for a placed segment (GoodJunk repo, DESIGN.md section 8): FCPXML 1.11 with the
/// edited voiceover as the primary storyline (one clip per kept range of the original recording) and the
/// placed footage on a connected lane above it, each clip trimmed to its moment but pointing at the whole
/// original file on the drive. Maps, graphics and animations the beats ask for go on a second lane: the
/// made file when there is one (`made`), else a titled placeholder; each beat is a marker. Beside the
/// Cutting Room's handoff (`FCPXMLWriter`); the two share how a connected item is written
/// (`FCPXMLConnected`), the first step to one writer (Phase 5).
///
/// Every item is anchored on the voiceover piece its words are in, both its ends through the pieces
/// (`OverlayAnchor`), so it stays on its words however many pieces come before it.
public enum PlacementFCPXML {
    /// The voiceover, in one of two forms:
    /// - One WAV (the take library's): its kept ranges, each a clip floored onto frames at both ends.
    /// - Its recordings and the pieces of them its cut keeps (VIDEO_PROJECT_PHASE3.md §5), as the
    ///   Cutting Room's handoff sends a voiceover: each recording an asset, each piece a clip that
    ///   starts on its first sample and plays whole frames, rounded up (`HandoffPlanning.voiceoverPiece`),
    ///   fading out and in over `HandoffPlanning.voiceoverFade` where one piece is cut to the next.
    public struct Voiceover: Sendable {
        /// One original recording, a WAV.
        public struct Recording: Sendable {
            public var id: String
            public var url: URL
            /// Its asset's name in Final Cut; nil: the file's name.
            public var name: String?
            public var durationUs: Int64
            public var sampleRate: Int
            public var channels: Int
            public init(id: String, url: URL, name: String? = nil, durationUs: Int64, sampleRate: Int, channels: Int) {
                self.id = id; self.url = url; self.name = name; self.durationUs = durationUs; self.sampleRate = sampleRate; self.channels = channels
            }
        }
        public var url: URL
        public var name: String
        public var ranges: [SourceRange]
        public var sampleRate: Int64
        public var channels: UInt32
        public var durationUs: Int64
        /// The recordings form: empty for one WAV.
        public var recordings: [Recording] = []
        /// In playing order (`VoiceoverStitch.pieces(of:plan:)`).
        public var pieces: [VoiceoverExportPiece] = []
        public init(url: URL, name: String, ranges: [SourceRange], sampleRate: Int64, channels: UInt32, durationUs: Int64) {
            self.url = url; self.name = name; self.ranges = ranges; self.sampleRate = sampleRate; self.channels = channels; self.durationUs = durationUs
        }
        /// The recordings form. Times of the slots are on the cut: the pieces' kept lengths back to back.
        public init(name: String, recordings: [Recording], pieces: [VoiceoverExportPiece]) {
            let first = recordings.first
            self.init(url: first?.url ?? URL(fileURLWithPath: "/"), name: name, ranges: [], sampleRate: Int64(first?.sampleRate ?? 48_000),
                      channels: UInt32(first?.channels ?? 1), durationUs: first?.durationUs ?? 0)
            self.recordings = recordings; self.pieces = pieces
        }
    }

    /// What the caller probed of a placed file.
    public struct Media: Equatable, Sendable {
        public var width: Int
        public var height: Int
        public var rate: RationalRate?
        public var durationSeconds: Double
        public var hasAudio: Bool
        public var isStill: Bool
        public init(width: Int, height: Int, rate: RationalRate?, durationSeconds: Double, hasAudio: Bool, isStill: Bool) {
            self.width = width; self.height = height; self.rate = rate; self.durationSeconds = durationSeconds; self.hasAudio = hasAudio; self.isStill = isStill
        }
    }

    /// A made beat's file (an animation's chosen version) and its facts. The clip plays it once from
    /// its start: trimmed at the end when longer than the beat, ending early when shorter.
    public struct MadeMedia: Equatable, Sendable {
        public var url: URL
        public var width: Int
        public var height: Int
        public var rate: RationalRate
        public var frames: Int64
        public var hasAlpha: Bool
        /// `h264`, `hevc-alpha` or `prores-4444` (`AnimationResult.Video.Format`).
        public var format: String
        /// The asset's name in Final Cut's browser, e.g. "Japan passengers v2"; nil: the beat's label.
        public var name: String?
        public init(url: URL, width: Int, height: Int, rate: RationalRate, frames: Int64, hasAlpha: Bool, format: String, name: String? = nil) {
            self.url = url; self.width = width; self.height = height; self.rate = rate; self.frames = frames; self.hasAlpha = hasAlpha
            self.format = format; self.name = name
        }
        public var durationSeconds: Double { rate.num == 0 ? 0 : Double(frames) * Double(rate.den) / Double(rate.num) }
    }

    public struct Document: Sendable {
        public var xml: String
        /// Placed clips whose file isn't on this Mac (drive not attached): left out, listed here.
        public var offline: [PlacedClip]
        /// Made beats placed as clips of their file.
        public var made: [PlacementSlot] = []
        /// Made beats left as titled placeholders (no file, or its file is missing).
        public var placeholders: [PlacementSlot] = []
        /// Made beats whose file was named but isn't there: placeholders, and listed here too.
        public var missingMade: [PlacementSlot] = []
        public init(xml: String, offline: [PlacedClip], made: [PlacementSlot] = [], placeholders: [PlacementSlot] = [], missingMade: [PlacementSlot] = []) {
            self.xml = xml; self.offline = offline; self.made = made; self.placeholders = placeholders; self.missingMade = missingMade
        }
    }

    /// Basic Title, for the placeholders (a stock Final Cut title).
    static let titleUID = ".../Titles.localized/Bumper:Opener.localized/Basic Title.localized/Basic Title.moti"

    public static func render(projectName: String, eventName: String, rate: RationalRate = RationalRate(num: 30, den: 1), width: Int = 1920, height: Int = 1080,
                              voiceover: Voiceover, slots: [PlacementSlot], resolve: (PlacedClip) -> URL?, probe: (URL) -> Media?,
                              made: (PlacementSlot) -> MadeMedia? = { _ in nil },
                              exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> Document {
        let rate = rate.reduced
        func frames(_ us: Int64) -> Int64 { FrameRate.floorFrames(us: us, rate: rate) }
        func time(_ frames: Int64) -> String { FrameRate.timeString(frames: frames, rate: rate) }
        func seconds(_ s: Double) -> Int64 { frames(Int64((s * 1_000_000).rounded())) }
        /// A made file's length on the sequence's grid, rounded down.
        func madeFrames(_ file: MadeMedia) -> Int64 { max(1, FrameRate.sequenceFrames(sourceFrames: file.frames, source: file.rate.reduced, sequence: rate)) }

        // Resources: the sequence format, a format per other picture shape, the voiceover, each file once.
        var formats: [(id: String, name: String?, frameDuration: String?, width: Int, height: Int)] = [
            ("r1", FrameRate.standardFormatName(width: width, height: height, rate: rate), FrameRate.frameDurationString(rate), width, height),
        ]
        func formatId(_ media: Media) -> String {
            let frameDuration = media.isStill ? nil : (media.rate?.reduced).map(FrameRate.frameDurationString)
            if let found = formats.first(where: { $0.width == media.width && $0.height == media.height && $0.frameDuration == frameDuration }) { return found.id }
            let id = "r\(formats.count + 1)"
            let name = media.isStill ? "FFVideoFormatRateUndefined" : media.rate.flatMap { FrameRate.standardFormatName(width: media.width, height: media.height, rate: $0.reduced) }
            formats.append((id, name, frameDuration, media.width, media.height))
            return id
        }
        struct Asset { var id: String; var name: String; var url: URL; var media: Media; var formatId: String?; var made: MadeMedia? = nil }
        var assets: [Asset] = []
        var assetFor: [String: Int] = [:]
        var offline: [PlacedClip] = []
        var placedMade: [PlacementSlot] = [], placeholders: [PlacementSlot] = [], missingMade: [PlacementSlot] = []

        // The voiceover's assets: the one WAV, or each recording its pieces use, in the order given.
        struct Source { var id: String; var name: String; var url: URL; var duration: String; var sampleRate: Int; var channels: Int; var recording: Voiceover.Recording? }
        var sources: [Source] = []
        if voiceover.recordings.isEmpty {
            sources = [Source(id: "a1", name: voiceover.name, url: voiceover.url, duration: time(frames(voiceover.durationUs)),
                              sampleRate: Int(voiceover.sampleRate), channels: Int(voiceover.channels), recording: nil)]
        } else {
            for recording in voiceover.recordings where voiceover.pieces.contains(where: { $0.recordingId == recording.id })
                && !sources.contains(where: { $0.recording?.id == recording.id }) {
                let samples = HandoffPlanning.samples(us: recording.durationUs, sampleRate: recording.sampleRate)
                sources.append(Source(id: "a\(sources.count + 1)", name: recording.name ?? recording.url.lastPathComponent, url: recording.url,
                                      duration: FrameRate.timeString(frames: samples, rate: RationalRate(num: Int64(recording.sampleRate), den: 1)),
                                      sampleRate: recording.sampleRate, channels: recording.channels, recording: recording))
            }
        }
        let firstPlacedAsset = sources.count + 1

        // Connected items, anchored to the voiceover clip their words are in.
        struct Connected { var slot: PlacementSlot; var clip: PlacedClip?; var asset: Int? }
        var connected: [Connected] = []
        for slot in slots where slot.durationUs > 0 {
            if let clip = slot.clip {
                guard let url = resolve(clip), let media = probe(url) else { offline.append(clip); continue }
                let key = url.standardizedFileURL.path
                let index = assetFor[key] ?? {
                    let index = assets.count
                    assets.append(Asset(id: "a\(assets.count + firstPlacedAsset)", name: clip.title, url: url, media: media, formatId: formatId(media)))
                    assetFor[key] = index
                    return index
                }()
                connected.append(Connected(slot: slot, clip: clip, asset: index))
            } else if case .made = slot.kind {
                // The made file when there is one and it is there; otherwise today's titled placeholder.
                if let file = made(slot) {
                    if file.frames > 0, file.width > 0, file.height > 0, file.rate.num > 0, file.rate.den > 0, exists(file.url) {
                        let key = file.url.standardizedFileURL.path
                        let index = assetFor[key] ?? {
                            let index = assets.count
                            // Picture only. FCPXML 1.11 has no alpha setting: Final Cut reads the alpha from the file.
                            let media = Media(width: file.width, height: file.height, rate: file.rate, durationSeconds: file.durationSeconds, hasAudio: false, isStill: false)
                            assets.append(Asset(id: "a\(assets.count + firstPlacedAsset)", name: file.name ?? slot.label, url: file.url, media: media, formatId: formatId(media), made: file))
                            assetFor[key] = index
                            return index
                        }()
                        connected.append(Connected(slot: slot, clip: nil, asset: index))
                        placedMade.append(slot)
                        continue
                    }
                    missingMade.append(slot)
                }
                connected.append(Connected(slot: slot, clip: nil, asset: nil))
                placeholders.append(slot)
            }
        }

        // The primary storyline: one clip per kept range or piece, back to back, and where each one's
        // words are on the cut.
        struct Spine { var source: Int; var offset: Int64; var start: String; var frames: Int64; var fadeIn: String?; var fadeOut: String? }
        var spine: [Spine] = [], mapPieces: [HandoffTimeMap.Piece] = []
        var offset: Int64 = 0, cut: Int64 = 0
        if voiceover.recordings.isEmpty {
            for range in voiceover.ranges {
                let start = frames(range.startUs), duration = max(1, frames(range.endUs) - start)
                spine.append(Spine(source: 0, offset: offset, start: time(start), frames: duration))
                mapPieces.append(HandoffTimeMap.Piece(cutStartUs: cut, cutEndUs: cut + range.endUs - range.startUs, recordingStartUs: range.startUs,
                                                      clipStart: RationalTime(num: start * rate.den, den: rate.num), offsetFrames: offset, frames: duration))
                cut += range.endUs - range.startUs
                offset += duration
            }
        } else {
            var kept: [(recording: String, first: Int64, end: Int64)] = []
            for piece in voiceover.pieces {
                let cutStart = cut
                cut += max(piece.endUs - piece.startUs, 0)
                guard let source = sources.firstIndex(where: { $0.recording?.id == piece.recordingId }), let recording = sources[source].recording else { continue }
                let samples = HandoffPlanning.samples(us: recording.durationUs, sampleRate: recording.sampleRate)
                guard let planned = HandoffPlanning.voiceoverPiece(startUs: piece.startUs, endUs: piece.endUs, recordingSamples: samples,
                                                                   sampleRate: recording.sampleRate, sequenceRate: rate) else { continue }
                spine.append(Spine(source: source, offset: offset, start: planned.start, frames: planned.frames))
                mapPieces.append(HandoffTimeMap.Piece(cutStartUs: cutStart, cutEndUs: cut, recordingStartUs: piece.startUs,
                                                      clipStart: RationalTime(fcpxml: planned.start)!, offsetFrames: offset, frames: planned.frames))
                let hz = Int64(recording.sampleRate)
                kept.append((recording.id, FrameRate.mulDivFloor(piece.startUs, hz, 1_000_000), -FrameRate.mulDivFloor(-piece.endUs, hz, 1_000_000)))
                offset += planned.frames
            }
            // A fade out and in on every cut, as the handoff writes them; none where a piece goes straight on.
            for index in spine.indices.dropLast() {
                let before = kept[index], after = kept[index + 1]
                guard before.recording != after.recording || before.end != after.first else { continue }
                spine[index].fadeOut = HandoffPlanning.voiceoverFade
                spine[index + 1].fadeIn = HandoffPlanning.voiceoverFade
            }
        }
        let total = offset
        let map = HandoffTimeMap(pieces: mapPieces, rate: rate)
        let anchored = OverlayAnchor.plan(map: map, items: connected.map { TimeIntervalUs(startUs: $0.slot.startUs, endUs: $0.slot.endUs) })

        // Each item as a connected clip, and its beat as a marker, on its piece.
        var above = Array(repeating: [HandoffConnected](), count: spine.count), markers = Array(repeating: [HandoffMarker](), count: spine.count)
        for placed in anchored {
            let item = connected[placed.item]
            let piece = spine[placed.piece]
            // A connected clip's offset is in its parent's time: the parent's start plus how far in it begins.
            let anchor = OverlayAnchor.text(placed.offset, rate: rate, sampleRate: sources[piece.source].sampleRate)
            let duration = placed.durationFrames
            var element: HandoffConnected?
            if let asset = item.asset, let clip = item.clip {
                let a = assets[asset]
                let label = item.slot.beatId.map { "\($0) · \(clip.title)" } ?? "Gap · \(clip.title)"
                if a.media.isStill {
                    var still = HandoffConnected(kind: .still, ref: a.id, lane: 1, offset: anchor, name: label, duration: time(duration))
                    // A still plays as a slow push-in. A small photo FindGood made bigger, and a photo from a site of its
                    // own (often copyrighted), say so on one marker: "B012 · upscaled · from airliners.net".
                    still.pushIn = HandoffConnected.stillPushIn(width: a.media.width, height: a.media.height)
                    if let marker = HandoffConnected.photoMarker(clip, beat: item.slot.beatId, duration: time(1)) { still.markers = [marker] }
                    element = still
                } else {
                    // Trimmed to the moment, never past the end of the file.
                    let clipFrames = seconds(a.media.durationSeconds)
                    let start = min(seconds(clip.sourceStart), max(0, clipFrames - duration))
                    element = HandoffConnected(kind: .clip, ref: a.id, lane: 1, offset: anchor, name: label, start: time(start),
                                               duration: time(min(duration, max(1, clipFrames - start))), formatId: a.formatId, tcFormat: .ndf,
                                               audioRole: a.media.hasAudio ? "effects" : nil)
                }
            } else if let asset = item.asset, let file = assets[asset].made {
                // Played once from its start: cut at the beat's end when longer; when shorter it ends
                // early and nothing holds or loops. A marker on the clip says by how much.
                let a = assets[asset], fileFrames = madeFrames(file), length = min(duration, fileFrames)
                let beat = item.slot.beatId ?? item.slot.id
                var note: [HandoffMarker] = []
                if fileFrames != duration {
                    let by = amount(abs(fileFrames - duration), rate: rate)
                    let (value, text) = fileFrames > duration
                        ? ("\(beat) · animation trimmed", "The animation is \(by) longer than the beat, so its last \(by) are cut off.")
                        : ("\(beat) · animation short", "The animation is \(by) shorter than the beat: it ends \(by) early and nothing holds after it.")
                    note = [HandoffMarker(start: time(length - 1), duration: time(1), value: value, note: text)]
                }
                element = HandoffConnected(kind: .clip, ref: a.id, lane: 2, offset: anchor, name: "\(beat) · \(item.slot.label)", start: "0s",
                                           duration: time(length), formatId: a.formatId, tcFormat: .ndf, markers: note)
            } else if case .made(let want) = item.slot.kind {
                element = HandoffConnected(kind: .title, ref: "e1", lane: 2, offset: anchor, name: "\(want.title): \(item.slot.label)", duration: time(duration),
                                           text: "\(want.title.uppercased()): \(item.slot.label)", textStyleId: "ts\(item.slot.id)")
            }
            if let element { above[placed.piece].append(element) }
            if let beat = item.slot.beatId {
                let status: String
                switch item.slot.kind {
                case .footage(let clip): status = "\(clip.fit ?? "") option \(clip.option + 1)/\(clip.options)"
                case .made(let want): status = want.title.lowercased()
                case .missing: status = "no options yet"
                case .gap: status = "gap"
                }
                markers[placed.piece].append(HandoffMarker(start: anchor, duration: time(1), value: "\(beat) · \(status)", note: item.slot.label))
            }
        }

        var out = XMLText()
        out.line(0, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        out.line(0, "<!DOCTYPE fcpxml>")
        out.open(0, "fcpxml", [("version", FCPXMLWriter.version)])
        out.open(1, "resources", [])
        for format in formats {
            out.empty(2, "format", [("id", format.id), ("name", format.name), ("frameDuration", format.frameDuration),
                                     ("width", "\(format.width)"), ("height", "\(format.height)")])
        }
        if connected.contains(where: { $0.clip == nil && $0.asset == nil }) {
            out.empty(2, "effect", [("id", "e1"), ("name", "Basic Title"), ("uid", titleUID)])
        }
        for source in sources {
            out.open(2, "asset", [("id", source.id), ("name", source.name), ("start", "0s"), ("duration", source.duration),
                                  ("hasVideo", "0"), ("hasAudio", "1"), ("audioSources", "1"), ("audioChannels", "\(source.channels)"),
                                  ("audioRate", "\(source.sampleRate)")])
            out.empty(3, "media-rep", [("kind", "original-media"), ("src", source.url.absoluteString)])
            out.close(2, "asset")
        }
        for asset in assets {
            if let file = asset.made {
                // As Final Cut writes a picture-only file: one video source, no audio.
                out.open(2, "asset", [("id", asset.id), ("name", asset.name), ("start", "0s"), ("duration", time(madeFrames(file))), ("hasVideo", "1"),
                                      ("format", asset.formatId), ("hasAudio", "0"), ("videoSources", "1")])
                out.empty(3, "media-rep", [("kind", "original-media"), ("src", asset.url.absoluteString)])
                out.close(2, "asset")
                continue
            }
            let duration = asset.media.isStill ? "0s" : time(seconds(asset.media.durationSeconds))
            out.open(2, "asset", [("id", asset.id), ("name", asset.name), ("start", "0s"), ("duration", duration), ("hasVideo", "1"),
                                  ("hasAudio", asset.media.hasAudio ? "1" : "0"), ("format", asset.formatId),
                                  ("audioSources", asset.media.hasAudio ? "1" : nil), ("audioChannels", asset.media.hasAudio ? "2" : nil),
                                  ("audioRate", asset.media.hasAudio ? "48000" : nil)])
            out.empty(3, "media-rep", [("kind", "original-media"), ("src", asset.url.absoluteString)])
            out.close(2, "asset")
        }
        out.close(1, "resources")
        out.open(1, "library", [])
        out.open(2, "event", [("name", eventName)])
        out.open(3, "project", [("name", projectName)])
        out.open(4, "sequence", [("format", "r1"), ("duration", time(total)), ("tcStart", "0s"), ("tcFormat", "NDF"), ("audioLayout", "stereo"), ("audioRate", "48k")])
        out.open(5, "spine", [])
        for (index, piece) in spine.enumerated() {
            let source = sources[piece.source]
            FCPXMLWriter.clip(&out, 6, [("ref", source.id), ("name", source.name), ("offset", time(piece.offset)), ("start", piece.start),
                                        ("duration", time(piece.frames)), ("tcFormat", "NDF"), ("audioRole", "dialogue")],
                              keywords: [], markers: markers[index], fadeIn: piece.fadeIn, fadeOut: piece.fadeOut, connected: above[index])
        }
        out.close(5, "spine")
        out.close(4, "sequence")
        out.close(3, "project")
        out.close(2, "event")
        out.close(1, "library")
        out.close(0, "fcpxml")
        return Document(xml: out.text, offline: offline, made: placedMade, placeholders: placeholders, missingMade: missingMade)
    }

    /// A length for a marker note: frames under a second, else seconds to a tenth.
    static func amount(_ frames: Int64, rate: RationalRate) -> String {
        let seconds = Double(frames) * Double(rate.den) / Double(rate.num)
        if seconds < 1 { return frames == 1 ? "1 frame" : "\(frames) frames" }
        return String(format: "%.1f s", seconds)
    }
}

extension HandoffConnected {
    /// The marker on a placed photo saying what Simon needs to know of it: that FindGood made it bigger ("B012 ·
    /// upscaled", its note "Upscaled 3× from 640×480", or "B012 · AI enhanced", its note saying details may be made up), and where it came from when that is a site of its own ("· from
    /// airliners.net", its note the page, as a web photo is often copyrighted). Nil for a photo with neither.
    static func photoMarker(_ clip: PlacedClip, beat: String?, duration: String) -> HandoffMarker? {
        var tags: [String] = [], notes: [String] = []
        if let upscaled = clip.upscaled, GJResultMeta.isAIEnhanced(upscaled) {
            tags.append("AI enhanced")
            notes.append("\(upscaled): redrawn bigger by AI, so details (the sky, markings, lettering) may be made up; the original is kept beside it.")
        } else if let upscaled = clip.upscaled {
            tags.append("upscaled"); notes.append(upscaled)
        }
        if let site = clip.sourceSite {
            tags.append("from \(site)")
            notes.append("Photo from \(clip.sourcePage ?? site); check its rights before using it.")
        }
        guard !tags.isEmpty else { return nil }
        return HandoffMarker(start: "0s", duration: duration, value: ([beat ?? "Photo"] + tags).joined(separator: " · "), note: notes.joined(separator: " "))
    }
}
