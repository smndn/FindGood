import SwiftUI
import FindGoodKit
import CutGoodCore

/// Ingest: the archive (the RAID, read only) into the B-roll library. Trips shows both sides and
/// how far each trip has got; Review is where clips are kept or rejected before copying.
struct IngestMode: View {
    @EnvironmentObject private var model: ReviewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                CapsuleSwitch(options: [.init(title: "Send home", value: ReviewModel.IngestPage.send, help: "Drop a trip folder: it goes to the home base and comes back safe to clear"),
                                        .init(title: "Trips", value: .trips, help: "What's on the RAID and how far each trip has got"),
                                        .init(title: "Review", value: .review, help: "Keep or reject clips before they're copied")],
                              selection: $model.ingestPage)
                Spacer()
                if let other = model.outsideRun {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.mini)
                        Text("A run from the command line is working on this library (\(other.what)). Runs here wait for it.")
                            .font(.system(size: 12)).foregroundStyle(Palette.muted).lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            Rule()
            switch model.ingestPage {
            case .send: VaultIngestPage()
            case .trips: TripsPage()
            case .review: ReviewPage()
            }
        }
    }
}

// MARK: - Trips

struct TripsPage: View {
    @EnvironmentObject private var model: ReviewModel
    @State private var showingSettings = false

    var body: some View {
        VStack(spacing: 0) {
            flow.padding(20)
            Rule()
            if !model.sourceConnected {
                EmptyState(title: model.sourceURL == nil ? "Choose the archive" : "The archive isn't connected",
                           detail: model.sourceURL == nil ? "Point FindGood at the RAID folder that holds your trips. It is only ever read."
                            : "Connect \(model.sourceURL!.path) to see its trips. Search works without it.",
                           action: ("Choose the archive folder…", { chooseSource() }))
            } else if model.trips.isEmpty {
                EmptyState(title: model.scanning ? "Reading the archive…" : "No trips yet",
                           detail: model.scanning ? "Listing every clip on the RAID." : "Rescan to list the trips on the RAID.",
                           action: model.scanning ? nil : ("Rescan", { model.scanSource() }))
            } else {
                tripTable
                Rule()
                actions
            }
        }
    }

    /// Archive → B-roll library, with what each side holds.
    private var flow: some View {
        let onDrive = model.clipCount(.library), toCopy = model.clipCount(.kept)
        return HStack(alignment: .center, spacing: 16) {
            side(eyebrow: "Archive · read only", title: model.sourceURL?.lastPathComponent ?? "Not chosen", connected: model.sourceConnected,
                 lines: [model.trips.isEmpty ? "" : "\(model.trips.count) trips · \(Format.count(model.trips.reduce(0) { $0 + $1.clips })) clips",
                         model.trips.isEmpty ? "" : Format.size(model.trips.reduce(Int64(0)) { $0 + $1.bytes })]) {
                Button("Rescan") { model.scanSource() }.buttonStyle(.pill(.quiet, compact: true)).disabled(!model.sourceConnected || model.scanning)
                Button("Change…") { chooseSource() }.buttonStyle(.pill(.quiet, compact: true))
            }
            VStack(spacing: 4) {
                Image(systemName: "arrow.right").font(.system(size: 18, weight: .light)).foregroundStyle(Palette.muted)
                Text("classify · review · copy").font(Palette.mono(9)).tracking(1).foregroundStyle(Palette.muted)
            }
            side(eyebrow: "B-roll library", title: model.brollInfo?.name ?? model.libraryURL?.lastPathComponent ?? "Not chosen",
                 connected: model.drives.broll,
                 lines: ["\(Format.count(onDrive)) clips on the drive · \(Format.size(model.bytes(.library)))",
                         toCopy > 0 ? "\(Format.count(toCopy)) kept, waiting to copy · \(Format.size(model.bytes(.kept)))" : "Nothing waiting to copy"]) {
                Button("Copy \(Format.count(toCopy)) kept") { model.copyKept() }
                    .buttonStyle(.pill(.ink, compact: true)).disabled(toCopy == 0 || model.job != nil || model.outsideRun != nil)
            }
        }
    }

