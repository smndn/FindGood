import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import CutGoodCore

// The photo round (Simon, 2026-10-09: "some of these gave up? Can we default to a highish res image?"): a
// footage beat that ends its video rounds with nothing at all (no counted option of any kind, your own
// B-roll included, and not given up on as unfilmable) gets one still-image round before it is reported
// as gave_up. FindGood searches Wikimedia Commons by the beat's readings (literal, broader, context; never
// the idea) and its subject's name, the finder gets one request for those beats to pick from them and
// from press and official photo pages, and only the original file is fetched. A photo counts only when
// it is big enough (`StillSize`) and the found check (one look, as for a clip) saw no watermark, stock
// preview or page of text. With nothing usable the beat is given up on as before, and CutGood animates it.

/// How big a found still must be, and how its shape ranks for the video.
public enum StillSize {
    /// The fewest pixels on a still's long edge (Simon, 2026-10-09: 1000). CutGood's
    /// `overlay.hunt.stillMinPixels` changes it on this Mac.
    public static let defaultMinPixels = 1000
    public static let settingKey = "overlay.hunt.stillMinPixels"

    /// The long-edge minimum on this Mac: CutGood's setting, else `defaultMinPixels`. Never under 400.
    public static func minPixels(cutGood: UserDefaults? = UserDefaults(suiteName: "org.cutgood.mac")) -> Int {
        guard let set = cutGood?.object(forKey: settingKey) as? Int, set > 0 else { return defaultMinPixels }
        return max(400, set)
    }

    /// The part of a `width`×`height` picture left when it is cropped to the video's frame (16:9 for a
    /// landscape video or one of no shape, 9:16 for a portrait, square for a square).
    public static func cropped(width: Int, height: Int, picture: PictureShape?) -> (width: Int, height: Int) {
        let frame: Double = switch picture { case .portrait?: 9.0 / 16.0; case .square?: 1; default: 16.0 / 9.0 }
        let w = Double(width), h = Double(height)
        return w / h > frame ? (Int((h * frame).rounded()), height) : (width, Int((w / frame).rounded()))
    }

    /// A still worth using: at least `min` pixels on its long edge, and not tiny once cropped to the video's
    /// frame (the crop's long edge at least half of `min`). A portrait headshot passes; a thin strip doesn't.
    public static func usable(width: Int, height: Int, min: Int, picture: PictureShape?) -> Bool {
        guard width > 0, height > 0, Swift.max(width, height) >= min else { return false }
        let crop = cropped(width: width, height: height, picture: picture)
        return Swift.max(crop.width, crop.height) * 2 >= min
    }

    /// Where a still of this size ranks for the video, 0 first: the video's own shape, then square, then the
    /// other (a portrait photo after a landscape one for a landscape video). Unknown sizes rank last.
    public static func rank(width: Int?, height: Int?, picture: PictureShape?) -> Int {
        guard let shape = PictureShape(width: width, height: height) else { return 3 }
        let video = picture ?? .landscape
        if shape == video || video == .square { return 0 }
        return shape == .square ? 1 : 2
    }

    /// "2400×1600".
    public static func words(width: Int, height: Int) -> String { "\(width)×\(height)" }

    // MARK: Old subjects

    /// The fewest pixels for an old subject's photo when nothing else was found (Simon, 2026-10-09: 600). CutGood's
    /// `overlay.hunt.stillMinPixelsRare` changes it on this Mac.
    public static let defaultRareMinPixels = 600
    public static let rareSettingKey = "overlay.hunt.stillMinPixelsRare"

    /// The old-subject minimum on this Mac: CutGood's setting, else `defaultRareMinPixels`; never under 400 nor over `normal`.
    public static func rareMinPixels(normal: Int, cutGood: UserDefaults? = UserDefaults(suiteName: "org.cutgood.mac")) -> Int {
        let set = (cutGood?.object(forKey: rareSettingKey) as? Int).flatMap { $0 > 0 ? $0 : nil } ?? defaultRareMinPixels
        return min(normal, max(400, set))
    }

    /// Words that make a subject historical when no year is named.
    static let historical = ["historic", "history", "vintage", "wartime", "world war", "golden age", "pioneer", "propeller", "piston",
                             "biplane", "newsreel", "black and white", "black-and-white", "jet age", "founding", "founded"]

    /// How old the beat's subject is, as the latest year it names: in its words, what it shows, its must-match,
    /// its readings (subjects and searches) and the roles of the people in it ("chairman from 1953"). A decade
    /// ("1970s") counts as its last year. Nil when nothing names a year.
    public static func latestYear(_ beat: Beat, sheet: BeatSheet?) -> Int? {
        var texts = [beat.words, beat.see] + beat.match + (beat.subject.map { [$0.name] } ?? [])
        for reading in beat.readings ?? [] where reading.kind != .idea { texts += [reading.subject] + reading.queries }
        texts += beat.people.compactMap { sheet?.person($0)?.role }
        let pattern = try! NSRegularExpression(pattern: #"\b(1[89]\d\d|20[0-2]\d)(s|'s|’s)?\b"#)
        var latest: Int?
        for text in texts {
            let ns = text as NSString
            for match in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard let year = Int(ns.substring(with: match.range(at: 1))) else { continue }
                let last = match.range(at: 2).location != NSNotFound ? year + 9 : year
                latest = max(latest ?? last, last)
            }
        }
        return latest
    }

