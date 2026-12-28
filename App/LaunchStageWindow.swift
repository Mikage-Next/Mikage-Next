// SPDX-License-Identifier: GPL-3.0-or-later

import UIKit

// MARK: - Geometry

/// Where the cover is at one moment of a launch or an exit, as plain numbers.
struct LaunchPose: Equatable {
    /// The clipped frame the cover (or the game) shows in, on the stage.
    var frame: CGRect
    /// The corner radius of `frame`.
    var radius: CGFloat
    /// How far the rounded clip reaches below `frame`. At `radius` the bottom
    /// edge is straight, as on a library card whose title is below its cover;
    /// at 0 all four corners are round.
    var bottomOverhang: CGFloat
    /// The whole cover, in `frame`'s coordinates.
    var cover: CGRect
    /// The cover's own corners, for when it is narrower than `frame`.
    var coverRadius: CGFloat

    /// Covers narrower than this get box-art proportions on the stage.
    private static let boxBelow: CGFloat = 1.2

    /// The cover whole, floating near the middle of the screen, either way up.
    static func resting(aspect: CGFloat, in size: CGSize) -> LaunchPose {
        let aspect = aspect > 0 ? aspect : 16 / 9
        let isBox = aspect < boxBelow
        let limit: CGSize
        let rise: CGFloat
        if size.width > size.height {
            limit = CGSize(width: size.width * 0.474, height: size.height * (isBox ? 0.736 : 0.577))
            rise = size.height * (isBox ? 0.087 : 0.067)
        } else {
            limit = CGSize(width: size.width * 0.815, height: size.height * 0.415)
            rise = size.height * 0.012
        }
        let scale = min(limit.width / aspect, limit.height, 560 / max(aspect, 1))
        let fitted = CGSize(width: scale * aspect, height: scale)
        let radius: CGFloat = isBox ? 12 : 14
        return LaunchPose(
            frame: CGRect(
                x: (size.width - fitted.width) / 2,
                y: (size.height - fitted.height) / 2 - rise,
                width: fitted.width,
                height: fitted.height
            ),
            radius: radius,
            bottomOverhang: 0,
            cover: CGRect(origin: .zero, size: fitted),
            coverRadius: radius
        )
    }

    /// The whole screen, where the game is; the cover stays whole in it.
    static func opened(aspect: CGFloat, in size: CGSize) -> LaunchPose {
        LaunchPose(
            frame: CGRect(origin: .zero, size: size),
            radius: 0,
            bottomOverhang: 0,
            cover: fitted(aspect: aspect, in: size),
            coverRadius: aspect < boxBelow ? 12 : 14
        )
    }

    /// On its library card (or the Continue Playing hero).
    static func onCard(_ spot: LaunchSpot, aspect: CGFloat) -> LaunchPose {
        LaunchPose(
            frame: spot.frame,
            radius: spot.topRadius,
            bottomOverhang: spot.squareBottom ? spot.topRadius : 0,
            cover: CardArtwork.fillRect(aspect: aspect, in: spot.frame.size, focus: spot.focus),
            coverRadius: 0
        )
    }

    static func fitted(aspect: CGFloat, in size: CGSize) -> CGRect {
        guard aspect > 0, size.width > 0, size.height > 0 else { return CGRect(origin: .zero, size: size) }
        let height = min(size.height, size.width / aspect)
        let width = height * aspect
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }
}

/// A place in the library a cover lifts off from or lands on.
struct LaunchSpot: Equatable {
    /// The visible picture, in window coordinates.
    var frame: CGRect
    var topRadius: CGFloat = 0
    /// The picture's bottom edge is straight: the card's title follows it.
    var squareBottom = false
    /// What the card's crop keeps in view.
    var focus = CGPoint(x: 0.5, y: 0.5)
    /// The cover dissolves as it lands instead of being swapped for the card:
    /// the hero draws it with soft edges, and bars cut into some cards.
    var dissolves = false
    /// The cover fades in before it moves, since buttons lie over it there.
    var fadesIn = false
}

/// What the stage draws.
struct LaunchStageArtwork {
    var title: String
    var cover: UIImage
    /// The blurred cover behind it, or nil for a black stage.
    var backdrop: UIImage?