    private func side(eyebrow: String, title: String, connected: Bool, lines: [String], @ViewBuilder buttons: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(connected ? Palette.keep : Palette.rule).frame(width: 7, height: 7)
                Eyebrow(eyebrow)
            }
            Text(title).font(Palette.display(24)).lineLimit(1)
            ForEach(lines.filter { !$0.isEmpty }, id: \.self) { Text($0).font(.system(size: 12)).foregroundStyle(Palette.muted) }
            HStack(spacing: 8) { buttons() }.padding(.top, 2)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: Metrics.radius).stroke(Palette.rule))
    }

    private var tripTable: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("").frame(width: 14)
                Eyebrow("Trip").frame(width: 250, alignment: .leading)
                Eyebrow("Stage").frame(width: 130, alignment: .leading)
                Eyebrow("Free pass").frame(width: 130, alignment: .leading)
                Eyebrow("Classified").frame(width: 130, alignment: .leading)
                Eyebrow("Kept · on drive").frame(width: 130, alignment: .leading)
                Spacer()
                Group {
                    Button("New") { model.chosenTrips = Set(model.trips.filter { $0.stage != .classified }.map(\.name)) }
                    Button("All") { model.chosenTrips = Set(model.trips.map(\.name)) }
                    Button("None") { model.chosenTrips = [] }
                }
                .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.blue)
            }
            .padding(.horizontal, 20).padding(.vertical, 8)
            Rule()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.trips) { trip in
                        TripRow(trip: trip)
                        Rule().padding(.leading, 20)
                    }
                }
            }
        }
    }

    private var actions: some View {
        let chosen = model.chosenTrips.isEmpty ? "all trips" : model.chosenTrips.count == 1 ? "1 trip" : "\(model.chosenTrips.count) trips"
        let clips = model.toClassify, per = model.perClip
        return HStack(spacing: 12) {
            Button("AI settings…") { showingSettings = true }
                .buttonStyle(.pill(.quiet, compact: true))
                .popover(isPresented: $showingSettings, arrowEdge: .top) { ClassifierSettings().environmentObject(model) }
            Text("\(modelName) · \(model.effort.rawValue)").font(Palette.mono(10)).foregroundStyle(Palette.muted)
            Spacer()
            Text("≈ \(Self.compact(clips * per.tokens)) tokens" + (per.cost > 0 ? String(format: " · ≈ $%.0f API-equivalent", Double(clips) * per.cost) : ""))
                .font(Palette.mono(10)).foregroundStyle(Palette.muted)
            Button("Free pass for \(chosen)") { model.index(localOnly: true) }
                .buttonStyle(.pill(.quiet, compact: true))
                .help("Camera, place, sun, sounds, picture changes and contact sheets, worked out on the Mac. No AI.")
            Button("Classify \(Format.count(clips)) clips") { model.index() }
                .buttonStyle(.pill(.blue, compact: true))
                .disabled(clips == 0)
                .help("Sends each new clip's contact sheet to the chosen model.")
        }
        .disabled(model.job != nil || !model.sourceConnected || model.libraryURL == nil || model.outsideRun != nil)
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(Palette.shelf)
    }

    private var modelName: String {
        FindGoodSettings.classifierName(model.model)
    }

    private func chooseSource() {
        if let url = model.chooseFolder("Choose the archive folder to read (it is never written to)") { model.sourceURL = url; model.scanSource() }
    }

    static func compact(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000) : n >= 1_000 ? "\(n / 1_000)k" : "\(n)"
    }
}

/// The model, effort and sheet settings, out of the way until wanted.
struct ClassifierSettings: View {
    @EnvironmentObject private var model: ReviewModel

