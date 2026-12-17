// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import AVFoundation
import Foundation
import QuartzCore
import UIKit
import VNCore
import BSXXRuntime

enum BSXXSessionError: LocalizedError {
    case runtime(String)
    case stopped(String)

    var errorDescription: String? {
        switch self {
        case .runtime(let message):
            return message.isEmpty ? String(localized: "BSXX failed to start.") : String(localized: "BSXX failed to start: \(message)")
        case .stopped(let message):
            return message.isEmpty ? String(localized: "BSXX stopped.") : String(localized: "BSXX stopped: \(message)")
        }
    }
}

/// Runs BISHOP's BSXX games with MikageBSXX (BSXXRuntime), through its C
/// interface (bsxx_mobile.h). The runtime draws on the CPU: each step gives
/// the game's screen as RGBA bytes, which the session shows as the contents
/// of a layer, fitted with black bars and scaled bilinearly. Like the other
/// Rust engines it has no audio output of its own: the session pulls its
/// sound from an AVAudioEngine source node. A game is a folder with
/// bsxx.dat or a package disc image (.iso, .mdf) in the game folder, which
/// the runtime reads in place. The orientation, lifecycle and menu overlay
/// are the SDL engines'.
@MainActor
final class NativeBSXXSession: NSObject, KRKRSession {
    private static let rendererLabel = "MikageBSXX"

    private(set) var state: KRKRSessionState = .idle {
        didSet {
            AppDiagnostics.shared.event("session", "state.changed", ["from": String(describing: oldValue), "to": String(describing: state)])
        }
    }
    var onFinished: ((Result<Void, Error>) -> Void)?
    var onWarning: ((Error) -> Void)?
    var onReturningToLibrary: (() -> Void)?
    var onMarkFinished: (() -> Void)?

    private let presentation = SDLHostPresentation()
    private let frameDriver = SDLHostFrameDriver()
    private var lifecycleObserver: SDLHostLifecycleObserver?
    private var engineWindow: UIWindow?
    private var controller: BSXXViewController?
    private var handle: OpaquePointer?
    private var audio: BSXXAudioOutput?
    private var metricsTimer: Timer?
    private var overlayCoordinator: KRKROverlayCoordinator?
    private var isForeground = true
    private var requestedForeground = true
    private var elapsedSeconds = 0
    private var performanceEnabled = false
    private var framesThisSecond = 0
    private var lastStepTime: CFTimeInterval?

    override init() {
        super.init()
        lifecycleObserver = SDLHostLifecycleObserver { [weak self] active in
            self?.setForeground(active)
        }
    }

    func start(configuration: KRKRLaunchConfiguration, in viewController: UIViewController) async throws {
        guard state == .idle || isFailed else { throw KRKRSessionError.alreadyRunning }
        requestedForeground = UIApplication.shared.applicationState == .active
        let gameDirectory = configuration.gameDirectory.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: gameDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw KRKRSessionError.invalidGameDirectory
        }
        // The folder itself, or the disc image picked as the startup file.
        let gamePath = configuration.targetKind == .archive
            ? configuration.entryPoint.standardizedFileURL.resolvingSymlinksInPath()
            : gameDirectory
        guard let window = viewController.viewIfLoaded?.window,
              let scene = window.windowScene else {
            throw KRKRSessionError.missingHostWindow
        }
        AppDiagnostics.shared.beginGame(["engine": EngineID.bsxx.rawValue,
                                         "folder": configuration.gameDirectory.lastPathComponent,
                                         "target": configuration.targetKind == .archive ? gamePath.lastPathComponent : ".",
                                         "performanceHUD": String(configuration.performance),
                                         "floatingButton": String(configuration.floatingButton),
                                         "threeFingerMenu": String(configuration.threeFingerMenu),
                                         "respectSilentMode": String(configuration.respectSilentMode)])
        state = .preparingOrientation
        presentation.begin(hostWindow: window, scene: scene)
        do {
            try await presentation.prepareLandscape(scene: scene, window: window, controller: viewController)
        } catch {
            state = .failed(error.localizedDescription)
            await presentation.restorePreviousOrientation()
            throw error
        }

        state = .starting
        await Self.registerSystemFonts()
        configureAudioSession(respectSilentMode: configuration.respectSilentMode)

