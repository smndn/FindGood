import Foundation
import Darwin

/// One portable directory contains a manifest and immutable managed originals. Optional transcription receipts persist here; credentials never do.
public enum ProjectStore {
    public static func create(importing url: URL, at directory: URL) throws -> LocalProject {
        try Contract.require(!FileManager.default.fileExists(atPath: directory.path), "A project already exists at this location.")
        let inspected = try MediaService.inspect(url)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("Media"), withIntermediateDirectories: true)
        // If saving fails, preserve this folder/audio for recovery; never remove a user's source.
        let destination = directory.appendingPathComponent(inspected.relativePath)
        try FileManager.default.copyItem(at: url, to: destination)
        try MediaService.verify(inspected, at: destination)
        let project = LocalProject(name: url.deletingPathExtension().lastPathComponent, source: inspected)
        try save(project, at: directory); return project
    }
    public static func save(_ project: LocalProject, at directory: URL) throws {
        try project.validate()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifest = directory.appendingPathComponent("project.json")
        try encoder.encode(project).write(to: manifest, options: .atomic)
        // Flush the replacement file and directory entry before a write-ahead request can leave.
        let file = try FileHandle(forWritingTo: manifest)
        defer { try? file.close() }
        try file.synchronize()
        let descriptor = Darwin.open(directory.path, O_RDONLY)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        defer { Darwin.close(descriptor) }
        guard Darwin.fsync(descriptor) == 0 else { throw POSIXError(.EIO) }
    }
}
