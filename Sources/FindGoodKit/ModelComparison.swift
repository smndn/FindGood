import Foundation
import CutGoodCore

/// Runs the same clips through several models or efforts and lines the answers up, so a new
/// model can be judged on this footage before it becomes the default. Each variant works on its
/// own copy of the clips' records and sheets under `.findgood/experiments/<name>/`; the library
/// itself is never touched.
public enum ModelComparison {
    public struct Variant: Sendable {
        public var model: String
        public var effort: CodexOptions.ReasoningEffort
        public var name: String { "\(model)-\(effort.rawValue)" }
        public var cli: VisionCLI { model.hasPrefix("claude") ? .claudeCode : .codex }

        /// `claude-opus-5-5:medium`; the effort defaults to medium.
        public init?(_ text: String) {
            let parts = text.split(separator: ":").map(String.init)
            guard let model = parts.first, CodexOptions.isValidModel(model) else { return nil }
            self.model = model
            guard let effort = parts.count > 1 ? CodexOptions.ReasoningEffort(rawValue: parts[1]) : .medium else { return nil }
            self.effort = effort
        }
    }

    public struct Result: Sendable {
        public var variant: Variant
        public var seconds: Double
        /// Relative path to that clip's classification.
        public var answers: [String: ClipRecord.Classification]

        public var tokensPerClip: Int {
            let tokens = answers.values.compactMap(\.tokens)
            return tokens.isEmpty ? 0 : tokens.reduce(0, +) / tokens.count
        }
        public var costPerClip: Double? {
            let costs = answers.values.compactMap(\.costUSD)
            return costs.isEmpty ? nil : costs.reduce(0, +) / Double(costs.count)
        }
    }

    public static func run(library: Library, source: URL, paths: Set<String>, variants: [Variant], sheetPlan: SheetPlan = .paged,
                           progress: @escaping @Sendable (String) -> Void) async throws -> [Result] {
        let records = library.loadRecords().filter { paths.contains($0.source.relativePath) }
        guard !records.isEmpty else { throw FindGoodError.invalid("None of those clips are in the library yet. Run the free pass on them first.") }
        let brief = try library.brief()
        var results: [Result] = []
        for variant in variants {
            let experiment = Library(root: library.workspace.appendingPathComponent("experiments/\(variant.name)", isDirectory: true))
            try? FileManager.default.removeItem(at: experiment.workspace)
            try experiment.prepare()
            try brief.save(experiment.briefURL)
            for var record in records {
                // The clip's free facts and sheets carry over, so only the model differs.
                record.classification = nil
                record.review = nil
                record.library = nil
                try experiment.save(record)
                for (page, sheet) in library.sheetURLs(record).enumerated() where FileManager.default.fileExists(atPath: sheet.path) {
                    try FileManager.default.copyItem(at: sheet, to: experiment.sheetURL(record.id, page: page + 1))
                }
            }
            var options = Pipeline.Options()
            options.cli = variant.cli
            options.codex = CodexOptions(model: variant.model, reasoningEffort: variant.effort)
            options.fallback = nil
            options.reclassify = true
            options.sheetPlan = sheetPlan
            options.jobs = 3
            progress("Running \(variant.name) on \(records.count) clips…")
            let started = Date()
            try await Pipeline(library: experiment, options: options).run(source: source, filter: { paths.contains($0.source.relativePath) }) { event in
                if case .failed(let file, let reason, _, _) = event { progress("  \(variant.name) failed \(file.source.relativePath): \(reason)") }
                if case .paused(let detail) = event { progress("  \(variant.name) hit its usage limit: \(detail)") }
            }
            var answers: [String: ClipRecord.Classification] = [:]
            for record in experiment.records() { if let c = record.classification { answers[record.source.relativePath] = c } }
            results.append(Result(variant: variant, seconds: Date().timeIntervalSince(started), answers: answers))
        }
        return results
    }

    /// A plain-text side-by-side: cost and speed per variant, then each clip's answers.
    public static func report(_ results: [Result]) -> String {
        var lines = ["Variant                          clips  tokens/clip  $/clip   time   shots  agrees with first (tier / airlines)"]
        let first = results.first
        for result in results {
            let shots = result.answers.values.reduce(0) { $0 + $1.shots.count }
            var agreeTier = 0, agreeAirline = 0, shared = 0
            if let first {
                for (path, answer) in result.answers {
                    guard let other = first.answers[path] else { continue }
                    shared += 1
                    if answer.tier == other.tier { agreeTier += 1 }
                    if Set(answer.facets["airlines"] ?? []) == Set(other.facets["airlines"] ?? []) { agreeAirline += 1 }
                }
            }
            let name = result.variant.name.padding(toLength: 32, withPad: " ", startingAt: 0)
            let cost = (result.costPerClip.map { String(format: "%.3f", $0) } ?? "-").padding(toLength: 6, withPad: " ", startingAt: 0)
            lines.append(name + String(format: " %5d  %11d  ", result.answers.count, result.tokensPerClip) + cost
                         + String(format: "  %4.0fs  %5d  %d/%d / %d/%d", result.seconds, shots, agreeTier, shared, agreeAirline, shared))
        }
        let paths = Set(results.flatMap { $0.answers.keys }).sorted()
        for path in paths {
            lines.append("\n\(path)")
            for result in results {
                guard let c = result.answers[path] else { lines.append("  \(result.variant.name): no answer"); continue }
                let facets = ["airlines", "aircraft", "airports", "location", "cabin_class"].compactMap { key -> String? in
                    let values = c.facets[key] ?? []
                    return values.isEmpty ? nil : "\(key)=\(values.joined(separator: ","))"
                }.joined(separator: " ")
                lines.append("  \(result.variant.name.padding(toLength: 30, withPad: " ", startingAt: 0)) \(c.tier.rawValue) q\(c.quality) \(c.shots.count) shots \(facets)")
                lines.append("      \(c.description)")
            }
        }
        return lines.joined(separator: "\n")
    }
}