        // Saves go to the game's own save folder, as on Windows, so saves
        // copy between the PC and Mikage as they are. Builds before this
        // one saved to savedata: those saves move over first.
        let saveDirectory = LibraryRepository.savesDirectory(in: gameDirectory, engine: .bsxx)
        GameScanner.moveOldBSXXSaves(in: gameDirectory, to: saveDirectory)
        // Opening reads the script and, for an image, its file tree. The
        // session belongs to the thread that opened it: the main thread.
        let session = gamePath.path.withCString { game in
            saveDirectory.path.withCString { save in
                var config = BsxxConfig(
                    struct_size: UInt32(MemoryLayout<BsxxConfig>.size),
                    game_path: game,
                    save_dir: save)
                return bsxx_open(&config)
            }
        }
        guard let created = session else {
            let message = String(cString: bsxx_last_error())
            state = .failed(message)
            await presentation.restorePreviousOrientation()
            AppDiagnostics.shared.endGame()
            throw BSXXSessionError.runtime(message)
        }

        var width: UInt32 = 0
        var height: UInt32 = 0
        bsxx_screen_size(created, &width, &height)
        let controller = BSXXViewController()
        controller.loadViewIfNeeded()
        controller.attach(handle: created, gameSize: CGSize(width: Int(width), height: Int(height)))
        let engineWindow = UIWindow(windowScene: scene)
        engineWindow.backgroundColor = .black
        engineWindow.rootViewController = controller
        engineWindow.frame = scene.coordinateSpace.bounds
        engineWindow.isHidden = false
        // Laid out now but kept clear; showEngineWindow fades it in over the
        // launch stage.
        engineWindow.alpha = 0
        engineWindow.layoutIfNeeded()
        controller.present()

        handle = created
        self.controller = controller
        self.engineWindow = engineWindow
        controller.onMenuGesture = configuration.threeFingerMenu ? { [weak self] in self?.showMenuOverlay() } : nil
        AppDiagnostics.shared.event("bridge", "bsxx.created", ["screen": "\(width)x\(height)"])

        let output = BSXXAudioOutput(session: created)
        do {
            try output.start()
        } catch {
            onWarning?(KRKRSessionError.audioSession(error.localizedDescription))
        }
        audio = output

        performanceEnabled = configuration.performance
        elapsedSeconds = 0
        let overlay = KRKROverlayCoordinator(
            gameTitle: configuration.gameTitle,
            screenshots: configuration.screenshotTarget,
            engineName: EngineID.bsxx.displayName,
            performanceVisible: configuration.performance,
            performanceDetail: configuration.performanceDetail,
            renderer: Self.rendererLabel
        )
        overlay.install(
            in: engineWindow,
            options: GameOverlayOptions(configuration: configuration),
            controls: GameControls(
                run: { [weak self] in self?.controller?.runCommand($0) ?? false },
                state: { [weak self] in GameControlState(rawValue: self?.controller?.controlState() ?? 0) },
                setControlSkip: { [weak self] in self?.controller?.setControlSkip($0) ?? false },
                sendPointer: { [weak self] in self?.controller?.sendPointer($0, at: $1) ?? false }
            ),
            onExit: { [weak self] in
                self?.overlayCoordinator?.hideMenu()
                // Closing writes the settings; slots are written as saved.
                self?.requestStop()
            },
            onBack: { [weak self] in
                // A right click hides the text window, leaves a scene
                // replay and closes the game's screens.
                self?.controller?.sendSecondaryClickAtCenter()
                AppDiagnostics.shared.event("session", "back.requested")
            },
            onMarkFinished: { [weak self] in
                AppDiagnostics.shared.event("session", "markFinished.requested")
                self?.onMarkFinished?()
                self?.overlayCoordinator?.hideMenu()
                self?.requestStop()
            },
            onScreenshot: { [weak self] in self?.snapshot() },
            onSetPerformance: { [weak self] in self?.setPerformanceHUD($0) }
        )
        overlayCoordinator = overlay

        lastStepTime = nil
        frameDriver.start(preferredFramesPerSecond: 60) { [weak self] in self?.step() }
        startMetricsTimer()
        state = .running
        isForeground = true
        if !requestedForeground {
            isForeground = false
            bsxx_set_focused(created, 0)
            audio?.pause()
        }

