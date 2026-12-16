import XCTest
@testable import CutGoodCore

final class CLIModelCatalogTests: XCTestCase {
    func testCodexCatalogKeepsItsPickerModelsInOrderWithTheirEfforts() {
        let json = """
        {"models":[
          {"slug":"gpt-6-luna","display_name":"GPT-6-Luna","visibility":"list","priority":3,"default_reasoning_level":"medium",
           "supported_reasoning_levels":[{"effort":"low"},{"effort":"medium"},{"effort":"high"},{"effort":"xhigh"},{"effort":"max"}]},
          {"slug":"gpt-reserve","display_name":"GPT-Reserve","visibility":"hide","priority":3},
          {"slug":"gpt-6-astra","display_name":"GPT-6-Astra","visibility":"list","priority":1,"default_reasoning_level":"medium",
           "supported_reasoning_levels":[{"effort":"low"},{"effort":"medium"},{"effort":"high"},{"effort":"xhigh"},{"effort":"max"},{"effort":"ultra"},{"effort":"future"}]}
        ]}
        """
        let models = CLIModelCatalog.parseCodex(json)
        XCTAssertEqual(models.map(\.id), ["gpt-6-astra", "gpt-6-luna"], "hidden models stay hidden; Codex's order")
        XCTAssertEqual(models[0].name, "GPT-6-Astra")
        XCTAssertEqual(models[0].efforts.last, .ultra, "an effort the app does not know is skipped")
        XCTAssertEqual(models[1].efforts.last, .max)
        XCTAssertEqual(models[0].defaultEffort, .medium)
        XCTAssertEqual(CLIModelCatalog.parseCodex("not json"), [])
    }

    func testClaudeAliasesComeFromItsHelp() {
        let help = """
          --model <model>                       Model for the current session. Provide
                                                an alias for the latest model (e.g.
                                                'fable', 'opus', or 'sonnet') or a
                                                model's full name (e.g.
                                                'claude-fable-5').
          --effort <level>                      Effort level for the current session
        """
        let models = CLIModelCatalog.parseClaudeHelp(help)
        XCTAssertEqual(models.map(\.id), ["fable", "opus", "sonnet"], "the full-name example is not an alias")
        XCTAssertEqual(models[0].name, "Fable")
        XCTAssertEqual(models[0].efforts, CLIModelCatalog.claudeEfforts)
    }

    func testClaudeGetsTheEffortItSupports() {
        let high = VisionCLI.claudeCode.arguments(prompt: "p", images: [], outputFile: nil, options: CodexOptions(model: "opus", reasoningEffort: .high))
        XCTAssertEqual(Array(high.suffix(4)), ["--model", "opus", "--effort", "high"])
        let ultra = VisionCLI.claudeCode.arguments(prompt: "p", images: [], outputFile: nil, options: CodexOptions(reasoningEffort: .ultra))
        XCTAssertFalse(ultra.contains("--effort"), "Claude Code has no ultra")
    }

    /// Real output from this Mac's CLIs, when CUTGOOD_CLI_OUTPUT_DIR holds `codex-models.json` and `claude-help.txt`.
    func testLiveCLIOutput() throws {
        guard let dir = ProcessInfo.processInfo.environment["CUTGOOD_CLI_OUTPUT_DIR"] else { throw XCTSkip("Set CUTGOOD_CLI_OUTPUT_DIR to check real CLI output.") }
        let codex = CLIModelCatalog.parseCodex(try String(contentsOfFile: dir + "/codex-models.json", encoding: .utf8))
        let claude = CLIModelCatalog.parseClaudeHelp(try String(contentsOfFile: dir + "/claude-help.txt", encoding: .utf8))
        print("codex:", codex.map { "\($0.id) \($0.efforts.map(\.rawValue))" }, "claude:", claude.map(\.id))
        XCTAssertFalse(codex.isEmpty); XCTAssertFalse(claude.isEmpty)
    }
}
