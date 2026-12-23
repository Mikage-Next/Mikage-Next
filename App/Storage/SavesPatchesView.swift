// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers
import VNCore
import MikageEngines

enum SavesPatchesTab: String, Hashable {
    case saves
    case patches
}

/// Game details › Saves & Patches: the game's saves (ONScripter slots with
/// their picture and line, other engines' save files), backups of them,
/// import and export; and the patches the game can be played with, adding
/// and removing them.
struct SavesPatchesView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openURL) private var openURL
    let gameID: UUID
    @State var tab: SavesPatchesTab
    /// Closes the game page and plays from an ONScripter slot.
    let onPlay: (Int) -> Void

    @State private var onsSaves: [ONSSave] = []
    @State private var files: [SaveFileInfo] = []
    @State private var backups: [SaveBackup] = []
    @State private var choices: [PatchChoice] = []
    @State private var silkyLanguages: [GameLanguage] = []
    @State private var loaded = false
    @State private var showAll = false
    @State private var working = false
    @State private var shareItem: URL?
    @State private var confirmDeleteSlot: ONSSave?
    @State private var confirmDeleteFile: SaveFileInfo?
    @State private var confirmRestore: SaveBackup?
    @State private var confirmRemove: InstalledPatch?
    @State private var importingSaves = false
    @State private var pickingPatch = false
    @State private var patchPlan: PatchPlan?
    @State private var notice: String?

    private static let shownSaves = 5
    /// Engines with a Text encoding or (Silky) Language picker.
    private static let pickerEngines: Set<EngineID> = [.fvp, .bgi, .yuris, .cmvs, .softpal, .silky]

    private var game: GameRecord? { model.record(gameID) }
    private var isONS: Bool { game?.engine == .onscripter }
    private var saveCount: Int { isONS ? onsSaves.count : files.count }
    private var saveBytes: Int64 {
        isONS ? onsSaves.reduce(0) { $0 + $1.byteCount } : files.reduce(0) { $0 + $1.byteCount }
    }

    private var savesDirectory: URL? {
        game.flatMap { try? model.repository.savesURL(for: $0) }
    }

    /// Whether the player picks the file the game starts from; CMVS,
    /// SoftPAL and Silky runtimes find a patch in the folder themselves.
    private var hasPlayWith: Bool {
        choices.filter { $0.startup != nil }.count > 1
    }

    private var patchCount: Int {
        choices.filter { $0.installed != nil || ($0.startup != nil && $0.startup != ".") }.count
    }

    var body: some View {
        withSheets(withDialogs(page))
    }

    private var page: some View {
        List {
            if let game {
                Section {
                    header(game)
                        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                        .listRowBackground(Color.clear)
                    Picker("Section", selection: $tab) {
                        Text("Saves \(saveCount)").tag(SavesPatchesTab.saves)
                        Text("Patches \(patchCount)").tag(SavesPatchesTab.patches)
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("saves-patches-tab")
                }
                switch tab {
                case .saves: savesSections(game)
                case .patches: patchSections(game)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Saves & Patches")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(working)
        .overlay {
            if working {
                ProgressView()
                    .controlSize(.large)
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .task { await reload() }
        .refreshable { await reload() }
    }

    /// The name in the delete confirmation's title.
    private var deleteName: String {
        if let slot = confirmDeleteSlot { return AppModel.slotName(slot) }
        if let file = confirmDeleteFile { return (file.relativePath as NSString).lastPathComponent }
        return ""
    }

    private func withDialogs<Content: View>(_ content: Content) -> some View {
        content
        .confirmationDialog(
            "Delete \(deleteName)?",
            isPresented: Binding(
                get: { confirmDeleteSlot != nil || confirmDeleteFile != nil },
                set: { if !$0 { confirmDeleteSlot = nil; confirmDeleteFile = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Save", role: .destructive) { deleteConfirmed() }
        } message: {
            Text("Mikage backs up your saves first, so you can bring it back from Backups.")
        }
        .confirmationDialog(
            "Restore This Backup?",
            isPresented: Binding(get: { confirmRestore != nil }, set: { if !$0 { confirmRestore = nil } }),
            titleVisibility: .visible,
            presenting: confirmRestore
        ) { backup in
            Button("Restore") { restore(backup) }
        } message: { backup in
            Text("Your saves are replaced with the \(backup.fileCount) files from \(Self.backupDate(backup.date)). The saves you have now are backed up first.")
        }
        .confirmationDialog(
            "Remove \(confirmRemove?.name ?? "")?",
            isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }),
            titleVisibility: .visible,
            presenting: confirmRemove
        ) { patch in
            Button("Remove Patch", role: .destructive) { remove(patch) }
        } message: { patch in
            if patch.replaced.isEmpty {
                Text("The patch’s \(patch.files.count) files are deleted from the game folder. Your saves are backed up first.")
            } else {
                Text("The patch’s \(patch.files.count) files are deleted and the \(patch.replaced.count) game files it replaced are put back. Your saves are backed up first.")
            }
        }
        .alert(
            notice ?? "",
            isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })
        ) {
            Button("OK", role: .cancel) {}
        }
    }

    private func withSheets<Content: View>(_ content: Content) -> some View {
        content
        .sheet(isPresented: Binding(get: { shareItem != nil }, set: { if !$0 { shareItem = nil } })) {
            if let shareItem { ActivitySheet(items: [shareItem]) }
        }
        .sheet(item: Binding(get: { patchPlan.map(PlanItem.init) }, set: { patchPlan = $0?.plan })) { item in
            if let game {
                AddPatchSheet(game: game, plan: item.plan, offersPlayWith: game.engine.picksStartup && item.plan.files.contains(where: \.looksLikeStartup)) {
                    Task { await reload() }
                }
                .environmentObject(model)
            }
        }
        // Two importers on one view don't both work, so each sits on its
        // own background view.
        .background(
            Color.clear.fileImporter(isPresented: $importingSaves, allowedContentTypes: Self.saveImportTypes) { result in
                handleImport(result)
            }
        )
        .background(
            Color.clear.fileImporter(isPresented: $pickingPatch, allowedContentTypes: Self.patchTypes) { result in
                handlePatchPick(result)
            }
        )
    }

    // MARK: Header

    private func header(_ game: GameRecord) -> some View {
        HStack(spacing: 14) {
            Group {
                if let url = onsSaves.first?.thumbnailURL {
                    SaveThumbnail(url: url)
                } else {
                    GameCover(game: game)
                }
            }
            .frame(width: 112, height: 63)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: model.displayTitle(game))
                    .font(.title2.bold())
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(verbatim: "\(game.engine.displayName) · ") + Text("\(saveCount) saves · \(AppModel.size(saveBytes))")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }

    // MARK: Saves

    @ViewBuilder
    private func savesSections(_ game: GameRecord) -> some View {
        if isONS, let latest = onsSaves.first {
            Section {
                continueButton(latest)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
        }

        if saveCount > 0 {
            Section {
                if isONS {
                    ForEach(shown(onsSaves)) { slotRow($0) }
                        .onDelete { offsets in
                            if let index = offsets.first { confirmDeleteSlot = onsSaves[index] }
                        }
                } else {
                    ForEach(shown(files)) { fileRow($0) }
                        .onDelete { offsets in
                            if let index = offsets.first { confirmDeleteFile = files[index] }
                        }
                }
                if saveCount > Self.shownSaves && !showAll {
                    Button {
                        withAnimation { showAll = true }
                    } label: {
                        HStack {
                            Text("Show All \(saveCount) Saves")
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.down")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            } header: {
                HStack {
                    Text(isONS ? LocalizedStringKey("Save Slots") : LocalizedStringKey("Save Files"))
                    Spacer()
                    Text("Newest First")
                }
            } footer: {
                Text("Swipe left on a save to delete it. Deleted saves can be brought back from a backup.")
            }
        } else if loaded {
            Section {
                Text("No saves yet. Saves made in the game appear here.")
                    .foregroundStyle(.secondary)
            }
        }

        Section {
            ForEach(backups) { backup in
                backupRow(backup)
            }
            Button {
                backUpNow(game)
            } label: {
                Label("Back Up Saves Now", systemImage: "plus")
            }
            .disabled(saveCount == 0)
        } header: {
            Text("Backups")
        } footer: {
            Text("A backup is a copy of savedata. Mikage makes one before a patch is added or removed, before saves are imported, deleted or restored, and when you ask. The last \(SaveBackupStore.keep) are kept.")
        }

        Section {
            Button {
                importingSaves = true
            } label: {
                Label("Import Saves…", systemImage: "square.and.arrow.down")
            }
            Button {
                exportAll(game)
            } label: {
                Label("Export All Saves", systemImage: "square.and.arrow.up")
            }
            .disabled(saveCount == 0)
            if let url = savesFilesURL {
                Button {
                    openURL(url)
                } label: {
                    Label("Show in Files", systemImage: "folder")
                }
            }
        } footer: {
            Text("Saves live in the game folder’s savedata, the same files the in-game save and load menus use. Import takes a .zip that Export made, or a savedata folder; files with the same name are replaced.")
        }
    }

    private func shown<T>(_ list: [T]) -> [T] {
        showAll ? list : Array(list.prefix(Self.shownSaves))
    }

    private func continueButton(_ save: ONSSave) -> some View {
        Button {
            onPlay(save.slot)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "play.fill")
                    .font(.title3)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Continue from Latest Save")
                        .font(.headline)
                    Text(verbatim: "\(AppModel.slotName(save)) · \(Self.relativeDate(save.date))")
                        .font(.footnote)
                        .opacity(0.88)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        }
        .nativeGlassButtonStyle(prominent: true)
        .controlSize(.large)
        .accessibilityIdentifier("saves-continue")
    }

    private func slotRow(_ save: ONSSave) -> some View {
        HStack(spacing: 12) {
            Group {
                if let url = save.thumbnailURL {
                    SaveThumbnail(url: url)
                } else {
                    Color(uiColor: .tertiarySystemFill)
                        .overlay(Image(systemName: "photo").foregroundStyle(.tertiary))
                }
            }
            .frame(width: 80, height: 45)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: AppModel.slotName(save))
                        .font(.body.weight(.semibold))
                    Text(verbatim: ONSSaveDate.short(save.date))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if !save.line.text.isEmpty {
                    Text(verbatim: save.line.text)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Menu {
                Button {
                    onPlay(save.slot)
                } label: {
                    Label("Start from This Save", systemImage: "play.fill")
                }
                if let directory = savesDirectory {
                    Button {
                        shareItem = ONSSaveFiles.dataURL(slot: save.slot, in: directory)
                    } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                }
                Button(role: .destructive) {
                    confirmDeleteSlot = save
                } label: {
                    Label("Delete Save", systemImage: "trash")
                }
            } label: {
                moreLabel
            }
            .accessibilityLabel(Text("More Actions"))
        }
        .padding(.vertical, 4)
    }

    /// A save file of an engine whose save format Mikage doesn't read.
    private func fileRow(_ file: SaveFileInfo) -> some View {
        let name = (file.relativePath as NSString).lastPathComponent
        let folder = (file.relativePath as NSString).deletingLastPathComponent
        return HStack(spacing: 12) {
            Image(systemName: "doc")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 45)
                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: name)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: ONSSaveDate.short(file.date))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .layoutPriority(1)
                }
                Text(verbatim: folder.isEmpty ? AppModel.size(file.byteCount) : "\(AppModel.size(file.byteCount)) · \(folder)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Menu {
                if let directory = savesDirectory, let url = try? GameScanner.containedURL(file.relativePath, in: directory) {
                    Button {
                        shareItem = url
                    } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                }
                Button(role: .destructive) {
                    confirmDeleteFile = file
                } label: {
                    Label("Delete Save", systemImage: "trash")
                }
            } label: {
                moreLabel
            }
            .accessibilityLabel(Text("More Actions"))
        }
        .padding(.vertical, 4)
    }

    private func backupRow(_ backup: SaveBackup) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.body.weight(.medium))
                .foregroundStyle(.tint)
                .frame(width: 36, height: 36)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.title(of: backup))
                    .lineLimit(2)
                Text(verbatim: "\(Self.backupDate(backup.date)) · ") + Text("\(backup.fileCount) files · \(AppModel.size(backup.byteCount))")
            }
            .font(.body)
            Spacer(minLength: 0)
            Button("Restore") { confirmRestore = backup }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .font(.subheadline.weight(.semibold))
        }
        .padding(.vertical, 4)
    }

    private var moreLabel: some View {
        Image(systemName: "ellipsis")
            .font(.body.weight(.semibold))
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }

    // MARK: Patches

    @ViewBuilder
    private func patchSections(_ game: GameRecord) -> some View {
        if hasPlayWith {
            Section {
                patchRow(
                    game,
                    name: Text("Automatic"),
                    detail: Text("Now \(AppModel.startupName(game.launchTarget, engine: game.engine)), from your language"),
                    badge: .text("A"),
                    selected: game.chosenStartup == nil,
                    pick: { model.chooseStartup(nil, for: game) },
                    menu: nil
                )
                ForEach(choices.filter { $0.startup != nil }) { choice in
                    choiceRow(game, choice)
                }
            } header: {
                Text("Play With")
            } footer: {
                Text("Automatic picks the patch that matches your language. Every choice uses the same saves, but a save made with one patch may not load with another.")
            }
        }

        let added = choices.filter { $0.startup == nil }
        if !added.isEmpty {
            Section {
                ForEach(added) { choice in
                    if let patch = choice.installed {
                        patchRow(
                            game,
                            name: Text(verbatim: patch.name),
                            detail: Text(verbatim: Self.patchDetail(patch: patch, language: patch.language)),
                            badge: Self.badge(patch.language),
                            selected: false,
                            pick: nil,
                            menu: patch
                        )
                    }
                }
            } header: {
                Text("Added Patches")
            } footer: {
                if !hasPlayWith {
                    Text("\(game.engine.displayName) finds a patch in the game folder by itself, so there is nothing to pick.")
                }
            }
        }

        if Self.pickerEngines.contains(game.engine) {
            Section {
                if game.engine == .silky {
                    LabeledContent("Language") { languageMenu(game) }
                } else {
                    LabeledContent("Text encoding") { encodingMenu(game) }
                }
            } footer: {
                if game.engine == .silky {
                    Text("A translation folder such as kimaten2_chs adds Simplified Chinese.")
                } else {
                    Text("Automatic reads a translation’s text as GBK and the original’s as Shift-JIS. Pick one if the text shows as garbage.")
                }
            }
        }

        Section {
            Button {
                pickingPatch = true
            } label: {
                Label("Add Patch…", systemImage: "plus")
            }
            .accessibilityIdentifier("patches-add")
            if let url = model.filesAppURL(for: game) {
                Button {
                    openURL(url)
                } label: {
                    Label("Show Game Folder in Files", systemImage: "folder")
                }
            }
        } footer: {
            Text("Pick a patch as a folder, a .zip, .rar or .7z, or an .exe. Mikage backs up your saves, copies the patch into the game folder and lists it here. Patches already in the folder are found by themselves.")
        }
    }

    private func choiceRow(_ game: GameRecord, _ choice: PatchChoice) -> some View {
        let path = choice.startup ?? "."
        let isOriginal = path == "."
        let language = choice.installed?.language ?? Patches.language(of: path)
        let name: Text = isOriginal
            ? (game.engine == .kirikiri ? Text(verbatim: "startup.tjs") : Text("Original Game"))
            : Text(verbatim: path)
        let detail: Text
        if isOriginal {
            detail = Text("The game’s own files")
        } else {
            detail = Text(verbatim: Self.patchDetail(patch: choice.installed, language: language))
        }
        return patchRow(
            game,
            name: name,
            detail: detail,
            badge: isOriginal ? .symbol("shippingbox") : Self.badge(language),
            selected: game.chosenStartup.map(GameScanner.normalized) == GameScanner.normalized(path),
            pick: { model.chooseStartup(path, for: game) },
            menu: choice.installed,
            filesPath: isOriginal ? nil : path
        )
    }

    private enum Badge {
        case text(String)
        case symbol(String)
    }

    private func patchRow(
        _ game: GameRecord,
        name: Text,
        detail: Text,
        badge: Badge,
        selected: Bool,
        pick: (() -> Void)?,
        menu patch: InstalledPatch?,
        filesPath: String? = nil
    ) -> some View {
        HStack(spacing: 4) {
            Button {
                pick?()
            } label: {
                HStack(spacing: 12) {
                    Group {
                        switch badge {
                        case .text(let text):
                            Text(verbatim: text).font(.caption.weight(.bold))
                        case .symbol(let symbol):
                            Image(systemName: symbol).font(.subheadline.weight(.semibold))
                        }
                    }
                    .foregroundStyle(.tint)
                    .frame(width: 36, height: 36)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        name
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        detail
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.tint)
                            .accessibilityLabel(Text("Selected"))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(pick == nil)
            if patch != nil || filesPath != nil {
                Menu {
                    if let pick, !selected {
                        Button {
                            pick()
                        } label: {
                            Label("Play with This", systemImage: "play")
                        }
                    }
                    if let url = model.filesAppURL(for: game, relativePath: filesPath ?? patch?.files.first ?? ".") {
                        Button {
                            openURL(url)
                        } label: {
                            Label("Show in Files", systemImage: "folder")
                        }
                    }
                    if let patch {
                        Button(role: .destructive) {
                            confirmRemove = patch
                        } label: {
                            Label("Remove Patch", systemImage: "trash")
                        }
                    }
                } label: {
                    moreLabel
                }
                .accessibilityLabel(Text("More Actions"))
            } else {
                Color.clear.frame(width: 44, height: 44)
            }
        }
        .padding(.vertical, 2)
    }

    private func encodingMenu(_ game: GameRecord) -> some View {
        Menu {
            Picker("Text encoding", selection: Binding(
                get: { game.textEncoding?.rawValue ?? "" },
                set: { model.chooseTextEncoding(GameTextEncoding(rawValue: $0), for: game) }
            )) {
                Text("Automatic").tag("")
                ForEach(GameTextEncoding.choices(for: game.engine), id: \.rawValue) { encoding in
                    Text(verbatim: encoding.displayName).tag(encoding.rawValue)
                }
            }
        } label: {
            HStack(spacing: 4) {
                if let encoding = model.textEncoding(for: game) {
                    if game.textEncoding == nil {
                        Text("Automatic (\(encoding.displayName))")
                    } else {
                        Text(verbatim: encoding.displayName)
                    }
                } else {
                    Text("Automatic")
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote)
            }
            .lineLimit(1)
        }
    }

    private func languageMenu(_ game: GameRecord) -> some View {
        Menu {
            Picker("Language", selection: Binding(
                get: { game.gameLanguage?.rawValue ?? "" },
                set: { model.chooseGameLanguage(GameLanguage(rawValue: $0), for: game) }
            )) {
                Text("Automatic").tag("")
                // The picked language stays listed even if its folder is gone.
                ForEach(GameLanguage.allCases.filter { silkyLanguages.contains($0) || $0 == game.gameLanguage }, id: \.rawValue) { language in
                    Text(verbatim: language.displayName).tag(language.rawValue)
                }
            }
        } label: {
            HStack(spacing: 4) {
                if let language = game.gameLanguage {
                    Text(verbatim: language.displayName)
                } else {
                    Text("Automatic")
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote)
            }
            .lineLimit(1)
        }
    }

    // MARK: Actions

    private var savesFilesURL: URL? {
        guard let directory = savesDirectory,
              FileManager.default.fileExists(atPath: directory.path),
              let path = directory.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return nil
        }
        return URL(string: "shareddocuments://\(path)")
    }

    private func reload() async {
        guard let game else { return }
        if let directory = savesDirectory {
            let ons = isONS
            let (slots, list) = await Task.detached(priority: .userInitiated) {
                ons
                    ? (ONSSaveFiles.saves(in: directory).values.sorted { $0.date > $1.date }, [SaveFileInfo]())
                    : ([ONSSave](), SaveFiles.list(in: directory))
            }.value
            onsSaves = slots
            files = list
        }
        backups = await model.saveBackups(game)
        choices = model.patchChoices(game)
        if game.engine == .silky, let directory = model.gameDirectory(for: game) {
            let path = directory.path
            let mask = await Task.detached(priority: .userInitiated) { silky_game_languages(path) }.value
            silkyLanguages = GameLanguage.silkyOffered(mask: mask)
        }
        loaded = true
    }

    /// Runs a step with the page disabled and shows its error.
    private func perform(_ failure: @escaping (String) -> String, _ step: @escaping () async throws -> Void) {
        working = true
        Task {
            do {
                try await step()
            } catch {
                notice = failure(error.localizedDescription)
            }
            await reload()
            working = false
        }
    }

    private func deleteConfirmed() {
        guard let game else { return }
        let slot = confirmDeleteSlot?.slot
        let file = confirmDeleteFile?.relativePath
        confirmDeleteSlot = nil
        confirmDeleteFile = nil
        perform({ String(localized: "Couldn’t delete the save: \($0)") }) {
            try await model.deleteSave(game, onsSlot: slot, file: file)
        }
    }

    private func backUpNow(_ game: GameRecord) {
        perform({ String(localized: "Couldn’t back up the saves: \($0)") }) {
            try await model.backUpSaves(game)
        }
    }

    private func restore(_ backup: SaveBackup) {
        guard let game else { return }
        perform({ String(localized: "Couldn’t restore the backup: \($0)") }) {
            try await model.restoreSaves(backup, for: game)
        }
    }

    private func remove(_ patch: InstalledPatch) {
        guard let game else { return }
        perform({ String(localized: "Couldn’t remove the patch: \($0)") }) {
            try await model.removePatch(patch, from: game)
        }
    }

    private func exportAll(_ game: GameRecord) {
        perform({ String(localized: "Couldn’t export saves: \($0)") }) {
            shareItem = try await model.exportSaves(game)
        }
    }

    private func handleImport(_ result: Result<URL, Error>) {
        guard let game else { return }
        switch result {
        case .success(let url):
            perform({ String(localized: "Couldn’t import saves: \($0)") }) {
                let count = try await model.importSaves(from: url, for: game)
                notice = String(localized: "Imported \(count) save files. The saves you had are in Backups.")
            }
        case .failure(let error):
            notice = error.localizedDescription
        }
    }

    private func handlePatchPick(_ result: Result<URL, Error>) {
        guard let game else { return }
        switch result {
        case .success(let url):
            perform({ String(localized: "Couldn’t read the patch: \($0)") }) {
                patchPlan = try await model.preparePatch(from: url, for: game)
            }
        case .failure(let error):
            notice = error.localizedDescription
        }
    }

    // MARK: Text

    private static var saveImportTypes: [UTType] {
        [.folder] + LibraryView.archiveTypes
    }

    private static var patchTypes: [UTType] {
        [.folder, .item]
    }

    static func title(of backup: SaveBackup) -> String {
        switch backup.reason {
        case .manual: return String(localized: "Backed Up by You")
        case .beforeAddingPatch:
            return backup.patchName.map { String(localized: "Before Adding \($0)") } ?? String(localized: "Before Adding a Patch")
        case .beforeRemovingPatch:
            return backup.patchName.map { String(localized: "Before Removing \($0)") } ?? String(localized: "Before Removing a Patch")
        case .beforeRestore: return String(localized: "Before a Restore")
        case .beforeImport: return String(localized: "Before Importing Saves")
        case .beforeDelete: return String(localized: "Before Deleting a Save")
        }
    }

    /// "简体中文 · added Dec 14" or "繁體中文 · found in the folder".
    static func patchDetail(patch: InstalledPatch?, language: String?) -> String {
        var parts: [String] = []
        if let language { parts.append(languageName(language)) }
        if let patch {
            parts.append(String(localized: "added \(patch.addedAt.formatted(.dateTime.month(.abbreviated).day()))"))
        } else {
            parts.append(String(localized: "found in the folder"))
        }
        return parts.joined(separator: " · ")
    }

    /// Each language in its own name.
    static func languageName(_ code: String) -> String {
        switch code {
        case "zh-Hans": return "简体中文"
        case "zh-Hant": return "繁體中文"
        case "en": return "English"
        case "ja": return "日本語"
        default: return code
        }
    }

    private static func badge(_ language: String?) -> Badge {
        switch language {
        case "zh-Hans": return .text("简")
        case "zh-Hant": return .text("繁")
        case "en": return .text("EN")
        case "ja": return .text("JA")
        default: return .symbol("puzzlepiece.extension")
        }
    }

    static func backupDate(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    private static let relativeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    static func relativeDate(_ date: Date) -> String {
        relativeFormatter.string(from: date)
    }
}

/// A prepared patch as a sheet item.
private struct PlanItem: Identifiable {
    let plan: PatchPlan
    var id: String { plan.source.path }
}

extension EngineID {
    /// Engines whose patches are startup files the player picks between.
    var picksStartup: Bool {
        [.kirikiri, .siglus, .fvp, .bgi, .yuris].contains(self)
    }
}

/// A save's small screen picture, decoded off the main thread.
struct SaveThumbnail: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color(uiColor: .tertiarySystemFill)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
        }
        .task(id: url) {
            let url = self.url
            image = await Task.detached(priority: .utility) {
                UIImage(contentsOfFile: url.path)
            }.value
        }
    }
}