        presentation.showEngineWindow(engineWindow)
        AppDiagnostics.shared.windows("launch.windowsSwitched")
    }

    func requestStop() {
        AppDiagnostics.shared.event("session", "stop.requested")
        guard state == .running || state == .starting else { return }
        state = .stopping
        Task { @MainActor in await finish(success: true, message: nil) }
    }

    /// In the background the game stops: no steps (its clock stands
    /// still) and no sound. The runtime writes the settings then, since
    /// the system may end the app.
    func setForeground(_ foreground: Bool) {
        AppDiagnostics.shared.event("lifecycle", "foreground.requested", ["active": String(foreground)])
        requestedForeground = foreground
        guard state == .running, handle != nil else { return }
        guard isForeground != foreground else { return }
        isForeground = foreground
        lastStepTime = nil
        if let handle { bsxx_set_focused(handle, foreground ? 1 : 0) }
        if foreground {
            try? AVAudioSession.sharedInstance().setActive(true)
            try? audio?.start()
        } else {
            audio?.pause()
        }
    }

    func showMenuOverlay() {
        guard state == .running || state == .stopping else { return }
        overlayCoordinator?.showMenu()
    }

    func hideMenuOverlay() {
        guard state == .running else { return }
        overlayCoordinator?.hideMenu()
    }

    /// The game's last frame fitted into the window with black bars, as on
    /// screen, under the overlay.
    func snapshot() -> UIImage? {
        guard let window = engineWindow, !window.bounds.isEmpty else { return nil }
        let frame = controller?.currentImage.map { UIImage(cgImage: $0) }
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        return renderer.image { _ in
            UIColor.black.setFill()
            UIRectFill(window.bounds)
            if let frame {
                frame.draw(in: AVMakeRect(aspectRatio: frame.size, insideRect: window.bounds))
            }
            overlayCoordinator?.drawScreenshotOverlay(in: window)
        }
    }

    private func finish(success: Bool, message: String?) async {
        AppDiagnostics.shared.event("bridge", "bsxx.completion", ["success": String(success), "message": message ?? ""])
        guard state == .running || state == .stopping else { return }
        frameDriver.stop()
        metricsTimer?.invalidate()
        metricsTimer = nil
        audio?.stop()
        if let handle {
            controller?.detach()
            bsxx_close(handle)
        }
        // The output holds the sound queue, not the session: released after.
        audio = nil
        handle = nil
        overlayCoordinator?.remove()
        overlayCoordinator = nil

        state = .restoringOrientation
        onReturningToLibrary?()
        presentation.showHostWindow()
        engineWindow?.isHidden = true
        engineWindow = nil
        controller = nil
        await presentation.restorePreviousOrientation()
        AppDiagnostics.shared.windows("return.windowsRestored")
        AppDiagnostics.shared.endGame()

        let completion = onFinished
        onFinished = nil
        onWarning = nil
        onReturningToLibrary = nil
        onMarkFinished = nil
        if success {
            state = .idle
            completion?(.success(()))
        } else {
            let detail = message ?? ""
            state = .failed(detail)
            completion?(.failure(BSXXSessionError.stopped(detail)))
        }
    }

    private var isFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    private func step() {
        guard state == .running, isForeground, let handle else { return }
        let now = CACurrentMediaTime()
        let elapsed = lastStepTime.map { min(max(now - $0, 0), 0.1) } ?? (1.0 / 60.0)
        lastStepTime = now
        let status = bsxx_step(handle, UInt32((elapsed * 1000).rounded()))
        framesThisSecond += 1
        switch status {
        case 0: // BSXX_RUNNING
            controller?.present()
        case 1: // BSXX_ENDED
            state = .stopping
            Task { @MainActor in await finish(success: true, message: nil) }
        default:
            let message = String(cString: bsxx_last_error())
            state = .stopping
            Task { @MainActor in await finish(success: false, message: message) }
        }
    }

    private func setPerformanceHUD(_ enabled: Bool) {
        performanceEnabled = enabled
        overlayCoordinator?.setPerformanceVisible(performanceEnabled)
    }

    private func startMetricsTimer() {
        metricsTimer?.invalidate()
        framesThisSecond = 0
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateMetrics() }
        }
        RunLoop.main.add(timer, forMode: .common)
        metricsTimer = timer
    }

    private func updateMetrics() {
        guard state == .running else { return }
        if isForeground {
            elapsedSeconds += 1
        }
        let frames = framesThisSecond
        framesThisSecond = 0
        let resident = processResidentMemoryBytes()
        if AppDiagnostics.shared.isEnabled {
            AppDiagnostics.shared.event("session", "heartbeat", [
                "foreground": String(isForeground),
                "steps": String(frames),
                "residentBytes": String(resident),
                "thermalState": String(ProcessInfo.processInfo.thermalState.rawValue)
            ])
        }
        guard performanceEnabled else {
            // The floating buttons still settle in the bars beside the game.
            overlayCoordinator?.update(
                KRKRPerformanceSnapshot(
                    renderer: Self.rendererLabel,
                    elapsedSeconds: elapsedSeconds,
                    gameSize: controller?.gameSize ?? .zero
                )
            )
            return
        }
        let size = controller?.gameSize ?? .zero
        var snapshot = KRKRPerformanceSnapshot(renderer: Self.rendererLabel, elapsedSeconds: elapsedSeconds)
        snapshot.framesPerSecond = Double(frames)
        snapshot.frameTimeMilliseconds = frames > 0 ? 1000.0 / Double(frames) : 0
        snapshot.drawableWidth = Int32(size.width)
        snapshot.drawableHeight = Int32(size.height)
        snapshot.residentMemoryBytes = resident
        snapshot.showsLayerCompositing = false
        snapshot.gameSize = size
        overlayCoordinator?.update(snapshot)
    }

    private func configureAudioSession(respectSilentMode: Bool) {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(respectSilentMode ? .ambient : .playback, mode: .default)
            try session.setActive(true)
        } catch {
            onWarning?(KRKRSessionError.audioSession(error.localizedDescription))
        }
    }

    /// The games name a Windows face (ＭＳ ゴシック, ＭＳ 明朝) that iOS
    /// doesn't have. Hiragino stands in for the Japanese faces (Mincho for
    /// the serif ones) and PingFang for Chinese text; the runtime orders
    /// them by the language of the script and the style of the named face.
    /// Single-face files are registered: the system file when it holds one
    /// face, else a rebuilt copy.
    private static func registerSystemFonts() async {
        let pingFang = Locale.preferredLanguages.first.map(SystemFontExport.prefersTraditionalChinese) == true
            ? "PingFangTC-Regular" : "PingFangSC-Regular"
        // BSXX_FONT_JAPANESE_SANS 0, _JAPANESE_SERIF 1, _CHINESE_SANS 2.
        let names: [(String, UInt32)] = [("HiraginoSans-W3", 0), ("HiraginoMinchoProN-W3", 1), (pingFang, 2)]
        // Rebuilding a face takes a few seconds the first time.
        let files = await Task.detached(priority: .userInitiated) {
            names.map { ($0.0, $0.1, SystemFontExport.singleFaceFile($0.0)) }
        }.value
        bsxx_clear_fonts()
        for (name, kind, path) in files {
            guard let path else {
                AppDiagnostics.shared.event("bridge", "bsxx.font", ["name": name, "loaded": "false"])
                continue
            }
            let loaded = path.withCString { bsxx_register_font($0, 0, kind) }
            AppDiagnostics.shared.event("bridge", "bsxx.font", ["name": name, "path": path, "loaded": String(loaded == 0)])
        }
    }
}

