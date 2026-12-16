import XCTest
@testable import CutGoodCore

/// What the script says around a beat, sent with a hunt so the finder knows what the section is about.
final class BeatContextTests: XCTestCase {
    let script = """
    Qantas was born in the Queensland outback in 1920. Two former airmen wanted to link the remote towns. \
    They bought a war surplus Avro biplane. The first passenger was an 84-year-old grazier. Mail paid the bills for years.

    By the fifties the Kangaroo Route ran all the way to London. The Super Constellation made the trip in four days. \
    Passengers slept in berths above the seats.
    """

    func testTopicSkipsEmptyRepeatedAndUntitled() {
        XCTAssertEqual(BeatContext.topic(video: "Qantas", segment: "qantas"), "Qantas")
        XCTAssertEqual(BeatContext.topic(video: " ", segment: VideoSegment.defaultTitle), nil)
        XCTAssertEqual(BeatContext.topic(video: nil, segment: "Part 2"), "Part 2")
    }

    func testContractCarriesContextOnlyWhenSet() throws {
        var beat = Beat(id: "B001", line: 1, words: "w", see: "s")
        let plain = BeatSheet(beats: [beat], script: "")
        let plainJSON = String(decoding: try plain.contractJSON(), as: UTF8.self)
        XCTAssertFalse(plainJSON.contains("\"context\""))
        XCTAssertFalse(plainJSON.contains("\"topic\""))
        beat.context = "Before. w. After."
        var sheet = BeatSheet(beats: [beat], script: "")
        sheet.topic = "Qantas · Origins"
        let back = try BeatSheet.fromContract(sheet.contractJSON())
        XCTAssertEqual(back.beats[0].context, "Before. w. After.")
        XCTAssertEqual(back.topic, "Qantas · Origins")
    }

    func testRidesInTheNoteThroughGoodJunkAndComesBackOut() {
        var beat = Beat(id: "B001", line: 1, words: "w", see: "s", note: "Why: the route matters.")
        beat.context = String(repeating: "Context words here. ", count: 30)
        let folded = BeatContext.folded(BeatSheet(beats: [beat], script: "")).beats[0]
        XCTAssertTrue(folded.note!.hasPrefix("Why: the route matters.\n\nContext: "))
        XCTAssertLessThanOrEqual(folded.note!.count, BeatContext.noteLimit)
        XCTAssertEqual(BeatContext.folded(folded), folded, "folded once")

        // As Good Junk hands it on: the context field gone, the note kept.
        var sent = folded; sent.context = nil
        let received = BeatContext.received(BeatSheet(beats: [sent], script: ""), script: nil, topic: "Qantas").beats[0]
        XCTAssertEqual(received.note, "Why: the route matters.")
        XCTAssertEqual(received.context, beat.context!.trimmingCharacters(in: .whitespaces))

        // A note with no room: left as it is; FindGood finds the context in the script instead.
        var full = Beat(id: "B002", line: 1, words: "They bought a war surplus Avro biplane.", see: "s", note: String(repeating: "n", count: 990))
        full.context = "Something."
        XCTAssertEqual(BeatContext.folded(full).note, full.note)
        full.context = nil
        let found = BeatContext.received(BeatSheet(beats: [full], script: ""), script: script, topic: "Qantas")
        XCTAssertEqual(found.topic, "Qantas")
        XCTAssertTrue(found.beats[0].context?.contains("Two former airmen") == true)
        XCTAssertEqual(found.beats[0].note, full.note)
    }

    func testSplitsOnlyItsOwnParagraph() {
        XCTAssertEqual(BeatContext.split("Context: all of it").context, "all of it")
        XCTAssertNil(BeatContext.split("Context: all of it").note)
        XCTAssertNil(BeatContext.split("No context here").context)
        XCTAssertNil(BeatContext.split(nil).note)
    }

    static let longParagraphs = """
    Qantas was born in the Queensland outback in 1920, when two former airmen, Hudson Fysh and Paul McGinness, set out to link \
    the remote towns of western Queensland with an air service, a venture that would grow into one of the oldest airlines in the world. They bought a war surplus Avro biplane and flew it from paddock \
    to paddock, carrying mail, newspapers and the occasional brave passenger across the endless grazing country. \
    The first passenger was an 84-year-old grazier. Mail paid the bills for years.

    By the fifties the Kangaroo Route ran all the way to London. The Super Constellation made the trip in four days, stopping \
    in Singapore, Karachi, Cairo and Rome along the way, with passengers sleeping in berths above the seats while the engines droned on.
    """
}
