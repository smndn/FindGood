import Foundation

/// Every way to get a clip's bytes onto this Mac right now, fastest first (docs/VAULT.md, "Routes"). Pure: it is told
/// which locations are attached, whether the home base and Google Drive can be reached, and how fast each route has
/// been (`RouteSpeeds.Table`); it reads no file and asks no network.
///
/// - `local`: an original's copy on an attached drive (a copy hashed to another clip is left out). Reads only the
///   section asked for.
/// - `base`: the home base's API, when it can be reached and the clip's master copy is known; sends just a section.
/// - `drive`: the Google Drive mirror, when it can be reached and holds the clip; sends whole files.
///
/// Fastest by measured speed (bytes to move ÷ bytes a second). A route never measured is placed by an assumed speed
/// (`assumed`), which keeps unmeasured routes in the order local, then base, then drive. Ties: that same order, then a
/// copy that counts (verified) first, then a mirror before the master (the RAID stays quiet), then by name.
public enum RoutePlanner {
    /// Bytes a second assumed for a route never measured, only to order it among the others. Its
    /// `estimatedSeconds` stays nil.
    public static let assumed: [VaultRoute.Kind: Double] = [.local: 400e6, .base: 40e6, .drive: 8e6]

    /// `baseHasCopy` says whether the base can send the clip; nil leaves it to the record (its master copy). The base
    /// answering for itself sets it from the file it has.
    public static func routes(for record: ClipRecord, section: ClosedRange<Double>? = nil, locations: [VaultLocation],
                              attached: [AttachedLocation], baseReachable: Bool, driveAvailable: Bool,
                              speeds: RouteSpeeds.Table = RouteSpeeds.Table(), baseHasCopy: Bool? = nil) -> RouteChoice {
        let whole = max(0, record.source.byteSize)
        let part = sectionBytes(record, section)
        let byId = Dictionary(locations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let mountedAt = Dictionary(attached.map { ($0.location.id, $0.root) }, uniquingKeysWith: { first, _ in first })
        // The original's copies the record knows of, at locations this library knows, not hashed to another clip.
        let copies = (record.locations ?? []).filter { $0.role == .original && byId[$0.at] != nil && !record.isKnownMismatch($0) }

        struct Candidate { var route: VaultRoute; var verified: Bool; var mirror: Bool; var name: String }
        var candidates: [Candidate] = []
        func estimate(_ kind: VaultRoute.Kind, _ locationId: String, _ bytes: Int64) -> Double? {
            speeds.bytesPerSecond(kind, locationId: locationId).flatMap { $0 > 0 ? Double(bytes) / $0 : nil }
        }

        for copy in copies {
            // By the path's words only (`..` and absolute paths still refused): planning touches no disk, not even a
            // sleeping RAID's folders. A route only says where the bytes can be read; whether a copy counts is
            // `LocationVerifier`'s to say, and it does look at links.
            guard let location = byId[copy.at], location.kind == .volume, let root = mountedAt[location.id],
                  let file = try? location.urlByWords(for: record, root: root) else { continue }
            candidates.append(Candidate(route: VaultRoute(kind: .local, locationId: location.id, address: file.path, canSendSection: true,
                                                          bytes: part, estimatedSeconds: estimate(.local, location.id, part)),
                                        verified: copy.verified != nil && record.sha256 != nil,
                                        mirror: location.role != .master, name: location.name))
        }

        let masterCopy = copies.first { byId[$0.at]?.role == .master && byId[$0.at]?.kind == .volume }
        let bases = locations.filter { $0.kind == .base }
        let baseOffers = baseHasCopy ?? (masterCopy != nil)
        if baseReachable, baseOffers {
            for base in bases {
                candidates.append(Candidate(route: VaultRoute(kind: .base, locationId: base.id, address: base.addresses?.first ?? "", canSendSection: true,
                                                              bytes: part, estimatedSeconds: estimate(.base, base.id, part)),
                                            verified: masterCopy?.verified != nil && record.sha256 != nil, mirror: false, name: base.name))
            }
        }

        let driveCopies = copies.filter { byId[$0.at]?.kind == .googleDrive }
        if driveAvailable {
            for copy in driveCopies {
                guard let location = byId[copy.at], let remote = location.root, !remote.isEmpty else { continue }
                let path = location.relativePath(for: record)
                guard VaultPath.isSafe(path) else { continue }
                let address = remote.hasSuffix("/") || remote.hasSuffix(":") ? remote + path : remote + "/" + path
                candidates.append(Candidate(route: VaultRoute(kind: .drive, locationId: location.id, address: address, canSendSection: false,
                                                              bytes: whole, estimatedSeconds: estimate(.drive, location.id, whole)),
                                            verified: copy.verified != nil && record.sha256 != nil, mirror: true, name: location.name))
            }
        }

        let order: [VaultRoute.Kind: Int] = [.local: 0, .base: 1, .drive: 2]
        func seconds(_ c: Candidate) -> Double {
            c.route.estimatedSeconds ?? Double(c.route.bytes) / (assumed[c.route.kind] ?? 1)
        }
        let sorted = candidates.sorted { a, b in
            let (sa, sb) = (seconds(a), seconds(b))
            if sa != sb { return sa < sb }
            if a.route.kind != b.route.kind { return order[a.route.kind]! < order[b.route.kind]! }
            if a.verified != b.verified { return a.verified }
            if a.mirror != b.mirror { return a.mirror }
            return (a.name, a.route.locationId) < (b.name, b.route.locationId)
        }.map(\.route)

        guard sorted.isEmpty else { return RouteChoice(clipId: record.id, routes: sorted) }
        return RouteChoice(clipId: record.id, routes: [],
                           unavailable: unavailable(record, copies: copies, byId: byId, attached: Set(mountedAt.keys), locations: locations,
                                                    baseReachable: baseReachable, hasBaseRoute: baseOffers && !bases.isEmpty,
                                                    driveAvailable: driveAvailable))
    }

    /// Bytes for a section: the clip's bytes × section ÷ duration (clamped to the clip). The whole file when no
    /// section is asked for or the duration isn't known.
    public static func sectionBytes(_ record: ClipRecord, _ section: ClosedRange<Double>?) -> Int64 {
        let whole = max(0, record.source.byteSize)
        guard let section, let duration = record.media?.durationSeconds, duration > 0, duration.isFinite else { return whole }
        let start = min(duration, max(0, section.lowerBound)), end = min(duration, max(start, section.upperBound))
        return min(whole, Int64((Double(whole) * (end - start) / duration).rounded(.up)))
    }

    /// Why there's no route, in plain words: "On LocalRAID, which isn't attached, and not on Google Drive yet."
    static func unavailable(_ record: ClipRecord, copies: [ClipLocation], byId: [String: VaultLocation], attached: Set<String>,
                            locations: [VaultLocation], baseReachable: Bool, hasBaseRoute: Bool, driveAvailable: Bool) -> String {
        var away: [String] = []
        for copy in copies {
            guard let location = byId[copy.at], location.kind == .volume, !attached.contains(location.id), !away.contains(location.name) else { continue }
            away.append(location.name)
        }
        let mismatched = (record.locations ?? []).compactMap { entry -> String? in
            guard entry.role == .original, record.isKnownMismatch(entry), let location = byId[entry.at], location.kind == .volume,
                  attached.contains(location.id) else { return nil }
            return location.name
        }
        let driveCopy = copies.first { byId[$0.at]?.kind == .googleDrive }.flatMap { byId[$0.at] }
        let driveName = driveCopy?.name ?? locations.first { $0.kind == .googleDrive }?.name

        var sentences: [String] = []
        if !away.isEmpty {
            var words = "On \(list(away)), which \(away.count == 1 ? "isn't" : "aren't") attached"
            if let driveCopy, !driveAvailable { words += ", and \(driveCopy.name) can't be reached" }
            else if driveCopy == nil, let driveName { words += ", and not on \(driveName) yet" }
            sentences.append(words + ".")
        } else if let driveCopy, !driveAvailable {
            sentences.append("Only on \(driveCopy.name), which can't be reached.")
        } else if copies.isEmpty, mismatched.isEmpty {
            sentences.append("FindGood doesn't know where this clip's file is yet.")
        }
        if !mismatched.isEmpty {
            sentences.append(mismatched.count == 1 ? "The copy on \(mismatched[0]) doesn't match the original."
                                                   : "The copies on \(list(mismatched)) don't match the original.")
        }
        if hasBaseRoute, !baseReachable { sentences.append("The home base can't be reached.") }
        return sentences.isEmpty ? "There's no way to get this clip's file right now." : sentences.joined(separator: " ")
    }

    /// "A", "A and B", "A, B and C".
    static func list(_ names: [String]) -> String {
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names.last!
    }
}
