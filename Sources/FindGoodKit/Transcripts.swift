import Foundation
import AVFoundation
import Speech

/// What was said in a clip, in timed stretches: the "what did I say about the Qsuite" search.
/// Made on the Mac by Apple's on-device transcriber, for clips where a voice was heard.
public struct ClipTranscript: Codable, Equatable, Sendable {
    /// Bumped when transcription changes, so clips are transcribed again.
    public static let currentVersion = 1

    public var version: Int
    /// "apple-speechtranscriber".
    public var engine: String
    /// "en_AU".
    public var locale: String
    public var segments: [Segment]
    public var at: Date

    public struct Segment: Codable, Equatable, Sendable {
        public var start: Double
        public var end: Double
        public var text: String
    }

    /// The whole transcript as one string.
    public var text: String { segments.map(\.text).joined(separator: " ") }
}

public enum Transcriber {
    /// Clips with a voice in at least this share get transcribed; below it the "voice" is usually
    /// a snatch of someone nearby.
    public static let minimumVoiceShare = 0.03

    /// Makes sure the on-device model for `locale` is installed (a one-off download), and returns
    /// the locale actually used: the one asked for when supported, else US English.
    public static func prepare(locale identifier: String) async throws -> Locale {
        let supported = await SpeechTranscriber.supportedLocales
        let wanted = Locale(identifier: identifier)
        let locale = supported.first { $0.identifier(.bcp47) == wanted.identifier(.bcp47) } ?? Locale(identifier: "en-US")
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) { try await request.downloadAndInstall() }
        return locale
    }

    /// The clip's audio, pulled out to a scratch file, through Apple's on-device transcriber.
    /// Nil when the clip has no audio track. About 100× real time on Apple silicon; most of the
    /// time is reading the audio off the drive.
    public static func transcribe(url: URL, locale: Locale) async throws -> ClipTranscript? {
        let asset = Capture360.asset(url)
        guard !(try await asset.loadTracks(withMediaType: .audio)).isEmpty,
              let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { return nil }
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-audio-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: audio) }
        try await export.export(to: audio, as: .m4a)
        try Task.checkCancellation()
        return try await transcribe(audio: audio, locale: locale)
    }

    /// An audio file (the free pass's 16 kHz copy, or an extracted track) through the transcriber.
    public static func transcribe(audio: URL, locale: Locale) async throws -> ClipTranscript {
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collect = Task {
            var segments: [ClipTranscript.Segment] = []
            for try await result in transcriber.results {
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, text != "?" else { continue }
                segments.append(.init(start: (result.range.start.seconds * 10).rounded() / 10,
                                      end: (result.range.end.seconds * 10).rounded() / 10, text: text))
            }
            return segments
        }
        let file = try AVAudioFile(forReading: audio)
        do {
            if let last = try await analyzer.analyzeSequence(from: file) { try await analyzer.finalizeAndFinish(through: last) }
            else { await analyzer.cancelAndFinishNow() }
        } catch {
            collect.cancel()
            throw error
        }
        return ClipTranscript(version: ClipTranscript.currentVersion, engine: "apple-speechtranscriber", locale: locale.identifier,
                              segments: try await collect.value, at: Date())
    }
}
