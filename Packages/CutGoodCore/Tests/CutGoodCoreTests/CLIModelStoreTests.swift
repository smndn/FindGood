import XCTest
@testable import CutGoodCore

final class CLIModelStoreTests: XCTestCase {
    private var file: URL!
    override func setUp() {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("cli-models-\(UUID().uuidString)/cli-models.json")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

    func testCodexsOwnListWinsWithItsNamesAndDefaultEffort() {
        let listed = [CLIModel(id: "gpt-7-nova", name: "GPT-7-Nova", efforts: [.low, .medium, .high, .ultra], defaultEffort: .high)]
        let list = CLIModelStore.list(.codex, listed: listed, now: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(list.source, .cli)
        XCTAssertEqual(list.models, listed, "a new model, with the CLI's own name and default effort")
    }

    func testClaudeCodesNamedVersionsComeFirstThenAnAliasForAFamilyNotNamed() {
        let aliases = ["fable", "opus", "sonnet", "nova"].map { CLIModel(id: $0, name: $0.capitalized, efforts: CLIModelCatalog.claudeEfforts) }
        let list = CLIModelStore.list(.claudeCode, listed: aliases)
        XCTAssertEqual(list.source, .cli)
        XCTAssertEqual(list.models.map(\.id), CLIModelStore.builtIn(.claudeCode).map(\.id) + ["nova"])
    }

    func testACLIThatIsMissingOrSilentGetsTheBuiltInListAndSaysSo() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let silent = CLIModelStore.list(.codex, listed: [], now: now)
        XCTAssertEqual(silent.source, .builtIn)
        XCTAssertEqual(silent.models, CLIModelStore.builtIn(.codex))
        XCTAssertEqual(silent.describe(now: now), "Built-in list; Codex didn’t answer")
        let missing = CLIModelStore.list(.claudeCode, listed: nil, now: now)
        XCTAssertEqual(missing.describe(now: now), "Built-in list; Claude Code isn’t installed on this Mac")
        let asked = CLIModelStore.list(.codex, listed: CLIModelStore.builtIn(.codex), now: now)
        XCTAssertEqual(asked.describe(now: now.addingTimeInterval(2 * 3600 + 5)), "From Codex, refreshed 2 h ago")
    }

    func testTheCacheRoundTripsAndNothingSavedIsTheBuiltInListNotYetAsked() {
        XCTAssertTrue(CLIModelStore.load(from: file).isEmpty)
        let fresh = CLIModelStore.current(from: file)
        XCTAssertEqual(fresh[.codex]?.source, .builtIn)
        XCTAssertEqual(fresh[.codex]?.describe(), "Built-in list; Codex hasn’t been asked yet")
        XCTAssertTrue(CLIModelStore.needsRefresh(fresh))

        let when = Date(timeIntervalSince1970: 1_800_000_000)
        let listed = [CLIModel(id: "gpt-6.1-sol", name: "GPT-6.1-Sol", efforts: [.low, .medium, .high, .xhigh, .max, .ultra], defaultEffort: .medium)]
        let lists: [VisionCLI: CLIModelList] = [.codex: CLIModelStore.list(.codex, listed: listed, now: when),
                                                .claudeCode: CLIModelStore.list(.claudeCode, listed: [], now: when)]
        CLIModelStore.save(lists, to: file)
        XCTAssertEqual(CLIModelStore.load(from: file), lists)
        XCTAssertFalse(CLIModelStore.needsRefresh(lists, now: when.addingTimeInterval(3600)))
        XCTAssertTrue(CLIModelStore.needsRefresh(lists, now: when.addingTimeInterval(CLIModelStore.maxAge + 1)), "older than a day")
    }

    func testAChosenModelNoLongerListedStaysAndIsFlagged() {
        let list = CLIModelStore.list(.codex, listed: [CLIModel(id: "gpt-6.1-sol", name: "GPT-6.1-Sol", efforts: [.low])])
        XCTAssertTrue(list.isListed("gpt-6.1-sol"))
        XCTAssertTrue(list.isListed(""), "the CLI's default")
        XCTAssertFalse(list.isListed("gpt-6-sol"))
        XCTAssertEqual(list.models(keeping: "gpt-6-sol").map(\.id), ["gpt-6.1-sol", "gpt-6-sol"])
        XCTAssertEqual(list.models(keeping: "gpt-6.1-sol").map(\.id), ["gpt-6.1-sol"])
    }
}
