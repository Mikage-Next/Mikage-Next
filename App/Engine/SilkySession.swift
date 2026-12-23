import AVFAudio
import AVFoundation
import Foundation
import QuartzCore
import UIKit
import VNCore
import MikageEngines

enum SilkySessionError: LocalizedError {
    case runtime(String)
    case stopped(String)

    var errorDescription: String? {
        switch self {
        case .runtime(let message):
            return message.isEmpty ? String(localized: "Silky failed to start.") : String(localized: "Silky failed to start: \(message)")
        case .stopped(let message):
            return message.isEmpty ? String(localized: "Silky stopped.") : String(localized: "Silky stopped: \(message)")
        }
    }
}

extension GameLanguage {
    /// The language's SILKY_LANGUAGE_* value.
    var silkyValue: UInt32 {
        switch self {
        case .english: return 1 // SILKY_LANGUAGE_ENGLISH
        case .simplifiedChinese: return 2 // SILKY_LANGUAGE_SIMPLIFIED_CHINESE
        case .traditionalChinese: return 3 // SILKY_LANGUAGE_TRADITIONAL_CHINESE
        case .japanese: return 4 // SILKY_LANGUAGE_JAPANESE
        }
    }

    /// The languages in a silky_game_languages mask (bit 1 << SILKY_LANGUAGE_x).
    static func silkyOffered(mask: UInt32) -> [GameLanguage] {
        allCases.filter { mask & (1 << $0.silkyValue) != 0 }
    }

    /// The first of the device's languages that the folder offers. Simplified
    /// Chinese (zh-Hans, zh-CN, zh-SG) and Traditional (zh-Hant, zh-TW, zh-HK,
    /// zh-MO) are told apart, Traditional falling back to Simplified; nil when
    /// none is offered, which asks for the game's first language.
    static func preferred(offered mask: UInt32, preferredLanguages: [String]) -> GameLanguage? {
        let offered = silkyOffered(mask: mask)
        for tag in preferredLanguages {
            let candidates: [GameLanguage]
            switch tag.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first {
            case "zh":
                candidates = SystemFontExport.prefersTraditionalChinese(tag.replacingOccurrences(of: "_", with: "-"))
                    ? [.traditionalChinese, .simplifiedChinese] : [.simplifiedChinese]
            case "ja": candidates = [.japanese]
            case "en": candidates = [.english]
            default: candidates = []
            }
            if let match = candidates.first(where: offered.contains) { return match }
        }
        return nil
    }
}

