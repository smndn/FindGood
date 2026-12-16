import Foundation
import AVFoundation
@testable import CutGoodCore

/// Test fixtures only: files a WAV as a voiceover recording the way the old Mac app (apps/macos, removed 2026-11-28)
/// did, so tests of the live voiceover readers (VoiceoverStore, the join, handoff, overlay) have real recordings.
/// It was `CutGoodCore.VoiceoverImport`; only the old app used it in production, so it lives here now, without the
/// old app's per-folder lock (tests file one recording at a time).
enum VoiceoverImport {
    /// The transcription limit (`TranscriptionRunner.validateWAV`): 100 MiB of WAV.
    static let transcriptionByteLimit: Int64 = 100 * 1024 * 1024
    /// About 18 minutes at 48 kHz mono PCM16.
    static let maximumFrames: Int64 = (transcriptionByteLimit - RecordingFormat.headerAllowance) / RecordingFormat.bytesPerFrame
    static let tooLongMessage = "This recording is longer than 18 minutes. Split it, or record in parts."
    static let unreadableMessage = "CutGood can’t read this audio file."

    /// File `url` as a new recording of the segment whose folder is `segmentFolder`
    /// (`recordings/<segmentId>` inside the video package), and return it for `video.json`.
    /// A file already 48 kHz mono PCM16 WAV is filed as it is; anything else is copied into
    /// `originals/` and converted (stereo mixed down). The package is `<n> <title>.cutgood`;
    /// the title defaults to the file's name.
    static func recording(from url: URL, into segmentFolder: URL, title: String? = nil, origin: TakeOrigin = .imported,
                                 id: String = UUID().uuidString, date: Date = Date()) throws -> VideoRecording {
        try recordingLocked(from: url, into: segmentFolder, title: title, origin: origin, id: id, date: date)
    }

    private static func recordingLocked(from url: URL, into segmentFolder: URL, title: String?, origin: TakeOrigin,
                                        id: String, date: Date) throws -> VideoRecording {
        try Contract.require(segmentFolder.deletingLastPathComponent().lastPathComponent == VideoPackageFolder.recordings.rawValue
                             && Contract.identifier(segmentFolder.lastPathComponent), "A recording must sit inside the video’s recordings folder.")
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        try Contract.require(values?.isRegularFile == true && (values?.fileSize ?? 0) > 0, unreadableMessage)
        let input: AVAudioFile
        do { input = try AVAudioFile(forReading: url) } catch { throw CoreError.invalid(unreadableMessage) }
        let format = input.processingFormat
        try Contract.require(input.length > 0 && format.sampleRate > 0 && format.channelCount > 0, unreadableMessage)
        let frames = (Double(input.length) * RecordingFormat.sampleRate / format.sampleRate).rounded()
        try Contract.require(frames <= Double(maximumFrames), tooLongMessage)

        try FileManager.default.createDirectory(at: segmentFolder, withIntermediateDirectories: true)
        let name = clean(title ?? url.deletingPathExtension().lastPathComponent)
        let packageName = VoiceoverStore.recordingPackageName(number: VoiceoverStore.nextRecordingNumber(in: segmentFolder), title: name)
        let package = segmentFolder.appendingPathComponent(packageName, isDirectory: true)
        try Contract.require(!FileManager.default.fileExists(atPath: package.path), "A recording with this name is already here.")
        var cleanup: [URL] = [package]
        var filed = false
        defer { if !filed { for item in cleanup { try? FileManager.default.removeItem(at: item) } } }

        let wav: URL
        if isRecordingFormat(url) {
            wav = url
        } else {
            let originals = segmentFolder.appendingPathComponent(VoiceoverStore.originalsName, isDirectory: true)
            try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
            let original = unique(originals.appendingPathComponent(url.lastPathComponent))
            try FileManager.default.copyItem(at: url, to: original)
            cleanup.append(original)
            // Converted beside the package under the file's own name, which the take keeps.
            let staging = segmentFolder.appendingPathComponent(".converting-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            cleanup.append(staging)
            wav = staging.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent).wav")
            try convert(input, to: wav)
        }
        defer { if wav != url { try? FileManager.default.removeItem(at: wav.deletingLastPathComponent()) } }
        let source = try RecordingFormat.verify(wav)
        try Contract.require(source.byteSize <= transcriptionByteLimit && source.frameCount <= maximumFrames, tooLongMessage)
        var project = try TakeLibrary.importTake(from: wav, kind: .audio, origin: origin, at: package)
        try project.rename(to: name)
        try ProjectStore.save(project, at: package)
        filed = true
        let recording = VideoRecording(id: id, relativePath: "\(VoiceoverStore.relativeFolder(segmentId: segmentFolder.lastPathComponent))/\(packageName)", addedAt: date)
        try recording.validate()
        return recording
    }

    /// 48 kHz mono PCM16 WAV: what the recorder writes and the join copies.
    static func isRecordingFormat(_ url: URL) -> Bool {
        guard ["wav", "wave"].contains(url.pathExtension.lowercased()), (try? RecordingFormat.verify(url)) != nil else { return false }
        return true
    }

    /// Convert every frame of `input` to 48 kHz mono PCM16 WAV at `url`, with `RecordingWriter`.
    static func convert(_ input: AVAudioFile, to url: URL) throws {
        let writer = try RecordingWriter(url: url, inputFormat: input.processingFormat, maximumFrames: maximumFrames + 1)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 16_384) else { throw CoreError.invalid("Cannot allocate audio buffer.") }
        input.framePosition = 0
        while input.framePosition < input.length {
            try Task.checkCancellation()
            do { try input.read(into: buffer, frameCount: 16_384) } catch { throw CoreError.invalid(unreadableMessage) }
            guard buffer.frameLength > 0 else { break }
            if try writer.append(buffer) == .limitReached { throw CoreError.invalid(tooLongMessage) }
        }
        try writer.finish()
        try Contract.require(writer.framesWritten <= maximumFrames, tooLongMessage)
    }

    private static func clean(_ title: String) -> String {
        let line = title.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let short = String(line.prefix(TakeMetadata.nameLimit)).trimmingCharacters(in: .whitespaces)
        return short.isEmpty ? "Recording" : short
    }

    /// `name.m4a`, else `name 2.m4a`, `name 3.m4a`…
    private static func unique(_ url: URL) -> URL {
        guard FileManager.default.fileExists(atPath: url.path) else { return url }
        let folder = url.deletingLastPathComponent(), stem = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        var number = 2
        while true {
            let next = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)")
            if !FileManager.default.fileExists(atPath: next.path) { return next }
            number += 1
        }
    }
}
