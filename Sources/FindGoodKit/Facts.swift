import Foundation
import AVFoundation
import CoreGraphics
import CutGoodCore
import SoundAnalysis

/// What FindGood works out about a clip for free, on the Mac, before any AI sees it: the
/// camera, month, shape and frame rate, where the GPS puts it, how high the sun was, when
/// someone is talking, and where the picture changes. Filters use these directly; the
/// prompt is given them so the AI does not have to guess.
public struct Facts: Codable, Equatable, Sendable {
    /// Bumped when the analysis changes, so older facts are worked out again.
    /// 2: speech from Apple's sound classifier, which tells voices from engines.
    public static let currentVersion = 2

    public var version: Int
    /// "iPhone 17 Pro", "DJI Osmo Action 4", or the camera folder's name when the file does not say.
    public var camera: String
    /// `2026-05`, in the camera's local time when it wrote one.
    public var month: String?
    /// `2026-05-27`, the same way.
    public var day: String?
    public var orientation: Orientation
    /// Shot at 90 fps or more: can be slowed down.
    public var slowMotion: Bool
    public var routeAirports: [String]
    public var gpsPlace: Place?
    /// Only with GPS, where the time and place are both trustworthy.
    public var sun: Sun?
    public var speech: Speech?
    public var visual: Visual?

    /// Kept even for a recording whose pictures can't be opened yet.
    public var capture360: Capture360? = nil

    public enum Orientation: String, Codable, Sendable { case horizontal, vertical, square, unknown }

    public struct Sun: Codable, Equatable, Sendable {
        /// Degrees above the horizon; negative below it.
        public var elevation: Double
        public var light: String
    }

    public struct Speech: Codable, Equatable, Sendable {
        /// Share of the clip with speech, 0…1.
        public var share: Double
        public var longestRunSeconds: Double
        /// Stretches of speech of 1.5 s or more, `[start, end]` in seconds.
        public var ranges: [[Double]]
        /// What else is heard for a good part of the clip, loudest first: "aircraft", "rain", "crowd".
        public var sounds: [String]
    }

    public struct Visual: Codable, Equatable, Sendable {
        /// Seconds between the frames compared.
        public var interval: Double
        /// Where the picture changes sharply: cuts, whip pans, the camera being picked up.
        public var changes: [Double]
        /// Mean change between compared frames, 0…1: near 0 is a locked-off shot.
        public var activity: Double
    }
}

public enum LocalAnalysis {
    /// Everything but speech and visual, which need decoding.
    public static func basics(_ record: ClipRecord, media: ClipRecord.Media) -> Facts {
        let folders = record.source.folders
        var facts = Facts(version: Facts.currentVersion, camera: camera(media: media, folders: folders), month: nil, day: nil,
                          orientation: media.width == media.height ? .square : media.width > media.height ? .horizontal : .vertical,
                          slowMotion: (media.fps ?? 0) >= 90, routeAirports: PlaceBook.routeAirports(folders), gpsPlace: nil, sun: nil,
                          speech: nil, visual: nil)
        if let (day, month) = localDay(media) { facts.day = day; facts.month = month } else { facts.month = folderMonth(folders) }
        if let location = media.location {
            facts.gpsPlace = PlaceBook.place(latitude: location.latitude, longitude: location.longitude)
            if let recorded = media.recorded {
                let elevation = SunPosition.elevation(at: recorded, latitude: location.latitude, longitude: location.longitude)
                facts.sun = Facts.Sun(elevation: (elevation * 10).rounded() / 10, light: SunPosition.light(elevation))
            }
        }
        return facts
    }

    /// Redoes the quick facts in place, keeping the decoded ones (speech, picture changes).
    public static func refreshBasics(_ facts: inout Facts, record: ClipRecord, media: ClipRecord.Media) {
        var fresh = basics(record, media: media)
        fresh.capture360 = facts.capture360
        fresh.speech = facts.speech
        fresh.visual = facts.visual
        facts = fresh
    }

    /// The whole analysis: basics, then speech and picture changes. Each decode may fail on
    /// its own without losing the rest. With `keepAudio`, the decoded 16 kHz audio is also
    /// written there, so a transcript can be made without reading the clip off the drive again.
    public static func facts(_ record: ClipRecord, media: ClipRecord.Media, url: URL, keepAudio: URL? = nil) async -> Facts {
        var facts = basics(record, media: media)
        facts.speech = try? await speech(url: url, durationSeconds: media.durationSeconds, keepAudio: keepAudio)
        facts.visual = try? await visual(url: url, durationSeconds: media.durationSeconds)
        return facts
    }

