import Foundation

/// Copies kept clips, whole and untouched, from their source into the library under the same
/// folders, with the sidecar and contact sheet beside each. The source is only read. A copy
/// already there at the right size is left alone, so an interrupted copy can simply run again.
public struct Copier: Sendable {
    public var library: Library

    public init(library: Library) { self.library = library }

    public enum Event: Sendable {
        /// About to copy this one (the biggest go first, so a big clip can take a while).
        case started(ClipRecord, index: Int, of: Int)
        case copied(ClipRecord, index: Int, of: Int)
        case skipped(ClipRecord, reason: String, index: Int, of: Int)
    }

    /// Kept clips not yet in the library, biggest first.
    public func pending(_ records: [ClipRecord]) -> [ClipRecord] {
        records.filter { $0.keeps && $0.library == nil }.sorted { $0.source.byteSize > $1.source.byteSize }
    }

    public func copy(_ records: [ClipRecord], events: @Sendable (Event) -> Void) throws {
        try library.refuseIfMusic("copy footage into")
        for (offset, record) in records.enumerated() {
            try Task.checkCancellation()
            events(.started(record, index: offset + 1, of: records.count))
            do {
                events(.copied(try copy(record), index: offset + 1, of: records.count))
            } catch {
                events(.skipped(record, reason: error.localizedDescription, index: offset + 1, of: records.count))
            }
        }
    }

    func copy(_ record: ClipRecord) throws -> ClipRecord {
        let manager = FileManager.default
        let source = URL(fileURLWithPath: record.source.root).appendingPathComponent(record.source.relativePath)
        let relative = record.source.relativePath
        let destination = library.root.appendingPathComponent(relative)
        let existing = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        if existing != record.source.byteSize {
            guard manager.fileExists(atPath: source.path) else { throw FindGoodError.invalid("The source is not connected: \(source.path)") }
            if existing != nil { throw FindGoodError.invalid("A different file is already at \(relative) in the library.") }
            try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            // To a hidden partial file first, so a half-copied clip never looks finished.
            let partial = destination.deletingLastPathComponent().appendingPathComponent(".\(destination.lastPathComponent).partial")
            try? manager.removeItem(at: partial)
            try manager.copyItem(at: source, to: partial)
            let copied = (try partial.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            guard copied == record.source.byteSize else {
                try? manager.removeItem(at: partial)
                throw FindGoodError.invalid("The copy of \(relative) came out the wrong size.")
            }
            try manager.moveItem(at: partial, to: destination)
        }
        for (index, sheet) in library.sheetURLs(record).enumerated() where manager.fileExists(atPath: sheet.path) {
            let sheetCopy = library.root.appendingPathComponent(relative + (index == 0 ? ".sheet.jpg" : ".sheet-\(index + 1).jpg"))
            try? manager.removeItem(at: sheetCopy)
            try manager.copyItem(at: sheet, to: sheetCopy)
        }
        var copied = record
        copied.library = ClipRecord.LibraryCopy(relativePath: relative, copiedAt: Date())
        // Only the library copy is this step's: what was saved since `record` was read stays.
        return try library.save(copied, changedFrom: record)
    }
}
