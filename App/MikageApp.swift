import SwiftUI
import VNCore

@main
struct MikageApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .tint(.indigo)
                .preferredColorScheme(model.settings.appearance.colorScheme)
                .onOpenURL { url in
                    model.handleOpenedURL(url)
                }
        }
    }
}

struct PendingGameImport: Identifiable {
    let id = UUID()
    let url: URL
    let detectedEngines: [EngineID]
}

@MainActor
final class AppModel: ObservableObject {
    @Published var games: [GameRecord] = [] {
        didSet { sortedCache = nil }
    }
    @Published var missingGames: [GameRecord] = []
    @Published var settings: PlayerSettings {
        didSet {
            sortedCache = nil
            AppDiagnostics.shared.event("settings", "preferences.changed", ["renderer": settings.renderer.rawValue, "appearance": settings.appearance.rawValue, "respectSilentMode": String(settings.respectSilentMode), "performance": String(settings.performance)])
            if let data = Self.encoded(settings) {
                defaults.set(data, forKey: Self.settingsKey)
            }
            if oldValue.blurImages != settings.blurImages {
                Task { await refreshAllArtwork() }
            }
        }
    }
    /// Bumped when a game's saves, patches or screenshots may have changed,
    /// so the cards read them again for their menus.
    @Published var gameFilesRevision = 0
    /// `sortedGames` until the games or the settings change: the library asks
    /// for it several times each time it draws.
    private var sortedCache: [GameRecord]?
    /// Where each card's art was found. Looking it up asks the file system,
    /// and the library asks for every card each time it draws.
    private var coverFiles: [CoverKey: CoverFile?] = [:]
    /// What the library tab is narrowed to. Not stored: a filter left on
    /// would make games look lost at the next launch.
    @Published var libraryFilter = LibraryFilter()
    @Published var importing = false
    @Published var scanning = false
    @Published var alert: String? {
        didSet {
            if let alert { AppDiagnostics.shared.event("app", "user.error", ["message": alert]) }
        }
    }
    @Published var player: GameRecord?
    /// The cover animating between the library and the player, if any.
    @Published var launchTransition: LaunchTransition?
    /// The ONScripter save slot the next launch starts from, if any.
    var pendingLoadSlot: Int?
    @Published var pendingImport: PendingGameImport?

    // MARK: Archive import

    /// The Import Archive sheet.
    @Published var archiveCheck: ArchiveCheck?
    /// The archive being extracted, shown as a card in the library. Its
    /// byte counts are not kept up to date here: the views read them from
    /// `importProgress`, so progress doesn't redraw the whole app.
    @Published var extraction: ArchiveExtraction? {
        didSet { importProgress.mirror(extraction) }
    }
    /// Live byte counts of the extraction and the folder copies.
    let importProgress = ImportProgress()
    @Published var showExtractionSheet = false
    /// The archive whose file list is being read.
    @Published var archiveReading: String?
    @Published var archivePasswordRequest: ArchivePasswordRequest?
    @Published var archiveAlert: ArchiveAlert?
    @Published var archiveEngineRequest: ArchiveEngineRequest?
    /// Asks "Stop Extracting?".
    @Published var confirmingStopExtraction = false
    @Published var showArchivePicker = false
    @Published var showFolderPicker = false
    let archiveState = ArchiveImportState()

    // MARK: Drag and drop

    /// The Add Games sheet for what was dropped.
    @Published var dropReview: DropReview?
    /// Game folders being copied in from a drop, as library cards.
    @Published var folderCopies: [FolderCopy] = []
    /// Archives waiting behind the one being extracted, for the cards.
    @Published var queuedArchiveNames: [String] = []
    /// What is being dragged over Mikage, for the drop target.
    @Published var dropPreview: DropPreview?
    let dropState = DropImportState()

    // MARK: Bangumi and VNDB

