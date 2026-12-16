import Foundation

/// The provider a job asks for. The server ignores it: the site's admin setting picks the
/// service (ElevenLabs, xAI or MAI-Transcribe), so a transcript is accepted from whichever
/// provider and model the server reports.
public enum TranscriptionProvider: String, Codable, CaseIterable, Sendable {
    case elevenlabs
}

/// Saved in the local manifest before any mutation. Contains no credentials.
public struct TranscriptionAttempt: Codable, Equatable, Sendable {
    public var userId: String
    public var organizationId: String
    public var projectId: String
    public var source: LocalSource
    public var consentAt: Date
    public var registrationKey = UUID().uuidString
    public var copyKey = UUID().uuidString
    public var jobKey = UUID().uuidString
    public var language: String
    public var assetId: String?
    public var copy: ProcessingCopyReceipt?
    /// Write-ahead marker: once true, never PUT again, even after cancellation.
    public var uploadAttempted = false
    public var finalized = false
    public var jobId: String?
    public var jobSubmissionAttempted = false
    public var lastState: String?
    /// Absent in attempts saved before the provider seam; those were all ElevenLabs.
    private var storedProvider: TranscriptionProvider?
    public var provider: TranscriptionProvider {
        get { storedProvider ?? .elevenlabs }
        set { storedProvider = newValue }
    }
    private enum CodingKeys: String, CodingKey {
        case userId, organizationId, projectId, source, consentAt, registrationKey, copyKey, jobKey, language, assetId, copy
        case uploadAttempted, finalized, jobId, jobSubmissionAttempted, lastState
        case storedProvider = "provider"
    }
    public init(userId: String, organizationId: String, projectId: String, source: LocalSource, language: String) throws {
        try Contract.require([userId, organizationId, projectId].allSatisfy(Contract.identifier), "Invalid transcription context.")
        try Contract.require(language.range(of: "^[a-z]{2,3}(?:-[A-Za-z]{2,4})?$", options: .regularExpression) != nil, "Enter a language code such as en, fr or de.")
        self.userId = userId; self.organizationId = organizationId; self.projectId = projectId
        self.source = source; self.language = language; consentAt = Date(); storedProvider = .elevenlabs
    }
    public func validate(source: LocalSource) throws {
        try Contract.require(self.source.sha256 == source.sha256 && self.source.byteSize == source.byteSize && self.source.durationUs == source.durationUs && self.source.sampleRateHz == source.sampleRateHz && self.source.channels == source.channels, "Saved transcription identity differs from the local original.")
        try Contract.require([userId, organizationId, projectId, registrationKey, copyKey, jobKey].allSatisfy(Contract.identifier), "Invalid saved transcription identity.")
        try Contract.require(consentAt.timeIntervalSince1970.isFinite && consentAt.timeIntervalSince1970 > 0 && language.range(of: "^[a-z]{2,3}(?:-[A-Za-z]{2,4})?$", options: .regularExpression) != nil, "Invalid saved consent or language.")
        try Contract.require((!uploadAttempted || copy != nil) && (!finalized || uploadAttempted) && (!jobSubmissionAttempted || finalized) && (jobId == nil || jobSubmissionAttempted), "Inconsistent saved transcription phase.")
        if let assetId { try Contract.require(Contract.identifier(assetId), "Invalid registered asset.") }
        if let copy { try copy.validate(parent: assetId ?? ""); }
        if let jobId { try Contract.require(Contract.identifier(jobId), "Invalid saved job identity.") }
    }
    public func requireUnexpired(now: Date = Date()) throws {
        guard let copy else { return }
        try Contract.require(copy.expiration > now, "Processing copy expired. This attempt is retained; do not create another job while its outcome is unresolved.")
    }
    public func validateTranscript(_ transcript: Transcript) throws {
        try transcript.validate(source: source)
        try Contract.require(transcript.assetId == assetId && transcript.projectId == projectId && transcript.jobId == jobId && !transcript.provider.isEmpty && !transcript.model.isEmpty && transcript.settings.language == language && transcript.settings.vocabulary.isEmpty, "Job transcript identity mismatch.")
        guard case .object(let mapping) = transcript.provenance["processingCopy"], let copy else { throw CoreError.invalid("Missing verified processing-copy provenance.") }
        try Contract.require(mapping["assetId"] == .string(copy.copyAssetId) && mapping["parentAssetId"] == .string(assetId!) && mapping["verification"] == .string("full-encoded-audio-equality-v1") && mapping["sourceSha256"] == .string(source.sha256) && mapping["byteSize"] == .number(Double(source.byteSize)) && mapping["durationUs"] == .number(Double(source.durationUs)) && mapping["sampleRateHz"] == .number(Double(source.sampleRateHz)) && mapping["channels"] == .number(Double(source.channels)) && mapping["temporaryExpiresAt"] == .string(copy.upload.policy.temporaryExpiresAt), "Transcript processing-copy mapping mismatch.")
    }
}
public struct SourceRegistration: Codable, Sendable {
    public let formatVersion: String
    public let assetId: String
    public let sourceSha256: String
    public let durationUs: Int64
    public let identityBasis: String
    public let availability: String
}
public struct ProcessingCopyReceipt: Codable, Equatable, Sendable {
    public struct Upload: Codable, Equatable, Sendable {
        public struct Policy: Codable, Equatable, Sendable {
            public let automaticCleanup: Bool
            public let mediaMode: String
            public let originalRetainedInCloud: Bool
            public let providerTransmissionRequired: Bool
            public let temporaryProcessingCopy: Bool
            public let temporaryExpiresAt: String
            public let cleanup: String
        }
        public let assetId: String
        public let state: String
        public let policy: Policy
    }
    public struct Lifecycle: Codable, Equatable, Sendable { public let automaticCleanup: Bool }
    public let formatVersion: String
    public let parentAssetId: String
    public let copyAssetId: String
    public let verification: String
    public let upload: Upload
    public let lifecycle: Lifecycle
    public var expiration: Date {
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: upload.policy.temporaryExpiresAt) ?? ISO8601DateFormatter().date(from: upload.policy.temporaryExpiresAt) ?? .distantPast
    }
    public func validate(parent: String) throws {
        try Contract.require(formatVersion == "cutgood.metadata.v1" && parentAssetId == parent && Contract.identifier(copyAssetId) && copyAssetId != parent && upload.assetId == copyAssetId && verification == "pending" && upload.state == "pending", "Processing copy receipt mismatch.")
        let p = upload.policy
        try Contract.require(p.mediaMode == "local" && !p.originalRetainedInCloud && p.providerTransmissionRequired && p.temporaryProcessingCopy && p.cleanup == "delete-after-terminal-job-or-expiry" && p.automaticCleanup == lifecycle.automaticCleanup && expiration != .distantPast, "Invalid temporary storage disclosure.")
    }
}
public struct FinalizedUpload: Decodable, Sendable {
    public let assetId: String; public let state: String; public let sourceSha256: String
    public let verifiedBytes: Int64; public let durationUs: Int64
}
public struct JobSubmission: Decodable, Sendable {
    public let jobId: String; public let requestId: String; public let state: String; public let idempotentReplay: Bool
}
public struct JobStatus: Decodable, Sendable {
    public let jobId: String; public let assetId: String; public let state: String
    public let usageState: String; public let transcriptId: String?; public let errorCode: String?
}
public struct ExecutionReadiness: Decodable, Sendable {
    public let dispatchAvailable: Bool
}
public struct JobSubmissionResponse: Decodable, Sendable { public let job: JobSubmission; public let execution: ExecutionReadiness }
public struct JobStatusResponse: Decodable, Sendable { public let job: JobStatus; public let execution: ExecutionReadiness }
private struct FinalizeResponse: Decodable { let upload: FinalizedUpload }
private struct UploadResponse: Decodable { let uploaded: Bool }
/// The processing-copy answer: the receipt is the whole object; `uploadTicket` sits beside its fields.
private struct ProcessingCopyResponse: Decodable {
    let receipt: ProcessingCopyReceipt
    let uploadTicket: UploadTicket?
    init(from decoder: Decoder) throws {
        receipt = try ProcessingCopyReceipt(from: decoder); uploadTicket = UploadTicket.optional(in: decoder)
    }
}