    /// The beat's subject is called historical in its words, what it shows or its readings, with no year named.
    public static func soundsHistorical(_ beat: Beat) -> Bool {
        let text = ([beat.words, beat.see] + (beat.readings ?? []).map(\.subject)).joined(separator: " ").lowercased()
        return historical.contains { text.contains($0) }
    }

    /// The fewest pixels a photo-round still needs for this beat (Simon, 2026-10-09): the older the subject, the
    /// more a low-resolution photo is acceptable when nothing else was found. The latest year the beat names
    /// (`latestYear`): before 1990, or no year but historical words, `rare` (600), or 300 when a tiny photo can be
    /// AI enhanced on this Mac (`enhancing`, `StillEnhance`); 1990 to 2004, halfway between `rare` and `normal`
    /// (800); 2005 on, or nothing to say it is old, `normal` (1000).
    public static func minPixels(for beat: Beat, sheet: BeatSheet?, normal: Int, rare: Int, enhancing: Bool = false) -> Int {
        if isOld(beat, sheet: sheet) { return enhancing ? min(rare, StillEnhance.rareMinPixels) : rare }
        if let year = latestYear(beat, sheet: sheet), year < 2005 { return (rare + normal) / 2 }
        return normal
    }

    /// An old subject, the rarest tier: the latest year the beat names is before 1990, or it names none but sounds
    /// historical. Only its photos may be under 500 pixels (AI enhanced, `StillEnhance`).
    public static func isOld(_ beat: Beat, sheet: BeatSheet?) -> Bool {
        guard let year = latestYear(beat, sheet: sheet) else { return soundsHistorical(beat) }
        return year < 1990
    }

    /// Why a beat got the lower minimum, for the log: "named 1971", "historical"; nil at the normal minimum.
    public static func oldBecause(_ beat: Beat, sheet: BeatSheet?) -> String? {
        if let year = latestYear(beat, sheet: sheet) { return year < 2005 ? "names \(year)" : nil }
        return soundsHistorical(beat) ? "historical" : nil
    }
}

/// Wikimedia Commons: free-licensed photographs with their licence and author, and the original file
/// at its own resolution. FindGood searches it by the beat's words (one light request a search, no key)
/// and always fetches the original, never a thumbnail.
public enum WikimediaCommons {
    public static let site = "wikimedia.org"
    public static let publisher = "Wikimedia Commons"
    static let api = "https://commons.wikimedia.org/w/api.php"
    /// Wikimedia asks for an agent that says who is asking.
    static let agent = "FindGood/1.0 (https://cutgood.org; footage research for CutGood)"

    /// One photograph on Commons.
    public struct Photo: Sendable, Equatable {
        /// The original file's address.
        public var url: String
        /// Its page on Commons (`File:…`).
        public var page: String
        public var title: String
        public var width: Int
        public var height: Int
        /// "CC BY-SA 4.0", "Public domain".
        public var licence: String?
        public var artist: String?
        public var query: String

        /// The credit line kept on the clip: "Photo: Jane Smith, CC BY-SA 4.0, Wikimedia Commons".
        public var credit: String {
            (["Photo: " + (artist ?? "unknown")] + [licence, WikimediaCommons.publisher].compactMap { $0 }).joined(separator: ", ")
        }

        /// As the finder reads it: `address | title | 2400×1600 | licence | author | search`.
        public var row: String {
            "- \(url) | \(title) | \(StillSize.words(width: width, height: height))" + (licence.map { " | \($0)" } ?? "")
                + (artist.map { " | \($0)" } ?? "") + " | searched: \(query)"
        }
    }

    /// Up to `count` photographs for a search, at least `minPixels` on the long edge, biggest first among
    /// equals in the search's order. One request.
    public static func search(_ query: String, count: Int = 8, minPixels: Int, fetcher: Fetcher) async throws -> [Photo] {
        let request = searchRequest(query, count: count * 2)
        let (data, status) = try await fetcher.request(site) { session in try await session.data(for: request) }
        guard status == 200 else { throw Fetcher.Failure.failed("Wikimedia Commons' search answered \(status).") }
        return Array(parse(data, query: query).filter { Swift.max($0.width, $0.height) >= minPixels }.prefix(count))
    }

    static func searchRequest(_ query: String, count: Int) -> URLRequest {
        var parts = URLComponents(string: api)!
        parts.queryItems = [
            .init(name: "action", value: "query"), .init(name: "format", value: "json"), .init(name: "generator", value: "search"),
            .init(name: "gsrnamespace", value: "6"), .init(name: "gsrsearch", value: "\(query) filetype:bitmap"),
            .init(name: "gsrlimit", value: "\(Swift.min(50, Swift.max(1, count)))"), .init(name: "prop", value: "imageinfo"),
            .init(name: "iiprop", value: "url|size|mime|extmetadata"), .init(name: "iiextmetadatafilter", value: "LicenseShortName|Artist"),
        ]
        var request = URLRequest(url: parts.url!, timeoutInterval: 45)
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        return request
    }

