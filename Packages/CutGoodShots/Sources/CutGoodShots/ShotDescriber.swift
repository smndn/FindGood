import AVFoundation
import CoreGraphics
import CoreText
import CutGoodCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The AI half of the shot index (docs/SHOT_LANGUAGE.md §2). A found video is triaged in one call: every
/// shot on a numbered sheet, each sorted into B-roll, talking, graphic, title or unusable. Then only the
/// B-roll shots are described, about ten a call, each shown as its start, middle and end, in the shot
/// language, with names from the shared list (`ShotNames`). Own footage skips the triage: its windows are
/// B-roll unless the clip is someone talking to camera. In the test, Sonnet sorted 190 news-edit shots into
/// 26 B-roll, 73 talking and 27 graphics, and described 280 shots in 28 calls.
public enum ShotDescriber {
    public static let promptVersion = "findgood.shots.v1"
    /// Shots described in one call.
    static let batch = 10
    /// Shots on one triage sheet.
    static let sheetSize = 40

    // MARK: The whole AI pass

    /// Triages and describes `record`'s shots that still need it, saving after every call. Returns what the
    /// calls used.
    public static func run(_ initial: ShotIndex, url: URL, source: String, talking: Bool = false, names initialNames: ShotNames = .standard(),
                           ai: any ShotAI, own: Bool, save: (ShotIndex) throws -> Void,
                           remember: ([ShotName]) -> Void = { _ in }, step: (String) -> Void = { _ in }) async throws -> ShotUsage {
        var index = initial
        // A newer prompt invalidates old descriptions before the first checkpoint. Otherwise a
        // cancelled first batch would mark the remaining old descriptions as current on resume.
        if index.described?.promptVersion != promptVersion {
            for i in index.shots.indices { index.shots[i].about = nil }
        }
        var spent = ShotUsage()
        func add(_ u: ShotUsage) {
            if let t = u.tokens { spent.tokens = (spent.tokens ?? 0) + t }
            if let c = u.costUSD { spent.costUSD = (spent.costUSD ?? 0) + c }
        }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-shots-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        // 1. Sort the shots.
        let untriaged = index.shots.indices.filter { index.shots[$0].use == nil }
        if !untriaged.isEmpty {
            if own {
                for i in untriaged { index.shots[i].use = (talking ? ShotLanguage.Use.talking : ShotLanguage.Use.broll).rawValue }
            } else {
                var start = 0
                while start < untriaged.count {
                    try Task.checkCancellation()
                    let part = Array(untriaged[start..<min(untriaged.count, start + sheetSize)])
                    start += part.count
                    step("Sorting \(index.shots.count) shots")
                    let sheet = scratch.appendingPathComponent("triage-\(start).jpg")
                    try await Images.triageSheet(url: url, shots: part.map { index.shots[$0] }, to: sheet)
                    let (uses, usage) = try await ai.perform(triageTask(source: source, count: part.count, sheet: sheet))
                    add(usage)
                    for (n, i) in part.enumerated() { index.shots[i].use = uses[n + 1] ?? ShotLanguage.Use.unusable.rawValue }
                    try save(index)
                }
            }
            try save(index)
        }

        // 2. Describe the B-roll.
        var names = initialNames
        let pending = index.shots.indices.filter {
            index.shots[$0].isBroll && (index.shots[$0].about == nil || index.described?.promptVersion != promptVersion)
        }
        var start = 0
        while start < pending.count {
            try Task.checkCancellation()
            let part = Array(pending[start..<min(pending.count, start + batch)])
            start += part.count
            step("Describing shots \(start) of \(pending.count)")
            var strips: [URL] = []
            for i in part {
                let strip = scratch.appendingPathComponent("\(index.shots[i].id).jpg")
                try await Images.strip(url: url, shot: index.shots[i], to: strip)
                strips.append(strip)
            }
            let shots = part.map { index.shots[$0] }
            let (replies, usage) = try await ai.perform(describeTask(source: source, shots: shots, picture: index.picture, strips: strips, names: names, own: own))
            add(usage)
            var added: [ShotName] = []
            for (n, i) in part.enumerated() {
                guard let reply = replies[n + 1] else { continue }
                if let use = reply.use { index.shots[i].use = use }
                if index.shots[i].isBroll { index.shots[i].about = normalised(reply.about, names: &names, added: &added) }
            }
            remember(added)
            index.described = ShotIndex.Described(model: ai.modelLabel, promptVersion: promptVersion)
            try save(index)
        }
        if index.described?.promptVersion != promptVersion {
            index.described = ShotIndex.Described(model: ai.modelLabel, promptVersion: promptVersion)
            try save(index)
        }
        return spent
    }

