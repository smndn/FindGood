import Foundation

/// Files that arrive, are verified and are cleared together. A camera name only means
/// something inside its own folder: cards from different trips often reuse the same names.
public enum CaptureBundler {
    typealias Member = CaptureBundle.Member

    /// Every regular file under the folder, apart from hidden files and packages.
    /// Paths start below the folder. No media is opened.
    public static func bundles(in root: URL) throws -> [CaptureBundle] {
        let root = root.standardizedFileURL
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        var failure: Error?
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                          errorHandler: { _, error in failure = error; return false }) else {
            throw FindGoodError.unreadable(root.path)
        }
        var files: [Member] = []
        for case let url as URL in walker {
            guard !url.lastPathComponent.hasPrefix("._") else { continue }
            let values = try url.resourceValues(forKeys: Set(keys))
            guard values.isRegularFile == true else { continue }
            let relative = url.standardizedFileURL.path.dropFirst(root.path.count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            files.append(Member(relativePath: relative, role: .primary, bytes: Int64(values.fileSize ?? 0)))
        }
        // An incomplete walk must not look like a complete card.
        if let failure { throw failure }
        return group(files)
    }

    /// SourceScan already has the paths and sizes. Share the grouping without a second walk.
    static func group(_ files: [Member]) -> [CaptureBundle] {
        let folders = Dictionary(grouping: files) { ($0.relativePath as NSString).deletingLastPathComponent }
        return folders.values.flatMap(groupFolder).sorted { $0.id < $1.id }
    }

    private struct File {
        var member: Member
        let stem: String
        let ext: String

        init(_ member: Member) {
            self.member = member
            let name = (member.relativePath as NSString).lastPathComponent as NSString
            stem = name.deletingPathExtension.uppercased()
            ext = name.pathExtension.lowercased()
        }

        func asMember(_ role: Member.Role) -> Member {
            var copy = member
            copy.role = role
            return copy
        }

        /// VID_20240113_205821_00_036 and LRV_20240113_205821_11_036 share a recording. So do their copies numbered
        /// alike (`… 2.insv`, `… 2.lrv`: the base files a whole recording under one number when a name is taken), apart
        /// from the unnumbered ones.
        var insta: (key: String, role: Member.Role)? {
            guard ["insv", "lrv", "insp"].contains(ext) else { return nil }
            var stem = Substring(self.stem), copy = ""
            if let space = stem.lastIndex(of: " ") {
                let number = stem[stem.index(after: space)...]
                guard !number.isEmpty, number.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
                copy = " " + number
                stem = stem[..<space]
            }
            let parts = stem.split(separator: "_", omittingEmptySubsequences: false)
            guard parts.count == 5, parts[1].count == 8, parts[2].count == 6, !parts[4].isEmpty,
                  parts.dropFirst().allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
            let role: Member.Role
            switch (parts[0], ext, parts[3]) {
            case ("VID", "insv", "00"): role = .primary
            case ("VID", "insv", "10"): role = .lens
            case ("LRV", "lrv", "01"), ("LRV", "lrv", "11"): role = .preview
            case ("IMG", "insp", _) where parts[3].count == 2: role = .photo
            default: return nil
            }
            return ("\(parts[1])_\(parts[2])_\(parts[4])\(copy)", role)
        }
    }

    private static func groupFolder(_ members: [Member]) -> [CaptureBundle] {
        var recordings: [String: [Member]] = [:]
        var byStem: [String: [File]] = [:]
        var xml: [File] = []
        for member in members.sorted(by: { $0.relativePath < $1.relativePath }) {
            let file = File(member)
            if let insta = file.insta {
                recordings[insta.key, default: []].append(file.asMember(insta.role))
            } else if file.ext == "xml" {
                xml.append(file)
            } else {
                byStem[file.stem, default: []].append(file)
            }
        }

        var bundles: [CaptureBundle] = []
        func add(_ kind: CaptureBundle.Kind, _ members: [Member]) {
            bundles.append(CaptureBundle(id: members[0].relativePath, kind: kind, members: members))
        }
        for files in recordings.values {
            let order: [Member.Role] = [.primary, .lens, .photo, .preview]
            // A lone LRV or photo keeps its role even when it supplies the bundle id.
            var sorted = files.sorted { order.firstIndex(of: $0.role)! < order.firstIndex(of: $1.role)! }
            if sorted[0].role == .lens { sorted[0].role = .primary }
            add(.insta360, sorted)
        }
        for (stem, files) in byStem {
            var rest = files
            if stem.hasPrefix("DJI_"), let movie = files.first(where: { $0.ext == "mp4" }),
               files.contains(where: { $0.ext == "lrf" || $0.ext == "srt" }) {
                let previews = files.filter { $0.ext == "lrf" }.map { $0.asMember(.preview) }
                let telemetry = files.filter { $0.ext == "srt" }.map { $0.asMember(.telemetry) }
                add(.dji, [movie.member] + previews + telemetry)
                rest.removeAll { $0.member == movie.member || $0.ext == "lrf" || $0.ext == "srt" }
            }
            if rest.contains(where: { $0.ext == "aae" }),
               let main = rest.first(where: { $0.ext == "mov" }) ?? rest.first(where: { $0.ext == "heic" }) {
                let photos = rest.filter { $0.ext == "heic" && $0.member != main.member }.map { $0.asMember(.photo) }
                let edits = rest.filter { $0.ext == "aae" }.map { $0.asMember(.sidecar) }
                add(.iphone, [main.member] + photos + edits)
                rest.removeAll { $0.member == main.member || $0.ext == "heic" || $0.ext == "aae" }
            }
            for file in rest { add(.single, [file.member]) }
        }

        // Prefer the exact name over the camera's M01 suffix. With two files of the
        // same name, attach the sidecar once, to the first primary in path order.
        guard !xml.isEmpty else { return bundles }
        bundles.sort { $0.id < $1.id }
        var owner: [String: Int] = [:]
        for (index, bundle) in bundles.enumerated() {
            for member in bundle.members {
                let stem = File(member).stem
                if owner[stem] == nil { owner[stem] = index }
            }
        }
        for file in xml {
            let base = file.stem.hasSuffix("M01") ? String(file.stem.dropLast(3)) : file.stem
            guard let index = owner[file.stem] ?? owner[base] else { add(.single, [file.member]); continue }
            if bundles[index].kind == .single { bundles[index].kind = .withSidecar }
            bundles[index].members.append(file.asMember(.sidecar))
        }
        return bundles
    }
}
