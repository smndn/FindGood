import Foundation
import CutGoodCore

/// Asks Codex (or Claude Code) about one clip: FindGood's rules, the creator's brief, what
/// the Mac already worked out, and the contact sheet. One clip per request: several sheets
/// in one request came back with the right descriptions on the wrong clips. Everything that
/// can be asked is asked in the same request: the image is most of the cost, extra fields
/// in the answer are little.
public enum Classifier {
    public static let promptVersion = "findgood.classify.v2"

    public static let lights = ["day", "golden-hour", "blue-hour", "night", "indoor"]
    public static let weathers = ["clear", "partly-cloudy", "overcast", "rain", "fog-haze", "storm", "snow", "not-visible"]
    public static let peoples = ["none", "passengers", "crowd", "crew", "creator"]
    public static let issueNames = ["reflections", "dirty-window", "shaky", "obstructed", "too-dark", "blurry", "overexposed"]
    public static let moods = ["calm", "busy", "dramatic", "luxurious", "gritty", "playful"]
    public static let sizes = ["wide", "medium", "close", "detail", "pov"]
    public static let motions = ["static", "pan", "tilt", "handheld", "gimbal", "moving-vehicle", "zoom"]
    public static let roles = ["establishing", "cutaway", "detail", "transition", "reveal", "atmosphere"]

    public static func task(record: ClipRecord, sheets: [URL], brief: Brief) throws -> CodexTask<Reply> {
        guard let media = record.media, let layout = record.sheet else { throw FindGoodError.invalid("The clip has no contact sheet yet.") }
        let changes = record.facts?.visual?.changes ?? []
        return CodexTask(prompt: prompt(record: record, media: media, layout: layout, brief: brief), schema: schema(brief: brief), images: sheets) {
            try parse($0, brief: brief, duration: media.durationSeconds, changes: changes, frames: layout.timesSeconds.count)
        }.job(.classifier)
    }

    // MARK: Prompt

    static func prompt(record: ClipRecord, media: ClipRecord.Media, layout: ClipRecord.Sheet, brief: Brief) -> String {
        let facets = brief.facets.map { facet in
            "  - \(facet.key): \(facet.hint)" + (facet.values.map { " (only: \($0.joined(separator: ", ")))" } ?? "")
        }.joined(separator: "\n")
        // FindGood's judgement, as built in or as edited in CutGood's Settings › AI (`PromptParts.classifierGoal`…).
        let sheetText = """
        \(layout.pages == 1 ? "The image is a contact sheet" : "The \(layout.pages) images are contact sheets, in order,") \
        of ONE video clip: \(layout.timesSeconds.count) frames in all, \(layout.columns)×\(layout.rows) to a sheet, read left to right, top to bottom\
        \(layout.pages == 1 ? "" : ", one sheet after the other"). Each frame is stamped with its time in the clip. The frames follow the \
        picture: there is one just after each big change, so they are not evenly spaced.
        """
        let goal = PromptBook.text(PromptParts.classifierGoal, ["sheet": sheetText])
        let tiers = PromptBook.text(PromptParts.classifierTiers)
        let fields = PromptBook.text(PromptParts.classifierFields)
        return """
        \(goal)

        \(tiers)

        \(fields)
        \(facets)

        Project brief from the creator:
        \(brief.text)

        The clip:
        - file: \(record.source.relativePath)
        - folders: \(record.source.folders.joined(separator: " / "))
        \(facts(record: record, media: media))
        """
    }

    /// What the Mac already knows, so the AI does not have to guess it.
    static func facts(record: ClipRecord, media: ClipRecord.Media) -> String {
        var lines = ["- length: \(ContactSheetMaker.timecode(media.durationSeconds)), \(ByteCountFormatter.string(fromByteCount: record.source.byteSize, countStyle: .file))"]
        lines.append("- picture: \(media.width)×\(media.height)" + (media.fps.map { String(format: " at %.0f fps", $0) } ?? ""))
        if record.is360 {
            lines.append("- These frames are a 360 camera’s fisheye or equirectangular preview, so describe the scene and ignore the projection distortion when judging quality.")
        }
        let facts = record.facts
        if let camera = facts?.camera, !camera.isEmpty { lines.append("- camera: \(camera)") }
        if let local = media.recordedLocal { lines.append("- recorded (camera local time): \(local)") }
        else if let recorded = media.recorded { lines.append("- recorded (camera clock, may not be local): \(ISO8601DateFormatter().string(from: recorded))") }
        if let place = facts?.gpsPlace {
            lines.append("- GPS: " + (place.airport.map { "at \($0) airport, " } ?? "near ") + "\(place.city), \(place.countryName)")
        }
        if let sun = facts?.sun { lines.append(String(format: "- sun: %.0f° above the horizon (%@)", sun.elevation, sun.light)) }
        if let route = facts?.routeAirports, !route.isEmpty { lines.append("- airports in the folder names (the trip, not proof of this shot): \(route.joined(separator: ", "))") }
        if let speech = facts?.speech {
            lines.append(String(format: "- audio: a voice in %.0f%% of the clip (longest stretch %.0f s)", speech.share * 100, speech.longestRunSeconds)
                         + (speech.sounds.isEmpty ? "" : "; also heard: \(speech.sounds.joined(separator: ", "))"))
        }
        if let transcript = record.transcript, !transcript.segments.isEmpty {
            let excerpt = transcript.text.count > 600 ? String(transcript.text.prefix(600)) + "…" : transcript.text
            lines.append("- said on the audio (automatic transcript, may have errors): \"\(excerpt)\"")
        }
        if let visual = facts?.visual {
            let changes = visual.changes.prefix(40).map { ContactSheetMaker.timecode($0) }.joined(separator: ", ")
            lines.append("- picture changes found at: " + (changes.isEmpty ? "none, the picture barely changes" : changes)
                         + String(format: " (overall movement %.2f, where 0 is locked off)", visual.activity))
        }
        return lines.joined(separator: "\n")
    }

