import SwiftUI
import FindGoodKit

/// Per-library "Needs a look" screen: journal conflicts (Keep base / Take mirror) and delete requests (Delete… / Keep).
/// Delete only moves to the Trash, and is refused on a master location.
struct VaultNeedsALookSheet: View {
    @ObservedObject var model: VaultLibrariesModel
    let library: VaultLibrarySummary
    @State private var confirmDelete: VaultNeedsALookDelete?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VaultSheet(eyebrow: library.name, title: "Needs a look", width: 620) {
            VaultToneReader { tone in
                if model.needsALook.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Nothing needs a look.").font(.system(size: 14, weight: .semibold))
                        Text("Every sync conflict and delete request for \(library.name) is settled.")
                            .font(.system(size: 12)).foregroundStyle(tone.muted)
                    }
                    .padding(.vertical, 12)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            if !model.needsALook.conflicts.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Eyebrow("Conflicts · \(model.needsALook.conflicts.count)", tone: tone.muted)
                                    VStack(spacing: 0) {
                                        ForEach(Array(model.needsALook.conflicts.enumerated()), id: \.element.id) { index, item in
                                            if index > 0 { Rule(color: tone.rule) }
                                            conflictRow(item, tone)
                                        }
                                    }
                                    .background(RoundedRectangle(cornerRadius: 8).fill(tone.card))
                                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(tone.rule))
                                }
                            }
                            if !model.needsALook.deletes.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Eyebrow("Delete requests · \(model.needsALook.deletes.count)", tone: tone.muted)
                                    VStack(spacing: 0) {
                                        ForEach(Array(model.needsALook.deletes.enumerated()), id: \.element.id) { index, item in
                                            if index > 0 { Rule(color: tone.rule) }
                                            deleteRow(item, tone)
                                        }
                                    }
                                    .background(RoundedRectangle(cornerRadius: 8).fill(tone.card))
                                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(tone.rule))
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 440)
                }
            }
        } actions: {
            VaultToneReader { tone in
                Text("Delete moves a local copy to the Trash and never touches a master drive.")
                    .font(.system(size: 11.5)).foregroundStyle(tone.muted)
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.pill(tone.primary, compact: true)).keyboardShortcut(.defaultAction)
            }
        }
        .task(id: library.id) { await model.loadNeedsALook(library.id) }
        .alert("Move “\(confirmDelete?.clipName ?? "this clip")” to the Trash?",
               isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Move to Trash", role: .destructive) {
                if let item = confirmDelete {
                    confirmDelete = nil
                    Task { await model.resolveDelete(library.id, requestId: item.id, delete: true) }
                }
            }
            Button("Cancel", role: .cancel) { confirmDelete = nil }
        } message: {
            Text("Only the local copy in this folder is moved to the Trash. Master copies are never deleted.")
        }
    }

    private func conflictRow(_ item: VaultNeedsALookConflict, _ tone: VaultTone) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.clipName).font(.system(size: 13.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(item.field == .review ? "Review" : "Rating")
                    .font(Palette.mono(10)).foregroundStyle(tone.muted)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(tone.ink.opacity(0.06)))
                Spacer()
                Text(VaultWords.ago(item.createdAt).vaultSentence).font(.system(size: 11)).foregroundStyle(tone.faint)
            }
            Text(item.reason).font(.system(size: 12)).foregroundStyle(tone.ink.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 14) {
                Label("Base: \(item.baseValue)", systemImage: "house")
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(tone.muted)
                Label("Mirror: \(item.mirrorValue)", systemImage: "externaldrive")
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(tone.caution)
                Spacer()
                Button("Keep base") {
                    Task { await model.resolveConflict(library.id, itemId: item.id, takeMirror: false) }
                }
                .buttonStyle(.pill(tone.quiet, compact: true))
                Button("Take mirror") {
                    Task { await model.resolveConflict(library.id, itemId: item.id, takeMirror: true) }
                }
                .buttonStyle(.pill(tone.primary, compact: true))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }

    private func deleteRow(_ item: VaultNeedsALookDelete, _ tone: VaultTone) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.clipName).font(.system(size: 13.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(VaultWords.ago(item.requestedAt).vaultSentence).font(.system(size: 11)).foregroundStyle(tone.faint)
            }
            if let reason = item.reason, !reason.isEmpty {
                Text("Asked to delete: \(reason)").font(.system(size: 12)).foregroundStyle(tone.ink.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("A travel Mac asked to delete this clip.").font(.system(size: 12)).foregroundStyle(tone.muted)
            }
            if item.onMasterLocation {
                Text("This folder is a master location, so FindGood won't delete files here.")
                    .font(.system(size: 11.5)).foregroundStyle(tone.caution)
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Keep") {
                    Task { await model.resolveDelete(library.id, requestId: item.id, delete: false) }
                }
                .buttonStyle(.pill(tone.quiet, compact: true))
                Button("Delete…") { confirmDelete = item }
                    .buttonStyle(.pill(tone.quiet, compact: true))
                    .disabled(item.onMasterLocation)
                    .help(item.onMasterLocation ? "Master copies are never deleted." : "Move this clip's local copy to the Trash")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }
}
