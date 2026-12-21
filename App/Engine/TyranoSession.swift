// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import UIKit
import WebKit
import AVFoundation
import VNCore

enum TyranoSessionError: LocalizedError {
    case prepare(String)
    case missingBridge
    case reloaded
    case keepsStopping

    var errorDescription: String? {
        switch self {
        case .prepare(let message):
            return message.isEmpty
                ? String(localized: "Couldn’t open the TyranoScript game.")
                : String(localized: "Couldn’t open the TyranoScript game: \(message)")
        case .missingBridge:
            return String(localized: "Mikage’s TyranoScript bridge is missing from the app.")
        case .reloaded:
            return String(localized: "The game’s page stopped and was reloaded.")
        case .keepsStopping:
            return String(localized: "The game’s page keeps stopping, so the game was closed. Your saves are kept.")
        }
    }
}

/// Passes the page's messages on to the session without the web view's
/// content controller keeping the session alive.
@MainActor
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: NativeTyranoSession?

    init(_ target: NativeTyranoSession) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.handleScriptMessage(message.body)
    }
}

/// Landscape only, no status bar or home indicator, like the SDL engines'
/// windows. The web view fills it; the overlay goes on top.
final class TyranoViewController: UIViewController {
    var onMenuGesture: (() -> Void)?

    override func loadView() {
        let root = UIView()
        root.backgroundColor = .black
        root.isMultipleTouchEnabled = true
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let menu = UITapGestureRecognizer(target: self, action: #selector(menuGesture))
        menu.numberOfTouchesRequired = 3
        menu.cancelsTouchesInView = false
        view.addGestureRecognizer(menu)
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }

    @objc private func menuGesture() {
        onMenuGesture?()
    }
}

/// Runs a TyranoScript game in a WebKit view, in its own landscape window.
/// The game's own engine (its tyrano folder) runs the story; Mikage serves its
/// files through `TyranoSchemeHandler`, keeps its saves in the game's
/// savedata folder and drives the in-game menu through the page's bridge
/// script. The page is asynchronous, so the overlay's controls answer from
/// the page's status as last read, twice a second.
@MainActor
final class NativeTyranoSession: NSObject, KRKRSession {
    private static let rendererLabel = "WebKit"
    private static let messageHandlerName = "mikage"

    private(set) var state: KRKRSessionState = .idle {
        didSet {
            AppDiagnostics.shared.event("session", "state.changed", ["from": String(describing: oldValue), "to": String(describing: state)])
        }
    }
    var onFinished: ((Result<Void, Error>) -> Void)?
    var onWarning: ((Error) -> Void)?
    var onReturningToLibrary: (() -> Void)?
    var onMarkFinished: (() -> Void)?

    /// What the page last said about itself.
    private struct PageStatus {
        var controls: UInt32 = 0
        var fps = 0.0
        var size: CGSize?
        var ready = false
    }

    /// The game's files, unpacked and read off the main thread.
    private struct PreparedGame: Sendable {
        var webRoot: URL
        var config: TyranoConfig
        var entryPage: String
        var saves: [String: String]
    }

    private let presentation = SDLHostPresentation()
    private var lifecycleObserver: SDLHostLifecycleObserver?
    private var engineWindow: UIWindow?
    private var viewController: TyranoViewController?
    private var webView: WKWebView?
    private var schemeHandler: TyranoSchemeHandler?
    private var saveStore: TyranoSaveStore?
    private var messageProxy: WeakScriptMessageHandler?
    private var metricsTimer: Timer?
    private var statusTimer: Timer?
    private var overlayCoordinator: KRKROverlayCoordinator?
    private var isForeground = true
    private var requestedForeground = true
    private var elapsedSeconds = 0
    private var performanceEnabled = false
    private var configuredSize: CGSize?
    private var status = PageStatus()
    private var statusRequestedAt: Date?
    private var describeText = ""
    private var loggedReady = false
    private var cancelPanel: (() -> Void)?
    /// The scripts every load of the page starts with (saves, bridge).
    private var bridgeSource = ""
    /// The page's last resume snapshot (a quick save without thumbnail), kept
    /// in memory to bring the player back after the page's process died.
    private var resumeSnapshot: String?
    private var terminations: [Date] = []
    private var noticeLabel: UILabel?
    private let threadCPU = ThreadCPUSampler()

