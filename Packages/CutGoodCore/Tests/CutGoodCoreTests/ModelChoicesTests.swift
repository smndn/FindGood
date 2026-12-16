import XCTest
@testable import CutGoodCore

/// Every job's choice in both apps: the efforts a model takes, Claude Code's own model list on disk, the
/// runner's list built the same way, the runner roles that follow the beat maker, this Mac's job roles and
/// FindGood's jobs read from one place.
final class ModelChoicesTests: XCTestCase {
    private var folder: URL!
    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("model-choices-\(UUID().uuidString)", isDirectory: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    /// Claude Code's model list as it keeps it (`~/.claude/cache/model-catalog/<org>-cc.json`), cut down.
    private func catalogJSON(fetched: Double, surface: String = "cc", main: String = "claude-opus-5-5") -> String {
        """
        {"version":2,"fetchedAt":\(fetched),"staleAt":\(fetched + 3_600_000),"catalog":{"surface":"\(surface)","config":{"id":"\(surface)","models":[
          {"id":"claude-opus-4-8","name":"Opus 4.8","section":"overflow","thinking":{"type":"effort","effort_options":[{"id":"low"},{"id":"high","badge":{"message":"Default"}},{"id":"max"}]}},
          {"id":"\(main)","name":"Opus 5.5","section":"main","thinking":{"type":"effort","effort_options":[{"id":"low","name":"Low"},{"id":"medium","name":"Medium","badge":{"message":"Recommended"}},{"id":"high"},{"id":"xhigh","name":"Extra"},{"id":"max"}]}},
          {"id":"claude-haiku-4-5-20251001","name":"Haiku 4.5","section":"main","thinking":{"type":"none"}},
          {"id":"claude-fable-5-1[1m]","name":"Fable 5.1 1M","section":"main","thinking":{"type":"effort"}}
        ]}}}
        """
    }

    func testClaudeCodesOwnModelListIsRead() throws {
        let catalog = try XCTUnwrap(CLIModelCatalog.parseClaudeCatalog(Data(catalogJSON(fetched: 1_791_132_098_980).utf8)))
        XCTAssertEqual(catalog.models.map(\.id), ["claude-opus-5-5", "claude-haiku-4-5-20251001", "claude-opus-4-8"],
                       "its main models first, then the older ones; an id the CLI can't take is left out")
        XCTAssertEqual(catalog.models[0].name, "Opus 5.5")
        XCTAssertEqual(catalog.models[0].efforts, [.low, .medium, .high, .xhigh, .max])
        XCTAssertEqual(catalog.models[0].defaultEffort, .medium, "the recommended effort")
        XCTAssertEqual(catalog.models[1].efforts, [], "Haiku takes no effort")
        XCTAssertEqual(catalog.surface, "cc")
        XCTAssertEqual(catalog.fetched, Date(timeIntervalSince1970: 1_791_132_098.98))
        XCTAssertNil(CLIModelCatalog.parseClaudeCatalog(Data("{}".utf8)))
    }

    func testTheNewestOfClaudeCodesOwnListsIsUsed() throws {
        let directory = folder.appendingPathComponent("cache/model-catalog", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try catalogJSON(fetched: 1_000, main: "claude-opus-5-1").write(to: directory.appendingPathComponent("old-cc.json"), atomically: true, encoding: .utf8)
        try catalogJSON(fetched: 3_000, surface: "ccd", main: "claude-opus-9").write(to: directory.appendingPathComponent("desk-ccd.json"), atomically: true, encoding: .utf8)
        try catalogJSON(fetched: 2_000, main: "claude-opus-5-5").write(to: directory.appendingPathComponent("new-cc.json"), atomically: true, encoding: .utf8)
        try "{".write(to: directory.appendingPathComponent("published-floor.json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(CLIModelCatalog.readClaudeCatalog(in: folder)?.models.first?.id, "claude-opus-5-5", "Claude Code's own (cc), the newest")
        XCTAssertNil(CLIModelCatalog.readClaudeCatalog(in: folder.appendingPathComponent("nowhere")))
        XCTAssertEqual(CLIModelCatalog.claudeFolder(environment: ["CLAUDE_CONFIG_DIR": "/tmp/cc"]).path, "/tmp/cc")
        XCTAssertTrue(CLIModelCatalog.claudeFolder(environment: [:]).path.hasSuffix("/.claude"))
    }

    func testClaudeCodesListComesFromItsOwnListThenAliasesAndSaysWhere() throws {
        let catalog = try XCTUnwrap(CLIModelCatalog.parseClaudeCatalog(Data(catalogJSON(fetched: 1_000).utf8)))
        let aliases = ["opus", "sonnet", "nova"].map { CLIModel(id: $0, name: $0.capitalized, efforts: CLIModelCatalog.claudeEfforts) }
        let now = Date(timeIntervalSince1970: 1_000_000)
        let live = CLIModelStore.list(.claudeCode, listed: aliases, catalog: catalog, now: now)
        XCTAssertEqual(live.models.map(\.id), ["claude-opus-5-5", "claude-haiku-4-5-20251001", "claude-opus-4-8", "sonnet", "nova"],
                       "an alias only for a family the list doesn't name")
        XCTAssertEqual(live.describe(now: now), "From Claude Code’s own model list, refreshed just now")
        let help = CLIModelStore.list(.claudeCode, listed: aliases, now: now)
        XCTAssertEqual(help.models.map(\.id), CLIModelStore.builtIn(.claudeCode).map(\.id) + ["nova"], "the built-in named versions are the last resort")
        XCTAssertEqual(help.describe(now: now), "From Claude Code’s help (aliases only; the named versions are built in), refreshed just now")
        XCTAssertEqual(CLIModelStore.list(.claudeCode, listed: [], catalog: catalog, now: now).source, .cli, "its own list alone is enough")
        XCTAssertEqual(CLIModelStore.list(.claudeCode, listed: nil, catalog: catalog, now: now).source, .builtIn, "not installed: built in")
        XCTAssertEqual(CLIModelStore.list(.codex, listed: [], catalog: catalog, now: now).source, .builtIn, "Codex never takes Claude's list")
    }

    func testAnOlderBuildReadsTheSharedFileWithTheNewOrigin() throws {
        let file = folder.appendingPathComponent("cli-models.json")
        let lists: [VisionCLI: CLIModelList] = [.claudeCode: CLIModelStore.list(.claudeCode, listed: [], catalog: ClaudeCatalog(models: CLIModelStore.builtIn(.claudeCode)))]
        CLIModelStore.save(lists, to: file)
        struct Older: Decodable { var cli: VisionCLI; var models: [CLIModel]; var source: String; var refreshed: Date; var problem: String? }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode([Older].self, from: Data(contentsOf: file)).first?.source, "cli", "the origin is extra; the source stays one an older build knows")
        XCTAssertEqual(CLIModelStore.load(from: file)[.claudeCode]?.origin, CLIModelStore.claudeCatalogOrigin)
    }

    func testTheEffortIsKeptToWhatTheModelTakes() {
        let list = CLIModelStore.list(.claudeCode, listed: [], catalog: ClaudeCatalog(models: [
            CLIModel(id: "claude-opus-5-5", name: "Opus 5.5", efforts: [.low, .medium, .high, .xhigh, .max], defaultEffort: .medium),
            CLIModel(id: "claude-opus-4-6", name: "Opus 4.6", efforts: [.low, .medium, .high, .max], defaultEffort: .high),
            CLIModel(id: "claude-haiku-4-5-20251001", name: "Haiku 4.5", efforts: [])]))
        let xhigh = ModelChoice(.claudeCode, "claude-opus-5-5", .xhigh)
        XCTAssertEqual(xhigh.choosing(model: "claude-opus-4-6", in: list, defaultEffort: false).effort, .high, "not taken: the model's recommended effort")
        XCTAssertNil(xhigh.choosing(model: "claude-opus-4-6", in: list, defaultEffort: true).effort, "not taken: the CLI's own when that's allowed")
        XCTAssertEqual(ModelChoice(.claudeCode, "claude-opus-5-5", .max).choosing(model: "claude-opus-4-6", in: list, defaultEffort: true).effort, .max, "taken: kept")
        XCTAssertNil(xhigh.choosing(model: "claude-haiku-4-5-20251001", in: list, defaultEffort: false).effort, "Haiku takes none")
        XCTAssertNil(ModelChoice(.claudeCode, "", nil).choosing(model: "claude-opus-5-5", in: list, defaultEffort: true).effort, "none chosen stays none")
        XCTAssertEqual(ModelChoice.efforts(.codex, model: "gpt-unknown", in: nil), [.low, .medium, .high, .xhigh], "Codex's usual efforts have no max, in every picker")
        XCTAssertEqual(CLIModelStore.usualEfforts(.claudeCode), CLIModelCatalog.claudeEfforts)
        XCTAssertEqual(RunnerChoice.codexEfforts, ["low", "medium", "high", "xhigh"])
    }
}
