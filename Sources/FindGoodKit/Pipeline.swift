import Foundation
import CutGoodCore

/// One indexing run over a source folder: each clip is fingerprinted, probed, drawn as a
/// contact sheet and classified, several at once, its record saved after every step. A clip
/// already done is skipped, so a stopped run picks up where it left off. The source is only
/// ever read.
public struct Pipeline: Sendable {
    public struct Options: Sendable {
        /// Clips worked on at once; each holds one CLI request at a time.
        public var jobs = 6
        /// Ask again even when the clip was classified with this brief and prompt.
        public var reclassify = false
        /// Only the free, local work (facts and contact sheets); no AI requests at all.
        public var localOnly = false
        /// Two sheets for clips of 10 minutes or more: finer shots on long window clips for about a
        /// third more tokens on those clips only.
        public var sheetPlan: SheetPlan = .paged
        /// Keep clearly-talking clips from the AI (`PreScreen`); they are still analysed and transcribed.
        public var preScreen = true
        /// Transcribe clips where a voice is heard, on the Mac.
        public var transcribe = true
        public var transcriptLocale = "en-AU"
        /// Claude Opus 5.5 at medium through Claude Code: the most accurate of the models
        /// compared (docs/MODEL_COMPARISON.md). `codex` holds the model and effort for either CLI.
        public var codex = FindGoodModels.Job.classifier.defaultChoice.options
        public var cli: VisionCLI = FindGoodModels.Job.classifier.defaultChoice.cli
        /// Used when the first hits its usage limit (the other subscription), if set: the classifier's backup
        /// in Settings (`FindGoodSettings.applyClassifier`), else the other subscription's usual model.
        public var fallback: (cli: VisionCLI, options: CodexOptions)? = {
            let backup = FindGoodModels.defaultBackup(for: FindGoodModels.Job.classifier.defaultChoice)
            return (backup.cli, backup.options)
        }()
        public init() {}
    }

    public enum Event: Sendable {
        case scanned(files: Int, bytes: Int64)
        /// `fresh` is false for a clip an earlier run already classified with this brief.
        case finished(ClipRecord, fresh: Bool, index: Int, of: Int)
        case failed(SourceFile, reason: String, index: Int, of: Int)
        /// The CLI hit its usage limit; the run stopped and can be run again later.
        case paused(String)
        /// The first CLI hit its usage limit and the run carries on with the fallback.
        case switched(to: String, reason: String)
        /// What a clip in hand is doing now ("Reading the sound and pictures", "Asking Opus 5.5"),
        /// so Gather can say which step each clip is on.
        case step(SourceFile, String)
    }

    public var library: Library
    public var options: Options

    public init(library: Library, options: Options = Options()) { self.library = library; self.options = options }

    /// `within`: only these folders under the source (relative paths, e.g. the trip folders a batch was filed into).
    public func run(source: URL, within: [String]? = nil, filter: (SourceFile) -> Bool = { _ in true }, limit: Int? = nil,
                    events: @escaping @Sendable (Event) -> Void) async throws {
        try library.refuseIfMusic("classify footage into")
        try library.prepare()
        try RunLock.take(library, what: options.localOnly ? "free pass" : "classifying")
        defer { RunLock.release(library) }
        let brief = try library.brief()
        let locale = options.transcribe ? try? await Transcriber.prepare(locale: options.transcriptLocale) : nil
        var pool: AIPool?
        if !options.localOnly {
            guard let installation = await CodexVision.detect(options.cli), installation.isReady else {
                throw FindGoodError.invalid("\(options.cli.displayName) was not found or did not start. Install it and sign in, then run again.")
            }
            var backup: AIClient?
            if let fallback = options.fallback, fallback.cli != options.cli, let other = await CodexVision.detect(fallback.cli), other.isReady {
                backup = AIClient(installation: other, options: fallback.options)
            }
            pool = AIPool(primary: AIClient(installation: installation, options: options.codex), fallback: backup)
        }

        // Clips already seen at the same path, size and modified time keep their id without
        // re-reading 3 MB of each: a rescan of a big archive only reads what is new.
        var known: [String: String] = [:]
        for record in library.loadRecords() { known[Self.key(record.source)] = record.id }
        let seen = known
        let found = try SourceScan.scan(root: source, within: within).filter(filter)
        let files = limit.map { Array(found.prefix($0)) } ?? found
        events(.scanned(files: files.count, bytes: files.reduce(0) { $0 + $1.source.byteSize }))

        let total = files.count
        try await withThrowingTaskGroup(of: Void.self) { group in
            var next = 0
            func add() {
                guard next < total else { return }
                let index = next, file = files[index]
                next += 1
                group.addTask {
                    do {
                        // A usage limit moves the whole run to the fallback, and this clip is asked again there.
                        while true {
                            let ai = await pool?.current
                            do {
                                let (record, fresh) = try await process(file, brief: brief, ai: ai, locale: locale, knownId: seen[Self.key(file.source)]) {
                                    events(.step(file, $0))
                                }
                                events(.finished(record, fresh: fresh, index: index + 1, of: total))
                                break
                            } catch CodexVisionError.rateLimited(let detail) {
                                guard let ai, let next = await pool?.exhausted(ai) else { throw PipelineStop.rateLimited(detail) }
                                if next.switched { events(.switched(to: next.client.installation.cli.displayName + " " + next.client.modelLabel, reason: detail)) }
                            }
                        }
                    } catch let error as CodexVisionError {
                        events(.failed(file, reason: error.localizedDescription, index: index + 1, of: total))
                    } catch let error as PipelineStop {
                        throw error
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        events(.failed(file, reason: error.localizedDescription, index: index + 1, of: total))
                    }
                }
            }
            for _ in 0..<min(max(1, options.jobs), total) { add() }
            do {
                while try await group.next() != nil { add() }
            } catch PipelineStop.rateLimited(let detail) {
                group.cancelAll()
                events(.paused(detail))
            }
        }
    }

