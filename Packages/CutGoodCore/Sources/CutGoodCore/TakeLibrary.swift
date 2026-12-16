import Foundation

public enum TakeLibrary {
    public static let packageExtension = "cutgood"
    public static let manifestByteLimit = 32 * 1024 * 1024
    public static let videoExtensions: Set<String> = ["mov", "mp4", "m4v"]

    /// Decode and validate a package manifest without hashing media.
    public static func readManifest(at directory: URL) throws -> LocalProject {
        let manifest = directory.appendingPathComponent("project.json")
        let values = try manifest.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        try Contract.require(values.isRegularFile == true && values.isSymbolicLink != true, "Project manifest is missing.")
        let size = values.fileSize ?? 0
        try Contract.require(size > 0 && size <= manifestByteLimit, "Project manifest is missing or exceeds 32 MiB.")
        let project = try JSONDecoder().decode(LocalProject.self, from: Data(contentsOf: manifest))
        try project.validate()
        return project
    }

    public static func kind(forMediaAt url: URL) -> TakeKind { videoExtensions.contains(url.pathExtension.lowercased()) ? .video : .audio }

    /// Import a local original as a take of the chosen kind. Audio chosen for a video file
    /// (or the reverse) is refused before any package is created.
    public static func importTake(from url: URL, kind: TakeKind, origin: TakeOrigin = .imported, filedInto projectId: String? = nil, at directory: URL) throws -> LocalProject {
        try Contract.require(origin == .imported || origin == .recorded, "Only imported or recorded media can be imported as a take.")
        try Contract.require(self.kind(forMediaAt: url) == kind, kind == .video ? "Choose a MOV, MP4 or M4V file for a video take." : "Choose an audio file for an audio take. Use Import Video for video.")
        if let projectId { try Contract.require(Contract.identifier(projectId), "Choose a cloud project to file this take into.") }
        var project = try ProjectStore.create(importing: url, at: directory)
        try Contract.require(project.resolvedTake.kind == kind, "Imported media does not match the selected take kind.")
        project.take = TakeMetadata(kind: kind, origin: origin)
        if let projectId { try project.fileInto(project: projectId) }
        try ProjectStore.save(project, at: directory)
        return project
    }
}
