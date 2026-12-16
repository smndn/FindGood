import CutGoodCore
import Foundation

// How the shot index reaches everything that already works on shots (docs/SHOT_LANGUAGE.md): search, the
// own-B-roll picker, hunt options and CutGood's Quick Find read a clip's described B-roll shots in place of
// the classifier's rough shot list, and an option's moment is snapped to the indexed shot it overlaps, so it
// starts and ends on real cuts and carries that shot's id and clean crop.

extension ShotIndex.Shot {
    /// The shot as the older shot list has it. Subjects carry the canonical names, liveries and the search
    /// phrases, so a word search finds the shot by any of them.
    func span(names: ShotNames) -> ClipRecord.ShotSpan {
        let about = about ?? ShotIndex.About(description: "")
        var subjects: [String] = []
        for s in about.subjects {
            subjects.append(s.name)
            if let variant = s.variant { subjects.append("\(s.name) (\(variant))") }
            subjects += names.searchWords(type: s.type, name: s.name).filter { $0 != s.name }.prefix(6)
        }
        subjects += about.search + [about.view, about.action].filter { $0 != "other" && $0 != "none" }
        var seen = Set<String>()
        return ClipRecord.ShotSpan(start: start, end: end, description: about.description,
                                   subjects: subjects.filter { seen.insert($0.lowercased()).inserted },
                                   size: about.size, motion: about.motion, role: about.role, quality: about.quality, hero: false)
    }
}

extension ShotIndex {
    /// The shared list, built once: search asks for spans clip after clip.
    static let names = ShotNames.standard()

    /// The described B-roll shots as a shot list; nil until the AI has described this clip.
    func spans(names: ShotNames = ShotIndex.names) -> [ClipRecord.ShotSpan]? {
        guard described != nil else { return nil }
        let shots = offerable.filter { $0.about != nil }
        return shots.isEmpty ? nil : shots.map { $0.span(names: names) }
    }
}

extension ClipRecord {
    /// `start…end` as a shot: the indexed shot it overlaps most, its id and, when the shot needs cropping clear of
    /// a bug or captions, the crop (`meta.shot`, `meta.crop`). The moment as given when the clip has no index or
    /// no offerable shot overlaps it.
    public func asShot(start: Double?, end: Double?, note: String?) -> (moment: GJMoment, meta: [String: JSONValue]) {
        guard let start, let index = shotIndex else { return (GJMoment(start: start, end: end, note: note), [:]) }
        let to = end ?? start + 4
        guard let shot = index.best(overlapping: start, max(to, start + 0.1)) ?? index.shot(at: start).flatMap({ $0.codeUnusable ? nil : $0 }) else {
            return (GJMoment(start: start, end: end, note: note), [:])
        }
        return (GJMoment(start: shot.start, end: shot.end, note: note ?? shot.about?.description), Self.shotMeta(shot, cleaned: index.cleaned != nil))
    }

    /// The keys CutGood reads for a shot (`GJResultMeta.shot`, `.crop`): its id, and its default crop when it needs
    /// one, as "x y w h" fractions of the frame from its top left.
    static func shotMeta(_ shot: ShotIndex.Shot, cleaned: Bool = false) -> [String: JSONValue] {
        var meta: [String: JSONValue] = ["shot": .string(shot.id)]
        if let crop = shot.framing.offered(cleaned: cleaned) {
            meta["crop"] = .string([crop.x, crop.y, crop.w, crop.h].map { String(format: "%.3f", $0) }.joined(separator: " "))
        }
        return meta
    }

    /// The file to offer, in its library: the copy with the logos painted out when there is one (`ShotCleaner`), else
    /// the clip itself. `root` is the library's folder, to check the copy is still there.
    public func offeredPath(in root: URL) -> String? {
        if let cleaned = shotIndex?.cleaned, FileManager.default.fileExists(atPath: root.appendingPathComponent(cleaned.relativePath).path) {
            return cleaned.relativePath
        }
        return library?.relativePath
    }
}

extension ClipRecord {
    /// One moment a checker or picker chose for a beat, before it is snapped to a shot.
    public struct Wanted: Sendable {
        public var start: Double?
        public var end: Double?
        public var note: String?
        public var fit: String
        public init(start: Double?, end: Double?, note: String?, fit: String) { self.start = start; self.end = end; self.note = note; self.fit = fit }
    }

    /// Several moments of this clip for one beat as shots (docs/SHOT_LANGUAGE.md), best first: each snapped to its
    /// indexed shot, the same shot never twice, at most `limit`. Good Junk keeps one result per beat and clip, so they
    /// travel as one result's moments, the first's shot and crop in `meta.shot` and `meta.crop` as before, and every
    /// moment's in `meta.shots` (`thumbs` adds each one's frame), which CutGood opens into one option per shot.
    public func asShots(_ wanted: [Wanted], limit: Int = 3, thumbs: [String?] = []) -> (moments: [GJMoment], meta: [String: JSONValue], shots: [String?]) {
        var moments: [GJMoment] = [], entries: [JSONValue] = [], ids: [String?] = [], first: [String: JSONValue] = [:]
        for want in wanted {
            guard moments.count < limit else { break }
            let snapped = asShot(start: want.start, end: want.end, note: want.note)
            let id = snapped.meta["shot"].flatMap { if case .string(let s) = $0 { s } else { nil } }
            // Without an index there is only the first moment: two stretches of an unindexed clip may be one shot.
            if !moments.isEmpty, id == nil || ids.contains(id) { continue }
            if moments.isEmpty { first = snapped.meta }
            var entry: [String: JSONValue] = ["fit": .string(want.fit)]
            if let id { entry["shot"] = .string(id) }
            if let crop = snapped.meta["crop"] { entry["crop"] = crop }
            if ids.count < thumbs.count, let thumb = thumbs[ids.count] { entry["thumb"] = .string(thumb) }
            moments.append(snapped.moment); ids.append(id); entries.append(.object(entry))
        }
        if moments.count > 1 { first["shots"] = .array(entries) }
        return (moments, first, ids)
    }
}
