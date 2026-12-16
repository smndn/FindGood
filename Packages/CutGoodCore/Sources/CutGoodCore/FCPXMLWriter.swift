import Foundation

/// Serializes a `cutgood.handoff.v1` document to FCPXML 1.11 (CUTTING_ROOM_PLAN.md §7.3; 1.11, Final Cut
/// 10.6+, for `adjust-colorConform`).
/// Existing combined-project output keeps the byte-level v1 golden contract in
/// `tests/conformance/handoff-v1/`. The `takes` extension is Mac-only today; there is
/// no TypeScript handoff writer in this repository. Output uses two-space indentation,
/// fixed attribute order, `/>` for empty elements, and a trailing newline.
public enum FCPXMLWriter {
    public static let version = "1.11"

    /// The FCPXML text. Pure: it writes what the document says and adds no arithmetic,
    /// so call `Handoff.validate()` first (`write` does) to catch a document Final Cut
    /// would reject.
    public static func render(_ handoff: Handoff) -> String {
        var out = XMLText()
        out.line(0, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        out.line(0, "<!DOCTYPE fcpxml>")
        out.open(0, "fcpxml", [("version", version)])
        out.open(1, "resources", [])
        for format in handoff.formats {
            out.empty(2, "format", [("id", format.id), ("name", format.name), ("frameDuration", format.frameDuration),
                                     ("width", "\(format.width)"), ("height", "\(format.height)"), ("colorSpace", format.colorSpace)])
        }
        for effect in handoff.effects ?? [] {
            out.empty(2, "effect", [("id", effect.id), ("name", effect.name), ("uid", effect.uid)])
        }
        for asset in handoff.assets {
            // DTD 1.6+: `asset` holds `media-rep+`; the file URL never sits on `asset` itself.
            out.open(2, "asset", [("id", asset.id), ("name", asset.name), ("start", asset.start), ("duration", asset.duration),
                                  ("hasVideo", flag(asset.hasVideo)), ("hasAudio", flag(asset.hasAudio)), ("format", asset.formatId),
                                  ("audioSources", asset.audioSources.map(String.init)), ("audioChannels", asset.audioChannels.map(String.init)),
                                  ("audioRate", asset.audioRate)])
            out.empty(3, "media-rep", [("kind", "original-media"), ("src", asset.src)])
            out.close(2, "asset")
        }
        for take in handoff.takes {
            out.open(2, "media", [("id", take.id), ("name", take.name)])
            sequence(&out, 3, take.sequence, handoff: handoff)
            out.close(2, "media")
        }
        out.close(1, "resources")
        out.open(1, "library", [])
        out.open(2, "event", [("name", handoff.options.eventName)])
        if !handoff.options.projectOnly {
            // A still has no length to make a browser clip of; it is used where it is connected.
            for asset in handoff.assets where !asset.isStill {
                clip(&out, 3, [("ref", asset.id), ("name", asset.name), ("start", asset.start), ("duration", asset.duration),
                               ("format", asset.formatId), ("tcFormat", asset.tcFormat.rawValue), ("audioRole", asset.audioRole)],
                     keywords: asset.keywords, markers: asset.markers, note: asset.note, colorConform: asset.hdr)
            }
        }
        if !handoff.options.projectOnly {
            for folder in handoff.collections ?? [] where !folder.keywords.isEmpty {
                out.open(3, "collection-folder", [("name", folder.name)])
                for keyword in folder.keywords { out.empty(4, "keyword-collection", [("name", keyword)]) }
                out.close(3, "collection-folder")
            }
        }
        // A compound held only inside another has no browser clip of its own.
        for take in handoff.takes where take.nested != true {
            out.empty(3, "ref-clip", [("ref", take.id), ("name", take.name), ("start", "0s"),
                                       ("duration", take.duration.description)])
        }
        if let sequence = handoff.sequence {
            out.open(3, "project", [("name", handoff.options.projectName)])
            self.sequence(&out, 4, sequence, handoff: handoff)
            out.close(3, "project")
        }
        // The reels' send: a project per reel, in the same event.
        for project in handoff.projects ?? [] {
            out.open(3, "project", [("name", project.name)])
            self.sequence(&out, 4, project.sequence, handoff: handoff)
            out.close(3, "project")
        }
        out.close(2, "event")
        out.close(1, "library")
        out.close(0, "fcpxml")
        return out.text
    }

    private static func sequence(_ out: inout XMLText, _ depth: Int, _ sequence: HandoffSequence, handoff: Handoff) {
        out.open(depth, "sequence", [("format", sequence.formatId), ("tcStart", sequence.tcStart), ("tcFormat", sequence.tcFormat.rawValue),
                                      ("audioLayout", sequence.audioLayout), ("audioRate", sequence.audioRate)])
        if sequence.spine.isEmpty {
            out.empty(depth + 1, "spine", [])
        } else {
            out.open(depth + 1, "spine", [])
            spineItems(&out, depth + 2, sequence.spine, handoff: handoff)
            out.close(depth + 1, "spine")
        }
        out.close(depth, "sequence")
    }

    /// A spine's items, a sequence's or a connected storyline's.
    private static func spineItems(_ out: inout XMLText, _ depth: Int, _ items: [HandoffSpineClip], handoff: Handoff) {
        for item in items {
            if item.isRefClip {
                refClip(&out, depth, item, name: handoff.takes.first { $0.id == item.assetId }?.name ?? item.assetId)
                continue
            }
            if item.isGap {
                gap(&out, depth, item, handoff: handoff)
                continue
            }
            let asset = handoff.asset(item.assetId)
            clip(&out, depth, [("ref", item.assetId), ("name", asset?.name ?? item.assetId), ("offset", item.offset), ("start", item.start),
                               ("duration", item.duration), ("format", item.formatId), ("tcFormat", (asset?.tcFormat ?? .ndf).rawValue),
                               ("audioRole", item.audioRole), ("enabled", item.enabled == false ? "0" : nil)], keywords: item.keywords, markers: item.markers, scale: item.scale,
                 volume: item.volume, volumeKeyframe: item.volumeKeyframe, fadeIn: item.fadeIn, fadeOut: item.fadeOut, connected: item.connected ?? [],
                 transform: item.transform, filters: item.filters ?? [], colorConform: item.colorConform, timeMap: item.timeMap ?? [],
                 audioOffChannels: item.audioOffChannels)
        }
    }

    /// An `asset-clip` with its children in DTD order: the note, its speed (`timeMap`), the video adjustments
    /// (`adjust-crop`, `adjust-conform`, `adjust-transform`), the audio's (`adjust-volume`), anchored
    /// items (`FCPXMLConnected`; a voiceover's pieces have them, its overlay, and a reel's clips), then
    /// keywords, then markers, then its sound turned off (`audioOff`), then video effects. Markers before an anchored
    /// clip fail DTD validation.
    ///
    /// Fades are the clip's fade handles, as Final Cut writes them: `adjust-volume` holding its
    /// `amount` parameter with a `fadeIn` and/or `fadeOut` of that length. No `type`, so each takes
    /// the DTD's default (`easeIn` in, `easeOut` out). Imported into Final Cut 2026-09-30: each
    /// join shows a 5 ms fade handle either side, no warnings.
    static func clip(_ out: inout XMLText, _ depth: Int, _ attributes: [(String, String?)], keywords: [HandoffKeyword], markers: [HandoffMarker],
                     note: String? = nil, scale: String? = nil, volume: String? = nil, volumeKeyframe: HandoffKeyframe? = nil, fadeIn: String? = nil, fadeOut: String? = nil,
                     connected: [HandoffConnected] = [], transform: HandoffTransform? = nil, filters: [HandoffFilter] = [],
                     colorConform: HandoffHDR? = nil, timeMap: [HandoffTimePoint] = [], audioOffChannels: Int? = nil) {
        guard !keywords.isEmpty || !markers.isEmpty || note != nil || scale != nil || volume != nil || volumeKeyframe != nil || fadeIn != nil || fadeOut != nil || !connected.isEmpty
                || transform != nil || !filters.isEmpty || colorConform != nil || !timeMap.isEmpty || audioOffChannels != nil else {
            return out.empty(depth, "asset-clip", attributes)
        }
        out.open(depth, "asset-clip", attributes)
        if let note { out.line(depth + 1, "<note>\(XMLText.escape(note))</note>") }
        self.timeMap(&out, depth + 1, timeMap)
        if let scale { out.empty(depth + 1, "adjust-transform", [("scale", "\(scale) \(scale)")]) }
        if let transform { adjustPicture(&out, depth + 1, transform) }
        adjustColorConform(&out, depth + 1, colorConform)
        adjustVolume(&out, depth + 1, amount: volume, fadeIn: fadeIn, fadeOut: fadeOut, keyframe: volumeKeyframe)
        for item in connected { FCPXMLConnected.write(&out, depth + 1, item) }
        for keyword in keywords {
            out.empty(depth + 1, "keyword", [("start", keyword.start), ("duration", keyword.duration), ("value", keyword.value)])
        }
        for marker in markers {
            out.empty(depth + 1, "marker", [("start", marker.start), ("duration", marker.duration), ("value", marker.value), ("completed", marker.completed), ("note", marker.note)])
        }
        audioOff(&out, depth + 1, channels: audioOffChannels)
        videoFilters(&out, depth + 1, filters)
        out.close(depth, "asset-clip")
    }

    /// A clip's sound turned off with its picture on (`HandoffSpineClip.audioOffChannels`): one
    /// `<audio-channel-source srcCh="1, 2" enabled="0">` over all of its file's channels (`"1"` for mono), the
    /// component Final Cut shows under Clip ▸ Expand Audio Components, there disabled. Its level and fades stay on
    /// the clip. After the markers and before the video effects, as the DTD orders an `asset-clip`. Nothing for nil.
    static func audioOff(_ out: inout XMLText, _ depth: Int, channels: Int?) {
        guard let channels, channels > 0 else { return }
        out.empty(depth, "audio-channel-source", [("srcCh", (1...channels).map(String.init).joined(separator: ", ")), ("enabled", "0")])
    }

    /// A clip's speed: `<timeMap>`, each point a straight line on from the one before; nothing for none.
    static func timeMap(_ out: inout XMLText, _ depth: Int, _ points: [HandoffTimePoint]) {
        guard !points.isEmpty else { return }
        out.open(depth, "timeMap", [])
        for point in points { out.empty(depth + 1, "timept", [("time", point.time), ("value", point.value), ("interp", "linear")]) }
        out.close(depth, "timeMap")
    }

    /// A picture's place (`HandoffTransform`): its trim, how it is conformed, then where it is, how big and how
    /// turned, then how solid, in the DTD's order. A move's keyframes go in each adjustment's `param`s (its trim
    /// edges inside `trim-rect`), as Final Cut writes them. Nothing for Final Cut's defaults.
    static func adjustPicture(_ out: inout XMLText, _ depth: Int, _ transform: HandoffTransform) {
        let keys = transform.keyframes ?? HandoffKeyframes()
        if transform.trim != nil || keys.trims {
            let trim = transform.trim ?? HandoffTransform.Trim(left: "0", top: "0", right: "0", bottom: "0")
            out.open(depth, "adjust-crop", [("mode", "trim")])
            let edges = [("left", keys.trimLeft), ("top", keys.trimTop), ("right", keys.trimRight), ("bottom", keys.trimBottom)]
            let attributes = [("left", trim.left), ("top", trim.top), ("right", trim.right), ("bottom", trim.bottom)].map { ($0.0, Optional($0.1)) }
            if keys.trims {
                out.open(depth + 1, "trim-rect", attributes)
                for (name, frames) in edges { animated(&out, depth + 2, name, frames) }
                out.close(depth + 1, "trim-rect")
            } else {
                out.empty(depth + 1, "trim-rect", attributes)
            }
            out.close(depth, "adjust-crop")
        }
        if let conform = transform.conform { out.empty(depth, "adjust-conform", [("type", conform.rawValue)]) }
        if transform.position != nil || transform.anchor != nil || transform.scaleAttribute != nil || transform.rotation != nil || keys.transforms {
            let attributes = [("position", transform.position), ("scale", transform.scaleAttribute), ("rotation", transform.rotation),
                              ("anchor", transform.anchor)]
            if keys.transforms {
                out.open(depth, "adjust-transform", attributes)
                for (name, frames) in [("position", keys.position), ("scale", keys.scale), ("rotation", keys.rotation)] { animated(&out, depth + 1, name, frames) }
                out.close(depth, "adjust-transform")
            } else {
                out.empty(depth, "adjust-transform", attributes)
            }
        }
        if transform.opacity != nil || !(keys.opacity?.isEmpty ?? true) {
            if let frames = keys.opacity, !frames.isEmpty {
                out.open(depth, "adjust-blend", [("amount", transform.opacity)])
                animated(&out, depth + 1, "amount", frames)
                out.close(depth, "adjust-blend")
            } else {
                out.empty(depth, "adjust-blend", [("amount", transform.opacity)])
            }
        }
    }

    /// A parameter changing as it plays: `<param name>` holding its `keyframeAnimation`; nothing when it holds.
    static func animated(_ out: inout XMLText, _ depth: Int, _ name: String, _ frames: [HandoffKeyframe]?) {
        guard let frames, !frames.isEmpty else { return }
        out.open(depth, "param", [("name", name)])
        out.open(depth + 1, "keyframeAnimation", [])
        for frame in frames {
            out.empty(depth + 2, "keyframe", [("time", frame.time), ("value", frame.value), ("interp", frame.interp), ("curve", frame.curve)])
        }
        out.close(depth + 1, "keyframeAnimation")
        out.close(depth, "param")
    }

    /// Video effects, each with its parameters by name; they come last among a clip's children.
    static func videoFilters(_ out: inout XMLText, _ depth: Int, _ filters: [HandoffFilter]) {
        for filter in filters {
            guard !filter.params.isEmpty else { out.empty(depth, "filter-video", [("ref", filter.ref), ("name", filter.name)]); continue }
            out.open(depth, "filter-video", [("ref", filter.ref), ("name", filter.name)])
            for param in filter.params { out.empty(depth + 1, "param", [("name", param.name), ("key", param.key), ("value", param.value)]) }
            out.close(depth, "filter-video")
        }
    }

    /// `adjust-colorConform` for a clip of an HDR file (`HandoffHDR`): Final Cut's Color Conform on
    /// Automatic, the conversion it picks itself for that curve into the standard-range project, peak
    /// nits at its defaults. The last of the video adjustments. Nothing for standard range.
    static func adjustColorConform(_ out: inout XMLText, _ depth: Int, _ hdr: HandoffHDR?) {
        guard let hdr else { return }
        out.empty(depth, "adjust-colorConform", [("enabled", "1"), ("autoOrManual", "automatic"), ("conformType", hdr.conformType),
                                                  ("peakNitsOfPQSource", "1000"), ("peakNitsOfSDRToPQSource", "100")])
    }

    /// `adjust-volume`: its `amount` (a level, `-96dB`) when there is one, and the fade handles in its
    /// `amount` parameter. `linearFadeOut` writes the fade out as `type="linear"` (a montage's music);
    /// otherwise each fade takes the DTD's default. Nothing when there is neither.
    static func adjustVolume(_ out: inout XMLText, _ depth: Int, amount: String?, fadeIn: String? = nil, fadeOut: String? = nil, linearFadeOut: Bool = false, keyframe: HandoffKeyframe? = nil) {
        guard fadeIn != nil || fadeOut != nil || keyframe != nil else {
            if let amount { out.empty(depth, "adjust-volume", [("amount", amount)]) }
            return
        }
        out.open(depth, "adjust-volume", [("amount", amount)])
        out.open(depth + 1, "param", [("name", "amount")])
        if let fadeIn { out.empty(depth + 2, "fadeIn", [("type", linearFadeOut ? "linear" : nil), ("duration", fadeIn)]) }
        if let fadeOut { out.empty(depth + 2, "fadeOut", [("type", linearFadeOut ? "linear" : nil), ("duration", fadeOut)]) }
        if let keyframe {
            out.open(depth + 2, "keyframeAnimation", [])
            out.empty(depth + 3, "keyframe", [("time", keyframe.time), ("value", keyframe.value)])
            out.close(depth + 2, "keyframeAnimation")
        }
        out.close(depth + 1, "param")
        out.close(depth, "adjust-volume")
    }

    /// A `<gap>` on a spine (a montage pick with no clip, or a segment's voiceover or montage holding its
    /// sound and pictures): its connected items, its connected storylines (or a loose one's clips, each
    /// connected in its lane on its own), then its markers.
    static func gap(_ out: inout XMLText, _ depth: Int, _ item: HandoffSpineClip, handoff: Handoff) {
        let attributes: [(String, String?)] = [("name", item.gapName ?? "Gap"), ("offset", item.offset), ("start", item.start), ("duration", item.duration)]
        let connected = item.connected ?? [], storylines = item.storylines ?? []
        guard !connected.isEmpty || !storylines.isEmpty || !item.markers.isEmpty else { return out.empty(depth, "gap", attributes) }
        out.open(depth, "gap", attributes)
        for element in connected { FCPXMLConnected.write(&out, depth + 1, element) }
        for storyline in storylines where storyline.loose == true {
            for clip in storyline.spine where !clip.isGap && !clip.isRefClip {
                let offset = storyline.offset == "0s" ? clip.offset
                    : (RationalTime(fcpxml: storyline.offset)?.adding(RationalTime(fcpxml: clip.offset) ?? .zero)?.description ?? clip.offset)
                let asset = handoff.asset(clip.assetId)
                self.clip(&out, depth + 1, [("ref", clip.assetId), ("lane", "\(storyline.lane)"), ("offset", offset), ("name", asset?.name ?? clip.assetId),
                                            ("start", clip.start), ("duration", clip.duration), ("format", clip.formatId),
                                            ("tcFormat", (asset?.tcFormat ?? .ndf).rawValue), ("audioRole", clip.audioRole),
                                            ("enabled", clip.enabled == false ? "0" : nil)],
                          keywords: clip.keywords, markers: clip.markers, scale: clip.scale, volume: clip.volume, volumeKeyframe: clip.volumeKeyframe, fadeIn: clip.fadeIn,
                          fadeOut: clip.fadeOut, connected: clip.connected ?? [], transform: clip.transform, filters: clip.filters ?? [],
                          colorConform: clip.colorConform, timeMap: clip.timeMap ?? [], audioOffChannels: clip.audioOffChannels)
            }
        }
        for storyline in storylines where storyline.loose != true {
            out.open(depth + 1, "spine", [("lane", "\(storyline.lane)"), ("offset", storyline.offset), ("name", storyline.name)])
            spineItems(&out, depth + 2, storyline.spine, handoff: handoff)
            out.close(depth + 1, "spine")
        }
        for marker in item.markers {
            out.empty(depth + 1, "marker", [("start", marker.start), ("duration", marker.duration), ("value", marker.value), ("completed", marker.completed), ("note", marker.note)])
        }
        out.close(depth, "gap")
    }

    /// A compound on a spine: `<ref-clip>` with what is connected to it (the block's overlay), then its
    /// keywords and markers, in the DTD's order.
    static func refClip(_ out: inout XMLText, _ depth: Int, _ item: HandoffSpineClip, name: String) {
        let attributes: [(String, String?)] = [("ref", item.assetId), ("name", name), ("offset", item.offset), ("start", item.start), ("duration", item.duration)]
        let connected = item.connected ?? []
        guard !connected.isEmpty || !item.keywords.isEmpty || !item.markers.isEmpty else { return out.empty(depth, "ref-clip", attributes) }
        out.open(depth, "ref-clip", attributes)
        for element in connected { FCPXMLConnected.write(&out, depth + 1, element) }
        for keyword in item.keywords {
            out.empty(depth + 1, "keyword", [("start", keyword.start), ("duration", keyword.duration), ("value", keyword.value)])
        }
        for marker in item.markers {
            out.empty(depth + 1, "marker", [("start", marker.start), ("duration", marker.duration), ("value", marker.value), ("completed", marker.completed), ("note", marker.note)])
        }
        out.close(depth, "ref-clip")
    }

    static func flag(_ value: Bool) -> String { value ? "1" : "0" }

    /// Writes the `.fcpxmld` bundle (`Info.fcpxml` with `handoff.json` beside it, for
    /// "Rewrite for this Mac") and, when `flatURL` is given, the same text as a flat
    /// `.fcpxml`. Each is replaced whole: the bundle is built beside its destination and
    /// swapped in, the flat file is written atomically. Validates first, then finds its HDR clips
    /// (`Handoff.conformingHDR`).
    public static func write(_ handoff: Handoff, bundleURL: URL, flatURL: URL? = nil) throws {
        try handoff.validate()
        let handoff = handoff.conformingHDR()
        let xml = Data(render(handoff).utf8), json = try handoff.encoded()
        let fm = FileManager.default
        let parent = bundleURL.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".\(bundleURL.lastPathComponent).\(UUID().uuidString).tmp", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        try xml.write(to: staging.appendingPathComponent("Info.fcpxml"), options: .atomic)
        try json.write(to: staging.appendingPathComponent("handoff.json"), options: .atomic)
        // The flat file is written beside where it goes first, so the pair is published together: when the flat one
        // can't go in (its name is a folder, say), the bundle goes back to what it was and nothing is half sent.
        var flatStaging: URL?
        if let flatURL {
            try fm.createDirectory(at: flatURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let temp = flatURL.deletingLastPathComponent().appendingPathComponent(".\(flatURL.lastPathComponent).\(UUID().uuidString).tmp")
            try xml.write(to: temp, options: .atomic)
            flatStaging = temp
        }
        defer { if let flatStaging { try? fm.removeItem(at: flatStaging) } }
        // Move the old bundle aside rather than deleting it first, so a failed swap leaves the previous export in place.
        var old: URL?
        if fm.fileExists(atPath: bundleURL.path) {
            let aside = parent.appendingPathComponent(".\(bundleURL.lastPathComponent).\(UUID().uuidString).old", isDirectory: true)
            try fm.moveItem(at: bundleURL, to: aside)
            old = aside
        }
        func restore() {
            try? fm.removeItem(at: bundleURL)
            if let old { try? fm.moveItem(at: old, to: bundleURL) }
        }
        do { try fm.moveItem(at: staging, to: bundleURL) } catch { if let old { try? fm.moveItem(at: old, to: bundleURL) }; throw error }
        if let flatURL, let flatStaging, rename(flatStaging.path, flatURL.path) != 0 {
            let why = String(cString: strerror(errno))
            restore()
            throw CoreError.invalid("Couldn't write \(flatURL.lastPathComponent): \(why).")
        }
        if let old { try? fm.removeItem(at: old) }
    }
}

/// A connected item, as both exports write it (the Cutting Room's handoff and the overlay's own send,
/// `PlacementFCPXML`): the first step of Phase 5's one writer. A clip is an `<asset-clip>`, a still a
/// `<video>`, a placeholder a `<title>` holding its text in a style of its own (Helvetica Neue 60,
/// white, centred), a reel's caption a `<caption>` holding its line; then its size (`adjust-transform`,
/// or a reel's whole `HandoffTransform`), a clip's level, markers, its sound turned off, and video effects last,
/// in the DTD's order.
enum FCPXMLConnected {
    static func write(_ out: inout XMLText, _ depth: Int, _ item: HandoffConnected) {
        if item.kind == .caption { return caption(&out, depth, item) }
        let placed: [(String, String?)] = [("ref", item.ref), ("lane", "\(item.lane)"), ("offset", item.offset), ("name", item.name),
                                           ("start", item.start), ("duration", item.duration)]
        let name: String
        var attributes = placed
        switch item.kind {
        case .clip:
            name = "asset-clip"
            attributes += [("format", item.formatId), ("tcFormat", (item.tcFormat ?? .ndf).rawValue), ("audioRole", item.audioRole),
                           ("srcEnable", item.videoOnly == true ? "video" : (item.audioOnly == true ? "audio" : nil)),
                           ("enabled", item.enabled == false ? "0" : nil)]
        case .still: name = "video"
        case .title, .caption: name = "title"
        }
        // Turned off (a clip disabled with V): every story element can be, not just an asset clip.
        if item.kind != .clip, item.enabled == false { attributes.append(("enabled", "0")) }
        let hasVolume = item.volume != nil || item.volumeKeyframe != nil || item.fadeIn != nil || item.fadeOut != nil
        let filters = item.filters ?? []
        let timeMap = item.kind == .clip ? item.timeMap ?? [] : []
        let colorConform = item.kind == .clip ? item.colorConform : nil
        let audioOff = item.kind == .clip ? item.audioOffChannels : nil
        guard item.kind == .title || !item.markers.isEmpty || hasVolume || item.scale != nil || item.transform != nil || !filters.isEmpty
              || !timeMap.isEmpty || item.pushIn != nil || item.zoom != nil || colorConform != nil || audioOff != nil else {
            return out.empty(depth, name, attributes)
        }
        out.open(depth, name, attributes)
        if item.kind == .title, let runs = item.textRuns, !runs.isEmpty {
            self.runs(&out, depth + 1, runs)
        } else if item.kind == .title, let text = item.text, let style = item.textStyleId {
            self.text(&out, depth + 1, text, styleId: style, style: item.textStyle ?? .placeholder)
        }
        // Its speed (a made animation sped up to fill its clip): a retime, before the adjustments as the DTD orders it.
        FCPXMLWriter.timeMap(&out, depth + 1, timeMap)
        // A still's slow push-in, Final Cut's Ken Burns: from the whole picture to the rect, before its size as the DTD orders it.
        if let push = item.pushIn {
            out.open(depth + 1, "adjust-crop", [("mode", "pan")])
            out.empty(depth + 2, "pan-rect", [("left", "0"), ("top", "0"), ("right", "0"), ("bottom", "0")])
            out.empty(depth + 2, "pan-rect", [("left", push.left), ("top", push.top), ("right", push.right), ("bottom", push.bottom)])
            out.close(depth + 1, "adjust-crop")
        }
        // Its size (the overlay's `OverlayScale`): the first of the video adjustments, after a title's text.
        if let scale = item.scale { out.empty(depth + 1, "adjust-transform", [("scale", "\(scale) \(scale)")]) }
        // A still's slow zoom: its scale keyframed at the clip's start and end, straight from one to the other.
        if let zoom = item.zoom, let from = OverlayScale.fcpxml(zoom.from) ?? Optional("1"), let to = OverlayScale.fcpxml(zoom.to) ?? Optional("1") {
            out.open(depth + 1, "adjust-transform", [("scale", "\(from) \(from)")])
            out.open(depth + 2, "param", [("name", "scale")])
            out.open(depth + 3, "keyframeAnimation", [])
            out.empty(depth + 4, "keyframe", [("time", item.start), ("value", "\(from) \(from)"), ("curve", "linear")])
            out.empty(depth + 4, "keyframe", [("time", end(start: item.start, duration: item.duration)), ("value", "\(to) \(to)"), ("curve", "linear")])
            out.close(depth + 3, "keyframeAnimation")
            out.close(depth + 2, "param")
            out.close(depth + 1, "adjust-transform")
        }
        if let transform = item.transform { FCPXMLWriter.adjustPicture(&out, depth + 1, transform) }
        FCPXMLWriter.adjustColorConform(&out, depth + 1, colorConform)
        // A clip's level and fade (a montage's music, a time-lapse's silence), before its markers as the DTD orders them.
        if item.kind == .clip, hasVolume { FCPXMLWriter.adjustVolume(&out, depth + 1, amount: item.volume, fadeIn: item.fadeIn, fadeOut: item.fadeOut, linearFadeOut: true, keyframe: item.volumeKeyframe) }
        for marker in item.markers {
            out.empty(depth + 1, "marker", [("start", marker.start), ("duration", marker.duration), ("value", marker.value), ("completed", marker.completed), ("note", marker.note)])
        }
        // Its sound off, its picture on (the mix as heard), after its markers as the DTD orders an `asset-clip`.
        FCPXMLWriter.audioOff(&out, depth + 1, channels: audioOff)
        FCPXMLWriter.videoFilters(&out, depth + 1, filters)
        out.close(depth, name)
    }

    /// Where a clip that starts at `start` and lasts `duration` ends, in its own time (`0s` start: its duration).
    static func end(start: String, duration: String) -> String {
        if start == "0s" { return duration }
        guard let s = RationalTime(fcpxml: start), let d = RationalTime(fcpxml: duration), let e = s.adding(d) else { return duration }
        return e.den == 1 ? "\(e.num)s" : "\(e.num)/\(e.den)s"
    }

    /// A caption: its line in the caption lane, on its role, placed at the top or bottom of the frame,
    /// its style as Final Cut writes an iTT caption's.
    static func caption(_ out: inout XMLText, _ depth: Int, _ item: HandoffConnected) {
        out.open(depth, "caption", [("lane", "\(item.lane)"), ("offset", item.offset), ("name", item.name), ("start", item.start),
                                    ("duration", item.duration), ("role", item.role), ("enabled", item.enabled == false ? "0" : nil)])
        if let text = item.text, let style = item.textStyleId {
            self.text(&out, depth + 1, text, styleId: style, style: item.textStyle ?? .caption, placement: item.placement)
        }
        out.close(depth, "caption")
    }

    /// `<text>` holding `text` in the style `styleId`, and that style's definition.
    static func text(_ out: inout XMLText, _ depth: Int, _ text: String, styleId: String, style: HandoffTextStyle, placement: String? = nil) {
        let opening = "<text\(XMLText.attributes([("placement", placement)]))>"
        out.line(depth, "\(opening)<text-style ref=\"\(XMLText.escape(styleId))\">\(XMLText.escape(text))</text-style></text>")
        definition(&out, depth, styleId: styleId, style: style)
    }

    /// `<text>` holding each run in its style, then each style's definition once.
    static func runs(_ out: inout XMLText, _ depth: Int, _ runs: [HandoffTextRun]) {
        let inside = runs.map { "<text-style ref=\"\(XMLText.escape($0.styleId))\">\(XMLText.escape($0.text))</text-style>" }.joined()
        out.line(depth, "<text>\(inside)</text>")
        var defined: Set<String> = []
        for run in runs where defined.insert(run.styleId).inserted { definition(&out, depth, styleId: run.styleId, style: run.style) }
    }

    static func definition(_ out: inout XMLText, _ depth: Int, styleId: String, style: HandoffTextStyle) {
        out.open(depth, "text-style-def", [("id", styleId)])
        out.empty(depth + 1, "text-style", [("font", style.font), ("fontSize", style.fontSize), ("fontFace", style.fontFace), ("fontColor", style.fontColor),
                                            ("backgroundColor", style.backgroundColor), ("strokeColor", style.strokeColor),
                                            ("strokeWidth", style.strokeWidth), ("shadowColor", style.shadowColor),
                                            ("shadowOffset", style.shadowOffset), ("shadowBlurRadius", style.shadowBlurRadius),
                                            ("alignment", style.alignment)])
        out.close(depth, "text-style-def")
    }
}

/// Indented XML lines. Attributes with a nil value are left out.
struct XMLText {
    private(set) var text = ""

    mutating func line(_ depth: Int, _ content: String) {
        text += String(repeating: "  ", count: depth) + content + "\n"
    }
    mutating func open(_ depth: Int, _ name: String, _ attributes: [(String, String?)]) {
        line(depth, "<\(name)\(Self.attributes(attributes))>")
    }
    mutating func empty(_ depth: Int, _ name: String, _ attributes: [(String, String?)]) {
        line(depth, "<\(name)\(Self.attributes(attributes))/>")
    }
    mutating func close(_ depth: Int, _ name: String) { line(depth, "</\(name)>") }

    static func attributes(_ attributes: [(String, String?)]) -> String {
        attributes.compactMap { name, value in value.map { " \(name)=\"\(escape($0))\"" } }.joined()
    }

    /// Escapes for a double-quoted attribute or text: `& < > "`, and tab, newline and
    /// carriage return as character references so attribute normalization keeps them.
    /// Characters XML 1.0 forbids (other C0 controls, U+FFFE, U+FFFF) are dropped: a
    /// transcript can contain anything, and one stray byte makes the whole file unreadable.
    static func escape(_ value: String) -> String {
        var out = ""
        out.unicodeScalars.reserveCapacity(value.unicodeScalars.count)
        for scalar in value.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\t": out += "&#9;"
            case "\n": out += "&#10;"
            case "\r": out += "&#13;"
            default:
                if scalar.value < 0x20 || scalar.value == 0xFFFE || scalar.value == 0xFFFF { continue }
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}