/// Plays the runtime's sound: an AVAudioEngine source node pulls it at its
/// own rate (48 kHz stereo) on the audio thread.
final class BSXXAudioOutput {
    private static let chunk = 1024
    private let engine = AVAudioEngine()
    private let audio: OpaquePointer?
    private var node: AVAudioSourceNode?
    /// Interleaved samples from the runtime, split into the node's two
    /// channel buffers. Allocated here, outside the audio thread.
    private let scratch = UnsafeMutablePointer<Float>.allocate(capacity: chunk * 2)

    init(session: OpaquePointer) {
        audio = bsxx_audio(session)
    }

    deinit {
        engine.stop()
        if let audio { bsxx_audio_release(audio) }
        scratch.deallocate()
    }

    func start() throws {
        if node == nil, let audio {
            let rate = Double(bsxx_audio_sample_rate())
            guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { return }
            let chunk = Self.chunk
            let pointer = UInt(bitPattern: UnsafeRawPointer(audio))
            let buffer = UInt(bitPattern: UnsafeRawPointer(scratch))
            let node = AVAudioSourceNode(format: format) { _, _, frameCount, bufferList -> OSStatus in
                let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
                guard buffers.count >= 2,
                      let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                      let right = buffers[1].mData?.assumingMemoryBound(to: Float.self),
                      let audio = OpaquePointer(bitPattern: pointer),
                      let scratch = UnsafeMutablePointer<Float>(bitPattern: buffer) else { return noErr }
                var done = 0
                let total = Int(frameCount)
                while done < total {
                    let n = min(chunk, total - done)
                    bsxx_audio_render(audio, scratch, UInt32(n))
                    for i in 0..<n {
                        left[done + i] = scratch[2 * i]
                        right[done + i] = scratch[2 * i + 1]
                    }
                    done += n
                }
                return noErr
            }
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            self.node = node
        }
        if !engine.isRunning {
            try engine.start()
        }
    }