extension APIClient {
    private func transcriptionPath(_ project: String, _ rest: String...) throws -> [String] {
        try Contract.require(([project] + rest).allSatisfy(Contract.identifier), "Invalid transcription route identity.")
        return ["api", "projects", project] + rest
    }
    private func identityBody(_ attempt: TranscriptionAttempt, copy: Bool) throws -> Data {
        let s = attempt.source
        var fields: [String: Any] = ["formatVersion": "cutgood.metadata.v1", "requestKey": copy ? attempt.copyKey : attempt.registrationKey, "contentType": "audio/wav", "sourceSha256": s.sha256, "byteSize": s.byteSize, "durationUs": s.durationUs, "sampleRateHz": s.sampleRateHz, "channels": s.channels]
        if copy { fields["acknowledgesTemporaryStorage"] = true; fields["acknowledgesProviderTransmission"] = true; fields["temporaryTtlSeconds"] = 3600 }
        else { fields["originalFilename"] = s.filename }
        return try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
    }
    public func registerSource(_ attempt: TranscriptionAttempt) async throws -> SourceRegistration {
        let result: SourceRegistration = try await request(path: transcriptionPath(attempt.projectId, "local-sources"), body: identityBody(attempt, copy: false))
        try Contract.require(result.formatVersion == "cutgood.metadata.v1" && Contract.identifier(result.assetId) && result.sourceSha256 == attempt.source.sha256 && result.durationUs == attempt.source.durationUs && result.identityBasis == "client-attested" && result.availability == "relink-required", "Source registration receipt mismatch.")
        return result
    }
    /// The receipt is saved with the attempt; the upload ticket beside it (nil from a server
    /// before tickets) is not, and is meant only for this run's PUT.
    public func createProcessingCopy(_ attempt: TranscriptionAttempt) async throws -> (receipt: ProcessingCopyReceipt, uploadTicket: UploadTicket?) {
        guard let parent = attempt.assetId else { throw CoreError.invalid("Register the source first.") }
        let result: ProcessingCopyResponse = try await request(path: transcriptionPath(attempt.projectId, "local-sources", parent, "processing-copies"), body: identityBody(attempt, copy: true))
        try result.receipt.validate(parent: parent); return (result.receipt, result.uploadTicket)
    }
    /// `ticket` is the one `createProcessingCopy` answered in this run, if any; without it the
    /// upload relies on the bearer token alone.
    public func uploadProcessingCopy(_ attempt: TranscriptionAttempt, file: URL, ticket: UploadTicket? = nil) async throws {
        guard let copy = attempt.copy else { throw CoreError.invalid("Create a processing copy first.") }
        try attempt.requireUnexpired()
        let result: UploadResponse = try await request(path: transcriptionPath(attempt.projectId, "uploads", copy.copyAssetId, "bytes"), uploadFile: file, uploadTicket: ticket)
        try Contract.require(result.uploaded, "Upload receipt did not confirm bytes.")
    }
    public func finalizeProcessingCopy(_ attempt: TranscriptionAttempt) async throws {
        guard let copy = attempt.copy else { throw CoreError.invalid("Missing processing copy.") }
        let result: FinalizeResponse = try await request(path: transcriptionPath(attempt.projectId, "uploads", copy.copyAssetId, "finalize"), body: Data("{}".utf8))
        let u = result.upload
        try Contract.require(u.assetId == copy.copyAssetId && u.state == "ready" && u.sourceSha256 == attempt.source.sha256 && u.verifiedBytes == attempt.source.byteSize && u.durationUs == attempt.source.durationUs, "Finalized copy identity mismatch.")
    }
    public func submitTranscription(_ attempt: TranscriptionAttempt) async throws -> JobSubmissionResponse {
        guard let copy = attempt.copy else { throw CoreError.invalid("Missing processing copy.") }
        let body = try JSONSerialization.data(withJSONObject: ["requestKey": attempt.jobKey, "provider": attempt.provider.rawValue, "settings": ["language": attempt.language, "vocabulary": []]])
        let result: JobSubmissionResponse = try await request(path: transcriptionPath(attempt.projectId, "assets", copy.copyAssetId, "jobs"), body: body)
        try Contract.require(Contract.identifier(result.job.jobId) && Contract.identifier(result.job.requestId), "Invalid job receipt.")
        return result
    }
    public func transcriptionStatus(_ attempt: TranscriptionAttempt) async throws -> JobStatusResponse {
        guard let job = attempt.jobId else { throw CoreError.invalid("Missing job identity.") }
        let result: JobStatusResponse = try await request(path: transcriptionPath(attempt.projectId, "jobs", job))
        try Contract.require(result.job.jobId == job && result.job.assetId == attempt.copy?.copyAssetId && ["queued", "submitting", "submission_uncertain", "normalizing", "succeeded", "failed"].contains(result.job.state), "Job status identity or state mismatch.")
        return result
    }
}

