import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import VNCore

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(WelcomeGuideView.seenKey) private var welcomeSeen = false
    @State private var showingWelcome = false
    /// Kept here, not on the model: everything that observes the model draws
    /// again when it publishes, the whole library included.
    @State private var tab = 0
    @ObservedObject private var updates = UpdateChecker.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        tabs
            .acceptsGameDrops()
            .background(WindowDropInstaller(model: model).frame(width: 0, height: 0))
            .fullScreenCover(item: $model.player) { game in
                PlayerView(game: game).environmentObject(model)
            }
            .sheet(item: $model.finishRequest) { game in
                RatingSheet(game: game, mode: .finish).environmentObject(model)
            }
            .task {
                await model.refreshLibrary(showErrors: false)
                await updates.checkIfDue(playing: model.player != nil)
            }
            .onChange(of: scenePhase) { phase in
                AppDiagnostics.shared.event("app", "scenePhase.changed", ["phase": String(describing: phase)])
                // A drag that left with Mikage (to the Home Screen or another
                // app) may never report that it ended.
                if phase != .active { model.dropPreview = nil }
                RevealedImages.library.sceneChanged(to: phase)
                if phase == .active {
                    Task {
                        await model.refreshLibrary(showErrors: false)
                        await model.syncPending()
                        await model.refreshLinkedGames()
                        await updates.checkIfDue(playing: model.player != nil)
                    }
                }
            }
            .onChange(of: canShowUpdate) { possible in
                if !possible { updates.hideCapsule() }
            }
            .task(id: canShowUpdate && updates.wantsCapsule) {
                guard canShowUpdate, updates.wantsCapsule else { return }
                // Not in the same moment the library appears.
                try? await Task.sleep(nanoseconds: 700_000_000)
                if !Task.isCancelled { updates.showCapsule() }
            }
            .sheet(item: $model.matchRequest) { game in
                MatchView(game: game).acceptsGameDrops().environmentObject(model)
            }
            .sheet(item: $model.importReview) { review in
                ImportReviewView(review: review).acceptsGameDrops().environmentObject(model)
            }
            .modifier(ArchiveImportPresentations())
            // Waits for a sheet already up (Import Archive, a match, the
            // progress sheet) to close, then opens.
            .sheet(isPresented: Binding(
                get: { model.dropReview != nil && !model.isShowingImportSheet },
                set: { if !$0, model.dropReview != nil { model.cancelDrop() } }
            )) {
                DropReviewView().environmentObject(model)
            }
            .sheet(isPresented: $showingWelcome) {
                WelcomeGuideView().environmentObject(model)
            }
            .onAppear {
                if !welcomeSeen { showingWelcome = true }
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 8) {
                    if let toast = model.newGamesToast {
                        NewGamesToastView(toast: toast)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if let toast = model.toast {
                        LibraryToastView(toast: toast)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if updates.showsCapsule, let release = updates.available {
                        UpdateCapsule(version: release.version) {
                            updates.hideCapsule()
                            tab = 1
                            updates.showsPage = true
                        } dismiss: {
                            updates.hideCapsule()
                        }
                        .transition(UpdateCapsule.transition(
                            reduceMotion: reduceMotion, towardSettings: sizeClass == .compact
                        ))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 72)
            }
            .animation(.spring(response: 0.4, dampingFraction: 0.8), value: updates.showsCapsule)
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: model.toast)
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: model.newGamesToast)
            .alert("Notice", isPresented: Binding(
                get: { model.alert != nil },
                set: { if !$0 { model.alert = nil } }
            )) {
                Button("OK", role: .cancel) { model.alert = nil }
            } message: {
                Text(model.alert ?? "")
            }
    }

    /// The update capsule only comes over the library itself, and waits for
    /// games, sheets and the other notices to be gone.
    private var canShowUpdate: Bool {
        tab == 0 && scenePhase != .background
            && model.player == nil && model.launchTransition == nil
            && model.newGamesToast == nil && model.toast == nil
            && model.finishRequest == nil && model.dropReview == nil && !model.isShowingImportSheet
            && !showingWelcome && welcomeSeen
    }

    /// iOS 18 and later get the floating tab bar with a separate search tab,
    /// which becomes a sidebar on iPad. Earlier systems keep a classic tab bar
    /// with the same four destinations.
    @ViewBuilder
    private var tabs: some View {
        if #available(iOS 18.0, *) {
            TabView(selection: $tab) {
                Tab("Library", systemImage: "books.vertical", value: 0) {
                    LibraryView()
                }
                Tab("Activity", systemImage: "chart.bar", value: 3) {
                    ActivityView()
                }
                Tab("Settings", systemImage: "gearshape", value: 1) {
                    SettingsView()
                }
                .badge(updates.badge)
                Tab(value: 2, role: .search) {
                    LibrarySearchView()
                }
            }
            .tabViewStyle(.sidebarAdaptable)
        } else {
            TabView(selection: $tab) {
                LibraryView()
                    .tabItem { Label("Library", systemImage: "books.vertical.fill") }
                    .tag(0)
                ActivityView()
                    .tabItem { Label("Activity", systemImage: "chart.bar.fill") }
                    .tag(3)
                SettingsView()
                    .tabItem { Label("Settings", systemImage: "gearshape.fill") }
                    .badge(updates.badge)
                    .tag(1)
                LibrarySearchView()
                    .tabItem { Label("Search", systemImage: "magnifyingglass") }
                    .tag(2)
            }
        }
    }
}

struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showMissingGames = false
    @State private var showScreenshots = false
    @State private var showFilter = false
    @State private var pulledToRefresh = false
    @Environment(\.colorScheme) private var colorScheme

    private var regular: Bool { sizeClass == .regular }

    /// ZIP, RAR and 7z. RAR and 7z have no system type before iOS 26, so
    /// they are declared by identifier.
    static var archiveTypes: [UTType] {
        [.zip,
         UTType("com.rarlab.rar-archive") ?? UTType(importedAs: "com.rarlab.rar-archive"),
         UTType("org.7-zip.7-zip-archive") ?? UTType(importedAs: "org.7-zip.7-zip-archive")]
    }

    private var activity: LibraryActivity? {
        if model.importing { return .importing }
        if model.archiveReading != nil { return .readingArchive }
        // Pulling down has its own spinner.
        return model.scanning && !pulledToRefresh ? .scanning : nil
    }

    /// Everything that is not waiting on an engine runtime. Games with a broken
    /// launch target stay here, disabled, with the reason under the title.
    private var playableGames: [GameRecord] {
        model.sortedGames.filter { $0.availability != .unsupported }
    }

    /// Games added in the last week and not played yet, newest first. They
    /// stay above the rest until they're played or a week has passed. When
    /// every game is new, as on a first scan, there is nothing to set apart.
    /// How many of `recent` go before the cards of games being added.
    private func importCardsIndex(in recent: [GameRecord]) -> Int {
        guard model.extraction == nil, model.queuedArchiveNames.isEmpty,
              let newest = model.folderCopies.map(\.addedAt).max() else { return 0 }
        return recent.prefix { $0.addedAt > newest }.count
    }

    private var recentlyAdded: [GameRecord] {
        let cutoff = Date().addingTimeInterval(-7 * 24 * 60 * 60)
        let playable = playableGames
        let recent = playable
            .filter { $0.addedAt > cutoff && $0.launchCount == 0 && $0.availability.canLaunch }
            .sorted { $0.addedAt > $1.addedAt }
        return recent.count < playable.count ? recent : []
    }

    /// Recognised engines whose runtime has not landed yet.
    private var comingSoonGames: [GameRecord] {
        model.sortedGames.filter { $0.availability == .unsupported }
    }

    /// Height of the pinned header, including the status bar area.
    @State private var headerHeight: CGFloat = 0

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let topInset = proxy.safeAreaInsets.top

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if let latest = model.latest {
                            ContinueBanner(
                                game: latest,
                                topInset: topInset,
                                headerHeight: headerHeight,
                                regular: regular
                            )
                        } else {
                            Color.clear.frame(height: headerHeight)
                        }

                        if !model.displayedGames.isEmpty {
                            let options = model.libraryFilterOptions
                            if LibraryFilterBar.isShown(options, filter: model.libraryFilter) {
                                LibraryFilterBar(options: options)
                                    .padding(.top, 12)
                                    .padding(.bottom, -6)
                            }
                        }

                        VStack(alignment: .leading, spacing: 12) {
                            if model.displayedGames.isEmpty && model.extraction == nil {
                                emptyLibrary
                            } else {
                                sections
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 18)
                        .padding(.bottom, 24)
                    }
                }
                .refreshable {
                    pulledToRefresh = true
                    await model.refreshLibrary()
                    pulledToRefresh = false
                }
                // Content runs under the status bar and the pinned header.
                .ignoresSafeArea(edges: .top)
                .overlay(alignment: .top) {
                    header(topInset: topInset)
                        .background(
                            GeometryReader { header in
                                Color.clear.preference(key: HeaderHeightKey.self, value: header.size.height)
                            }
                        )
                        .ignoresSafeArea(edges: .top)
                }
                .onPreferenceChange(HeaderHeightKey.self) { headerHeight = $0 }
            }
            .background(AppBackground())
            .toolbar(.hidden, for: .navigationBar)
        }
        .fileImporter(isPresented: $model.showFolderPicker, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                Task { await model.beginImport(url) }
            case .failure(let error):
                model.alert = error.localizedDescription
            }
        }
        .fileImporter(
            isPresented: $model.showArchivePicker,
            allowedContentTypes: Self.archiveTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                model.beginArchiveImport(urls, fromFiles: true)
            case .failure(let error):
                model.alert = error.localizedDescription
            }
        }
        .sheet(isPresented: $showMissingGames) {
            MissingGamesView().environmentObject(model)
        }
        .sheet(isPresented: $showFilter) {
            LibraryFilterSheet().environmentObject(model)
        }
        .sheet(isPresented: $showScreenshots, onDismiss: { model.gameFilesRevision += 1 }) {
            NavigationStack {
                ScreenshotLibraryView(gameID: nil, showsDone: true)
            }
            .environmentObject(model)
        }
        .confirmationDialog(
            "Choose Game Engine",
            isPresented: Binding(
                get: { model.pendingImport != nil },
                set: { if !$0 { model.pendingImport = nil } }
            ),
            titleVisibility: .visible,
            presenting: model.pendingImport
        ) { pending in
            ForEach(EngineID.allCases) { engine in
                Button(engine.displayName) {
                    Task { await model.importPending(pending, as: engine) }
                }
            }
            Button("Cancel", role: .cancel) {
                model.pendingImport = nil
            }
        } message: { pending in
            if pending.detectedEngines.isEmpty {
                Text("Couldn’t recognize “\(pending.url.lastPathComponent)”. Choose the engine it uses.")
            } else {
                Text("Several engines match “\(pending.url.lastPathComponent)”. Confirm which one it uses.")
            }
        }
    }

    // MARK: Header

    /// Pinned like the Photos library header: the large title and its count on
    /// the left, glass buttons on the same row, over a blur that fades out
    /// downward so covers and cards scroll softly underneath.
    private func header(topInset: CGFloat) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Library")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                LibraryActivityLine(activity: activity) {
                    if model.libraryFilter.isActive {
                        Text("\(model.libraryFilteredGames.count) of \(model.displayedGames.count) games")
                    } else {
                        Text("\(model.displayedGames.count) games")
                    }
                }
                .font(.subheadline.weight(.semibold))
            }
            // Four buttons and a long title are more than a small iPhone fits.
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            Spacer(minLength: 0)
            headerButtons
        }
        .foregroundStyle(.white)
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .padding(.top, topInset + 6)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity)
        .background(alignment: .top) {
            ProgressiveHeaderBlur()
        }
        .environment(\.colorScheme, .dark)
    }

    private var headerButtons: some View {
        HStack(spacing: 0) {
            if !model.missingGames.isEmpty {
                Button {
                    showMissingGames = true
                } label: {
                    Image(systemName: "questionmark.folder")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Missing games: \(model.missingGames.count)")
                .accessibilityIdentifier("missing-games-button")
            }
            if !model.displayedGames.isEmpty { filterButton }
            viewMenu
            importMenu
        }
        .font(.title3.weight(.medium))
        .tint(Color.primary)
        .nativeGlassCapsule()
    }

    private var filterButton: some View {
        let active = model.libraryFilter.isActive
        return Button {
            showFilter = true
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .frame(width: 34, height: 34)
                .background(active ? Color.indigo : Color.clear, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(active ? Text("Filter, \(model.libraryFilter.count) on") : Text("Filter"))
        .accessibilityIdentifier("library-filter-button")
    }

    private var viewMenu: some View {
        LibraryViewMenu(model: model, appearance: colorScheme) { showScreenshots = true }
            .frame(width: 44, height: 44)
    }

    private var importMenu: some View {
        Menu {
            Button { model.showFolderPicker = true } label: {
                Label("Import Folder", systemImage: "folder.badge.plus")
            }
            Button { model.showArchivePicker = true } label: {
                Label {
                    // Two Texts render as a title and subtitle in a menu.
                    VStack {
                        Text("Import Archive")
                        Text("ZIP, RAR or 7z")
                    }
                } icon: {
                    Image(systemName: "doc.zipper")
                }
            }
            Section {
                Text("You can also drop game folders and archives into Mikage in the Files app.")
            }
        } label: {
            Label("Add Game", systemImage: "plus")
                .labelStyle(.iconOnly)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(model.importing)
        .accessibilityLabel("Add Game")
    }

    // MARK: Sections

    @ViewBuilder
    private var sections: some View {
        // A filter covers the whole library, so its games go in one section.
        let filtering = model.libraryFilter.isActive
        let recent = filtering ? [] : recentlyAdded
        let recentIDs = Set(recent.map(\.id))
        let playable = playableGames.filter { !recentIDs.contains($0.id) }
        let comingSoon = comingSoonGames

        let adding = (model.extraction == nil ? 0 : 1) + model.folderCopies.count + model.queuedArchiveNames.count
        if !recent.isEmpty || adding > 0 {
            HStack(alignment: .firstTextBaseline) {
                Text("Recently Added")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if adding > 1 {
                    Text("Adding \(adding)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Stop All", role: .destructive) { model.stopAllImports() }
                        .font(.footnote.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                } else {
                    Text("\(recent.count + adding) games")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if !recent.isEmpty || adding > 0 {
                // The cards sit where their games will land: after the games
                // picked before them, before older ones. Archives get their
                // date when done, so their cards lead.
                GameGrid(games: recent, importCardsAt: adding > 0 ? importCardsIndex(in: recent) : nil)
                    .padding(.bottom, 12)
            }
        }

        if filtering {
            matchingGames
        } else {
            unfilteredSections(playable: playable, comingSoon: comingSoon)
        }
    }

    @ViewBuilder
    private var matchingGames: some View {
        let games = model.libraryFilteredGames
        if games.isEmpty {
            // The sheet doesn't offer choices without games, but a game can
            // leave the filter, as when it is finished or deleted.
            VStack(spacing: 8) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("No Matching Games")
                    .font(.title3.bold())
                Text("None of your games match these filters anymore.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Clear Filters") {
                    withAnimation(.easeOut(duration: 0.2)) { model.libraryFilter = LibraryFilter() }
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
        } else {
            sectionHeader("Matching Games", games: games)
        }
        // Kept when empty: it presents the details sheet, where a new status
        // can take the last game out of the filter.
        GameGrid(games: games)
    }

    /// A section's title, with its number of games and their size.
    private func sectionHeader(_ title: LocalizedStringKey, games: [GameRecord]) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Spacer()
            (Text("\(games.count) games")
                + Text(verbatim: " · \(AppModel.librarySize(games.reduce(0) { $0 + $1.byteCount }))"))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func unfilteredSections(playable: [GameRecord], comingSoon: [GameRecord]) -> some View {
        if !playable.isEmpty {
            sectionHeader("All Games", games: playable)
            GameGrid(games: playable)
        }

        if !comingSoon.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text("Coming Soon")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Engine recognized. Playable once its runtime is added.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, playable.isEmpty ? 0 : 12)
            GameGrid(games: comingSoon)
        }
    }

    @ViewBuilder
    private var emptyLibrary: some View {
        if #available(iOS 17.0, *) {
            ContentUnavailableView {
                Label("Your Stories Start Here", systemImage: "books.vertical")
            } description: {
                Text("Put game folders or ZIP, RAR and 7z archives directly in Documents. They’re scanned automatically when you return to the app.")
            } actions: {
                Button("Import Game") { model.showFolderPicker = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.importing)
            }
            .padding(.top, 60)
        } else {
            VStack(spacing: 15) {
                Label("Your Stories Start Here", systemImage: "books.vertical")
                    .font(.title3.weight(.semibold))
                Text("Put game folders or ZIP, RAR and 7z archives directly in Documents. They’re scanned automatically when you return to the app.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Import Game") { model.showFolderPicker = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.importing)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 60)
        }
    }
}

/// The last played game under the pinned header: its cover, play history and
/// Resume.
private struct ContinueBanner: View {
    @EnvironmentObject private var model: AppModel
    let game: GameRecord
    let topInset: CGFloat
    let headerHeight: CGFloat
    let regular: Bool
    @ObservedObject private var revealed = RevealedImages.library

    var body: some View {
        CoverHero(
            url: model.coverURL(game),
            concealed: blurKey.map { !revealed.shows($0) } ?? false,
            launchKey: LaunchSourceFrames.heroKey,
            topInset: topInset,
            headerHeight: headerHeight,
            height: coverHeroHeight(regular: regular, topInset: topInset)
        ) {
            info
        }
    }

    /// What the cover is shown by, if it is one that blurs.
    private var blurKey: String? {
        guard let art = model.coverArt(game), model.blurs(art, of: game) else { return nil }
        return RevealedImages.key(art, of: game)
    }

    private func blurButton(_ key: String) -> some View {
        let concealed = !revealed.shows(key)
        return Button { revealed.toggle(key) } label: {
            Label(
                concealed ? LocalizedStringKey("Show") : LocalizedStringKey("Hide"),
                systemImage: concealed ? "eye" : "eye.slash"
            )
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .nativeGlassCapsule()
        .accessibilityLabel(concealed ? LocalizedStringKey("Show Cover") : LocalizedStringKey("Hide Cover"))
    }

    private var info: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Continue Playing")
                    .font(.caption.weight(.semibold))
                    .tracking(2)
                    .opacity(0.9)
                Text(model.displayTitle(game))
                    .font(regular ? .largeTitle.bold() : .title2.bold())
                    .lineLimit(2)
                Text("\(model.recency(game)) · Played \(game.playTime.playTimeSummary)")
                    .font(regular ? .subheadline : .footnote)
                    .opacity(0.88)
                    .lineLimit(1)
            }
            .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 10) {
                if let blurKey { blurButton(blurKey) }
                Button {
                    model.launch(
                        game,
                        from: LaunchSourceFrames.heroKey
                    )
                } label: {
                    Label("Resume", systemImage: "play.fill")
                        .font(.headline)
                        .padding(.horizontal, 4)
                }
                .nativeGlassButtonStyle(prominent: true)
                .controlSize(.large)
                .accessibilityLabel("Continue Playing: \(model.displayTitle(game))")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, regular ? 28 : 20)
        .padding(.bottom, regular ? 26 : 22)
    }
}

/// A cover under a pinned header, as one composition built from it:
/// - the top band (about the status bar plus 70 pt) is the color of the
///   cover's top edge, fading into
/// - a full-bleed, pre-blurred copy of the cover behind everything;
/// - the cover itself, sharp and fitted rather than cropped, starts below
///   the header text, and its edges are masked into the blur;
/// - the bottom darkens behind `info`.
struct CoverHero<Info: View>: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.displayScale) private var displayScale
    let url: URL?
    /// The cover is blurred now.
    let concealed: Bool
    /// Names the cover for the launch animation, when a game starts from it.
    var launchKey: String?
    /// Safe-area top (status bar) the hero extends behind.
    let topInset: CGFloat
    /// Bottom edge of the pinned header, including its fade.
    let headerHeight: CGFloat
    /// Of the whole hero, `topInset` included.
    let height: CGFloat
    @ViewBuilder let info: () -> Info
    @ObservedObject private var covers = CoverCache.shared
    @State private var artwork: HeroArtwork?

    private var topColor: UIColor { artwork?.topColor ?? UIColor(white: 0.22, alpha: 1) }

    /// Decode size for the cover; also the cache key, so it stays fixed.
    private var decodeSize: CGSize { CGSize(width: 600, height: 600) }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                backdrop(size: size)
                if let artwork {
                    foreground(artwork, in: size)
                }
                // Contrast for the text and buttons at the bottom.
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.5),
                        .init(color: .black.opacity(0.65), location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .allowsHitTesting(false)
                info()
                    .frame(width: size.width, height: size.height, alignment: .bottomLeading)
            }
        }
        .frame(height: height)
        .clipped()
        // The hero's top color continues above it, so pulling the library
        // down reveals more of the band instead of the page background.
        .background(alignment: .top) {
            Color(uiColor: topColor)
                .frame(height: 1200)
                .offset(y: -1200 + 1)
                .accessibilityHidden(true)
        }
        .environment(\.colorScheme, .dark)
        .task(id: "\(url?.path ?? "none")|\(covers.generation)") {
            await load()
        }
    }

    // MARK: Layers

    private func backdrop(size: CGSize) -> some View {
        let top = Color(uiColor: topColor)
        // The color band covers the status bar and about 70 pt more.
        let band = min(1, (topInset + 70) / max(size.height, 1))
        return ZStack {
            top
            if let artwork {
                Image(uiImage: artwork.blurred)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .opacity(0.9)
            }
            LinearGradient(
                stops: [
                    .init(color: top, location: 0),
                    .init(color: top.opacity(0.6), location: band * 0.6),
                    .init(color: top.opacity(0), location: band)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
    }

    private func foreground(_ artwork: HeroArtwork, in size: CGSize) -> some View {
        let frame = Self.foregroundFrame(
            aspect: artwork.aspectRatio,
            in: size,
            preferredTop: max(topInset + 50, headerHeight - 22),
            minimumTop: topInset + 40
        )
        // Portrait covers are narrower than the hero: fade their sides too.
        let sideStops: [Gradient.Stop] = frame.width >= size.width - 0.5
            ? [.init(color: .black, location: 0), .init(color: .black, location: 1)]
            : [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.12),
                .init(color: .black, location: 0.88),
                .init(color: .clear, location: 1)
            ]
        // The cover is on the launch stage.
        let lifted = launchKey != nil && model.launchTransition?.liftedKey == launchKey
        return Image(uiImage: artwork.cover)
            .resizable()
            .scaledToFit()
            .frame(width: frame.width, height: frame.height)
            .opacity(lifted ? 0 : 1)
            .animation(.easeOut(duration: 0.16), value: lifted)
            // A blurred cover leaves only the backdrop, which is one already.
            .opacity(concealed ? 0 : 1)
            // Where Resume lifts the cover from.
            .background { if let launchKey { LaunchSourceReader(key: launchKey) } }
            // Fade the top into the color band and the bottom into the
            // darkened info area, so no edge of the cover shows.
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.14),
                        .init(color: .black, location: 0.62),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .mask(LinearGradient(stops: sideStops, startPoint: .leading, endPoint: .trailing))
            .offset(x: frame.minX, y: frame.minY)
            .accessibilityHidden(true)
    }

    /// Fits the cover in the hero below `preferredTop`. A cover too tall to
    /// fit there moves up, but never above `minimumTop`, before it is scaled
    /// down to the remaining height; wide covers span the full width.
    static func foregroundFrame(
        aspect: CGFloat,
        in size: CGSize,
        preferredTop: CGFloat,
        minimumTop: CGFloat
    ) -> CGRect {
        guard aspect > 0, size.width > 0, size.height > 0 else { return .zero }
        let fullWidthHeight = size.width / aspect
        // Room below the header that keeps the whole cover inside the hero.
        let top = min(preferredTop, max(minimumTop, size.height - fullWidthHeight))
        let available = size.height - top
        if fullWidthHeight <= available {
            return CGRect(x: 0, y: top, width: size.width, height: fullWidthHeight)
        }
        let width = available * aspect
        return CGRect(x: (size.width - width) / 2, y: top, width: width, height: available)
    }

    private func load() async {
        guard let url else {
            artwork = nil
            return
        }
        // A cache hit appears without a fade so returning to the tab is calm.
        if let hit = CoverCache.shared.cachedHeroArtwork(url, size: decodeSize, scale: displayScale) {
            artwork = hit
            return
        }
        let processed = await CoverCache.shared.heroArtwork(
            for: url,
            size: decodeSize,
            scale: displayScale
        )
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.25)) { artwork = processed }
    }
}