    /// The API's answer as photos, in the search's order (`index`); pictures only (JPEG, PNG, TIFF, WebP).
    static func parse(_ data: Data, query: String) -> [Photo] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pages = (object["query"] as? [String: Any])?["pages"] as? [String: Any] else { return [] }
        let photos: [(Int, Photo)] = pages.values.compactMap { entry in
            guard let page = entry as? [String: Any], let info = (page["imageinfo"] as? [[String: Any]])?.first,
                  let url = info["url"] as? String, let width = (info["width"] as? NSNumber)?.intValue, let height = (info["height"] as? NSNumber)?.intValue,
                  let mime = info["mime"] as? String, ["image/jpeg", "image/png", "image/tiff", "image/webp"].contains(mime) else { return nil }
            let meta = info["extmetadata"] as? [String: Any]
            func field(_ key: String) -> String? {
                ((meta?[key] as? [String: Any])?["value"] as? String).map(plain)?.nilIfEmpty
            }
            let title = ((page["title"] as? String) ?? url).replacingOccurrences(of: "File:", with: "")
            let photo = Photo(url: url, page: (info["descriptionurl"] as? String) ?? url, title: title, width: width, height: height,
                              licence: field("LicenseShortName"), artist: field("Artist").map { String($0.prefix(80)) }, query: query)
            return ((page["index"] as? NSNumber)?.intValue ?? .max, photo)
        }
        return photos.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// Text without its HTML (Commons' artist field is often a link).
    static func plain(_ html: String) -> String {
        html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The original file behind a Commons thumbnail's address (`…/thumb/a/ab/X.jpg/800px-X.jpg` →
    /// `…/a/ab/X.jpg`); nil for anything else.
    public static func original(ofThumb address: String) -> String? {
        guard var parts = URLComponents(string: address), parts.host?.lowercased() == "upload.wikimedia.org",
              parts.path.contains("/thumb/") else { return nil }
        var path = parts.path.components(separatedBy: "/")
        guard let at = path.firstIndex(of: "thumb"), path.count >= at + 4 else { return nil }
        path.remove(at: at)
        path.removeLast()
        parts.path = path.joined(separator: "/")
        parts.query = nil
        return parts.string
    }

    /// A Commons file page's name (`File:Qantas A380.jpg`), from `commons.wikimedia.org/wiki/File:…`; nil otherwise.
    public static func fileName(ofPage address: String) -> String? {
        guard let parts = URLComponents(string: address), let host = parts.host?.lowercased(), host.hasSuffix("wikimedia.org") || host.hasSuffix("wikipedia.org") else { return nil }
        let name = parts.path.components(separatedBy: "/").last.flatMap { $0.removingPercentEncoding } ?? ""
        return name.hasPrefix("File:") ? name : nil
    }

    /// The original file for a Commons address: a thumbnail's original at once, a file page's by one
    /// request; the address itself for anything else.
    public static func original(_ address: String, fetcher: Fetcher) async -> String {
        if let original = original(ofThumb: address) { return original }
        guard let name = fileName(ofPage: address) else { return address }
        var parts = URLComponents(string: api)!
        parts.queryItems = [.init(name: "action", value: "query"), .init(name: "format", value: "json"), .init(name: "titles", value: name),
                            .init(name: "prop", value: "imageinfo"), .init(name: "iiprop", value: "url|size|mime|extmetadata"),
                            .init(name: "iiextmetadatafilter", value: "LicenseShortName|Artist")]
        var request = URLRequest(url: parts.url!, timeoutInterval: 45)
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        guard let answer = try? await fetcher.request(site, { session in try await session.data(for: request) }), answer.1 == 200,
              let photo = parse(answer.0, query: name).first else { return address }
        return photo.url
    }
}

/// A photo found on the open web, as the photo round's last ask (Simon, 2026-10-09: "use plain google images too as
/// a backup"). Google Images has no free API and scraping it is against its terms, so it is never searched here:
/// the finder (Codex with its own web search) is asked, in the same request, to look across the web when Commons
/// and the press pages had nothing, and to give each photo's file at its largest and the page it is on. Such a
/// photo is often copyrighted, so its page and site go with it to CutGood (`meta.source_page`, `source_site`).
public enum WebPhoto {
    /// The full-size file behind a site's resized copy, when its address says how: WordPress's `-300x200`
    /// before the extension, or a resizing query (`?w=300`, `?resize=300,200`). Nil for anything else.
    public static func fullSize(_ address: String) -> String? {
        guard var parts = URLComponents(string: address), let host = parts.host?.lowercased(), !host.hasSuffix("wikimedia.org") else { return nil }
        var changed = false
        let path = parts.path.replacingOccurrences(of: #"-\d{2,4}x\d{2,4}(\.(?:jpe?g|png|webp))$"#, with: "$1", options: [.regularExpression, .caseInsensitive])
        if path != parts.path { parts.path = path; changed = true }
        let resizing: Set<String> = ["w", "h", "width", "height", "resize", "fit", "size"]
        if let items = parts.queryItems, items.contains(where: { resizing.contains($0.name.lowercased()) }) {
            let kept = items.filter { !resizing.contains($0.name.lowercased()) }
            parts.queryItems = kept.isEmpty ? nil : kept
            changed = true
        }
        return changed ? parts.string : nil
    }

    /// The site a photo came from, as CutGood shows it ("from airliners.net"): its page's, else its file's. Nil
    /// for Wikimedia Commons, which has its own credit.
    public static func site(page: String?, file: String) -> String? {
        let site = HostGate.site(page ?? file).replacingOccurrences(of: "www.", with: "")
        return site.hasSuffix("wikimedia.org") || site.hasSuffix("wikipedia.org") || !site.contains(".") ? nil : site
    }
}

/// The photo round's own pieces, apart from the run that drives them (`FindRun.photoRound`).
public enum PhotoRound {
    /// Commons searches a beat, at most: its readings and its subject's name, in that order.
    public static let searchesPerBeat = 3
    /// Photos proposed a beat, at most: the beat's share of downloads in this round.
    public static let perBeat = 2
    /// Commons results shown to the finder a beat, at most.
    public static let listedPerBeat = 8