/// Sequential write-ahead state machine. Replays JSON envelopes, never repeats a PUT.
@MainActor public enum TranscriptionRunner {
    /// `verify` checks the WAV is still the one the attempt attests: at the start, before the PUT, and before the
    /// transcript is taken. Nil (the default) hashes it here with `AudioService.verify` each time; a caller whose WAV
    /// is its own may hash it once, off the main actor (CutGoodSpeech's `CutGoodServerTranscriber`).
    public static func run(attempt initial: TranscriptionAttempt, file: URL, client: APIClient,
                           authorize: () throws -> Void,
                           save: (TranscriptionAttempt) throws -> Void,
                           progress: (String) -> Void,
                           wait: () async throws -> Void = { try await Task.sleep(for: .seconds(3)) },
                           verify: (@Sendable (LocalSource, URL) async throws -> Void)? = nil) async throws -> Transcript {
        var a = initial
        func checkpoint() throws { try Task.checkCancellation(); try authorize() }
        func checkFile() async throws {
            if let verify { try await verify(a.source, file) } else { try AudioService.verify(a.source, at: file) }
        }
        try checkpoint(); try a.validate(source: a.source)
        try await checkFile()
        try validateWAV(a.source, file: file)
        try save(a)
        // In memory only, for this run's PUT. A resumed attempt has none and uses its bearer token.
        var ticket: UploadTicket?
        if a.assetId == nil {
            progress("Registering the local WAV identity…")
            try checkpoint()
            a.assetId = try await client.registerSource(a).assetId
            try save(a)
        }
        if a.copy == nil {
            try checkpoint(); progress("Creating the consented temporary processing copy…")
            let created = try await client.createProcessingCopy(a)
            a.copy = created.receipt; ticket = created.uploadTicket
            try save(a)
        }
        if !a.finalized {
            try checkpoint(); try a.requireUnexpired()
            if !a.uploadAttempted {
                progress("Uploading the complete encoded WAV…")
                try await checkFile()
                try checkpoint()
                a.uploadAttempted = true; try save(a)
                do {
                    try await client.uploadProcessingCopy(a, file: file, ticket: ticket)
                } catch let refused as APIError where refused.status == 401 {
                    // The API refuses a credential in middleware, before the upload handler can
                    // claim the copy, so no bytes were taken and this attempt may PUT again. (Once
                    // a PUT is claimed the server refuses every later one with 409.)
                    a.uploadAttempted = false; try save(a)
                    throw refused
                }
            }
            try checkpoint(); progress("Verifying uploaded bytes against the original…")
            try await client.finalizeProcessingCopy(a)
            a.finalized = true; try save(a)
        }
        if a.jobId == nil {
            try checkpoint()
            // A lost job receipt must replay its key even after copy expiry: the server
            // checks the prior immutable request before source availability.
            if !a.jobSubmissionAttempted { try a.requireUnexpired() }
            a.jobSubmissionAttempted = true; try save(a)
            progress("Submitting the durable transcription request…")
            let response = try await client.submitTranscription(a)
            a.jobId = response.job.jobId; a.lastState = response.job.state; try save(a)
        }
        while true {
            try checkpoint()
            let response = try await client.transcriptionStatus(a)
            try checkpoint()
            let job = response.job
            a.lastState = job.state; try save(a)
            switch job.state {
            case "succeeded":
                guard let id = job.transcriptId else { throw CoreError.invalid("Completed job has no transcript identity.") }
                progress("Retrieving and verifying the transcript…")
                let transcript = try await client.transcript(projectId: a.projectId, transcriptId: id)
                try checkpoint(); try a.validateTranscript(transcript)
                try await checkFile()
                return transcript
            case "submission_uncertain":
                throw CoreError.invalid("Provider acceptance is uncertain (\(job.errorCode ?? "SUBMISSION_UNCERTAIN")). This job is retained. Resume checks its status only; provider reconciliation belongs to the account operator. No new billable request will be created.")
            case "failed":
                throw CoreError.invalid("Transcription failed (\(job.errorCode ?? "unknown")). Usage state: \(job.usageState). This attempt is retained for review; no automatic replacement is submitted.")
            default:
                if !response.execution.dispatchAvailable && job.state == "queued" {
                    throw CoreError.invalid("The job is durably queued but dispatch is unavailable. Resume this saved job after the operator restores execution.")
                }
                progress("Transcription: \(job.state) · usage \(job.usageState). Stop waiting preserves the server job.")
                try await wait()
            }
        }
    }
    nonisolated public static func validateWAV(_ source: LocalSource, file: URL) throws {
        try Contract.require(source.video == nil, VideoService.transcriptionUnsupported)
        try Contract.require(["wav", "wave"].contains(file.pathExtension.lowercased()), "Transcription currently requires a complete WAV original. Import a separately created WAV as a new take; this app never silently transcodes or changes source identity.")
        try Contract.require(source.byteSize <= 100 * 1024 * 1024 && source.durationUs <= 14_400_000_000, "Processing supports WAV files up to 100 MiB and four hours.")
        let handle = try FileHandle(forReadingFrom: file); defer { try? handle.close() }
        let header = try handle.read(upToCount: 12) ?? Data()
        try Contract.require(header.count == 12 && String(data: header.prefix(4), encoding: .ascii) == "RIFF" && String(data: header.suffix(4), encoding: .ascii) == "WAVE", "Only complete RIFF/WAVE originals are supported by this processing gate.")
    }
}