    override init() {
        super.init()
        lifecycleObserver = SDLHostLifecycleObserver { [weak self] active in
            self?.setForeground(active)
        }
    }

    // MARK: - Start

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
        guard let bridgeURL = Bundle.main.url(forResource: "MikageTyranoBridge", withExtension: "js"),
              let bridgeSource = try? String(contentsOf: bridgeURL, encoding: .utf8),
              let patchURL = Bundle.main.url(forResource: "MikageTyranoLibsPatch", withExtension: "js"),
              let patchSource = try? String(contentsOf: patchURL, encoding: .utf8) else {
            AppDiagnostics.shared.event("bridge", "tyrano.scripts.missing")
            throw TyranoSessionError.missingBridge
        }

        AppDiagnostics.shared.beginGame(["engine": EngineID.tyrano.rawValue,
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
            AppDiagnostics.shared.endGame()
            throw error
        }

        state = .starting
        configureAudioSession(respectSilentMode: configuration.respectSilentMode)

        // The game's storage lives in the game's own savedata folder, so
        // Storage can measure, export and keep it. An app.asar or zip is
        // unpacked here the first time, which can take a while.
        let saveFolder = gameDirectory
            .appendingPathComponent(LibraryRepository.savesFolderName, isDirectory: true)
            .appendingPathComponent("tyrano", isDirectory: true)
        let store = TyranoSaveStore(folder: saveFolder)
        let prepared: PreparedGame
        do {
            prepared = try await Task.detached(priority: .userInitiated) { () throws -> PreparedGame in
                try store.prepareFolder()
                let webRoot = try TyranoGame.prepare(gameDirectory: gameDirectory)
                let config = TyranoGame.config(webRoot: webRoot)
                guard let entry = TyranoGame.entryPage(webRoot: webRoot) else {
                    throw TyranoSessionError.prepare(String(localized: "The game has no HTML page."))
                }
                let saves = try TyranoSaveStore.load(from: saveFolder)
                return PreparedGame(webRoot: webRoot, config: config, entryPage: entry, saves: saves)
            }.value
        } catch {
            let message = error.localizedDescription
            state = .failed(message)
            await presentation.restorePreviousOrientation()
            AppDiagnostics.shared.endGame()
            if case TyranoSessionError.prepare = error { throw error }
            throw TyranoSessionError.prepare(message)
        }
        var components = URLComponents()
        components.scheme = TyranoSchemeHandler.scheme
        components.host = TyranoSchemeHandler.host
        components.path = "/" + prepared.entryPage
        guard let pageURL = components.url else {
            let message = String(localized: "The game’s page name can’t be opened.")
            state = .failed(message)
            await presentation.restorePreviousOrientation()
            AppDiagnostics.shared.endGame()
            throw TyranoSessionError.prepare(message)
        }
        AppDiagnostics.shared.event("bridge", "tyrano.prepared", [
            "entry": prepared.entryPage,
            "size": "\(prepared.config.width ?? 0)x\(prepared.config.height ?? 0)",
            "saves": String(prepared.saves.count)
        ])

        let controller = TyranoViewController()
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
        controller.onMenuGesture = configuration.threeFingerMenu ? { [weak self] in self?.showMenuOverlay() } : nil

        let handler = TyranoSchemeHandler(webRoot: prepared.webRoot, libsPatch: patchSource)
        let proxy = WeakScriptMessageHandler(self)
        let webConfiguration = WKWebViewConfiguration()
        webConfiguration.setURLSchemeHandler(handler, forURLScheme: TyranoSchemeHandler.scheme)
        webConfiguration.mediaTypesRequiringUserActionForPlayback = []
        webConfiguration.allowsInlineMediaPlayback = true
        webConfiguration.allowsPictureInPictureMediaPlayback = false
        webConfiguration.allowsAirPlayForMediaPlayback = false
        webConfiguration.suppressesIncrementalRendering = false
        webConfiguration.applicationNameForUserAgent = "Mikage"
        // Saves go through the bridge to the savedata folder; nothing else
        // should persist.
        webConfiguration.websiteDataStore = .nonPersistent()
        webConfiguration.preferences.javaScriptCanOpenWindowsAutomatically = false
        webConfiguration.defaultWebpagePreferences.allowsContentJavaScript = true
        let content = webConfiguration.userContentController
        self.bridgeSource = bridgeSource
        resumeSnapshot = nil
        terminations = []
        installUserScripts(content, saves: prepared.saves, resume: nil)
        content.add(proxy, name: Self.messageHandlerName)

        let web = WKWebView(frame: controller.view.bounds, configuration: webConfiguration)
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.backgroundColor = .black
        web.scrollView.isScrollEnabled = false
        web.scrollView.bounces = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.pinchGestureRecognizer?.isEnabled = false
        web.allowsBackForwardNavigationGestures = false
        web.allowsLinkPreview = false
        if #available(iOS 16.4, *) {
            // Lets players debug a game with Safari's Web Inspector.
            web.isInspectable = true
        }
        web.navigationDelegate = self
        web.uiDelegate = self
        controller.view.addSubview(web)

