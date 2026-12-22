// SPDX-License-Identifier: GPL-3.0-or-later
import AVFAudio
import AVFoundation
import Foundation
import QuartzCore
import UIKit
import VNCore
import ArtemisRuntime

enum ArtemisSessionError: LocalizedError {
    case runtime(String)
    case stopped(String)

    var errorDescription: String? {
        switch self {
        case .runtime(let message):
            return message.isEmpty ? String(localized: "Artemis failed to start.") : String(localized: "Artemis failed to start: \(message)")
        case .stopped(let message):
            return message.isEmpty ? String(localized: "Artemis stopped.") : String(localized: "Artemis stopped: \(message)")
        }
    }
}

/// Runs Artemis games with MikageArt3m1s (ArtemisRuntime), through its C
/// interface (mikage_artemis.h). The runtime draws into the CAMetalLayer of
/// a view, so the session gives it its own landscape window and steps it
/// from a display link, and it has no audio output of its own: the session
/// pulls its mixer from an AVAudioEngine source node. The orientation,
/// lifecycle and menu overlay are the SDL engines'.
@MainActor
final class NativeArtemisSession: NSObject, KRKRSession {
    private static let rendererLabel = "Artemis"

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
    private var controller: ArtemisViewController?
    private var handle: OpaquePointer?
    private var audio: ArtemisAudioOutput?
    private var metricsTimer: Timer?
    private var overlayCoordinator: KRKROverlayCoordinator?
    private weak var dialog: UIAlertController?
    private var isForeground = true
    private var requestedForeground = true
    private var elapsedSeconds = 0
    private var performanceEnabled = false
    private var framesThisSecond = 0
    private var lastStepTime: CFTimeInterval?
    private let threadCPU = ThreadCPUSampler()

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
        AppDiagnostics.shared.beginGame(["engine": EngineID.artemis.rawValue,
                                         "folder": configuration.gameDirectory.lastPathComponent,
                                         "performanceHUD": String(configuration.performance),
                                         "floatingButton": String(configuration.floatingButton),
                                         "threeFingerMenu": String(configuration.threeFingerMenu),
                                         "respectSilentMode": String(configuration.respectSilentMode)])
        AppDiagnostics.shared.windows("launch.hostWindow")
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
        // Stopped while the fonts were prepared: finish() has it from here.
        guard state == .starting else { return }
        configureAudioSession(respectSilentMode: configuration.respectSilentMode)

        // Saves stay in the game's own savedata folder, Mikage's saves
        // folder, so Storage can measure, export and keep them.
        let saveDirectory = gameDirectory.appendingPathComponent(LibraryRepository.savesFolderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)

        AppDiagnostics.shared.event("bridge", "artemis.open")
        // The session belongs to the thread that opened it, so it opens here
        // on the main thread.
        let session = gameDirectory.path.withCString { game in
            saveDirectory.path.withCString { save in
                var config = ArtemisConfig(
                    struct_size: UInt32(MemoryLayout<ArtemisConfig>.size),
                    game_dir: game,
                    save_dir: save,
                    platform: nil)
                return artemis_open(&config)
            }
        }
        guard let created = session else {
            let message = String(cString: artemis_last_error())
            state = .failed(message)
            await presentation.restorePreviousOrientation()
            AppDiagnostics.shared.endGame()
            throw ArtemisSessionError.runtime(message)
        }

        let controller = ArtemisViewController()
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
        artemis_screen_size(created, &width, &height)
        controller.attach(handle: created, gameSize: CGSize(width: Int(width), height: Int(height)))
        let scale = scene.screen.scale
        guard controller.layoutEngine(scale: scale) else {
            let message = String(cString: artemis_last_error())
            controller.detach()
            artemis_close(created)
            engineWindow.isHidden = true
            state = .failed(message)
            await presentation.restorePreviousOrientation()
            AppDiagnostics.shared.endGame()
            throw ArtemisSessionError.runtime(message)
        }
        handle = created
        self.controller = controller
        self.engineWindow = engineWindow
        controller.onMenuGesture = configuration.threeFingerMenu ? { [weak self] in self?.showMenuOverlay() } : nil
        AppDiagnostics.shared.event("bridge", "artemis.created", [
            "screen": "\(width)x\(height)", "platform": String(cString: artemis_platform(created))
        ])