    /// Each step saved as it finishes, so a failure keeps what was learned. Without `ai`, stops
    /// after the free work.
    /// Where a clip is and what it looks like on disk, to the second (records store whole seconds).
    static func key(_ source: ClipRecord.Source) -> String {
        "\(source.root)|\(source.relativePath)|\(source.byteSize)|\(Int(source.modified.timeIntervalSince1970))"
    }

    /// Transcribed with the current transcriber, or no voice to transcribe.
    static func transcriptDone(_ record: ClipRecord, locale: Locale?) -> Bool {
        guard locale != nil, let speech = record.facts?.speech, speech.share >= Transcriber.minimumVoiceShare else { return true }
        return record.transcript?.version == ClipTranscript.currentVersion
    }

    func process(_ file: SourceFile, brief: Brief, ai: AIClient?, locale: Locale? = nil, knownId: String? = nil,
                 step: (String) -> Void = { _ in }) async throws -> (ClipRecord, fresh: Bool) {
        if knownId == nil { step("Fingerprinting") }
        let id = try knownId ?? Fingerprint.id(of: file.url, byteSize: file.source.byteSize)
        // The record as this run read it: each save lays only what this run changed over the record as it is then
        // (`Library.save(_:changedFrom:)`), so a use, an arrival's verified copy or a mirror's rating saved during a long
        // classification is kept.
        var read = try library.record(id)
        var record = read ?? ClipRecord(id: id, source: file.source)
        record.source = file.source
        record.schema = ClipRecord.currentSchema
        let current = record.classification.map { $0.briefId == brief.id && $0.promptVersion == Classifier.promptVersion } ?? false
        let prior = record.capture360
        let changed = file.capture360.map { prior?.bundle != $0.bundle || prior?.previewModified != $0.previewModified } ?? false
        if !options.reclassify, current, !changed { return (record, false) }
        // Skipped by the pre-screen on an earlier pass, and still without a current verdict.
        let screenedOut = options.preScreen && !options.reclassify && record.skipped != nil
        let sheetDone = !changed && record.sheet?.layoutVersion == SheetLayout.version && record.sheet?.plan == options.sheetPlan
            && library.sheetURLs(record).allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
        let localDone = record.facts?.version == Facts.currentVersion && sheetDone && Self.transcriptDone(record, locale: locale)
        if (ai == nil || screenedOut), localDone, let media = record.media, var facts = record.facts {
            // The quick facts (place, camera, month, sun) are redone every pass, so a fix to
            // them reaches every clip without decoding anything again.
            let before = facts
            LocalAnalysis.refreshBasics(&facts, record: record, media: media)
            guard facts != before else { return (record, false) }
            record.facts = facts
            try keep(&record, &read)
            return (record, true)
        }

        if var capture = file.capture360 {
            record.skipped = nil
            let candidates = capture.previewPaths + [file.source.relativePath]
            let cached = changed ? nil : prior?.analysisPath
            for path in candidates {
                // A successful fallback stays cached until a preview changes.
                if sheetDone, let cached, path != cached { continue }
                try Task.checkCancellation()
                if path != cached || record.sheet == nil {
                    record.media = nil
                    record.facts = nil
                    record.sheet = nil
                    record.transcript = nil
                }
                capture.analysisPath = path
                let url = file.url.deletingLastPathComponent().appendingPathComponent((path as NSString).lastPathComponent)
                do {
                    record.problem = nil
                    try await freePass(&record, read: &read, url: url, capture: capture, locale: locale, sheetDone: sheetDone, step: step)
                    break
                } catch is Capture360.NoPictures {
                    record.sheet = nil
                    continue
                }
            }
            if record.sheet == nil {
                capture.analysisPath = nil
                record.media = nil
                record.transcript = nil
                record.facts = capture.factsWithoutPreview(source: file.source)
                record.problem = "No preview yet"
                try keep(&record, &read)
                return (record, true)
            }
            if !options.reclassify, current { return (record, true) }
        } else {
            try await freePass(&record, read: &read, url: file.url, capture: nil, locale: locale, sheetDone: sheetDone, step: step)
        }
        guard let ai else { return (record, true) }
        // Never overrides a current verdict (those returned above); an older one is not worth re-asking for.
        if options.preScreen, !options.reclassify, let reason = PreScreen.reason(record) {
            record.skipped = reason
            try keep(&record, &read)
            return (record, true)
        }
        record.skipped = nil

        step("Asking \(ai.installation.cli.displayName) \(ai.modelLabel)")
        let (reply, usage) = try await ai.perform(try Classifier.task(record: record, sheets: library.sheetURLs(record), brief: brief))
        record.classification = Classifier.classification(reply, ai: ai, brief: brief, usage: usage)
        if let c = record.classification, let duration = record.media?.durationSeconds { record.classification = HouseRules.apply(c, duration: duration) }
        record.problem = nil
        try keep(&record, &read)
        return (record, true)
    }

