import Foundation
import CutGoodCore

// MARK: - The urgent lane

/// A find CutGood's agent asked for mid-round (footage_find on the iPhone): Good Junk queues it as an urgent hunt of one
/// beat, filed under the reel's own production, and this lane claims it (`kinds: ["urgent"]`) beside the hunt lane and
/// the link lane, so it never waits behind a long Overlay hunt. One at a time. It searches as a hunt does (your own
/// B-roll, the Overlay library, then the web), sharing the library's run lock (counted within this app), the site rests
/// and the photo round's turn with the hunt being worked, with fewer requests at once of its own (`urgentOptions`) and a
/// shorter time limit. It's never held open for parked clips: the agent is waiting. Its notes go to the log marked as a
/// find (`urgentNotePrefix`), and Gather's strip stays on the hunt.
extension GoodJunkWorker {
    /// How Gather's log marks the urgent lane's notes: "Find for CutGood: …".
    public static let urgentNotePrefix = "Find for CutGood: "
    public static func urgentNote(_ text: String) -> String { urgentNotePrefix + text }
    /// The longest a find may search before it finishes with what it has (a dig is twenty minutes on the phone).
    static let urgentDeadline: TimeInterval = 20 * 60

    /// A find's search: no more requests at once than a small share beside the hunt, and a find's time limit.
    static func urgentOptions(_ options: FindRun.Options) -> FindRun.Options {
        var light = options
        light.hunts = min(options.hunts, 2)
        light.fetches = min(options.fetches, 2)
        light.checks = min(options.checks, 3)
        light.deadline = min(options.deadline, urgentDeadline)
        return light
    }

    /// A find's events as the app hears them: its notes marked as the find's, its project shown in the rail, its rests
    /// kept; what would make Gather take it for the hunt being searched (claimed, progress, finished…) left out.
    static func urgentEvents(_ events: @escaping @Sendable (Event) -> Void) -> @Sendable (Event) -> Void {
        { event in
            switch event {
            case .note(let text): events(.note(urgentNote(text)))
            case .project, .resting, .linked, .link: events(event)
            case .claimed, .progress, .finished, .waiting, .stopped, .own, .live: break
            }
        }
    }

    /// Finds, one at a time, beside the hunt: polls every `poll` while nothing comes, at once after one was worked.
    func urgentLane(poll: Duration = .seconds(15), events: @escaping @Sendable (Event) -> Void) async {
        while !Task.isCancelled {
            do {
                if try await claimAndFind(events: events) { continue }
            } catch is CancellationError {
                return
            } catch {
                events(.note(Self.urgentNote(error.localizedDescription)))
            }
            try? await Task.sleep(for: poll)
        }
    }

    /// Claims the next urgent hunt and works it to the end. False when there was nothing to do. A Good Junk from
    /// before finds (it refuses the kind, or hands this lane an ordinary hunt) rests the lane for half an hour; a hunt
    /// handed to it is given straight back, for the hunt lane.
    @discardableResult
    public func claimAndFind(events: @escaping @Sendable (Event) -> Void) async throws -> Bool {
        if let until = urgentPausedUntil, until > Date() { return false }
        guard urgentHunt == nil else { return false }
        let overlay = libraries.overlay
        guard FileManager.default.fileExists(atPath: overlay.root.path), overlay.info()?.kind != .music else { return false }
        // Another program (the command line) working the library goes first, and a hunt you started in the app.
        if RunLock.heldElsewhere(overlay) != nil { return false }
        if let isBusy, await isBusy() { return false }
        let id: String
        if let known = workerId { id = known } else { id = try await heartbeat() }
        let quiet = Self.urgentEvents(events)
        let claimed: (hunt: GJHunt, sheet: BeatSheet)?
        do { claimed = try await client.claimHunt(workerId: id, kinds: ["urgent"]) } catch let error as GoodJunkError where error.code == "invalid_kinds" {
            // A Good Junk from before finds: the hunt lane takes them meanwhile, as hunts.
            setUrgentPaused(Date().addingTimeInterval(30 * 60))
            quiet(.note("Good Junk doesn't know finds yet: they wait for its update, and go with the hunts meanwhile."))
            return false
        }
        guard let (hunt, sheet) = claimed else { return false }
        // Good Junk says so of every hunt it hands out (`urgent`); one that doesn't say isn't a find.
        guard hunt.urgent == true, hunt.kind != "link" else {
            setUrgentPaused(Date().addingTimeInterval(30 * 60))
            try? await client.releaseHunt(hunt.id, workerId: id)
            quiet(.note("Good Junk doesn't know finds yet: they wait for its update, and go with the hunts meanwhile."))
            return false
        }
        let projectId = Self.projectId(productionId: hunt.production_id, segmentId: hunt.segment_id)
        // Never two runs on one project: the hunt lane has this segment (it can't be a reel's own, but still).
        guard !projectIsBusy(projectId) else {
            try? await client.releaseHunt(hunt.id, workerId: id)
            return false
        }
        setUrgentHunt(hunt)
        setBusy(project: projectId, true)
        defer { setUrgentHunt(nil); setBusy(project: projectId, false) }
        do {
            try await work(hunt, sheet: sheet, workerId: id, urgent: true, events: quiet)
        } catch let error as GoodJunkError where error.code == "lease_lost" {
            forget(hunt.id)
            quiet(.note("\(Self.stopReason(error)). Stopped here; nothing more is sent for it."))
        } catch is CancellationError {
            if !isQuitting { await release(hunt, workerId: id, name: "the find for CutGood", events: quiet) }
            throw CancellationError()
        } catch {
            forget(hunt.id)
            quiet(.note("It failed: \(error.localizedDescription)"))
            try? await client.finishHunt(hunt.id, workerId: id, failed: error.localizedDescription)
        }
        return true
    }
}