    /// The beats a photo round goes after: every footage beat (not one that wants a still, a map or the like)
    /// with fewer than `perBeat` stills, that the finder didn't give up on as unfilmable. A beat with footage gets a
    /// backup photo or two (Simon, 2026-10-15: "can we just always have a picture for every beat… it might not be good,
    /// but just as a backup, if I'm in a rush"); for a beat with nothing, the photo is the picture (2026-10-09). Only
    /// for a hunt from CutGood (a `quota`).
    public static func beats(_ project: FindProject, only: Set<String>?) -> [Beat] {
        guard project.quota != nil else { return [] }
        return (project.sheet?.beats ?? []).filter { beat in
            guard !beat.skip, only?.contains(beat.id) ?? true, beat.want == .video || beat.want == .either,
                  !project.isUnfilmable(beat), !(project.quota?.photosTried.contains(beat.id) ?? false) else { return false }
            // A quick beat (`HuntEffort`) with footage needs no backup photo; with nothing, it gets its photo round.
            if HuntEffort.effort(beat) == .quick, !hasNoFootage(beat, in: project) { return false }
            return project.doneCount(beat).stills < perBeat
        }
    }

    /// A beat with no footage at all: no counted video of any kind, your own included. Its photo may be the only picture,
    /// so a tiny one may be AI enhanced; a backup for a beat with footage never is.
    public static func hasNoFootage(_ beat: Beat, in project: FindProject) -> Bool {
        project.doneCount(beat).counted == 0
    }

    /// What to search for a beat's photo, in order: its readings' subjects (literal, broader, context; never
    /// the idea), then its subject's name and the words it is anchored on; without readings, its search
    /// ideas after those. Each once, at most `searchesPerBeat`.
    public static func queries(_ beat: Beat) -> [String] {
        let order: [Beat.Reading.Kind] = [.literal, .broader, .context]
        var all = HuntReadings.footage(beat).sorted { (order.firstIndex(of: $0.kind) ?? 3) < (order.firstIndex(of: $1.kind) ?? 3) }.map(\.subject)
        all += [beat.subject?.name, beat.anchor].compactMap { $0 }
        if HuntReadings.footage(beat).isEmpty { all += beat.queries }
        var seen = Set<String>(), out: [String] = []
        for query in all {
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty, seen.insert(text.lowercased()).inserted { out.append(text) }
        }
        return Array(out.prefix(searchesPerBeat))
    }

