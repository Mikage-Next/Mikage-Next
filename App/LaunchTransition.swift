import SwiftUI
import VNCore

/// Where each launchable cover sits on screen, so a launch can lift the
/// cover off the card the player tapped and an exit can land it there. Updated as cards lay out and
/// scroll; plain storage, never observed, so it costs no redraws.
final class LaunchSourceFrames {
    static let shared = LaunchSourceFrames()
    private var frames: [String: CGRect] = [:]
    /// Covers in a sheet, asked for their frame when it is needed: SwiftUI
    /// doesn't report every move of a sheet.
    private let views = NSMapTable<NSString, UIView>.strongToWeakObjects()

    private init() {}

    static func cardKey(_ id: UUID) -> String { "card-\(id.uuidString)" }
    static let heroKey = "hero"
    /// The two covers on a game's page.
    static let pageBannerKey = "page-banner"
    static let pagePosterKey = "page-poster"

    func set(_ frame: CGRect, for key: String) { frames[key] = frame }
    func remove(_ key: String) { frames[key] = nil }
    func set(_ view: UIView, for key: String) { views.setObject(view, forKey: key as NSString) }

    /// The frame in window coordinates, if it is at least partly on screen.
    @MainActor
    func frame(for key: String) -> CGRect? {
        var known = frames[key]
        if let view = views.object(forKey: key as NSString), view.window != nil {
            known = view.convert(view.bounds, to: nil)
        }
        guard let frame = known, frame.width > 1, frame.height > 1 else { return nil }
        let screen = UIScreen.main.bounds
        return frame.intersects(screen) ? frame : nil
    }

    /// How much of `frame`, 0 to 1, shows between the status bar and the tab
    /// bar.
    @MainActor
    static func visiblePart(of frame: CGRect) -> CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap { $0.windows }.first { $0.windowLevel == .normal && !$0.isHidden }
        let insets = window?.safeAreaInsets ?? .zero
        // The tab bar is 49 pt on iPhone; on iPad it may be at the top.
        let screen = (window?.bounds ?? UIScreen.main.bounds)
            .inset(by: UIEdgeInsets(top: insets.top, left: 0, bottom: insets.bottom + 49, right: 0))
        return visiblePart(of: frame, in: screen)
    }

    static func visiblePart(of frame: CGRect, in area: CGRect) -> CGFloat {
        guard frame.width > 0, frame.height > 0 else { return 0 }
        let seen = frame.intersection(area)
        guard !seen.isNull else { return 0 }
        return (seen.width * seen.height) / (frame.width * frame.height)
    }
}