    func pause() {
        engine.pause()
    }

    func stop() {
        engine.stop()
    }
}

/// The view the game's picture is shown in: the layer's contents, fitted
/// with black bars, scaled bilinearly (as the desktop player does).
final class BSXXView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.contentsGravity = .resizeAspect
        layer.magnificationFilter = .linear
        layer.minificationFilter = .linear
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Where the game's screen is drawn, in view points.
    func gameRect(for gameSize: CGSize) -> CGRect {
        AVMakeRect(aspectRatio: gameSize, insideRect: bounds)
    }
}

@MainActor
final class BSXXViewController: UIViewController {
    let gameView = BSXXView(frame: .zero)
    var onMenuGesture: (() -> Void)?
    private var handle: OpaquePointer?
    private var screenSize = CGSize(width: 800, height: 600)
    /// The game's own resolution, fitted into the view.
    var gameSize: CGSize { screenSize }
    /// The picture last shown.
    private(set) var currentImage: CGImage?
    private var activeTouch: UITouch?
    private var wheelRemainder: CGFloat = 0
    /// Points of two-finger travel per wheel step.
    private let wheelStep: CGFloat = 40
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    override func loadView() {
        gameView.backgroundColor = .black
        gameView.isOpaque = true
        gameView.isMultipleTouchEnabled = true
        view = gameView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let menu = UITapGestureRecognizer(target: self, action: #selector(menuGesture))
        menu.numberOfTouchesRequired = 3
        menu.cancelsTouchesInView = false
        view.addGestureRecognizer(menu)
        // Touch is a left click; a long press stands for the right click,
        // which hides the text window and goes back.
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(longPress(_:)))
        longPress.minimumPressDuration = 0.5
        longPress.cancelsTouchesInView = true
        view.addGestureRecognizer(longPress)
        // Two fingers dragged up and down turn the mouse wheel, which opens
        // and scrolls the backlog: down (pulling earlier text in) is up.
        let wheel = UIPanGestureRecognizer(target: self, action: #selector(wheelPan(_:)))
        wheel.minimumNumberOfTouches = 2
        wheel.maximumNumberOfTouches = 2
        wheel.cancelsTouchesInView = true
        view.addGestureRecognizer(wheel)
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }

    func attach(handle: OpaquePointer, gameSize: CGSize) {
        self.handle = handle
        if gameSize.width > 0 && gameSize.height > 0 {
            screenSize = gameSize
        }
    }

    func detach() {
        handle = nil
    }

    /// Shows the runtime's picture when it changed since the last call.
    func present() {
        guard let handle else { return }
        var pixels: UnsafePointer<UInt8>?
        var width: UInt32 = 0
        var height: UInt32 = 0
        let changed = bsxx_frame(handle, &pixels, &width, &height)
        guard changed != 0 || currentImage == nil, let pixels, width > 0, height > 0 else { return }
        let bytes = Int(width) * Int(height) * 4
        // The bytes are only valid until the next step: the image keeps a
        // copy.
        let data = Data(bytes: pixels, count: bytes)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: Int(width), height: Int(height), bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: Int(width) * 4, space: colorSpace,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return }
        currentImage = image
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gameView.layer.contents = image
        CATransaction.commit()
    }

