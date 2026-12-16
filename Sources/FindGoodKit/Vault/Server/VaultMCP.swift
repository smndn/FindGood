import Foundation
import ImageIO
import UniformTypeIdentifiers

/// FindGood's footage as MCP tools for an editing agent: JSON-RPC 2.0 (`initialize`, `tools/list`, `tools/call`, `ping`),
/// over stdio (`findgood mcp`, one message per line) or `POST /mcp` on the base. The tools answer through any
/// `VaultCalls`: the base's service in-process, or a `VaultClient` talking to a base. Answers are short (ids, times,
/// one line each) unless a tool is asked for `detail`.
public final class VaultMCP: @unchecked Sendable {
    public static let protocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    /// Pictures sent to the model are at most this on their long edge.
    public static let imageEdge = 1568

    let calls: any VaultCalls
    let allows: @Sendable (VaultScope) -> Bool
    /// Whether `findgood_intake` may read a file by its path (on the agent's own Mac; never over HTTP on the base).
    let localFiles: Bool
    let version: String

    public init(calls: any VaultCalls, allows: @escaping @Sendable (VaultScope) -> Bool = { _ in true }, localFiles: Bool, version: String = VaultServer.version) {
        self.calls = calls; self.allows = allows; self.localFiles = localFiles; self.version = version
    }

    // MARK: JSON-RPC

    /// One message (or a batch) in; the answer out, or nil when there is none (notifications).
    public func handle(_ data: Data) async -> Data? {
        guard let parsed = try? JSONSerialization.jsonObject(with: data) else {
            return Self.encode(Self.failure(id: NSNull(), code: -32700, message: "That isn't JSON."))
        }
        if let batch = parsed as? [Any] {
            var answers: [[String: Any]] = []
            for item in batch { if let answer = await handleOne(item) { answers.append(answer) } }
            return answers.isEmpty ? nil : Self.encode(answers)
        }
        return await handleOne(parsed).map(Self.encode)
    }

