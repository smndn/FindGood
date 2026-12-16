import Foundation
import FindGoodKit

/// `findgood serve`, `findgood mcp`, `findgood tokens`, `findgood pair-code` and `findgood vault-index-arrivals`: the
/// home base service (docs/API.md). `serve` runs through `HomeBase`, as the app's home base mode does.
enum VaultCommands {
    static let names: Set<String> = ["serve", "mcp", "tokens", "pair-code", "vault-index-arrivals"]

    static let usage = """
    The home base (docs/API.md):
      findgood serve [--library <folder>]... [--port 7788] [--listen local|lan|all] [--name "Studio"] [--state <folder>]
                     [--master <RawFootage folder>] [--drive <remote:folder>] [--settings]
          Answer the vault's HTTP API and MCP (POST /mcp), as the app's home base mode does. Without --library: the B-roll
          and Overlay libraries chosen in FindGood. --listen local (the default) is this Mac only; lan lets in the local
          network and Tailscale; all, anyone. --master takes trip uploads into that folder (arrival receipts, Safe to
          clear); --drive serves that Google Drive mirror's backup. --settings uses Settings › Home base instead.
      findgood vault-index-arrivals --library <folder> [--state <folder>] [--no-transcripts]
          The free pass (no AI) over just the videos the base filed from trip uploads, then each new clip gets the
          verified master copy its arrival receipt proved.
      findgood mcp [--library <folder>]... [--state <folder>]
          MCP over stdio for an agent: claude mcp add findgood -- findgood mcp
          Talks to a base with FINDGOOD_URL and FINDGOOD_TOKEN set, else reads the libraries here (--library, or FindGood's).
      findgood tokens add --name "CutGood on the Air" --scopes read,preview,original [--kind app|device]
      findgood tokens list
      findgood tokens revoke <id or name>
      findgood tokens rebind <id or name> [--location <loc_…>] [--device <dev_…|any>]
          A paired device keeps to the mirror drive and the Mac id it first synced with; this ties it to another
          drive (or, without --location, lets it take the next one it syncs with), and with --device to another Mac
          id (any: the next one it sends a journal for).
          Scopes: read, preview, original, intake, suggest, mirror, admin. The token is shown once; only its hash is kept.
          mirror (a FindGood Mac syncing its mirror drive: it decides ratings, reviews and tags) is for Simon's own Macs.
      findgood pair-code --for mac|app [--scopes read,preview] [--name "iPad"]
          A 6-digit code, good for 10 minutes and one use, that a device trades for a token (POST /v1/pair). The code
          decides the token's kind: --for mac (another Mac with FindGood: a device token that signs, and mirror when
          the scopes include it and the Mac asks) or --for app (CutGood, PilotGood, an agent: an app token, never mirror).
          Pairing goes only over Tailscale (this Mac's Tailscale address, printed with the code) or on this Mac itself.
    """

