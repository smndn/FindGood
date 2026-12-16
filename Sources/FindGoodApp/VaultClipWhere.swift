import SwiftUI
import FindGoodKit

/// "Where it is", in a clip's detail panel: each location with what it holds, and the ways to get the clip here,
/// fastest first. When it's already here it's one line.
struct VaultClipWhere: View {
    let record: ClipRecord
    /// The chosen shot, when a route can send just that.
    var section: ClosedRange<Double>?
    @ObservedObject var model: VaultLibrariesModel
    /// Snapshots and tests: an answer to show instead of asking the source.
    var whereabouts: VaultClipWhereabouts?
    @State private var showingAll = false

    init(record: ClipRecord, section: ClosedRange<Double>? = nil, model: VaultLibrariesModel? = nil, whereabouts: VaultClipWhereabouts? = nil) {
        self.record = record; self.section = section; self.model = model ?? .shared; self.whereabouts = whereabouts
    }

    var body: some View {
        if let found = whereabouts ?? model.source.whereIs(record, section: section) {
            VaultToneReader { tone in
                if found.isHere && !showingAll { compact(found, tone) } else { full(found, tone) }
            }
        }
    }

    // MARK: Here: one line

    private func compact(_ found: VaultClipWhereabouts, _ tone: VaultTone) -> some View {
        let here = found.places.first { $0.status == .here }
        let others = found.places.filter { $0.status == .away }.map(\.location.name)
        return Button { withAnimation(Metrics.move) { showingAll = true } } label: {
            HStack(spacing: 7) {
                VaultDot(on: true)
                Text("Here").font(.system(size: 12, weight: .semibold))
                Text("on the \(here?.location.name ?? "drive")" + (others.isEmpty ? "" : " · also on " + others.joined(separator: " and ")))
                    .font(.system(size: 12)).foregroundStyle(tone.muted).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(tone.faint)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Where else this clip is")
        .accessibilityLabel("Here, on the \(here?.location.name ?? "drive")" + (others.isEmpty ? "" : ", also on " + others.joined(separator: " and ")))
    }

    // MARK: Away: where it is, and how to get it

    private func full(_ found: VaultClipWhereabouts, _ tone: VaultTone) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                Eyebrow("Where it is", tone: tone.muted)
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(found.places) { place in placeRow(place, tone) }
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                Eyebrow("Get it", tone: tone.muted)
                if found.routes.routes.isEmpty {
                    VaultNote(symbol: "exclamationmark.triangle", text: found.routes.unavailable ?? "There's no way to get it from here right now.", caution: true)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(found.routes.routes.enumerated()), id: \.offset) { index, route in
                            if index > 0 { Rule(color: tone.rule) }
                            routeRow(route, fastest: index == 0, found, tone)
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 8).fill(tone.card))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(tone.rule))
                    if model.getting == record.id {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(model.getProgress ?? "Starting…").font(.system(size: 11.5)).foregroundStyle(tone.muted).monospacedDigit()
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(tone.shelf))
        .accessibilityElement(children: .contain)
    }

    private func placeRow(_ place: VaultClipWhereabouts.Place, _ tone: VaultTone) -> some View {
        let name = place.location.name
        let (text, detail, tag): (String, String?, String?) = switch place.status {
        case .here: ("Here", "on the \(name)", nil)
        case .away: ("On \(name)", place.online ? role(place.location) : (place.location.kind == .volume ? "switched off" : "can't reach it now"), nil)
        case .onlyCopy: ("On \(name)", place.online ? role(place.location) : "switched off", "Only copy")
        case .notBackedUp: ("Not backed up yet", "not on \(name)", nil)
        case .notHere: ("Not on the \(name)", nil, nil)
        }
        let present = place.status == .here || place.status == .away || place.status == .onlyCopy
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            VaultDot(on: present && place.online, dashed: !present).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 3.5 }
            Text(text).font(.system(size: 12.5, weight: present ? .semibold : .regular))
                .foregroundStyle(present ? tone.ink : (place.status == .notBackedUp ? tone.caution : tone.muted))
            if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(tone.muted) }
            Spacer(minLength: 4)
            if let tag {
                Text(tag.uppercased()).font(Palette.mono(9)).tracking(1).foregroundStyle(tone.caution)
                    .padding(.horizontal, 6).frame(height: 17)
                    .background(Capsule().fill(tone.caution.opacity(0.12)))
                    .help("No other checked copy exists yet. It can't be removed from here.")
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func role(_ location: VaultLocation) -> String {
        switch location.role {
        case .master: "the master copy"
        case .mirror: "a travel copy"
        case .backup: "backed up"
        }
    }

    private func routeRow(_ route: VaultRoute, fastest: Bool, _ found: VaultClipWhereabouts, _ tone: VaultTone) -> some View {
        let name = found.names[route.locationId] ?? route.locationId
        let words = LibraryWords.route(route, name: name, section: route.canSendSection ? found.section : nil)
        let busy = model.getting == record.id
        return Button {
            Task { await model.get(route, clipId: record.id) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol(route)).font(.system(size: 12)).foregroundStyle(fastest ? tone.accent : tone.muted).frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(words).font(.system(size: 12.5, weight: fastest ? .semibold : .regular)).foregroundStyle(tone.ink)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 5) {
                        if fastest { Text("FASTEST").font(Palette.mono(8.5)).tracking(1).foregroundStyle(tone.accent) }
                        Text(LibraryWords.size(route.bytes) + (route.canSendSection && found.section != nil ? " · just that stretch" : " · the whole clip"))
                            .font(.system(size: 10.5)).foregroundStyle(tone.faint)
                    }
                }
                Spacer(minLength: 6)
                Text(LibraryWords.time(route.estimatedSeconds)).font(.system(size: 12, weight: .medium)).monospacedDigit()
                    .foregroundStyle(fastest ? tone.ink : tone.muted)
                    .frame(minWidth: 64, alignment: .trailing)
            }
            .padding(.horizontal, 11).padding(.vertical, 8)
            .background(fastest ? tone.accent.opacity(tone.dark ? 0.1 : 0.05) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .help(route.kind == .drive ? "Google Drive sends whole files." : route.canSendSection ? "The Studio cuts out just this stretch and sends it." : "")
        .accessibilityLabel("\(words), \(LibraryWords.time(route.estimatedSeconds))" + (fastest ? ", fastest" : ""))
    }

    private func symbol(_ route: VaultRoute) -> String {
        switch route.kind {
        case .local: "externaldrive"
        case .base: route.canSendSection ? "scissors" : "macstudio"
        case .drive: "icloud.and.arrow.down"
        }
    }
}