    var body: some View {
        Form {
            // The picker both apps share; the same choice as Settings › Describing library clips.
            ModelChoicePicker(choice: $model.classifier, setup: model.pickerSetup(for: .classifier))
            Picker("Contact sheets", selection: $model.sheetPlan) {
                Text("Standard").tag(SheetPlan.standard)
                Text("Wide").tag(SheetPlan.wide)
                Text("Two for 10 min+").tag(SheetPlan.paged)
            }
            Toggle("At the usage limit, carry on with the other subscription", isOn: $model.useFallback)
            Stepper("\(model.jobs) clips at once", value: $model.jobs, in: 1...12)
        }
        .padding(18)
        .frame(width: 460)
    }
}

struct TripRow: View {
    @EnvironmentObject private var model: ReviewModel
    let trip: TripSummary
    @State private var hovering = false

    var body: some View {
        let chosen = model.chosenTrips.contains(trip.name)
        let usable = max(1, trip.clips - trip.problems)
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 3).fill(chosen ? Palette.blue : Color.clear).frame(width: 14, height: 14)
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(chosen ? Palette.blue : Palette.muted.opacity(0.45)))
                .overlay { if chosen { Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(.white) } }
            VStack(alignment: .leading, spacing: 2) {
                Text(trip.name).font(.system(size: 13, weight: .semibold))
                Text("\(Format.count(trip.clips)) clips · \(Format.size(trip.bytes))" + (trip.latestDay.map { " · \($0)" } ?? ""))
                    .font(Palette.mono(10)).foregroundStyle(Palette.muted)
            }
            .frame(width: 250, alignment: .leading)
            stage.frame(width: 130, alignment: .leading)
            bar(trip.analysed, usable, Palette.muted).frame(width: 130, alignment: .leading)
            bar(trip.classified, usable, Palette.blue, note: trip.stale > 0 ? "\(trip.stale) on an older prompt" : nil).frame(width: 130, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(Format.count(trip.kept)) · \(Format.count(trip.copied))").font(Palette.mono(11))
                if trip.problems > 0 || trip.skipped > 0 {
                    Text([trip.skipped > 0 ? "\(trip.skipped) talking" : nil, trip.problems > 0 ? "\(trip.problems) unreadable" : nil].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 10)).foregroundStyle(Palette.muted)
                }
            }
            .frame(width: 130, alignment: .leading)
            Spacer()
            Button("Review") { model.openReview(trip: trip.name) }
                .buttonStyle(.pill(.quiet, compact: true))
                .opacity(hovering ? 1 : 0)
                .disabled(trip.classified + trip.stale == 0)
        }
        .padding(.horizontal, 20).padding(.vertical, 9)
        .background(chosen ? Palette.blue.opacity(0.07) : hovering ? Palette.ink.opacity(0.03) : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { if chosen { model.chosenTrips.remove(trip.name) } else { model.chosenTrips.insert(trip.name) } }
    }

    private var stage: some View {
        let (title, color): (String, Color) = switch trip.stage {
        case .new: ("New", Palette.blue)
        case .analysing: ("Free pass started", Palette.muted)
        case .analysed: ("Free pass done", Palette.muted)
        case .classifying: ("Part classified", Tier.unsure.color)
        case .classified: ("Classified", Tier.definitely.color)
        }
        return Text(title.uppercased()).font(Palette.mono(9)).tracking(1).foregroundStyle(color)
            .padding(.horizontal, 7).frame(height: 18)
            .overlay(Capsule().stroke(color.opacity(0.5)))
    }

    private func bar(_ done: Int, _ of: Int, _ color: Color, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(Format.count(done)) / \(Format.count(of))").font(Palette.mono(10)).foregroundStyle(Palette.muted)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.rule)
                    Capsule().fill(color).frame(width: geometry.size.width * CGFloat(min(done, of)) / CGFloat(max(1, of)))
                }
            }
            .frame(width: 110, height: 3)
            if let note { Text(note).font(.system(size: 10)).foregroundStyle(Tier.unlikely.color) }
        }
    }
}

// MARK: - Review

struct ReviewPage: View {
    @EnvironmentObject private var model: ReviewModel
    @EnvironmentObject private var results: Results