    static func run(_ command: String, _ arguments: [String]) async -> Int32 {
        var args = arguments
        func option(_ name: String) -> String? {
            guard let at = args.firstIndex(of: name), at + 1 < args.count else { return nil }
            let value = args[at + 1]
            args.removeSubrange(at...at + 1)
            return value
        }
        func options(_ name: String) -> [String] {
            var values: [String] = []
            while let value = option(name) { values.append(value) }
            return values
        }
        let tokens = VaultTokens(url: option("--tokens").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? VaultTokens.defaultURL)
        do {
            switch command {
            case "serve":
                // The fixed folder (settings, the base's identity); the base itself moves its work to the chosen
                // "Base state folder", as the app does.
                let state = option("--state").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) } ?? VaultServer.defaultStateFolder
                let saved = HomeBaseSettings.load(from: state.appendingPathComponent("settings.json"))
                var settings: HomeBaseSettings
                if args.contains("--settings") {
                    args.removeAll { $0 == "--settings" }
                    settings = saved
                    settings.isOn = true
                } else {
                    let libraries = try libraries(options("--library"))
                    guard let port = UInt16(option("--port") ?? "7788") else { return fail(command, "--port is a number from 1 to 65535.") }
                    let listen = option("--listen") ?? "local"
                    guard VaultServer.Configuration.Listen(rawValue: listen) != nil else { return fail(command, "--listen is local, lan or all.") }
                    settings = HomeBaseSettings(isOn: true, port: port, listen: listen, libraryFolders: libraries.map(\.root.path),
                                                masterRoot: option("--master").map { ($0 as NSString).expandingTildeInPath }, driveRemote: option("--drive"))
                    settings.stateFolder = saved.stateFolder
                }
                let base = HomeBase(stateFolder: state, tokens: tokens, name: option("--name") ?? Host.current().localizedName ?? "FindGood base")
                let status = try await base.start(settings)
                print("FindGood base “\(base.name)” on port \(status.port.map(String.init) ?? "?")" + (settings.listen == "local" ? " (this Mac only)" : ""))
                for address in status.addresses { print("  \(address)") }
                for path in settings.libraryFolders {
                    let library = Library(root: URL(fileURLWithPath: path, isDirectory: true))
                    print("  \(library.info()?.kind.title ?? "?"): \(library.root.path)")
                }
                if let master = settings.masterRoot { print("  Trips filed into \(master)") }
                if let remote = settings.driveRemote { print("  Backed up to \(remote)") }
                if let problem = status.problem { print("  \(problem)") }
                if tokens.list().isEmpty { print("No tokens yet: findgood tokens add --name <device> --scopes read,preview") }
                print("Ctrl-C stops it.")
                await waitForStop { Task { await base.stop() } }
                return 0

            case "vault-index-arrivals":
                guard let path = option("--library") else { return fail(command, "Say which library: --library <folder>.") }
                let library = try libraries([path])[0]
                let state = HomeBaseSettings.workingStateFolder(explicit: option("--state"))
                let list = ArrivalIndexList(stateFolder: state)
                var pipeline = Pipeline.Options()
                if args.contains("--no-transcripts") { pipeline.transcribe = false }
                let waiting = library.info()?.id.map { list.items(libraryId: $0).count } ?? 0
                guard waiting > 0 else { print("Nothing waiting: every video that arrived has been looked at."); return 0 }
                print("\(waiting) video\(waiting == 1 ? "" : "s") from trip uploads: the free pass (camera, place, sun, speech, sheets; no AI).")
                setvbuf(stdout, nil, _IOLBF, 0)
                let done = try await ArrivalIndexing.run(library: library, list: list, options: pipeline) { event in
                    if case .finished(let record, _, let index, let total) = event { print("[\(index)/\(total)] \(record.source.relativePath)") }
                    if case .failed(let file, let reason, let index, let total) = event { print("[\(index)/\(total)] FAILED \(file.source.relativePath): \(reason)") }
                }
                print("Done: \(done.clips) clip\(done.clips == 1 ? "" : "s") from \(done.files) file\(done.files == 1 ? "" : "s"); \(done.located) got their verified master copy.")
                return 0

            case "mcp":
                let mcp: VaultMCP
                let paths = options("--library")
                if paths.isEmpty, let client = VaultClient.fromEnvironment() {
                    mcp = VaultMCP(calls: client, localFiles: true)
                } else {
                    let libraries = try libraries(paths)
                    let state = option("--state").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
                        ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FindGood/MCP", isDirectory: true)
                    let service = VaultService(configuration: VaultServer.Configuration(libraries: libraries, stateFolder: state, tokens: tokens))
                    mcp = VaultMCP(calls: service, localFiles: true)
                }
                // stdout is the protocol: only answers go there.
                await mcp.serve(input: .standardInput, output: .standardOutput)
                return 0

            case "tokens":
                guard let action = args.first else { print(usage); return 1 }
                args.removeFirst()
                switch action {
                case "add":
                    guard let name = option("--name") else { return fail(command, "Give the token a name: --name \"CutGood on the Air\".") }
                    guard let scopes = VaultScope.parse(option("--scopes") ?? "read") else {
                        return fail(command, "Scopes are read, preview, original, intake, suggest, mirror and admin, with commas between.")
                    }
                    guard let kind = VaultTokens.Kind(rawValue: option("--kind") ?? "app") else {
                        return fail(command, "A token's kind is app (it may also be sent as Bearer) or device (it must sign every request).")
                    }
                    let (secret, token) = try tokens.add(name: name, scopes: scopes, kind: kind)
                    print("\(token.id) “\(token.name)” (\(kind.rawValue)): \(token.scopes.map(\.rawValue).joined(separator: ", "))")
                    print(secret)
                    print("Shown once: keep it in the app or device it's for."
                          + (kind == .app ? " It works as Bearer, so send it only over Tailscale or this Mac; signing (docs/API.md) is better." : " Sign every request with it (docs/API.md)."))
                case "list":
                    let list = tokens.list()
                    if list.isEmpty { print("No tokens.") }
                    let formatter = ISO8601DateFormatter()
                    for token in list {
                        print("\(token.id)  \(token.name)  \(token.effectiveKind.rawValue)  [\(token.scopes.map(\.rawValue).joined(separator: ","))]  made \(formatter.string(from: token.created))"
                              + (token.lastUsed.map { "  last used \(formatter.string(from: $0))" } ?? "")
                              + (token.locationId.map { "  drive \($0)" } ?? "")
                              + (token.deviceId.map { "  Mac \($0)" } ?? "")
                              + (token.isLegacy ? "  legacy: from before signing, refused on every call; pair that Mac again (over Tailscale)" : ""))
                    }
                case "revoke":
                    guard let which = args.first else { return fail(command, "Say which token: its id or name.") }
                    let removed = try tokens.revoke(which)
                    print(removed == 0 ? "No token “\(which)”." : "Revoked \(removed) token\(removed == 1 ? "" : "s").")
                    return removed == 0 ? 1 : 0
                case "rebind":
                    let location = option("--location")
                    guard let which = args.first else { return fail(command, "Say which token: its id or name.") }
                    if let device = option("--device") {
                        let mac = device == "any" ? nil : device
                        let changed = try tokens.rebindDevice(which, to: mac)
                        print(changed == 0 ? "No token “\(which)”." : mac.map { "Speaks for the Mac \($0)." } ?? "Freed: it takes the next Mac id it sends a journal for.")
                        if changed == 0 || location == nil { return changed == 0 ? 1 : 0 }
                    }
                    let changed = try tokens.rebind(which, to: location)
                    print(changed == 0 ? "No token “\(which)”." : location.map { "Tied to \($0)." } ?? "Freed: it takes the next drive it syncs with.")
                    return changed == 0 ? 1 : 0
                default:
                    print(usage); return 1
                }
                return 0

            case "pair-code":
                guard let scopes = VaultScope.parse(option("--scopes") ?? "read,preview") else {
                    return fail(command, "Scopes are read, preview, original, intake, suggest, mirror and admin, with commas between.")
                }
                let kind: VaultTokens.Kind
                switch option("--for")?.lowercased() {
                case "mac": kind = .device
                case "app": kind = .app
                default: return fail(command, "Say who the code is for: --for mac (another Mac with FindGood) or --for app (CutGood, PilotGood, an agent).")
                }
                let code = try tokens.makePairCode(name: option("--name") ?? "Paired device", scopes: scopes, kind: kind)
                let given = kind == .app ? scopes.filter { $0 != .mirror } : scopes
                print("\(code.prefix(3)) \(code.suffix(3))")
                print("Good for 10 minutes, once, for \(kind == .app ? "an app" : "a Mac with FindGood"): \(given.map(\.rawValue).joined(separator: ", ")).")
                // Pairing is taken only over Tailscale or on this Mac itself (VaultPairingChannel).
                if let address = HomeBase.pairingHost(addresses: []) {
                    print("Pair over Tailscale at \(address) (or on this Mac at 127.0.0.1).")
                } else {
                    print("Tailscale isn't running on this Mac, so only an app on this Mac can use it (at 127.0.0.1). Turn on Tailscale to pair another device.")
                }
                return 0

            default:
                print(usage); return 1
            }
        } catch {
            return fail(command, (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    /// The folders given, else the B-roll and Overlay libraries chosen in FindGood.
    static func libraries(_ paths: [String]) throws -> [Library] {
        var folders = paths
        if folders.isEmpty {
            let defaults = UserDefaults(suiteName: "org.cutgood.findgood")
            folders = ["library", "overlay"].compactMap { defaults?.string(forKey: $0) }
        }
        guard !folders.isEmpty else { throw VaultError.badRequest("No libraries: give --library <folder> (as many as you like).") }
        return try folders.map { path in
            let library = Library(root: URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true))
            guard library.info() != nil else { throw VaultError.notFound("\(library.root.path) is not a FindGood library. Is the drive connected?") }
            return library
        }
    }

    /// Until Ctrl-C or a kill; then `stop` and return.
    static func waitForStop(_ stop: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = StopOnce(continuation)
            for signo in [SIGINT, SIGTERM] {
                signal(signo, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: signo, queue: .main)
                source.setEventHandler { stop(); once.fire() }
                source.resume()
                StopOnce.sources.append(source)
            }
        }
    }

    static func fail(_ command: String, _ words: String) -> Int32 {
        FileHandle.standardError.write(Data("findgood \(command): \(words)\n".utf8))
        return 1
    }
}

final class StopOnce: @unchecked Sendable {
    nonisolated(unsafe) static var sources: [DispatchSourceSignal] = []
    private var continuation: CheckedContinuation<Void, Never>?
    private let lock = NSLock()
    init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }
    func fire() {
        let pending = lock.withLock { () -> CheckedContinuation<Void, Never>? in defer { continuation = nil }; return continuation }
        pending?.resume()
    }
}