/// The hero's height on every tab that has one: about 313 pt on an iPhone 13
/// Pro (266 + its 47 pt status bar).
func coverHeroHeight(regular: Bool, topInset: CGFloat) -> CGFloat {
    (regular ? 380 : 266) + topInset
}

struct HeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// A blur that is full strength under the status bar and fades to nothing at
/// the bottom of the header, with a dark scrim so white text stays legible
/// over any cover or card.
struct ProgressiveHeaderBlur: View {
    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.45),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            LinearGradient(
                colors: [.black.opacity(0.5), .black.opacity(0.2), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .allowsHitTesting(false)
    }
}

/// The search tab: every game, narrowed by the query typed in the tab bar.
struct LibrarySearchView: View {
    @EnvironmentObject private var model: AppModel
    /// Local, so typing redraws the search tab alone.
    @State private var query = ""

    var body: some View {
        let results = model.searchResults(query)
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if results.isEmpty {
                        emptyResults
                    } else {
                        GameGrid(games: results)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .background(AppBackground())
            .navigationTitle("Search")
            .searchable(text: $query, prompt: "Search Games")
            .autocorrectionDisabled()
            .scrollDismissesKeyboard(.interactively)
        }
    }

    @ViewBuilder
    private var emptyResults: some View {
        let title: LocalizedStringKey = model.displayedGames.isEmpty ? "Your Library Is Empty" : "No Games Found"
        let detail: LocalizedStringKey = model.displayedGames.isEmpty ? "Import games in the Library first" : "Try a different name"
        if #available(iOS 17.0, *) {
            ContentUnavailableView(
                title,
                systemImage: "magnifyingglass",
                description: Text(detail)
            )
            .padding(.top, 50)
        } else {
            VStack(spacing: 12) {
                Label(title, systemImage: "magnifyingglass")
                    .font(.title3.weight(.semibold))
                Text(detail).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 70)
        }
    }
}

