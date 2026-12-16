import Foundation

// AI edit proposals and their review. The proposals come from the Good Junk runner
// (RunnerAIEdit.swift); the CutGood API's cloud AI edit service is gone.

public struct ScriptAICut: Codable, Equatable, Sendable {
    public let startWordId: String
    public let endWordId: String
    public let reason: String
    enum CodingKeys: String, CodingKey { case startWordId, endWordId, reason }
    public init(from decoder: Decoder) throws {
        try Contract.keys(decoder, allowed: ["startWordId", "endWordId", "reason"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startWordId = try c.decode(String.self, forKey: .startWordId)
        endWordId = try c.decode(String.self, forKey: .endWordId); reason = try c.decode(String.self, forKey: .reason)
    }
}
public struct ScriptAISuggestions: Codable, Equatable, Sendable {
    public let schemaVersion: String
    public let cuts: [ScriptAICut]
    enum CodingKeys: String, CodingKey { case schemaVersion, cuts }
    public init(from decoder: Decoder) throws {
        try Contract.keys(decoder, allowed: ["schemaVersion", "cuts"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(String.self, forKey: .schemaVersion); cuts = try c.decode([ScriptAICut].self, forKey: .cuts)
    }
}