    /// The finder's photo question for a few beats: stills only, from Commons' results (listed with their
    /// sizes) and press or official photo pages, original files at `minPixels` or more.
    static func prompt(beats: [Beat], sheet: BeatSheet, project: FindProject, photos: [String: [WikimediaCommons.Photo]], minPixels: [String: Int]) -> String {
        let beatText = beats.map { beat in
            var lines = ["\(beat.id): narration \"\(beat.words)\"", "  show: \(beat.see)"]
            if let subject = SubjectLine.text(beat, sheet: sheet) { lines.append("  \(subject)") }
            if !beat.match.isEmpty { lines.append("  must match: \(beat.match.joined(separator: "; "))") }
            if let readings = HuntReadings.lines(beat, indent: "  ") { lines.append("  readings, narrowest first (label each proposal with the one it shows):\n" + readings) }
            if !beat.people.isEmpty { lines.append("  people: \(beat.people.compactMap { sheet.person($0)?.name }.joined(separator: ", "))") }
            if let context = ContextLine.text(beat) { lines.append("  \(context)") }
            let least = minPixels[beat.id] ?? StillSize.defaultMinPixels
            lines.append("  photo size: at least \(least) pixels on the long edge" + (least < StillSize.defaultMinPixels ? " (an old subject: an older, smaller photo is fine)" : "")
                         + (least < StillEnhance.below ? "; one under \(StillEnhance.below) is redrawn bigger by AI, so a real photo of \(StillEnhance.below) or more is better" : ""))
            let videos = project.doneCount(beat).counted
            lines.append(videos == 0 ? "  footage found: none, so the photo is the picture"
                                     : "  footage found: \(videos) option\(videos == 1 ? "" : "s"), so the photo is a backup the editor can fall back on")
            let found = photos[beat.id] ?? []
            lines.append("  Wikimedia Commons found (address | title | size | licence | author | search):\n"
                         + (found.isEmpty ? "  none" : found.map { "  " + $0.row }.joined(separator: "\n")))
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
        let picture = project.picture == .portrait ? "a vertical (9:16) video" : project.picture == .square ? "a square video" : "a landscape (16:9) video"
        let rules = PromptBook.text(PromptParts.photoRoundRules, ["perBeat": "\(perBeat)", "picture": picture])
        return """
        \(rules)

        \(ContextLine.header(sheet, beats: beats))The beats:
        \(beatText)

        For each proposal: url; media still; beats (the ids it serves); level show;\(beats.contains { !HuntReadings.footage($0).isEmpty } ? " reading (literal, broader or context);" : "") \
        title; publisher (who made it: "Wikimedia Commons", "Qantas", the photographer); source_kind (official, news, agency, \
        archive, museum, government, web for an open-web photo); tier (1 or 2); page (the page it is on, when url is the file); \
        why (one line: what it shows and its size). unfilmable: leave empty. searched: the searches you ran.
        """
    }

    /// The finder's reply for the photo round: the hunt's, with each photo's `page`.
    static let schema = Hunter.schema.replacingOccurrences(of: #""why":{"type":"string"}}"#, with: #""why":{"type":"string"},"page":{"type":"string"}}"#)

    /// The photo request for a few beats: the finder's reply, every proposal made a still, at most `perBeat` a beat.
    static func task(beats: [Beat], sheet: BeatSheet, project: FindProject, photos: [String: [WikimediaCommons.Photo]], minPixels: [String: Int]) -> CodexTask<Hunter.Reply> {
        let ids = Set(beats.map(\.id))
        return CodexTask(prompt: prompt(beats: beats, sheet: sheet, project: project, photos: photos, minPixels: minPixels), schema: schema) { text in
            var reply = try Hunter.parse(text, beats: ids, unfilmable: false)
            reply.proposals = stills(reply.proposals)
            return reply
        }.job(.photoRound)
    }

    /// Proposals as stills, at most `perBeat` a beat in the order given.
    static func stills(_ proposals: [Hunter.Proposal]) -> [Hunter.Proposal] {
        var count: [String: Int] = [:]
        return proposals.compactMap { proposal in
            var proposal = proposal
            proposal.media = .still
            proposal.beats = proposal.beats.filter { count[$0, default: 0] < perBeat }
            guard !proposal.beats.isEmpty else { return nil }
            for beat in proposal.beats { count[beat, default: 0] += 1 }
            return proposal
        }
    }

    /// When the finder can't be asked: Commons' biggest landscape-friendly results, `perBeat` a beat, as proposals.
    static func fromCommons(_ photos: [String: [WikimediaCommons.Photo]], picture: PictureShape?) -> [Hunter.Proposal] {
        photos.keys.sorted().flatMap { beat in
            (photos[beat] ?? []).enumerated()
                .sorted { (StillSize.rank(width: $0.element.width, height: $0.element.height, picture: picture), $0.offset)
                    < (StillSize.rank(width: $1.element.width, height: $1.element.height, picture: picture), $1.offset) }
                .prefix(perBeat).map { photo in
                    Hunter.Proposal(url: photo.element.url, media: .still, beats: [beat], title: photo.element.title, publisher: WikimediaCommons.publisher,
                                    sourceKind: "archive", why: "Wikimedia Commons, \(StillSize.words(width: photo.element.width, height: photo.element.height))")
                }
        }
    }

    /// How many of `beats` came out of the photo round with a photo.
    public static func found(_ beats: [Beat], in project: FindProject) -> Int {
        beats.filter { beat in project.options(for: beat.id).contains { $0.candidate.media == .still && $0.candidate.photoRound == true } }.count
    }

    /// What the run log says of a beat after its photo round: "B012: found a photo (2400×1600, Wikimedia
    /// Commons)." or "B012: no photo either; given up."
    public static func outcome(_ beat: Beat, in project: FindProject, library: Library) -> String {
        let photo = project.options(for: beat.id).first { $0.candidate.media == .still && $0.candidate.sourceTier.counts && $0.candidate.photoRound == true }
        guard let photo else { return "\(beat.id): no photo either; given up." }
        let record = photo.candidate.recordId.flatMap { try? library.record($0) }
        let size = record?.media.map { StillSize.words(width: $0.width, height: $0.height) }
        let source = record?.origin?.publisher ?? photo.candidate.publisher ?? HostGate.site(photo.candidate.url)
        return "\(beat.id): found a photo (" + [size, source, photo.candidate.upscaled].compactMap { $0 }.joined(separator: ", ") + ")."
    }
}

/// A faithful upscale of a small photo-round still (Simon, 2026-10-09: "can we run low res but rare finds through
/// … to enhance and upscale the image"), behind CutGood's `overlay.hunt.upscaleRare` (off unless set), and only
/// where Real-ESRGAN (`realesrgan-ncnn-vulkan`) is installed on this Mac: resampling alone adds nothing, so there is
/// no Lanczos-only upscale any more. To `target` pixels on the long edge, for a photo of 500 pixels or more (one
/// under that is AI enhanced instead, `StillEnhance`). The original is kept beside it (a hidden
/// `.name.original.ext`), and the option says "Upscaled 2.5× from 640×480" wherever it is shown.
public enum StillUpscale {
    public static let settingKey = "overlay.hunt.upscaleRare"
    /// The long edge an upscaled still is made to.
    public static let target = 1920

    public static func enabled(cutGood: UserDefaults? = UserDefaults(suiteName: "org.cutgood.mac")) -> Bool {
        cutGood?.object(forKey: settingKey) as? Bool ?? false
    }

    /// What was done, for the option and the log.
    public struct Done: Sendable, Equatable {
        public var file: URL
        public var original: URL
        public var from: (width: Int, height: Int)
        public var factor: Double
        public var engine: String

        public static func == (a: Done, b: Done) -> Bool {
            a.file == b.file && a.original == b.original && a.from == b.from && a.factor == b.factor && a.engine == b.engine
        }

        /// "Upscaled 2.5× from 640×480".
        public var label: String { StillUpscale.label(factor: factor, width: from.width, height: from.height) }
    }

    /// "Upscaled 2.5× from 640×480" (one decimal, none for a whole number).
    public static func label(factor: Double, width: Int, height: Int) -> String {
        let rounded = (factor * 10).rounded() / 10
        let text = rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)
        return "Upscaled \(text)× from \(StillSize.words(width: width, height: height))"
    }

    /// How much a `width`×`height` still is scaled to reach `target` on its long edge; nil when it is there already.
    public static func factor(width: Int, height: Int, target: Int = target) -> Double? {
        let long = max(width, height)
        guard long > 0, long < target else { return nil }
        return Double(target) / Double(long)
    }

    /// Real-ESRGAN's command-line upscaler, when this Mac has it.
    public static func realESRGAN() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/Library/Application Support/FindGood/Tools/realesrgan"]
            .map { URL(fileURLWithPath: $0).appendingPathComponent("realesrgan-ncnn-vulkan") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// The still at `file` made `target` pixels on its long edge, in place; the original moved beside it. Nil when it
    /// needs no upscale, couldn't be read, or this Mac has no Real-ESRGAN (`tool`).
    /// Only a still under `below` pixels on its long edge is upscaled (the photo round's normal minimum).
    public static func upscale(_ file: URL, below: Int = .max, tool: URL? = realESRGAN()) async throws -> Done? {
        guard let tool, let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var width = properties[kCGImagePropertyPixelWidth] as? Int, var height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        if let orientation = properties[kCGImagePropertyOrientation] as? Int, orientation >= 5 { swap(&width, &height) }
        guard max(width, height) < below, let factor = factor(width: width, height: height) else { return nil }
        let ext = file.pathExtension.isEmpty ? "jpg" : file.pathExtension
        let original = file.deletingLastPathComponent().appendingPathComponent("." + file.deletingPathExtension().lastPathComponent + ".original." + ext)
        try? FileManager.default.removeItem(at: original)
        try FileManager.default.moveItem(at: file, to: original)
        do {
            // Real-ESRGAN (4×), then resampled down to the target.
            let big = file.deletingLastPathComponent().appendingPathComponent("." + file.deletingPathExtension().lastPathComponent + ".esrgan.png")
            defer { try? FileManager.default.removeItem(at: big) }
            let result = try await Downloads.run(tool, ["-i", original.path, "-o", big.path, "-s", "4", "-f", "png"], timeout: 600)
            guard result.status == 0, FileManager.default.fileExists(atPath: big.path) else {
                throw FindGoodError.invalid("Real-ESRGAN couldn't upscale the picture.")
            }
            try resample(big, to: file.deletingPathExtension().appendingPathExtension("jpg"), scale: factor / 4)
            let made = file.deletingPathExtension().appendingPathExtension("jpg")
            return Done(file: made, original: original, from: (width, height), factor: factor, engine: "Real-ESRGAN")
        } catch {
            // Never lose the picture: the original goes back where it was.
            try? FileManager.default.moveItem(at: original, to: file)
            throw error
        }
    }

    /// Lanczos resampling by `scale` (Real-ESRGAN's 4× down to the target), written as a high-quality JPEG.
    static func resample(_ input: URL, to output: URL, scale: Double) throws {
        guard let image = CIImage(contentsOf: input, options: [.applyOrientationProperty: true]) else {
            throw FindGoodError.invalid("\(input.lastPathComponent) isn't a picture FindGood can read.")
        }
        let filter = CIFilter(name: "CILanczosScaleTransform")!
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(scale, forKey: kCIInputScaleKey)
        filter.setValue(1.0, forKey: kCIInputAspectRatioKey)
        guard let scaled = filter.outputImage else { throw FindGoodError.invalid("The picture couldn't be upscaled.") }
        let context = CIContext()
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        try context.writeJPEGRepresentation(of: scaled.cropped(to: scaled.extent.integral), to: output, colorSpace: space,
                                            options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.92])
    }
}

/// AI enhance for a tiny photo of an old subject (Simon, 2026-10-09: run it automatically for photos under 500 px
/// on their long edge). Codex, signed in on this Mac, redraws the photo about 1920 px on its long edge with its
/// image tool (a 600×277 Commons photo became 1850×850 in 57 s, about 19,000 tokens). It is much sharper and keeps
/// the composition, but it invents: clouds replaced, the sky bluer, a tail flag changed, lettering approximate.
/// So a photo under 500 px is used only for an old subject (`StillSize.isOld`) and only once enhanced; the prompt
/// asks it to keep everything and invent nothing; the original is kept beside it (a hidden `.name.original.ext`);
/// and the option says "AI enhanced from 420×300" wherever it is shown (the options list, the judge, which is told
/// to prefer a real photo of usable size, the run log, the hunt table and its marker in Final Cut). One at a time,
/// 3 minutes at most each; a failure (signed out, a usage limit, out of time) leaves that photo out with a line in
/// the log, and the hunt goes on. On unless CutGood's `overlay.hunt.enhanceRare` is set off. What is kept is always the
/// image tool's own picture, never a copy Codex resized with another tool (`generatedPicture`).
public struct StillEnhance: Sendable {
    /// Under this many pixels on its long edge, a photo is AI enhanced or not used.
    public static let below = 500
    /// The old-subject floor while enhancing is on (`StillSize.minPixels(for:)`): a smaller photo isn't worth redrawing.
    public static let rareMinPixels = 300
    /// The long edge asked for.
    public static let target = 1920
    /// The most one enhance may take.
    public static let timeout: TimeInterval = 180
    public static let settingKey = "overlay.hunt.enhanceRare"

