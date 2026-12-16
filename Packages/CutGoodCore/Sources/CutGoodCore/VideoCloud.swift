import Foundation

/// Local video and immutable audio have distinct identities. Lineage is a client
/// declaration compatible with iPhone v1, not server verification of derivation.
public struct VideoCloudState: Codable, Equatable, Sendable {
    public var audio: LocalSource
    public var link: VideoAudioLink
    public var userId: String
    public var organizationId: String
    public var projectId: String
    public var mediaMode: String
    public var temporary: TranscriptionAttempt?
    public var retained: OriginalAudioAttempt?
    public var transcript: Transcript?
    public var reopenedAssetId: String?
    public var assetId: String? { transcript?.assetId ?? temporary?.assetId ?? retained?.assetID ?? reopenedAssetId }
    public var hasAttempt: Bool { temporary != nil || retained != nil }
    public func validate(video: LocalSource) throws {
        try Contract.require(video.video != nil && video.sha256 == link.videoSHA256 && video.durationUs == link.videoDurationUs, "Original video lineage mismatch.")
        try link.validate(audio: audio)
        try LocalProject(name: "Retained WAV", source: audio).validate()
        try Contract.require([userId, organizationId, projectId].allSatisfy(Contract.identifier) && ["local", "cloud"].contains(mediaMode), "Invalid video cloud context.")
        if let reopenedAssetId { try Contract.require(Contract.identifier(reopenedAssetId) && !hasAttempt && (transcript == nil || transcript?.assetId == reopenedAssetId), "Invalid reopened source identity.") }
        try Contract.require(temporary == nil || retained == nil, "Conflicting audio storage attempts.")
        if let temporary {
            try temporary.validate(source: audio)
            try Contract.require(mediaMode == "local" && temporary.userId == userId && temporary.organizationId == organizationId && temporary.projectId == projectId, "Temporary audio context mismatch.")
        }
        if let retained {
            try retained.validate()
            try Contract.require(mediaMode == "cloud" && retained.source == audio, "Retained audio identity mismatch.")
        }
        if let transcript {
            try transcript.validate(source: audio)
            try Contract.require(transcript.projectId == projectId, "Video transcript project mismatch.")
            if let temporary { try temporary.validateTranscript(transcript) }
            if let retained { try Contract.require(transcript.assetId == retained.assetID && transcript.jobId == retained.jobID, "Retained transcript receipt mismatch.") }
        }
    }
}
