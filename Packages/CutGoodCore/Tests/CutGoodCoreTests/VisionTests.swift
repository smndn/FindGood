import XCTest
@testable import CutGoodCore

/// The vision tier's platform-neutral half: sheet layout, prompt, reply parsing, rate limits,
/// finding `codex` and running it (against a fake `codex` shell script).
final class VisionTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("cutgood-vision-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    // MARK: Layout

    // MARK: Prompt

    // MARK: Reply

    func testAVisionFromPromptV1DecodesWithoutStageOrTags() throws {
        let vision = ClipVision(kind: .bRoll, confidence: 0.8, personVisible: false, speakingToCamera: false, timelapse: false, description: "Wing.",
                                segment: "Cruise", notes: "", stage: .cruise, tags: ["wing view"], model: "m", sheetSignature: "s",
                                analysedAt: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(try JSONDecoder().decode(ClipVision.self, from: JSONEncoder().encode(vision)), vision)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(vision)) as? [String: Any])
        object["stage"] = nil; object["tags"] = nil
        let old = try JSONDecoder().decode(ClipVision.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(old.stage); XCTAssertEqual(old.tags, []); XCTAssertEqual(old.segment, "Cruise")
    }

    func testCodexOptionsAndUnknownModels() {
        XCTAssertEqual(VisionCLI.codex.arguments(prompt: "P", images: [], outputFile: "/t/o", options: CodexOptions(model: "gpt-6-astra", reasoningEffort: .low)),
                       ["exec", "--skip-git-repo-check", "-s", "read-only", "-m", "gpt-6-astra", "-c", "model_reasoning_effort=low", "--output-last-message", "/t/o", "P"])
        XCTAssertEqual(VisionCLI.codex.arguments(prompt: "P", images: [], outputFile: nil, options: CodexOptions(model: "--dangerous")),
                       ["exec", "--skip-git-repo-check", "-s", "read-only", "--", "P"], "a name that is not a model is left out")
        XCTAssertEqual(CodexOptions.standard, CodexOptions(model: "gpt-6-astra", reasoningEffort: .low))
        XCTAssertEqual(CodexOptions(model: "x").filled(from: .standard), CodexOptions(model: "x", reasoningEffort: .low), "the user's choice wins, gaps filled")
        XCTAssertTrue(CodexVision.looksLikeUnknownModel("{\"code\":\"model_not_found\"}"))
        XCTAssertTrue(CodexVision.looksLikeUnknownModel("The model `gpt-6-astra` does not exist or you do not have access to it."))
        XCTAssertTrue(CodexVision.looksLikeUnknownModel("error: unsupported model 'gpt-6-astra'"))
        XCTAssertFalse(CodexVision.looksLikeUnknownModel("codex exited 1: boom"))
        XCTAssertFalse(CodexVision.looksLikeUnknownModel("the reply held no JSON object"))
    }

    func testRateLimitDetection() {
        XCTAssertTrue(CodexVision.looksRateLimited("ERROR: You've hit your usage limit. Try again in 3 hours."))
        XCTAssertTrue(CodexVision.looksRateLimited("stream error: 429 Too Many Requests"))
        XCTAssertTrue(CodexVision.looksRateLimited("status 429"))
        XCTAssertTrue(CodexVision.looksRateLimited("Rate limit reached for requests"))
        XCTAssertFalse(CodexVision.looksRateLimited("codex exited 1: file IMG_0429.MOV not found"))
        XCTAssertFalse(CodexVision.looksRateLimited("the reply held no JSON object"))
    }

    // MARK: Model

    // MARK: Finding codex

    func testLocatingCodexPrefersKnownPlacesThenNvmThenTheLoginShell() {
        let home = "/Users/simon"
        var executable: Set<String> = []
        let locate = { (shell: CodexVision.LoginShell?) in
            CodexVision.locate(home: home, isExecutable: { executable.contains($0) }, list: { path in
                path == "/Users/simon/.nvm/versions/node" ? ["v18.20.0", "v22.3.0", "v20.1.0"] : []
            }, loginShell: shell)?.path
        }
        XCTAssertNil(locate(nil))
        let shell = CodexVision.LoginShell(path: "/Users/simon/bin:/usr/bin", codex: "/Users/simon/bin/codex")
        executable = ["/Users/simon/bin/codex"]
        XCTAssertEqual(locate(shell), "/Users/simon/bin/codex", "the login shell is the last resort")
        executable.insert("/Users/simon/.nvm/versions/node/v20.1.0/bin/codex"); executable.insert("/Users/simon/.nvm/versions/node/v22.3.0/bin/codex")
        XCTAssertEqual(locate(shell), "/Users/simon/.nvm/versions/node/v22.3.0/bin/codex", "newest nvm node first")
        executable.insert("/usr/local/bin/codex")
        XCTAssertEqual(locate(shell), "/usr/local/bin/codex")
        executable.insert("/opt/homebrew/bin/codex")
        XCTAssertEqual(locate(shell), "/opt/homebrew/bin/codex")
        executable.insert("/Users/simon/.local/bin/codex")
        XCTAssertEqual(locate(shell), "/Users/simon/.local/bin/codex", "~/.local/bin first, as FirstCutPro")
    }

    func testLoginShellOutputAndTheChildsPath() {
        let output = "Welcome back!\n__CUTGOOD_PATH__=/Users/simon/.nvm/bin:/usr/bin\n__CUTGOOD_CODEX__=/Users/simon/.nvm/bin/codex\n"
        XCTAssertEqual(CodexVision.parseLoginShell(output), CodexVision.LoginShell(path: "/Users/simon/.nvm/bin:/usr/bin", codex: "/Users/simon/.nvm/bin/codex"))
        XCTAssertNil(CodexVision.parseLoginShell("__CUTGOOD_PATH__=/usr/bin\n__CUTGOOD_CODEX__=codex: aliased to foo\n").codex, "an alias is not a path")
        XCTAssertNil(CodexVision.parseLoginShell("__CUTGOOD_CODEX__=\n").codex)

        let environment = CodexVision.environment(executable: URL(fileURLWithPath: "/opt/homebrew/bin/codex"), loginPath: "/Users/simon/.volta/bin:/usr/bin",
                                                  base: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": "/Users/simon", "LANG": "en_GB.UTF-8"], home: "/Users/simon")
        let path = environment["PATH"]!.split(separator: ":").map(String.init)
        XCTAssertEqual(path.first, "/opt/homebrew/bin", "node beside a Homebrew codex is found first")
        XCTAssertTrue(path.contains("/Users/simon/.volta/bin"), "the login shell's PATH reaches the child")
        XCTAssertEqual(path.count, Set(path).count, "no folder twice")
        XCTAssertEqual(environment["HOME"], "/Users/simon"); XCTAssertEqual(environment["LANG"], "en_GB.UTF-8")
        XCTAssertEqual(CodexVision.environment(executable: URL(fileURLWithPath: "/x/codex"), loginPath: nil, base: [:], home: "/Users/simon")["HOME"], "/Users/simon")
    }

    func testCodexArguments() {
        XCTAssertEqual(VisionCLI.codex.arguments(prompt: "P", images: ["/t/1.jpg", "/t/2.jpg"], outputFile: "/t/out.txt"),
                       ["exec", "--skip-git-repo-check", "-s", "read-only", "-i", "/t/1.jpg", "-i", "/t/2.jpg", "--output-last-message", "/t/out.txt", "P"])
        XCTAssertEqual(VisionCLI.codex.arguments(prompt: "P", images: ["/t/1.jpg"], outputFile: nil).suffix(2), ["--", "P"], "the image list ends before the prompt")
    }

    // MARK: Running a fake codex

    /// A `codex` that answers `--version` and `exec --help`, logs its arguments and PATH, and
    /// plays `replies` in turn: each is `ok:<file>`, `stdout:<file>`, `fail:<text>` or `sleep`.
    private func fakeCodex(_ replies: [String]) throws -> URL {
        let bin = root.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for (index, reply) in replies.enumerated() { try reply.write(to: root.appendingPathComponent("reply-\(index + 1)"), atomically: true, encoding: .utf8) }
        let script = """
        #!/bin/sh
        R='\(root.path)'
        if [ "$1" = "--version" ]; then echo "codex-cli 9.9.9"; exit 0; fi
        if [ "$1" = "exec" ] && [ "$2" = "--help" ]; then echo "  --output-last-message <FILE>  Write the last message"; exit 0; fi
        n=$(($(cat "$R/count" 2>/dev/null || echo 0) + 1)); echo $n > "$R/count"
        printf '%s\\n' "$@" > "$R/args-$n"; echo "$PATH" > "$R/path"; pwd > "$R/cwd"
        out=""; prev=""; for a in "$@"; do [ "$prev" = "--output-last-message" ] && out="$a"; prev="$a"; done
        reply=$(cat "$R/reply-$n")
        case "$reply" in
          ok:*) cp "$R/${reply#ok:}" "$out" ;;
          stdout:*) cat "$R/${reply#stdout:}" ;;
          fail:*) echo "${reply#fail:}" >&2; exit 1 ;;
          sleep) exec sleep 30 ;;
        esac
        """
        let url = bin.appendingPathComponent("codex")
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func installation() async throws -> CodexInstallation {
        let found = await CodexVision.detect(home: root.path, base: ["PATH": "/usr/bin:/bin"], shell: "/nonexistent/zsh")
        return try XCTUnwrap(found)
    }

    func testDetectFindsTheFakeAndAsksItsVersion() async throws {
        let codex = try fakeCodex([])
        let found = try await installation()
        XCTAssertEqual(found.executable.path, codex.path)
        XCTAssertEqual(found.version, "codex-cli 9.9.9"); XCTAssertTrue(found.isReady); XCTAssertEqual(found.label, "codex-cli 9.9.9")
        XCTAssertTrue(found.supportsOutputFile)
        XCTAssertEqual(found.environment["PATH"]?.split(separator: ":").first.map(String.init), codex.deletingLastPathComponent().path)
        let nothing = await CodexVision.detect(home: root.appendingPathComponent("elsewhere").path, base: [:], shell: "/nonexistent/zsh")
        if FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/codex") || FileManager.default.isExecutableFile(atPath: "/usr/local/bin/codex") { return }
        XCTAssertNil(nothing, "no codex anywhere")
    }
}
