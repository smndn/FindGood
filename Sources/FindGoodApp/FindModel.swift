import SwiftUI
import FindGoodKit
import CutGoodCore

/// Find's runs: breaking a script into beats, and hunting. One at a time, apart from B-roll
/// ingest, so a long hunt never holds up the archive.
extension ReviewModel {
    var findRunning: Bool { findTask != nil }

    func findOptions() -> FindRun.Options {
        var options = FindRun.Options()
        // The finder, checker and clip check with their backups, as Settings has them (the same as the command line's).
        FindGoodSettings().applyChoices(to: &options)
        options.hunts = webSearches
        options.fetch.cookiesFrom = cookiesFrom.isEmpty ? nil : cookiesFrom
        options.fetch.routes = routes
        options.deadline = huntDeadline
        FindGoodSettings().applyLimits(to: &options)
        return options
    }

    /// Breaks the chosen project's script into beats, then shows them. Edits made meanwhile go
    /// through the run's book, so the new beats land on the project as it is by then.
    func breakIntoBeats() {
        guard let overlay = overlayLibrary, let project, !findRunning else { return }
        saveProjectsNow()
        let run = FindRun(library: overlay, options: findOptions())
        let reloadGeneration = overlayReloadGeneration
        let runGeneration = findRunGeneration + 1
        let book = ProjectBook(project, store: FindProjects(library: overlay)) { [weak self] event in
            Task { @MainActor in
                guard let self, self.overlayLibrary?.root == overlay.root,
                      self.overlayReloadGeneration == reloadGeneration, self.findRunGeneration == runGeneration else { return }
                self.findEvent(event)
            }
        }
        findBook = book
        startFind("Breaking the script into beats…", projectId: project.id) { events in
            let project = try await run.breakIntoBeats(book, events: events)
            await MainActor.run {
                guard self.overlayLibrary?.root == overlay.root, self.overlayReloadGeneration == reloadGeneration, self.findRunGeneration == runGeneration else { return }
                self.projectPage = .beats
                self.selectedBeat = project.sheet?.beats.first { !$0.skip }?.id
            }
        }
    }

    /// Hunts for the chosen project's beats still short of options (or just `beats`).
    func hunt(beats: Set<String>? = nil) {
        guard let overlay = overlayLibrary, let project, !findRunning else { return }
        saveProjectsNow()
        let run = FindRun(library: overlay, options: findOptions())
        let reloadGeneration = overlayReloadGeneration
        let runGeneration = findRunGeneration + 1
        let book = ProjectBook(project, store: FindProjects(library: overlay)) { [weak self] event in
            Task { @MainActor in
                guard let self, self.overlayLibrary?.root == overlay.root,
                      self.overlayReloadGeneration == reloadGeneration, self.findRunGeneration == runGeneration else { return }
                self.findEvent(event)
            }
        }
        findBook = book
        let label = beats.map { $0.count == 1 ? "Hunting for \($0.first!)…" : "Hunting for \($0.count) beats…" } ?? "Hunting…"
        startFind(label, projectId: project.id) { events in
            try await run.hunt(book, beats: beats, events: events)
        }
    }

    func startFind(_ label: String, projectId: String, _ work: @escaping @Sendable (@escaping @Sendable (FindRun.Event) -> Void) async throws -> Void) {
        findRunGeneration += 1
        let generation = findRunGeneration
        findJob = label
        findStarted = Date()
        findOutcome = nil
        findPaused = nil
        findLive.value = nil
        findLog.add("\(label.hasSuffix("…") ? String(label.dropLast()) : label): \(projects.first { $0.id == projectId }?.name ?? projectId), finder \(FindRun.words(finder)), checker \(FindRun.words(checker)), clip checks \(FindRun.words(clipCheck)).")
        findProjectId = projectId
        let originalLibrary = overlayLibrary
        let root = originalLibrary?.root, reloadGeneration = overlayReloadGeneration
        let events: @Sendable (FindRun.Event) -> Void = { [weak self] event in Task { @MainActor in
            guard let self, self.overlayLibrary?.root == root, self.overlayReloadGeneration == reloadGeneration, self.findRunGeneration == generation else { return }
            self.findEvent(event)
        } }
        findTask = Task { [self] in
            do {
                try await work(events)
                finishFind(nil, library: originalLibrary, reloadGeneration: reloadGeneration, generation: generation)
            } catch is CancellationError {
                finishFind("Stopped. Hunt again to carry on where it left off.", library: originalLibrary, reloadGeneration: reloadGeneration, generation: generation)
            } catch {
                finishFind("Failed: \(error.localizedDescription)", library: originalLibrary, reloadGeneration: reloadGeneration, generation: generation)
            }
        }
    }

    func stopFind() { findTask?.cancel() }

    /// The Find run as the Find bar shows it (`FindStatus`), with the hunt's live board.
    func findStatus(live: FindRun.Live?) -> ProcessStatus {
        FindStatus.make(title: findJob ?? "Last run", running: findTask != nil, started: findStarted, outcome: findOutcome, paused: findPaused,
                        live: live, project: projects.first { $0.id == findProjectId } ?? project, resting: resting, parked: parked,
                        models: ["Finder \(FindRun.words(finder))", "Checker \(FindRun.words(checker))", "Clip checks \(FindRun.words(clipCheck))"])
    }

    /// Library reloads detach the old run's UI ownership before a replacement run can start.
    func invalidateFindRun() {
        findRunGeneration += 1
        findTask?.cancel()
        clearFindRun()
    }

