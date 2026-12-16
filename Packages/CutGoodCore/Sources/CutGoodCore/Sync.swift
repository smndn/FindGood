import Foundation
import CryptoKit

/// Immutable write-ahead snapshot. Never infer a new request key from a timeout.
public struct EditSaveAttempt: Codable, Equatable, Sendable {
    public let userId: String
    public let organizationId: String
    public let projectId: String
    public let requestKey: String
    public let editId: String?
    public let expectedRevision: Int64
    public let title: String
    public let document: EditDocument
    public var conflictCode: String?
    public func validate() throws {
        try Contract.require([userId, organizationId, projectId, requestKey].allSatisfy(Contract.identifier), "Invalid saved synchronization context.")
        try Contract.require((editId == nil && expectedRevision == 0) || (editId.map(Contract.identifier) == true && expectedRevision > 0 && expectedRevision < Contract.maxSafeInteger), "Invalid saved edit revision.")
        try Contract.require(!title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.utf16.count <= 160, "Edit title must be 1–160 characters.")
        try document.validate()
    }
}
public struct EditSyncState: Codable, Equatable, Sendable {
    public var pending: EditSaveAttempt?
    public var savedDocument: EditDocument?
    /// Explicit conflict forks preserve the rejected envelope for review.
    public var conflicts: [EditSaveAttempt] = []
}

extension RemoteSource {
    public func validateOriginal() throws {
        try Contract.require(Contract.identifier(id) && Contract.hash(sourceSha256) && assetRole == "source" && deviceVerification == "required", "This record is not an original audio source.")
        try Contract.require(byteSize.map { $0 > 0 && $0 <= AudioService.maximumBytes } == true && durationUs.map { $0 > 0 && $0 <= AudioService.maximumDurationUs } == true && sampleRateHz.map { $0 > 0 && $0 <= 768_000 } == true && channels.map { $0 > 0 && $0 <= 2 } == true, "Original lacks supported complete audio measurements (mono/stereo required).")
        try Contract.require(["local", "cloud"].contains(mediaMode) && ["client-attested", "server-verified"].contains(identityBasis ?? ""), "Unsupported original identity basis.")
    }
}
