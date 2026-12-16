import XCTest
@testable import CutGoodCore

/// Claude Code as the AI instead of Codex: finding `claude` as a Finder-launched app would,
/// its `-p … --output-format json` invocation with the contact sheets listed in the prompt, its
/// JSON wrapper, and its usage-limit and unknown-model errors, against a fake `claude` script.
final class ClaudeCodeTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("cutgood-claude-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    /// Claude Code's `--output-format json` wrapper around `result`.
    private func wrapper(_ result: String, isError: Bool = false) throws -> String {
        let object: [String: Any] = ["type": "result", "subtype": isError ? "error_during_execution" : "success", "is_error": isError,
                                     "result": result, "usage": ["input_tokens": 10, "output_tokens": 5]]
        return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    /// A `claude` in `~/.local/bin` that answers `--version`, logs its arguments, and plays
    /// `replies` in turn: `out:<file>` prints the file and exits 0, `outfail:<file>` prints it and
    /// exits 1, `fail:<text>` writes to stderr and exits 1, `sleep` hangs.
    @discardableResult
    private func fakeClaude(_ replies: [String], at folder: String = ".local/bin") throws -> URL {
        let bin = root.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for (index, reply) in replies.enumerated() { try reply.write(to: root.appendingPathComponent("reply-\(index + 1)"), atomically: true, encoding: .utf8) }
        let script = """
        #!/bin/sh
        R='\(root.path)'
        if [ "$1" = "--version" ]; then echo "1.0.113 (Claude Code)"; exit 0; fi
        n=$(($(cat "$R/count" 2>/dev/null || echo 0) + 1)); echo $n > "$R/count"
        for a in "$@"; do printf '%s\\n' "$a"; printf '%s\\n' '<<END>>'; done > "$R/args-$n"
        reply=$(cat "$R/reply-$n")
        case "$reply" in
          out:*) cat "$R/${reply#out:}" ;;
          outfail:*) cat "$R/${reply#outfail:}"; exit 1 ;;
          fail:*) echo "${reply#fail:}" >&2; exit 1 ;;
          sleep) exec sleep 30 ;;
        esac
        """
        let url = bin.appendingPathComponent("claude")
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }
    private func installation() async throws -> CodexInstallation {
        let found = await CodexVision.detect(.claudeCode, home: root.path, base: ["PATH": "/usr/bin:/bin"], shell: "/nonexistent/zsh")
        return try XCTUnwrap(found)
    }

    // MARK: Pure

    func testArgumentsFollowFirstCutProAndListTheImagesInThePrompt() {
        let args = VisionCLI.claudeCode.arguments(prompt: "P", images: ["/t/1.jpg", "/t/2.jpg"], outputFile: "/ignored",
                                                  options: CodexOptions(model: "sonnet", reasoningEffort: .high))
        XCTAssertEqual(args.first, "-p")
        XCTAssertTrue(args[1].hasPrefix("P\n\nImage files available to read, in order"))
        XCTAssertTrue(args[1].hasSuffix("- /t/1.jpg\n- /t/2.jpg"), "absolute paths, in order")
        XCTAssertEqual(Array(args.dropFirst(2)), ["--output-format", "json", "--model", "sonnet", "--effort", "high", "--allowedTools", "Read"], "Claude Code takes --effort")
        XCTAssertEqual(VisionCLI.claudeCode.arguments(prompt: "P", images: [], outputFile: nil), ["-p", "P", "--output-format", "json"],
                       "a text pass reads no files and keeps Claude Code's own model")
        XCTAssertEqual(VisionCLI.claudeCode.arguments(prompt: "P", images: [], outputFile: nil, options: CodexOptions(model: "--dangerous")),
                       ["-p", "P", "--output-format", "json"], "a name that is not a model is left out")
        XCTAssertEqual(VisionCLI.claudeCode.executableName, "claude"); XCTAssertEqual(VisionCLI.claudeCode.displayName, "Claude Code")
        XCTAssertEqual(VisionCLI.codex.displayName, "Codex")
    }

    func testTheWrapperGivesTheResultOrTheError() throws {
        XCTAssertEqual(VisionCLI.claudeResult(try wrapper("```json\n{}\n```"))?.text, "```json\n{}\n```")
        XCTAssertEqual(VisionCLI.claudeResult(try wrapper("```json\n{}\n```"))?.isError, false)
        XCTAssertEqual(VisionCLI.claudeResult(try wrapper("Claude AI usage limit reached|1760000000", isError: true))?.isError, true)
        XCTAssertNil(VisionCLI.claudeResult("plain text from an old CLI"))
        XCTAssertTrue(CodexVision.looksLikeUnknownModel("API Error: 404 {\"type\":\"error\",\"error\":{\"type\":\"not_found_error\",\"message\":\"model: claude-nope\"}}"))
        XCTAssertTrue(CodexVision.looksLikeUnknownModel("There's an issue with the selected model (claude-nope). It may not exist or you may not have access to it."))
        XCTAssertTrue(CodexVision.looksRateLimited("Claude AI usage limit reached|1760000000"))
    }

    func testLocatingClaudeLikeAFinderLaunchedApp() {
        let home = "/Users/simon"
        var executable: Set<String> = []
        let locate = { (shell: CodexVision.LoginShell?) in
            CodexVision.locate(home: home, isExecutable: { executable.contains($0) }, list: { path in
                path == "/Users/simon/.nvm/versions/node" ? ["v20.1.0", "v22.3.0"] : []
            }, loginShell: shell, cli: .claudeCode)?.path
        }
        let shell = CodexVision.LoginShell(path: "/usr/bin", codex: "/Users/simon/bin/codex", claude: "/Users/simon/bin/claude")
        executable = ["/Users/simon/bin/claude", "/Users/simon/bin/codex"]
        XCTAssertEqual(locate(shell), "/Users/simon/bin/claude", "the login shell's claude, not its codex")
        executable.insert("/Users/simon/.nvm/versions/node/v22.3.0/bin/claude")
        XCTAssertEqual(locate(shell), "/Users/simon/.nvm/versions/node/v22.3.0/bin/claude")
        executable.insert("/opt/homebrew/bin/claude")
        XCTAssertEqual(locate(shell), "/opt/homebrew/bin/claude")
        executable.insert("/Users/simon/.claude/local/claude")
        XCTAssertEqual(locate(shell), "/Users/simon/.claude/local/claude", "Claude Code's local install")
        executable.insert("/Users/simon/.local/bin/claude")
        XCTAssertEqual(locate(shell), "/Users/simon/.local/bin/claude", "its native installer's place first")
        XCTAssertEqual(CodexVision.locate(home: home, isExecutable: { $0 == "/opt/homebrew/bin/claude" }, loginShell: nil)?.path, nil, "Codex's search never finds claude")

        let output = "Hi\n__CUTGOOD_PATH__=/usr/bin\n__CUTGOOD_CODEX__=\n__CUTGOOD_CLAUDE__=/Users/simon/.local/bin/claude\n"
        XCTAssertEqual(CodexVision.parseLoginShell(output), CodexVision.LoginShell(path: "/usr/bin", codex: nil, claude: "/Users/simon/.local/bin/claude"))
        XCTAssertNil(CodexVision.parseLoginShell("__CUTGOOD_CLAUDE__=claude: aliased to foo\n").claude)
        XCTAssertTrue(CodexVision.loginShellScript.contains("command -v claude"))
    }

    // MARK: Running a fake claude

    func testDetectFindsClaudeAndItsVersion() async throws {
        let claude = try fakeClaude([])
        let found = try await installation()
        XCTAssertEqual(found.cli, .claudeCode)
        XCTAssertEqual(found.executable.path, claude.path)
        XCTAssertEqual(found.version, "1.0.113 (Claude Code)"); XCTAssertTrue(found.isReady)
        XCTAssertFalse(found.supportsOutputFile)
        XCTAssertEqual(found.environment["PATH"]?.split(separator: ":").first.map(String.init), claude.deletingLastPathComponent().path, "node beside claude")
        let all = await CodexVision.detectAll(home: root.path, base: ["PATH": "/usr/bin:/bin"], shell: "/nonexistent/zsh")
        XCTAssertEqual(all[.claudeCode]?.executable.path, claude.path)
        if !FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/codex") && !FileManager.default.isExecutableFile(atPath: "/usr/local/bin/codex") {
            XCTAssertNil(all[.codex], "no codex here")
        }
    }
}
