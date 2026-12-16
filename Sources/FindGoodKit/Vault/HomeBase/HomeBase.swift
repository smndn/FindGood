import Foundation

// STUB for the app integration (branch vault-wire-app). The backend integrator's HomeBase.swift replaces this file at
// merge, with exactly this API. Here: settings load and save for real; `start` throws "Not connected yet", and there's
// no backup or receiver until the real one lands.

/// The home base switch and what it serves, kept in `Application Support/FindGood/HomeBase/settings.json`.
public struct HomeBaseSettings: Codable, Equatable, Sendable {
    public var isOn: Bool
    public var port: UInt16            // default 7788
    public var listen: String          // "local" | "lan" | "all", default "lan"
    public var libraryFolders: [String]
    public var masterRoot: String?     // RawFootage folder trips are filed into
    public var driveRemote: String?    // e.g. "gdrive:FlightFormula/RawFootage"

    public init(isOn: Bool = false, port: UInt16 = 7788, listen: String = "lan", libraryFolders: [String] = [], masterRoot: String? = nil, driveRemote: String? = nil) {
        self.isOn = isOn; self.port = port; self.listen = listen; self.libraryFolders = libraryFolders
        self.masterRoot = masterRoot; self.driveRemote = driveRemote
    }

    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FindGood", isDirectory: true).appendingPathComponent("HomeBase", isDirectory: true)
            .appendingPathComponent("settings.json")
    }

    /// The saved settings, else the defaults (off).
    public static func load() -> HomeBaseSettings {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(HomeBaseSettings.self, from: $0) } ?? HomeBaseSettings()
    }

    public func save() throws {
        try FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: Self.url, options: .atomic)
    }
}

public struct HomeBaseStatus: Equatable, Sendable {
    public var running: Bool
    public var port: UInt16?
    public var addresses: [String]
    public var problem: String?
    public init(running: Bool, port: UInt16? = nil, addresses: [String] = [], problem: String? = nil) {
        self.running = running; self.port = port; self.addresses = addresses; self.problem = problem
    }
}

public actor HomeBase {
    public static let shared = HomeBase()
    public nonisolated let tokens: VaultTokens
    private var current = HomeBaseStatus(running: false)

    init(tokens: VaultTokens = VaultTokens(url: VaultTokens.defaultURL)) { self.tokens = tokens }

    public func start(_ settings: HomeBaseSettings) async throws -> HomeBaseStatus {
        current = HomeBaseStatus(running: false, port: settings.port, problem: "Not connected yet")
        throw FindGoodError.invalid("Not connected yet")
    }

    public func stop() async { current = HomeBaseStatus(running: false) }
    public func status() -> HomeBaseStatus { current }
    public func backup() -> DriveBackup? { nil }
    public func receiver() -> IngestReceiver? { nil }
}