    public static func enabled(cutGood: UserDefaults? = UserDefaults(suiteName: "org.cutgood.mac")) -> Bool {
        cutGood?.object(forKey: settingKey) as? Bool ?? true
    }

    /// Makes the enhanced picture from `input` at `output` (a PNG), as `prompt` asks; throws when it couldn't.
    public typealias Make = @Sendable (_ input: URL, _ output: URL, _ prompt: String) async throws -> Void
    /// What does it, for the log: "Codex".
    public var engine: String
    public var make: Make

    public init(engine: String, make: @escaping Make) { self.engine = engine; self.make = make }

    /// What was done, for the option and the log.
    public struct Done: Sendable, Equatable {
        public var file: URL
        public var original: URL
        /// Its size as found, and now.
        public var width: Int
        public var height: Int
        public var madeWidth: Int
        public var madeHeight: Int
        public var seconds: Double
        /// "AI enhanced from 420×300".
        public var label: String { StillEnhance.label(width: width, height: height) }
    }

    public enum Outcome: Sendable, Equatable {
        /// 500 pixels or more (or not a picture it could read): left as it is.
        case asItIs
        case enhanced(Done)
        /// Not used, and why; the file is gone.
        case dropped(String)
    }

    /// "AI enhanced from 420×300".
    public static func label(width: Int, height: Int) -> String { "AI enhanced from \(StillSize.words(width: width, height: height))" }