        self.viewController = controller
        self.engineWindow = engineWindow
        self.webView = web
        self.schemeHandler = handler
        self.saveStore = store
        self.messageProxy = proxy
        configuredSize = {
            guard let width = prepared.config.width, let height = prepared.config.height, width > 0, height > 0 else { return nil }
            return CGSize(width: width, height: height)
        }()
        status = PageStatus()
        statusRequestedAt = nil
        describeText = ""
        loggedReady = false
        performanceEnabled = configuration.performance
        elapsedSeconds = 0

        let overlay = KRKROverlayCoordinator(
            gameTitle: configuration.gameTitle,
            screenshots: configuration.screenshotTarget,
            engineName: EngineID.tyrano.displayName,
            performanceVisible: configuration.performance,
            performanceDetail: configuration.performanceDetail,
            renderer: Self.rendererLabel
        )
        overlay.install(
            in: engineWindow,
            options: GameOverlayOptions(configuration: configuration),
            controls: makeControls(),
            onExit: { [weak self] in
                self?.overlayCoordinator?.hideMenu()
                self?.requestNativeExit()
            },
            onBack: { [weak self] in
                self?.evaluate("window.__mikage && window.__mikage.back()")
                AppDiagnostics.shared.event("session", "back.requested", ["sent": String(self?.status.ready ?? false)])
            },
            onMarkFinished: { [weak self] in
                AppDiagnostics.shared.event("session", "markFinished.requested")
                self?.onMarkFinished?()
                self?.overlayCoordinator?.hideMenu()
                self?.requestNativeExit()
            },
            onScreenshot: { [weak self] in self?.snapshot() },
            onSetPerformance: { [weak self] in self?.setPerformanceHUD($0) }
        )
        overlayCoordinator = overlay

        AppDiagnostics.shared.event("bridge", "tyrano.load", ["url": pageURL.absoluteString])
        web.load(URLRequest(url: pageURL))

        startMetricsTimer()
        startStatusTimer()
        state = .running
        isForeground = true
        if !requestedForeground {
            isForeground = false
        }

        presentation.showEngineWindow(engineWindow)
        AppDiagnostics.shared.windows("launch.windowsSwitched")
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

