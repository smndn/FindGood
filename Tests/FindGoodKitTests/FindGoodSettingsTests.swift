import XCTest
import CutGoodCore
@testable import FindGoodKit

/// The Settings window, the project header's menus, Gather's classifier popover and its Good Junk strip all
/// read and write `FindGoodSettings`'s keys: what one sets, the others read back.
final class FindGoodSettingsTests: XCTestCase {
    func testEachSettingRoundTripsThroughItsKey() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "findgood-settings-\(UUID().uuidString)"))
        let settings = FindGoodSettings(defaults: defaults)
        // Before anything is chosen: the defaults the app always had.
        XCTAssertEqual(settings.finder, .finder)
        XCTAssertEqual(settings.checker, .checker)
        XCTAssertEqual(settings.classifierModel, "claude-opus-5-5")
        XCTAssertEqual(settings.classifierEffort, .medium)
        XCTAssertTrue(settings.useFallback)
        XCTAssertTrue(settings.takeHunts)

        settings.finder = AIChoice(.claudeCode, "claude-fable-5-1", .high)
        settings.checker = AIChoice(.codex, "gpt-6-astra", .low)
        settings.classifierModel = "gpt-6-sol"
        settings.classifierEffort = .high
        settings.useFallback = false
        settings.takeHunts = false

        let again = FindGoodSettings(defaults: defaults)
        XCTAssertEqual(again.finder, AIChoice(.claudeCode, "claude-fable-5-1", .high))
        XCTAssertEqual(again.checker, AIChoice(.codex, "gpt-6-astra", .low))
        XCTAssertEqual(again.classifierModel, "gpt-6.1-sol", "GPT-6 Sol is retired: read as GPT-6.1 Sol")
        XCTAssertEqual(again.classifierEffort, .high)
        XCTAssertFalse(again.useFallback)
        XCTAssertFalse(again.takeHunts)

        // The keys the app used before the Settings window, so nothing chosen earlier is lost.
        XCTAssertNotNil(defaults.data(forKey: "finderAI"))
        XCTAssertNotNil(defaults.data(forKey: "checkerAI"))
        XCTAssertEqual(defaults.string(forKey: "model"), "gpt-6-sol", "read as its replacement, never rewritten")
        XCTAssertEqual(defaults.string(forKey: "effort"), "high")
        XCTAssertEqual(defaults.object(forKey: "useFallback") as? Bool, false)
        XCTAssertEqual(defaults.object(forKey: "goodjunk.takeHunts") as? Bool, false)
    }

    func testThePublicDomainVaultsAddressRoundTripsAndReachesTheHunt() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "findgood-settings-\(UUID().uuidString)"))
        let settings = FindGoodSettings(defaults: defaults)
        XCTAssertEqual(settings.publicDomainURL, "http://warehouse:8082", "unset: the usual address")
        settings.publicDomainURL = "  http://warehouse.tail1234.ts.net:8082//  "
        XCTAssertEqual(FindGoodSettings(defaults: defaults).publicDomainURL, "http://warehouse.tail1234.ts.net:8082", "spaces and trailing slashes off")
        XCTAssertEqual(defaults.string(forKey: FindGoodSettings.publicDomainURLKey), "http://warehouse.tail1234.ts.net:8082")
        var options = FindRun.Options()
        XCTAssertEqual(options.fetch.publicDomainURL, "http://warehouse:8082")
        settings.applyLimits(to: &options)
        XCTAssertEqual(options.fetch.publicDomainURL, "http://warehouse.tail1234.ts.net:8082")
        settings.publicDomainURL = ""
        XCTAssertEqual(FindGoodSettings(defaults: defaults).publicDomainURL, "", "empty turns it off, and stays off")
        settings.applyLimits(to: &options)
        XCTAssertEqual(options.fetch.publicDomainURL, "")
    }

    func testGatherSaysWhichModelsAreInUse() {
        XCTAssertEqual(AIChoice.finder.summary, "GPT-6.1 Sol · medium")
        XCTAssertEqual(AIChoice.checker.summary, "Opus 5.5 · medium")
        XCTAssertEqual(AIChoice(.claudeCode, "", nil).summary, "Claude Code")
        XCTAssertEqual(AIChoice(.codex, "gpt-7-new", .high).summary, "gpt-7-new · high")
        XCTAssertEqual(FindGoodSettings.classifierName("gpt-6-astra"), "Codex GPT-6 Astra")
    }

    func testTheModelListsAreTheSharedOnesLiveFirst() {
        // Codex not asked (or silent): the built-in list, with GPT-6.1 Sol.
        XCTAssertEqual(AIChoice.models(.codex, listed: []).map(\.id), ["gpt-6.1-sol", "gpt-6-astra"], "never the retired GPT-6 Sol")
        XCTAssertEqual(AIChoice.claudeModels.map(\.name), ["Opus 5.5", "Fable 5.1", "Sonnet 5.5", "Sonnet 5", "Haiku 4.5"])
        XCTAssertEqual(FindGoodSettings.classifierModels.map(\.id),
                       ["claude-opus-5-5", "claude-fable-5-1", "claude-sonnet-5-5", "claude-sonnet-5", "claude-haiku-4-5-20251001", "gpt-6.1-sol", "gpt-6-astra"])
        XCTAssertEqual(AIChoice(.codex, "gpt-6.1-sol", .low).summary, "GPT-6.1 Sol · low")
        // What Codex listed replaces the built-in list, with its own names; Claude Code's aliases are kept, the
        // classifier's CLI now saved with its model.
        let lists: [VisionCLI: CLIModelList] = [
            .codex: CLIModelStore.list(.codex, listed: [CLIModel(id: "gpt-7-nova", name: "GPT-7-Nova", efforts: [.low])]),
            .claudeCode: CLIModelStore.list(.claudeCode, listed: [CLIModel(id: "nova", name: "Nova", efforts: [.low])]),
        ]
        let classifier = FindGoodSettings.classifierModels(from: lists)
        XCTAssertEqual(classifier.last?.id, "gpt-7-nova")
        XCTAssertEqual(classifier.last?.name, "Codex GPT-7-Nova")
        XCTAssertEqual(classifier.first { $0.id == "nova" }?.name, "Claude Nova")
        XCTAssertEqual(AIChoice.subscription(.codex), "Uses the ChatGPT subscription (Codex)")
        XCTAssertEqual(AIChoice.subscription(.claudeCode), "Uses the Claude subscription (Claude Code)")
    }

    func testTheClassifierKeepsItsCLISoAClaudeAliasRunsThroughClaudeCode() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "findgood-settings-\(UUID().uuidString)"))
        let settings = FindGoodSettings(defaults: defaults)
        XCTAssertEqual(settings.classifier, AIChoice(.claudeCode, "claude-opus-5-5", .medium), "the default, as before")
        defaults.set("gpt-6-sol", forKey: "model")
        XCTAssertEqual(settings.classifier.cli, .codex, "saved before its CLI was: read from the model, as before")
        settings.classifier = AIChoice(.claudeCode, "opus", .high)
        XCTAssertEqual(defaults.string(forKey: "model"), "opus", "the same keys CutGood reads")
        XCTAssertEqual(defaults.string(forKey: "effort"), "high")
        XCTAssertEqual(FindGoodSettings(defaults: defaults).classifier, AIChoice(.claudeCode, "opus", .high))
        var options = Pipeline.Options()
        settings.applyClassifier(to: &options)
        XCTAssertEqual(options.cli, .claudeCode)
        XCTAssertEqual(options.codex.model, "opus")
        XCTAssertEqual(options.fallback?.cli, .codex)
        XCTAssertEqual(options.fallback?.options.model, "gpt-6.1-sol", "the usual backup")
    }

    func testBackupsCanBeChosenPerJobAndDefaultToTheOldPairs() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "findgood-settings-\(UUID().uuidString)"))
        let settings = FindGoodSettings(defaults: defaults)
        var options = FindRun.Options()
        settings.applyChoices(to: &options)
        XCTAssertEqual(options.hunter, .finder)
        XCTAssertEqual(options.hunterFallback, AIChoice(.claudeCode, "claude-opus-5-5", .medium), "Codex's job falls back to Opus 5.5, as before")
        XCTAssertEqual(options.readerFallback, AIChoice(.codex, "gpt-6.1-sol", .medium))
        XCTAssertEqual(options.clipCheckerFallback, AIChoice(.codex, "gpt-6.1-sol", .medium))
        XCTAssertEqual(FindRun.Options().hunterFallback, options.hunterFallback, "the options' own defaults agree")

        settings.setBackup(AIChoice(.claudeCode, "claude-sonnet-5-5", .low), for: .finder)
        settings.setBackup(AIChoice(.claudeCode, "claude-fable-5-1", .high), for: .clipCheck)  // the clip check is Claude's: no backup
        XCTAssertTrue(settings.hasOwnBackup(.finder)); XCTAssertFalse(settings.hasOwnBackup(.clipCheck))
        settings.applyChoices(to: &options)
        XCTAssertEqual(options.hunterFallback, AIChoice(.claudeCode, "claude-sonnet-5-5", .low))
        XCTAssertEqual(options.clipCheckerFallback, AIChoice(.codex, "gpt-6.1-sol", .medium))
        settings.setBackup(nil, for: .finder)
        XCTAssertEqual(settings.backup(.finder), AIChoice(.claudeCode, "claude-opus-5-5", .medium))

        settings.useFallback = false
        settings.applyChoices(to: &options)
        XCTAssertNil(options.hunterFallback); XCTAssertNil(options.readerFallback); XCTAssertNil(options.clipCheckerFallback)
        var pipeline = Pipeline.Options()
        settings.applyClassifier(to: &pipeline)
        XCTAssertNil(pipeline.fallback, "the switch is off")
    }

    func testTheCommandLineStartsFromTheAppsSavedChoices() throws {
        // `findgood beats`/`hunt` read FindGood's preferences (`FindGoodSettings(defaults:)` on its domain).
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "findgood-settings-\(UUID().uuidString)"))
        let app = FindGoodSettings(defaults: defaults)
        app.finder = AIChoice(.claudeCode, "claude-fable-5-1", .high)
        app.clipCheck = AIChoice(.codex, "gpt-6-astra", .low)
        app.setBackup(AIChoice(.codex, "gpt-6.1-sol", .xhigh), for: .finder)
        var options = FindRun.Options()
        FindGoodSettings(defaults: defaults).applyChoices(to: &options)
        XCTAssertEqual(options.hunter, AIChoice(.claudeCode, "claude-fable-5-1", .high))
        XCTAssertEqual(options.hunterFallback, AIChoice(.codex, "gpt-6.1-sol", .xhigh))
        XCTAssertEqual(options.clipChecker, AIChoice(.codex, "gpt-6-astra", .low))
        XCTAssertEqual(options.clipCheckerFallback, AIChoice(.claudeCode, "claude-opus-5-5", .medium))
        XCTAssertEqual(options.reader, .checker)
        XCTAssertEqual(AIChoice(argument: "codex:gpt-6-sol:low"), AIChoice(.codex, "gpt-6-sol", .low), "the --clip-check flag's form")
    }

    func testChoicesSavedAsTheRetiredGPT6SolRunOnGPT61Sol() throws {
        // A Mac that chose GPT-6 Sol before it was retired (Simon, 2026-10-21): the next run uses GPT-6.1 Sol at
        // the same effort, and the saved settings are left as they were.
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "findgood-settings-\(UUID().uuidString)"))
        let settings = FindGoodSettings(defaults: defaults)
        settings.finder = AIChoice(.codex, "gpt-6-sol", .high)
        settings.clipCheck = AIChoice(.claudeCode, "claude-sonnet-5-5", .medium)
        settings.setBackup(AIChoice(.codex, "gpt-6-sol", .low), for: .clipCheck)
        settings.classifier = AIChoice(.codex, "gpt-6-sol", .xhigh)
        let again = FindGoodSettings(defaults: defaults)
        XCTAssertEqual(again.finder, AIChoice(.codex, "gpt-6.1-sol", .high))
        XCTAssertEqual(again.backup(.clipCheck), AIChoice(.codex, "gpt-6.1-sol", .low))
        XCTAssertEqual(again.classifier, AIChoice(.codex, "gpt-6.1-sol", .xhigh))
        var options = FindRun.Options()
        again.applyChoices(to: &options)
        XCTAssertEqual(options.hunter.model, "gpt-6.1-sol")
        XCTAssertEqual(options.clipCheckerFallback?.model, "gpt-6.1-sol")
        var pipeline = Pipeline.Options()
        again.applyClassifier(to: &pipeline)
        XCTAssertEqual(pipeline.codex.model, "gpt-6.1-sol")
        XCTAssertEqual(defaults.string(forKey: "model"), "gpt-6-sol", "read as its replacement, never rewritten")
        // The defaults and backups are GPT-6.1 Sol too.
        XCTAssertEqual(AIChoice.finder, AIChoice(.codex, "gpt-6.1-sol", .medium))
        XCTAssertEqual(AIChoice.checker.fallback, AIChoice(.codex, "gpt-6.1-sol", .medium))
        XCTAssertEqual(FindRun.Options().readerFallback, AIChoice(.codex, "gpt-6.1-sol", .medium))
        XCTAssertEqual(Pipeline.Options().fallback?.options.model, "gpt-6.1-sol")
    }
}
