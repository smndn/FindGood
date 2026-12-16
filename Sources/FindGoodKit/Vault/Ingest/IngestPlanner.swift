import Foundation

/// A trip's place in the master: `MAY-26` / `BOM-KUL-ADL`. Suggested from the dropped folder; Simon can change it.
public struct TripName: Codable, Equatable, Hashable, Sendable {
    /// `MAY-26`.
    public var month: String
    /// `BOM-KUL-ADL`.
    public var route: String
    public init(month: String, route: String) { self.month = month; self.route = route }

    /// `MAY-26/BOM-KUL-ADL`: the folder under the master's RawFootage.
    public var folder: String { "\(month)/\(route)" }
    /// `MAY-26 / BOM-KUL-ADL`, as the Ingest page and `TripSummary` show trips.
    public var display: String { "\(month) / \(route)" }

    /// A month like `MAY-26` and a route that is a plain folder name.
    public var isValid: Bool {
        IngestPlanner.monthToken(month) == month && !route.isEmpty && IngestPlanner.isPlainName(route)
    }
}

/// One dropped folder, ready to send: its bundles and a `TransferJob` per file, in the order they go.
public struct IngestPlan: Codable, Equatable, Sendable {
    public var batchId: String
    public var trip: TripName
    /// The dropped folder on this Mac (the trip SSD).
    public var sourceRoot: String
    public var bundles: [CaptureBundle]
    /// In send order: starred bundles, then small files, then the rest.
    public var jobs: [TransferJob]
    public var created: Date
    public var bytes: Int64 { jobs.reduce(0) { $0 + $1.bytes } }
}