    /// The saves (and a snapshot to resume, after a reload) first, then the
    /// bridge, which reads both.
    private func installUserScripts(_ content: WKUserContentController, saves: [String: String], resume: String?) {
        content.removeAllUserScripts()
        var head = Self.savesScript(saves)
        if let resume {
            head += "\nwindow.__mikageResume = \(Self.scriptString(resume));"
        }
        content.addUserScript(WKUserScript(source: head, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        content.addUserScript(WKUserScript(source: bridgeSource, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    }

    /// `string` as a JavaScript string literal that can sit in a script.
    private static func scriptString(_ string: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [string])) ?? Data("[\"\"]".utf8)
        let array = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        return array + "[0]"
    }

    /// `window.__mikageSaves = {...};` for the bridge to read at document
    /// start. The JSON is made safe to sit in a script.
    private static func savesScript(_ saves: [String: String]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: saves)) ?? Data("{}".utf8)
        let json = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        return "window.__mikageSaves = \(json);"
    }

    // MARK: - Controls

    private func makeControls() -> GameControls {
        GameControls(
            run: { [weak self] command in
                guard let self, self.status.ready,
                      GameControlState(rawValue: self.status.controls).allows(command) else { return false }
                self.evaluate("window.__mikage.run(\(command.rawValue))")
                self.refreshStatusSoon()
                return true
            },
            state: { [weak self] in GameControlState(rawValue: self?.status.controls ?? 0) },
            setControlSkip: { [weak self] on in
                guard let self, self.status.ready else { return false }
                self.evaluate("window.__mikage.setControlSkip(\(on ? "true" : "false"))")
                self.refreshStatusSoon()
                return true
            },
            sendPointer: { [weak self] phase, point in
                guard let self, self.status.ready, let web = self.webView, let window = self.engineWindow else { return false }
                // CSS pixels equal points here: the page is never zoomed.
                let local = web.convert(point, from: window)
                self.evaluate(String(format: "window.__mikage.pointer(%d, %.2f, %.2f)", phase.rawValue, Double(local.x), Double(local.y)))
                return true
            },
            describe: { [weak self] in self?.describeText ?? "" }
        )
    }

    private func evaluate(_ script: String) {
        webView?.evaluateJavaScript(script, completionHandler: nil)
    }

    // MARK: - Page messages

    /// A message the bridge posted: storage changes, quit, and log lines.
    fileprivate func handleScriptMessage(_ body: Any) {
        guard let message = body as? [String: Any], let op = message["op"] as? String else { return }
        switch op {
        case "set":
            guard let key = message["key"] as? String, let value = message["value"] as? String else { return }
            saveStore?.set(key, value)
        case "remove":
            guard let key = message["key"] as? String else { return }
            saveStore?.remove(key)
        case "clear":
            saveStore?.clear()
        case "resume":
            guard let value = message["value"] as? String else { return }
            resumeSnapshot = value
        case "resumed":
            let ok = (message["ok"] as? Bool) ?? false
            AppDiagnostics.shared.event("tyrano", "resume.loaded", ["ok": String(ok)])
            if ok { showNotice(String(localized: "The game’s page stopped and was reloaded where you were.")) }
        case "quit":
            AppDiagnostics.shared.event("session", "pageQuit.requested")
            overlayCoordinator?.hideMenu()
            requestNativeExit()
        case "log":
            let level = String((message["level"] as? String ?? "log").prefix(12))
            let text = message["message"] as? String ?? ""
            AppDiagnostics.shared.event("tyrano", "js.\(level)", ["message": text])
        default:
            break
        }
    }

    // MARK: - Status