    var aspect: CGFloat {
        cover.size.height > 0 ? cover.size.width / cover.size.height : 16 / 9
    }
}

// MARK: - Window

/// The window a launch and an exit are drawn in, above both the library and
/// the game, so one cover carries through from card to game and back:
///
/// - Launch: the cover lifts off its card, stays whole and upright while the
///   screen turns and the engine loads, then opens into the running game.
/// - Exit: the game closes into the cover, the screen turns back, and the
///   cover lands on its card.
///
/// Everything moves with Core Animation, never per frame from the main
/// thread: engines load on it, and a launch must not stop while they do.
@MainActor
final class LaunchStageWindow {
    static let shared = LaunchStageWindow()

    static let liftDuration: TimeInterval = 0.68
    /// When the stage hides the library completely, so the player can be
    /// presented and the screen turned underneath the moving cover.
    static let coveredAfter: TimeInterval = 0.46
    static let openDuration: TimeInterval = 0.6
    static let closeDuration: TimeInterval = 0.56
    /// How long the game takes to become the cover before the screen turns.
    static let turnAfter: TimeInterval = 0.4
    static let landDuration: TimeInterval = 0.54

    /// The current game's cover. Kept while it runs: the exit starts from it.
    private(set) var artwork: LaunchStageArtwork?
    private var window: UIWindow?
    private var controller: LaunchStageController?
    private weak var host: UIWindow?
    private var closedAt = Date.distantPast
    /// Counts phases, so work scheduled for an earlier one does nothing.
    private var generation = 0

    private init() {}

    /// The stage is covering the screen, or about to.
    var isUp: Bool { window != nil }
    /// The `LaunchSourceFrames` key the cover lifted off, which it prefers to
    /// land on again.
    private(set) var originKey: String?

    /// Forgets the last game's cover before a new launch.
    func beginLaunch(from key: String?) {
        artwork = nil
        originKey = key
    }

    /// Brings the status bar back ahead of the landing: on some devices it
    /// moves the library, and the card's place is read next.
    func prepareLanding() {
        controller?.hidesStatusBar = false
    }

    /// Sets the picture, also while it is on screen (a sharper copy, or the
    /// backdrop once it is ready).
    func setArtwork(_ artwork: LaunchStageArtwork) {
        self.artwork = artwork
        controller?.stage.show(artwork)
    }

    // MARK: Launch

    /// Lifts the cover off `spot`, or fades it in when there is none.
    /// `covered` runs once the library is hidden. False when there is no
    /// window to start from.
    func lift(from spot: LaunchSpot?, covered: @escaping @MainActor () -> Void) -> Bool {
        guard let artwork, let host = Self.libraryWindow(), let scene = host.windowScene else { return false }
        remove()
        self.host = host
        let controller = install(in: scene, artwork: artwork)
        let current = generation
        // Taps must not reach the library under the moving cover.
        window?.isUserInteractionEnabled = true
        let stage = controller.stage
        stage.backdrop.alpha = 0
        // Behind a sheet the system already shrinks the library.
        if host.rootViewController?.presentedViewController == nil {
            recede(host, away: true, duration: Self.liftDuration)
        }

        stage.setShadow(1, duration: 0.3)
        if let spot {
            stage.place(.card(spot))
            if spot.fadesIn {
                stage.holder.alpha = 0
                UIView.animate(withDuration: 0.14) { stage.holder.alpha = 1 }
            }
            Self.spring(Self.liftDuration) { stage.place(.resting) }
        } else {
            stage.place(.resting)
            stage.holder.alpha = 0
            stage.holder.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
            Self.spring(Self.liftDuration) { stage.holder.transform = .identity }
            UIView.animate(withDuration: 0.38, delay: 0, options: [.curveEaseInOut]) {
                stage.holder.alpha = 1
            }
        }
        UIView.animate(withDuration: 0.38, delay: 0.06, options: [.curveEaseInOut]) {
            stage.backdrop.alpha = 1
        }
        Task { @MainActor in
            await Self.pause(Self.coveredAfter)
            guard current == self.generation else { return }
            self.stopReceding()
            controller.hidesStatusBar = true
            covered()
            await Self.pause(0.25)
            guard current == self.generation else { return }
            stage.revealsInfo = true
        }
        return true
    }