/// Game cards in the chosen layout. Tapping launches; long-press shows a
/// preview with the game's details, status and match actions.
struct GameGrid: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var selectedGame: GameRecord?
    @State private var matchGame: GameRecord?
    @State private var finishGame: GameRecord?
    @State private var coverGame: GameRecord?
    @State private var artGame: GameRecord?
    @State private var savesGame: GameRecord?
    @State private var screenshotsGame: GameRecord?
    @State private var showCoverPicker = false
    @State private var coverPhoto: PhotosPickerItem?
    @State private var deleteRequest: GameRecord?
    @ObservedObject private var covers = CoverCache.shared
    let games: [GameRecord]
    /// Where the cards of games being added go among `games`, if anywhere.
    var importCardsAt: Int? = nil

    private var gamesBefore: ArraySlice<GameRecord> { games.prefix(importCardsAt ?? games.count) }
    private var gamesAfter: ArraySlice<GameRecord> { games.dropFirst(importCardsAt ?? games.count) }

    private var columns: [GridItem] {
        if model.settings.listLayout {
            return [GridItem(.flexible())]
        }
        return [GridItem(.adaptive(minimum: minimumCardWidth), spacing: 12)]
    }

    private var masonry: Bool {
        model.settings.coverLayout == .masonry && !model.settings.listLayout
    }

    /// Bumped when Masonry has read more cover shapes, to lay out again.
    @State private var aspectsRead = 0
    @State private var gridWidth: CGFloat = 0

    var body: some View {
        cards
        .sheet(item: $selectedGame, onDismiss: filesMayHaveChanged) {
            GameDetailView(game: $0).environmentObject(model)
        }
        .sheet(item: $savesGame, onDismiss: filesMayHaveChanged) {
            GameDetailView(game: $0, opening: .saves).environmentObject(model)
        }
        .sheet(item: $screenshotsGame, onDismiss: filesMayHaveChanged) { game in
            NavigationStack {
                ScreenshotLibraryView(gameID: game.id, showsDone: true)
            }
            .environmentObject(model)
        }
        .sheet(item: $matchGame) {
            MatchView(game: $0).environmentObject(model)
        }
        .sheet(item: $finishGame) {
            RatingSheet(game: $0, mode: .finish).environmentObject(model)
        }
        .sheet(item: $artGame) {
            ArtworkChoiceView(game: $0).environmentObject(model)
        }
        .confirmationDialog(
            Text("Delete “\(deleteRequest.map { model.displayTitle($0) } ?? "")”?"),
            isPresented: Binding(
                get: { deleteRequest != nil },
                set: { if !$0 { deleteRequest = nil } }
            ),
            titleVisibility: .visible,
            presenting: deleteRequest
        ) { game in
            Button("Delete Game, Keep Saves", role: .destructive) {
                Task { await model.offload(game) }
            }
            Button("Delete Game and Saves", role: .destructive) {
                Task { await model.deleteGame(game) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { game in
            Text("The game folder (\(AppModel.librarySize(game.byteCount))) is removed from this device. Kept saves come back if you add the game again. Your Bangumi and VNDB lists don’t change.")
        }
        .photosPicker(isPresented: $showCoverPicker, selection: $coverPhoto, matching: .images)
        .onChange(of: coverPhoto) { item in
            guard let item, let game = coverGame else { return }
            coverPhoto = nil
            Task {
                do {
                    guard let data = try await item.loadTransferable(type: Data.self),
                          let image = UIImage(data: data) else { return }
                    await model.updateCover(game, image: image)
                } catch {
                    model.alert = error.localizedDescription
                }
            }
        }
    }

    private func filesMayHaveChanged() {
        model.gameFilesRevision += 1
    }

    /// Above this many games Masonry builds only the cards near the screen.
    private static let eagerMasonryLimit = 24

    /// Masonry as a lazy stack per column. `MasonryLayout` has to build and
    /// measure every card, which a large library feels each time it opens.
    private var lazyMasonry: some View {
        let width = gridWidth > 0 ? gridWidth : UIScreen.main.bounds.width - 32
        let columns = MasonryLayout.columns(
            width: width,
            count: MasonryLayout.columnCount(width: width, minimum: minimumCardWidth, spacing: 12),
            spacing: 12,
            // A card is its cover over about 60 points of text, so the
            // columns come out as even as measuring every card would.
            heights: games.map { game -> (CGFloat) -> CGFloat in
                let aspect = masonryAspect(game)
                return { $0 / aspect + 60 }
            }
        )
        return HStack(alignment: .top, spacing: 12) {
            ForEach(columns.indices, id: \.self) { column in
                LazyVStack(spacing: 12) {
                    ForEach(columns[column].map { games[$0] }) { game in
                        card(for: game, coverAspect: masonryAspect(game))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { gridWidth = proxy.size.width }
                    .onChange(of: proxy.size.width) { gridWidth = $0 }
            }
        )
    }

    @ViewBuilder
    private var cards: some View {
        if masonry && importCardsAt == nil && games.count > Self.eagerMasonryLimit {
            lazyMasonry
                .task(id: masonryTaskID) {
                    await readCoverShapes()
                }
        } else if masonry {
            MasonryLayout(minimumColumnWidth: minimumCardWidth, spacing: 12) {
                ForEach(gamesBefore) { game in
                    card(for: game, coverAspect: masonryAspect(game))
                }
                if importCardsAt != nil { ImportCards() }
                ForEach(gamesAfter) { game in
                    card(for: game, coverAspect: masonryAspect(game))
                }
            }
            .task(id: masonryTaskID) {
                await readCoverShapes()
            }
        } else {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(gamesBefore) { game in
                    card(for: game, coverAspect: nil)
                }
                if importCardsAt != nil { ImportCards() }
                ForEach(gamesAfter) { game in
                    card(for: game, coverAspect: nil)
                }
            }
        }
    }

    private var minimumCardWidth: CGFloat { sizeClass == .regular ? 180 : 150 }

    private func card(for game: GameRecord, coverAspect: CGFloat?) -> some View {
        Button {
            model.launch(
                game,
                from: LaunchSourceFrames.cardKey(game.id)
            )
        } label: {
            GameCard(game: game, list: model.settings.listLayout, coverAspect: coverAspect)
        }
        .buttonStyle(.plain)
        .disabled(!game.availability.canLaunch)
        .accessibilityLabel(
            game.availability.canLaunch
                ? Text("Play \(model.displayTitle(game))")
                : Text("\(model.displayTitle(game)), \(model.availabilityText(game))")
        )
        .modifier(CardBlurControls(
            game: game,
            list: model.settings.listLayout,
            coverAspect: coverAspect ?? 16 / 9
        ))
        .modifier(GameContextMenu(game: game, revision: model.gameFilesRevision) { facts in
            menu(for: game, facts: facts)
        } preview: {
            GamePreview(game: game).environmentObject(model)
        })
    }

    /// A Masonry card takes its cover's shape, within limits so a banner or
    /// a very tall image can't take over a column. Covers drawn from the
    /// folder name, and those not read yet, are 16:9.
    private func masonryAspect(_ game: GameRecord) -> CGFloat {
        _ = aspectsRead
        guard let url = model.coverURL(game),
              let aspect = CoverCache.shared.cachedAspectRatio(url)
        else { return 16 / 9 }
        return min(max(aspect, 0.5), 2.4)
    }

    private var masonryTaskID: String {
        games.map { model.coverURL($0)?.path ?? $0.id.uuidString }.joined(separator: "|")
            + "|\(covers.generation)"
    }

    private func readCoverShapes() async {
        var read = false
        for game in games {
            guard let url = model.coverURL(game), CoverCache.shared.cachedAspectRatio(url) == nil else { continue }
            if await CoverCache.shared.aspectRatio(of: url) != nil { read = true }
            if Task.isCancelled { return }
        }
        if read { aspectsRead += 1 }
    }

    @ViewBuilder
    private func menu(for game: GameRecord, facts: GameMenuFacts?) -> some View {
        Button { selectedGame = game } label: {
            Label("Game Details", systemImage: "info.circle")
        }
        if game.availability.canLaunch {
            Button { savesGame = game } label: {
                Label {
                    Text("Saves & Patches")
                    if let facts {
                        Text(verbatim: facts.savesSubtitle)
                    }
                } icon: {
                    Image(systemName: "archivebox")
                }
            }
        }
        if let screenshotCount = facts?.screenshotCount, screenshotCount > 0 {
            Button { screenshotsGame = game } label: {
                Label {
                    Text("Screenshots")
                    Text("\(screenshotCount) screenshots")
                } icon: {
                    Image(systemName: "photo.on.rectangle.angled")
                }
            }
        }
        Menu {
            StatusMenuItems(current: game.listEntry.status) { status in
                if status == .finished {
                    finishGame = game
                } else {
                    model.setStatus(status, for: game)
                }
            }
        } label: {
            if let status = game.listEntry.status {
                Label {
                    Text("Status")
                    Text(status.displayName)
                } icon: {
                    Image(systemName: status.symbol)
                }
            } else {
                Label("Status", systemImage: "circle.dashed")
            }
        }
        if game.listEntry.status != .finished {
            Button { finishGame = game } label: {
                Label("Mark as Finished", systemImage: "checkmark.seal")
            }
        }
        Divider()
        Button {
            coverGame = game
            showCoverPicker = true
        } label: {
            Label("Change Cover", systemImage: "photo")
        }
        BlurCoverMenuItem(model: model, game: game)
        if game.link != nil {
            Button { artGame = game } label: {
                Label("Choose Cover from Bangumi & VNDB", systemImage: "photo.on.rectangle")
            }
        }
        Button { matchGame = game } label: {
            Label(
                game.link == nil ? LocalizedStringKey("Find on Bangumi & VNDB") : LocalizedStringKey("Match Again"),
                systemImage: "link"
            )
        }
        Divider()
        Button(role: .destructive) { deleteRequest = game } label: {
            Label("Delete Game", systemImage: "trash")
        }
    }
}

/// A card's long-press menu. SwiftUI builds a menu's content with the card,
/// not when it opens, so what it says about the game's files is read ahead,
/// off the main thread, once the card appears.
private struct GameContextMenu<Items: View, Preview: View>: ViewModifier {
    @EnvironmentObject private var model: AppModel
    let game: GameRecord
    let revision: Int
    @ViewBuilder let items: (GameMenuFacts?) -> Items
    @ViewBuilder let preview: () -> Preview
    @State private var facts: GameMenuFacts?

    func body(content: Content) -> some View {
        content
            .contextMenu {
                items(facts)
            } preview: {
                preview()
            }
            .task(id: "\(revision)|\(game.launchCount)|\(game.launchTarget ?? "")") {
                let read = await model.menuFacts(game)
                if !Task.isCancelled { facts = read }
            }
    }
}

/// The lifted card shown while a game is long-pressed.
private struct GamePreview: View {
    @EnvironmentObject private var model: AppModel
    let game: GameRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GameCover(game: game, adaptive: model.settings.coverLayout == .adaptive)
                .frame(width: 320, height: 180)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.displayTitle(game))
                    .font(.headline)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if let status = game.listEntry.status {
                        Circle().fill(status.color).frame(width: 8, height: 8)
                        Text(status.displayName)
                    } else {
                        Text(game.engine.displayName)
                    }
                    if game.playTime >= 60 {
                        Text(verbatim: "·")
                        Text("Played \(game.playTime.playTimeSummary)")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(width: 320, alignment: .leading)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }
}

struct GameCard: View {
    @EnvironmentObject private var model: AppModel
    let game: GameRecord
    let list: Bool
    /// The cover frame's width over height in the Masonry layout; nil for
    /// the 16:9 frame of the other layouts.
    var coverAspect: CGFloat?

    private var comingSoon: Bool { game.availability == .unsupported }

    /// A KiriKiri game whose launch target could not be found.
    private var showsReason: Bool {
        if case .invalid = game.availability { return true }
        return false
    }

    private var meta: String {
        var parts = [game.engine.displayName, AppModel.librarySize(game.byteCount)]
        if !comingSoon { parts.append(model.recency(game)) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        if list {
            row
        } else {
            tile
        }
    }

    /// The cover is on the launch stage, so the card is empty meanwhile.
    private var lifted: Bool {
        model.launchTransition?.liftedKey == LaunchSourceFrames.cardKey(game.id)
    }

    private var cover: some View {
        GameCover(game: game, adaptive: model.settings.coverLayout == .adaptive)
            .grayscale(comingSoon ? 0.9 : 0)
            .opacity(comingSoon ? 0.55 : 1)
            .opacity(lifted ? 0 : 1)
            .background(Color(uiColor: .tertiarySystemFill).opacity(lifted ? 1 : 0))
            .animation(.easeOut(duration: 0.12), value: lifted)
            // Where a launch lifts this cover from, and an exit lands it.
            .background(LaunchSourceReader(key: LaunchSourceFrames.cardKey(game.id)))
    }

    /// The status leads the line when the player set one, as in the
    /// redesign: "Finished · Sep 2". Otherwise engine, size and recency.
    @ViewBuilder
    private var metaLine: some View {
        if let status = game.listEntry.status, !comingSoon {
            HStack(spacing: 4) {
                Image(systemName: status.symbol)
                    .imageScale(.small)
                    .foregroundStyle(status.color)
                Text(status.displayName)
                    .fontWeight(.semibold)
                    .foregroundStyle(status == .wish ? Color.secondary : status.color)
                if status != .wish {
                    Text(verbatim: "· \(model.recency(game))")
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
        } else {
            Text(meta)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var tile: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(coverAspect ?? 16 / 9, contentMode: .fit)
                .overlay { cover }
                .clipped()
            VStack(alignment: .leading, spacing: 2) {
                Text(model.displayTitle(game))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(comingSoon ? Color.secondary : Color.primary)
                    .lineLimit(1)
                metaLine
                    .font(.caption)
                if showsReason {
                    Text(model.availabilityText(game))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var row: some View {
        HStack(spacing: 14) {
            cover
                .frame(width: 96, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(model.displayTitle(game))
                    .font(.headline)
                    .foregroundStyle(comingSoon ? Color.secondary : Color.primary)
                    .lineLimit(1)
                metaLine
                    .font(.subheadline)
                if showsReason {
                    Text(model.availabilityText(game))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if game.availability.canLaunch {
                Image(systemName: "play.circle.fill")
                    .font(.title2)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tint)
            }
        }
        .padding(10)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

struct MissingGamesView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var relinkGame: GameRecord?
    @State private var relinkPickerShown = false
    @State private var deleteGame: GameRecord?

    var body: some View {
        NavigationStack {
            Group {
                if model.missingGames.isEmpty {
                    if #available(iOS 17.0, *) {
                        ContentUnavailableView(
                            "No Missing Games",
                            systemImage: "checkmark.circle",
                            description: Text("Game folders that were moved away appear here.")
                        )
                    }
                } else {
                    List(model.missingGames) { game in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 12) {
                                GameCover(game: game)
                                    .frame(width: 72, height: 52)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(model.displayTitle(game)).font(.headline)
                                    Text(verbatim: "Documents/\(game.folderName)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                    Text("Total play time: \(game.playTime.playTimeClock)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text("Last played: \(model.recency(game))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if model.repository.hasKeptSaves(game) {
                                        Label("Removed with saves kept. Import the folder again to restore them.", systemImage: "externaldrive.badge.checkmark")
                                            .font(.caption)
                                            .foregroundStyle(.tint)
                                    }
                                }
                            }
                            HStack {
                                Button {
                                    relinkGame = game
                                    relinkPickerShown = true
                                } label: {
                                    Label("Relink", systemImage: "folder.badge.plus")
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    deleteGame = game
                                } label: {
                                    Label("Delete Record", systemImage: "trash")
                                }
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("Missing Games")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .fileImporter(
            isPresented: $relinkPickerShown,
            allowedContentTypes: [.folder]
        ) { result in
            let game = relinkGame
            relinkGame = nil
            switch result {
            case .success(let url):
                if let game {
                    Task { await model.relink(game, to: url) }
                }
            case .failure(let error):
                model.alert = error.localizedDescription
            }
        }
        .confirmationDialog(
            "Permanently delete this game record?",
            isPresented: Binding(
                get: { deleteGame != nil },
                set: { if !$0 { deleteGame = nil } }
            ),
            titleVisibility: .visible,
            presenting: deleteGame
        ) { game in
            Button("Delete Record and History", role: .destructive) {
                deleteGame = nil
                Task { await model.forget(game) }
            }
            Button("Cancel", role: .cancel) { deleteGame = nil }
        } message: { game in
            if model.repository.hasKeptSaves(game) {
                Text("This removes its play history, custom cover and the saves kept when the game was removed.")
            } else {
                Text("This doesn’t delete the game folder you keep elsewhere, but removes its play history and custom cover.")
            }
        }
    }

}
