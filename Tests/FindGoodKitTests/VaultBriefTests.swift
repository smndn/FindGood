import XCTest
@testable import FindGoodKit

/// A library's plain words → its brief (BriefDrafter), for each preset, and the AI refine reply's cleaning. No AI is
/// called: `BriefRefiner.parse` is tested on written replies.
final class VaultBriefTests: XCTestCase {
    private func keys(_ words: String, _ preset: BriefPreset.ID) -> [String] {
        BriefDrafter.draft(words: words, preset: preset).brief.facets.map(\.key)
    }

    func testPhrasesSplitOnCommasAndAndButKeepOr() {
        XCTAssertEqual(BriefDrafter.phrases("Aircraft type and airline, the airport; cabin class."),
                       ["Aircraft type", "airline", "the airport", "cabin class"])
        XCTAssertEqual(BriefDrafter.phrases("Species, place or park,\nbehaviour, etc"), ["Species", "place or park", "behaviour"])
        XCTAssertEqual(BriefDrafter.phrases("  ,, "), [])
    }

    func testAviationWordsMakeTheAviationFacets() {
        let draft = BriefDrafter.draft(words: "Aircraft type and airline, the airport, cabin class", preset: .aviation)
        // The preset's order, whatever order the words came in, so the brief id stays put.
        XCTAssertEqual(draft.brief.facets.map(\.key), ["airlines", "aircraft", "airports", "cabin_class"])
        XCTAssertEqual(draft.brief.facets.first?.hint, Brief.aviation.facets.first?.hint, "the preset's own hints")
        XCTAssertEqual(draft.brief.facets.first { $0.key == "cabin_class" }?.values, ["first", "business", "premium-economy", "economy"])
        XCTAssertTrue(draft.basics.isEmpty)
        XCTAssertTrue(draft.newFacets.isEmpty)
        XCTAssertEqual(draft.brief.text, Brief.aviation.text)
    }

    func testTheAviationPresetsOwnWordsAreExactlyTheAviationBrief() {
        let draft = BriefDrafter.draft(words: BriefPresets.aviation.words, preset: .aviation)
        XCTAssertEqual(draft.brief, Brief.aviation)
        XCTAssertEqual(draft.brief.id, Brief.aviation.id, "an existing aviation library isn't read again")
        XCTAssertEqual(BriefPresets.aviation.brief, Brief.aviation)
    }

    func testABriefBackIntoWordsDraftsTheSameBrief() {
        for preset in BriefPresets.all {
            let brief = BriefDrafter.draft(words: preset.words, preset: preset.id).brief
            let again = BriefDrafter.draft(words: BriefDrafter.words(for: brief), preset: preset.id).brief
            XCTAssertEqual(again.facets.map(\.key), brief.facets.map(\.key), preset.title)
            XCTAssertEqual(again.id, brief.id, preset.title)
        }
        XCTAssertEqual(BriefDrafter.words(for: Brief(name: "x", text: "", facets: [])), "")
    }

    func testTechWords() {
        let draft = BriefDrafter.draft(words: "The brand and product, exact model, where it's filmed, the date", preset: .tech)
        XCTAssertEqual(draft.brief.facets.map(\.key), ["brands", "products", "models", "setting"])
        XCTAssertEqual(draft.basics, ["Date"], "the date is always worked out")
        XCTAssertEqual(draft.brief.facets.first { $0.key == "setting" }?.values?.contains("keynote-stage"), true, "tech's own setting, not aviation's")
        XCTAssertEqual(keys(BriefPresets.tech.words, .tech), ["brands", "products", "models", "setting"])
    }

    func testWildlifeWords() {
        let draft = BriefDrafter.draft(words: "Species of bird, national park, what they're doing, weather", preset: .wildlife)
        XCTAssertEqual(draft.brief.facets.map(\.key), ["species", "park", "behaviour", "weather"])
        XCTAssertEqual(draft.newFacets, ["weather"])
        let weather = draft.brief.facets.last!
        XCTAssertEqual(weather.title, "Weather")
        XCTAssertTrue(weather.hint.hasPrefix("weather shown or named"))
        XCTAssertNil(weather.values)
        XCTAssertTrue(draft.brief.text.hasSuffix("Also look out for: weather."))
        XCTAssertEqual(keys("Species, place or park, behaviour", .wildlife), ["species", "park", "behaviour"])
        // "Place" alone is the basic, not the park.
        XCTAssertEqual(BriefDrafter.draft(words: "species, place", preset: .wildlife).basics, ["Place"])
    }