    /// Opens the cover into the game, whose window is already on screen
    /// underneath. `completion` runs once only the game is left.
    func open(after delay: TimeInterval, completion: @escaping @MainActor () -> Void) {
        guard let stage = controller?.stage else {
            completion()
            return
        }
        let current = generation
        Task { @MainActor in
            await Self.pause(max(0, delay - 0.11))
            guard current == self.generation else { return }
            stage.hideInfo()
            await Self.pause(0.11)
            guard current == self.generation else { return }
            self.window?.isUserInteractionEnabled = false
            stage.setShadow(0, duration: Self.openDuration * 0.7)
            stage.cutOpening(duration: Self.openDuration)
            let timing = LaunchStageView.openTiming
            let animator = UIViewPropertyAnimator(
                duration: Self.openDuration,
                controlPoint1: timing.0,
                controlPoint2: timing.1
            ) {
                stage.place(.opened)
            }
            animator.addCompletion { _ in
                guard current == self.generation else { return }
                self.remove()
                completion()
            }
            animator.startAnimation()
            // The live game shows through as the cover fades from it.
            UIView.animate(withDuration: 0.36, delay: 0.06, options: [.curveEaseInOut]) {
                stage.cover.alpha = 0
            }
            UIView.animate(withDuration: 0.46, delay: 0.08, options: [.curveEaseInOut]) {
                stage.backdrop.alpha = 0
            }
        }
    }

    // MARK: Exit

    /// Closes the game, shown by its last frame, into its cover. False when
    /// there is no cover to close into.
    func close(from lastFrame: UIView?, in scene: UIWindowScene, host: UIWindow?) -> Bool {
        guard let artwork else { return false }
        remove()
        self.host = host
        let controller = install(in: scene, artwork: artwork)
        controller.hidesStatusBar = true
        let current = generation
        let stage = controller.stage
        stage.game = lastFrame
        stage.black.alpha = 1
        // Without a last frame the game was black, and the cover fades in.
        stage.cover.alpha = lastFrame == nil ? 0 : 1
        stage.place(.opened)
        closedAt = Date().addingTimeInterval(Self.turnAfter)

        stage.setShadow(1, duration: Self.closeDuration)
        Self.spring(Self.closeDuration) { stage.place(.resting) }
        UIView.animate(withDuration: 0.32, delay: 0.06, options: [.curveEaseInOut]) {
            stage.game?.alpha = 0
            stage.cover.alpha = 1
        } completion: { _ in
            guard current == self.generation else { return }
            stage.game = nil
        }
        UIView.animate(withDuration: 0.42, delay: 0, options: [.curveEaseInOut]) {
            stage.black.alpha = 0
        }
        return true
    }

    /// Waits until the game has become the cover and the screen may turn.
    func waitUntilClosed() async {
        let left = closedAt.timeIntervalSinceNow
        if isUp, left > 0 { await Self.pause(left) }
    }

    /// Takes the stage down should nothing land it soon, so it can never stay
    /// over the library.
    func expectLanding() {
        guard isUp else { return }
        let current = generation
        Task { @MainActor in
            await Self.pause(2.5)
            guard current == self.generation, self.isUp else { return }
            AppDiagnostics.shared.event("player", "stage.landing.missing")
            self.land(on: nil, revealed: {})
        }
    }

    /// Lands the cover on `spot`, or dissolves it over the library when its
    /// card is not on screen. `revealed` runs when the card underneath should
    /// show its own cover again, just before the two are swapped.
    func land(on spot: LaunchSpot?, revealed: @escaping @MainActor () -> Void) {
        guard let controller, let window else {
            revealed()
            return
        }
        generation += 1
        let current = generation
        let stage = controller.stage
        window.isUserInteractionEnabled = false
        controller.hidesStatusBar = false
        stage.hideInfo()
        stage.game = nil
        if let host { recede(host, away: false, duration: Self.landDuration) }

        UIView.animate(withDuration: 0.34, delay: 0, options: [.curveEaseInOut]) {
            stage.backdrop.alpha = 0
            stage.black.alpha = 0
        }
        stage.setShadow(0, duration: Self.landDuration * 0.8)
        if let spot {
            Self.spring(Self.landDuration) { stage.place(.card(spot)) }
            if spot.dissolves {
                UIView.animate(withDuration: 0.24, delay: 0.3, options: [.curveEaseInOut]) {
                    stage.holder.alpha = 0
                }
            }
        } else {
            UIView.animate(withDuration: 0.4, delay: 0, options: [.curveEaseInOut]) {
                stage.holder.alpha = 0
                stage.holder.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
            }
        }
        Task { @MainActor in
            await Self.pause(Self.landDuration * 0.62)
            revealed()
            await Self.pause(Self.landDuration * 0.38 + 0.05)
            guard current == self.generation else { return }
            self.remove()
            self.artwork = nil
        }
    }

