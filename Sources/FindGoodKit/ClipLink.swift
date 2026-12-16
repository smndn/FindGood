import Foundation

/// A link that opens one clip in FindGood, as CutGood's Overlay panel sends it (Open in FindGood):
///
///     org.cutgood.findgood://clip?library=overlay&id=<clip id>&path=<relative path>&t=<seconds>&url=<page>
///
/// `library` is `overlay` or `broll`; the clip is found by `id` (the record's id, which is the
/// `clip_id` FindGood sent with the option), else by `path` (from the library folder, or the source
/// drive); `t` is where to start playing; `url` is the page it came from, offered when FindGood
/// doesn't have the clip. Any other link to the app (Clerk's sign-in) is not a clip link.
public struct ClipLink: Equatable, Sendable {
    public static let scheme = "org.cutgood.findgood"

    public var library: LibraryInfo.Kind?
    public var id: String?
    public var path: String?
    public var seconds: Double?
    public var source: URL?

    public init(library: LibraryInfo.Kind? = nil, id: String? = nil, path: String? = nil, seconds: Double? = nil, source: URL? = nil) {
        self.library = library; self.id = id; self.path = path; self.seconds = seconds; self.source = source
    }

    /// The clip link in a URL, or nil when the URL is something else (Clerk's sign-in returns).
    public static func parse(_ url: URL) -> ClipLink? {
        guard url.scheme?.lowercased() == scheme, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        // `scheme://clip?…`, and `scheme:clip?…` / `scheme:///clip?…` as typed by hand.
        let place = (parts.host ?? "").isEmpty ? parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) : parts.host ?? ""
        guard place.lowercased() == "clip" else { return nil }
        func value(_ name: String) -> String? {
            parts.queryItems?.first { $0.name == name }?.value.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        }
        let source = value("url").flatMap(URL.init(string:)).flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
        // A clip is footage: a link naming the Music library names none.
        return ClipLink(library: value("library").flatMap { LibraryInfo.Kind(rawValue: $0.lowercased()) }.flatMap { $0.isFootage ? $0 : nil }, id: value("id"),
                        path: value("path").map { $0.hasPrefix("/") ? String($0.dropFirst()) : $0 },
                        seconds: value("t").flatMap(Double.init).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }, source: source)
    }

    /// The footage libraries to look in, the one named first.
    public var kinds: [LibraryInfo.Kind] {
        guard let library, library.isFootage else { return LibraryInfo.Kind.footage }
        return [library] + LibraryInfo.Kind.footage.filter { $0 != library }
    }

    /// The record this link names: by id, else by its path in the library or on the source drive.
    public func record(in records: [ClipRecord]) -> ClipRecord? {
        if let id, let found = records.first(where: { $0.id == id }) { return found }
        guard let path else { return nil }
        return records.first { $0.library?.relativePath == path } ?? records.first { $0.source.relativePath == path }
    }

    /// The shot the moment falls in, for the detail pane.
    public func shot(in record: ClipRecord) -> ClipRecord.ShotSpan? {
        guard let seconds else { return nil }
        return ClipSearch.shots(record).first { $0.start <= seconds && seconds < $0.end }
    }
}
