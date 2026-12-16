import Foundation
import CutGoodCore
import CutGoodShots

extension ShotDescriber {
    public static func run(_ record: inout ClipRecord, url: URL, library: Library, ai: AIClient, own: Bool,
                           step: (String) -> Void = { _ in }) async throws -> AIClient.Usage {
        guard let index = record.shotIndex else { return .init() }
        var current = record, read = record
        defer { record = current }
        return try await run(index, url: url, source: source(record),
            talking: record.classification?.kind == .talkingToCamera || record.skipped != nil,
            names: names(library), ai: ai, own: own, save: { index in
                current.shotIndex = index
                // Only the shot index is this pass's: anything else saved meanwhile is kept.
                current = try library.save(current, changedFrom: read)
                read = current
            }, remember: { remember($0, in: library) }, step: step)
    }
    public static func needsAI(_ record: ClipRecord) -> Bool { record.shotIndex.map { needsAI($0) } ?? false }
    static func triageTask(record: ClipRecord, count: Int, sheet: URL) -> CodexTask<[Int: String]> {
        triageTask(source: source(record), count: count, sheet: sheet)
    }
    public static func namesURL(_ library: Library) -> URL { library.workspace.appendingPathComponent("names.json") }

    /// The shared list plus the names this library's AI added.
    public static func names(_ library: Library) -> ShotNames {
        let extra = (try? Data(contentsOf: namesURL(library))).flatMap { try? FileIO.decoder.decode([ShotName].self, from: $0) } ?? []
        return ShotNames.standard(adding: extra)
    }

    static func remember(_ new: [ShotName], in library: Library) {
        guard !new.isEmpty else { return }
        var extra = (try? Data(contentsOf: namesURL(library))).flatMap { try? FileIO.decoder.decode([ShotName].self, from: $0) } ?? []
        for name in new where !extra.contains(where: { $0.type == name.type && ShotNames.fold($0.name) == ShotNames.fold(name.name) }) {
            extra.append(name)
        }
        if let data = try? FileIO.encoder.encode(extra) { try? FileIO.writeAtomically(data, to: namesURL(library)) }
    }

    /// What the AI is told about where the clip came from.
    static func source(_ record: ClipRecord) -> String {
        if let origin = record.origin {
            return [origin.title.map { "\"\($0)\"" }, origin.publisher ?? origin.channel, origin.published].compactMap { $0 }.joined(separator: ", ")
                + " (found online)"
        }
        return "\(record.source.relativePath) (the creator's own footage)"
    }

}
