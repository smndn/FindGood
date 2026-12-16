import Foundation

/// One trip in the source (the first folders of a clip's path: `MAY-26 / MAA-BOM`) and how far
/// FindGood has got with it: what the Ingest screen lists, so new trips stand out.
public struct TripSummary: Identifiable, Equatable, Sendable {
    public var id: String { name }
    /// `MAY-26 / MAA-BOM`.
    public var name: String
    /// The path prefix every clip in the trip starts with: `MAY-26/MAA-BOM/`.
    public var prefix: String
    public var clips = 0
    public var bytes: Int64 = 0
    /// Clips with the free facts and sheets done.
    public var analysed = 0
    /// Clips classified with the current prompt and brief.
    public var classified = 0
    /// Clips classified with an older prompt or brief: worth asking again.
    public var stale = 0
    /// Clips the pre-screen kept from the AI (talking to camera).
    public var skipped = 0
    /// Clips with a transcript.
    public var transcribed = 0
    public var kept = 0
    public var copied = 0
    public var problems = 0
    /// Newest recording day, to sort the newest trips first.
    public var latestDay: String?

    public enum Stage: String, Sendable { case new, analysing, analysed, classifying, classified }

    public var stage: Stage {
        if classified + skipped == clips - problems, clips > 0 { return .classified }
        if classified + stale + skipped > 0 { return .classifying }
        if analysed == clips - problems, clips > 0 { return .analysed }
        if analysed > 0 { return .analysing }
        return .new
    }

    /// Groups the source's files into trips `depth` folders deep and counts each against the
    /// library's records.
    public static func summarise(files: [SourceFile], records: [ClipRecord], brief: Brief, depth: Int = 2) -> [TripSummary] {
        var byPath: [String: ClipRecord] = [:]
        for record in records { byPath[record.source.root + "|" + record.source.relativePath] = record }
        var trips: [String: TripSummary] = [:]
        for file in files {
            let folders = Array(file.source.folders.prefix(depth))
            let name = folders.isEmpty ? "(top level)" : folders.joined(separator: " / ")
            var trip = trips[name] ?? TripSummary(name: name, prefix: folders.isEmpty ? "" : folders.joined(separator: "/") + "/")
            trip.clips += 1
            trip.bytes += file.source.byteSize
            if let record = byPath[file.source.root + "|" + file.source.relativePath] {
                if record.facts != nil, record.sheet != nil { trip.analysed += 1 }
                let current = record.classification.map { $0.promptVersion == Classifier.promptVersion && $0.briefId == brief.id } ?? false
                if current { trip.classified += 1 }
                else if record.skipped != nil { trip.skipped += 1 }
                else if record.classification != nil { trip.stale += 1 }
                if record.hasTranscript { trip.transcribed += 1 }
                if record.keeps { trip.kept += 1 }
                if record.library != nil { trip.copied += 1 }
                if record.problem != nil, record.classification == nil { trip.problems += 1 }
                if let day = record.facts?.day, day > (trip.latestDay ?? "") { trip.latestDay = day }
            }
            trips[name] = trip
        }
        return trips.values.sorted { ($0.latestDay ?? $0.name) > ($1.latestDay ?? $1.name) }
    }
}