    var body: some View {
        HStack(spacing: 0) {
            ReviewRail().frame(width: 230)
            Rule(vertical: true)
            VStack(spacing: 0) {
                header
                Rule()
                if results.hits.isEmpty {
                    EmptyState(title: "Nothing here", detail: "No clips on this shelf" + (results.query.chosen["trip"] != nil ? " for this trip." : "."), onScreen: true)
                        .background(Palette.screen)
                } else {
                    ResultsGrid()
                }
            }
            .frame(minWidth: 520)
            Rule(vertical: true)
            Group {
                if let hit = results.selectedHit { ClipDetail(record: hit.record, shot: hit.shot).id(hit.id) }
                else { EmptyState(title: "Nothing chosen", detail: "Pick a clip to see it here.") }
            }
            .frame(width: 420)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Palette.display(24))
                Text("\(Format.count(results.hits.count)) clips · \(Format.size(results.hits.reduce(Int64(0)) { $0 + $1.record.source.byteSize })) · biggest first")
                    .font(Palette.mono(10)).foregroundStyle(Palette.muted)
            }
            if let trip = results.query.chosen["trip"]?.first {
                Chip(text: "Trip: \(trip)") { results.query.chosen["trip"] = nil }
            }
            Spacer()
            Text("K keep · R reject · U undo · arrows move").font(Palette.mono(10)).foregroundStyle(Palette.muted)
            if case .tier(let tier) = results.shelf, tier != .unsure, results.hits.contains(where: { $0.record.review == nil }) {
                Button(tier <= .likely ? "Keep all undecided" : "Reject all undecided") { results.acceptSuggestions() }
                    .buttonStyle(.pill(.quiet, compact: true))
                    .help("Accept FindGood's suggestion for every clip here you haven't decided")
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
    }

    private var title: String {
        switch results.shelf {
        case .onDrive, .spoken: ""
        case .tier(let tier): tier.title
        case .kept: "Kept, to copy"
        case .library: "On the drive"
        case .skipped: "Skipped (talking)"
        case .problems: "Problems"
        }
    }
}

/// The review shelves with what each holds, and how big the library would be.
struct ReviewRail: View {
    @EnvironmentObject private var model: ReviewModel
    @EnvironmentObject private var results: Results

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Tiers").padding(.bottom, 4)
                    ForEach(Tier.allCases, id: \.self) { tier in row(.tier(tier), tier.title, tier.color) }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Library").padding(.bottom, 4)
                    row(.kept, "Kept, to copy", Palette.blue)
                    row(.library, "On the drive", Palette.keep)
                    row(.skipped, "Skipped (talking)", Palette.muted)
                    row(.problems, "Problems", Palette.danger)
                }
                summary
            }
            .padding(16)
        }
        .background(Palette.shelf)
    }

    private func row(_ shelf: Results.Shelf, _ title: String, _ color: Color) -> some View {
        let chosen = results.shelf == shelf
        return Button { results.shelf = shelf } label: {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: chosen ? .semibold : .regular))
                    Text("\(Format.count(model.clipCount(shelf))) · \(Format.size(model.bytes(shelf)))").font(Palette.mono(10)).foregroundStyle(Palette.muted)
                }
                Spacer()
            }
            .padding(.vertical, 5).padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 4).fill(chosen ? Palette.ink.opacity(0.06) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// How big the library would be if you kept the tiers from the top down.
    private var summary: some View {
        let total = model.classifiedBytes
        let top = model.bytes(.tier(.definitely)) + model.bytes(.tier(.likely))
        return VStack(alignment: .leading, spacing: 6) {
            Rule().padding(.bottom, 4)
            Eyebrow("Definitely + likely")
            Text(Format.size(top)).font(Palette.display(22))
            if total > 0 {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.rule)
                        Capsule().fill(Palette.blue).frame(width: geometry.size.width * CGFloat(Double(top) / Double(total)))
                    }
                }
                .frame(height: 3)
                Text(String(format: "%.0f%% of %@ classified", Double(top) / Double(total) * 100, Format.size(total)))
                    .font(.system(size: 11)).foregroundStyle(Palette.muted)
            }
        }
    }
}