    /// The game menu's and quick actions' commands: what the game menu's
    /// buttons do (auto, skip, quick save and load, the save, load and
    /// backlog screens), whether or not the game's menu shows the button.
    func runCommand(_ command: GameCommand) -> Bool {
        guard let handle else { return false }
        return bsxx_command(handle, command.rawValue) != 0
    }

    func controlState() -> UInt32 {
        guard let handle else { return 0 }
        return bsxx_control_state(handle)
    }

    /// Ctrl held, which BSXX games read as skip.
    func setControlSkip(_ held: Bool) -> Bool {
        guard let handle else { return false }
        bsxx_key(handle, 11, held ? 1 : 0) // BSXX_KEY_CTRL
        return true
    }

    /// The trackpad cursor, from a point in this view.
    func sendPointer(_ phase: PointerPhase, at point: CGPoint) -> Bool {
        guard let handle else { return false }
        let pixel = gamePixel(point)
        bsxx_pointer(handle, phase.rawValue, pixel.x, pixel.y)
        return true
    }

    func sendSecondaryClickAtCenter() {
        let rect = gameView.gameRect(for: screenSize)
        secondaryClick(at: CGPoint(x: rect.midX, y: rect.midY))
    }

    private func secondaryClick(at point: CGPoint) {
        guard let handle else { return }
        let pixel = gamePixel(point)
        bsxx_pointer(handle, PointerPhase.secondaryDown.rawValue, pixel.x, pixel.y)
        bsxx_pointer(handle, PointerPhase.secondaryUp.rawValue, pixel.x, pixel.y)
    }

    /// A point of the view in game pixels; the bars map outside the screen.
    private func gamePixel(_ point: CGPoint) -> (x: Float, y: Float) {
        let rect = gameView.gameRect(for: screenSize)
        guard rect.width > 0, rect.height > 0 else { return (-100_000, -100_000) }
        let x = (point.x - rect.minX) * screenSize.width / rect.width
        let y = (point.y - rect.minY) * screenSize.height / rect.height
        return (Float(x), Float(y))
    }

    private func send(_ phase: PointerPhase, _ touch: UITouch) {
        guard let handle else { return }
        let pixel = gamePixel(touch.location(in: view))
        bsxx_pointer(handle, phase.rawValue, pixel.x, pixel.y)
    }

    /// Lets go of the left button away from the game, so a touch that
    /// turned into a gesture clicks nothing.
    private func cancelActiveTouch() {
        guard activeTouch != nil, let handle else { return }
        activeTouch = nil
        bsxx_pointer(handle, PointerPhase.move.rawValue, -100_000, -100_000)
        bsxx_pointer(handle, PointerPhase.up.rawValue, -100_000, -100_000)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // One finger plays; more fingers are the wheel or the menu gesture.
        guard (event?.allTouches?.count ?? 1) == 1 else {
            cancelActiveTouch()
            return
        }
        guard activeTouch == nil, let touch = touches.first else { return }
        activeTouch = touch
        send(.move, touch)
        send(.down, touch)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        send(.move, touch)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        activeTouch = nil
        send(.up, touch)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        _ = touch
        cancelActiveTouch()
    }

    @objc private func menuGesture() {
        onMenuGesture?()
    }

    @objc private func longPress(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        cancelActiveTouch()
        secondaryClick(at: recognizer.location(in: view))
    }

    @objc private func wheelPan(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            cancelActiveTouch()
            wheelRemainder = 0
        case .changed:
            let translation = recognizer.translation(in: view)
            recognizer.setTranslation(.zero, in: view)
            guard abs(translation.y) >= abs(translation.x), let handle else { return }
            wheelRemainder += translation.y
            let steps = Int(wheelRemainder / wheelStep)
            guard steps != 0 else { return }
            wheelRemainder -= CGFloat(steps) * wheelStep
            bsxx_wheel(handle, Int32(steps))
        default:
            wheelRemainder = 0
        }
    }
}