    /// Accounts whose tokens are in the Keychain, by service.
    @Published var accounts: [MetadataService: ServiceAccount] = [:]
    @Published var syncing = false
    @Published var lastSyncedAt: Date?
    @Published var lastSyncError: String?
    /// The glass notice over the library after a status changed by itself.
    @Published var toast: LibraryToast?
    /// Game folders a rescan found, offered for import.
    @Published var newGamesToast: NewGamesToast?
    /// The new games being reviewed one by one before they are added.
    @Published var importReview: ImportReview?
    /// A just-imported game waiting for its Bangumi/VNDB match.
    @Published var matchRequest: GameRecord?
    /// A game marked finished from the in-game menu, waiting for its rating.
    @Published var finishRequest: GameRecord?
    /// Games with a sync request in flight, so two cannot overlap.
    var syncingGames: Set<UUID> = []
    /// Whether Bangumi's website is signed in, which removing a collection needs.
    @Published var bangumiWebSignedIn = false
    /// Set when Bangumi refused both the refresh token and the website
    /// session, so the account has to sign in again.
    @Published var bangumiSignInExpired = false
    /// The Bangumi token renewal in flight, shared by concurrent requests.
    var bangumiRenewal: Task<BangumiToken, Error>?
    /// Games whose failed Bangumi removal was already reported this launch.
    var reportedRemovalFailures: Set<UUID> = []
    /// When linked games were last brought up to date.
    var lastLinkedRefresh: Date?
    /// Bangumi-only games already searched on VNDB this launch.
    var vndbLookups: Set<UUID> = []
    let tokens: any ServiceTokenStore

    private(set) var libraryReadable = true
    let repository: LibraryRepository
    /// Every session played, for the Activity tab.
    let playLog: PlayLogStore
    /// Bumped when the play log grew, so the Activity tab reads it again.
    @Published var playLogRevision = 0
    /// Games shipped in the app for testing engines, copied into the library
    /// once. Nil for a repository a caller passed in, like tests do.
    let builtInGamesRoot: URL?
    let krkrSession: any KRKRSession
    let defaults: UserDefaults

    private static let settingsKey = "settings.v1"

    /// The on-device layout: visible game folders in Documents, hidden identity
    /// and metadata in Application Support.
    static func appRepository() -> LibraryRepository {
        let fileManager = FileManager.default
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let applicationSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mikage", isDirectory: true)
        return LibraryRepository(documentsRoot: documents, metadataRoot: applicationSupport)
    }