    func testEventsWords() {
        let draft = BriefDrafter.draft(words: "Event name, speakers, the venue, crowd size", preset: .events)
        XCTAssertEqual(draft.brief.facets.map(\.key), ["event", "venue", "named_people", "crowd_size"])
        XCTAssertEqual(draft.brief.facets.first { $0.key == "named_people" }?.title, "On stage")
        XCTAssertEqual(draft.newFacets, ["crowd_size"])
        XCTAssertEqual(draft.brief.facets.last?.title, "Crowd size")
    }

    func testGeneralWordsBorrowAnotherPresetsFacetAndSkipBasics() {
        let draft = BriefDrafter.draft(words: "Boats, the harbour, airline, people, camera and GPS", preset: .general)
        XCTAssertEqual(draft.brief.facets.map(\.key), ["named_people", "airlines", "boats", "harbour"])
        XCTAssertEqual(draft.brief.facets.first { $0.key == "airlines" }?.hint, Brief.aviation.facets[0].hint, "airline borrowed from aviation")
        XCTAssertEqual(draft.basics, ["Camera", "GPS"])
        XCTAssertEqual(draft.newFacets, ["boats", "harbour"])
        XCTAssertEqual(draft.brief.facets.first { $0.key == "harbour" }?.title, "Harbour", "no leading “the”")
    }

    func testAPartMatchNeverBorrowsFromAnotherPreset() {
        let draft = BriefDrafter.draft(words: "airline, lounge brand", preset: .aviation)
        XCTAssertEqual(draft.brief.facets.map(\.key), ["airlines", "lounge_brand"])
        XCTAssertTrue(draft.brief.facets[1].hint.hasPrefix("lounge brand shown or named"))
        // Inside its own preset a part-match still counts.
        XCTAssertEqual(BriefDrafter.draft(words: "the airline's livery", preset: .aviation).brief.facets.map(\.key), ["airlines"])
    }

    func testTheSameWordsTwiceMakeOneFacet() {
        XCTAssertEqual(keys("signs, signage, screens", .aviation), ["visible_text"])
        XCTAssertEqual(keys("Ferries, ferries", .general), ["ferries"])
    }

    func testANewFacetsKeyIsPlainSnakeCase() {
        XCTAssertEqual(BriefDrafter.key("The café’s coffee machines & more"), "cafe_coffee_machines_more")
        XCTAssertEqual(BriefDrafter.key("!!!"), "facet")
    }

    func testRefineReplyIsCleaned() throws {
        let reply = """
        Here you go:
        {"facets": [
          {"key": "Species", "title": "Species", "hint": "common English name: Rainbow lorikeet"},
          {"key": "species", "title": "Species again", "hint": "duplicate"},
          {"key": "date", "title": "Date", "hint": "when"},
          {"key": "behaviour", "title": "Behaviour", "hint": "what it does", "values": ["feeding", " flying ", ""]},
          {"key": "x", "title": "", "hint": "no title"}
        ]}
        """
        let facets = try BriefRefiner.parse(reply)
        XCTAssertEqual(facets.map(\.key), ["species", "behaviour"])
        XCTAssertEqual(facets[1].values, ["feeding", "flying"])
        XCTAssertThrowsError(try BriefRefiner.parse(#"{"facets": []}"#))
        XCTAssertThrowsError(try BriefRefiner.parse("no json"))
    }

    func testRefineTaskAsksWithTheWordsAndTheDraft() {
        let draft = BriefDrafter.draft(words: "Species, place or park, behaviour", preset: .wildlife)
        let task = BriefRefiner.task(words: "Species, place or park, behaviour", draft: draft, library: "Birds")
        XCTAssertTrue(task.prompt.contains("\"Birds\""))
        XCTAssertTrue(task.prompt.contains("place or park"))
        XCTAssertTrue(task.prompt.contains("\"key\":\"park\""))
        XCTAssertTrue(task.images.isEmpty)
    }

    func testEveryPresetsWordsMakeFacetsAndNoBasics() {
        for preset in BriefPresets.all {
            let draft = BriefDrafter.draft(words: preset.words, preset: preset.id)
            XCTAssertFalse(draft.brief.facets.isEmpty, preset.title)
            XCTAssertTrue(draft.newFacets.isEmpty, "\(preset.title): \(draft.newFacets)")
            XCTAssertTrue(draft.basics.isEmpty, "\(preset.title): \(draft.basics)")
        }
    }
}
