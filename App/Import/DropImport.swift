import SwiftUI
import UniformTypeIdentifiers
import VNCore

// Drag and drop: game folders, folders holding several games, archives and
// archive parts dropped anywhere in Mikage except in a game. What was dropped
// is sorted on the Add Games sheet; Add copies the folders in and hands the
// archives to the archive import.

/// What the Add Games sheet shows.
struct DropReview: Identifiable {
    let id = UUID()
    var contents: DropContents
    /// Every dropped URL so far, so a later drop is sorted together with it
    /// (a missing part joins its set).
    var urls: [URL]
    /// Games left out by the player, by `DroppedGame.id`.
    var excluded: Set<String> = []
    /// Engines chosen for folders where none or several were recognized.
    var engineChoices: [String: EngineID] = [:]
    /// Still sorting a new drop.
    var sorting = false

    var games: [DroppedGame] { contents.folders.flatMap(\.games) }
    var chosenGames: [DroppedGame] { games.filter { !excluded.contains($0.id) } }

    func engine(of game: DroppedGame) -> EngineID? {
        engineChoices[game.id] ?? (game.engines.count == 1 ? game.engines[0] : nil)
    }

    /// Games that need an engine chosen before Add.
    var undecided: [DroppedGame] { chosenGames.filter { engine(of: $0) == nil } }

    var addCount: Int { chosenGames.count + contents.complete.count }
}

/// A game folder copied in from a drop, shown as a card while it copies.
struct FolderCopy: Identifiable, Equatable {
    let id = UUID()
    var source: URL
    var folderName: String
    var engine: EngineID
    var totalBytes: Int64
    /// Orders the game under Recently Added once it is in: games added
    /// together keep the order they were picked in.
    var addedAt: Date
    /// The folder is a copy iOS handed over for the drop, so it is moved in
    /// rather than copied again.
    var movable = false
    var started = false

    func fraction(done: Int64) -> Double {
        totalBytes > 0 ? min(max(Double(done) / Double(totalBytes), 0), 1) : 0
    }
}

/// Progress that changes many times a second, kept apart from `AppModel`
/// so that only the progress views redraw, not every view of the model.
@MainActor
final class ImportProgress: ObservableObject {
    /// The extraction with live byte counts.
    @Published private(set) var extraction: ArchiveExtraction?
    /// Bytes copied so far, by folder copy.
    @Published var copied: [UUID: Int64] = [:]

    /// Takes a change of `AppModel.extraction`, keeping the live counts when
    /// it is the same extraction.
    func mirror(_ new: ArchiveExtraction?) {
        guard var new else { extraction = nil; return }
        if let live = extraction, live.startedAt == new.startedAt, live.doneBytes > new.doneBytes {
            new.doneBytes = live.doneBytes
            new.currentName = live.currentName
        }
        extraction = new
    }

    /// New byte counts for the running extraction.
    func update(done: Int64, current: String) {
        guard var live = extraction, done >= live.doneBytes else { return }
        live.doneBytes = done
        live.currentName = current
        extraction = live
    }
}

/// Redraws `content` as `progress` changes; the views around it don't.
struct LiveImport<Content: View>: View {
    @ObservedObject var progress: ImportProgress
    @ViewBuilder let content: (ImportProgress) -> Content

    var body: some View { content(progress) }
}

/// What the drop import keeps that the views don't show.
@MainActor
final class DropImportState {
    /// Dropped URLs whose security-scoped access is held until they are added.
    var scoped: [URL] = []
    /// Hidden folders in Documents holding copies of dropped files that iOS
    /// only lent for the drop.
    var inboxes: [URL] = []
    var copyWorker: Task<Void, Never>?
    var stopCopies = false
    var copyRelay: ExtractionRelay?
    /// Games copied from the current drop, reviewed when the copies end.
    var copied: [UUID] = []
}

/// What a drag over the window holds, by kind, for the drop target.
struct DropPreview: Equatable {
    var folders = 0
    var archives = 0
    var others = 0
    /// The drag is over the cancel area at the bottom of the window.
    var overCancel = false

