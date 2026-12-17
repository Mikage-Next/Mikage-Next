// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import VNCore

/// Shows what a picked patch holds and what it replaces before it is
/// copied into the game folder.
struct AddPatchSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let game: GameRecord
    let plan: PatchPlan
    /// Whether the engine starts from a file the patch may add, so the
    /// game can be switched to it.
    let offersPlayWith: Bool
    let onDone: () -> Void

    @State private var backUp = true
    @State private var playWith = true
    @State private var adding = false
    @State private var failure: String?

    private static let shownFiles = 50

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "doc.zipper")
                            .font(.title2)
                            .foregroundStyle(.tint)
                            .frame(width: 44, height: 52)
                            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: plan.name)
                                .font(.headline)
                                .lineLimit(2)
                            Text(verbatim: summary)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    ForEach(plan.files.prefix(Self.shownFiles)) { file in
                        fileRow(file)
                    }
                    if plan.files.count > Self.shownFiles {
                        Text("And \(plan.files.count - Self.shownFiles) more files")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Found Inside")
                } footer: {
                    if plan.replacedCount > 0 {
                        Text("The \(plan.replacedCount) game files this patch replaces are kept, so removing the patch puts them back.")
                    }
                }

                Section {
                    Toggle("Back Up Saves First", isOn: $backUp)
                    if offersPlayWith {
                        Toggle("Play With This Patch", isOn: $playWith)
                    }
                } footer: {
                    if offersPlayWith {
                        Text("Mikage copies \(plan.files.count) files into the game folder. Play With switches the game from Automatic to this patch.")
                    } else {
                        Text("Mikage copies \(plan.files.count) files into the game folder. \(game.engine.displayName) picks the patch up from there.")
                    }
                }
            }
            .navigationTitle("Add Patch")
            .navigationBarTitleDisplayMode(.inline)
            .disabled(adding)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        model.discardPatchStaging()
                        dismiss()
                    } label: {
                        Label("Cancel", systemImage: "xmark")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if adding {
                        ProgressView()
                    } else {
                        Button {
                            add()
                        } label: {
                            Label("Add Patch", systemImage: "checkmark")
                        }
                        .accessibilityIdentifier("add-patch-confirm")
                    }
                }
            }
            .alert(
                failure ?? "",
                isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
            ) {
                Button("OK", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(adding)
    }

    /// "52 MB · for Summer Pockets · 简体中文".
    private var summary: String {
        var parts = [AppModel.size(plan.byteCount), String(localized: "for \(model.displayTitle(game))")]
        if let language = plan.language {
            parts.append(SavesPatchesView.languageName(language))
        }
        return parts.joined(separator: " · ")
    }

    private func fileRow(_ file: PatchPlan.File) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: file.relativePath)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: detail(file))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Text(file.replaces ? LocalizedStringKey("Replaces") : LocalizedStringKey("New"))
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .foregroundStyle(file.replaces ? Color.orange : Color.accentColor)
                .background(
                    (file.replaces ? Color.orange : Color.accentColor).opacity(0.14),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
        }
    }

    private func detail(_ file: PatchPlan.File) -> String {
        var parts = [AppModel.size(file.byteCount)]
        if file.looksLikeStartup { parts.append(String(localized: "Startup file")) }
        if let language = file.language { parts.append(SavesPatchesView.languageName(language)) }
        if file.replaces { parts.append(String(localized: "Replaces the game’s own file")) }
        return parts.joined(separator: " · ")
    }

    private func add() {
        adding = true
        Task {
            do {
                try await model.addPatch(plan, to: game, backUp: backUp, playWith: offersPlayWith && playWith)
                onDone()
                dismiss()
            } catch {
                failure = String(localized: "Couldn’t add the patch: \(error.localizedDescription)")
            }
            adding = false
        }
    }
}