    /// Waits, a second at most, until no sheet is over the library.
    static func waitForSheet() async {
        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline {
            guard libraryWindow()?.rootViewController?.presentedViewController != nil else { return }
            await pause(0.016)
        }
    }

    // MARK: Helpers

    /// Takes the stage off the screen at once.
    func remove() {
        generation += 1
        stopReceding()
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        controller = nil
    }

    private func install(in scene: UIWindowScene, artwork: LaunchStageArtwork) -> LaunchStageController {
        let controller = LaunchStageController()
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .normal + 1
        window.backgroundColor = .clear
        window.isUserInteractionEnabled = false
        window.rootViewController = controller
        window.isHidden = false
        window.layoutIfNeeded()
        controller.stage.show(artwork)
        self.window = window
        self.controller = controller
        return controller
    }

    /// The app's window the library is in.
    private static func libraryWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first { !$0.isHidden }
    }

    private static func pause(_ seconds: TimeInterval) async {
        guard seconds > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// A spring that settles without overshooting. Plain `UIView.animate`, so
    /// a rotation that starts before it ends adds to it instead of cutting it.
    private static func spring(_ duration: TimeInterval, _ changes: @escaping () -> Void) {
        UIView.animate(
            withDuration: duration,
            delay: 0,
            usingSpringWithDamping: 1,
            initialSpringVelocity: 0,
            options: [],
            animations: changes
        )
    }

    private static let recedeKey = "mikage.recede"
    private weak var receding: UIView?

    /// Shrinks the library a little behind the leaving cover, or brings it
    /// back to size. Only the presentation changes: the view's own transform
    /// stays untouched, so the library's layout and card frames do too.
    private func recede(_ window: UIWindow, away: Bool, duration: TimeInterval) {
        guard let view = window.rootViewController?.viewIfLoaded else { return }
        stopReceding()
        receding = view
        // The library keeps the screen's round corners while it is smaller.
        let hasRoundScreen = window.safeAreaInsets.bottom > 0
        view.layer.cornerRadius = !hasRoundScreen ? 0 : window.traitCollection.userInterfaceIdiom == .pad ? 18 : 48
        view.layer.cornerCurve = .continuous
        view.layer.masksToBounds = hasRoundScreen
        let animation = CABasicAnimation(keyPath: "transform.scale")
        animation.fromValue = away ? 1 : 0.94
        animation.toValue = away ? 0.94 : 1
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.5, 0.2, 1)
        animation.fillMode = .both
        animation.isRemovedOnCompletion = false
        view.layer.add(animation, forKey: Self.recedeKey)
    }

    private func stopReceding() {
        guard let view = receding else { return }
        receding = nil
        view.layer.removeAnimation(forKey: Self.recedeKey)
        view.layer.cornerRadius = 0
        view.layer.masksToBounds = false
    }
}

// MARK: - Views

private final class LaunchStageController: UIViewController {
    let stage = LaunchStageView()

    var hidesStatusBar = false {
        didSet {
            guard hidesStatusBar != oldValue else { return }
            UIView.animate(withDuration: 0.2) { self.setNeedsStatusBarAppearanceUpdate() }
        }
    }

    override func loadView() { view = stage }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .all }
    override var prefersStatusBarHidden: Bool { hidesStatusBar }
    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        // The cover changes size with the turn, not after it.
        coordinator.animate(alongsideTransition: { _ in
            self.stage.setNeedsLayout()
            self.stage.layoutIfNeeded()
        })
    }
}