    /// Height of the cancel area above the bottom safe area.
    static let cancelHeight: CGFloat = 96
}

// MARK: - Receiving a drop

extension AppModel {
    /// Loads the dropped items as files, then sorts them onto the Add Games
    /// sheet (or into the one already open).
    func receiveDrop(_ providers: [NSItemProvider]) {
        guard libraryReadable, player == nil, !providers.isEmpty else { return }
        AppDiagnostics.shared.event("library", "drop.received", ["items": String(providers.count)])
        let inbox = repository.gamesRoot.appendingPathComponent(".incoming-drop-\(UUID().uuidString)", isDirectory: true)
        dropState.inboxes.append(inbox)
        if dropReview == nil {
            dropReview = DropReview(contents: DropContents(), urls: [], sorting: true)
        } else {
            dropReview?.sorting = true
        }
        Task {
            let began = Date()
            var loaded: [(url: URL, scoped: Bool)] = []
            for provider in providers {
                if let item = await Self.loadFile(provider, inbox: inbox) { loaded.append(item) }
            }
            // Items not opened in place were copied by iOS before this point.
            AppDiagnostics.shared.event("library", "drop.loaded", [
                "items": String(loaded.count),
                "inPlace": String(loaded.filter { $0.scoped }.count),
                "seconds": String(format: "%.1f", Date().timeIntervalSince(began)),
            ])
            dropState.scoped += loaded.filter { $0.scoped }.map { $0.url }
            let all = (dropReview?.urls ?? []) + loaded.map { $0.url }
            let contents = await Task.detached(priority: .userInitiated) {
                DropSorter.sort(all)
            }.value
            guard var review = dropReview else { return }
            review.urls = all
            review.contents = contents
            review.sorting = false
            dropReview = review
            if contents.isEmpty {
                dropReview = nil
                cleanUpDrops()
                if loaded.isEmpty {
                    alert = String(localized: "Mikage couldn’t read what was dropped. Drop game folders or archive files. A link to a web page can’t be added: download the file first, then drop it from Files.")
                }
            }
        }
    }

    /// The file behind a dropped item: the original when iOS lets Mikage
    /// open it where it is (its access is held until `cleanUpDrops`),
    /// otherwise a copy moved into `inbox`, since iOS deletes its own copy
    /// once the load returns.
    nonisolated private static func loadFile(_ provider: NSItemProvider, inbox: URL) async -> (url: URL, scoped: Bool)? {
        let types = provider.registeredTypeIdentifiers
        let fileType = types.first { UTType($0)?.conforms(to: .folder) == true }
            ?? types.first { UTType($0)?.conforms(to: .data) == true }
        guard let type = fileType else {
            // Some file managers hand over only a file URL, or a file under
            // a type of their own.
            if let url = await loadFileURL(provider) { return url }
            guard let own = types.first else { return nil }
            return await loadFile(provider, type: own, inbox: inbox)
        }
        return await loadFile(provider, type: type, inbox: inbox)
    }

