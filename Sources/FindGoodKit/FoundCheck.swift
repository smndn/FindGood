import Foundation
import CoreGraphics
import ImageIO
import CutGoodCore

/// Looks at a fetched video (or still) the way the B-roll classifier does, so found footage is
/// searchable by the same words and filters, and also against the beats it was fetched for:
/// how well it fits each, and the stretch of the video to take. The video is kept whole; the
/// stretches are only notes.
public enum FoundCheck {
    /// v4: a stock library's watermark in the picture is its own issue, and throws the clip out.
    /// A clip checked with an earlier version and still offered is checked again (`FindRun.recheck`).
    /// v5: fit first; the full library description only for footage that fits a beat exact or close;
    /// a year in must-match settled by the title, publisher or date; the MUST SHOW subject judged
    /// strictly, other details as preferences; at most `otherLimit` other beats, the related ones.
    /// v6: a v8 beat's readings: the fit judged against the narrowest reading the footage shows, and that reading named.
    /// v7: a still that is a watermarked or stock preview, or mostly text, fits none of the beats (the photo round, `stillRule`).
    /// v8: a video says what kind it is (`video_kind`: a commercial, the news, an interview, a spotter's clip…); a spotter's
    /// clip or a creator's own video is never used, and talking to camera alone no longer makes one (an interview).
    public static let promptVersion = "findgood.found.v8"

    /// A clip checked before this version is checked again (`FindRun.stale`, `Withdrawals.toRecheck`):
    /// v4 caught stock watermarks. v5 only reworded the check, v6 only adds readings and v7 only the still rule, so a v4 check stands.
    public static let recheckBelow = 4

    /// The check stored on a record is from before `recheckBelow` ("" or an unknown name included).
    public static func needsRecheck(_ stored: String?) -> Bool {
        guard let stored, stored.hasPrefix("findgood.found.v"), let n = Int(stored.dropFirst("findgood.found.v".count)) else { return true }
        return n < recheckBelow
    }

    /// The script's other beats offered at most: neighbours and beats sharing a must-match term.
    public static let otherLimit = 30
    /// Shots kept for footage that fits no beat exact or close: a short description is enough.
    public static let unfitShots = 8

    /// A stock or licensing library's preview watermark (Getty Images, iStock, Shutterstock…).
    public static let stockWatermark = "stock-watermark"
    /// The B-roll classifier's issues and the found check's own. The classifier's list, and so its
    /// schema for your own footage, stays as it is.
    public static let issueNames = Classifier.issueNames + [stockWatermark]

    /// Why a clip with a stock watermark is thrown out, as the creator reads it.
    public static let stockReason = "Thrown out: a stock library's watermark is in the picture"

    public struct Reply: Sendable {
        public var clip: Classifier.Reply
        public var matches: [Candidate.BeatMatch]
        /// What kind of video it is (`video_kind`); `.photo` for a still, nil when the reply didn't say.
        public var videoKind: FootageKind? = nil

        /// The frames show a stock library's watermark.
        public var hasStockWatermark: Bool { clip.issues.contains(FoundCheck.stockWatermark) }
    }

    /// What the check is told about `creator_in_frame`: for a clip from an unknown uploader (Tier 3, judged by its
    /// picture: Simon, 2026-10-12), whether this is a creator's own video; for a known source, false.
    static func creatorLine(_ record: ClipRecord) -> String {
        guard record.origin?.effectiveTier == .unknown else { return "false" }
        return PromptBook.text(PromptParts.foundCheckCreator).replacingOccurrences(of: "\n", with: " ")
    }

    /// A reply that says a clip is a creator's own video (`creator_in_frame`) or a spotter's (`video_kind`): the clip is a
    /// creator's (Tier 4), whatever its uploader was taken for. Someone talking to camera is not enough: an interview is
    /// what a beat about a person wants (Simon, 2026-10-15: "we just need to find the rare interviews of Declan Ryan").
    public static func looksLikeACreators(_ reply: Reply) -> Bool {
        reply.clip.creatorInFrame || reply.videoKind.map { !$0.isUsable } ?? false
    }

    /// Why a clip is a creator's, as the log and the creator read it.
    public static func creatorReason(_ reply: Reply) -> String {
        switch reply.videoKind {
        case .spotter?: "The picture is a spotter's clip"
        case .personal?: "The picture is a creator's own video"
        default: "The picture is a creator's own video (the creator in frame)"
        }
    }

    /// `video_kind` as the check reads it: each kind with what it means (`FootageKind.checkChoices`).
    static var kindChoices: String {
        FootageKind.checkChoices.map { "\($0.0.rawValue) (\($0.1))" }.joined(separator: ", ")
    }

