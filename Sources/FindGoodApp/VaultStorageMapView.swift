import SwiftUI
import FindGoodKit

/// The top of the Libraries page: this Mac's part, where everything lives (travel mirror ⇄ home base → Drive backup,
/// and Good Junk holding none of it), and what's left to set up, each step with the button that does it.
struct VaultStorageMapPanel: View {
    let map: VaultStorageMap
    var act: (VaultStorageMap.Step.Action) -> Void = { _ in }
    /// Folded to its one-line summary (remembered per Mac; the page works the same either way).
    @AppStorage("vault.mapFolded") private var folded = false

    var body: some View {
        VaultToneReader { tone in
            VStack(alignment: .leading, spacing: 0) {
                header(tone)
                if !folded {
                    Rule(color: tone.rule)
                    VStack(alignment: .leading, spacing: 16) {
                        places(tone)
                        goodJunk(tone)
                        if !map.isSetUp || map.steps.contains(where: { $0.state == .optional }) { steps(tone) }
                    }
                    .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 18)
                    .transition(.opacity)
                }
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(tone.card))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(tone.rule))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Where everything lives")
        }
    }

    // MARK: This Mac

    private func header(_ tone: VaultTone) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: map.role.symbol).font(.system(size: 20, weight: .light)).foregroundStyle(tone.accent)
                .frame(width: 42, height: 42)
                .background(RoundedRectangle(cornerRadius: 9).fill(tone.accent.opacity(tone.dark ? 0.14 : 0.08)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Eyebrow("This Mac · " + map.role.title, tone: tone.muted)
                    if !map.isSetUp {
                        Text("\(map.stepsDone) OF \(map.steps.count) SET UP").font(Palette.mono(9)).tracking(1.1).foregroundStyle(tone.caution)
                    } else if !map.steps.isEmpty {
                        Text("ALL SET UP").font(Palette.mono(9)).tracking(1.1).foregroundStyle(tone.good)
                    }
                }
                Text(map.role.headline).font(Palette.display(21)).accessibilityAddTraits(.isHeader)
                if !folded {
                    Text(map.role.detail).font(.system(size: 12)).foregroundStyle(tone.muted).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 760, alignment: .leading)
                }
            }
            Spacer(minLength: 12)
            Button { withAnimation(Metrics.move) { folded.toggle() } } label: {
                Label(folded ? "Where Everything Lives" : "Fold", systemImage: folded ? "chevron.down" : "chevron.up")
            }
            .buttonStyle(.pill(tone.quiet, compact: true))
            .help(folded ? "Show where each part of your libraries lives, and what's left to set up" : "Fold the map away")
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    // MARK: Places

    private func places(_ tone: VaultTone) -> some View {
        let mirror = map.place(.travelMirror), base = map.place(.homeBase), backup = map.place(.driveBackup)
        // Always side by side (the page is never narrower than about 1000 points): the road, home, and the copy off-site.
        return HStack(alignment: .top, spacing: 0) {
            if let mirror { VaultPlaceColumn(place: mirror).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top) }
            connector("syncs", symbol: "arrow.left.arrow.right", tone)
            if let base { VaultPlaceColumn(place: base).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top) }
            connector("copies", symbol: "arrow.right", tone)
            if let backup { VaultPlaceColumn(place: backup).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func connector(_ words: String, symbol: String, _ tone: VaultTone) -> some View {
        VStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
            Text(words.uppercased()).font(Palette.mono(8)).tracking(1)
        }
        .foregroundStyle(tone.faint)
        .frame(width: 54)
        .padding(.top, 34)
        .accessibilityHidden(true)
    }

    private func goodJunk(_ tone: VaultTone) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "person.crop.circle.badge.checkmark").font(.system(size: 11)).foregroundStyle(tone.muted)
            (Text("Good Junk  ").font(.system(size: 12, weight: .semibold)) + Text(VaultWhereWords.goodJunk).font(.system(size: 12)))
                .foregroundStyle(tone.ink.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: Metrics.radius).stroke(tone.rule, style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
        .accessibilityElement(children: .combine)
    }

    // MARK: Setting up

    private func steps(_ tone: VaultTone) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow(map.isSetUp ? "Also worth doing" : "Setting up", tone: tone.muted)
            VStack(spacing: 0) {
                ForEach(Array(map.steps.enumerated()), id: \.element.id) { index, step in
                    if index > 0 { Rule(color: tone.rule) }
                    stepRow(index + 1, step, tone)
                }
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(tone.paper.opacity(tone.dark ? 0.5 : 0.6)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(tone.rule))
        }
    }

    private func stepRow(_ n: Int, _ step: VaultStorageMap.Step, _ tone: VaultTone) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                switch step.state {
                case .done:
                    Circle().fill(tone.good)
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(tone.paper)
                case .next:
                    Circle().stroke(tone.accent, lineWidth: 1.5)
                    Text("\(n)").font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(tone.accent)
                case .optional, .later:
                    Circle().stroke(tone.off, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                    Text("\(n)").font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(tone.muted)
                }
            }
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(step.title).font(.system(size: 12.5, weight: step.state == .next ? .semibold : .medium))
                        .foregroundStyle(step.state == .done || step.state == .next ? tone.ink : tone.muted)
                    if step.state == .optional { tag("OPTIONAL", tone.muted) }
                    if step.state == .later { tag("LATER", tone.muted) }
                }
                Text(step.detail).font(.system(size: 11.5)).foregroundStyle(tone.muted).lineLimit(2).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let action = step.action, let title = step.actionTitle, step.state != .done || step.id == "backup" {
                Button(title) { act(action) }
                    .buttonStyle(.pill(step.state == .next ? tone.primary : tone.quiet, compact: true))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(n), \(spoken(step.state)). \(step.title). \(step.detail)")
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text).font(Palette.mono(8.5)).tracking(1).foregroundStyle(color)
    }

    private func spoken(_ state: VaultStorageMap.Step.State) -> String {
        switch state {
        case .done: "done"
        case .next: "to do"
        case .optional: "optional"
        case .later: "later"
        }
    }
}