    /// A faithful redraw: keep everything that is there, invent nothing, only sharpen and clean up.
    static func prompt(output: URL, width: Int, height: Int) -> String {
        let size = width >= height ? "\(target) pixels wide" : "\(target) pixels tall"
        let instructions = PromptBook.text(PromptParts.enhanceInstructions, ["found": "\(width)×\(height)", "size": size])
        return """
        \(instructions)
        Make it with your image generation tool, once, and save that tool's picture unchanged as a PNG at exactly this \
        path: \(output.path)
        Never resize, resample or filter the photo with any other tool (sips, ffmpeg, Python, ImageMagick): a resized \
        copy is no use. Do nothing else, and reply only "done".
        """
    }

    /// One at a time on this Mac, across every hunt.
    static let turn = Limiter(1)

    /// A photo-round still at `file`, AI enhanced when it is under `below` pixels: kept as it is at 500 or more;
    /// dropped (the file deleted) when it isn't for an `old` subject or there is no `enhancer`; else redrawn, the
    /// enhanced JPEG in its place and the original kept beside it, or dropped when the enhance fails.
    public static func run(_ file: URL, old: Bool, backup: Bool = false, with enhancer: StillEnhance?) async -> Outcome {
        guard let (width, height) = size(file), max(width, height) < below else { return .asItIs }
        let words = StillSize.words(width: width, height: height)
        func drop(_ why: String) -> Outcome { try? FileManager.default.removeItem(at: file); return .dropped(why) }
        // A backup for a beat with footage is never worth a redraw.
        guard !backup else { return drop("Too small for a backup photo: \(words).") }
        guard old else { return drop("Too small: \(words); a photo under \(below) pixels is used only for an old subject, AI enhanced.") }
        guard let enhancer else { return drop("Too small: \(words), and it can't be AI enhanced on this Mac (Codex isn't set up).") }
        let folder = file.deletingLastPathComponent()
        let ext = file.pathExtension.isEmpty ? "jpg" : file.pathExtension
        let original = folder.appendingPathComponent("." + file.deletingPathExtension().lastPathComponent + ".original." + ext)
        let made = file.deletingPathExtension().appendingPathExtension("jpg")
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-enhance-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        do {
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let input = scratch.appendingPathComponent("photo." + ext), output = scratch.appendingPathComponent("enhanced.png")
            try FileManager.default.copyItem(at: file, to: input)
            let started = Date()
            try await turn.with { try await enhancer.make(input, output, prompt(output: output, width: width, height: height)) }
            let seconds = Date().timeIntervalSince(started)
            guard let (madeWidth, madeHeight) = size(output), max(madeWidth, madeHeight) > max(width, height) else {
                throw FindGoodError.invalid("\(enhancer.engine) made no bigger picture")
            }
            try? FileManager.default.removeItem(at: original)
            try FileManager.default.moveItem(at: file, to: original)
            do {
                try jpeg(output, to: made)
            } catch {
                // Never lose the picture half-way: the original goes back where it was (and then out, with the rest).
                try? FileManager.default.moveItem(at: original, to: file)
                throw error
            }
            return .enhanced(Done(file: made, original: original, width: width, height: height, madeWidth: madeWidth, madeHeight: madeHeight, seconds: seconds))
        } catch {
            try? FileManager.default.removeItem(at: original)
            return drop("Couldn't AI enhance \(words) (\(why(error))), so it's left out.")
        }
    }

    /// An error in a few plain words: "Codex is signed out", "Codex hit its usage limit", "timed out after 180 s".
    static func why(_ error: Error) -> String {
        switch error {
        case CodexVisionError.rateLimited: "Codex hit its usage limit"
        case CodexVisionError.notInstalled: "Codex isn't set up"
        case CodexVisionError.failed(let detail): detail
        case FindGoodError.invalid(let detail): detail
        default: error.localizedDescription
        }
    }

    /// A picture's size as shown (after its rotation); nil when it isn't one.
    static func size(_ file: URL) -> (Int, Int)? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var width = properties[kCGImagePropertyPixelWidth] as? Int, var height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        if let orientation = properties[kCGImagePropertyOrientation] as? Int, orientation >= 5 { swap(&width, &height) }
        return (width, height)
    }

