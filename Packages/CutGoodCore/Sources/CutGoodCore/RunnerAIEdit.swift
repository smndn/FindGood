import Foundation

// AI edit through the Good Junk runner: Claude Code or Codex on Simon's Mac mini, reached from any Mac
// or iPhone through Good Junk (GoodJunk docs/contracts/goodjunk.runner.v1.md). The app builds the prompt
// from the take's own timed words and parses the reply into the same `ScriptAISuggestions` the cloud
// AI edit produced, so review, resolution and apply are unchanged. No cloud transcript is needed.
//
// Kept identical in packages/apple/CutGoodCore and ios/CutGoodCore.

/// Which CLI on the runner answers.
public enum RunnerEngine: String, Codable, CaseIterable, Identifiable, Sendable {
    case claude, codex
    public var id: String { rawValue }
}

/// Engine, model and effort for AI edits. Nil model or effort leaves the CLI's default.
public struct RunnerChoice: Codable, Equatable, Sendable {
    public var engine: RunnerEngine
    public var model: String?
    public var effort: String?

    public static let codexEfforts = CLIModelStore.codexEfforts.map(\.rawValue)
}

public enum RunnerFailure: LocalizedError, Equatable, Sendable {
    case noRunner
    case engineUnavailable(String)
    case failed(code: String, message: String)
    case http(status: Int, code: String, message: String?)
    case invalidReply(String)

    public var errorDescription: String? {
        switch self {
        case .noRunner: "The Good Junk runner isn't connected. Check the Mac mini is on (its runner starts at login)."
        case .engineUnavailable(let message): message
        case .failed(let code, let message):
            switch code {
            case "rate_limited": "The AI's usage limit was reached. Try another engine or model, or wait. (\(message))"
            case "unknown_model": "The runner's CLI doesn't know that model. Pick another. (\(message))"
            case "timed_out": "The AI took too long and was stopped."
            case "runner_disconnected": "The runner went offline while working. Ask again."
            case "not_installed": "That CLI isn't installed on the runner."
            default: message
            }
        case .http(let status, let code, let message): message ?? "Good Junk answered \(status) \(code)."
        case .invalidReply(let reason): "The AI's reply couldn't be used: \(reason)."
        }
    }
}

/// The AI edit prompt (CutGood API `buildAIEditPrompt`, prompt v2, as one prompt for a CLI) and its reply.
public enum AICutPrompt {
    /// Each style's rule, as `PromptParts` has it (Settings › AI).
    static var styleRules: [ScriptAIEditStyle: String] {
        [
            .conservative: PromptBook.text(PromptParts.voiceoverStyleConservative),
            .cleanNatural: PromptBook.text(PromptParts.voiceoverStyleCleanNatural),
            .tightEnergetic: PromptBook.text(PromptParts.voiceoverStyleTightEnergetic),
            .socialHighRetention: PromptBook.text(PromptParts.voiceoverStyleSocial),
        ]
    }

    /// `words` are the take's transcript words; `script` the text it was read from (optional);
    /// `cuttingNotes` what the editor asked for; `takeNotes` the take's own notes.
    public static func build(words: [TranscriptWord], style: ScriptAIEditStyle, script: String? = nil,
                             cuttingNotes: String? = nil, takeNotes: String? = nil) -> String {
        func present(_ s: String?) -> String? {
            let t = s?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return t.isEmpty ? nil : t
        }
        var context: [String: String] = [:]
        if let s = present(script) { context["scriptContext"] = s }
        if let s = present(cuttingNotes) { context["cuttingNotes"] = s }
        if let s = present(takeNotes) { context["takeInstructions"] = s }
        // One word per line keeps the prompt compact and easy for the model to copy ids from.
        let lines = words.map { word -> String in
            var row: [String: Any] = ["id": word.id, "text": word.text]
            if let s = word.startUs { row["startUs"] = s }
            if let e = word.endUs { row["endUs"] = e }
            if !word.flags.isEmpty { row["flags"] = word.flags }
            return compactJSON(row)
        }
        return """
        \(PromptBook.text(PromptParts.voiceoverCutTask))

        STYLE — \(style.rawValue)
        \(styleRules[style] ?? "")

        OUTPUT CONTRACT
        Reply with one JSON object and nothing else: {"cuts":[{"startWordId":"…","endWordId":"…","reason":"…"}]}. Every cut is one inclusive startWordId/endWordId span copied exactly from the transcript ids. Cuts must be forward, in transcript order, non-overlapping, and as narrow as possible. Each reason is a few words (under 200 characters). Include punctuation or non-speech tokens only when they sit inside the material being removed. Do not output rewritten prose, replacement words, reordered speech, timestamps, kept ranges, commentary, or claims that edits were applied. Reply {"cuts":[]} when no safe cut exists.

        CONTEXT
        \(context.isEmpty ? "{}" : compactJSON(context))

        TRANSCRIPT (one word per line, in order)
        \(lines.joined(separator: "\n"))
        """
    }

    /// The reply's cuts, checked against `words` and merged where they touch, as `ScriptAISuggestions`.
    public static func suggestions(from reply: String, words: [TranscriptWord]) throws -> ScriptAISuggestions {
        guard let object = jsonObject(in: reply), let rows = object["cuts"] as? [[String: Any]] else {
            throw RunnerFailure.invalidReply("it wasn't the JSON asked for")
        }
        guard rows.count <= 200 else { throw RunnerFailure.invalidReply("too many cuts") }
        let positions = Dictionary(words.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
        var merged: [(start: String, end: String, reason: String)] = []
        var previousEnd = -1
        for row in rows {
            guard let startId = row["startWordId"] as? String, let endId = row["endWordId"] as? String,
                  let reason = (row["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty else {
                throw RunnerFailure.invalidReply("a cut is missing its words or reason")
            }
            guard let start = positions[startId], let end = positions[endId], start <= end, start > previousEnd else {
                throw RunnerFailure.invalidReply("a cut names unknown, reversed or overlapping words")
            }
            let short = String(reason.prefix(500))
            if let last = merged.last, start == previousEnd + 1 {
                let joined = last.reason.components(separatedBy: "; ").contains(short) ? last.reason : String("\(last.reason); \(short)".prefix(500))
                merged[merged.count - 1] = (last.start, endId, joined)
            } else {
                merged.append((startId, endId, short))
            }
            previousEnd = end
        }
        let payload: [String: Any] = [
            "schemaVersion": "cutgood.ai.cuts.v1",
            "cuts": merged.map { ["startWordId": $0.start, "endWordId": $0.end, "reason": $0.reason] },
        ]
        return try JSONDecoder().decode(ScriptAISuggestions.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    /// The first JSON object in `text`, allowing a ```json fence or words around it.
    static func jsonObject(in text: String) -> [String: Any]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = trimmed.data(using: .utf8), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] { return object }
        guard let open = trimmed.firstIndex(of: "{"), let close = trimmed.lastIndex(of: "}"), open < close else { return nil }
        let slice = String(trimmed[open...close])
        return slice.data(using: .utf8).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
    }

    static func compactJSON(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