    /// Decided in code, not left to the AI's tier: a reply that saw a stock watermark is a reject
    /// with no beat matches, whatever else it said.
    static func settled(_ reply: Reply) -> Reply {
        guard reply.hasStockWatermark else { return reply }
        var reply = reply
        reply.clip.tier = .reject
        reply.matches = []
        return reply
    }

    /// The reply text, read and settled.
    static func reply(_ text: String, brief: Brief, media: ClipRecord.Media, changes: [Double], frames: Int, beats ids: Set<String>) throws -> Reply {
        let still = media.durationSeconds == 0
        var clip = try Classifier.parse(text, brief: brief, duration: still ? 1 : media.durationSeconds, changes: changes, frames: frames, issues: issueNames)
        let found = try matches(text, beats: ids, duration: media.durationSeconds)
        // Footage that fits no beat gets the light description: a few shots, not a full log.
        if !found.contains(where: { $0.fit.counts }) { clip.shots = Array(clip.shots.prefix(unfitShots)) }
        return settled(Reply(clip: still ? stillShots(clip) : clip, matches: found, videoKind: still ? .photo : try videoKind(text)))
    }

    /// The reply's `video_kind`; nil when it has none it knows.
    static func videoKind(_ text: String) throws -> FootageKind? {
        guard let object = try CodexVision.extractJSON(text) as? [String: Any] else { return nil }
        return FootageKind(reading: object["video_kind"] as? String)
    }

    /// `beats` are what it was fetched for; `others`, the rest of the script's beats, which a long
    /// video often has something for too.
    /// `describe` false: fit only. The library already describes the clip (a found-library clip, or a
    /// check for more beats), so only its fit, tier and issues are asked for (`FindRun.keepingDescription`).
    /// `hint`: where the finder said the moment is in a long video, in seconds (`Candidate.startHint`).
    public static func task(record: ClipRecord, sheets: [URL], brief libraryBrief: Brief, beats: [Beat], others: [Beat] = [], sheet: BeatSheet,
                            describe: Bool = true, hint: Double? = nil) throws -> CodexTask<Reply> {
        guard let media = record.media, let layout = record.sheet else { throw FindGoodError.invalid("The clip has no contact sheet yet.") }
        // Found footage also names the people in it, so they're found locally next time.
        let brief = libraryBrief.withNamedPeople
        let changes = record.facts?.visual?.changes ?? []
        let others = related(others, to: beats)
        let ids = Set((beats + others).map(\.id))
        let beatSchema = """
        "beats":{"type":"array","items":{"type":"object","required":["beat_id","fit","start_s","end_s","note"],"properties":{\
        "beat_id":{"type":"string"},"fit":{"enum":["exact","close","loose","none"]},"start_s":{"type":"number"},"end_s":{"type":"number"},\
        "note":{"type":"string"},"reading":{"enum":["literal","broader","context"]}}}}
        """
        // A video says what kind it is (a still is a photo).
        let still = media.durationSeconds == 0
        let kindSchema = #","video_kind":{"enum":["# + FootageKind.checkChoices.map { "\"\($0.0.rawValue)\"" }.joined(separator: ",") + "]}"
        let extra = still ? (["beats"], beatSchema) : (["beats", "video_kind"], beatSchema + kindSchema)
        return CodexTask(prompt: prompt(record: record, media: media, layout: layout, brief: brief, beats: beats, others: others, sheet: sheet, describe: describe,
                                        hint: hint),
                         schema: Classifier.schema(brief: brief, extra: extra, issues: issueNames), images: sheets) { text in
            try reply(text, brief: brief, media: media, changes: changes, frames: layout.timesSeconds.count, beats: ids)
        }.job(.foundCheck)
    }