    /// The picture at `input` as a high-quality JPEG at `output`, at its own size.
    static func jpeg(_ input: URL, to output: URL) throws {
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw FindGoodError.invalid("the enhanced picture couldn't be read")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw FindGoodError.invalid("the enhanced picture couldn't be written") }
    }

    // MARK: Codex

    /// Codex as this Mac has it signed in, with the finder's model when the finder is on Codex (else its backup's,
    /// else the finder's usual Codex model): nil when Codex isn't installed.
    public static func codex(finder: AIChoice, backup: AIChoice?) async -> StillEnhance? {
        guard let installation = await CodexVision.detect(.codex), installation.isReady else { return nil }
        let choice = [finder, backup].compactMap { $0 }.first { $0.cli == .codex } ?? FindGoodModels.Job.finder.defaultChoice
        return codex(installation, choice: choice)
    }

    static func codex(_ installation: CodexInstallation, choice: AIChoice, timeout: TimeInterval = timeout) -> StillEnhance {
        StillEnhance(engine: "Codex") { input, output, prompt in
            let started = Date()
            do {
                try await enhanceOnce(installation, choice: choice, timeout: timeout, input: input, output: output, prompt: prompt, started: started)
                AICallLog.record(job: AIJob.enhance.rawValue, started: started, engine: "Codex on this Mac, making an image", model: choice.options.model,
                                 effort: choice.effort?.rawValue, prompt: prompt, images: [input.lastPathComponent], reply: "Made \(output.lastPathComponent)", error: nil)
            } catch {
                AICallLog.record(job: AIJob.enhance.rawValue, started: started, engine: "Codex on this Mac, making an image", model: choice.options.model,
                                 effort: choice.effort?.rawValue, prompt: prompt, images: [input.lastPathComponent], reply: nil, error: error)
                throw error
            }
        }
    }

    private static func enhanceOnce(_ installation: CodexInstallation, choice: AIChoice, timeout: TimeInterval, input: URL, output: URL,
                                    prompt: String, started: Date) async throws {
        let folder = output.deletingLastPathComponent()
        let stdin = folder.appendingPathComponent("prompt.txt")
        try Data(prompt.utf8).write(to: stdin)
        let ran = try await AIClient.run(installation.executable, arguments: arguments(input: input, folder: folder, choice: choice),
                                         environment: installation.environment, input: stdin, directory: folder, timeout: timeout)
        if ran.timedOut { throw CodexVisionError.failed(AIClient.timedOut(timeout)) }
        let detail = AIClient.tail(ran.stderr.isEmpty ? ran.stdout : ran.stderr)
        guard ran.status == 0 else {
            let lowered = detail.lowercased()
            if CodexVision.looksRateLimited(detail) { throw CodexVisionError.rateLimited(detail) }
            if ["not logged in", "log in", "login", "sign in", "unauthorized", "401"].contains(where: lowered.contains) {
                throw CodexVisionError.failed("Codex is signed out")
            }
            throw CodexVisionError.failed("codex exited \(ran.status): \(detail)")
        }
        // The image tool's own picture (Codex keeps it in its generated_images, by session), never what Codex left at
        // `output`: seen live, it threw the tool's picture away and resized the photo with ffmpeg instead, which is no use.
        let home = installation.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        guard let made = generatedPicture(in: home.appendingPathComponent("generated_images", isDirectory: true),
                                          session: session(ran.stdout + "\n" + ran.stderr), since: started) else {
            throw CodexVisionError.failed("Codex made no picture with its image tool")
        }
        try? FileManager.default.removeItem(at: output)
        try FileManager.default.copyItem(at: made, to: output)
    }

    /// The session id `codex exec` prints at the start ("session id: 01a11ccf-…"); nil when it didn't.
    static func session(_ log: String) -> String? {
        guard let range = log.range(of: #"session id:\s*[0-9a-fA-F-]{36}"#, options: .regularExpression) else { return nil }
        return String(log[range].suffix(36))
    }

    /// The newest picture Codex's image tool made since `since`: in the session's own folder of `generated`, or, when
    /// the session isn't known, in any of them.
    static func generatedPicture(in generated: URL, session: String?, since: Date) -> URL? {
        let folders = session.map { [generated.appendingPathComponent($0, isDirectory: true)] }
            ?? ((try? FileManager.default.contentsOfDirectory(at: generated, includingPropertiesForKeys: nil)) ?? [])
        func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return folders.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] }
            .filter { ["png", "jpg", "jpeg", "webp"].contains($0.pathExtension.lowercased()) && date($0) >= since.addingTimeInterval(-1) }
            .max { date($0) < date($1) }
    }

    /// `codex exec` for one enhance: the scratch folder as its workspace (it may write only there), the image tool
    /// on, the photo attached, the prompt from stdin.
    static func arguments(input: URL, folder: URL, choice: AIChoice) -> [String] {
        var arguments = ["exec", "--skip-git-repo-check", "--enable", "image_generation", "-C", folder.path, "-s", "workspace-write"]
        if let model = choice.options.model, CodexOptions.isValidModel(model) { arguments += ["-m", model] }
        if let effort = choice.effort { arguments += ["-c", "model_reasoning_effort=\(effort.rawValue)"] }
        return arguments + ["-i", input.path, "-"]
    }
}