/// Runs Silky Engine games with MikageSilky (SilkyRuntime), through its C
/// interface (silky_mobile.h). As with MikageCMVS, the runtime draws with
/// wgpu into the CAMetalLayer of a view, so the session gives it its own
/// landscape window and steps it from a display link, and it has no audio
/// output of its own: the session pulls its mixer from an AVAudioEngine
/// source node. The orientation, lifecycle and menu overlay are the SDL
/// engines'. Where a screen uses the arrow keys (the map of 同級生 Remake) a
/// D-pad shows, and where it takes typed text (the name entry) the keyboard.
@MainActor
final class NativeSilkySession: NSObject, KRKRSession {
    private static let rendererLabel = "MikageSilky"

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
    private var controller: SilkyViewController?
    private var handle: OpaquePointer?
    private var audio: SilkyAudioOutput?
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
        guard let window = viewController.viewIfLoaded?.window,
              let scene = window.windowScene else {
            throw KRKRSessionError.missingHostWindow
        }
        AppDiagnostics.shared.beginGame(["engine": EngineID.silky.rawValue,
                                         "folder": configuration.gameDirectory.lastPathComponent,
                                         "language": configuration.gameLanguage?.rawValue ?? "auto",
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
        // The language: the one picked if the folder offers it, else the
        // first of the device's languages the folder offers, else 0, the
        // game's first.
        let offered = gameDirectory.path.withCString { silky_game_languages($0) }
        var chosen = configuration.gameLanguage
        if let picked = chosen, offered != 0, offered & (1 << picked.silkyValue) == 0 {
            AppDiagnostics.shared.event("bridge", "silky.languageUnavailable", ["language": picked.rawValue, "offered": String(offered)])
            chosen = nil
        }
        let language = chosen ?? GameLanguage.preferred(offered: offered, preferredLanguages: Locale.preferredLanguages)
        await Self.registerSystemFonts(language: language)
        configureAudioSession(respectSilentMode: configuration.respectSilentMode)

        // Saves go to the game's savedata folder, Mikage's saves folder, so
        // Storage can measure and export them.
        let saveDirectory = gameDirectory.appendingPathComponent(LibraryRepository.savesFolderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)

        // 0 is SILKY_LANGUAGE_AUTOMATIC, the game's first language.
        let languageValue = language?.silkyValue ?? 0
        AppDiagnostics.shared.event("bridge", "silky.open", ["language": String(languageValue)])
        // The session belongs to the thread that opened it, so it opens here
        // on the main thread.
        let session = gameDirectory.path.withCString { game in
            saveDirectory.path.withCString { save in
                var config = SilkyConfig(
                    struct_size: UInt32(MemoryLayout<SilkyConfig>.size),
                    game_dir: game,
                    save_dir: save,
                    language: languageValue)
                return silky_open(&config)
            }
        }
        guard let created = session else {
            let message = String(cString: silky_last_error())
            state = .failed(message)
            await presentation.restorePreviousOrientation()
            AppDiagnostics.shared.endGame()
            throw SilkySessionError.runtime(message)
        }

        let controller = SilkyViewController()
        controller.loadViewIfNeeded()
        let engineWindow = UIWindow(windowScene: scene)
        engineWindow.backgroundColor = .black
        engineWindow.rootViewController = controller
        engineWindow.frame = scene.coordinateSpace.bounds
        engineWindow.isHidden = false
        // Laid out now but kept clear; showEngineWindow fades it in over the
        // launch stage.
        engineWindow.alpha = 0
        engineWindow.layoutIfNeeded()

        var width: UInt32 = 0
        var height: UInt32 = 0
        silky_screen_size(created, &width, &height)
        controller.attach(handle: created, gameSize: CGSize(width: Int(width), height: Int(height)))
        controller.dpad.alpha = CGFloat(configuration.idleOpacity)
        let scale = scene.screen.scale
        guard controller.layoutEngine(scale: scale) else {
            let message = String(cString: silky_last_error())
            silky_close(created)
            engineWindow.isHidden = true
            state = .failed(message)
            await presentation.restorePreviousOrientation()
            AppDiagnostics.shared.endGame()
            throw SilkySessionError.runtime(message)
        }
        handle = created
        self.controller = controller
        self.engineWindow = engineWindow
        controller.onMenuGesture = configuration.threeFingerMenu ? { [weak self] in self?.showMenuOverlay() } : nil
        AppDiagnostics.shared.event("bridge", "silky.created", ["screen": "\(width)x\(height)"])

        let output = SilkyAudioOutput(session: created)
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
            engineName: EngineID.silky.displayName,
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
                // Silky games have no quit confirmation of their own to ask
                // for: Mikage closes the game.
                self?.overlayCoordinator?.hideMenu()
                self?.requestStop()
            },
            onBack: { [weak self] in
                // Silky games hide the text window and go back on a
                // right click.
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
            audio?.pause()
        }

        presentation.showEngineWindow(engineWindow)
        AppDiagnostics.shared.windows("launch.windowsSwitched")
    }

    /// Closing the session writes the game's settings; its saves are the
    /// game's own.
    func requestStop() {
        AppDiagnostics.shared.event("session", "stop.requested")
        guard state == .running || state == .starting else { return }
        state = .stopping
        Task { @MainActor in await finish(success: true, message: nil) }
    }

    /// In the background the game stops: no steps (its clock stands
    /// still) and no sound.
    func setForeground(_ foreground: Bool) {
        AppDiagnostics.shared.event("lifecycle", "foreground.requested", ["active": String(foreground)])
        requestedForeground = foreground
        guard state == .running, handle != nil else { return }
        guard isForeground != foreground else { return }
        isForeground = foreground
        lastStepTime = nil
        if let handle { silky_set_focused(handle, foreground ? 1 : 0) }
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

    func snapshot() -> UIImage? {
        guard let window = engineWindow, !window.bounds.isEmpty else { return nil }
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        return renderer.image { _ in
            UIColor.black.setFill()
            UIRectFill(window.bounds)
            controller?.metalView.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
            overlayCoordinator?.drawScreenshotOverlay(in: window)
        }
    }

    private func finish(success: Bool, message: String?) async {
        AppDiagnostics.shared.event("bridge", "silky.completion", ["success": String(success), "message": message ?? ""])
        guard state == .running || state == .stopping else { return }
        frameDriver.stop()
        metricsTimer?.invalidate()
        metricsTimer = nil
        audio?.stop()
        // The sound output is released after the session is closed.
        let output = audio
        audio = nil
        if let handle {
            controller?.detach()
            silky_close(handle)
        }
        handle = nil
        withExtendedLifetime(output) {}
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
            completion?(.failure(SilkySessionError.stopped(detail)))
        }
    }