    private func handleOne(_ item: Any) async -> [String: Any]? {
        guard let message = item as? [String: Any], let method = message["method"] as? String else {
            return Self.failure(id: (item as? [String: Any])?["id"] ?? NSNull(), code: -32600, message: "Not a JSON-RPC request.")
        }
        let id = message["id"]
        let params = message["params"] as? [String: Any] ?? [:]
        let result: [String: Any]
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            result = [
                "protocolVersion": Self.protocolVersions.contains(asked) ? asked : Self.protocolVersions[0],
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "findgood", "title": "FindGood", "version": version],
                "instructions": Self.instructions,
            ]
        case "ping":
            result = [:]
        case "tools/list":
            result = ["tools": Self.tools]
        case "tools/call":
            guard let name = params["name"] as? String else { return id.map { Self.failure(id: $0, code: -32602, message: "tools/call needs a name.") } }
            result = await call(name, params["arguments"] as? [String: Any] ?? [:])
        default:
            if method.hasPrefix("notifications/") || id == nil { return nil }
            return Self.failure(id: id!, code: -32601, message: "FindGood doesn't know “\(method)”.")
        }
        guard let id else { return nil }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func failure(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    static func encode(_ value: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
    }

    /// Reads messages a line at a time from `input` and writes each answer as a line to `output`, until `input` ends.
    public func serve(input: FileHandle, output: FileHandle) async {
        do {
            for try await line in input.bytes.lines {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, let answer = await handle(Data(trimmed.utf8)) else { continue }
                try output.write(contentsOf: answer + Data("\n".utf8))
            }
        } catch {
            FileHandle.standardError.write(Data("findgood mcp: \(error.localizedDescription)\n".utf8))
        }
    }

    // MARK: Tools

    static let instructions = """
    FindGood holds Simon's footage libraries: his own B-roll (travel and aviation, every clip classified and split into \
    described shots) and the Overlay library (footage found online, with where it came from). Search with words for what \
    should be on screen; each hit is a shot with its clip id and times. Look before choosing: findgood_sheet shows a \
    clip's contact sheet. Get a stretch as a file with findgood_export (then findgood_job). Say when a clip was used \
    (findgood_record_use). You can suggest tags, keep/reject or a rating (findgood_suggest), but Simon decides: nothing you \
    suggest changes the library.
    """

    static func schema(_ properties: [String: [String: Any]], required: [String] = []) -> [String: Any] {
        ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
    }

    static let clipId: [String: Any] = ["type": "string", "description": "A clip id (fg1-…) from a search."]
    static let detail: [String: Any] = ["type": "boolean", "description": "Everything known, as JSON, instead of the short answer."]

    static let tools: [[String: Any]] = [
        ["name": "findgood_search",
         "description": "Find shots in the footage libraries by what's on screen (or, with mode spoken, what was said). Every word must match somewhere: describe the picture (\"qantas a380 takeoff dusk\", \"cabin window wing sunrise\"). Each hit: clip id, shot id, start–end seconds, a one-line description and why it matched. Narrow with filters (ids and values from findgood_search mode facets).",
         "inputSchema": schema([
            "query": ["type": "string", "description": "Words for what should be seen (or said)."],
            "mode": ["type": "string", "enum": ["hybrid", "visual", "spoken", "facets"], "description": "hybrid (default): seen, then said. facets: the filter values and counts for the query."],
            "filters": ["type": "object", "additionalProperties": ["type": "array", "items": ["type": "string"]], "description": "Filter id to values, e.g. {\"airlines\": [\"Qantas\"], \"country\": [\"Japan\"]}."],
            "libraries": ["type": "array", "items": ["type": "string"], "description": "Library ids or kinds (broll, overlay). All footage when left out."],
            "min_quality": ["type": "integer", "minimum": 1, "maximum": 5],
            "limit": ["type": "integer", "minimum": 1, "maximum": 100, "description": "Hits to return (10 by default)."],
            "cursor": ["type": "string", "description": "From the last answer, for the next page."],
            "detail": detail,
         ], required: ["query"])],
        ["name": "findgood_clip",
         "description": "One clip: file, length, size, description, its shots with times, review, rating, uses, and whether this base has its file.",
         "inputSchema": schema(["clip_id": clipId, "detail": detail], required: ["clip_id"])],
        ["name": "findgood_sheet",
         "description": "A clip's contact sheet as a picture (frames across the clip, in reading order): look at it before choosing a shot.",
         "inputSchema": schema(["clip_id": clipId, "page": ["type": "integer", "minimum": 1, "description": "Long clips have several pages."]], required: ["clip_id"])],
        ["name": "findgood_transcript",
         "description": "What was said in a clip, with times. Optionally only between start and end seconds.",
         "inputSchema": schema(["clip_id": clipId, "start": ["type": "number"], "end": ["type": "number"]], required: ["clip_id"])],
        ["name": "findgood_resolve",
         "description": "Where a clip's bytes can be got from right now (a file on this Mac, or the base), fastest first. Give sha256 to make sure it's the same file you remember.",
         "inputSchema": schema(["clip_id": clipId, "sha256": ["type": "string"], "rendition": ["type": "string", "enum": ["original", "preview"]],
                                "start": ["type": "number"], "end": ["type": "number"]], required: ["clip_id"])],
        ["name": "findgood_export",
         "description": "Make a file of a stretch of a clip: passthrough (the original's quality, fastest), h264 (1080p) or prores422hq (for grading). Returns a job id: check it with findgood_job.",
         "inputSchema": schema(["clip_id": clipId, "start": ["type": "number"], "end": ["type": "number"],
                                "handles": ["type": "number", "description": "Seconds added before and after."],
                                "codec": ["type": "string", "enum": ["passthrough", "h264", "prores422hq"]]], required: ["clip_id"])],
        ["name": "findgood_job",
         "description": "How an export is going; when done, where its file is and its SHA-256.",
         "inputSchema": schema(["job_id": ["type": "string"]], required: ["job_id"])],
        ["name": "findgood_intake",
         "description": "File a video or picture found elsewhere into the Overlay library, with where it came from. The same bytes give back the clip id already there.",
         "inputSchema": schema([
            "path": ["type": "string", "description": "The file on this Mac."],
            "file_name": ["type": "string", "description": "Name to keep it under (\"Publisher - Title.mp4\"); the file's own name when left out."],
            "url": ["type": "string"], "publisher": ["type": "string"], "title": ["type": "string"], "credit": ["type": "string"],
            "notes": ["type": "string"], "project": ["type": "string"],
         ], required: ["path"])],
        ["name": "findgood_record_use",
         "description": "Note that a clip was used in a video (so it isn't pruned and its use is remembered).",
         "inputSchema": schema(["clip_id": clipId, "project": ["type": "string", "description": "The video's title."],
                                "how": ["type": "string", "description": "sent, exported, placed…"], "video_id": ["type": "string"], "segment_id": ["type": "string"]],
                               required: ["clip_id", "project"])],
        ["name": "findgood_suggest",
         "description": "Suggest tags, keep/reject or a 1–5 rating for a clip. It goes to Simon's review list; nothing changes until he decides.",
         "inputSchema": schema(["clip_id": clipId, "add_tags": ["type": "array", "items": ["type": "string"]], "remove_tags": ["type": "array", "items": ["type": "string"]],
                                "review": ["type": "string", "enum": ["keep", "reject"]], "rating": ["type": "integer", "minimum": 1, "maximum": 5],
                                "note": ["type": "string"]], required: ["clip_id"])],
        ["name": "findgood_libraries",
         "description": "The libraries this base holds: id, kind, name, clip count, size, whether attached.",
         "inputSchema": schema([:])],
    ]

    static let toolScopes: [String: VaultScope] = [
        "findgood_search": .read, "findgood_clip": .read, "findgood_sheet": .read, "findgood_transcript": .read, "findgood_resolve": .read,
        "findgood_job": .read, "findgood_libraries": .read, "findgood_export": .original, "findgood_intake": .intake,
        "findgood_record_use": .suggest, "findgood_suggest": .suggest,
    ]

    /// A tool's answer: its content blocks, `isError` when it said no.
    func call(_ name: String, _ args: [String: Any]) async -> [String: Any] {
        guard let scope = Self.toolScopes[name] else { return Self.text("FindGood has no tool “\(name)”.", error: true) }
        guard allows(scope) else { return Self.text("This token can't use \(name): it needs the \(scope.rawValue) scope.", error: true) }
        do {
            return try await run(name, Args(args))
        } catch {
            return Self.text(VaultError.from(error).message, error: true)
        }
    }

    struct Args {
        let raw: [String: Any]
        init(_ raw: [String: Any]) { self.raw = raw }
        func string(_ key: String) -> String? { (raw[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        /// A finite number (or text of one); nil when left out. `Infinity`, `NaN`, numbers too big for a Double and
        /// anything that isn't a number are refused, never passed on.
        func number(_ key: String) throws -> Double? {
            guard let value = raw[key], !(value is NSNull) else { return nil }
            var number: Double?
            if let text = value as? String {
                let trimmed = text.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { return nil }
                number = Double(trimmed)
            } else if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
                number = n.doubleValue
            }
            guard let number, number.isFinite else { throw VaultError.badRequest("\(key) must be a number.") }
            return number
        }
        /// A whole number that fits (within ±2^53, so it converts exactly); a fraction or anything else is refused.
        func int(_ key: String) throws -> Int? {
            guard let number = try number(key) else { return nil }
            guard number.rounded() == number, abs(number) <= 9_007_199_254_740_992 else {
                throw VaultError.badRequest("\(key) must be a whole number.")
            }
            return Int(number)
        }
        func bool(_ key: String) -> Bool { (raw[key] as? Bool) ?? ((raw[key] as? NSNumber)?.boolValue ?? false) }
        func strings(_ key: String) -> [String]? { raw[key] as? [String] }
        func required(_ key: String) throws -> String {
            guard let value = string(key) else { throw VaultError.badRequest("\(key) is needed.") }
            return value
        }
    }

    private func run(_ name: String, _ a: Args) async throws -> [String: Any] {
        switch name {
        case "findgood_search":
            var filters: [String: [String]]?
            if let raw = a.raw["filters"] as? [String: Any] {
                filters = raw.compactMapValues { ($0 as? [String]) ?? (($0 as? String).map { [$0] }) }
            }
            let request = VaultSearchRequest(text: a.string("query") ?? "", mode: a.string("mode").flatMap(VaultSearchRequest.Mode.init(rawValue:)),
                                             filters: filters, libraries: a.strings("libraries"), limit: try a.int("limit") ?? 10, cursor: a.string("cursor"),
                                             minimumQuality: try a.int("min_quality"))
            let result = try await calls.search(request)
            if a.bool("detail") { return Self.json(result) }
            if let facets = result.facets {
                let lines = facets.map { facet in "\(facet.id) (\(facet.title)): " + facet.values.prefix(12).map { "\($0.value) \($0.count)" }.joined(separator: ", ") }
                return Self.text(lines.isEmpty ? "No filters with values." : lines.joined(separator: "\n"))
            }
            guard !result.hits.isEmpty else { return Self.text("Nothing found. Try fewer or other words, or fewer filters.") }
            var lines = ["\(result.total) hit\(result.total == 1 ? "" : "s")" + (result.nextCursor.map { " (more: cursor \"\($0)\")" } ?? "")]
            for hit in result.hits {
                lines.append("\(hit.clipId)\(hit.shotId.map { " " + $0 } ?? "") \(Self.span(hit.startSec, hit.endSec)) · \(Self.line(hit.description)) (\(hit.why))")
            }
            return Self.text(lines.joined(separator: "\n"))

        case "findgood_clip":
            let clip = try await calls.clip(try a.required("clip_id"), detail: a.bool("detail"))
            if a.bool("detail") { return Self.json(clip) }
            var lines = ["\(clip.id) · \(clip.path) · " + [clip.durationSec.map { String(format: "%.1f s", $0) }, clip.width.map { "\($0)×\(clip.height ?? 0)" }, clip.codec]
                .compactMap { $0 }.joined(separator: " · ")]
            if let description = clip.description { lines.append(Self.line(description, 300)) }
            if let origin = clip.origin { lines.append("From: " + [origin.publisher, origin.title, origin.url.isEmpty ? nil : origin.url].compactMap { $0 }.joined(separator: " · ")) }
            if !clip.shots.isEmpty {
                lines.append("Shots:")
                lines += clip.shots.prefix(40).map { "  \($0.id) \(Self.span($0.startSec, $0.endSec)) \(Self.line($0.description, 140))" }
            }
            lines.append([clip.review.map { "Review: \($0)" }, clip.rating.map { "Rating: \($0)" }, "Uses: \(clip.usage?.count ?? 0)",
                          "Transcript: \(clip.hasTranscript ? "yes" : "no")", "Sheet pages: \(clip.sheetPages)",
                          "File here: \(clip.locations.contains(where: \.online) ? "yes" : "no")"].compactMap { $0 }.joined(separator: " · "))
            return Self.text(lines.joined(separator: "\n"))

        case "findgood_sheet":
            let id = try a.required("clip_id")
            let page = max(1, try a.int("page") ?? 1)
            let image = Self.fit(try await calls.sheet(id, page: page), edge: Self.imageEdge)
            return ["content": [["type": "image", "data": image.data.base64EncodedString(), "mimeType": image.type],
                                ["type": "text", "text": "Contact sheet of \(id), page \(page): frames across the clip in reading order."]],
                    "isError": false]

        case "findgood_transcript":
            let transcript = try await calls.transcript(try a.required("clip_id"))
            let from = try a.number("start") ?? 0, to = try a.number("end") ?? .infinity
            let lines = transcript.segments.filter { $0.end >= from && $0.start <= to }.map { "[\(Self.span($0.start, $0.end))] \($0.text)" }
            return Self.text(lines.isEmpty ? "Nothing said in that stretch." : lines.joined(separator: "\n"))

        case "findgood_resolve":
            let choice = try await calls.resolve(VaultResolveRequest(clipId: try a.required("clip_id"), sha256: a.string("sha256"),
                                                                     rendition: a.string("rendition").flatMap(VaultResolveRequest.Rendition.init(rawValue:)),
                                                                     startSec: try a.number("start"), endSec: try a.number("end")))
            if choice.routes.isEmpty { return Self.text(choice.unavailable ?? "No way to that clip right now.") }
            return Self.text(choice.routes.map { "\($0.kind.rawValue): \($0.address) (\(ByteCountFormatter.string(fromByteCount: $0.bytes, countStyle: .file))\($0.canSendSection ? ", can send a section" : ""))" }
                .joined(separator: "\n"))

        case "findgood_export":
            let id = try a.required("clip_id")
            let codec = try a.string("codec").map { value -> VaultExportRequest.Codec in
                guard let codec = VaultExportRequest.Codec(rawValue: value) else { throw VaultError.badRequest("codec is passthrough, h264 or prores422hq.") }
                return codec
            }
            let job = try await calls.export(id, VaultExportRequest(start: try a.number("start"), end: try a.number("end"), handles: try a.number("handles"), codec: codec))
            return Self.text("Export \(job.id) is \(job.state.rawValue). Ask findgood_job with job_id \(job.id) until it's done.")

        case "findgood_job":
            let job = try await calls.job(try a.required("job_id"))
            switch job.state {
            case .queued, .running: return Self.text("\(job.id): \(job.state.rawValue). Ask again in a few seconds.")
            case .failed: return Self.text("\(job.id) failed: \(job.problem ?? "no reason given").", error: true)
            case .done:
                guard let result = job.result else { return Self.text("\(job.id) is done.") }
                var where_ = result.url
                if let service = calls as? VaultService, let file = service.jobs.resultFile(job.id) { where_ = file.path }
                return Self.text("\(job.id) done: \(result.fileName), \(ByteCountFormatter.string(fromByteCount: result.bytes, countStyle: .file)), sha256 \(result.sha256)\nGet it: \(where_)")
            }

        case "findgood_intake":
            guard localFiles else { throw VaultError.forbidden("Over HTTP the base doesn't read files by path: send the file to POST /v1/intake.") }
            let path = (try a.required("path") as NSString).expandingTildeInPath
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), !isFolder.boolValue else { throw VaultError.notFound("There's no file at \(path).") }
            let file = URL(fileURLWithPath: path)
            let provenance = VaultIntakeProvenance(fileName: a.string("file_name") ?? file.lastPathComponent, url: a.string("url"), publisher: a.string("publisher"),
                                                   title: a.string("title"), credit: a.string("credit"), notes: a.string("notes"), project: a.string("project"))
            let result = try await calls.intake(file: file, provenance: provenance)
            return Self.text(result.existed ? "Already in the library as \(result.clipId) (\(result.path)): nothing new was written."
                                            : "Filed as \(result.clipId) at \(result.path). FindGood will read it on its next pass.")

        case "findgood_record_use":
            let result = try await calls.recordUse(try a.required("clip_id"), VaultUsageRequest(project: try a.required("project"), videoId: a.string("video_id"),
                                                                                                 segmentId: a.string("segment_id"), how: a.string("how")))
            return Self.text("Noted: \(result.clipId) has \(result.uses) use\(result.uses == 1 ? "" : "s").")

        case "findgood_suggest":
            let result = try await calls.suggest(try a.required("clip_id"), VaultSuggestion(addTags: a.strings("add_tags"), removeTags: a.strings("remove_tags"),
                                                                                             review: a.string("review"), rating: try a.int("rating"), note: a.string("note")))
            return Self.text("Suggestion \(result.id) is in Simon's review list for \(result.clipId). Nothing changes until he decides.")

        case "findgood_libraries":
            let libraries = try await calls.libraries()
            return Self.text(libraries.map { "\($0.id) · \($0.kind) · \($0.name) · \($0.clips) clips, \(ByteCountFormatter.string(fromByteCount: $0.bytes, countStyle: .file))\($0.online ? "" : " · not attached")" }
                .joined(separator: "\n"))

        default:
            return Self.text("FindGood has no tool “\(name)”.", error: true)
        }
    }

    // MARK: Answers

    static func text(_ text: String, error: Bool = false) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": error]
    }

    static func json<T: Encodable>(_ value: T) -> [String: Any] {
        let encoder = VaultJSON.encoder
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted]
        let text = (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return Self.text(text)
    }

    static func span(_ start: Double, _ end: Double) -> String { String(format: "%.1f–%.1fs", start, end) }

    static func line(_ text: String, _ limit: Int = 160) -> String {
        let one = text.replacingOccurrences(of: "\n", with: " ")
        return one.count > limit ? String(one.prefix(limit - 1)) + "…" : one
    }

    /// The picture at most `edge` on its long side, as JPEG (or as it was, when it's already small enough or can't be read).
    static func fit(_ data: Data, edge: Int) -> (data: Data, type: String) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            return (data, "image/jpeg")
        }
        if max(width, height) <= edge { return (data, "image/jpeg") }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: edge,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return (data, "image/jpeg") }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return (data, "image/jpeg") }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return (data, "image/jpeg") }
        return (out as Data, "image/jpeg")
    }
}