    /// The other beats worth offering, at most `limit`, in script order: the found-for beats'
    /// neighbours (a long video runs on through the story), then beats sharing a must-match term
    /// or subject with them, then the nearest of the rest.
    static func related(_ others: [Beat], to beats: [Beat], limit: Int = otherLimit) -> [Beat] {
        guard others.count > limit else { return others }
        func number(_ id: String) -> Int? { Int(id.filter(\.isNumber)) }
        func terms(_ beat: Beat) -> Set<String> {
            Set((beat.match + [beat.subject?.name].compactMap { $0 }).map { $0.lowercased().trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        }
        let anchors = beats.compactMap { number($0.id) }
        let shared = beats.reduce(into: Set<String>()) { $0.formUnion(terms($1)) }
        func distance(_ index: Int, _ beat: Beat) -> Int {
            guard let n = number(beat.id), !anchors.isEmpty else { return index }
            return anchors.map { abs($0 - n) }.min()!
        }
        let ranked = others.enumerated().map { (index, beat) -> (beat: Beat, group: Int, distance: Int, index: Int) in
            let d = distance(index, beat)
            let group = d <= 3 ? 0 : !terms(beat).isDisjoint(with: shared) ? 1 : 2
            return (beat, group, d, index)
        }
        .sorted { ($0.group, $0.distance, $0.index) < ($1.group, $1.distance, $1.index) }
        let kept = Set(ranked.prefix(limit).map(\.index))
        return others.enumerated().filter { kept.contains($0.offset) }.map(\.element)
    }

    /// A still has no shots in time; its one "shot" is the picture.
    static func stillShots(_ reply: Classifier.Reply) -> Classifier.Reply {
        var reply = reply
        reply.shots = []
        return reply
    }

    static func prompt(record: ClipRecord, media: ClipRecord.Media, layout: ClipRecord.Sheet, brief: Brief, beats: [Beat], others: [Beat] = [],
                       sheet: BeatSheet, describe: Bool = true, hint: Double? = nil) -> String {
        let still = media.durationSeconds == 0
        let facets = brief.facets.map { facet in
            "  - \(facet.key): \(facet.hint)" + (facet.values.map { " (only: \($0.joined(separator: ", ")))" } ?? "")
        }.joined(separator: "\n")
        let what = still
            ? "The image is a photograph (or document) found online, shown whole."
            : """
            \(layout.pages == 1 ? "The image is a contact sheet" : "The \(layout.pages) images are contact sheets, in order,") of ONE video found \
            online: \(layout.timesSeconds.count) frames in all, \(layout.columns)×\(layout.rows) to a sheet, read left to right, top to bottom. \
            Each frame is stamped with its time in the video. Frames follow the picture, so they are not evenly spaced.
            """
        let beatLine = { (beat: Beat) in
            "- \(beat.id): narration \"\(beat.words)\"; show: \(beat.see)" + (beat.match.isEmpty ? "" : "; must match: \(beat.match.joined(separator: "; "))")
                + (beat.people.isEmpty ? "" : "; people: \(beat.people.compactMap { sheet.person($0)?.name }.joined(separator: ", "))")
                + (SubjectLine.text(beat, sheet: sheet).map { "\n  \($0)" } ?? "")
                + (BeatResearch.checkLine(beat).map { "\n  \($0)" } ?? "")
                + (HuntReadings.lines(beat, indent: "    ").map { "\n  readings, narrowest first:\n" + $0 } ?? "")
        }
        // The beats it was found for take their context too; the others (the related few) stay short.
        let others = related(others, to: beats)
        let readingsRule = (beats + others).contains { !HuntReadings.footage($0).isEmpty } ? "\n" + Self.readingsRule : ""
        let beatText = beats.map { beatLine($0) + (ContextLine.text($0, limit: 400).map { "\n  \($0)" } ?? "") }.joined(separator: "\n")
        let otherText = others.prefix(otherLimit).map(beatLine).joined(separator: "\n")
        let long = media.durationSeconds >= 180
        var origin: [String] = []
        if let o = record.origin {
            origin.append("- found at: \(o.url)")
            if let title = o.title { origin.append("- title: \(title)") }
            if let publisher = o.publisher { origin.append("- publisher: \(publisher)" + (o.channel.map { " (on \($0))" } ?? "")) }
            if let published = o.published { origin.append("- published: \(published)") }
            if let notes = o.notes, o.publisher.map({ [MovingImageArchive.publisher, PublicDomainArchive.publisher].contains($0) }) == true { origin.append("- archive note: \(notes)") }
        }
        let fullShots = still ? "an empty list (it is a still)." : "the distinct shots in order, \(long ? "1 to 24 (a long video has many sections; describe each one worth using: an editor searches these later)" : "1 to 8"), with start and end in seconds from the frame times, each with a description, subjects, size, motion, role, quality and hero."
        let stockWatermark = PromptBook.text(PromptParts.foundCheckWatermark, ["frame": still ? "part of the picture" : "frame"])
        let fullDescription = PromptBook.text(PromptParts.foundCheckDescribe, [
            "unfitShots": "\(unfitShots)", "creator": creatorLine(record), "watermark": stockWatermark, "shots": fullShots,
        ]) + "\n" + facets
        let fitOnly = """
        Second, the Overlay library already describes it, so don't describe it again: description "", tags, shots and \
        facets empty. Give only tier (definitely, likely, unsure, unlikely or reject, as usable overlay footage), kind, quality, \
        light, weather, people and mood from the schema's lists, issues (burned-in captions, logos and watermarks are \
        "obstructed"), hero false and creator_in_frame \(creatorLine(record)).
        \(stockWatermark)
        """
        let fit = PromptBook.text(PromptParts.foundCheckFit, [
            "what": what,
            "readings": readingsRule,
            "stretch": still ? "start_s and end_s: 0." : "start_s and end_s: the stretch that best shows it, a usable shot of about 2 to 15 seconds within the video. Up to three entries for one beat when it has several distinct good stretches; for none, 0 and 0.",
            "seen": still ? "in the picture" : "at that moment, in the stretch",
            "shows": still ? "picture shows" : "frames show",
            "stillRule": still ? "\n" + stillRule : "",
        ])
        let kind = still ? "" : "\n\n" + PromptBook.text(PromptParts.foundCheckKind, ["choices": kindChoices])
        return """
        \(fit)\(kind)

        \(describe ? fullDescription : fitOnly)

        \(ContextLine.header(sheet, beats: beats))The beats it was found for (answer each):
        \(beatText)
        \(others.isEmpty ? "" : """

        Some of the script's other beats. \(still ? "If the picture" : "If any stretch of the video") fits one of these exact or close, add an entry for it too \
        (a long video often covers several beats in different places). Leave out the ones it doesn't fit; don't list them as none:
        \(otherText)
        """)

        Project brief:
        \(brief.text)

        The \(still ? "picture" : "video"):
        \(origin.joined(separator: "\n"))
        \(still ? "- size: \(media.width)×\(media.height)" : Classifier.facts(record: record, media: media))\(still ? "" : Quotes.checkText(record: record, beats: beats, sheet: sheet, hint: hint).map { "\n\n" + $0 } ?? "")
        """
    }

    /// For a still (v7, the photo round): it goes on screen as a photograph, so one that can't is no fit.
    static var stillRule: String { PromptBook.text(PromptParts.foundCheckStill) }

    /// For beats with readings (v8, docs/HUNT_RULES.md "Readings").
    static var readingsRule: String { PromptBook.text(PromptParts.foundCheckReadings) }

    static func matches(_ text: String, beats: Set<String>, duration: Double) throws -> [Candidate.BeatMatch] {
        guard let object = try CodexVision.extractJSON(text) as? [String: Any] else { throw CodexVisionError.invalidReply("the reply was not one JSON object") }
        guard let items = object["beats"] as? [[String: Any]] else { throw CodexVisionError.invalidReply("there is no beats list") }
        return items.compactMap { item in
            guard let beat = (item["beat_id"] as? String)?.uppercased(), beats.contains(beat),
                  let fit = (item["fit"] as? String).flatMap(Candidate.Fit.init(rawValue:)) else { return nil }
            let note = (item["note"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let reading = HuntReadings.kind(item["reading"] as? String)
            guard duration > 0, fit != .none else { return Candidate.BeatMatch(beat: beat, fit: fit, note: note, reading: reading) }
            var start = min(max(0, Classifier.number(item["start_s"]) ?? 0), duration)
            var end = min(max(0, Classifier.number(item["end_s"]) ?? duration), duration)
            if end - start < 1 { start = max(0, start - 2); end = min(duration, start + 6) }
            return Candidate.BeatMatch(beat: beat, fit: fit, start: (start * 10).rounded() / 10, end: (end * 10).rounded() / 10, note: note,
                                       reading: reading)
        }
    }

    /// A still's "sheet": the picture itself, at most 2,048 px, as a JPEG the model and the app read.
    public static func stillSheet(_ url: URL, to output: URL) throws -> ClipRecord.Media {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var width = properties[kCGImagePropertyPixelWidth] as? Int, var height = properties[kCGImagePropertyPixelHeight] as? Int,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                                                            kCGImageSourceThumbnailMaxPixelSize: 2048] as CFDictionary) else {
            throw FindGoodError.invalid("\(url.lastPathComponent) isn't a picture FindGood can read.")
        }
        if let orientation = properties[kCGImagePropertyOrientation] as? Int, orientation >= 5 { swap(&width, &height) }
        try ContactSheetMaker.write(image, to: output)
        var media = ClipRecord.Media(durationSeconds: 0, width: width, height: height)
        media.codec = "still"
        return media
    }

    public static func stillLayout() -> ClipRecord.Sheet {
        ClipRecord.Sheet(layoutVersion: SheetLayout.version, columns: 1, rows: 1, timesSeconds: [0], pages: 1, plan: .standard)
    }
}