    private func startStatusTimer() {
        statusTimer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshStatus() }
        }
        RunLoop.main.add(timer, forMode: .common)
        statusTimer = timer
    }

    /// Reads the page's controls, frame rate and size in one call.
    private func refreshStatus() {
        guard state == .running, let webView else { return }
        let now = Date()
        // A reply that never came (the page died) doesn't block for long.
        if let requested = statusRequestedAt, now.timeIntervalSince(requested) < 3 { return }
        statusRequestedAt = now
        webView.evaluateJavaScript("window.__mikage && window.__mikage.status()") { [weak self] result, _ in
            var next = PageStatus()
            if let fields = result as? [String: Any] {
                next.controls = (fields["controls"] as? NSNumber)?.uint32Value ?? 0
                next.fps = (fields["fps"] as? NSNumber)?.doubleValue ?? 0
                next.ready = (fields["ready"] as? NSNumber)?.boolValue ?? false
                if let pair = fields["size"] as? [NSNumber], pair.count == 2 {
                    next.size = CGSize(width: pair[0].doubleValue, height: pair[1].doubleValue)
                }
            }
            let status = next
            Task { @MainActor in self?.applyStatus(status) }
        }
        if AppDiagnostics.shared.isEnabled {
            webView.evaluateJavaScript("window.__mikage ? window.__mikage.describe() : ''") { [weak self] result, _ in
                let text = result as? String ?? ""
                Task { @MainActor in self?.describeText = text }
            }
        }
    }

    /// A refresh a moment after a command, so the menu shows its effect.
    private func refreshStatusSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.statusRequestedAt = nil
            self?.refreshStatus()
        }
    }

    private func applyStatus(_ next: PageStatus) {
        statusRequestedAt = nil
        guard state == .running || state == .stopping else { return }
        status = next
        if next.ready && !loggedReady {
            loggedReady = true
            AppDiagnostics.shared.event("session", "page.ready", ["size": next.size.map { NSCoder.string(for: $0) } ?? ""])
        }
    }

    // MARK: - Stop

    /// A TyranoScript game saves as it goes (every storage change is already
    /// on its way to disk), so leaving the game simply ends it.
    private func requestNativeExit() {
        guard state == .running else { return }
        AppDiagnostics.shared.event("session", "nativeExit.requested")
        requestStop()
    }

    func requestStop() {
        AppDiagnostics.shared.event("session", "stop.requested")
        guard state == .running else { return }
        state = .stopping
        // On the next turn, so a stop asked for from inside a page message
        // or overlay callback finishes that call first.
        Task { @MainActor in await finishStop() }
    }

    private func finishStop() async {
        guard state == .stopping else { return }
        metricsTimer?.invalidate()
        metricsTimer = nil
        statusTimer?.invalidate()
        statusTimer = nil
        cancelPanel?()
        overlayCoordinator?.remove()
        overlayCoordinator = nil
        // Silence the page before it goes, then drop everything that points
        // back at the session.
        evaluate("try { if (window.Howler) Howler.stop(); document.querySelectorAll('audio,video').forEach(function (m) { m.pause(); }); } catch (e) {}")
        webView?.stopLoading()
        schemeHandler?.stopAll()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: Self.messageHandlerName)
        webView?.configuration.userContentController.removeAllUserScripts()
        messageProxy = nil
        saveStore?.flush()
        saveStore = nil

        state = .restoringOrientation
        onReturningToLibrary?()
        // The window's last frame is what the host window fades over.
        presentation.showHostWindow()
        teardownWebView()
        engineWindow?.isHidden = true
        engineWindow = nil
        viewController = nil
        await presentation.restorePreviousOrientation()
        AppDiagnostics.shared.windows("return.windowsRestored")
        AppDiagnostics.shared.endGame()

        let completion = onFinished
        onFinished = nil
        onWarning = nil
        onReturningToLibrary = nil
        onMarkFinished = nil
        state = .idle
        completion?(.success(()))
    }

    private func teardownWebView() {
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        schemeHandler = nil
        status = PageStatus()
    }

    private var isFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    // MARK: - Session

    func setForeground(_ foreground: Bool) {
        AppDiagnostics.shared.event("lifecycle", "foreground.requested", ["active": String(foreground)])
        requestedForeground = foreground
        guard state == .running || state == .stopping else { return }
        guard isForeground != foreground else { return }
        isForeground = foreground
        evaluate("window.__mikage && window.__mikage.setForeground(\(foreground ? "true" : "false"))")
    }

    func showMenuOverlay() {
        guard state == .running || state == .stopping else { return }
        overlayCoordinator?.showMenu()
    }

    func hideMenuOverlay() {
        guard state == .running else { return }
        overlayCoordinator?.hideMenu()
    }

    /// The page as shown, drawn on black, with the overlay's HUD and buttons.
    func snapshot() -> UIImage? {
        guard let window = engineWindow, let web = webView, !window.bounds.isEmpty else { return nil }
        let bounds = window.bounds
        let rect = web.convert(web.bounds, to: window)
        let renderer = UIGraphicsImageRenderer(bounds: bounds)
        return renderer.image { _ in
            UIColor.black.setFill()
            UIRectFill(bounds)
            web.drawHierarchy(in: rect, afterScreenUpdates: false)
            overlayCoordinator?.drawScreenshotOverlay(in: window)
        }
    }

    /// A short line at the top of the game, gone after a few seconds. Kept
    /// in the game's window: an alert in the library would close the player.
    private func showNotice(_ text: String) {
        guard let view = viewController?.view else { return }
        noticeLabel?.removeFromSuperview()
        let label = PaddedLabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .white
        label.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        label.numberOfLines = 0
        label.textAlignment = .center
        label.layer.cornerRadius = 10
        label.layer.masksToBounds = true
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            label.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.8)
        ])
        noticeLabel = label
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak label] in
            UIView.animate(withDuration: 0.3, animations: { label?.alpha = 0 }, completion: { _ in label?.removeFromSuperview() })
        }
    }

    private func setPerformanceHUD(_ enabled: Bool) {
        performanceEnabled = enabled
        overlayCoordinator?.setPerformanceVisible(performanceEnabled)
    }

    // MARK: - Metrics

    private func startMetricsTimer() {
        metricsTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateMetrics() }
        }
        RunLoop.main.add(timer, forMode: .common)
        metricsTimer = timer
        updateMetrics()
    }

    private func updateMetrics() {
        guard state == .running || state == .stopping else { return }
        if isForeground && state == .running {
            elapsedSeconds += 1
        }
        refreshStatus()
        let diagnosticsEnabled = AppDiagnostics.shared.isEnabled
        let gameSize = letterboxedGameSize(status.size ?? configuredSize ?? .zero, stretchedToScreen: false)
        let sampleCPU = performanceEnabled || diagnosticsEnabled
        let cpuSample = sampleCPU ? threadCPU.sample() : nil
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
                "fps": String(status.fps),
                "ready": String(status.ready),
                "residentBytes": String(processResidentMemoryBytes()),
                "thermalState": String(ProcessInfo.processInfo.thermalState.rawValue),
                "engine": describeText
            ])
        }
        guard performanceEnabled else {
            // The floating buttons still settle in the bars beside the game.
            overlayCoordinator?.update(
                KRKRPerformanceSnapshot(
                    renderer: Self.rendererLabel,
                    elapsedSeconds: elapsedSeconds,
                    gameSize: gameSize
                )
            )
            return
        }
        let fps = status.fps
        overlayCoordinator?.update(
            KRKRPerformanceSnapshot(
                framesPerSecond: fps,
                frameTimeMilliseconds: fps > 0 ? 1000 / fps : 0,
                renderer: Self.rendererLabel,
                residentMemoryBytes: processResidentMemoryBytes(),
                processCPUPercent: cpuSample?.processPercent ?? -1,
                busiestThreads: Array(cpuSample?.groups.prefix(2) ?? []),
                elapsedSeconds: elapsedSeconds,
                showsLayerCompositing: false,
                gameSize: gameSize
            )
        )
    }
}