    /// Sorted keys keep the encoded form stable so the normalizing rewrite in
    /// `init` only fires when a value actually changed.
    private static func encoded(_ settings: PlayerSettings) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(settings)
    }

    /// - Parameter configureDiagnostics: disabled by tests, which must not
    ///   install the process-wide log callback or touch the real log directory.
    init(
        repository: LibraryRepository? = nil,
        session: (any KRKRSession)? = nil,
        defaults: UserDefaults = .standard,
        tokens: (any ServiceTokenStore)? = nil,
        configureDiagnostics: Bool = true
    ) {
        self.defaults = defaults
        if configureDiagnostics {
            BangumiNetwork.shared.onEvent = { name, fields in
                AppDiagnostics.shared.event("network", name, fields)
            }
        }
        let library = repository ?? Self.appRepository()
        self.repository = library
        playLog = PlayLogStore(root: library.metadataRoot)
        builtInGamesRoot = repository == nil
            ? Bundle.main.resourceURL?.appendingPathComponent("BuiltInGames", isDirectory: true)
            : nil
        krkrSession = session ?? EngineSessionRouter(sessions: [
            .kirikiri: NativeKRKRSession(),
            .onscripter: NativeONSSession(),
            .artemis: NativeArtemisSession(),
            .renpy: NativeRenPySession(),
            .siglus: NativeSiglusSession(),
            .fvp: NativeFVPSession(),
            .bgi: NativeBGISession(),
            .yuris: NativeYurisSession(),
            .cmvs: NativeCMVSSession(),
            .softpal: NativeSoftPALSession(),
            .silky: NativeSilkySession(),
            .tyrano: NativeTyranoSession(),
            .bsxx: NativeBSXXSession()
        ])
        self.tokens = tokens ?? KeychainTokenStore()

        let stored = defaults.data(forKey: Self.settingsKey)
        let loadedSettings = stored
            .flatMap { try? JSONDecoder().decode(PlayerSettings.self, from: $0) }
            ?? PlayerSettings()
        // Decoding accepts display text persisted by earlier versions; rewrite
        // the file once so the stored form is always the stable raw values.
        let normalized = Self.encoded(loadedSettings)
        if let normalized, normalized != stored {
            defaults.set(normalized, forKey: Self.settingsKey)
        }

        settings = loadedSettings
        loadAccounts()

        if configureDiagnostics {
            do {
                try AppDiagnostics.shared.configure(enabled: defaults.bool(forKey: AppDiagnostics.preferenceKey))
            } catch {
                defaults.set(false, forKey: AppDiagnostics.preferenceKey)
                alert = String(localized: "Couldn’t start logging: \(error.localizedDescription)")
            }
            AppDiagnostics.shared.event("app", "launch")
        }

        do {
            try self.repository.ensureStructure()
            // Nothing is extracting yet, so any staging folder is left over.
            self.repository.removeStagingDirectories()
            let records = try self.repository.load()
            games = records.filter { $0.availability != .missing }
            missingGames = records.filter { $0.availability == .missing }
            recoverInterruptedSession()
        } catch {
            libraryReadable = false
            AppDiagnostics.shared.event("library", "initialization.failed", ["error": error.localizedDescription])
            alert = String(localized: """
                Couldn’t read the library: \(error.localizedDescription)
                The original file was kept at Application Support/Mikage/library-v2.json. Pull down to refresh and try again.
                """)
        }
    }

    /// Re-attempts the load that failed at launch. Returns false while the
    /// library is still unreadable, which keeps the mutating operations
    /// disabled rather than letting them write over a file we cannot parse.
    @discardableResult
    private func retryLoadIfNeeded() -> Bool {
        if libraryReadable { return true }
        do {
            let records = try repository.load()
            games = records.filter { $0.availability != .missing }
            missingGames = records.filter { $0.availability == .missing }
            libraryReadable = true
            AppDiagnostics.shared.event("library", "recovery.succeeded")
            recoverInterruptedSession()
            return true
        } catch {
            AppDiagnostics.shared.event("library", "recovery.failed", ["error": error.localizedDescription])
            return false
        }
    }

    var displayedGames: [GameRecord] { games }

    /// Games matching the search query, in the chosen sort order.
    func searchResults(_ query: String) -> [GameRecord] {
        sortedGames.filter { game in
            query.isEmpty
                || game.title.localizedCaseInsensitiveContains(query)
                || searchableTitles(game).contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    /// Every game in the chosen sort order. The library tab shows these; the
    /// search tab narrows them by what is typed there.
    var sortedGames: [GameRecord] {
        if let sortedCache { return sortedCache }
        let sorted = displayedGames
            .sorted {
                switch settings.sort {
                case .title:
                    return displayTitle($0).localizedStandardCompare(displayTitle($1)) == .orderedAscending
                case .size:
                    return $0.byteCount > $1.byteCount
                case .dateAdded:
                    return $0.addedAt > $1.addedAt
                case .recentlyPlayed:
                    return ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast)
                }
            }
        sortedCache = sorted
        return sorted
    }

    /// The library tab's games under its filter, in the chosen sort order.
    var libraryFilteredGames: [GameRecord] {
        libraryFilter.isActive ? sortedGames.filter(libraryFilter.matches) : sortedGames
    }

    var libraryFilterOptions: LibraryFilterOptions {
        LibraryFilterOptions(games: displayedGames, filter: libraryFilter)
    }

    var latest: GameRecord? {
        games
            .filter { $0.lastPlayedAt != nil && $0.availability.canLaunch }
            .max {
                ($0.lastPlayedAt ?? .distantPast) < ($1.lastPlayedAt ?? .distantPast)
            }
    }

    var totalSize: String {
        Self.size(displayedGames.reduce(0) { $0 + $1.byteCount })
    }

    nonisolated static func size(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    /// Game sizes in the library are always in GB, so cards compare at a glance.
    static func librarySize(_ count: Int64) -> String {
        librarySizeFormatter.string(fromByteCount: count)
    }

    // Formatters are costly to make, and every card needs both.
    private static let librarySizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = .useGB
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()

    private static let recencyFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        // Match the language the UI resolved to, not the device region.
        formatter.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        return formatter
    }()

    func recency(_ game: GameRecord) -> String {
        guard let date = game.lastPlayedAt else { return String(localized: "Not played yet") }
        // Under a minute reads as "just now" rather than a count of seconds.
        if Date().timeIntervalSince(date) < 60 { return String(localized: "Just now") }
        return Self.recencyFormatter.localizedString(for: date, relativeTo: Date())
    }

    func availabilityText(_ game: GameRecord) -> String {
        switch game.availability {
        case .ready:
            return game.launchTargetKind == .archive
                ? String(localized: "Launches \(game.launchTarget ?? "XP3")")
                : String(localized: "Ready to launch")
        case .invalid(let reason):
            return reason
        case .unsupported:
            return String(localized: "The \(game.engine.displayName) engine isn’t supported yet")
        case .missing:
            return String(localized: "Folder removed")
        }
    }

    /// Plays the game, from one of its saves when `slot` is given (only
    /// ONScripter games start from a save).
    /// `sourceKey` names where its cover is on screen (a library card or the
    /// Continue Playing hero, see `LaunchSourceFrames`) to lift it from.
    /// `closePage` closes the sheet it is in, called once the cover hides it.
    func launch(
        _ game: GameRecord,
        fromSaveSlot slot: Int? = nil,
        from sourceKey: String? = nil,
        closing closePage: (() -> Void)? = nil
    ) {
        // A second tap while the cover is still lifting, or a game already up.
        guard player == nil, launchTransition?.direction != .entering else { return }
        AppDiagnostics.shared.event("library", "launch.requested", ["engine": game.engine.rawValue, "folder": game.folderName, "slot": slot.map(String.init) ?? ""])
        do {
            let prepared = try repository.prepareLaunch(for: game.id)
            if let index = games.firstIndex(where: { $0.id == prepared.id }) {
                games[index] = prepared
            }
            AppDiagnostics.shared.event("library", "startup.resolved", [
                "target": prepared.launchTarget ?? "",
                "reason": prepared.chosenStartup == nil ? "automatic" : "userSelected"
            ])
            pendingLoadSlot = slot
            presentPlayer(prepared, from: sourceKey, closing: closePage)
        } catch {
            let message = error.localizedDescription
            guard let closePage else {
                alert = message
                return
            }
            closePage()
            Task { @MainActor in
                // The library shows the alert, which it can't under a sheet.
                await LaunchStageWindow.waitForSheet()
                alert = message
            }
        }
    }

    func launchConfiguration(for game: GameRecord) throws -> KRKRLaunchConfiguration {
        guard game.engine.isLaunchSupported, game.availability.canLaunch else {
            throw LibraryError.noGame
        }
        let directory = try repository.directory(for: game)
        let entryPoint = try repository.entryPoint(for: game)
        return KRKRLaunchConfiguration(
            gameDirectory: directory,
            entryPoint: entryPoint,
            targetKind: game.launchTargetKind ?? .directory,
            renderer: settings.renderer,
            floatingButton: settings.floatingButton,
            idleOpacity: settings.idleOpacity,
            threeFingerMenu: settings.threeFingerMenu,
            quickActions: settings.quickActions,
            tapStopsSkip: settings.tapStopsSkip,
            stretchToScreen: settings.stretchToScreen,
            superResolution: settings.superResolution,
            onSuperResolutionChange: { [weak self] in self?.settings.superResolution = $0 },
            respectSilentMode: settings.respectSilentMode,
            performance: settings.performance,
            performanceDetail: settings.performanceDetail,
            gameTitle: displayTitle(game),
            skippedMovies: SkippedMovies.runtimeList(enabled: settings.skipPatchVideos),
            engine: game.engine,
            loadSlot: takePendingLoadSlot(),
            textEncoding: repository.textEncoding(for: game),
            gameLanguage: repository.gameLanguage(for: game),
            screenshotTarget: ScreenshotTarget(
                store: repository.screenshots,
                gameID: game.id,
                title: displayTitle(game),
                includesHUD: settings.screenshotHUD
            )
        )
    }

    private func takePendingLoadSlot() -> Int? {
        defer { pendingLoadSlot = nil }
        return pendingLoadSlot
    }

    /// Rescans the game folders. Folders the library didn't have are
    /// offered in the new-games toast unless `offerNewGames` is false.
    func refreshLibrary(showErrors: Bool = true, offerNewGames: Bool = true) async {
        guard !scanning else { return }
        // A pull-to-refresh is the retry path out of a failed launch load.
        guard retryLoadIfNeeded() else {
            if showErrors {
                alert = String(localized: "The library file still can’t be read. Check Application Support/Mikage/library-v2.json.")
            }
            return
        }
        scanning = true
        AppDiagnostics.shared.event("library", "scan.begin")
        defer { scanning = false }
        do {
            let repository = self.repository
            let builtInGamesRoot = self.builtInGamesRoot
            let known = Set((games + missingGames).map(\.id))
            let (snapshot, builtIn, archives) = try await Task.detached(priority: .userInitiated) {
                var copied: [String] = []
                if let builtInGamesRoot {
                    do {
                        copied = try repository.installBuiltInGames(from: builtInGamesRoot)
                        if !copied.isEmpty {
                            AppDiagnostics.shared.event("library", "builtin.installed", ["games": copied.joined(separator: ",")])
                        }
                    } catch {
                        AppDiagnostics.shared.event("library", "builtin.failed", ["error": error.localizedDescription])
                    }
                }
                let snapshot = try repository.scan()
                let archives = offerNewGames ? ((try? repository.archivesInDocuments()) ?? []) : []
                return (snapshot, Set(copied.map { ($0 as NSString).lastPathComponent }), archives)
            }.value
            apply(snapshot)
            if offerNewGames {
                announceNewGames(
                    snapshot.active.filter { !known.contains($0.id) && !builtIn.contains($0.folderName) },
                    archives: archives.filter { !isArchiveBusy($0) }
                )
            }
            AppDiagnostics.shared.event("library", "scan.end", ["active": String(snapshot.active.count), "missing": String(snapshot.missing.count)])
        } catch {
            AppDiagnostics.shared.event("library", "scan.failed", ["error": error.localizedDescription])
            if showErrors {
                alert = String(localized: "Couldn’t scan game folders: \(error.localizedDescription)")
            }
        }
    }

    func beginImport(_ url: URL) async {
        AppDiagnostics.shared.event("library", "import.begin", ["folder": url.lastPathComponent])
        guard !importing, libraryReadable else { return }
        importing = true
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
            importing = false
        }

        do {
            let detected = try await Task.detached(priority: .userInitiated) {
                try GameScanner.detectEngines(in: url)
            }.value
            if detected.count == 1, let engine = detected.first {
                AppDiagnostics.shared.event("library", "import.engineDetected", ["engine": engine.rawValue])
                let repository = self.repository
                try await Task.detached(priority: .userInitiated) {
                    try repository.importFolder(url, engine: engine)
                }.value
                await refreshLibrary(offerNewGames: false)
                requestMatch(forImported: url, engine: engine)
            } else {
                AppDiagnostics.shared.event("library", "import.engineSelectionRequired", ["matches": String(detected.count)])
                pendingImport = PendingGameImport(url: url, detectedEngines: detected)
            }
        } catch {
            alert = error.localizedDescription
        }
    }

    func importPending(_ pendingImport: PendingGameImport, as engine: EngineID) async {
        AppDiagnostics.shared.event("library", "import.engineSelected", ["folder": pendingImport.url.lastPathComponent, "engine": engine.rawValue])
        guard !importing, libraryReadable else { return }
        self.pendingImport = nil
        importing = true
        let url = pendingImport.url
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
            importing = false
        }
        do {
            let repository = self.repository
            try await Task.detached(priority: .userInitiated) {
                try repository.importFolder(url, engine: engine)
            }.value
            await refreshLibrary(offerNewGames: false)
            requestMatch(forImported: url, engine: engine)
        } catch {
            alert = error.localizedDescription
        }
    }

    func relink(_ game: GameRecord, to url: URL) async {
        AppDiagnostics.shared.event("library", "relink.requested", ["oldFolder": game.folderName, "newFolder": url.lastPathComponent])
        guard !importing, libraryReadable else { return }
        importing = true
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
            importing = false
        }
        do {
            let repository = self.repository
            try await Task.detached(priority: .userInitiated) {
                try repository.relink(game, to: url)
            }.value
            await refreshLibrary()
        } catch {
            alert = error.localizedDescription
        }
    }

    func forget(_ game: GameRecord) async {
        AppDiagnostics.shared.event("library", "recordDeletion.requested", ["folder": game.folderName])
        guard libraryReadable else { return }
        do {
            let repository = self.repository
            try await Task.detached(priority: .userInitiated) {
                try repository.forget(game)
            }.value
            logRemoval(of: game)
            await refreshLibrary()
        } catch {
            alert = error.localizedDescription
        }
    }

    /// Adds one session to the game's history.
    ///
    /// Re-reads the file under the repository lock instead of overwriting it
    /// with this actor's in-memory list: a background scan may have saved newer
    /// records since the game launched, and rebuilding from `games` would drop
    /// them. Only the two history fields of the one record are touched.
    func recordPlayback(of game: GameRecord, duration: TimeInterval) {
        AppDiagnostics.shared.event("library", "history.save", ["folder": game.folderName, "duration": String(duration)])
        guard libraryReadable else { return }
        do {
            let updated = try repository.mutate { records -> GameRecord? in
                guard let index = records.firstIndex(where: { $0.id == game.id }) else {
                    return nil
                }
                records[index].lastPlayedAt = Date()
                records[index].playTime += max(duration, 0)
                records[index].launchCount += 1
                return records[index]
            }
            guard let updated else {
                // The folder was forgotten or relinked while the game ran.
                AppDiagnostics.shared.event("library", "history.recordMissing", ["folder": game.folderName])
                alert = String(localized: "Play history wasn’t saved: the record for “\(game.title)” no longer exists.")
                return
            }
            if let activeIndex = games.firstIndex(where: { $0.id == game.id }) {
                games[activeIndex] = updated
            }
        } catch {
            alert = String(localized: "Couldn’t save play history: \(error.localizedDescription)")
        }
    }

    /// Art for cards and the continue hero: a cover the player chose always
    /// wins, then the linked banner or poster, then an image in the folder.
    func coverURL(_ game: GameRecord) -> URL? {
        coverFile(game)?.url
    }

    /// The same image with its rating, which decides whether it is blurred.
    func coverArt(_ game: GameRecord) -> ArtworkFile? {
        coverFile(game).map { artwork($0, of: game) }
    }

    private func coverFile(_ game: GameRecord) -> CoverFile? {
        let key = CoverKey(game, preferBanner: prefersBanner(game))
        if let known = coverFiles[key] { return known }
        let file = findCover(game, preferBanner: key.preferBanner)
        coverFiles[key] = .some(file)
        return file
    }

    /// Where a game's cover was found.
    private enum CoverFile {
        case custom(URL), banner(URL), poster(URL), folder(URL)

        var url: URL {
            switch self {
            case .custom(let url), .banner(let url), .poster(let url), .folder(let url): return url
            }
        }
    }

    private func artwork(_ file: CoverFile, of game: GameRecord) -> ArtworkFile {
        switch file {
        case .custom(let url):
            return ArtworkFile(url: url, imageID: ArtworkFile.customID)
        case .banner(let url):
            return ArtworkFile(
                url: url,
                imageID: game.link?.bannerSource ?? url.lastPathComponent,
                rating: game.link?.bannerFileRating
            )
        case .poster(let url):
            return ArtworkFile(
                url: url,
                imageID: game.link?.posterSource ?? url.lastPathComponent,
                rating: game.link?.posterFileRating
            )
        case .folder(let url):
            return ArtworkFile(url: url, imageID: "folder/\(game.detectedCoverPath ?? "")")
        }
    }

    /// Everything `findCover` reads from a record and the settings.
    private struct CoverKey: Hashable {
        let id: UUID
        let folder: String
        let custom, banner, poster, detected: String?
        let preferBanner: Bool

        init(_ game: GameRecord, preferBanner: Bool) {
            id = game.id
            folder = game.folderName
            custom = game.customCoverName
            banner = game.link?.bannerName
            poster = game.link?.posterName
            detected = game.detectedCoverPath
            self.preferBanner = preferBanner
        }
    }

    /// A picked image always shows; otherwise the setting decides which
    /// linked art leads, unless only the other one needn't be blurred.
    private func prefersBanner(_ game: GameRecord) -> Bool {
        guard let link = game.link, link.bannerChoice == nil, settings.bannerArt != .screenshot else { return true }
        return settings.blurImages.blurs(link.posterFileRating) && !settings.blurImages.blurs(link.bannerFileRating)
    }

    private func findCover(_ game: GameRecord, preferBanner: Bool) -> CoverFile? {
        if let custom = repository.customCoverURL(for: game) { return .custom(custom) }
        let banner = repository.artworkURL(named: game.link?.bannerName).map { CoverFile.banner($0) }
        let poster = repository.artworkURL(named: game.link?.posterName).map { CoverFile.poster($0) }
        // Linked art beats an image found in the folder.
        return (preferBanner ? banner ?? poster : poster ?? banner)
            ?? repository.detectedCoverURL(for: game).map { CoverFile.folder($0) }
    }

    /// The package art for the details page, portrait or landscape.
    func posterURL(_ game: GameRecord) -> URL? {
        posterFile(game)?.url
    }

    /// The same image with its rating, which decides whether it is blurred.
    func posterArt(_ game: GameRecord) -> ArtworkFile? {
        posterFile(game).map { artwork($0, of: game) }
    }

    private func posterFile(_ game: GameRecord) -> CoverFile? {
        // A linked game shows the service's cover and nothing the player
        // set; the player's covers belong to the library card and banner.
        let own = game.link != nil
            ? repository.artworkURL(named: game.link?.posterName).map { CoverFile.poster($0) }
            : repository.customCoverURL(for: game).map { CoverFile.custom($0) }
        return own ?? repository.detectedCoverURL(for: game).map { CoverFile.folder($0) }
    }

    /// The files a game can start from, for its page's startup picker.
    func startupChoices(_ game: GameRecord) -> [StartupFile] {
        (try? repository.startupCandidates(for: game)) ?? []
    }

    /// How a startup file is shown: "." is startup.tjs for KiriKiri and the
    /// folder's original data for the other engines.
    nonisolated static func startupName(_ relativePath: String?, engine: EngineID) -> String {
        guard let relativePath, relativePath != "." else {
            return engine == .kirikiri ? "startup.tjs" : String(localized: "Original")
        }
        return relativePath
    }

    /// `path` nil goes back to picking the startup file automatically.
    func chooseStartup(_ path: String?, for game: GameRecord) {
        AppDiagnostics.shared.event("library", "startup.choose", ["folder": game.folderName, "file": path ?? "auto"])
        do {
            let updated = try repository.chooseStartup(path, for: game)
            if let index = games.firstIndex(where: { $0.id == game.id }) {
                games[index] = updated
            }
        } catch {
            alert = String(localized: "Couldn’t change the startup file: \(error.localizedDescription)")
        }
    }

    /// The encoding an FVP, BGI or YU-RIS game's script is read with; nil when
    /// the YU-RIS runtime tells it from the scripts.
    func textEncoding(for game: GameRecord) -> GameTextEncoding? {
        repository.textEncoding(for: game)
    }

    /// `encoding` nil goes back to choosing automatically.
    func chooseTextEncoding(_ encoding: GameTextEncoding?, for game: GameRecord) {
        AppDiagnostics.shared.event("library", "encoding.choose", ["folder": game.folderName, "encoding": encoding?.rawValue ?? "auto"])
        do {
            let updated = try repository.chooseTextEncoding(encoding, for: game)
            if let index = games.firstIndex(where: { $0.id == game.id }) {
                games[index] = updated
            }
        } catch {
            alert = String(localized: "Couldn’t change the text encoding: \(error.localizedDescription)")
        }
    }

    /// The language a Silky game is played in; nil follows the device's
    /// languages among those the game folder offers.
    func gameLanguage(for game: GameRecord) -> GameLanguage? {
        repository.gameLanguage(for: game)
    }

    /// `language` nil goes back to choosing automatically.
    func chooseGameLanguage(_ language: GameLanguage?, for game: GameRecord) {
        AppDiagnostics.shared.event("library", "language.choose", ["folder": game.folderName, "language": language?.rawValue ?? "auto"])
        do {
            let updated = try repository.chooseGameLanguage(language, for: game)
            if let index = games.firstIndex(where: { $0.id == game.id }) {
                games[index] = updated
            }
        } catch {
            alert = String(localized: "Couldn’t change the language: \(error.localizedDescription)")
        }
    }

    /// The game's folder, for the pages that read it themselves.
    func gameDirectory(for game: GameRecord) -> URL? {
        try? repository.directory(for: game)
    }

    /// Encodes and writes off the main thread: a picked photo can be several
    /// thousand pixels on a side, and JPEG encoding it on the MainActor freezes
    /// the library while the user waits.
    func updateCover(_ game: GameRecord, image: UIImage) async {
        AppDiagnostics.shared.event("library", "cover.update", ["folder": game.folderName])
        guard libraryReadable else { return }
        do {
            let repository = self.repository
            let id = game.id
            let updated = try await Task.detached(priority: .userInitiated) {
                guard let data = image.jpegData(compressionQuality: 0.85) else {
                    throw LibraryError.noGame
                }
                return try repository.setCustomCover(for: id, jpegData: data)
            }.value
            coverFiles.removeAll()
            CoverCache.shared.invalidateAll()
            if let index = games.firstIndex(where: { $0.id == id }) {
                games[index] = updated
            }
        } catch {
            alert = error.localizedDescription
        }
    }

    private func apply(_ snapshot: LibrarySnapshot) {
        // A scan is when art that wasn't found can have arrived.
        coverFiles = coverFiles.filter { $0.value != nil }
        // Nearly every return to the app finds nothing new, and publishing the
        // same games would still sort and draw the whole library again.
        if games != snapshot.active { games = snapshot.active }
        if missingGames != snapshot.missing { missingGames = snapshot.missing }
    }
}