/// Turns a dropped folder into a batch of transfers (docs/VAULT.md, "Ingest and arrival receipts"). Only reads.
public enum IngestPlanner {
    public static let defaultChunkSize = 64 << 20
    /// Files at or under this size go before the big ones (sidecars, thumbnails, telemetry).
    static let smallBytes: Int64 = 16 << 20
    static let smallExtensions: Set<String> = ["lrv", "lrf", "srt", "xml", "aae", "thm", "json", "txt", "gpx", "csv", "xmp", "insp"]
    static let months = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]

    /// The plan for `folder`. `bundles` defaults to `CaptureBundler.bundles(in:)`; `starred` holds bundle ids to send
    /// first; `cameraFolders` renames camera folders (key: the folder as found, `""` for loose files at the top).
    public static func plan(folder: URL, trip: TripName, bundles: [CaptureBundle]? = nil, starred: Set<String> = [],
                            cameraFolders: [String: String] = [:], chunkSize: Int = defaultChunkSize,
                            batchId: String = VaultID.make("bat"), now: Date = Date()) throws -> IngestPlan {
        guard trip.isValid else { throw FindGoodError.invalid("A trip needs a month like MAY-26 and a route like BOM-KUL-ADL.") }
        let root = folder.standardizedFileURL
        let bundles = try bundles ?? CaptureBundler.bundles(in: root)
        struct Ranked { var key: (Int, Int, Int, String); var job: TransferJob }
        var ranked: [Ranked] = []
        for (order, bundle) in bundles.enumerated() {
            let isStarred = starred.contains(bundle.id)
            for member in bundle.members {
                let small = isSmall(member)
                let tier = isStarred ? 0 : small ? 1 : 2
                let job = TransferJob(batchId: batchId, bundleId: bundle.id,
                                      sourcePath: root.appendingPathComponent(member.relativePath).path,
                                      destinationPath: destination(for: member.relativePath, trip: trip, cameraFolders: cameraFolders),
                                      bytes: member.bytes, sha256: member.sha256, chunkSize: chunkSize)
                ranked.append(Ranked(key: (tier, isStarred && !small ? 1 : 0, order, member.relativePath), job: job))
            }
        }
        ranked.sort { $0.key < $1.key }
        return IngestPlan(batchId: batchId, trip: trip, sourceRoot: root.path, bundles: bundles, jobs: ranked.map(\.job), created: now)
    }

    /// Where a file goes under the master root: `<MONTH-YY>/<ROUTE>/<camera>/<rest of its path>`. A dropped folder
    /// that already has that shape (`MAY-26/BOM-KUL-ADL/X4/…`, or `BOM-KUL-ADL/X4/…`) keeps it.
    public static func destination(for relativePath: String, trip: TripName, cameraFolders: [String: String] = [:]) -> String {
        var parts = relativePath.split(separator: "/").map(String.init)
        while parts.count > 1, let first = parts.first,
              first.caseInsensitiveCompare(trip.month) == .orderedSame || first.caseInsensitiveCompare(trip.route) == .orderedSame {
            parts.removeFirst()
        }
        let camera: String
        if parts.count > 1 {
            let found = parts.removeFirst()
            camera = cameraFolders[found].flatMap(cleanName) ?? found
        } else {
            camera = cameraFolders[""].flatMap(cleanName) ?? guessCamera(parts.last ?? "") ?? "Other"
        }
        return ([trip.month, trip.route, camera] + parts).joined(separator: "/")
    }

    /// The camera folders in a drop, as `destination` finds them (`""` for loose files at the top), for the Ingest
    /// page to offer renaming.
    public static func cameraFolders(in bundles: [CaptureBundle], trip: TripName) -> [String] {
        var seen: [String] = []
        for member in bundles.flatMap(\.members) {
            var parts = member.relativePath.split(separator: "/").map(String.init)
            while parts.count > 1, let first = parts.first,
                  first.caseInsensitiveCompare(trip.month) == .orderedSame || first.caseInsensitiveCompare(trip.route) == .orderedSame {
                parts.removeFirst()
            }
            let key = parts.count > 1 ? parts[0] : ""
            if !seen.contains(key) { seen.append(key) }
        }
        return seen
    }

    /// The trip a drop most likely is: a month folder and a route folder in its path or its first folders
    /// (`MAY-26/BOM-KUL-ADL`); else the month most files were recorded in (`recordedDates`, or the files' dates) and
    /// the dropped folder's name.
    public static func suggestTrip(folder: URL, bundles: [CaptureBundle], recordedDates: [Date] = []) -> TripName {
        let root = folder.standardizedFileURL
        var candidates = Array(root.pathComponents.suffix(3))
        var counts: [String: Int] = [:]
        for member in bundles.flatMap(\.members) {
            for part in member.relativePath.split(separator: "/").dropLast().prefix(2) { counts[String(part), default: 0] += 1 }
        }
        candidates += counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
        let month = candidates.lazy.compactMap(monthToken).first
            ?? mostCommonMonth(recordedDates.isEmpty ? fileDates(root, bundles) : recordedDates)
            ?? monthToken(date: Date())
        let route = candidates.lazy.compactMap(routeToken).first
            ?? cleanName(root.lastPathComponent.uppercased()).flatMap { monthToken($0) == nil ? $0 : nil }
            ?? "TRIP"
        return TripName(month: month, route: route)
    }

    /// Works out every job's SHA-256 ahead of sending (the queue otherwise does it file by file as it goes).
    public static func hash(_ plan: inout IngestPlan, progress: (@Sendable (_ done: Int64, _ total: Int64) async -> Void)? = nil) async throws {
        let total = plan.bytes
        var before: Int64 = 0
        for index in plan.jobs.indices {
            let start = before
            if plan.jobs[index].sha256 == nil {
                plan.jobs[index].sha256 = try await IngestHash.file(URL(fileURLWithPath: plan.jobs[index].sourcePath)) { done in
                    await progress?(start + done, total)
                }
            }
            before += plan.jobs[index].bytes
            await progress?(before, total)
        }
    }

    // MARK: - Pieces

    static func isSmall(_ member: CaptureBundle.Member) -> Bool {
        switch member.role {
        case .sidecar, .preview, .telemetry: return true
        default: break
        }
        let ext = (member.relativePath as NSString).pathExtension.lowercased()
        return smallExtensions.contains(ext) || member.bytes <= smallBytes
    }

    /// `MAY-26`, `may_2026`, `2026-05` → `MAY-26`.
    static func monthToken(_ name: String) -> String? {
        let parts = name.uppercased().split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == " " }).map(String.init)
        guard parts.count == 2 else { return nil }
        if let month = months.firstIndex(of: String(parts[0].prefix(3))), parts[0].count >= 3, parts[0].allSatisfy(\.isLetter), let year = Int(parts[1]), parts[1].count == 2 || parts[1].count == 4 {
            return months[month] + "-" + String(format: "%02d", year % 100)
        }
        if parts[0].count == 4, let year = Int(parts[0]), year > 1990, let month = Int(parts[1]), (1...12).contains(month) {
            return months[month - 1] + "-" + String(format: "%02d", year % 100)
        }
        return nil
    }

    static func monthToken(date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: date)
        return months[(parts.month ?? 1) - 1] + "-" + String(format: "%02d", (parts.year ?? 2000) % 100)
    }

    /// `BOM-KUL-ADL`: two or more airport codes joined by `-`. Month names never count.
    static func routeToken(_ name: String) -> String? {
        let parts = name.split(separator: "-").map(String.init)
        guard parts.count >= 2, parts.allSatisfy({ $0.count == 3 && $0 == $0.uppercased() && $0.allSatisfy(\.isLetter) }),
              !parts.contains(where: { months.contains($0) }),
              PlaceBook.routeAirports([name]).count >= 1 else { return nil }
        return name
    }

    static func mostCommonMonth(_ dates: [Date]) -> String? {
        guard !dates.isEmpty else { return nil }
        var counts: [String: Int] = [:]
        for date in dates { counts[monthToken(date: date), default: 0] += 1 }
        return counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }

    /// The files' own dates (cards keep the recording time as the file's date), from a sample.
    static func fileDates(_ root: URL, _ bundles: [CaptureBundle]) -> [Date] {
        bundles.prefix(200).compactMap { bundle in
            guard let member = bundle.members.first else { return nil }
            let values = try? root.appendingPathComponent(member.relativePath).resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            return values?.contentModificationDate ?? values?.creationDate
        }
    }

    /// A camera from a loose file's name, when it's plain from it.
    static func guessCamera(_ name: String) -> String? {
        let upper = name.uppercased(), ext = (name as NSString).pathExtension.lowercased()
        if ["insv", "insp", "lrv"].contains(ext) { return "Insta360" }
        if upper.hasPrefix("DJI_") || ["lrf", "srt"].contains(ext) { return "DJI" }
        if upper.hasPrefix("GX") || upper.hasPrefix("GH") || upper.hasPrefix("GOPR") { return "GoPro" }
        if upper.hasPrefix("IMG_") && ["mov", "heic", "aae", "jpg", "png", "dng"].contains(ext) { return "iPhone" }
        return nil
    }

    static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains(":") && name.count <= 120
    }

    static func cleanName(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return isPlainName(trimmed) ? trimmed : nil
    }
}