    /// Saves `record` as this run's change to `read` (the record as last read or saved), and carries on from what was
    /// written: what others saved meanwhile is kept, never written over.
    private func keep(_ record: inout ClipRecord, _ read: inout ClipRecord?) throws {
        record = try library.save(record, changedFrom: read)
        read = record
    }

    /// Reads one member throughout, including when a transcript needs a second read.
    private func freePass(_ record: inout ClipRecord, read: inout ClipRecord?, url: URL, capture: Capture360?, locale: Locale?,
                          sheetDone: Bool, step: (String) -> Void) async throws {
        if record.media == nil {
            step("Opening it")
            do {
                record.media = try await MediaProbe.probe(url)
            } catch {
                try Task.checkCancellation()
                if capture != nil { throw Capture360.NoPictures() }
                record.problem = "Could not be opened: \(error.localizedDescription)"
                try keep(&record, &read)
                throw error
            }
        }
        let media = record.media!
        // The audio decoded for the facts is kept for the transcriber: one read of the clip, not two.
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-voice-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: audio) }
        var haveAudio = false
        if record.facts?.version != Facts.currentVersion {
            step("Reading its sound and pictures")
            record.facts = await LocalAnalysis.facts(record, media: media, url: url, keepAudio: locale == nil ? nil : audio)
            record.facts?.capture360 = capture
            haveAudio = record.facts?.speech != nil && FileManager.default.fileExists(atPath: audio.path)
            try keep(&record, &read)
        } else if var facts = record.facts {
            LocalAnalysis.refreshBasics(&facts, record: record, media: media)
            record.facts = facts
        }
        if !Self.transcriptDone(record, locale: locale), let locale {
            // A clip whose transcript fails is still classified; the next pass tries again.
            step("Transcribing what's said")
            let transcript = haveAudio ? try? await Transcriber.transcribe(audio: audio, locale: locale)
                : try? await Transcriber.transcribe(url: url, locale: locale)
            if let transcript {
                record.transcript = transcript
                try keep(&record, &read)
            }
        }
        if !sheetDone {
            step("Drawing the contact sheet")
            let sheets = self.library, id = record.id
            record.sheet = try await ContactSheetMaker.make(url: url, media: media, changes: record.facts?.visual?.changes ?? [],
                                                            plan: options.sheetPlan) { sheets.sheetURL(id, page: $0) }
            try keep(&record, &read)
        }
    }
}

enum PipelineStop: Error { case rateLimited(String) }

/// The AI a run is using, and the one to move to when it hits its usage limit. Clips in
/// flight when the limit hits all move to the fallback; once both are exhausted, the run stops.
actor AIPool {
    private(set) var current: AIClient
    private var fallback: AIClient?
    private var spent: Set<String> = []

    init(primary: AIClient, fallback: AIClient?) { current = primary; self.fallback = fallback }

    /// The one to move to at a usage limit, while there is one.
    var fallbackClient: AIClient? { fallback }

    /// Where to go after `client` hit its limit: the fallback (`switched` the first time), or
    /// the current one if another clip already moved there. Nil when there is nowhere left.
    func exhausted(_ client: AIClient) -> (client: AIClient, switched: Bool)? {
        let name = client.installation.cli.rawValue
        spent.insert(name)
        if current.installation.cli.rawValue != name, !spent.contains(current.installation.cli.rawValue) { return (current, false) }
        guard let next = fallback, !spent.contains(next.installation.cli.rawValue) else { return nil }
        current = next
        fallback = nil
        return (next, true)
    }
}