    /// `extra` adds required top-level properties: `"name":{schema}` pairs, comma-separated.
    /// `issues` is the list the reply's issues come from (the found check adds its own).
    static func schema(brief: Brief, extra: (keys: [String], properties: String)? = nil, issues issueNames: [String] = issueNames) -> String {
        func list(_ values: [String]? = nil) -> String {
            values.map { #"{"type":"array","items":{"enum":["# + $0.map { "\"\($0)\"" }.joined(separator: ",") + "]}}" }
                ?? #"{"type":"array","items":{"type":"string"}}"#
        }
        func one(_ values: [String]) -> String { #"{"enum":["# + values.map { "\"\($0)\"" }.joined(separator: ",") + "]}" }
        let facets = brief.facets.map { "\"\($0.key)\":\(list($0.values))" }.joined(separator: ",")
        let required = brief.facets.map { "\"\($0.key)\"" }.joined(separator: ",")
        let shot = """
        {"type":"object","required":["start_s","end_s","description","subjects","size","motion","role","quality","hero"],"properties":{\
        "start_s":{"type":"number"},"end_s":{"type":"number"},"description":{"type":"string"},"subjects":\(list()),\
        "size":\(one(sizes)),"motion":\(one(motions)),"role":\(one(roles)),"quality":{"type":"integer","minimum":1,"maximum":5},"hero":{"type":"boolean"}}}
        """
        return """
        {"type":"object","required":["tier","kind","confidence","description","tags","quality","hero","light","weather","people","mood","issues",\
        "creator_in_frame","shots","facets","reason"\(extra.map { "," + $0.keys.map { "\"\($0)\"" }.joined(separator: ",") } ?? "")],"properties":{\
        "tier":\(one(Tier.allCases.map(\.rawValue))),"kind":\(one(Kind.allCases.map(\.rawValue))),\
        "confidence":{"type":"number","minimum":0,"maximum":1},"description":{"type":"string"},"tags":\(list()),\
        "quality":{"type":"integer","minimum":1,"maximum":5},"hero":{"type":"boolean"},\
        "light":\(one(lights)),"weather":\(one(weathers)),"people":\(one(peoples)),"mood":\(one(moods)),"issues":\(list(issueNames)),\
        "creator_in_frame":{"type":"boolean"},"shots":{"type":"array","items":\(shot)},\
        "facets":{"type":"object","required":[\(required)],"properties":{\(facets)}},"reason":{"type":"string"}\(extra.map { "," + $0.properties } ?? "")}}
        """
    }

    // MARK: Reply

    /// The reply as it is stored on the record, stamped with who answered and what it cost.
    public static func classification(_ reply: Reply, ai: AIClient, brief: Brief, usage: AIClient.Usage, promptVersion: String = promptVersion) -> ClipRecord.Classification {
        ClipRecord.Classification(
            tier: reply.tier, kind: reply.kind, confidence: reply.confidence, description: reply.description, tags: reply.tags,
            facets: reply.facets, quality: reply.quality, hero: reply.hero, light: reply.light, weather: reply.weather,
            people: reply.people, mood: reply.mood, issues: reply.issues,
            shot: ClipRecord.Shot(type: reply.shots.first?.size ?? "wide", motion: reply.shots.first?.motion ?? "static", creatorInFrame: reply.creatorInFrame),
            shots: reply.shots, reason: reply.reason, model: ai.modelLabel, effort: ai.options.reasoningEffort?.rawValue,
            briefId: brief.id, promptVersion: promptVersion, tokens: usage.tokens, costUSD: usage.costUSD, at: Date())
    }

    /// The model's answer, validated; the pipeline stamps the model, brief and tokens on it.
    public struct Reply: Equatable, Sendable {
        public var tier: Tier
        public var kind: Kind
        public var confidence: Double
        public var description: String
        public var tags: [String]
        public var facets: [String: [String]]
        public var quality: Int
        public var hero: Bool
        public var light: String?
        public var weather: String?
        public var people: String?
        public var mood: String?
        public var issues: [String]
        public var creatorInFrame: Bool
        public var shots: [ClipRecord.ShotSpan]
        public var reason: String
    }

    /// Throws `invalidReply`, which the runner retries once with the reason. Anything outside
    /// a list is dropped, not kept, so the filters only ever hold known values.
    static func parse(_ text: String, brief: Brief, duration: Double, changes: [Double], frames: Int, issues issueNames: [String] = issueNames) throws -> Reply {
        guard let object = try CodexVision.extractJSON(text) as? [String: Any] else { throw CodexVisionError.invalidReply("the reply was not one JSON object") }
        guard let tier = (object["tier"] as? String).flatMap(Tier.init(rawValue:)) else { throw CodexVisionError.invalidReply("tier is missing or unknown") }
        let rawFacets = object["facets"] as? [String: Any] ?? object["entities"] as? [String: Any] ?? [:]
        var facets: [String: [String]] = [:]
        for facet in brief.facets {
            var values = strings(rawFacets[facet.key])
            if let allowed = facet.values { values = values.map { $0.lowercased() }.filter(allowed.contains) }
            if facet.key == "airports" { values = values.map { $0.uppercased() }.filter { $0.count == 3 } }
            facets[facet.key] = unique(values)
        }
        let spacing = duration / Double(max(1, frames))
        let shots = ((object["shots"] as? [[String: Any]]) ?? []).compactMap { shot(from: $0, duration: duration, changes: changes, spacing: spacing) }
        return Reply(tier: tier, kind: (object["kind"] as? String).flatMap(Kind.init(rawValue:)) ?? .mixed,
                     confidence: min(1, max(0, number(object["confidence"]) ?? 0.5)),
                     description: (object["description"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                     tags: unique(strings(object["tags"]).map { $0.lowercased() }).sorted(), facets: facets,
                     quality: clampQuality(object["quality"]), hero: object["hero"] as? Bool ?? false,
                     light: pick(object["light"], lights), weather: pick(object["weather"], weathers), people: pick(object["people"], peoples),
                     mood: pick(object["mood"], moods), issues: unique(strings(object["issues"]).filter(issueNames.contains)),
                     creatorInFrame: object["creator_in_frame"] as? Bool ?? false,
                     shots: nonOverlapping(shots), reason: object["reason"] as? String ?? "")
    }

    /// Clamped to the clip, its edges moved onto a detected picture change when one is within
    /// half a frame's spacing: the sheet's times are coarse, the changes are not.
    static func shot(from item: [String: Any], duration: Double, changes: [Double], spacing: Double) -> ClipRecord.ShotSpan? {
        guard var start = number(item["start_s"]), var end = number(item["end_s"]) else { return nil }
        func snap(_ time: Double) -> Double {
            guard let nearest = changes.min(by: { abs($0 - time) < abs($1 - time) }), abs(nearest - time) <= spacing / 2 else { return time }
            return nearest
        }
        start = start <= 0.5 ? 0 : snap(min(max(0, start), duration))
        end = end >= duration - 0.5 ? duration : snap(min(max(0, end), duration))
        guard end - start >= 0.5 else { return nil }
        return ClipRecord.ShotSpan(start: (start * 10).rounded() / 10, end: (end * 10).rounded() / 10,
                                   description: (item["description"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                                   subjects: unique(strings(item["subjects"])), size: pick(item["size"], sizes) ?? "wide",
                                   motion: pick(item["motion"], motions) ?? "static", role: pick(item["role"], roles) ?? "cutaway",
                                   quality: clampQuality(item["quality"]), hero: item["hero"] as? Bool ?? false)
    }

    /// In order, each starting no earlier than the one before ends; one left under half a
    /// second is dropped. The model sometimes overlaps neighbours by a frame or two.
    static func nonOverlapping(_ shots: [ClipRecord.ShotSpan]) -> [ClipRecord.ShotSpan] {
        var kept: [ClipRecord.ShotSpan] = []
        for var shot in shots.sorted(by: { $0.start < $1.start }) {
            if let last = kept.last, shot.start < last.end { shot.start = last.end }
            if shot.end - shot.start >= 0.5 { kept.append(shot) }
        }
        return kept
    }

    static func strings(_ value: Any?) -> [String] {
        ((value as? [Any]) ?? []).compactMap { ($0 as? String)?.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.filter { !$0.isEmpty }
    }

    static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0.lowercased()).inserted }
    }

    static func pick(_ value: Any?, _ allowed: [String]) -> String? {
        (value as? String).map { $0.lowercased() }.flatMap { allowed.contains($0) ? $0 : nil }
    }

    static func clampQuality(_ value: Any?) -> Int { Int(min(5, max(1, number(value) ?? 3))) }

    static func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init) }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