// MARK: - Web view delegates

extension NativeTyranoSession: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == TyranoSchemeHandler.scheme || scheme == "about" { return .allow }
        if scheme == "http" || scheme == "https",
           navigationAction.navigationType == .linkActivated || navigationAction.targetFrame == nil {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
            return .cancel
        }
        AppDiagnostics.shared.event("tyrano", "navigation.blocked", ["url": url.absoluteString])
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        AppDiagnostics.shared.event("tyrano", "navigation.finished")
        if !isForeground {
            evaluate("window.__mikage && window.__mikage.setForeground(false)")
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        AppDiagnostics.shared.event("tyrano", "navigation.failed", ["error": error.localizedDescription])
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        AppDiagnostics.shared.event("tyrano", "navigation.failed", ["error": error.localizedDescription])
    }

    /// The page's process was killed (iOS does that, mostly for memory).
    /// Saves are on disk, so the page is loaded again with the saves as they
    /// are now and the last resume snapshot, which the bridge loads; the
    /// player stays in the game. A page that keeps dying ends the session.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let now = Date()
        terminations = terminations.filter { now.timeIntervalSince($0) < 120 } + [now]
        AppDiagnostics.shared.event("tyrano", "webContent.terminated", [
            "recent": String(terminations.count),
            "resume": resumeSnapshot.map { String($0.utf8.count) } ?? "none",
            "elapsed": String(elapsedSeconds)
        ])
        guard state == .running else { return }
        status = PageStatus()
        statusRequestedAt = nil
        loggedReady = false
        if terminations.count > 3 {
            AppDiagnostics.shared.event("session", "webContent.gaveUp")
            state = .stopping
            let completion = onFinished
            onFinished = { _ in completion?(.failure(TyranoSessionError.keepsStopping)) }
            Task { @MainActor in await finishStop() }
            return
        }
        saveStore?.flush()
        let saves = saveStore.flatMap { try? TyranoSaveStore.load(from: $0.folder) } ?? [:]
        installUserScripts(webView.configuration.userContentController, saves: saves, resume: resumeSnapshot)
        if resumeSnapshot == nil {
            showNotice(TyranoSessionError.reloaded.localizedDescription)
        }
        webView.reload()
    }
}

