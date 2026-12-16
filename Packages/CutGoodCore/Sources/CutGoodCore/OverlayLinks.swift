import Foundation

// A link pasted on the overlay timeline (docs/OWN_MEDIA.md, "Pasting a link"): the link and the time asked for
// go to Good Junk as a one-beat `link` job (link contract v1), which the FindGood Mac with the Overlay drive
// fetches whole into `Yours/` or `Memes/` and answers with one result. This file is the pure part: reading
// the link and its time, the job's sheet, the clip waiting for it, and what happens when the result comes.

/// One link sent to be fetched, as `pipeline.json` keeps it (`OverlayPipelineState.links`) so a relaunch follows it on.
public struct LinkJob: Codable, Equatable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable {
        /// Asked for; the job is on its way to Good Junk.
        case sending
        /// The job is out (`huntId`), followed until it ends.
        case fetching
        case done
        /// It ended without the file (`message` says why); Retry sends it again.
        case failed
    }
    /// `L001`, unique in the segment.
    public var id: String
    public var url: String
    /// The time asked for, in seconds into the video; nil: from the start, the whole of it.
    public var start: Double?
    public var end: Double?
    /// "overlay" or "meme" (`OverlayOwnMedia.Shelf.rawValue`).
    public var shelf: String
    /// The beat the link is an option on; nil when it is only saved to the library.
    public var beatId: String?
    /// The clip it is for: the one selected, or the placeholder made for it.
    public var clipId: String?
    /// What that clip played when the link was asked for (its source's clip id): the result goes in it only while
    /// it still plays that (`OverlayLinks.applied`).
    public var expect: String?
    public var status: Status
    /// Good Junk's id, once sent.
    public var huntId: String?
    public var askedAt: Date
    public var sentAt: Date?
    public var finishedAt: Date?
    /// What it is waiting on, or why it failed, in words.
    public var message: String?
    /// The fetched clip's id, once it came.
    public var resultClipId: String?
    /// The timeline has used the result in its clip or kept it as an option: nothing more to do.
    public var applied: Bool?
    /// Whether the timeline played it in its clip (false: it waits as a new option, marked NEW until `seen`).
    public var used: Bool?
    public var seen: Bool?
}