/// Records the frame of the view it is the background of.
struct LaunchSourceReader: View {
    let key: String

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { LaunchSourceFrames.shared.set(proxy.frame(in: .global), for: key) }
                .onChange(of: proxy.frame(in: .global)) { LaunchSourceFrames.shared.set($0, for: key) }
                .onDisappear { LaunchSourceFrames.shared.remove(key) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Records the view it is the background of, for a cover in a sheet.
struct LaunchSourceProbe: UIViewRepresentable {
    let key: String

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        LaunchSourceFrames.shared.set(view, for: key)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

/// A launch or an exit the library takes part in. `LaunchStageWindow` draws
/// it; the library only leaves the card the cover came from empty meanwhile.
struct LaunchTransition: Identifiable, Equatable {
    enum Direction: Equatable {
        /// The cover lifts off its card, then the player is presented.
        case entering
        /// The player is gone and the cover lands back on its card.
        case leaving
    }

    let id = UUID()
    let game: GameRecord
    let direction: Direction
    /// The `LaunchSourceFrames` key of the card whose cover is on the stage.
    var liftedKey: String?
    /// Closes the game page the launch came from, once the cover hides it.
    var closePage: (() -> Void)?

    static func == (lhs: LaunchTransition, rhs: LaunchTransition) -> Bool {
        lhs.id == rhs.id && lhs.liftedKey == rhs.liftedKey
    }
}

/// A game's cover drawn the way its library card draws it: center-cropped,
/// or fitted as the Adaptive layout does.
struct LaunchArtwork: View {
    @EnvironmentObject private var model: AppModel
    let game: GameRecord

    var body: some View {
        GameCover(game: game, adaptive: model.settings.coverLayout == .adaptive)
    }
}

/// What the player shows while a game starts and after it ends when no cover
/// is on the launch stage (Reduce Motion): the cover
/// filling the portrait screen at first, then, once the scene turns to
/// landscape, the cover beside the title and a loading bar. The engine's
/// window fades in over it when the game's first frames are ready.
struct LaunchStage: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.displayScale) private var displayScale
    let game: GameRecord
    let ending: Bool
    @State private var artwork: HeroArtwork?
    @State private var infoShown = false

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let isLandscape = size.width > size.height
            // Both layouts are always laid out at the current size and only
            // crossfade, so while the scene rotates neither keeps the old
            // orientation's frame (a portrait cover stuck at portrait width
            // beside black).
            ZStack {
                Color.black
                portrait
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .opacity(isLandscape ? 0 : 1)
                landscape(size)
                    .opacity(isLandscape ? 1 : 0)
            }
            .animation(.easeInOut(duration: 0.4), value: isLandscape)
            .onAppear { revealInfo(isLandscape) }
            .onChange(of: isLandscape) { revealInfo($0) }
        }
        .ignoresSafeArea()
        .task(id: model.coverURL(game)?.path) { await load() }
    }

    private var portrait: some View {
        ZStack {
            LaunchArtwork(game: game)
            LinearGradient(
                colors: [.black.opacity(0.1), .black.opacity(0.55)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .accessibilityHidden(true)
    }

    private func landscape(_ size: CGSize) -> some View {
        let coverHeight = size.height * 0.74
        return ZStack(alignment: .leading) {
            if model.settings.background == .cover {
                Group {
                    if let artwork {
                        Image(uiImage: artwork.blurred)
                            .resizable()
                            .scaledToFill()
                    } else {
                        // Until the hero artwork is ready, the card's cover
                        // blurred, so the stage is never black beside it.
                        LaunchArtwork(game: game)
                            .blur(radius: 30)
                    }
                }
                .frame(width: size.width, height: size.height)
                .clipped()
                .overlay(Color.black.opacity(0.35))
                .accessibilityHidden(true)
            }
            HStack(spacing: size.width * 0.05) {
                cover
                    .frame(maxWidth: size.width * 0.42, maxHeight: coverHeight)
                info
                    .frame(maxWidth: size.width * 0.36, alignment: .leading)
                    .opacity(infoShown ? 1 : 0)
                    .offset(y: infoShown ? 0 : 10)
            }
            .padding(.leading, size.width * 0.1)
            .frame(width: size.width, height: size.height, alignment: .leading)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    /// The title and loading bar rise in once the stage is landscape.
    private func revealInfo(_ isLandscape: Bool) {
        guard isLandscape, !infoShown else { return }
        withAnimation(.easeOut(duration: 0.4).delay(0.3)) { infoShown = true }
    }

    @ViewBuilder
    private var cover: some View {
        if let artwork {
            Image(uiImage: model.isCoverConcealed(game) ? artwork.blurred : artwork.cover)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .shadow(color: .black.opacity(0.5), radius: 20, y: 8)
                .accessibilityHidden(true)
        } else {
            LaunchArtwork(game: game)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(game.engine.displayName)
                .font(.caption2.weight(.bold))
                .tracking(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(model.displayTitle(game))
                .font(.title.bold())
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            if game.playTime >= 60 {
                Text("\(model.recency(game)) · Played \(game.playTime.playTimeSummary)")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
            }
            LoadingBar()
                .frame(height: 3)
                .padding(.top, 10)
            Text(ending ? LocalizedStringKey("Ending game…") : LocalizedStringKey("Loading…"))
                .font(.caption)
                .foregroundStyle(.white.opacity(0.75))
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        guard let url = model.coverURL(game) else { return }
        // The same size as the Continue Playing hero, so the last played
        // game usually comes straight from the cache.
        let size = CGSize(width: 600, height: 600)
        if let hit = CoverCache.shared.cachedHeroArtwork(url, size: size, scale: displayScale) {
            artwork = hit
            return
        }
        let processed = await CoverCache.shared.heroArtwork(for: url, size: size, scale: displayScale)
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.25)) { artwork = processed }
    }
}

/// An indeterminate progress bar: engines don't report how far they've
/// loaded, so a short segment sweeps across instead.
private struct LoadingBar: View {
    @State private var phase: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            Capsule()
                .fill(.white.opacity(0.22))
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(.white)
                        .frame(width: width * 0.3)
                        .offset(x: -width * 0.3 + phase * width * 1.3)
                }
                .clipShape(Capsule())
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: false)) { phase = 1 }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Model

extension AppModel {
    /// Presents the player. With a card to lift the cover from (and Reduce
    /// Motion off), the cover first floats up over the library and the player
    /// then appears under it without a slide; otherwise it slides up. A cover
    /// that is out of sight fades in instead of lifting off.
    func presentPlayer(_ game: GameRecord, from sourceKey: String?, closing closePage: (() -> Void)? = nil) {
        guard !UIAccessibility.isReduceMotionEnabled else {
            guard let closePage else {
                player = game
                return
            }
            closePage()
            Task { @MainActor in
                // The player can't be presented while the page still is.
                await LaunchStageWindow.waitForSheet()
                player = game
            }
            return
        }
        LaunchStageWindow.shared.beginLaunch(from: sourceKey)
        guard let sourceKey else {
            player = game
            // The exit still closes the game into its cover.
            Task { @MainActor in await prepareStage(for: game, slot: nil) }
            return
        }
        let transition = LaunchTransition(game: game, direction: .entering, closePage: closePage)
        launchTransition = transition
        Task { @MainActor in
            await prepareStage(for: game, slot: LaunchSourceFrames.shared.frame(for: sourceKey)?.size)
            guard launchTransition?.id == transition.id else { return }
            // Read after the wait: the library may have scrolled.
            let spot = launchSpot(sourceKey, game: game)
            guard LaunchStageWindow.shared.lift(from: spot, covered: { [weak self] in
                self?.coverDidLift(transition)
            }) else {
                coverDidLift(transition)
                return
            }
            if spot != nil { launchTransition?.liftedKey = sourceKey }
        }
    }

    /// The stage now hides the library: present the player underneath it,
    /// after the game page the launch came from is gone.
    func coverDidLift(_ transition: LaunchTransition) {
        guard launchTransition?.id == transition.id else { return }
        guard let closePage = launchTransition?.closePage else {
            showPlayer(transition)
            return
        }
        launchTransition?.closePage = nil
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { closePage() }
        Task { @MainActor in
            await LaunchStageWindow.waitForSheet()
            guard launchTransition?.id == transition.id else { return }
            showPlayer(transition)
        }
    }

    private func showPlayer(_ transition: LaunchTransition) {
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { player = transition.game }
        endTransition(transition, after: 0.4)
    }

    /// Takes the player down. The game has become its cover on the stage by
    /// now (or never started, and the cover is still up): land it on the
    /// game's card wherever that is now, since playing can re-sort the
    /// library and a rotation lays it out again.
    func closePlayer(_ game: GameRecord) {
        guard player != nil else { return }
        guard !UIAccessibility.isReduceMotionEnabled else {
            LaunchStageWindow.shared.remove()
            player = nil
            return
        }
        let transition = LaunchTransition(game: game, direction: .leaving)
        launchTransition = transition
        guard LaunchStageWindow.shared.isUp else {
            player = nil
            endTransition(transition, after: 0.4)
            return
        }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { player = nil }
        LaunchStageWindow.shared.prepareLanding()
        Task { @MainActor in
            let landing = await landingSpot(for: game)
            guard launchTransition?.id == transition.id else { return }
            launchTransition?.liftedKey = landing?.key
            LaunchStageWindow.shared.land(on: landing?.spot) { [weak self] in
                guard self?.launchTransition?.id == transition.id else { return }
                self?.launchTransition = nil
            }
        }
    }

    private func endTransition(_ transition: LaunchTransition, after seconds: TimeInterval) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if launchTransition?.id == transition.id { launchTransition = nil }
        }
    }

    // MARK: Where the cover is

    /// Where the cover lifted off, else the game's card or the Continue
    /// Playing hero, once the library has
    /// settled after the player left. Nil when neither is on screen.
    private func landingSpot(for game: GameRecord) async -> (key: String, spot: LaunchSpot)? {
        var keys = [LaunchSourceFrames.cardKey(game.id), LaunchSourceFrames.heroKey]
        if LaunchStageWindow.shared.originKey == LaunchSourceFrames.heroKey { keys.reverse() }
        var last: [CGRect?] = []
        var steady = 0
        // About 0.13 s when nothing moves, 0.5 s at most.
        for step in 0..<30 {
            let frames = keys.map { LaunchSourceFrames.shared.frame(for: $0) }
            steady = frames == last ? steady + 1 : 0
            last = frames
            if step >= 7, steady >= 3 { break }
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
        for key in keys {
            // The hero shows the game played last, which may be another one
            // when this game never started.
            if key == LaunchSourceFrames.heroKey, latest?.id != game.id { continue }
            if let spot = launchSpot(key, game: game) { return (key, spot) }
        }
        return nil
    }

    /// How the cover sits at `key`, or nil when under half of it can be seen.
    private func launchSpot(_ key: String, game: GameRecord) -> LaunchSpot? {
        guard let frame = LaunchSourceFrames.shared.frame(for: key) else { return nil }
        let seen = LaunchSourceFrames.visiblePart(of: frame)
        guard seen >= 0.5 else { return nil }
        if key == LaunchSourceFrames.heroKey {
            return LaunchSpot(frame: frame, dissolves: true)
        }
        if key == LaunchSourceFrames.pagePosterKey {
            return LaunchSpot(frame: frame, topRadius: 12)
        }
        if key == LaunchSourceFrames.pageBannerKey {
            // Its top corners are the sheet's.
            var radius: CGFloat = 10
            if #available(iOS 26.0, *) { radius = 38 }
            return LaunchSpot(frame: frame, topRadius: radius, squareBottom: true, fadesIn: true)
        }
        var spot = LaunchSpot(
            frame: frame,
            topRadius: settings.listLayout ? 10 : 20,
            squareBottom: !settings.listLayout,
            dissolves: seen < 0.98
        )
        if settings.coverLayout == .adaptive, !isCoverConcealed(game), let url = coverURL(game),
           let artwork = CoverCache.shared.cachedCardArtwork(url, size: frame.size, scale: UIScreen.main.scale) {
            if artwork.backdrop != nil {
                // Shown whole over its blurred copy: only the cover moves.
                let whole = LaunchPose.fitted(aspect: artwork.aspect, in: frame.size)
                spot.frame = whole.offsetBy(dx: frame.minX, dy: frame.minY)
                spot.topRadius = 0
                spot.squareBottom = false
            } else if let focus = artwork.focus {
                spot.focus = focus
            }
        }
        return spot
    }

    // MARK: Artwork

    /// Gives the stage the game's cover: at once from what the library
    /// already decoded for a card of size `slot`, then a sharper copy and the
    /// blurred backdrop when they are ready.
    private func prepareStage(for game: GameRecord, slot: CGSize?) async {
        let stage = LaunchStageWindow.shared
        let title = displayTitle(game)
        let scale = UIScreen.main.scale
        // The Continue Playing hero's size, so the two share a cache entry.
        let size = CGSize(width: 600, height: 600)
        let blurs = settings.background == .cover
        guard let url = coverURL(game) else {
            if let cover = generatedCover(game, slot: slot, scale: scale) {
                stage.setArtwork(LaunchStageArtwork(title: title, cover: cover, backdrop: nil))
            }
            return
        }
        let covers = CoverCache.shared
        if isCoverConcealed(game) {
            // Blurred in the library, so blurred on the stage too.
            if let cover = await covers.blurred(url) {
                stage.setArtwork(LaunchStageArtwork(title: title, cover: cover, backdrop: blurs ? cover : nil))
            } else if let cover = generatedCover(game, slot: slot, scale: scale) {
                stage.setArtwork(LaunchStageArtwork(title: title, cover: cover, backdrop: nil))
            }
            return
        }
        if let hero = covers.cachedHeroArtwork(url, size: size, scale: scale) {
            stage.setArtwork(LaunchStageArtwork(title: title, cover: hero.cover, backdrop: blurs ? hero.blurred : nil))
            return
        }
        var small: UIImage?
        if let slot {
            small = covers.cached(url, size: slot, scale: scale)
                ?? covers.cachedCardArtwork(url, size: slot, scale: scale)?.cover
        }
        if small == nil { small = await covers.image(for: url, size: size, scale: scale) }
        guard let small else {
            if let cover = generatedCover(game, slot: slot, scale: scale) {
                stage.setArtwork(LaunchStageArtwork(title: title, cover: cover, backdrop: nil))
            }
            return
        }
        stage.setArtwork(LaunchStageArtwork(title: title, cover: small, backdrop: nil))
        Task { @MainActor in
            guard let hero = await covers.heroArtwork(for: url, size: size, scale: scale),
                  stage.artwork?.cover === small else { return }
            stage.setArtwork(LaunchStageArtwork(title: title, cover: hero.cover, backdrop: blurs ? hero.blurred : nil))
        }
    }

    /// The cover drawn from the folder name, in its card's proportions.
    private func generatedCover(_ game: GameRecord, slot: CGSize?, scale: CGFloat) -> UIImage? {
        var aspect: CGFloat = 16 / 9
        if let slot, slot.width > 0, slot.height > 0 { aspect = slot.width / slot.height }
        let renderer = ImageRenderer(content: GeneratedCover(game: game).frame(width: 400, height: 400 / aspect))
        renderer.scale = scale
        return renderer.uiImage
    }
}