extension NativeTyranoSession: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url, let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        } else {
            AppDiagnostics.shared.event("tyrano", "navigation.blocked", ["url": navigationAction.request.url?.absoluteString ?? ""])
        }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        _ = await presentPanel(message: message, input: nil, cancelable: false)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await presentPanel(message: message, input: nil, cancelable: true).accepted
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo
    ) async -> String? {
        let result = await presentPanel(message: prompt, input: defaultText ?? "", cancelable: true)
        return result.accepted ? (result.text ?? "") : nil
    }

    /// Shows a page's alert, confirm or prompt. The answer comes back once,
    /// also when there is nothing to present it from or the session ends
    /// while it is up.
    private func presentPanel(message: String, input: String?, cancelable: Bool) async -> (accepted: Bool, text: String?) {
        await withCheckedContinuation { continuation in
            guard let presenter = engineWindow?.rootViewController, presenter.presentedViewController == nil else {
                continuation.resume(returning: (false, nil))
                return
            }
            var answered = false
            let answer: (Bool, String?) -> Void = { accepted, text in
                guard !answered else { return }
                answered = true
                continuation.resume(returning: (accepted, text))
            }
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            var field: UITextField?
            if let input {
                alert.addTextField { textField in
                    textField.text = input
                    field = textField
                }
            }
            alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { [weak self] _ in
                self?.cancelPanel = nil
                answer(true, field?.text)
            })
            if cancelable {
                alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { [weak self] _ in
                    self?.cancelPanel = nil
                    answer(false, nil)
                })
            }
            cancelPanel = { [weak self, weak alert] in
                self?.cancelPanel = nil
                alert?.dismiss(animated: false)
                answer(false, nil)
            }
            presenter.present(alert, animated: true)
        }
    }
}

/// A label with room around its text, for the in-game notice.
private final class PaddedLabel: UILabel {
    private let insets = UIEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: insets))
    }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + insets.left + insets.right, height: size.height + insets.top + insets.bottom)
    }
}
