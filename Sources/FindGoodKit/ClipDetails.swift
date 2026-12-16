import Foundation

/// A clip's transcript and shot index: the two big parts of a record (docs/PERFORMANCE.md, "Lazy details"). A record read
/// from its file has them decoded. A record started from the record index (`RecordIndex`) has neither: only whether
/// they're there and the shot index's described shots (`indexSpans`, all search and ordering need) are known, and the
/// rest is read from the index the first time something asks for it (the clip's detail, a save, a hunt, a delivery).
/// So opening a library and browsing it never decode them.
///
/// Shared by copies of a record until one of them changes (`ClipRecord` copies it first): value semantics for
/// `transcript` and `shotIndex`. Thread-safe.
final class ClipDetails: @unchecked Sendable, Equatable {
    private let lock = NSLock()
    private var decoded: Bool
    private var _transcript: ClipTranscript?
    private var _shotIndex: ShotIndex?
    /// Where the parts are kept while not decoded.
    private var ref: RecordIndex.Ref?
    private var _hasTranscript: Bool
    private var _hasShotIndex: Bool
    /// `shotIndex?.spans()` once worked out (or as the index kept it); nil until then.
    private var _spans: [ClipRecord.ShotSpan]??

    init() { decoded = true; _hasTranscript = false; _hasShotIndex = false; _spans = .some(nil) }

    init(transcript: ClipTranscript?, shotIndex: ShotIndex?) {
        decoded = true; _transcript = transcript; _shotIndex = shotIndex
        _hasTranscript = transcript != nil; _hasShotIndex = shotIndex != nil
        _spans = shotIndex == nil ? .some(nil) : nil
    }

    /// Still to be read from the record index.
    init(ref: RecordIndex.Ref, hasTranscript: Bool, hasShotIndex: Bool, spans: [ClipRecord.ShotSpan]??) {
        decoded = false; self.ref = ref; _hasTranscript = hasTranscript; _hasShotIndex = hasShotIndex
        _spans = hasShotIndex ? spans : .some(nil)
    }

    var isDecoded: Bool { lock.withLock { decoded } }
    var indexRef: RecordIndex.Ref? { lock.withLock { decoded ? nil : ref } }

    var transcript: ClipTranscript? { lock.withLock { materialize(); return _transcript } }
    var shotIndex: ShotIndex? { lock.withLock { materialize(); return _shotIndex } }
    var hasTranscript: Bool { lock.withLock { _hasTranscript } }
    var hasShotIndex: Bool { lock.withLock { _hasShotIndex } }

    /// The shot index's described shots, worked out once (from the index when it kept them).
    var indexSpans: [ClipRecord.ShotSpan]? {
        lock.withLock {
            if let known = _spans { return known }
            materialize()
            let spans = _shotIndex?.spans()
            _spans = .some(spans)
            return spans
        }
    }

    /// What the spoken search needs, without decoding the shot index: the transcript when it's decoded, nil when it is
    /// still in the index (the caller reads transcripts from the index in one go, `RecordIndex.transcripts`).
    var decodedTranscript: ClipTranscript?? { lock.withLock { decoded ? .some(_transcript) : nil } }

    func setTranscript(_ value: ClipTranscript?) {
        lock.withLock { materialize(); _transcript = value; _hasTranscript = value != nil }
    }

    func setShotIndex(_ value: ShotIndex?) {
        lock.withLock { materialize(); _shotIndex = value; _hasShotIndex = value != nil; _spans = value == nil ? .some(nil) : nil }
    }

    func copy() -> ClipDetails {
        lock.withLock {
            if decoded {
                let copy = ClipDetails(transcript: _transcript, shotIndex: _shotIndex)
                copy._spans = _spans
                return copy
            }
            return ClipDetails(ref: ref!, hasTranscript: _hasTranscript, hasShotIndex: _hasShotIndex, spans: _spans)
        }
    }

    /// Reads the parts from the index (the lock is held). A row that's gone or changed falls back to the record's file.
    private func materialize() {
        guard !decoded, let ref else { return }
        let parts = RecordIndex.shared.details(ref)
        _transcript = parts.transcript; _shotIndex = parts.shotIndex
        _hasTranscript = parts.transcript != nil; _hasShotIndex = parts.shotIndex != nil
        if parts.shotIndex == nil { _spans = .some(nil) }
        decoded = true
        self.ref = nil
    }

    static func == (a: ClipDetails, b: ClipDetails) -> Bool {
        if a === b { return true }
        if let x = a.indexRef, let y = b.indexRef, x == y { return true }
        return a.transcript == b.transcript && a.shotIndex == b.shotIndex
    }
}
