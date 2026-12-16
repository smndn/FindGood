import Foundation

public struct OriginalUploadReceipt: Codable, Equatable, Sendable {
    public struct Policy: Codable, Equatable, Sendable {
        public let mediaMode: String
        public let originalRetainedInCloud: Bool
        public let temporaryProcessingCopy: Bool
        public let cleanup: String
    }
    public let assetId: String
    public let state: String
    public let policy: Policy
}
public struct OriginalAudioAttempt: Codable, Equatable, Sendable {
    public let source: LocalSource
    public let storageConsentAt: Date?
    public let reusedRemoteSource: RemoteSource?
    public var intentAttempted = false
    public var upload: OriginalUploadReceipt?
    public var uploadAttempted = false
    public var finalized = false
    public var processingConsentAt: Date?
    public var language = "en"
    public var jobKey = UUID().uuidString
    public var jobSubmissionAttempted = false
    public var jobID: String?
    public var lastState: String?
    public var assetID: String? { upload?.assetId ?? reusedRemoteSource?.id }
    public func validate() throws {
        try Contract.require(source.video == nil && Contract.identifier(jobKey) && (storageConsentAt.map { $0.timeIntervalSince1970.isFinite && $0.timeIntervalSince1970 > 0 } == true || reusedRemoteSource != nil) && (!uploadAttempted || upload != nil) && (!finalized || uploadAttempted || reusedRemoteSource != nil) && (!jobSubmissionAttempted || (finalized && processingConsentAt != nil)) && (jobID == nil || jobSubmissionAttempted), "Invalid cloud audio attempt.")
        if let consent = processingConsentAt { try Contract.require(consent.timeIntervalSince1970.isFinite && consent.timeIntervalSince1970 > 0, "Invalid processing consent timestamp.") }
        if let remote = reusedRemoteSource {
            try remote.validateOriginal()
            try Contract.require(storageConsentAt == nil && upload == nil && !intentAttempted && !uploadAttempted && remote.mediaMode == "cloud" && remote.identityBasis == "server-verified" && remote.availability == "authenticated-cloud" && remote.sourceSha256 == source.sha256 && remote.durationUs == source.durationUs && remote.byteSize == source.byteSize && remote.sampleRateHz == source.sampleRateHz && remote.channels == Int(source.channels), "Reused cloud original identity mismatch.")
        }
        if let upload {
            try Contract.require(Contract.identifier(upload.assetId) && upload.state == "pending" && upload.policy.mediaMode == "cloud" && upload.policy.originalRetainedInCloud && !upload.policy.temporaryProcessingCopy && upload.policy.cleanup == "retained-until-explicit-delete", "Cloud audio retention receipt mismatch.")
        }
    }
}
