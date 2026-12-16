import XCTest
import AVFoundation
@testable import FindGoodKit

/// The Music library (MUSIC_LIBRARY.md section 4): tracks CutGood files with its notes are taken in from the notes alone,
/// their uses kept up to date, found by how they sound, and never treated as footage. Every library is a temp folder.
final class MusicTests: XCTestCase {
    var root: URL!
    override func setUp() { root = FileManager.default.temporaryDirectory.appendingPathComponent("findgood-music-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    /// A Music library as CutGood makes it: the folder and its label, written exactly as CutGood writes it.
    func musicLibrary() throws -> Library {
        let library = Library(root: root.appendingPathComponent("Music"))
        try FileManager.default.createDirectory(at: library.workspace, withIntermediateDirectories: true)
        try Data(#"{"schema": "findgood.library.v1", "kind": "music", "name": "Music"}"#.utf8).write(to: library.infoURL)
        return library
    }

    /// A short tone at `path` in the library, written `age` seconds ago (settled).
    @discardableResult
    func tone(_ path: String, in library: Library, hz: Double = 440, seconds: Double = 1.5, age: TimeInterval = 60) throws -> URL {
        let url = library.root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1))
        let frames = AVAudioFrameCount(seconds * 22_050)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        for i in 0..<Int(frames) { samples[i] = Float(sin(2 * .pi * hz * Double(i) / 22_050) * 0.2) }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        try self.age(url, by: age)
        return url
    }

    func age(_ url: URL, by seconds: TimeInterval) throws {
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-seconds)], ofItemAtPath: url.path)
    }

    /// CutGood's note beside `audio`, written `age` seconds ago.
    @discardableResult
    func note(_ json: String, beside audio: URL, age: TimeInterval = 60) throws -> URL {
        let url = audio.deletingLastPathComponent().appendingPathComponent(audio.lastPathComponent + ".cutgood.json")
        try Data(json.utf8).write(to: url)
        try self.age(url, by: age)
        return url
    }

    /// A note as CutGood writes it (MUSIC_LIBRARY.md section 3), with or without what was heard, and these uses.
    static func noteJSON(heard: Bool = true, uses: String = "[]", made: String = "2026-10-31T09:12:00Z") -> String {
        let heardJSON = heard ? """
            { "description": "Plucked strings tiptoe over a steady pulse; a clarinet takes the tune at 0:40.",
              "instruments": ["pizzicato strings", "clarinet"], "mood": ["playful", "curious"],
              "energy": "medium", "density": "sparse", "hasDrums": false, "hasVocals": false,
              "changes": "Builds gently; strings alone at 1:10.", "goodFor": ["walkthroughs", "light reveals"],
              "weakSpots": ["abrupt ending"], "model": "gemini-3.8-flash", "at": "2026-10-31T09:12:31.482Z" }
            """ : "null"
        return """
            { "schema": "cutgood.music-note.v1",
              "takeId": "1a2b3c4d-5e6f", "goodJunkId": "gj-77",
              "provider": "lyria", "providerName": "Lyria 3.5", "model": "lyria-3.5",
              "made": "\(made)",
              "vibe": "light and curious, plucked, steady", "why": "the tour of the upper deck",
              "prompt": "Light, curious pizzicato strings with a clarinet over a steady pulse. No drums.",
              "exclude": null, "feedback": null, "from": null,
              "madeFor": { "videoId": "v1", "videoTitle": "Qantas A380 Farewell", "segmentId": "s2", "segmentTitle": "The upper deck",
                           "fromSeconds": 0, "toSeconds": 29.2 },
              "measured": { "seconds": 81.5, "tempoBPM": 92.0, "beats": 120, "bars": 30 },
              "heard": \(heardJSON),
              "uses": \(uses) }
            """
    }

    static let name = "Made/2026-10/2026-10-31 light and curious, plucked, steady · Lyria 3.5 · 1a2b3c4d.wav"

    // MARK: The library

    func testCutGoodsLabelReadsAsTheMusicLibrary() throws {
        let library = try musicLibrary()
        XCTAssertEqual(library.info()?.kind, .music, "CutGood writes only schema, kind and name")
        XCTAssertEqual(library.info()?.name, "Music")
        XCTAssertThrowsError(try library.label(.overlay), "a Music library never becomes footage")
        XCTAssertNoThrow(try library.label(.music))
        XCTAssertFalse(LibraryInfo.Kind.music.isFootage)
        XCTAssertEqual(LibraryInfo.Kind.footage, [.broll, .overlay])
    }

    // MARK: Taking tracks in

    func testATrackWithItsNoteIsTakenInFromTheNoteAlone() async throws {
        let library = try musicLibrary()
        let audio = try tone(Self.name, in: library)
        let noteURL = try note(Self.noteJSON(), beside: audio)
        let noteBytes = try Data(contentsOf: noteURL)

        let found = MusicTracks.pending(in: library, records: library.loadRecords())
        XCTAssertFalse(found.unsettled)
        XCTAssertEqual(found.pending.map(\.why), [.new])
        let record = try await MusicTracks.takeIn(try XCTUnwrap(found.pending.first), library: library)

        let size = try XCTUnwrap(try audio.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertEqual(record.id, try Fingerprint.id(of: audio, byteSize: Int64(size)), "the same id hashing as every clip")
        XCTAssertEqual(record.schema, ClipRecord.currentSchema)
        XCTAssertEqual(record.source.relativePath, Self.name)
        XCTAssertEqual(record.library?.relativePath, Self.name)
        XCTAssertEqual(try XCTUnwrap(record.media?.durationSeconds), 1.5, accuracy: 0.05)
        XCTAssertEqual(record.media?.codec, "pcm")
        XCTAssertEqual(record.media?.width, 0, "sound only")
        let music = try XCTUnwrap(record.music)
        XCTAssertEqual(music.takeId, "1a2b3c4d-5e6f")
        XCTAssertEqual(music.maker, "Lyria 3.5")
        XCTAssertEqual(music.vibe, "light and curious, plucked, steady")
        XCTAssertEqual(music.madeFor?.videoTitle, "Qantas A380 Farewell")
        XCTAssertEqual(music.madeFor?.toSeconds, 29.2)
        XCTAssertEqual(music.tempo, 92)
        XCTAssertEqual(music.measured?.bars, 30)
        XCTAssertEqual(music.heard?.mood, ["playful", "curious"])
        XCTAssertEqual(music.heard?.hasDrums, false)
        XCTAssertEqual(music.heard?.at, "2026-10-31T09:12:31.482Z", "the listener's date kept as written")
        XCTAssertEqual(music.made, ISO8601DateFormatter().date(from: "2026-10-31T09:12:00Z"))
        XCTAssertNil(record.usage, "not used yet")
        XCTAssertNil(record.classification, "no AI is asked")
        XCTAssertNil(record.sheet, "no contact sheet for sound")

        // The record is the sidecar beside the track and the catalog entry, and reads back the same.
        // (Compared as written: records keep whole seconds.)
        let sidecar = library.root.appendingPathComponent(Self.name + ".findgood.json")
        let written = try FileIO.encoder.encode(record)
        XCTAssertEqual(try FileIO.encoder.encode(FileIO.decoder.decode(ClipRecord.self, from: Data(contentsOf: sidecar))), written)
        XCTAssertEqual(try FileIO.encoder.encode(XCTUnwrap(library.record(record.id))), written)
        XCTAssertEqual(try Data(contentsOf: noteURL), noteBytes, "FindGood never writes into CutGood's note")
        XCTAssertTrue(MusicTracks.pending(in: library, records: library.loadRecords()).pending.isEmpty, "nothing more to do")
        XCTAssertEqual(MusicTracks.present(library.loadRecords(), in: library).map(\.id), [record.id])
    }

    func testATrackNotHeardOrWithoutANoteKeepsWhatCanBeKnown() async throws {
        let library = try musicLibrary()
        // Heard null: the listener failed, the rest of the note stands.
        let unheard = try tone("Made/2026-10/2026-10-30 hushed · Lyria 3.5 · aaaa1111.wav", in: library, hz: 330)
        try note(Self.noteJSON(heard: false), beside: unheard)
        // Dropped in by hand: no note at all.
        let dropped = try tone("Made/2026-10/my own bed.wav", in: library, hz: 550, seconds: 2)

        for item in MusicTracks.pending(in: library, records: library.loadRecords()).pending {
            _ = try await MusicTracks.takeIn(item, library: library)
        }
        let records = library.loadRecords()
        let heardless = try XCTUnwrap(records.first { $0.source.relativePath.contains("hushed") })
        XCTAssertNil(heardless.music?.heard)
        XCTAssertEqual(heardless.music?.vibe, "light and curious, plucked, steady")
        XCTAssertEqual(MusicSearch.filter(records, MusicQuery(text: "plucked")).map(\.id), [heardless.id], "found by its vibe")

        let byHand = try XCTUnwrap(records.first { $0.source.relativePath.hasSuffix("my own bed.wav") })
        XCTAssertNotNil(byHand.music, "still a track")
        XCTAssertNil(byHand.music?.heard)
        XCTAssertNil(byHand.music?.vibe)
        XCTAssertNil(byHand.music?.noteRead)
        XCTAssertEqual(try XCTUnwrap(byHand.media?.durationSeconds), 2, accuracy: 0.05)
        XCTAssertEqual(byHand.media?.codec, "pcm")
        XCTAssertTrue(MusicTracks.pending(in: library, records: records).pending.isEmpty)

        // CutGood's note can come after the track (it's written once the copy is done): it's read then.
        try note(Self.noteJSON(), beside: dropped)
        let late = MusicTracks.pending(in: library, records: library.loadRecords()).pending
        XCTAssertEqual(late.map(\.why), [.note])
        let updated = try await MusicTracks.takeIn(try XCTUnwrap(late.first), library: library)
        XCTAssertEqual(updated.id, byHand.id)
        XCTAssertEqual(updated.music?.heard?.instruments, ["pizzicato strings", "clarinet"])
    }

    func testANoteJustWrittenWaitsForTheNextLook() throws {
        let library = try musicLibrary()
        let audio = try tone(Self.name, in: library)
        try note(Self.noteJSON(), beside: audio, age: 0)
        let found = MusicTracks.pending(in: library, records: [])
        XCTAssertTrue(found.unsettled)
        XCTAssertTrue(found.pending.isEmpty)
    }

    func testNewUsesInTheNoteRefreshTheRecordsUsage() async throws {
        let library = try musicLibrary()
        let audio = try tone(Self.name, in: library)
        try note(Self.noteJSON(), beside: audio, age: 120)
        let first = try await MusicTracks.takeIn(try XCTUnwrap(MusicTracks.pending(in: library, records: []).pending.first), library: library)
        XCTAssertNil(first.usage)

        // CutGood marks two sends: the segment it was made for, then another video.
        let uses = """
            [ { "videoId": "v1", "videoTitle": "Qantas A380 Farewell", "segmentId": "s2", "segmentTitle": "The upper deck",
                "at": "2026-11-02T10:00:00Z", "how": "sent" },
              { "videoId": "v9", "videoTitle": "Emirates First Class", "segmentId": "s1", "segmentTitle": "Boarding",
                "at": "2026-11-01T08:30:00.250Z", "how": "sent" } ]
            """
        let noteURL = try note(Self.noteJSON(uses: uses), beside: audio, age: 30)
        let written = try Data(contentsOf: noteURL)
        let found = MusicTracks.pending(in: library, records: library.loadRecords())
        XCTAssertEqual(found.pending.map(\.why), [.note])
        let refreshed = try await MusicTracks.takeIn(try XCTUnwrap(found.pending.first), library: library)
        XCTAssertEqual(refreshed.id, first.id)
        XCTAssertEqual(refreshed.usage?.map(\.project), ["Emirates First Class", "Qantas A380 Farewell"], "oldest first")
        XCTAssertEqual(refreshed.usage?.last?.videoId, "v1")
        XCTAssertEqual(refreshed.usage?.last?.segmentId, "s2")
        XCTAssertEqual(refreshed.usage?.last?.segmentTitle, "The upper deck")
        XCTAssertEqual(refreshed.usage?.last?.how, "sent")
        XCTAssertEqual(MusicSearch.videos(refreshed), ["Emirates First Class", "Qantas A380 Farewell"])
        XCTAssertEqual(try XCTUnwrap(refreshed.library?.copiedAt).timeIntervalSince1970,
                       try XCTUnwrap(first.library?.copiedAt).timeIntervalSince1970, accuracy: 1, "the same file, taken in once")
        XCTAssertEqual(try Data(contentsOf: noteURL), written, "the note is only read")
        XCTAssertTrue(MusicTracks.pending(in: library, records: library.loadRecords()).pending.isEmpty)
        XCTAssertEqual(MusicSearch.filter(library.loadRecords(), MusicQuery(use: .used)).count, 1)
    }

    func testAMovedTrackKeepsItsRecord() async throws {
        let library = try musicLibrary()
        let audio = try tone(Self.name, in: library)
        let noteURL = try note(Self.noteJSON(), beside: audio)
        let first = try await MusicTracks.takeIn(try XCTUnwrap(MusicTracks.pending(in: library, records: []).pending.first), library: library)

        let moved = library.root.appendingPathComponent("Made/Favourites/upper deck.wav")
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: audio, to: moved)
        try FileManager.default.moveItem(at: noteURL, to: moved.deletingLastPathComponent().appendingPathComponent("upper deck.wav.cutgood.json"))
        let found = MusicTracks.pending(in: library, records: library.loadRecords())
        XCTAssertEqual(found.pending.map(\.why), [.moved(from: Self.name)])
        let record = try await MusicTracks.takeIn(try XCTUnwrap(found.pending.first), library: library)
        XCTAssertEqual(record.id, first.id)
        XCTAssertEqual(record.library?.relativePath, "Made/Favourites/upper deck.wav")
        XCTAssertEqual(record.music?.vibe, first.music?.vibe)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.root.appendingPathComponent(Self.name + ".findgood.json").path),
                       "the sidecar left behind goes")
    }

    func testTheTakeInQueueTakesInOnlyMusicLibraries() async throws {
        let library = try musicLibrary()
        try note(Self.noteJSON(), beside: try tone(Self.name, in: library))
        try tone("Made/2026-09/2026-09-12 calm · ElevenLabs · bbbb2222.wav", in: library, hz: 660)
        let takeIn = MusicTakeIn()
        await takeIn.look(library)
        await takeIn.settle()
        XCTAssertEqual(MusicTracks.present(library.loadRecords(), in: library).count, 2)

        // An Overlay library's Made folder is not music; a Music library has no Yours or Memes to describe.
        let overlay = Library(root: root.appendingPathComponent("Overlay"))
        try overlay.label(.overlay)
        try tone("Made/2026-10/stray.wav", in: overlay)
        await takeIn.look(overlay)
        await takeIn.settle()
        XCTAssertTrue(overlay.loadRecords().isEmpty)
        try tone("Yours/a song.wav", in: library, hz: 770)
        let footage = TakeIn(ask: nil, transcribe: false)
        await footage.look(library)
        await footage.settle()
        XCTAssertEqual(library.loadRecords().count, 2, "the footage take-in leaves a Music library alone")
    }

    // MARK: Never footage

    func testMusicIsKeptOutOfEveryFootageJob() async throws {
        let library = try musicLibrary()
        var record = ClipRecord(id: "fg1-music", source: .init(root: library.root.path, relativePath: Self.name, byteSize: 9, modified: Date()))
        record.media = ClipRecord.Media(durationSeconds: 81.5, width: 0, height: 0)
        record.media?.codec = "mp3"
        record.library = .init(relativePath: Self.name, copiedAt: Date(timeIntervalSince1970: 0))
        record.music = try MusicNote.decoder.decode(MusicNote.self, from: Data(Self.noteJSON().utf8)).music(read: nil)
        // Even dressed as footage (a classification, an origin), a track is never footage.
        record.classification = .init(tier: .definitely, kind: .bRoll, confidence: 1, description: "playful strings", tags: [],
                                      facets: ["airlines": ["Qantas"]], quality: 4, shot: .init(type: "wide", motion: "static", creatorInFrame: false),
                                      reason: "", model: "m", effort: nil, briefId: "b", at: Date())
        record.origin = ClipRecord.Origin(url: "https://example.com", fetched: Date(timeIntervalSince1970: 0))
        try library.save(record)

        // Shot index and its sheets.
        XCTAssertFalse(ShotIndexer.covers(record))
        do {
            try await ShotIndexer(library: library).run(ai: nil) { _ in }
            XCTFail("a Music library is never shot-indexed")
        } catch {}
        // Classifying (and the contact sheets it draws), and copying kept clips.
        let source = root.appendingPathComponent("raid")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        do {
            try await Pipeline(library: library).run(source: source) { _ in }
            XCTFail("a Music library is never classified into")
        } catch {}
        XCTAssertThrowsError(try Copier(library: library).copy([]) { _ in })
        // Pruning.
        XCTAssertTrue(Pruning.candidates([record], now: Date()).isEmpty)
        // Clip search and its filters.
        let facets = SearchFacet.all(brief: .aviation)
        XCTAssertTrue(ClipSearch.filter([record], SearchQuery(), facets: facets, classifiedOnly: false).isEmpty)
        let airline = try XCTUnwrap(facets.first { $0.id == "airlines" })
        XCTAssertTrue(ClipSearch.counts([record], SearchQuery(), facet: airline, facets: facets).isEmpty)
        XCTAssertTrue(SearchCatalog(records: [record], brief: .aviation).run([record], SearchQuery(), kind: .search, shots: true, order: .best,
                                                                              classifiedOnly: false, counting: true).hits.isEmpty)
        // Hunts for CutGood: never B-roll to pick from, and not a library to hunt into.
        let overlay = Library(root: root.appendingPathComponent("Overlay"))
        try overlay.label(.overlay)
        XCTAssertNil(GoodJunkWorker.Libraries(overlay: overlay, broll: library).broll)
        XCTAssertEqual(GoodJunkWorker.Libraries(overlay: overlay, broll: overlay).broll?.root, overlay.root)
        // A link from CutGood names a footage library.
        XCTAssertEqual(ClipLink(library: .music, id: "fg1-music").kinds, [.broll, .overlay])
        XCTAssertEqual(ClipLink(library: .overlay).kinds, [.overlay, .broll])
    }

    // MARK: Searching

    /// Five tracks: heard, used, unheard, by hand, and another maker.
    static func fixtures(root: String = "/Music") throws -> [ClipRecord] {
        func track(_ id: String, _ path: String, made: String, json: String?) throws -> ClipRecord {
            var record = ClipRecord(id: id, source: .init(root: root, relativePath: path, byteSize: 2_400_000,
                                                          modified: ISO8601DateFormatter().date(from: made) ?? Date()))
            record.library = .init(relativePath: path, copiedAt: Date())
            record.media = ClipRecord.Media(durationSeconds: 81.5, width: 0, height: 0)
            if let json {
                let note = try MusicNote.decoder.decode(MusicNote.self, from: Data(json.utf8))
                record.music = note.music(read: nil)
                record.usage = note.usage
            } else {
                record.music = ClipRecord.Music()
            }
            return record
        }
        let heard = noteJSON(made: "2026-10-31T09:00:00Z")
        let used = noteJSON(uses: #"[{"videoId":"v9","videoTitle":"Emirates First Class","segmentId":"s1","segmentTitle":"Boarding","at":"2026-11-01T08:30:00Z","how":"sent"}]"#,
                            made: "2026-10-29T09:00:00Z")
            .replacingOccurrences(of: "Plucked strings tiptoe", with: "Warm cello and piano drift")
            .replacingOccurrences(of: "\"walkthroughs\"", with: "\"weddings\"")
        let unheard = noteJSON(heard: false, made: "2026-10-30T09:00:00Z")
            .replacingOccurrences(of: "light and curious, plucked, steady", with: "hushed and sparse")
            .replacingOccurrences(of: "pizzicato strings with a clarinet", with: "solo cello")
        let other = noteJSON(made: "2026-10-28T09:00:00Z")
            .replacingOccurrences(of: "\"Lyria 3.5\"", with: "\"ElevenLabs\"")
            .replacingOccurrences(of: "Qantas A380 Farewell", with: "Singapore Suites")
        return [try track("fg1-heard", "Made/2026-10/a.mp3", made: "2026-10-31T09:00:00Z", json: heard),
                try track("fg1-used", "Made/2026-10/b.mp3", made: "2026-10-29T09:00:00Z", json: used),
                try track("fg1-unheard", "Made/2026-10/c.mp3", made: "2026-10-30T09:00:00Z", json: unheard),
                try track("fg1-byhand", "Made/2026-09/my own bed.mp3", made: "2026-09-01T09:00:00Z", json: nil),
                try track("fg1-other", "Made/2026-10/d.mp3", made: "2026-10-28T09:00:00Z", json: other)]
    }

    func testMusicIsFoundByHowItSounds() throws {
        let tracks = try Self.fixtures()
        func ids(_ query: MusicQuery) -> [String] { MusicSearch.filter(tracks, query).map(\.id) }

        XCTAssertEqual(ids(MusicQuery()), ["fg1-heard", "fg1-unheard", "fg1-used", "fg1-other", "fg1-byhand"], "newest first")
        XCTAssertEqual(ids(MusicQuery(text: "tiptoe")), ["fg1-heard", "fg1-other"], "the description")
        XCTAssertEqual(ids(MusicQuery(text: "Playful pizzicato")), ["fg1-heard", "fg1-used", "fg1-other"], "mood and instruments")
        XCTAssertEqual(ids(MusicQuery(text: "wedding")), ["fg1-used"], "what it's good for")
        XCTAssertEqual(ids(MusicQuery(text: "hushed")), ["fg1-unheard"], "the vibe, when nothing was heard")
        XCTAssertEqual(ids(MusicQuery(text: "solo cello")), ["fg1-unheard"], "the prompt")
        XCTAssertEqual(ids(MusicQuery(text: "emirates")), ["fg1-used"], "a video it was used in")
        XCTAssertEqual(ids(MusicQuery(text: "singapore")), ["fg1-other"], "the video it was made for")
        XCTAssertEqual(ids(MusicQuery(text: "own bed")), ["fg1-byhand"], "a track by hand, by its name")
        XCTAssertEqual(ids(MusicQuery(text: "upper deck qantas")), ["fg1-heard", "fg1-unheard", "fg1-used"], "every word, anywhere")
        XCTAssertTrue(ids(MusicQuery(text: "trumpet")).isEmpty)

        XCTAssertEqual(ids(MusicQuery(use: .used)), ["fg1-used"])
        XCTAssertEqual(ids(MusicQuery(use: .unused)).count, 4)
        XCTAssertEqual(ids(MusicQuery(maker: "ElevenLabs")), ["fg1-other"])
        XCTAssertEqual(ids(MusicQuery(text: "cello", use: .unused)), ["fg1-unheard"])
        XCTAssertEqual(MusicSearch.makers(tracks).map(\.name), ["Lyria 3.5", "ElevenLabs"], "most first; a track by hand has no maker")
        XCTAssertTrue(MusicQuery().isEmpty)
        XCTAssertFalse(MusicQuery(use: .used).isEmpty)
    }

    func testANoteFromANewerCutGoodStillReads() throws {
        // Fields of another shape read as missing; a single word where a list was expected is a list of one.
        let json = """
            { "schema": "cutgood.music-note.v1", "provider": "lyria", "made": "2026-10-31T09:12:00.5Z",
              "exclude": ["drums", "vocals"], "measured": { "tempoBPM": "fast", "beats": 120 },
              "heard": { "description": "Soft pads.", "mood": "calm", "hasDrums": "no" },
              "uses": [ { "videoTitle": "A", "at": "not a date" } ], "somethingNew": { "x": 1 } }
            """
        let note = try MusicNote.decoder.decode(MusicNote.self, from: Data(json.utf8))
        XCTAssertEqual(note.exclude, "drums, vocals")
        XCTAssertNil(note.measured?.tempoBPM)
        XCTAssertEqual(note.measured?.beats, 120)
        XCTAssertEqual(note.heard?.mood, ["calm"])
        XCTAssertNil(note.heard?.hasDrums)
        XCTAssertNotNil(note.made, "fractions of a second read")
        XCTAssertEqual(note.usage?.first?.project, "A")
        XCTAssertEqual(note.usage?.first?.at, note.made, "a use without a date sorts as made")
        XCTAssertThrowsError(try MusicNote.decoder.decode(MusicNote.self, from: Data(#"{"schema":"something.else"}"#.utf8)))
    }
}