    /// Loads `provider`'s `type` representation as a file (see `loadFile`).
    nonisolated private static func loadFile(_ provider: NSItemProvider, type: String, inbox: URL) async -> (url: URL, scoped: Bool)? {
        return await withCheckedContinuation { (continuation: CheckedContinuation<(url: URL, scoped: Bool)?, Never>) in
            provider.loadInPlaceFileRepresentation(forTypeIdentifier: type) { url, inPlace, _ in
                guard let url else { return continuation.resume(returning: nil) }
                if inPlace {
                    let scoped = url.startAccessingSecurityScopedResource()
                    return continuation.resume(returning: (url, scoped))
                }
                let fm = FileManager.default
                do {
                    let folder = inbox.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                    let target = folder.appendingPathComponent(provider.suggestedName.map { name in
                        url.pathExtension.isEmpty || name.hasSuffix(".\(url.pathExtension)") ? name : "\(name).\(url.pathExtension)"
                    } ?? url.lastPathComponent)
                    do {
                        try fm.moveItem(at: url, to: target)
                    } catch {
                        try fm.copyItem(at: url, to: target)
                    }
                    continuation.resume(returning: (target, false))
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// Files picked with Add Missing Part…: they join the drop and are
    /// sorted with it.
    func addDroppedFiles(_ urls: [URL]) {
        guard var review = dropReview else { return }
        for url in urls where url.startAccessingSecurityScopedResource() {
            dropState.scoped.append(url)
        }
        review.sorting = true
        dropReview = review
        let all = review.urls + urls
        Task {
            let contents = await Task.detached(priority: .userInitiated) { DropSorter.sort(all) }.value
            guard var current = dropReview, current.id == review.id else { return }
            current.urls = all
            current.contents = contents
            current.sorting = false
            dropReview = current
        }
    }

    /// A dropped `file://` URL, for apps that share a file only as its URL.
    /// A web link gives nil.
    nonisolated private static func loadFileURL(_ provider: NSItemProvider) async -> (url: URL, scoped: Bool)? {
        guard provider.canLoadObject(ofClass: URL.self) else { return nil }
        return await withCheckedContinuation { (continuation: CheckedContinuation<(url: URL, scoped: Bool)?, Never>) in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.isFileURL else { return continuation.resume(returning: nil) }
                continuation.resume(returning: (url, url.startAccessingSecurityScopedResource()))
            }
        }
    }

    // MARK: Add Games sheet

    /// Whether another import sheet is up, which the Add Games sheet waits for.
    var isShowingImportSheet: Bool {
        archiveCheck != nil || showExtractionSheet || matchRequest != nil || importReview != nil
    }

    func cancelDrop() {
        AppDiagnostics.shared.event("library", "drop.cancelled")
        dropReview = nil
        cleanUpDrops()
    }

    func setDropGame(_ game: DroppedGame, included: Bool) {
        if included { dropReview?.excluded.remove(game.id) } else { dropReview?.excluded.insert(game.id) }
    }

    func setDropEngine(_ engine: EngineID, for game: DroppedGame) {
        dropReview?.engineChoices[game.id] = engine
    }

    /// The folder names the chosen games get, in the sheet's order: the
    /// folder's own name, or the first free `name 2`, `name 3` … when it is
    /// taken in the library or by an earlier game of the drop.
    func dropFolderNames(_ review: DropReview) -> [String: String] {
        var taken = Set(games.map { GameScanner.normalized($0.folderName) })
        taken.formUnion(folderCopies.map { GameScanner.normalized($0.folderName) })
        var names: [String: String] = [:]
        for game in review.chosenGames {
            let base = repository.uniqueFolderName(game.name.precomposedStringWithCanonicalMapping)
            var name = base
            var number = 2
            while taken.contains(GameScanner.normalized(name)) {
                name = "\(game.name) \(number)"
                number += 1
            }
            taken.insert(GameScanner.normalized(name))
            names[game.id] = name
        }
        return names
    }

    /// The Add button: the folders start copying and the complete archives
    /// join the archive queue. Incomplete archives and other files are left.
    func confirmDrop() {
        guard let review = dropReview, review.undecided.isEmpty, !review.sorting else { return }
        dropReview = nil
        let names = dropFolderNames(review)
        // The first game picked gets the newest date, so Recently Added
        // lists the games in the order they were dropped.
        let batchStart = Date()
        let inboxes = dropState.inboxes.map { $0.resolvingSymlinksInPath().path + "/" }
        let copies = review.chosenGames.enumerated().compactMap { offset, game -> FolderCopy? in
            guard let engine = review.engine(of: game), let name = names[game.id] else { return nil }
            let path = game.url.resolvingSymlinksInPath().path
            return FolderCopy(
                source: game.url,
                folderName: name,
                engine: engine,
                totalBytes: game.byteCount,
                addedAt: batchStart.addingTimeInterval(-Double(offset)),
                movable: inboxes.contains { path.hasPrefix($0) }
            )
        }
        AppDiagnostics.shared.event("library", "drop.add", ["folders": String(copies.count), "archives": String(review.contents.complete.count)])
        folderCopies += copies
        if !copies.isEmpty, dropState.copyWorker == nil {
            dropState.stopCopies = false
            dropState.copyWorker = Task { await runFolderCopies() }
        }
        let archiveURLs = review.contents.complete.flatMap(\.parts)
        if !archiveURLs.isEmpty {
            // Clear-cut archives go straight in; the rest open the Import
            // Archive sheet, one at a time.
            beginArchiveImport(archiveURLs, fromFiles: false, autoDefaults: true)
        }
        if copies.isEmpty && archiveURLs.isEmpty { cleanUpDrops() }
    }

    // MARK: Copying folders

    private func runFolderCopies() async {
        let repository = self.repository
        while let index = folderCopies.firstIndex(where: { !$0.started }) {
            if dropState.stopCopies { break }
            folderCopies[index].started = true
            let copy = folderCopies[index]
            let id = copy.id
            let progress = importProgress
            let relay = ExtractionRelay { done, _ in
                Task { @MainActor in progress.copied[id] = done }
            }
            dropState.copyRelay = relay
            let began = Date()
            // Utility priority keeps the disk work from crowding out the UI.
            let result: Result<Void, Error> = await Task.detached(priority: .utility) {
                do {
                    if copy.movable {
                        // A copy iOS made for the drop: moving it in is
                        // instant, and a second copy would double the space.
                        do {
                            try repository.adoptStagedFolder(copy.source, folderName: copy.folderName, engine: copy.engine, addedAt: copy.addedAt)
                            return .success(())
                        } catch {
                            // Falls back to copying, which reports the reason
                            // if it fails too.
                        }
                    }
                    try repository.copyGameFolder(copy.source, folderName: copy.folderName, engine: copy.engine, addedAt: copy.addedAt) { done in
                        relay.report(done, "")
                    }
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value
            dropState.copyRelay = nil
            folderCopies.removeAll { $0.id == id }
            importProgress.copied[id] = nil
            switch result {
            case .success:
                // Time and speed, to tell a clone (instant) from a real copy.
                let seconds = Date().timeIntervalSince(began)
                let mb = Double(copy.totalBytes) / 1_048_576
                AppDiagnostics.shared.event("library", "drop.copied", [
                    "folder": copy.folderName,
                    "engine": copy.engine.rawValue,
                    "from": copy.movable ? "iosCopy" : "original",
                    "mb": String(format: "%.0f", mb),
                    "seconds": String(format: "%.1f", seconds),
                    "mbPerSecond": String(format: "%.0f", seconds > 0 ? mb / seconds : 0),
                ])
                await refreshLibrary(offerNewGames: false)
                let key = GameScanner.normalized(copy.folderName)
                if let game = games.first(where: { GameScanner.normalized($0.folderName) == key }) {
                    dropState.copied.append(game.id)
                }
            case .failure(let error):
                if (error as? CocoaError)?.code == .userCancelled { break }
                AppDiagnostics.shared.event("library", "drop.copyFailed", ["folder": copy.folderName, "error": error.localizedDescription])
                alert = String(localized: "Couldn’t add “\(copy.folderName)”: \(error.localizedDescription)")
            }
        }
        folderCopies.removeAll()
        importProgress.copied = [:]
        dropState.copyWorker = nil
        let copied = dropState.copied
        dropState.copied = []
        if archiveState.worker != nil {
            // Reviewed together with the archives when they are done.
            archiveState.reviewFirst += copied
        } else {
            presentImportedGames(copied)
            cleanUpDrops()
        }
    }

    /// Stop All on the Recently Added header: copies and extractions stop,
    /// and what was not done yet is dropped.
    func stopAllImports() {
        AppDiagnostics.shared.event("library", "drop.stopAll")
        dropState.stopCopies = true
        dropState.copyRelay?.cancel()
        folderCopies.removeAll { !$0.started }
        if extraction != nil || !archiveState.queue.isEmpty { stopExtraction() }
    }

    /// Which Game Is This? for one game, Review New Games for several.
    func presentImportedGames(_ ids: [UUID]) {
        let ids = ids.filter { record($0) != nil }
        guard !ids.isEmpty else { return }
        if ids.count == 1, let game = record(ids[0]) {
            requestMatch(forImported: repository.gamesRoot.appendingPathComponent(game.folderName), engine: game.engine)
            return
        }
        newGamesToast = NewGamesToast(gameIDs: ids, names: ids.compactMap { record($0)?.title })
        reviewNewGames()
    }

    /// Lets go of the dropped files once nothing uses them: the access held
    /// to originals, and the copies iOS handed over.
    func cleanUpDrops() {
        guard dropReview == nil, dropState.copyWorker == nil, archiveState.worker == nil else { return }
        for url in dropState.scoped { url.stopAccessingSecurityScopedResource() }
        dropState.scoped = []
        for inbox in dropState.inboxes { try? FileManager.default.removeItem(at: inbox) }
        dropState.inboxes = []
    }

    // MARK: The drop target

    /// Counts what a drag holds by kind, from the names and types iOS
    /// shows before the drop.
    nonisolated static func preview(of providers: [NSItemProvider]) -> DropPreview {
        var preview = DropPreview()
        for provider in providers {
            let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
            let name = provider.suggestedName ?? ""
            if types.contains(where: { $0.conforms(to: .folder) })
                || DiscImage.hasImageName(URL(fileURLWithPath: name)) {
                // A disc image (BSXX) is added as a game folder of its own.
                preview.folders += 1
            } else if ArchiveFormat(fileName: name) != nil
                        || types.contains(where: { $0.conforms(to: .archive) }) {
                preview.archives += 1
            } else {
                preview.others += 1
            }
        }
        return preview
    }
}

// MARK: - Drop target

/// Shows the drop target over a screen while a drag is over Mikage. The drop
/// itself is taken by `WindowDropHandler`, on the window.
struct GameDropTarget: ViewModifier {
    @EnvironmentObject private var model: AppModel

    func body(content: Content) -> some View {
        content
            .overlay {
                if let preview = model.dropPreview {
                    DropTargetOverlay(preview: preview)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .animation(.easeOut(duration: 0.15), value: model.dropPreview)
    }
}

extension View {
    /// Shows the drop target on this screen while something is dragged over it.
    func acceptsGameDrops() -> some View { modifier(GameDropTarget()) }
}

/// One drop interaction on the window, so a drag from any app (Files, a
/// file manager, a browser's downloads) is taken wherever it lands: the
/// library, Settings, any sheet. SwiftUI's own drop modifiers sit on views
/// that UIKit doesn't always reach through the tab and sheet containers,
/// which left drags from other apps refused. While a game plays the drop is
/// refused, so the game never sees it.
@MainActor
final class WindowDropHandler: NSObject, UIDropInteractionDelegate {
    private weak var model: AppModel?
    private(set) lazy var interaction = UIDropInteraction(delegate: self)

    init(model: AppModel) {
        self.model = model
        super.init()
        // Leaving Mikage mid-drag doesn't always end the session here.
        NotificationCenter.default.addObserver(
            self, selector: #selector(clearPreview),
            name: UIApplication.willResignActiveNotification, object: nil
        )
    }

    @objc private func clearPreview() {
        model?.dropPreview = nil
    }

    private var accepting: Bool {
        guard let model else { return false }
        return model.player == nil && model.libraryReadable
    }

    /// Anything is taken. Other apps often label their items with their own
    /// types, which Mikage doesn't know and which so don't count as
    /// `public.item` here; asking for that refused every drag from them.
    /// What can't be read as a file ends up under Not Added.
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        !session.items.isEmpty
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnter session: UIDropSession) {
        guard accepting else { return }
        model?.dropPreview = AppModel.preview(of: session.items.map(\.itemProvider))
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        guard accepting else { return UIDropProposal(operation: .forbidden) }
        // The bottom of the window, safe area included, is the cancel area:
        // letting go there drops nothing.
        var overCancel = false
        if let view = interaction.view {
            let y = session.location(in: view).y
            overCancel = y >= view.bounds.height - view.safeAreaInsets.bottom - DropPreview.cancelHeight
        }
        if let model, model.dropPreview?.overCancel != overCancel {
            model.dropPreview?.overCancel = overCancel
        }
        return UIDropProposal(operation: overCancel ? .cancel : .copy)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) {
        model?.dropPreview = nil
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) {
        model?.dropPreview = nil
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        model?.dropPreview = nil
        guard accepting else { return }
        model?.receiveDrop(session.items.map(\.itemProvider))
    }
}

/// Adds the window's drop interaction once the view is in a window.
struct WindowDropInstaller: UIViewRepresentable {
    let model: AppModel

    func makeCoordinator() -> WindowDropHandler { WindowDropHandler(model: model) }

    func makeUIView(context: Context) -> InstallerView {
        let view = InstallerView()
        view.handler = context.coordinator
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: InstallerView, context: Context) {}

    final class InstallerView: UIView {
        var handler: WindowDropHandler?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window, let handler,
                  !window.interactions.contains(where: { $0 === handler.interaction }) else { return }
            window.addInteraction(handler.interaction)
        }
    }
}

/// The whole-window target while a drag is over Mikage.
struct DropTargetOverlay: View {
    let preview: DropPreview

    var body: some View {
        VStack(spacing: 12) {
            target
            cancelArea
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .background(Color(uiColor: .systemBackground).opacity(0.72).ignoresSafeArea())
        .accessibilityElement(children: .combine)
    }

    private var target: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Color.accentColor.opacity(preview.overCancel ? 0.04 : 0.1))
                .overlay {
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(preview.overCancel ? 0.35 : 1),
                                      style: StrokeStyle(lineWidth: 2.5, dash: [10, 6]))
                }
            VStack(spacing: 14) {
                Image(systemName: "plus")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 80, height: 80)
                    .background(Color.accentColor.opacity(0.2), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                Text("Drop to Add Games")
                    .font(.title.bold())
                Text("Game folders, ZIP, RAR and 7z archives, and archive parts")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                HStack(spacing: 8) {
                    if preview.folders > 0 { chip("folder", Text("\(preview.folders) folders")) }
                    if preview.archives > 0 { chip("doc.zipper", Text("\(preview.archives) archive files")) }
                    if preview.others > 0 { chip("doc", Text("\(preview.others) other")) }
                }
                .padding(.top, 4)
            }
            .padding(32)
            .opacity(preview.overCancel ? 0.4 : 1)
        }
    }

    /// Letting go here drops nothing. It sits at the bottom, matching the
    /// area `WindowDropHandler` treats as cancel.
    private var cancelArea: some View {
        HStack(spacing: 10) {
            Image(systemName: "xmark")
                .font(.headline)
            (preview.overCancel ? Text("Release to Cancel") : Text("Drop Here to Cancel"))
                .font(.headline)
        }
        .foregroundStyle(preview.overCancel ? Color.white : Color.red)
        .frame(maxWidth: .infinity)
        .frame(height: DropPreview.cancelHeight - 12)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(preview.overCancel ? Color.red : Color.red.opacity(0.12))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.red.opacity(preview.overCancel ? 0 : 0.5), style: StrokeStyle(lineWidth: 1.5, dash: [8, 5]))
        }
        .scaleEffect(preview.overCancel ? 1.03 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: preview.overCancel)
    }

    private func chip(_ icon: String, _ label: Text) -> some View {
        Label { label } icon: { Image(systemName: icon) }
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.thinMaterial, in: Capsule())
    }
}