private final class LaunchStageView: UIView {
    enum Place {
        case card(LaunchSpot)
        case resting
        case opened
    }

    /// Shared by the cover's frame and the opening cut in the backdrop, which
    /// must move as one.
    static let openTiming = (CGPoint(x: 0.3, y: 0.35), CGPoint(x: 0.2, y: 1))

    /// The blurred cover, larger than the screen so no corner of it shows
    /// while the screen turns.
    let backdrop = UIView()
    private let backdropImage = UIImageView()
    let black = UIView()
    /// Carries the shadow; its children clip.
    let holder = UIView()
    private let frameClip = UIView()
    private let cornerClip = UIView()
    let cover = UIImageView()
    private let info = UIView()
    private let title = UILabel()
    private let bar = LaunchLoadingBar()

    private var current = Place.resting
    private var aspect: CGFloat = 16 / 9

    /// The game's last frame, over the cover.
    var game: UIView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let game {
                game.isUserInteractionEnabled = false
                cornerClip.addSubview(game)
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        backdrop.backgroundColor = .black
        backdropImage.contentMode = .scaleAspectFill
        backdropImage.clipsToBounds = true
        backdrop.addSubview(backdropImage)
        let dim = UIView()
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.25)
        dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backdrop.addSubview(dim)
        black.backgroundColor = .black
        black.alpha = 0

        holder.layer.shadowColor = UIColor.black.cgColor
        holder.layer.shadowOpacity = 0
        holder.layer.shadowRadius = 22
        holder.layer.shadowOffset = CGSize(width: 0, height: 18)
        frameClip.clipsToBounds = true
        cornerClip.clipsToBounds = true
        cornerClip.layer.cornerCurve = .continuous
        cover.contentMode = .scaleToFill
        cover.clipsToBounds = true
        cover.layer.cornerCurve = .continuous

        title.font = .systemFont(ofSize: 20, weight: .bold)
        title.textColor = .white
        title.textAlignment = .center
        title.adjustsFontSizeToFitWidth = true
        title.minimumScaleFactor = 0.7
        info.alpha = 0
        bar.alpha = 0
        info.isAccessibilityElement = true