    private var isFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    private func step() {
        guard state == .running, isForeground, let handle else { return }
        let now = CACurrentMediaTime()
        let elapsed = lastStepTime.map { min(max(now - $0, 0), 0.2) } ?? (1.0 / 60.0)
        lastStepTime = now
        let status = silky_step(handle, UInt32((elapsed * 1000).rounded()))
        framesThisSecond += 1
        switch status {
        case 0: // SILKY_RUNNING
            controller?.pollInputRequests()
        case 1: // SILKY_ENDED
            state = .stopping
            Task { @MainActor in await finish(success: true, message: nil) }
        default:
            let message = String(cString: silky_last_error())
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
        let drawable = controller?.lastDrawablePixels ?? (0, 0)
        var snapshot = KRKRPerformanceSnapshot(renderer: Self.rendererLabel, elapsedSeconds: elapsedSeconds)
        snapshot.framesPerSecond = Double(frames)
        snapshot.frameTimeMilliseconds = frames > 0 ? 1000.0 / Double(frames) : 0
        snapshot.drawableWidth = Int32(drawable.0)
        snapshot.drawableHeight = Int32(drawable.1)
        snapshot.residentMemoryBytes = resident
        snapshot.showsLayerCompositing = false
        snapshot.gpuMemoryBytes = metalAllocatedBytes()
        snapshot.gameSize = controller?.gameSize ?? .zero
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

    /// PingFang stands in for the fonts games name, Hiragino Sans after it
    /// (first for Japanese). The runtime reads the first face of a file, so
    /// single-face files are registered: the system file when it holds one
    /// face, else a rebuilt copy. Faces are searched in the order
    /// registered, so the first has the glyph style of the language.
    private static func registerSystemFonts(language: GameLanguage?) async {
        let names: [String]
        switch language {
        case .simplifiedChinese: names = ["PingFangSC-Regular", "HiraginoSans-W3"]
        case .traditionalChinese: names = ["PingFangTC-Regular", "HiraginoSans-W3"]
        case .japanese: names = ["HiraginoSans-W3", "PingFangSC-Regular"]
        case .english, nil:
            let main = Locale.preferredLanguages.first.map(SystemFontExport.prefersTraditionalChinese) == true
                ? "PingFangTC-Regular" : "PingFangSC-Regular"
            names = [main, "HiraginoSans-W3"]
        }
        // Rebuilding a face takes a few seconds the first time.
        let files = await Task.detached(priority: .userInitiated) {
            names.map { ($0, SystemFontExport.singleFaceFile($0)) }
        }.value
        silky_clear_fonts()
        for (name, path) in files {
            guard let path else {
                AppDiagnostics.shared.event("bridge", "silky.font", ["name": name, "loaded": "false"])
                continue
            }
            let loaded = path.withCString { silky_register_font($0) }
            AppDiagnostics.shared.event("bridge", "silky.font", ["name": name, "path": path, "loaded": String(loaded == 0)])
        }
    }
}

/// Plays the runtime's mixer: an AVAudioEngine source node pulls it at its
/// own rate (48 kHz stereo) on the audio thread.
final class SilkyAudioOutput {
    private static let chunk = 1024
    private let engine = AVAudioEngine()
    private let audio: OpaquePointer?
    private var node: AVAudioSourceNode?
    /// Interleaved samples from the runtime, split into the node's two
    /// channel buffers. Allocated here, outside the audio thread.
    private let scratch = UnsafeMutablePointer<Float>.allocate(capacity: chunk * 2)

    init(session: OpaquePointer) {
        audio = silky_audio(session)
    }

    deinit {
        engine.stop()
        if let audio { silky_audio_release(audio) }
        scratch.deallocate()
    }

    func start() throws {
        if node == nil, let audio {
            let rate = Double(silky_audio_sample_rate())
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
                    silky_audio_render(audio, scratch, UInt32(n))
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

/// The CAMetalLayer view wgpu draws into. The runtime fits the game into
/// it with black bars and maps touches (in drawable pixels) back.
final class SilkyMetalView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
}

@MainActor
final class SilkyViewController: UIViewController, UIGestureRecognizerDelegate {
    let metalView = SilkyMetalView(frame: .zero)
    /// The arrow keys, shown where the game uses them.
    let dpad = SilkyDPadView(frame: CGRect(x: 0, y: 0, width: 132, height: 132))
    /// Takes typed text where a screen asks for it.
    private let keyInput = SilkyKeyInputView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    private var keyboardShown = false
    var onMenuGesture: (() -> Void)?
    private(set) var lastDrawablePixels: (UInt32, UInt32) = (0, 0)
    private var handle: OpaquePointer?
    private var screenSize = CGSize(width: 1280, height: 720)
    /// The game's own resolution, fitted into the view.
    var gameSize: CGSize { screenSize }
    private var activeTouch: UITouch?
    private var wheelRemainder: CGFloat = 0
    /// Points of two-finger travel per wheel step.
    private let wheelStep: CGFloat = 40

    override func loadView() {
        metalView.backgroundColor = .black
        metalView.isOpaque = true
        metalView.isMultipleTouchEnabled = true
        view = metalView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let menu = UITapGestureRecognizer(target: self, action: #selector(menuGesture))
        menu.numberOfTouchesRequired = 3
        menu.cancelsTouchesInView = false
        menu.delegate = self
        view.addGestureRecognizer(menu)
        // Touch is a left click; a long press stands for the right click
        // games use for their menus.
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(longPress(_:)))
        longPress.minimumPressDuration = 0.5
        longPress.cancelsTouchesInView = true
        longPress.delegate = self
        view.addGestureRecognizer(longPress)
        // Two fingers dragged up and down turn the mouse wheel, which opens
        // and scrolls the backlog: down (pulling earlier text in) is up.
        let wheel = UIPanGestureRecognizer(target: self, action: #selector(wheelPan(_:)))
        wheel.minimumNumberOfTouches = 2
        wheel.maximumNumberOfTouches = 2
        wheel.cancelsTouchesInView = true
        wheel.delegate = self
        view.addGestureRecognizer(wheel)

        dpad.isHidden = true
        dpad.onKey = { [weak self] vk, down in
            guard let handle = self?.handle else { return }
            silky_key(handle, vk, down ? 1 : 0)
        }
        view.addSubview(dpad)
        keyInput.alpha = 0
        keyInput.onText = { [weak self] text in
            guard let handle = self?.handle else { return }
            text.withCString { silky_text(handle, $0) }
        }
        keyInput.onKey = { [weak self] vk, down in
            guard let handle = self?.handle else { return }
            silky_key(handle, vk, down ? 1 : 0)
        }
        view.addSubview(keyInput)
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }

    func drawablePixels(scale: CGFloat) -> (width: UInt32, height: UInt32) {
        let size = view.bounds.size
        return (UInt32(max(1, (size.width * scale).rounded())), UInt32(max(1, (size.height * scale).rounded())))
    }

    func attach(handle: OpaquePointer, gameSize: CGSize) {
        self.handle = handle
        if gameSize.width > 0 && gameSize.height > 0 {
            screenSize = gameSize
        }
        lastDrawablePixels = (0, 0)
    }

    func detach() {
        dpad.releaseAll()
        keyInput.resignFirstResponder()
        keyboardShown = false
        if let handle { silky_detach_surface(handle) }
        handle = nil
    }

    /// The D-pad and the keyboard follow the game's state bits: polled after
    /// each step, acting only when a bit changes.
    func pollInputRequests() {
        guard let handle else { return }
        let state = silky_control_state(handle)
        let wantsArrows = state & (1 << 24) != 0 // SILKY_CONTROL_WANTS_ARROWS
        if dpad.isHidden == wantsArrows {
            dpad.isHidden = !wantsArrows
            if !wantsArrows { dpad.releaseAll() }
        }
        let wantsText = state & (1 << 25) != 0 // SILKY_CONTROL_WANTS_TEXT
        if wantsText != keyboardShown {
            keyboardShown = wantsText
            if wantsText {
                keyInput.becomeFirstResponder()
            } else {
                keyInput.resignFirstResponder()
            }
        }
    }

    /// The D-pad's touches are its own: the game's gestures (the long press
    /// that stands for a right click, the wheel, the menu) skip them.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let touched = touch.view else { return true }
        return !touched.isDescendant(of: dpad)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let insets = view.safeAreaInsets
        dpad.frame = CGRect(
            x: insets.left + 16,
            y: view.bounds.height - insets.bottom - 16 - dpad.bounds.height,
            width: dpad.bounds.width,
            height: dpad.bounds.height
        )
        layoutEngine(scale: view.window?.screen.scale ?? UIScreen.main.scale)
    }

    /// Gives the runtime the view at its current size. False when the
    /// runtime could not draw into it (see silky_last_error).
    @discardableResult
    func layoutEngine(scale: CGFloat) -> Bool {
        guard let handle, view.bounds.width > 0, view.bounds.height > 0 else { return false }
        metalView.contentScaleFactor = scale
        let pixels = drawablePixels(scale: scale)
        guard pixels.width != lastDrawablePixels.0 || pixels.height != lastDrawablePixels.1 else { return true }
        lastDrawablePixels = (pixels.width, pixels.height)
        (metalView.layer as? CAMetalLayer)?.drawableSize = CGSize(width: Int(pixels.width), height: Int(pixels.height))
        let view = Unmanaged.passUnretained(metalView).toOpaque()
        let status = silky_set_surface(handle, view, pixels.width, pixels.height)
        if status != 0 {
            AppDiagnostics.shared.event("bridge", "silky.surfaceFailed", ["error": String(cString: silky_last_error())])
        }
        return status == 0
    }

    /// The game menu's and quick actions' commands: the runtime runs each
    /// and says whether the game could do it now.
    func runCommand(_ command: GameCommand) -> Bool {
        guard let handle else { return false }
        return silky_command(handle, command.rawValue) != 0
    }

    /// The runtime's mode and availability bits; the bits above 16 are
    /// the session's own.
    func controlState() -> UInt32 {
        guard let handle else { return 0 }
        return silky_control_state(handle) & 0xFFFF
    }

    /// Ctrl held, which Silky games read as skip.
    func setControlSkip(_ held: Bool) -> Bool {
        guard let handle else { return false }
        silky_key(handle, 0x11, held ? 1 : 0)
        return true
    }

    /// The trackpad cursor, from a point in this view.
    func sendPointer(_ phase: PointerPhase, at point: CGPoint) -> Bool {
        guard let handle else { return false }
        let pixel = pixels(point)
        silky_pointer(handle, phase.rawValue, pixel.x, pixel.y)
        return true
    }

    func sendSecondaryClickAtCenter() {
        secondaryClick(at: CGPoint(x: view.bounds.midX, y: view.bounds.midY))
    }

    private func secondaryClick(at point: CGPoint) {
        guard let handle else { return }
        let pixel = pixels(point)
        silky_pointer(handle, PointerPhase.secondaryDown.rawValue, pixel.x, pixel.y)
        silky_pointer(handle, PointerPhase.secondaryUp.rawValue, pixel.x, pixel.y)
    }

    private func pixels(_ point: CGPoint) -> (x: Float, y: Float) {
        let scale = metalView.contentScaleFactor
        return (Float(point.x * scale), Float(point.y * scale))
    }

    private func send(_ phase: PointerPhase, _ touch: UITouch) {
        guard let handle else { return }
        let pixel = pixels(touch.location(in: view))
        silky_pointer(handle, phase.rawValue, pixel.x, pixel.y)
    }

    /// Lets go of the left button away from the game, so a touch that
    /// turned into a gesture clicks nothing.
    private func cancelActiveTouch() {
        guard activeTouch != nil, let handle else { return }
        activeTouch = nil
        silky_pointer(handle, PointerPhase.move.rawValue, -100_000, -100_000)
        silky_pointer(handle, PointerPhase.up.rawValue, -100_000, -100_000)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // One finger plays; more fingers are the wheel or the menu gesture.
        // A finger holding an arrow on the D-pad is not one of them.
        let fingers = event?.allTouches?.filter { !($0.view?.isDescendant(of: dpad) ?? false) }.count ?? 1
        guard fingers == 1 else {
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
            silky_wheel(handle, Int32(steps))
        default:
            wheelRemainder = 0
        }
    }
}

/// A small four-way pad for the screens that use the arrow keys. A touch
/// holds the key down and repeats it as a desktop keyboard would; it takes
/// its touches for itself, so they never reach the game's touch handling.
@MainActor
final class SilkyDPadView: UIView {
    /// Windows virtual-key code, down (true) or up.
    var onKey: ((Int32, Bool) -> Void)?
    private static let side: CGFloat = 44
    private static let firstRepeat: TimeInterval = 0.35
    private static let repeatInterval: TimeInterval = 0.12
    private var held: Set<Int32> = []
    private var timers: [Int32: Timer] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        let side = Self.side
        // VK_LEFT, VK_UP, VK_RIGHT, VK_DOWN in a plus shape.
        let arrows: [(vk: Int32, symbol: String, column: CGFloat, row: CGFloat)] = [
            (0x25, "chevron.left", 0, 1), (0x26, "chevron.up", 1, 0),
            (0x27, "chevron.right", 2, 1), (0x28, "chevron.down", 1, 2),
        ]
        for arrow in arrows {
            let button = UIButton(type: .custom)
            button.frame = CGRect(x: arrow.column * side, y: arrow.row * side, width: side, height: side)
            button.tag = Int(arrow.vk)
            button.setImage(UIImage(systemName: arrow.symbol), for: .normal)
            button.tintColor = .white
            button.backgroundColor = UIColor.black.withAlphaComponent(0.55)
            button.layer.cornerRadius = 10
            button.accessibilityLabel = arrow.symbol
            button.addTarget(self, action: #selector(down(_:)), for: .touchDown)
            button.addTarget(self, action: #selector(up(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
            addSubview(button)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func down(_ button: UIButton) {
        press(Int32(button.tag))
    }

    @objc private func up(_ button: UIButton) {
        release(Int32(button.tag))
    }

    private func press(_ vk: Int32) {
        guard !held.contains(vk) else { return }
        held.insert(vk)
        onKey?(vk, true)
        // Desktop key repeat: a wait, then a steady rate while held.
        startTimer(vk, interval: Self.firstRepeat, repeats: false) { [weak self] in self?.beginRepeating(vk) }
    }

    private func release(_ vk: Int32) {
        timers.removeValue(forKey: vk)?.invalidate()
        guard held.remove(vk) != nil else { return }
        onKey?(vk, false)
    }

    /// Lets go of every arrow, as when the pad hides under a finger or the
    /// session ends. Also stops the repeat timers.
    func releaseAll() {
        for vk in Array(held) { release(vk) }
    }

    private func beginRepeating(_ vk: Int32) {
        // A timer that fired just before the release finds the key up.
        guard held.contains(vk) else { return }
        onKey?(vk, true)
        startTimer(vk, interval: Self.repeatInterval, repeats: true) { [weak self] in self?.repeatKey(vk) }
    }

    private func repeatKey(_ vk: Int32) {
        guard held.contains(vk) else { return }
        onKey?(vk, true)
    }

    private func startTimer(_ vk: Int32, interval: TimeInterval, repeats: Bool, _ action: @escaping @MainActor () -> Void) {
        timers.removeValue(forKey: vk)?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: repeats) { _ in
            Task { @MainActor in action() }
        }
        RunLoop.main.add(timer, forMode: .common)
        timers[vk] = timer
    }

    // Touches in the gaps of the plus belong to the pad too.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {}
}

/// An invisible view that takes the keyboard for the game's text screens
/// (the name entry): typed text goes to the runtime, Return and Delete as
/// the keys they are.
@MainActor
final class SilkyKeyInputView: UIView, UIKeyInput {
    var onText: ((String) -> Void)?
    /// Windows virtual-key code, down (true) or up.
    var onKey: ((Int32, Bool) -> Void)?

    // The game checks what it was typed; the keyboard must not change it.
    var autocorrectionType: UITextAutocorrectionType = .no
    var spellCheckingType: UITextSpellCheckingType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no

    override var canBecomeFirstResponder: Bool { true }

    /// Always true: the keyboard sends Delete only for a field with text.
    var hasText: Bool { true }

    func insertText(_ text: String) {
        if text == "\n" {
            onKey?(0x0D, true)
            onKey?(0x0D, false)
        } else {
            onText?(text)
        }
    }

    func deleteBackward() {
        onKey?(0x08, true)
        onKey?(0x08, false)
    }
}