    private func clearFindRun() {
        findJob = nil
        findTask = nil
        findBook = nil
        findProjectId = nil
        resting = [:]
        parked = [:]
        findLive.value = nil
    }

    private func finishFind(_ message: String?, library: Library?, reloadGeneration: Int, generation: Int) {
        // Snapshot only the library that this run wrote, including when its UI was replaced.
        if let library { Task.detached { _ = library.loadRecords(refreshingSnapshot: true) } }
        guard findRunGeneration == generation, overlayReloadGeneration == reloadGeneration,
              overlayLibrary?.root == library?.root else { return }
        findOutcome = message ?? findPaused.map { "Paused: both AIs hit their usage limits (\($0))." } ?? "Finished."
        findLog.add(findOutcome!, level: message?.hasPrefix("Failed") == true ? .error : .info)
        flushRecordChanges()
        clearFindRun()
    }

    func findEvent(_ event: FindRun.Event) {
        switch event {
        case .note(let text):
            findLog.add(text, level: text.hasPrefix("Couldn't") ? .warning : .info)
        case .live(let live):
            if findTask != nil { findLive.value = live }
        case .project(let project):
            let before = projects.first { $0.id == project.id }
            if let index = projects.firstIndex(where: { $0.id == project.id }) { projects[index] = project } else { projects.insert(project, at: 0) }
            if before?.sheet != project.sheet { refreshOwnFootage() }
            loadFoundRecords(project)
        case .resting(let site, let until):
            resting[site] = until
            findLog.add("\(site) asked FindGood to slow down; it rests until \(until.formatted(date: .omitted, time: .shortened)) and the next route takes over.", level: .warning)
        case .parked(let site, let until):
            if parked[site] == nil {
                findLog.add("\(FindRun.siteName(site)) is resting on every route until \(until.formatted(date: .omitted, time: .shortened)); its clips wait and the hunt carries on.", level: .warning)
            }
            parked[site] = until
        case .paused(let detail):
            findPaused = detail
            findLog.add("Both AIs hit their usage limits (\(detail)). Hunt again later to carry on.", level: .error)
        }
    }

    /// Records the hunt just fetched or checked, read off the drive so they show at once.
    private func loadFoundRecords(_ project: FindProject) {
        guard let overlay = overlayLibrary else { return }
        // A checked candidate can be reclassified without changing its status. Read all
        // available records for this project and publish the complete batch once.
        let ids = Set(project.candidates.filter { $0.status == .fetched || $0.status == .checked }.compactMap(\.recordId))
        foundRecordsGeneration += 1
        let generation = foundRecordsGeneration
        let reloadGeneration = overlayReloadGeneration
        foundRecordsTask?.cancel()
        guard !ids.isEmpty else { foundRecordsTask = nil; return }
        foundRecordsTask = Task.detached { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let loaded = ids.compactMap { try? overlay.record($0) }
            await MainActor.run {
                guard let self, !Task.isCancelled, self.overlayLibrary?.root == overlay.root,
                      self.foundRecordsGeneration == generation, self.overlayReloadGeneration == reloadGeneration else { return }
                var updated = self.overlayRecords
                for record in loaded {
                    if let index = updated.firstIndex(where: { $0.id == record.id }) { updated[index] = record }
                    else { updated.append(record) }
                }
                if updated != self.overlayRecords { self.changing(.overlay, Set(loaded.map(\.id))) { self.overlayRecords = updated } }
            }
        }
    }

    /// The Overlay record a candidate was fetched into.
    func record(for candidate: Candidate) -> ClipRecord? {
        candidate.recordId.flatMap { id in overlayRecords.first { $0.id == id } }
    }

    func decide(_ candidateId: String, _ decision: ClipRecord.Review.Decision?) {
        updateProject { project in
            if let index = project.candidates.firstIndex(where: { $0.id == candidateId }) { project.candidates[index].decision = decision }
        }
        // The source list learns from it: a kept clip's channel is trusted, a rejected creator denied.
        guard let decision, let overlay = overlayLibrary, let candidate = project?.candidate(candidateId) else { return }
        let origin = record(for: candidate)?.origin
        var who = candidate.identity
        who.channel = origin?.channel ?? who.channel
        who.channelId = origin?.channelId ?? who.channelId
        who.handle = origin?.handle ?? who.handle
        who.verified = origin?.verified ?? who.verified
        let tier = origin?.tier ?? candidate.sourceTier
        Task.detached { overlay.learnSource(who, decision: decision, tier: tier) }
    }

    func editBeat(_ beatId: String, _ change: @escaping @Sendable (inout Beat) -> Void) {
        updateProject { project in
            if let index = project.sheet?.beats.firstIndex(where: { $0.id == beatId }) { change(&project.sheet!.beats[index]) }
        }
    }

    /// Your B-roll for every beat of the chosen project, worked out in the background: a free,
    /// local search, redone when the beats or the B-roll change.
    func refreshOwnFootage() {
        ownFootageTask?.cancel()
        guard let sheet = project?.sheet, let catalog = catalogs[.broll] else { ownFootage = [:]; return }
        let records = self.records
        ownFootageTask = Task.detached(priority: .utility) { [weak self] in
            var found: [String: [SearchHit]] = [:]
            let airlines = OwnFootage.airlines(records)
            for beat in sheet.beats where !beat.skip {
                guard !Task.isCancelled else { return }
                let hits = FindRun.ownFootage(for: beat, sheet: sheet, catalog: catalog, records: records, airlines: airlines)
                if !hits.isEmpty { found[beat.id] = hits }
            }
            let result = found
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.ownFootage = result
            }
        }
    }
}