        for view in [backdrop, black, holder, info] { addSubview(view) }
        holder.addSubview(frameClip)
        frameClip.addSubview(cornerClip)
        cornerClip.addSubview(cover)
        info.addSubview(title)
        info.addSubview(bar)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ artwork: LaunchStageArtwork) {
        title.text = artwork.title
        info.accessibilityLabel = "\(artwork.title), \(String(localized: "Loading…"))"
        cover.image = artwork.cover
        if abs(aspect - artwork.aspect) > 0.001 {
            aspect = artwork.aspect
            setNeedsLayout()
        }
        if backdropImage.image !== artwork.backdrop {
            UIView.transition(with: backdropImage, duration: 0.25, options: [.transitionCrossDissolve]) {
                self.backdropImage.image = artwork.backdrop
            }
        }
    }

    // MARK: Layout

    func place(_ place: Place) {
        current = place
        layoutStage()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutStage()
        revealInfoIfReady()
    }

    private func layoutStage() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        // The same square both ways up, so the turn doesn't resize it.
        let side = hypot(bounds.width, bounds.height)
        for view in [backdrop, black] {
            view.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            view.center = middle
        }
        backdropImage.frame = backdrop.bounds

        let pose: LaunchPose
        switch current {
        case .card(let spot): pose = .onCard(spot, aspect: aspect)
        case .resting: pose = .resting(aspect: aspect, in: bounds.size)
        case .opened: pose = .opened(aspect: aspect, in: bounds.size)
        }
        holder.bounds = CGRect(origin: .zero, size: pose.frame.size)
        holder.center = CGPoint(x: pose.frame.midX, y: pose.frame.midY)
        frameClip.frame = holder.bounds
        cornerClip.frame = CGRect(
            x: 0, y: 0,
            width: pose.frame.width,
            height: pose.frame.height + pose.bottomOverhang
        )
        cornerClip.layer.cornerRadius = pose.radius
        cover.frame = pose.cover
        cover.layer.cornerRadius = pose.coverRadius
        if let game, game.bounds.width > 0, game.bounds.height > 0 {
            let scale = max(pose.frame.width / game.bounds.width, pose.frame.height / game.bounds.height)
            game.transform = CGAffineTransform(scaleX: scale, y: scale)
            game.center = CGPoint(x: pose.frame.width / 2, y: pose.frame.height / 2)
        }

        let width = min(400, bounds.width * 0.8)
        let top = LaunchPose.resting(aspect: aspect, in: bounds.size).frame.maxY
        info.bounds = CGRect(x: 0, y: 0, width: width, height: 42)
        info.center = CGPoint(x: bounds.midX, y: top + 14 + 21)
        title.frame = CGRect(x: 0, y: 0, width: width, height: 26)
        bar.frame = CGRect(x: (width - 150) / 2, y: 37, width: 150, height: 3)
    }

    // MARK: Title

    /// Set once the launch is far enough along for the title to appear.
    var revealsInfo = false {
        didSet { revealInfoIfReady() }
    }
    private var infoShown = false

    /// The title comes in once the stage is landscape and the turn is nearly
    /// over; the bar only if the game is still loading after that.
    private func revealInfoIfReady() {
        guard revealsInfo, !infoShown, bounds.width > bounds.height else { return }
        infoShown = true
        bar.start()
        UIView.animate(withDuration: 0.3, delay: 0.25, options: [.curveEaseInOut]) { self.info.alpha = 1 }
        UIView.animate(withDuration: 0.25, delay: 0.75, options: [.curveEaseInOut]) { self.bar.alpha = 1 }
    }

    func hideInfo() {
        revealsInfo = false
        UIView.animate(withDuration: 0.16, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
            self.info.alpha = 0
        }
    }

    // MARK: Layers

    func setShadow(_ amount: Float, duration: TimeInterval) {
        let animation = CABasicAnimation(keyPath: "shadowOpacity")
        animation.fromValue = holder.layer.presentation()?.shadowOpacity ?? holder.layer.shadowOpacity
        animation.toValue = 0.5 * amount
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        holder.layer.shadowOpacity = 0.5 * amount
        holder.layer.add(animation, forKey: "mikage.shadow")
    }

    /// Cuts a hole in the backdrop that grows with the cover to the whole
    /// screen, so the running game underneath shows only inside the cover.
    func cutOpening(duration: TimeInterval) {
        let start = LaunchPose.resting(aspect: aspect, in: bounds.size)
        let mask = CAShapeLayer()
        mask.frame = backdrop.bounds
        mask.fillRule = .evenOdd
        let from = openingPath(convert(start.frame, to: backdrop), radius: start.radius)
        let to = openingPath(convert(bounds, to: backdrop), radius: 0)
        mask.path = to
        let animation = CABasicAnimation(keyPath: "path")
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        let (first, second) = Self.openTiming
        animation.timingFunction = CAMediaTimingFunction(
            controlPoints: Float(first.x), Float(first.y), Float(second.x), Float(second.y)
        )
        mask.add(animation, forKey: "path")
        backdrop.layer.mask = mask
    }

    /// Always the same elements in the same order, whatever the radius: Core
    /// Animation only blends paths that match point for point.
    private func openingPath(_ rect: CGRect, radius r: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.addRect(backdrop.bounds)
        path.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + r), control: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        path.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

/// An indeterminate bar that keeps moving while an engine loads on the main
/// thread: the sweep is one repeating Core Animation.
private final class LaunchLoadingBar: UIView {
    private let segment = CALayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.white.withAlphaComponent(0.24)
        layer.cornerRadius = 1.5
        clipsToBounds = true
        segment.backgroundColor = UIColor.white.cgColor
        segment.cornerRadius = 1.5
        layer.addSublayer(segment)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func start() {
        layoutIfNeeded()
        let width = bounds.width
        let length = width * 0.3
        segment.frame = CGRect(x: -length, y: 0, width: length, height: bounds.height)
        let sweep = CABasicAnimation(keyPath: "position.x")
        sweep.fromValue = -length / 2
        sweep.toValue = width + length / 2
        sweep.duration = 1.1
        sweep.repeatCount = .infinity
        sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // Survives the app going to the background and back.
        sweep.isRemovedOnCompletion = false
        segment.add(sweep, forKey: "sweep")
    }
}
