import Foundation
import CryptoKit

// The prompts' words, changeable in Settings › AI (Simon, 2026-10-12: "if models get better, or if we prompt
// terribly, then we should be able to find the root cause" and adjust it). A prompt is split in two: the judgement it
// asks for (`PromptPart`: the role, the rules, what to look for), which can be edited, and what the code fills in and
// reads back (the beats, the clips, the reply's JSON form), which can't. A part's text names what the code puts in
// it as {{slots}}; an edit must keep every one.
//
// Every part lives in `PromptParts` (one file per area), so the words of every prompt are in one place. Edits are
// kept on this Mac in Application Support/CutGood/AI/Prompts.json, which CutGood and FindGood both read; a part with
// no edit is sent as built in, so a better built-in text reaches it with the next release.

/// One changeable part of a prompt.
public struct PromptPart: Sendable, Identifiable, Equatable {
    /// "overlay.research.instructions".
    public let id: String
    public let job: AIJob
    /// What it is, as the page names it ("What the researcher does").
    public let title: String
    /// What the code fills in, by slot ("beats": "the beats, one block each").
    public let slots: [Slot]
    /// The words as built in, slots as {{name}}.
    public let builtIn: String

    public struct Slot: Sendable, Equatable {
        public let name: String
        public let what: String
        public init(_ name: String, _ what: String) { self.name = name; self.what = what }
    }

    public init(_ id: String, job: AIJob, title: String, slots: [Slot] = [], _ builtIn: String) {
        self.id = id; self.job = job; self.title = title; self.slots = slots; self.builtIn = builtIn
    }
}

/// An edit of a part: the words, when, and the built-in words it was made from.
public struct PromptEdit: Codable, Sendable, Equatable {
    public var text: String
    public var edited: Date
    public var builtInHash: String
}

public enum PromptBook {
    // MARK: Sending

    /// The part's words as sent: the edit on this Mac when there is one, else the built-in words, with the slots
    /// filled from `values` (one pass, so a value is never read as a slot itself).
    public static func text(_ part: PromptPart, _ values: [String: String] = [:]) -> String {
        fill(edit(part)?.text ?? part.builtIn, values)
    }

    static let slotPattern = try! NSRegularExpression(pattern: #"\{\{([A-Za-z0-9_]+)\}\}"#)

    public static func fill(_ text: String, _ values: [String: String]) -> String {
        guard !values.isEmpty, text.contains("{{") else { return text }
        let ns = text as NSString
        var out = ""
        var at = 0
        for match in slotPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: match.range(at: 1))
            guard let value = values[name] else { continue }
            out += ns.substring(with: NSRange(location: at, length: match.range.location - at)) + value
            at = match.range.location + match.range.length
        }
        return out + ns.substring(from: at)
    }

    // MARK: Edits

    /// A test's folder; under XCTest edits are only read and kept with one.
    nonisolated(unsafe) public static var folderForTesting: URL?

    /// Application Support/CutGood/AI, the same for CutGood and FindGood.
    public static var folder: URL {
        if let folderForTesting { return folderForTesting }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("CutGood", isDirectory: true).appendingPathComponent("AI", isDirectory: true)
    }

    public static var file: URL { folder.appendingPathComponent("Prompts.json") }

    static var reads: Bool { folderForTesting != nil || NSClassFromString("XCTestCase") == nil }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: (file: URL, modified: Date?, edits: [String: PromptEdit])?

    /// Every edit on this Mac, by part id; read again when the file changes (an edit in the other app).
    public static func edits() -> [String: PromptEdit] {
        guard reads else { return [:] }
        let file = file
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        lock.lock(); defer { lock.unlock() }
        if let cache, cache.file == file, cache.modified == modified { return cache.edits }
        let edits = (try? Data(contentsOf: file)).flatMap { try? decoder.decode([String: PromptEdit].self, from: $0) } ?? [:]
        cache = (file, modified, edits)
        return edits
    }

    public static func edit(_ part: PromptPart) -> PromptEdit? { edits()[part.id] }

    static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}
