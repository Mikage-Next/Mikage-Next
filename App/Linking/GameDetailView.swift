import SwiftUI
import PhotosUI
import ImageIO
import VNCore

/// A game's page: banner and cover, each service's community rating, play,
/// the player's status and rating, local progress with each service's sync state, and the details fetched
/// from Bangumi and VNDB.
struct GameDetailView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let game: GameRecord
    /// Opens the Saves & Patches page on this tab right away, from the
    /// library's menu.
    var opening: SavesPatchesTab?

    @State private var photo: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var matching = false
    @State private var ratingMode: RatingSheet.Mode?
    @State private var synopsisExpanded = false
    @State private var confirmUnlink = false
    @State private var refreshing = false
    @State private var choosingArt = false
    @ObservedObject private var revealed = RevealedImages.library
    @State private var showingSaves = false
    @State private var savesTab: SavesPatchesTab = .saves
    @State private var savesSummary: SavesSummary?
    @State private var openedSaves = false
    @State private var patchChoices: [PatchChoice] = []
    @State private var showingScreenshots = false
    @State private var screenshots: [Screenshot] = []
    /// Width over height of the cover on disk; VNDB has both portrait and
    /// landscape package art.
    @State private var posterAspect: CGFloat?

    private var current: GameRecord { model.record(game.id) ?? game }
    private var metadata: LinkedMetadata? { current.link?.metadata }

    var body: some View {
        // A stack only for the saves page; the game page draws its own header.
        NavigationStack {
            page
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(isPresented: $showingSaves) {
                    SavesPatchesView(gameID: current.id, tab: savesTab) { slot in
                        play(fromSaveSlot: slot)
                    }
                    .environmentObject(model)
                }
                .navigationDestination(isPresented: $showingScreenshots) {
                    ScreenshotLibraryView(gameID: current.id)
                        .environmentObject(model)
                }
        }
        .onAppear {
            if let opening, !openedSaves {
                openedSaves = true
                savesTab = opening
                showingSaves = true
            }
        }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                banner
                titles
                communityRatings
                primaryActions
                VStack(alignment: .leading, spacing: 24) {
                    progress
                    if current.availability.canLaunch {
                        savesAndPatches
                    }
                    if !screenshots.isEmpty {
                        screenshotStrip
                    }
                    if let metadata {
                        about(metadata)
                    } else {
                        linkPrompt
                    }
                    information
                    if current.link != nil {
                        links
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 24)
                .padding(.bottom, 32)
            }
        }
        .background(AppBackground())
        .ignoresSafeArea(edges: .top)
        .sheet(isPresented: $matching) {
            MatchView(game: current).environmentObject(model)
        }
        .sheet(item: $ratingMode) { mode in
            RatingSheet(game: current, mode: mode).environmentObject(model)
        }
        .task { await model.refreshLinked(game.id) }
        .task(id: showingScreenshots) {
            guard !showingScreenshots else { return }
            screenshots = await model.screenshots(for: game.id)
        }
        .sheet(isPresented: $choosingArt) {
            ArtworkChoiceView(game: current).environmentObject(model)
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photo, matching: .images)
        .onChange(of: photo) { item in
            guard let item else { return }
            Task {
                do {
                    guard let data = try await item.loadTransferable(type: Data.self),
                          let image = UIImage(data: data) else { return }
                    await model.updateCover(current, image: image)
                } catch {
                    model.alert = error.localizedDescription
                }
            }
        }
        .confirmationDialog(
            "Unlink from Bangumi and VNDB?",
            isPresented: $confirmUnlink,
            titleVisibility: .visible
        ) {
            Button("Unlink", role: .destructive) { model.unlink(current) }
        } message: {
            Text("The fetched cover and details are removed. Your status and rating stay on this device and in your lists.")
        }
    }

    // MARK: Banner and titles

    /// One of the page's covers, blurred until it is tapped when it should be.
    private func picture(_ art: ArtworkFile?) -> some View {
        let concealed = art.map {
            model.blurs($0, of: current) && !revealed.shows(RevealedImages.key($0, of: current))
        } ?? false
        return ArtworkImage(url: art?.url, blurred: concealed)
    }

    private var banner: some View {
        picture(model.coverArt(current))
            .frame(height: 260)
            .frame(maxWidth: .infinity)
            .clipped()
            .opacity(isLifted(LaunchSourceFrames.pageBannerKey) ? 0 : 1)
            // After the cover on the launch stage has faded in over it.
            .animation(.easeOut(duration: 0.12).delay(0.14), value: isLifted(LaunchSourceFrames.pageBannerKey))
            .background(LaunchSourceProbe(key: LaunchSourceFrames.pageBannerKey))
            .overlay { GameBlurToggle(game: current, art: model.coverArt(current)) }
            .overlay(alignment: .top) {
                HStack {
                    RoundButton(symbol: "xmark", label: "Close") { dismiss() }
                    Spacer()
                    moreMenu
                }
                .padding(.horizontal, 16)
                // The page is a sheet, so it already starts below the status bar.
                .padding(.top, 16)
                .environment(\.colorScheme, .dark)
            }
    }

    private var moreMenu: some View {
        Menu {
            Button { showPhotoPicker = true } label: {
                Label("Change Cover", systemImage: "photo")
            }
            BlurCoverMenuItem(model: model, game: current)
            if current.link != nil {
                Button { choosingArt = true } label: {
                    Label("Choose Cover from Bangumi & VNDB", systemImage: "photo.on.rectangle")
                }
            }
            Button { matching = true } label: {
                Label(
                    current.link == nil ? LocalizedStringKey("Find on Bangumi & VNDB") : LocalizedStringKey("Match Again"),
                    systemImage: "link"
                )
            }
            if current.link != nil {
                Button {
                    refreshing = true
                    Task {
                        await model.refreshMetadata(current)
                        refreshing = false
                    }
                } label: {
                    Label("Refresh Details", systemImage: "arrow.clockwise")
                }
                .disabled(refreshing)
                Button(role: .destructive) { confirmUnlink = true } label: {
                    Label("Unlink", systemImage: "link.badge.plus")
                }
            }
        } label: {
            Group {
                if refreshing {
                    ProgressView()
                } else {
                    Image(systemName: "ellipsis")
                        .font(.title3.weight(.medium))
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .nativeGlassCapsule()
        }
        .accessibilityLabel("More Actions")
    }

    /// Portrait covers stand 100 points wide; landscape ones keep their
    /// shape at a similar area, up to 190 points wide.
    private var posterSize: CGSize {
        guard let aspect = posterAspect, aspect > 1.05 else {
            return CGSize(width: 100, height: 142)
        }
        let width = min(190, 118 * aspect.squareRoot())
        return CGSize(width: width, height: (width / aspect).rounded())
    }

    /// Reads only the image header, not the pixels.
    private static func aspectRatio(of url: URL?) -> CGFloat? {
        guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat, height > 0 else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        // Orientations 5 to 8 are rotated a quarter turn.
        return orientation >= 5 ? height / width : width / height
    }

    private var titles: some View {
        HStack(alignment: .top, spacing: 16) {
            picture(model.posterArt(current))
                .frame(width: posterSize.width, height: posterSize.height)
                .animation(.easeOut(duration: 0.2), value: posterSize)
                .task(id: model.posterURL(current)?.path) {
                    posterAspect = Self.aspectRatio(of: model.posterURL(current))
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color(uiColor: .systemBackground), lineWidth: 2)
                )
                .overlay {
                    GameBlurToggle(game: current, art: model.posterArt(current), eye: 26, usesWholeImage: true)
                }
                .shadow(color: .black.opacity(0.28), radius: 13, y: 10)
                .opacity(isLifted(LaunchSourceFrames.pagePosterKey) ? 0 : 1)
                .animation(.easeOut(duration: 0.12), value: isLifted(LaunchSourceFrames.pagePosterKey))
                .background(LaunchSourceProbe(key: LaunchSourceFrames.pagePosterKey))
                // Overlaps the banner, like a poster pinned to it.
                .padding(.top, -62)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.displayTitle(current))
                    .font(.title2.bold())
                    .lineLimit(3)
                    .accessibilityAddTraits(.isHeader)
                if let original = metadata?.originalTitle, original != model.displayTitle(current) {
                    Text(original)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                let byline = [metadata?.developer, metadata?.releaseYear].compactMap { $0 }.joined(separator: " · ")
                if !byline.isEmpty {
                    Text(byline)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 14)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
    }

    // MARK: Community ratings

    /// The rating board: Bangumi and VNDB, then ErogameScape, NextMoe and
    /// DLsite from NextMoe. Hidden until a site has ratings.
    @ViewBuilder
    private var communityRatings: some View {
        let sites = ratingSites
        if !sites.isEmpty {
            RatingBoard(sites: sites)
                .padding(.horizontal, 16)
                .padding(.top, 18)
        }
    }

    private var ratingSites: [RatingBoard.Site] {
        guard let link = current.link else { return [] }
        let metadata = link.metadata
        var sites: [RatingBoard.Site] = []
        if link.bangumiID != nil, let rating = metadata.bangumiRating {
            sites.append(.init(id: "bangumi", name: "Bangumi", rating: rating, url: link.bangumiURL))
        }
        if link.vndbID != nil, let rating = metadata.vndbRating {
            sites.append(.init(id: "vndb", name: "VNDB", rating: rating, url: link.vndbURL))
        }
        guard model.settings.useNextMoe else { return sites }
        if let rating = metadata.egsRating {
            sites.append(.init(
                id: "erogamescape", name: String(localized: "EGS"), rating: rating, url: metadata.egsURL,
                native: "\(Int((rating.score * 10).rounded()))/100"
            ))
        }
        if let rating = metadata.nextmoeRating {
            sites.append(.init(id: "nextmoe", name: "NextMoe", rating: rating, url: metadata.nextmoeURL))
        }
        if let rating = metadata.dlsiteRating {
            sites.append(.init(
                id: "dlsite", name: "DLsite", rating: rating, url: metadata.dlsiteURL,
                native: (rating.score / 2).formatted(.number.precision(.fractionLength(1))) + "/5",
                store: true
            ))
        }
        return sites
    }

    // MARK: Play, status and rating

    private var primaryActions: some View {
        VStack(spacing: 10) {
            if current.availability.canLaunch {
                Button {
                    play()
                } label: {
                    Label(
                        current.lastPlayedAt == nil ? LocalizedStringKey("Play") : LocalizedStringKey("Resume"),
                        systemImage: "play.fill"
                    )
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .nativeGlassButtonStyle(prominent: true)
                .controlSize(.large)
            }
            HStack(spacing: 10) {
                Menu {
                    StatusMenuItems(current: current.listEntry.status) { choose($0) }
                } label: {
                    pill(
                        title: "Status",
                        value: current.listEntry.status?.displayName ?? String(localized: "Not Set")
                    ) {
                        Circle()
                            .fill(current.listEntry.status?.color ?? Color(uiColor: .tertiaryLabel))
                            .frame(width: 10, height: 10)
                    } trailing: {
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                Button { ratingMode = .rate } label: {
                    pill(title: "My Rating", value: ratingText) {
                        Image(systemName: "star.fill")
                            .foregroundStyle(.orange)
                    } trailing: {
                        EmptyView()
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
    }

    private func play(fromSaveSlot slot: Int? = nil) {
        // The cover lifts off this page, which closes once it is hidden.
        model.launch(current, fromSaveSlot: slot, from: launchKey) { dismiss() }
    }

    /// Which of the page's covers a launch lifts: the poster when it is the
    /// picture the library shows too, else the banner, which always is.
    private var launchKey: String {
        let cover = model.coverURL(current)
        return cover != nil && cover == model.posterURL(current)
            ? LaunchSourceFrames.pagePosterKey
            : LaunchSourceFrames.pageBannerKey
    }

    private func isLifted(_ key: String) -> Bool {
        model.launchTransition?.liftedKey == key
    }

    private var ratingText: String {
        guard let rating = current.listEntry.rating else { return String(localized: "Not Rated") }
        return "\(rating) · \(RatingLabel.text(for: rating))"
    }

    private func pill<Leading: View, Trailing: View>(
        title: LocalizedStringKey,
        value: String,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 8) {
            leading()
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            trailing()
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 50)
        .contentShape(Capsule())
        .nativeGlassCapsule()
    }

    private func choose(_ status: PlayStatus?) {
        if status == .finished {
            ratingMode = .finish
        } else {
            model.setStatus(status, for: current)
        }
    }

    // MARK: Progress

    private var progress: some View {
        DetailGroup("Progress") {
            DetailRow("Played on This Device", value: current.playTime.playTimeSummary, divider: false)
            if model.settings.useNextMoe, let length = metadata?.typicalLength {
                typicalLength(length)
            }
            if let started = current.listEntry.startedAt {
                DetailRow("Started", value: started.formatted(date: .abbreviated, time: .omitted))
            }
            if let finished = current.listEntry.finishedAt {
                DetailRow("Finished On", value: finished.formatted(date: .abbreviated, time: .omitted))
            }
            ForEach(current.link?.services ?? []) { service in
                DetailRow(label: LocalizedStringKey(service.displayName)) {
                    syncState(service)
                }
            }
        }
    }

    /// How long the game usually takes, from the site with the most votes,
    /// and how far this device's playtime has come towards it.
    private func typicalLength(_ length: PlayLength) -> some View {
        let fraction = min(current.playTime / (Double(length.minutes) * 60), 1)
        return VStack(spacing: 0) {
            Divider().padding(.leading, 16)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Typical Length")
                    Text(lengthSource(length))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(length.summary)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, current.playTime > 0 ? 8 : 10)
            .frame(minHeight: 50)
            if current.playTime > 0 {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color(uiColor: .systemGray5))
                        Capsule().fill(Color.accentColor)
                            .frame(width: max(geometry.size.width * fraction, 6))
                    }
                }
                .frame(height: 6)
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
                .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// "VNDB · 186 votes · EGS about 30 hr": the source shown, then a
    /// second site's figure when there is one.
    private func lengthSource(_ length: PlayLength) -> String {
        var parts = [length.votes > 0
            ? String(localized: "\(length.sourceName) · \(length.votes) votes")
            : length.sourceName]
        if let other = metadata?.lengths.first(where: { $0.source != length.source && ["vndb", "erogamescape", "howlongtobeat"].contains($0.source) }) {
            parts.append("\(other.sourceName) \(other.summary)")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Screenshots

    /// The newest screenshots in a row; any of them opens the game's
    /// screenshots.
    private var screenshotStrip: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button {
                showingScreenshots = true
            } label: {
                HStack {
                    Text("Screenshots")
                    Spacer()
                    Text(verbatim: "\(screenshots.count)")
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("game-detail-screenshots")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(screenshots.prefix(12)) { screenshot in
                        Button {
                            showingScreenshots = true
                        } label: {
                            ScreenshotThumbnail(url: screenshot.url)
                                .frame(width: 168, height: 94.5)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(screenshot.date.formatted(date: .abbreviated, time: .shortened)))
                    }
                }
            }
        }
    }

    // MARK: Saves and patches

    /// Saves (count and latest) and the patch the game plays with; each row
    /// opens its tab of the Saves & Patches page.
    private var savesAndPatches: some View {
        DetailGroup("Saves & Patches") {
            Button {
                savesTab = .saves
                showingSaves = true
            } label: {
                savesLinkRow(
                    title: "Saves",
                    detail: savesSummary?.latestName.map { name in
                        String(localized: "Latest: \(name), \(SavesPatchesView.relativeDate(savesSummary?.latestDate ?? Date()))")
                    },
                    value: savesSummary.map { "\($0.count)" }
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("game-detail-saves")
            Divider().padding(.leading, 16)
            Button {
                savesTab = .patches
                showingSaves = true
            } label: {
                savesLinkRow(title: "Patch", detail: patchSummary.detail, value: patchSummary.value)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("game-detail-patches")
        }
        .task(id: showingSaves) {
            guard !showingSaves else { return }
            savesSummary = await model.savesSummary(current)
            patchChoices = model.patchChoices(current)
        }
    }

    private func savesLinkRow(title: LocalizedStringKey, detail: String?, value: String?) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let detail {
                    Text(verbatim: detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            if let value {
                Text(verbatim: value)
                    .foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 58)
        .contentShape(Rectangle())
    }

    /// "Automatic: SiglusEngineCHS.exe" with its language, or the patches
    /// Mikage added for engines that find a patch themselves.
    private var patchSummary: (detail: String?, value: String?) {
        let startups = patchChoices.filter { $0.startup != nil }
        if startups.count > 1 {
            let name = startupName(current.launchTarget)
            let detail = current.chosenStartup == nil ? String(localized: "Automatic: \(name)") : name
            let language = current.launchTarget.flatMap { target in
                patchChoices.first { $0.startup == target }?.installed?.language ?? Patches.language(of: target)
            }
            return (detail, language.map(SavesPatchesView.languageName))
        }
        let added = patchChoices.compactMap(\.installed)
        if let last = added.last {
            return (added.count == 1 ? last.name : String(localized: "\(added.count) patches added"),
                    last.language.map(SavesPatchesView.languageName))
        }
        return (String(localized: "Original Game"), nil)
    }

    @ViewBuilder
    private func syncState(_ service: MetadataService) -> some View {
        if model.accounts[service] == nil {
            Text("Not Connected")
        } else if model.pendingServices(current).contains(service) {
            HStack(spacing: 6) {
                if service == .bangumi, model.bangumiSignInExpired {
                    Text("Sign In Again to Sync")
                } else if service == .bangumi, current.listEntry.status == nil {
                    Text("Removal Pending")
                } else {
                    Text("Waiting to Sync")
                }
                Image(systemName: "clock")
                    .foregroundStyle(.orange)
            }
        } else {
            HStack(spacing: 6) {
                if let status = current.listEntry.status {
                    Text("\(status.displayName) · Synced")
                } else {
                    Text("Synced")
                }
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.green)
            }
        }
    }

    // MARK: About

    private func about(_ metadata: LinkedMetadata) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !metadata.tags.isEmpty {
                FlowLayout(spacing: 8) {
                    ForEach(metadata.tags, id: \.self) { tag in
                        Text(tag)
                            .font(.subheadline)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 30)
                            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                    }
                }
            }
            if let synopsis = metadata.synopsis {
                VStack(alignment: .leading, spacing: 4) {
                    Text(synopsis)
                        .font(.subheadline)
                        .lineSpacing(3)
                        .lineLimit(synopsisExpanded ? nil : 4)
                        .textSelection(.enabled)
                    if synopsis.count > 120 {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { synopsisExpanded.toggle() }
                        } label: {
                            Text(synopsisExpanded ? LocalizedStringKey("Show Less") : LocalizedStringKey("Show More"))
                        }
                        .font(.subheadline.weight(.semibold))
                    }
                }
            }
        }
    }

    private var linkPrompt: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Link this game to Bangumi or VNDB to show its cover, synopsis and tags, and to sync your status and rating to your lists.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button { matching = true } label: {
                Label("Find on Bangumi & VNDB", systemImage: "link")
                    .frame(maxWidth: .infinity, minHeight: 30)
            }
            .nativeGlassButtonStyle()
        }
        .padding(16)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
    }

    // MARK: Information

    private var information: some View {
        DetailGroup("Information") {
            if let developer = metadata?.developer {
                DetailRow("Developer", value: developer, divider: false)
            }
            if let released = metadata?.released {
                DetailRow("Released", value: released, divider: metadata?.developer != nil)
            }
            DetailRow("Engine", value: current.engine.displayName, divider: metadata?.developer != nil || metadata?.released != nil)
            DetailRow("Folder", value: "Documents/\(current.folderName)")
            DetailRow("Size", value: AppModel.librarySize(current.byteCount))
            DetailRow("Launches", value: String(localized: "\(current.launchCount) times"))
            if !current.availability.canLaunch {
                DetailRow("Availability", value: model.availabilityText(current))
            }
        }
    }

    /// "." is the folder itself: startup.tjs for KiriKiri, the original
    /// files (Scene.pck and Gameexe.dat) for Siglus.
    private func startupName(_ relativePath: String?) -> String {
        AppModel.startupName(relativePath, engine: current.engine)
    }

    private var links: some View {
        VStack(alignment: .leading, spacing: 8) {
            DetailGroup {
                if let url = current.link?.bangumiURL {
                    linkRow("Open in Bangumi", url: url, divider: false)
                }
                if let url = current.link?.vndbURL {
                    linkRow("Open in VNDB", url: url, divider: current.link?.bangumiURL != nil)
                }
                if showsNextMoe, let url = metadata?.egsURL {
                    linkRow("Open in ErogameScape", url: url, divider: true)
                }
                if showsNextMoe, let url = metadata?.officialSiteURL {
                    linkRow("Official Website", url: url, divider: true)
                }
            }
            Text(credit)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
        }
    }

    /// Whether anything from NextMoe is on the page.
    private var showsNextMoe: Bool {
        guard model.settings.useNextMoe, let metadata else { return false }
        return metadata.egsRating != nil || metadata.dlsiteRating != nil || metadata.nextmoeRating != nil
            || !metadata.lengths.isEmpty || metadata.egsID != nil || metadata.officialSite != nil
    }

    private func linkRow(_ title: LocalizedStringKey, url: URL, divider: Bool) -> some View {
        VStack(spacing: 0) {
            if divider { Divider().padding(.leading, 16) }
            Link(destination: url) {
                HStack {
                    Text(title)
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 50)
            }
        }
    }

    private var credit: String {
        guard showsNextMoe else { return serviceCredit }
        // 鲲 Galgame 论坛 asks to be credited by this name.
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        let separator = language.hasPrefix("zh") || language.hasPrefix("ja") ? "" : " "
        return serviceCredit + separator
            + String(localized: "Other ratings, ranks, lengths and links via 鲲 Galgame 论坛 (NextMoe).")
    }

    private var serviceCredit: String {
        let link = current.link
        switch (link?.bangumiID != nil, link?.vndbID != nil) {
        case (true, true):
            return metadata?.synopsisSource == .vndb
                ? String(localized: "Details from Bangumi and VNDB. Screenshots from VNDB.")
                : String(localized: "Synopsis and tags from Bangumi. Developer details and screenshots from VNDB.")
        case (false, true):
            return String(localized: "Details and screenshots from VNDB.")
        default:
            return String(localized: "Details from Bangumi.")
        }
    }
}