/// One place on the map: what it is, what it holds, and the drives that make it up, each with whether it's here.
struct VaultPlaceColumn: View {
    let place: VaultStorageMap.Place

    var body: some View {
        VaultToneReader { tone in
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: place.symbol).font(.system(size: 12)).foregroundStyle(place.isSetUp ? tone.accent : tone.muted)
                    Text(place.title).font(.system(size: 14, weight: .semibold))
                    if place.isThisMac {
                        Text("THIS MAC").font(Palette.mono(8.5)).tracking(1).foregroundStyle(tone.accent)
                            .padding(.horizontal, 6).frame(height: 16)
                            .background(Capsule().fill(tone.accent.opacity(tone.dark ? 0.18 : 0.1)))
                    }
                    Spacer(minLength: 0)
                }
                Text(place.subtitle).font(.system(size: 12)).foregroundStyle(place.isSetUp ? tone.ink.opacity(0.85) : tone.muted)
                    .lineLimit(1).truncationMode(.middle)
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(place.holds, id: \.self) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Circle().fill(tone.faint).frame(width: 3, height: 3).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                            Text(line).font(.system(size: 11.5)).foregroundStyle(tone.muted).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if !place.drives.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(place.drives) { drive in driveRow(drive, tone) }
                    }
                    .padding(.top, 2)
                }
                ForEach(place.notes, id: \.text) { note in
                    VaultNote(symbol: note.caution ? "exclamationmark.triangle" : "arrow.triangle.2.circlepath", text: note.text, caution: note.caution)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 8).fill(place.isThisMac ? tone.accent.opacity(tone.dark ? 0.07 : 0.035) : Color.clear))
            .overlay {
                if place.isSetUp {
                    RoundedRectangle(cornerRadius: 8).stroke(place.isThisMac ? tone.accent.opacity(0.4) : tone.rule)
                } else {
                    RoundedRectangle(cornerRadius: 8).stroke(tone.off, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(place.title)\(place.isThisMac ? ", this Mac" : ""). \(place.subtitle)")
        }
    }

    private func driveRow(_ drive: VaultStorageMap.Drive, _ tone: VaultTone) -> some View {
        let (on, dashed, words): (Bool, Bool, String) = switch drive.state {
        case .here: (true, false, "here")
        case .away(let where_): (false, false, where_)
        case .off(let why): (false, false, why)
        case .notSetUp: (false, true, "not set up")
        }
        let caution = if case .off = drive.state { true } else { drive.state == .notSetUp }
        return HStack(alignment: .top, spacing: 8) {
            VaultDot(on: on, dashed: dashed).padding(.top, 5)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(drive.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(words).font(.system(size: 11)).foregroundStyle(caution ? tone.caution : tone.muted).lineLimit(1)
                }
                Text(drive.holds).font(.system(size: 11)).foregroundStyle(tone.ink.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
                if let path = drive.path {
                    Text(path).font(Palette.mono(9.5)).foregroundStyle(tone.faint).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(drive.name), \(words). \(drive.holds)")
    }
}

/// A library's four parts on its card: footage, catalogue, travel mirror and Drive backup, one row each.
struct VaultLibraryPartsView: View {
    let parts: [VaultLibraryPart]

    var body: some View {
        VaultToneReader { tone in
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
                    if index > 0 { Rule(color: tone.rule.opacity(0.7)).padding(.leading, 26) }
                    row(part, tone)
                }
            }
        }
    }

    private func row(_ part: VaultLibraryPart, _ tone: VaultTone) -> some View {
        let none = part.health == .none
        return HStack(alignment: .top, spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: part.symbol).font(.system(size: 12)).foregroundStyle(none ? tone.faint : tone.muted)
                    .frame(width: 16, height: 16)
                Circle().fill(color(part.health, tone)).frame(width: 6, height: 6)
                    .overlay(Circle().stroke(tone.card, lineWidth: 1.5))
                    .offset(x: 3, y: 2)
                    .opacity(none ? 0 : 1)
            }
            .padding(.top, 1)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(part.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(none ? tone.muted : tone.ink)
                    Text(part.role.uppercased()).font(Palette.mono(8.5)).tracking(0.9).foregroundStyle(tone.faint)
                    Spacer(minLength: 6)
                    Text(part.place).font(.system(size: 12, weight: .medium)).foregroundStyle(none ? tone.faint : tone.ink).lineLimit(1)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(part.status).font(.system(size: 11.5))
                        .foregroundStyle(part.health == .caution && !part.badges.contains(where: \.caution) ? tone.caution : tone.muted)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    ForEach(part.badges, id: \.self) { badge in
                        Text(badge.text.uppercased()).font(Palette.mono(8.5)).tracking(0.8)
                            .foregroundStyle(badge.caution ? tone.caution : tone.accent)
                            .padding(.horizontal, 6).frame(height: 16)
                            .background(Capsule().fill((badge.caution ? tone.caution : tone.accent).opacity(0.12)))
                            .fixedSize()
                            .help(badge.caution ? "Clips whose only checked copy is on this travel drive. Send them home from Ingest."
                                                : "Changes made on this travel drive that the home base hasn't taken yet.")
                    }
                }
                if let share = part.share, share < 1 { VaultLibrariesMeter(share: share).frame(maxWidth: 220).padding(.top, 2) }
                if let path = part.path {
                    Text(path).font(Palette.mono(9.5)).foregroundStyle(tone.faint).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
            }
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(part.spoken)
    }

    private func color(_ health: VaultLibraryPart.Health, _ tone: VaultTone) -> Color {
        switch health {
        case .good: tone.good
        case .away: tone.off
        case .caution: tone.caution
        case .none: .clear
        }
    }
}