        let output = ArtemisAudioOutput(session: created)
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
            engineName: EngineID.artemis.displayName,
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
                // Artemis saves as it goes, so leaving the game simply ends it.
                self?.overlayCoordinator?.hideMenu()
                self?.requestStop()
            },
            onBack: { [weak self] in
                // Artemis games close menus and step back on a right click.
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
            artemis_set_focused(created, 0)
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
    /// still) and no sound.
    func setForeground(_ foreground: Bool) {
        AppDiagnostics.shared.event("lifecycle", "foreground.requested", ["active": String(foreground)])
        requestedForeground = foreground
        guard state == .running, handle != nil else { return }
        guard isForeground != foreground else { return }
        isForeground = foreground
        lastStepTime = nil
        if let handle { artemis_set_focused(handle, foreground ? 1 : 0) }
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
        guard let window = engineWindow, !window.bounds.isEmpty,
              let controller, let image = controller.capture() else { return nil }
        let rect = controller.metalView.convert(controller.metalView.bounds, to: window)
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        return renderer.image { _ in
            UIColor.black.setFill()
            UIRectFill(window.bounds)
            UIImage(cgImage: image).draw(in: rect)
            overlayCoordinator?.drawScreenshotOverlay(in: window)
        }
    }

    private func finish(success: Bool, message: String?) async {
        AppDiagnostics.shared.event("bridge", "artemis.completion", ["success": String(success), "message": message ?? ""])
        guard state == .running || state == .stopping else { return }
        frameDriver.stop()
        metricsTimer?.invalidate()
        metricsTimer = nil
        dialog?.dismiss(animated: false)
        dialog = nil
        overlayCoordinator?.remove()
        overlayCoordinator = nil
        if let handle {
            controller?.detach()
            artemis_close(handle)
        }
        handle = nil
        // The mixer's handle is released after the session is closed.
        audio?.stop()
        audio = nil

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
            completion?(.failure(ArtemisSessionError.stopped(detail)))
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
        let status = artemis_step(handle, UInt32((elapsed * 1000).rounded()))
        framesThisSecond += 1
        switch status {
        case 0: // ARTEMIS_RUNNING
            drainEvents(handle)
        case 1: // ARTEMIS_ENDED
            drainEvents(handle)
            state = .stopping
            Task { @MainActor in await finish(success: true, message: nil) }
        default:
            let message = String(cString: artemis_last_error())
            state = .stopping
            Task { @MainActor in await finish(success: false, message: message) }
        }
    }

    /// What the game asks of the app since the last step.
    private func drainEvents(_ handle: OpaquePointer) {
        var event = ArtemisEvent()
        event.struct_size = UInt32(MemoryLayout<ArtemisEvent>.size)
        while artemis_next_event(handle, &event) != 0 {
            // The strings are only valid until the next call.
            let text = event.text.map { String(cString: $0) } ?? ""
            switch event.kind {
            case 1: // ARTEMIS_EVENT_DIALOG
                presentDialog(
                    title: event.title.map { String(cString: $0) } ?? "",
                    message: text,
                    value: event.value.map { String(cString: $0) } ?? "",
                    hasCancel: event.has_cancel != 0,
                    hasTextField: event.has_text_field != 0,
                    maxLength: Int(event.max_length))
            case 2: // ARTEMIS_EVENT_CAPTION
                AppDiagnostics.shared.event("bridge", "artemis.caption", ["text": text])
            case 3: // ARTEMIS_EVENT_OPEN_URL
                if let url = URL(string: text), let scheme = url.scheme?.lowercased(),
                   scheme == "http" || scheme == "https" {
                    UIApplication.shared.open(url, options: [:], completionHandler: nil)
                } else {
                    AppDiagnostics.shared.event("bridge", "artemis.url.blocked", ["url": text])
                }
            case 4: // ARTEMIS_EVENT_CLIPBOARD
                UIPasteboard.general.string = text
            default: // ARTEMIS_EVENT_VIBRATE is ignored.
                break
            }
        }
    }

    /// The game's own message box or text input. It waits for the answer
    /// while it keeps being stepped.
    private func presentDialog(title: String, message: String, value: String,
                               hasCancel: Bool, hasTextField: Bool, maxLength: Int) {
        if let shown = dialog {
            // A newer question replaces the one on screen.
            dialog = nil
            shown.dismiss(animated: false) { [weak self] in
                self?.presentDialog(title: title, message: message, value: value,
                                    hasCancel: hasCancel, hasTextField: hasTextField, maxLength: maxLength)
            }
            return
        }
        guard state == .running, let handle else { return }
        var top = engineWindow?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed {
            top = next
        }
        guard let presenter = top, presenter.viewIfLoaded?.window != nil,
              presenter.presentedViewController == nil, !(presenter is UIAlertController) else {
            // A plain message counts as read, a question as cancelled.
            AppDiagnostics.shared.event("bridge", "artemis.dialog.notPresented")
            artemis_answer_dialog(handle, hasCancel || hasTextField ? 0 : 1, "")
            return
        }
        let alert = UIAlertController(title: title.isEmpty ? nil : title,
                                      message: message.isEmpty ? nil : message,
                                      preferredStyle: .alert)
        var field: UITextField?
        if hasTextField {
            alert.addTextField { textField in
                textField.text = value
                if maxLength > 0 {
                    textField.addAction(UIAction { [weak textField] _ in
                        // Marked text is still being composed by the input method.
                        guard let textField, textField.markedTextRange == nil,
                              let text = textField.text, text.count > maxLength else { return }
                        textField.text = String(text.prefix(maxLength))
                    }, for: .editingChanged)
                }
                field = textField
            }
        }
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { [weak self] _ in
            var text = field?.text ?? ""
            if maxLength > 0 { text = String(text.prefix(maxLength)) }
            self?.answerDialog(accepted: true, text: text)
        })
        if hasCancel {
            alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { [weak self] _ in
                self?.answerDialog(accepted: false, text: "")
            })
        }
        dialog = alert
        presenter.present(alert, animated: true)
    }

    private func answerDialog(accepted: Bool, text: String) {
        dialog = nil
        guard let handle else { return }
        artemis_answer_dialog(handle, accepted ? 1 : 0, text)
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
        let diagnosticsEnabled = AppDiagnostics.shared.isEnabled
        let cpuSample = performanceEnabled || diagnosticsEnabled ? threadCPU.sample() : nil
        if diagnosticsEnabled {
            if let cpuSample {
                AppDiagnostics.shared.event("session", "threadCPU", [
                    "processCPUPercent": String(format: "%.1f", cpuSample.processPercent),
                    "threadCount": String(cpuSample.threadCount),
                    "threads": cpuSample.summary(limit: 16),
                    "foreground": String(isForeground),
                    "thermalState": String(ProcessInfo.processInfo.thermalState.rawValue)
                ])
            }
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
        snapshot.processCPUPercent = cpuSample?.processPercent ?? -1
        snapshot.busiestThreads = Array(cpuSample?.groups.prefix(2) ?? [])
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

    /// Games name fonts iOS doesn't have; PingFang (Traditional on
    /// Traditional Chinese devices) stands in for them and draws characters
    /// the game's own font lacks, then Hiragino Sans. The runtime takes
    /// files with a single face.
    private static func registerSystemFonts() async {
        let main = Locale.preferredLanguages.first.map(SystemFontExport.prefersTraditionalChinese) == true
            ? "PingFangTC-Regular" : "PingFangSC-Regular"
        let names = [main, "HiraginoSans-W3"]
        // Rebuilding a face takes a few seconds the first time.
        let files = await Task.detached(priority: .userInitiated) {
            names.map { ($0, SystemFontExport.singleFaceFile($0)) }
        }.value
        artemis_clear_fonts()
        for (name, file) in files {
            guard let path = file else { continue }
            let loaded = path.withCString { artemis_register_font($0) }
            AppDiagnostics.shared.event("bridge", "artemis.font", ["name": name, "path": path, "loaded": String(loaded != 0)])
        }
    }
}

/// Plays the runtime's mixer: an AVAudioEngine source node pulls it at its
/// own rate (stereo) on the audio thread.
final class ArtemisAudioOutput {
    private static let chunk = 1024
    private let engine = AVAudioEngine()
    private let audio: OpaquePointer?
    private var node: AVAudioSourceNode?
    /// Interleaved samples from the runtime, split into the node's two
    /// channel buffers. Allocated here, outside the audio thread.
    private let scratch = UnsafeMutablePointer<Float>.allocate(capacity: chunk * 2)

    init(session: OpaquePointer) {
        audio = artemis_audio(session)
    }

    deinit {
        engine.stop()
        if let audio { artemis_audio_release(audio) }
        scratch.deallocate()
    }

    func start() throws {
        if node == nil, let audio {
            let rate = Double(artemis_audio_sample_rate())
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
                    artemis_audio_render(audio, scratch, UInt32(n))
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

/// The CAMetalLayer view the runtime draws into. The picture fills its
/// layer, so the view has the game's aspect ratio.
final class ArtemisMetalView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
}

/// A black view with the game's picture fitted into it. Touches come in the
/// view's points and go to the runtime in game pixels.
@MainActor
final class ArtemisViewController: UIViewController {
    let metalView = ArtemisMetalView(frame: .zero)
    var onMenuGesture: (() -> Void)?
    private(set) var lastDrawablePixels: (UInt32, UInt32) = (0, 0)
    private var handle: OpaquePointer?
    private var screenSize = CGSize(width: 1280, height: 720)
    /// The game's own resolution.
    var gameSize: CGSize { screenSize }
    private var activeTouch: UITouch?
    /// Buttons the trackpad cursor pressed on the picture.
    private var cursorPresses: Set<Int32> = []
    private var wheelRemainder: CGFloat = 0
    /// Points of two-finger travel per wheel step.
    private let wheelStep: CGFloat = 40
    /// Where a cancelled press is released, well outside the picture.
    private static let outside: Float = -10_000

    override func loadView() {
        let root = UIView(frame: .zero)
        root.backgroundColor = .black
        root.isOpaque = true
        root.isMultipleTouchEnabled = true
        metalView.backgroundColor = .black
        metalView.isOpaque = true
        metalView.isUserInteractionEnabled = false
        root.addSubview(metalView)
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let menu = UITapGestureRecognizer(target: self, action: #selector(menuGesture))
        menu.numberOfTouchesRequired = 3
        menu.cancelsTouchesInView = false
        view.addGestureRecognizer(menu)
        // Touch is a left click; a long press stands for the right click
        // games use for their menus.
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
        lastDrawablePixels = (0, 0)
    }

    func detach() {
        if let handle { artemis_detach_surface(handle) }
        handle = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutEngine(scale: view.window?.screen.scale ?? UIScreen.main.scale)
    }

    /// Fits the picture into the view on whole pixels and gives the runtime
    /// its layer. False when the runtime could not draw into it (see
    /// artemis_last_error).
    @discardableResult
    func layoutEngine(scale: CGFloat) -> Bool {
        guard let handle, view.bounds.width > 0, view.bounds.height > 0 else { return false }
        let availableWidth = max(1, (view.bounds.width * scale).rounded())
        let availableHeight = max(1, (view.bounds.height * scale).rounded())
        let fit = min(availableWidth / screenSize.width, availableHeight / screenSize.height)
        let width = max(1, min(availableWidth, (screenSize.width * fit).rounded()))
        let height = max(1, min(availableHeight, (screenSize.height * fit).rounded()))
        let x = ((availableWidth - width) / 2).rounded(.down)
        let y = ((availableHeight - height) / 2).rounded(.down)
        metalView.contentScaleFactor = scale
        metalView.frame = CGRect(x: x / scale, y: y / scale, width: width / scale, height: height / scale)
        let pixels = (UInt32(width), UInt32(height))
        guard pixels.0 != lastDrawablePixels.0 || pixels.1 != lastDrawablePixels.1 else { return true }
        lastDrawablePixels = pixels
        (metalView.layer as? CAMetalLayer)?.drawableSize = CGSize(width: width, height: height)
        let layer = Unmanaged.passUnretained(metalView.layer).toOpaque()
        let status = artemis_set_surface(handle, layer, pixels.0, pixels.1)
        if status != 0 {
            AppDiagnostics.shared.event("bridge", "artemis.surfaceFailed", ["error": String(cString: artemis_last_error())])
        }
        return status == 0
    }

    /// The game's picture at its own resolution.
    func capture() -> CGImage? {
        guard let handle else { return nil }
        let width = Int(screenSize.width)
        let height = Int(screenSize.height)
        var pixels = Data(count: width * height * 4)
        let written = pixels.withUnsafeMutableBytes { buffer -> UInt64 in
            guard let base = buffer.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return artemis_capture(handle, base, UInt64(buffer.count))
        }
        guard written > 0, let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(
            width: width, height: height,
            bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
                .union(.byteOrder32Big),
            provider: provider, decode: nil, shouldInterpolate: true,
            intent: .defaultIntent)
    }

    /// The game menu's and quick actions' commands.
    func runCommand(_ command: GameCommand) -> Bool {
        guard let handle else { return false }
        return artemis_run_command(handle, command.rawValue) != 0
    }

    func controlState() -> UInt32 {
        guard let handle else { return 0 }
        return artemis_controls(handle)
    }

    /// Ctrl held, which Artemis games read as skip.
    func setControlSkip(_ held: Bool) -> Bool {
        guard let handle else { return false }
        artemis_key(handle, 0x11, held ? 1 : 0)
        return true
    }

    /// The trackpad cursor, from a point in this view. A press outside the
    /// picture is ignored, and so is its release.
    func sendPointer(_ phase: PointerPhase, at point: CGPoint) -> Bool {
        guard handle != nil else { return false }
        switch phase {
        case .move:
            break
        case .down, .secondaryDown:
            guard onPicture(point) else { return false }
            cursorPresses.insert(phase.rawValue)
        case .up:
            guard cursorPresses.remove(PointerPhase.down.rawValue) != nil else { return false }
        case .secondaryUp:
            guard cursorPresses.remove(PointerPhase.secondaryDown.rawValue) != nil else { return false }
        }
        pointer(phase, gamePoint(point))
        return true
    }

    func sendSecondaryClickAtCenter() {
        secondaryClick((Float(screenSize.width / 2), Float(screenSize.height / 2)))
    }

    private func secondaryClick(_ pixel: (x: Float, y: Float)) {
        pointer(.secondaryDown, pixel)
        pointer(.secondaryUp, pixel)
    }

    private func onPicture(_ point: CGPoint) -> Bool {
        metalView.frame.contains(point)
    }

    /// A point of this view in game pixels, kept on the picture.
    private func gamePoint(_ point: CGPoint) -> (x: Float, y: Float) {
        let picture = metalView.frame
        guard picture.width > 0, picture.height > 0 else { return (0, 0) }
        let x = (point.x - picture.minX) / picture.width * screenSize.width
        let y = (point.y - picture.minY) / picture.height * screenSize.height
        return (Float(min(max(x, 0), screenSize.width - 1)), Float(min(max(y, 0), screenSize.height - 1)))
    }

    /// PointerPhase has the values of ARTEMIS_POINTER_*.
    private func pointer(_ phase: PointerPhase, _ pixel: (x: Float, y: Float)) {
        guard let handle else { return }
        artemis_pointer(handle, phase.rawValue, pixel.x, pixel.y)
    }

    /// A finger (ARTEMIS_TOUCH_*), sent besides the pointer.
    private func finger(_ phase: Int32, _ pixel: (x: Float, y: Float)) {
        guard let handle else { return }
        artemis_touch(handle, 1, phase, pixel.x, pixel.y)
    }

    /// Lets go of the left button away from the game, so a touch that
    /// turned into a gesture clicks nothing.
    private func cancelActiveTouch() {
        guard activeTouch != nil else { return }
        activeTouch = nil
        let away = (x: Self.outside, y: Self.outside)
        pointer(.move, away)
        pointer(.up, away)
        finger(2, away) // ARTEMIS_TOUCH_UP
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // One finger plays; more fingers are the wheel or the menu gesture.
        guard (event?.allTouches?.count ?? 1) == 1 else {
            cancelActiveTouch()
            return
        }
        guard activeTouch == nil, let touch = touches.first else { return }
        let point = touch.location(in: view)
        guard onPicture(point) else { return }
        activeTouch = touch
        let pixel = gamePoint(point)
        pointer(.move, pixel)
        pointer(.down, pixel)
        finger(0, pixel) // ARTEMIS_TOUCH_DOWN
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        let pixel = gamePoint(touch.location(in: view))
        pointer(.move, pixel)
        finger(1, pixel) // ARTEMIS_TOUCH_MOVE
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        activeTouch = nil
        let pixel = gamePoint(touch.location(in: view))
        pointer(.up, pixel)
        finger(2, pixel) // ARTEMIS_TOUCH_UP
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        cancelActiveTouch()
    }

    @objc private func menuGesture() {
        onMenuGesture?()
    }

    @objc private func longPress(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        cancelActiveTouch()
        let point = recognizer.location(in: view)
        guard onPicture(point) else { return }
        secondaryClick(gamePoint(point))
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
            artemis_wheel(handle, Int32(steps))
        default:
            wheelRemainder = 0
        }
    }
}