    /// Whether `record` still needs the AI: unsorted shots, or B-roll shots not described with this prompt.
    public static func needsAI(_ index: ShotIndex) -> Bool {
        if index.shots.contains(where: { $0.use == nil }) { return true }
        let broll = index.shots.filter(\.isBroll)
        return !broll.isEmpty && (index.described?.promptVersion != promptVersion || broll.contains { $0.about == nil })
    }

    // MARK: Names

    /// Subjects spelled the shared way: an alias becomes its name, an airport its "Name (IATA)", and a name the
    /// list lacks is kept, marked new and added to the library's list. Generic things ("airliner") have no name.
    public static func normalised(_ about: ShotIndex.About, names: inout ShotNames, added: inout [ShotName]) -> ShotIndex.About {
        var about = about
        about.subjects = about.subjects.compactMap { subject in
            var s = subject
            if s.type == "airport", let code = s.name.range(of: #"\(([A-Z]{3})\)"#, options: .regularExpression).map({ String(s.name[$0].dropFirst().dropLast()) }),
               let airport = PlaceBook.airport(code) {
                s.name = "\(airport.name) (\(airport.code))"
                return s
            }
            guard ["airline", "aircraft", "organisation", "person", "place"].contains(s.type) else { return s }
            let (name, known) = names.canonical(s.type, s.name)
            s.name = name
            if !known {
                s.new = true
                let entry = ShotName(type: s.type, name: name, new: true)
                names.add(entry)
                added.append(entry)
            }
            return s
        }
        var seen = Set<String>()
        about.subjects = about.subjects.filter { seen.insert($0.type + ":" + ShotNames.fold($0.name)).inserted }
        return about
    }

    // MARK: Triage

    public static func triageTask(source: String, count: Int, sheet: URL) -> CodexTask<[Int: String]> {
        let uses = ShotLanguage.Use.allCases.map(\.rawValue)
        let prompt = """
        You are sorting the shots of one video for a YouTube aviation channel's B-roll library. The sheet shows each \
        shot's middle frame, numbered 1 to \(count). Read the sheet with care, then give every shot one use:
        - broll: footage an editor could lay over a voiceover (aircraft, airports, cabins, crews at work, places, crowds, \
        archive film, CGI of aircraft), even with captions or a logo burned in.
        - talking: someone speaking to camera or being interviewed, a presenter, a press conference speaker.
        - graphic: made graphics, text cards, charts, maps, logo animations, screen recordings.
        - title: an opening or closing card, a subscribe screen.
        - unusable: black, blurred beyond use, a transition.
        Source: \(source).
        """
        let schema = #"{"type":"object","required":["shots"],"properties":{"shots":{"type":"array","items":{"type":"object","required":["n","use"],"properties":{"n":{"type":"integer"},"use":{"enum":["#
            + uses.map { "\"\($0)\"" }.joined(separator: ",") + "]}}}}}}"
        return CodexTask(prompt: prompt, schema: schema, images: [sheet]) { text in
            guard let object = json(text), let shots = object["shots"] as? [[String: Any]] else {
                throw CodexVisionError.invalidReply("no shots list")
            }
            var out: [Int: String] = [:]
            for s in shots {
                guard let n = (s["n"] as? NSNumber)?.intValue else { continue }
                out[n] = ShotLanguage.pick(s["use"], uses, or: ShotLanguage.Use.unusable.rawValue)
            }
            guard out.count >= max(1, count * 3 / 4) else { throw CodexVisionError.invalidReply("only \(out.count) of \(count) shots sorted") }
            return out
        }.job(.shots)
    }

    // MARK: Describe

    public struct Reply: Sendable { public var use: String?; public var about: ShotIndex.About }

    public static func describeTask(source: String, shots: [ShotIndex.Shot], picture: ShotIndex.Picture, strips: [URL], names: ShotNames, own: Bool) -> CodexTask<[Int: Reply]> {
        let facts = shots.enumerated().map { n, shot in
            var notes: [String] = []
            if !shot.captions.isEmpty { notes.append("captions burned in") }
            if !picture.bugs.isEmpty { notes.append("a logo bug") }
            if let any = shot.framing.any, any.keeps < 0.995 { notes.append(String(format: "a clean crop keeps %.0f%% of the picture", any.keeps * 100)) }
            if shot.flags.contains("view-change") { notes.append("the view changes inside it") }
            return String(format: "- %d: %.1f–%.1f s (%.1f s)", n + 1, shot.start, shot.end, shot.duration) + (notes.isEmpty ? "" : "; " + notes.joined(separator: ", "))
        }.joined(separator: "\n")
        let prompt = """
        You are indexing footage for a YouTube aviation channel's B-roll library, so a beat in a script can find the right \
        shot. Each image is ONE shot: three frames side by side, from its start, middle and end, numbered in the order \
        given. Describe what is visible; never invent.

        For each shot:
        - use: broll, or talking / graphic / title / unusable if it is really that.
        - description: one sentence an editor would search for: subject, setting, light, camera.
        - subjects: who and what is in it, one entry per thing (never a list in one name). type: \(ShotLanguage.subjectTypes.joined(separator: ", ")). \
        sure: seen (readable or unmistakable in the frames), likely (strongly implied by the source or context), guess. \
        evidence: what shows it (livery text, tail logo, registration, title). variant: the livery or era when you can tell \
        (from the liveries below). Generic things ("an airliner", "passengers") go in the description, not subjects.
        - view, action, size, motion, role, render: one word each from the lists.
        - era_from / era_to: the years it was filmed, only when the picture or source shows it (archive film, a dated livery); \
        null for anything that could be recent. era_evidence says why.
        - problems: what limits reuse. quality 1–5, judged against its era and kind (great 1940s film can be 5). mood: a word or two.
        - search: 3 to 6 short phrases someone would type to find this shot.

        Names: use these spellings when one fits; otherwise write the name as the thing calls itself. Aircraft as maker + \
        model, only as specific as you can see (Boeing 787 rather than 787-9 when the variant isn't clear). An airport as \
        "Name (IATA)". A person by full name only when on-screen text or the source makes it certain, otherwise not as a subject.
        Airlines:
        \(names.promptList("airline"))
        Aircraft:
        \(names.promptList("aircraft"))

        Source: \(source).
        Shots (what the Mac measured):
        \(facts)
        """
        func one(_ values: [String]) -> String { #"{"enum":["# + values.map { "\"\($0)\"" }.joined(separator: ",") + "]}" }
        let subject = #"{"type":"object","required":["type","name","sure","evidence","variant"],"properties":{"type":"# + one(ShotLanguage.subjectTypes)
            + #","name":{"type":"string"},"sure":"# + one(ShotLanguage.sureness) + #","evidence":{"type":"string"},"variant":{"type":["string","null"]}}}"#
        let item = """
        {"type":"object","required":["n","use","description","subjects","view","action","size","motion","role","render","era_from","era_to",\
        "era_evidence","problems","quality","mood","search"],"properties":{"n":{"type":"integer"},"use":\(one(ShotLanguage.Use.allCases.map(\.rawValue))),\
        "description":{"type":"string"},"subjects":{"type":"array","items":\(subject)},"view":\(one(ShotLanguage.views)),\
        "action":\(one(ShotLanguage.actions)),"size":\(one(ShotLanguage.sizes)),"motion":\(one(ShotLanguage.motions)),"role":\(one(ShotLanguage.roles)),\
        "render":\(one(ShotLanguage.renders)),"era_from":{"type":["integer","null"]},"era_to":{"type":["integer","null"]},\
        "era_evidence":{"type":["string","null"]},"problems":{"type":"array","items":\(one(ShotLanguage.problems))},\
        "quality":{"type":"integer","minimum":1,"maximum":5},"mood":{"type":"string"},"search":{"type":"array","items":{"type":"string"}}}}
        """
        let schema = #"{"type":"object","required":["shots"],"properties":{"shots":{"type":"array","items":"# + item + "}}}"
        let count = shots.count
        return CodexTask(prompt: prompt, schema: schema, images: strips) { text in
            guard let object = json(text), let items = object["shots"] as? [[String: Any]] else { throw CodexVisionError.invalidReply("no shots list") }
            var out: [Int: Reply] = [:]
            for item in items {
                guard let n = (item["n"] as? NSNumber)?.intValue, (1...count).contains(n) else { continue }
                out[n] = parse(item)
            }
            guard out.count >= max(1, count * 3 / 4) else { throw CodexVisionError.invalidReply("only \(out.count) of \(count) shots described") }
            return out
        }.job(.shots)
    }

    /// One shot's reply, every list value checked against the shot language.
    public static func parse(_ item: [String: Any]) -> Reply {
        func strings(_ v: Any?) -> [String] { (v as? [Any] ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }
        let subjects: [ShotIndex.Subject] = (item["subjects"] as? [[String: Any]] ?? []).compactMap { s in
            guard let name = (s["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
            let evidence = (s["evidence"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let variant = (s["variant"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return ShotIndex.Subject(type: ShotLanguage.pick(s["type"], ShotLanguage.subjectTypes, or: "object"), name: name,
                                     sure: ShotLanguage.pick(s["sure"], ShotLanguage.sureness, or: "guess"), evidence: evidence, variant: variant)
        }
        var era: ShotIndex.Era?
        if let from = (item["era_from"] as? NSNumber)?.intValue {
            era = ShotIndex.Era(from: from, to: (item["era_to"] as? NSNumber)?.intValue ?? from, evidence: item["era_evidence"] as? String)
        }
        let about = ShotIndex.About(
            description: (item["description"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            subjects: subjects,
            view: ShotLanguage.pick(item["view"], ShotLanguage.views, or: "other"),
            action: ShotLanguage.pick(item["action"], ShotLanguage.actions, or: "none"),
            size: ShotLanguage.pick(item["size"], ShotLanguage.sizes, or: "wide"),
            motion: ShotLanguage.pick(item["motion"], ShotLanguage.motions, or: "static"),
            role: ShotLanguage.pick(item["role"], ShotLanguage.roles, or: "cutaway"),
            render: ShotLanguage.pick(item["render"], ShotLanguage.renders, or: "live-action"),
            era: era,
            problems: strings(item["problems"]).filter { ShotLanguage.problems.contains($0) },
            quality: min(5, max(1, (item["quality"] as? NSNumber)?.intValue ?? 3)),
            mood: (item["mood"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            search: Array(strings(item["search"]).prefix(6)))
        let use = (item["use"] as? String).flatMap { ShotLanguage.Use(rawValue: $0)?.rawValue }
        return Reply(use: use, about: about)
    }

    static func json(_ text: String) -> [String: Any]? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8))) as? [String: Any]
    }

    // MARK: Images

    enum Images {
        /// Each shot's middle frame, numbered, 8 across.
        static func triageSheet(url: URL, shots: [ShotIndex.Shot], to out: URL) async throws {
            let frames = try await ShotFinder.Frames.read(url: url, times: shots.map { ($0.start + $0.end) / 2 }, tolerance: 0.04)
            let cols = 8, tw = 320, th = 180, label = 26
            let rows = (shots.count + cols - 1) / cols
            try draw(width: cols * tw, height: rows * (th + label), to: out) { ctx, height in
                for (i, frame) in frames.enumerated() {
                    let x = (i % cols) * tw, top = (i / cols) * (th + label)
                    if let frame { fit(frame, in: CGRect(x: x, y: height - top - th, width: tw, height: th), ctx: ctx) }
                    text("\(i + 1)", at: CGPoint(x: x + 6, y: height - top - th - label + 6), size: 18, ctx: ctx)
                }
            }
        }

        /// A shot's start, middle and end side by side.
        static func strip(url: URL, shot: ShotIndex.Shot, to out: URL) async throws {
            let d = shot.duration
            let times = [shot.start + min(0.25, d * 0.1), shot.start + d / 2, shot.end - min(0.25, d * 0.1)]
            let frames = try await ShotFinder.Frames.read(url: url, times: times, tolerance: 0.04)
            let fw = 640, fh = 360, gap = 4
            try draw(width: fw * 3 + gap * 2, height: fh, to: out) { ctx, height in
                for (i, frame) in frames.enumerated() {
                    if let frame { fit(frame, in: CGRect(x: i * (fw + gap), y: 0, width: fw, height: fh), ctx: ctx) }
                }
            }
        }

        static func draw(width: Int, height: Int, to out: URL, _ body: (CGContext, Int) -> Void) throws {
            guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                throw ShotError("Could not draw the shots.")
            }
            ctx.setFillColor(CGColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            body(ctx, height)
            guard let image = ctx.makeImage(),
                  let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw ShotError("Could not draw the shots.")
            }
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw ShotError("Could not save the shots.") }
        }

        static func fit(_ image: CGImage, in rect: CGRect, ctx: CGContext) {
            let ar = CGFloat(image.width) / CGFloat(max(1, image.height))
            var w = rect.width, h = rect.width / ar
            if h > rect.height { h = rect.height; w = rect.height * ar }
            ctx.draw(image, in: CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h))
        }

        static func text(_ s: String, at point: CGPoint, size: CGFloat, ctx: CGContext) {
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
            let attributed = NSAttributedString(string: s, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1)])
            ctx.textPosition = point
            CTLineDraw(CTLineCreateWithAttributedString(attributed), ctx)
        }
    }
}
