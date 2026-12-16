import Foundation
import CutGoodCore

public struct ShotMedia: Sendable {
    public var durationSeconds: Double
    public var width: Int
    public var height: Int
    public init(durationSeconds: Double, width: Int, height: Int) {
        self.durationSeconds = durationSeconds; self.width = width; self.height = height
    }
}

/// The app supplies its model route; the shared indexer owns prompts and decoding.
public protocol ShotAI: Sendable {
    var modelLabel: String { get }
    func perform<Output: Sendable>(_ task: CodexTask<Output>) async throws -> (Output, ShotUsage)
}
public struct ShotUsage: Sendable {
    public var tokens: Int?
    public var costUSD: Double?
    public init(tokens: Int? = nil, costUSD: Double? = nil) { self.tokens = tokens; self.costUSD = costUSD }
}
public struct ShotError: Error, LocalizedError {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