    // MARK: Camera and date

    /// The file's own name for the camera, tidied ("DJI OsmoAction4" → "DJI Osmo Action 4"),
    /// else the innermost folder, which is usually the camera.
    static func camera(media: ClipRecord.Media, folders: [String]) -> String {
        if let model = media.model?.trimmingCharacters(in: .whitespaces), !model.isEmpty {
            if model.hasPrefix("DJI") {
                var spaced = "", previous: Character = " "
                for character in model {
                    if (character.isUppercase && previous.isLowercase) || (character.isNumber && previous.isLetter) { spaced.append(" ") }
                    spaced.append(character)
                    previous = character
                }
                return spaced
            }
            return model
        }
        return folders.last ?? "Unknown camera"
    }

    /// From the camera's local time (`2026-05-27T04:49:22+0530`), else from UTC.
    static func localDay(_ media: ClipRecord.Media) -> (String, String)? {
        if let local = media.recordedLocal, local.count >= 10 {
            let day = String(local.prefix(10))
            return (day, String(day.prefix(7)))
        }
        guard let recorded = media.recorded else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        let day = formatter.string(from: recorded)
        return (day, String(day.prefix(7)))
    }

    /// A folder like `MAY-26` or `2026-05`.
    static func folderMonth(_ folders: [String]) -> String? {
        let months = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]
        for folder in folders {
            let parts = folder.uppercased().split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == " " }).map(String.init)
            guard parts.count == 2 else { continue }
            if let month = months.firstIndex(of: String(parts[0].prefix(3))), let year = Int(parts[1]) {
                return String(format: "%04d-%02d", year < 100 ? 2000 + year : year, month + 1)
            }
            if let year = Int(parts[0]), year > 1990, let month = Int(parts[1]), (1...12).contains(month) {
                return String(format: "%04d-%02d", year, month)
            }
        }
        return nil
    }

    // MARK: Speech and sounds

    /// The clip's audio through Apple's built-in sound classifier, on the Mac: which stretches
    /// hold a voice, and what else is heard. Engines, wind and cabin roar are told apart from
    /// speech, which a loudness test cannot do.
    static func speech(url: URL, durationSeconds: Double, keepAudio: URL? = nil) async throws -> Facts.Speech? {
        let asset = Capture360.asset(url)
        guard !(try await asset.loadTracks(withMediaType: .audio)).isEmpty,
              let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) else { return nil }
        let analyzer = SNAudioStreamAnalyzer(format: format)
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = CMTime(seconds: 1.5, preferredTimescale: 600)
        request.overlapFactor = 0
        let listener = SoundListener()
        try analyzer.add(request, withObserver: listener)
        let copy = try keepAudio.map { try AVAudioFile(forWriting: $0, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false) }
        let sink = AudioSink(format: format, analyzer: analyzer, copy: copy)
        if let ffmpeg = FFmpeg.executable {
            try await FFmpeg.decodeAudio(ffmpeg, url: url, sink: sink)
        } else {
            try await decodeWithAVFoundation(asset: asset, sink: sink)
        }
        analyzer.completeAnalysis()
        copy?.close()
        return listener.summary(window: 1.5)
    }

    /// Apple's reader: exact, but on a spinning disk it hops between the audio chunks of a video
    /// file in small reads, about 60 MB/s. Used when ffmpeg is not installed.
    static func decodeWithAVFoundation(asset: AVURLAsset, sink: AudioSink) async throws {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000.0, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false]
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        guard reader.canAdd(output) else { return }
        reader.add(output)
        guard reader.startReading() else { return }
        let decode = AudioDecode(reader: reader, output: output)
        // copyNextSampleBuffer blocks its thread for the whole decode, so it runs on
        // BlockingWork's threads, never on Swift's cooperative pool.
        try await BlockingWork.run(onCancel: { decode.reader.cancelReading() }) { cancellation in
            while let sample = decode.output.copyNextSampleBuffer() {
                try cancellation.check()
                guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
                let frames = CMSampleBufferGetNumSamples(sample)
                var bytes = Data(count: frames * 4)
                bytes.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: frames * 4, destination: $0.baseAddress!) }
                try sink.take(bytes)
            }
        }
    }

    /// The reader, handed to one decoding thread; AVFoundation allows `cancelReading` from another.
    private final class AudioDecode: @unchecked Sendable {
        let reader: AVAssetReader
        let output: AVAssetReaderAudioMixOutput
        init(reader: AVAssetReader, output: AVAssetReaderAudioMixOutput) { self.reader = reader; self.output = output }
    }

    /// Where decoded 16 kHz mono float audio goes: the sound classifier, and the transcriber's
    /// scratch copy. Fed from one decoding thread at a time.
    final class AudioSink: @unchecked Sendable {
        let format: AVAudioFormat
        let analyzer: SNAudioStreamAnalyzer
        let copy: AVAudioFile?
        private var position: AVAudioFramePosition = 0

        init(format: AVAudioFormat, analyzer: SNAudioStreamAnalyzer, copy: AVAudioFile?) {
            self.format = format; self.analyzer = analyzer; self.copy = copy
        }

        /// Little-endian 32-bit float samples; a trailing partial sample is dropped.
        func take(_ bytes: Data) throws {
            let frames = bytes.count / 4
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
            buffer.frameLength = AVAudioFrameCount(frames)
            // Copied as bytes: a slice of the pipe's data need not be aligned for Float.
            bytes.withUnsafeBytes { raw in
                UnsafeMutableRawPointer(buffer.floatChannelData![0]).copyMemory(from: raw.baseAddress!, byteCount: frames * 4)
            }
            analyzer.analyze(buffer, atAudioFramePosition: position)
            try copy?.write(from: buffer)
            position += AVAudioFramePosition(frames)
        }
    }

    /// Collects the classifier's windows as they arrive.
    final class SoundListener: NSObject, SNResultsObserving, @unchecked Sendable {
        private let lock = NSLock()
        private var windows: [(start: Double, speech: Double, labels: [(String, Double)])] = []

        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            let speech = ["speech", "conversation", "narration_monologue", "shout", "whispering"]
                .compactMap { result.classification(forIdentifier: $0)?.confidence }.max() ?? 0
            let labels = result.classifications.prefix(4).filter { $0.confidence > 0.3 }.map { ($0.identifier, $0.confidence) }
            lock.lock(); windows.append((result.timeRange.start.seconds, speech, labels)); lock.unlock()
        }

        /// Speech share and stretches, and the sounds heard in at least a sixth of the clip.
        func summary(window: Double) -> Facts.Speech {
            lock.lock(); let all = windows.sorted { $0.start < $1.start }; lock.unlock()
            let flags = all.map { $0.speech > 0.5 }
            var longest = 0, run = 0
            for flag in flags { run = flag ? run + 1 : 0; longest = max(longest, run) }
            var heard: [String: Int] = [:]
            let ignored: Set<String> = ["speech", "conversation", "narration_monologue", "silence", "shout", "whispering", "male_speech_man_speaking",
                                        "female_speech_woman_speaking", "child_speech_kid_speaking"]
            for window in all { for (label, _) in window.labels where !ignored.contains(label) { heard[label, default: 0] += 1 } }
            let sounds = heard.filter { Double($0.value) >= Double(max(1, all.count)) / 6 }.sorted { $0.value > $1.value }.prefix(5)
                .map { $0.key.replacingOccurrences(of: "_", with: " ") }
            return Facts.Speech(share: all.isEmpty ? 0 : (Double(flags.filter { $0 }.count) / Double(all.count) * 1000).rounded() / 1000,
                                longestRunSeconds: Double(longest) * window,
                                ranges: LocalAnalysis.runs(flags, window: window, bridge: 1.5, minimum: 1.5), sounds: sounds)
        }
    }

    /// Speech windows joined into stretches: gaps under `bridge` seconds closed, stretches
    /// under `minimum` seconds dropped.
    static func runs(_ flags: [Bool], window: Double, bridge: Double, minimum: Double) -> [[Double]] {
        var ranges: [[Double]] = []
        var start: Int?
        for (index, flag) in (flags + [false]).enumerated() {
            if flag, start == nil { start = index }
            if !flag, let begun = start {
                let range = [Double(begun) * window, Double(index) * window]
                if let last = ranges.last, range[0] - last[1] < bridge { ranges[ranges.count - 1][1] = range[1] } else { ranges.append(range) }
                start = nil
            }
        }
        return ranges.filter { $0[1] - $0[0] >= minimum }.map { $0.map { ($0 * 10).rounded() / 10 } }
    }

    // MARK: Picture changes

    /// Tiny frames compared by colour histogram (CutGood's scene-change maths), at most about
    /// 240 of them however long the clip, so a 20-minute clip costs seconds, not minutes.
    static func visual(url: URL, durationSeconds: Double) async throws -> Facts.Visual? {
        guard durationSeconds > 1 else { return nil }
        let interval = max(1, durationSeconds / 240)
        let generator = AVAssetImageGenerator(asset: Capture360.asset(url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 96, height: 96)
        let slack = CMTime(seconds: min(0.5, interval / 3), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = slack
        generator.requestedTimeToleranceAfter = slack
        let times = stride(from: interval / 2, to: durationSeconds, by: interval).map { CMTime(seconds: $0, preferredTimescale: 600) }
        var samples: [(Double, SceneChangeMath.Histogram)] = []
        for await result in generator.images(for: times) {
            try Task.checkCancellation()
            if let image = try? result.image, let histogram = histogram(image) { samples.append((result.requestedTime.seconds, histogram)) }
        }
        guard samples.count > 1 else { return nil }
        let distances = zip(samples, samples.dropFirst()).map { SceneChangeMath.distance($0.1, $1.1) }
        let changes = zip(samples.dropFirst(), distances).filter { $0.1 >= SceneChangeMath.changeThreshold }.map { (($0.0.0) * 10).rounded() / 10 }
        let activity = distances.reduce(0, +) / Double(distances.count)
        return Facts.Visual(interval: (interval * 100).rounded() / 100, changes: changes, activity: (activity * 1000).rounded() / 1000)
    }

    static func histogram(_ image: CGImage) -> SceneChangeMath.Histogram? {
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? SceneChangeMath.histogram(rgba: bytes, width: width, height: height) : nil
    }
}

/// The sun's height above the horizon (NOAA's simplified solar position), good to a
/// fraction of a degree: enough to tell night, blue hour, golden hour and day apart.
public enum SunPosition {
    public static func elevation(at date: Date, latitude: Double, longitude: Double) -> Double {
        let r = Double.pi / 180
        let julianDay = date.timeIntervalSince1970 / 86_400 + 2_440_587.5
        let t = (julianDay - 2_451_545) / 36_525
        let meanLongitude = (280.46646 + t * (36_000.76983 + t * 0.0003032)).truncatingRemainder(dividingBy: 360)
        let meanAnomaly = 357.52911 + t * (35_999.05029 - 0.0001537 * t)
        let center = sin(meanAnomaly * r) * (1.914602 - t * (0.004817 + 0.000014 * t)) + sin(2 * meanAnomaly * r) * (0.019993 - 0.000101 * t)
            + sin(3 * meanAnomaly * r) * 0.000289
        let apparent = meanLongitude + center - 0.00569 - 0.00478 * sin((125.04 - 1934.136 * t) * r)
        let obliquity = 23 + (26 + (21.448 - t * (46.815 + t * (0.00059 - t * 0.001813))) / 60) / 60 + 0.00256 * cos((125.04 - 1934.136 * t) * r)
        let declination = asin(sin(obliquity * r) * sin(apparent * r))
        let eccentricity = 0.016708634 - t * (0.000042037 + 0.0000001267 * t)
        let y = pow(tan(obliquity * r / 2), 2)
        let equationOfTime = 4 / r * (y * sin(2 * meanLongitude * r) - 2 * eccentricity * sin(meanAnomaly * r)
            + 4 * eccentricity * y * sin(meanAnomaly * r) * cos(2 * meanLongitude * r) - 0.5 * y * y * sin(4 * meanLongitude * r)
            - 1.25 * eccentricity * eccentricity * sin(2 * meanAnomaly * r))
        let minutes = (julianDay + 0.5).truncatingRemainder(dividingBy: 1) * 1440
        var hourAngle = (minutes + equationOfTime + 4 * longitude) / 4 - 180
        if hourAngle < -180 { hourAngle += 360 }
        let zenith = acos(sin(latitude * r) * sin(declination) + cos(latitude * r) * cos(declination) * cos(hourAngle * r))
        return 90 - zenith / r
    }

    /// Below −6°: night. To 0°: blue hour. To 6°: golden hour. Above: day.
    public static func light(_ elevation: Double) -> String {
        elevation < -6 ? "night" : elevation < 0 ? "blue-hour" : elevation < 6 ? "golden-hour" : "day"
    }
}
