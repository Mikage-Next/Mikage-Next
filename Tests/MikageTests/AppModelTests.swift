import XCTest
import SwiftUI
import UIKit
@testable import Mikage
@testable import VNCore

/// Records calls instead of driving the real runtime. `start` never returns a
/// window, so these tests cover AppModel's routing and history bookkeeping, not
/// the engine lifecycle itself.
@MainActor
final class FakeKRKRSession: KRKRSession {
    var state: KRKRSessionState = .idle
    var onFinished: ((Result<Void, Error>) -> Void)?
    var onWarning: ((Error) -> Void)?
    var onReturningToLibrary: (() -> Void)?
    var onMarkFinished: (() -> Void)?

    private(set) var startedConfigurations: [KRKRLaunchConfiguration] = []
    private(set) var stopCount = 0
    private(set) var foregroundChanges: [Bool] = []

    func start(configuration: KRKRLaunchConfiguration, in viewController: UIViewController) async throws {
        startedConfigurations.append(configuration)
        state = .running
    }

    func requestStop() { stopCount += 1; state = .idle }
    func setForeground(_ foreground: Bool) { foregroundChanges.append(foreground) }
    func showMenuOverlay() {}
    func hideMenuOverlay() {}
    func snapshot() -> UIImage? { nil }
}

@MainActor
final class AppModelTests: XCTestCase {
    private var sandbox: URL!
    private var repository: LibraryRepository!
    private var defaults: UserDefaults!
    private var defaultsSuite: String!
    private var session: FakeKRKRSession!

    override func setUpWithError() throws {
        sandbox = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let documents = sandbox.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        repository = LibraryRepository(
            documentsRoot: documents,
            metadataRoot: sandbox.appendingPathComponent("Support", isDirectory: true)
        )
        defaultsSuite = "moe.cheney233.mikage.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuite)
        session = FakeKRKRSession()
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: defaultsSuite)
        try? FileManager.default.removeItem(at: sandbox)
    }

    private func makeModel() -> AppModel {
        AppModel(
            repository: repository,
            session: session,
            defaults: defaults,
            tokens: MemoryTokenStore(),
            configureDiagnostics: false
        )
    }

    private func addGame(named name: String, engine: EngineID = .kirikiri) throws {
        try repository.ensureStructure()
        let folder = repository.gamesRoot.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script: String
        switch engine {
        case .onscripter: script = "0.txt"
        case .renpy: script = "game/script.rpy"
        default: script = "startup.tjs"
        }
        let file = folder.appendingPathComponent(script)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("// sample".utf8).write(to: file)
    }

    func testRecordPlaybackAccumulatesTimeAndLaunchCount() throws {
        try addGame(named: "Example")
        let model = makeModel()
        _ = try repository.scan()
        let game = try XCTUnwrap(repository.load().first)

        model.recordPlayback(of: game, duration: 30)
        model.recordPlayback(of: game, duration: 45)

        let stored = try XCTUnwrap(repository.load().first)
        XCTAssertEqual(stored.playTime, 75)
        XCTAssertEqual(stored.launchCount, 2)
        XCTAssertNotNil(stored.lastPlayedAt)
        XCTAssertNil(model.alert)
    }

    /// The write must not rebuild the file from this actor's stale list.
    func testRecordPlaybackKeepsGamesAddedByAConcurrentScan() throws {
        try addGame(named: "Example")
        let model = makeModel()
        _ = try repository.scan()
        let game = try XCTUnwrap(repository.load().first)

        try addGame(named: "Added Later")
        _ = try repository.scan()

        model.recordPlayback(of: game, duration: 10)

        let stored = try repository.load()
        XCTAssertEqual(stored.count, 2)
        XCTAssertTrue(stored.contains { $0.folderName == "Added Later" })
        XCTAssertEqual(stored.first { $0.id == game.id }?.playTime, 10)
    }

    func testRecordPlaybackReportsAMissingRecordInsteadOfFailingSilently() throws {
        let model = makeModel()
        let absent = GameRecord(title: "Gone", engine: .kirikiri, folderName: "Gone")
        model.recordPlayback(of: absent, duration: 5)
        XCTAssertNotNil(model.alert)
    }

    func testNegativeDurationCannotReduceStoredPlayTime() throws {
        try addGame(named: "Example")
        let model = makeModel()
        _ = try repository.scan()
        let game = try XCTUnwrap(repository.load().first)

        model.recordPlayback(of: game, duration: 60)
        model.recordPlayback(of: game, duration: -600)

        XCTAssertEqual(try repository.load().first?.playTime, 60)
        XCTAssertEqual(try repository.load().first?.launchCount, 2)
    }

    // MARK: Play log

    private func session(of game: GameRecord, seconds: Int, started: Date = Date()) -> PlaySession {
        PlaySession(
            gameID: game.id, title: game.title, engine: game.engine, startedAt: started,
            endedAt: started.addingTimeInterval(TimeInterval(seconds)),
            stretches: [PlayStretch(start: started, seconds: seconds)]
        )
    }

    func testAFinishedSessionGoesIntoTheLogAndTheTotals() throws {
        try addGame(named: "Example")
        let model = makeModel()
        settle { await model.refreshLibrary() }
        let game = try XCTUnwrap(model.games.first)
        let played = session(of: game, seconds: 600)
        model.playLog.saveOpen(played)

        model.finishedPlaying(game, duration: 600, markFinished: false, session: played)
        model.playLog.waitForWrites()

        let log = model.playLog.load()
        XCTAssertEqual(log.sessions.map(\.id), [played.id])
        XCTAssertEqual(log.sessions.first?.screenshots, 0)
        XCTAssertEqual(log.games[game.id]?.earlierLaunches, 0)
        // The game moved to Playing by itself, which is a change too.
        XCTAssertEqual(log.changes.map(\.value), ["playing"])
        XCTAssertNil(model.playLog.openSession())
        XCTAssertEqual(model.record(game.id)?.playTime, 600)
    }

    /// The system can close Mikage in the background without a word.
    func testASessionCutOffByTheSystemIsCountedOnceAtTheNextLaunch() throws {
        try addGame(named: "Example")
        _ = try repository.scan()
        let game = try XCTUnwrap(repository.load().first)
        let started = Date(timeIntervalSinceNow: -7200)
        let cut = session(of: game, seconds: 1800, started: started)
        PlayLogStore(root: repository.metadataRoot).saveOpen(cut)

        let model = makeModel()
        XCTAssertEqual(model.record(game.id)?.playTime, 1800)
        XCTAssertEqual(model.record(game.id)?.launchCount, 1)
        XCTAssertEqual(
            try XCTUnwrap(model.record(game.id)?.lastPlayedAt).timeIntervalSince(cut.endedAt), 0, accuracy: 1
        )
        XCTAssertEqual(model.playLog.load().sessions.map(\.ending), [.interrupted])

        let again = makeModel()
        XCTAssertEqual(again.record(game.id)?.playTime, 1800)
        XCTAssertEqual(again.playLog.load().sessions.count, 1)
    }

    func testActivityShowsTheLogByDayAndTheLibraryOverAllTime() throws {
        try addGame(named: "Short")
        try addGame(named: "Long")
        let model = makeModel()
        settle { await model.refreshLibrary() }
        let short = try XCTUnwrap(model.games.first { $0.folderName == "Short" })
        let long = try XCTUnwrap(model.games.first { $0.folderName == "Long" })
        // From before the log.
        model.recordPlayback(of: long, duration: 7200)
        // Noon, so that no session runs past midnight.
        let noon = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
        model.finishedPlaying(short, duration: 900, markFinished: false, session: session(of: short, seconds: 900, started: noon))

        var loaded = PlayActivity()
        settle { loaded = await model.loadPlayActivity() }
        let calendar = PlayActivity.calendar()
        let today = PlayDay(noon, calendar: calendar)
        func content(_ scale: ActivityScale, day: PlayDay? = nil) -> ActivityContent {
            ActivityContent(
                model: model, activity: loaded, scale: scale,
                period: ActivityPeriod(scale, containing: today, calendar: calendar), day: day
            )
        }

        let week = content(.week)
        XCTAssertEqual(week.seconds, 900)
        XCTAssertEqual(week.cover?.id, short.id)
        XCTAssertEqual(week.rows.map(\.game.id), [short.id])
        XCTAssertEqual(week.facts.count, 2)
        XCTAssertFalse(week.canGoBack)
        // One day says nothing about active days.
        XCTAssertEqual(content(.week, day: today).facts.count, 1)
        XCTAssertNil(content(.week, day: today).rows.first?.fraction)

        let all = content(.all)
        XCTAssertEqual(all.seconds, 8100)
        XCTAssertEqual(all.rows.map(\.game.id), [long.id, short.id])

        // Once deleted, a game stays in the days it was played.
        settle { await model.deleteGame(short) }
        XCTAssertEqual(content(.week).rows.map(\.title), ["Short"])
        XCTAssertEqual(content(.week).rows.map(\.opens), [false])
        XCTAssertEqual(content(.all).rows.map(\.game.id), [long.id])
        model.playLog.waitForWrites()
        XCTAssertEqual(model.playLog.load().changes.last?.kind, .removed)
    }

    func testActivityDrawsEveryScaleAndState() throws {
        try addGame(named: "Example")
        let model = makeModel()
        settle { await model.refreshLibrary() }
        let game = try XCTUnwrap(model.games.first)
        let today = PlayDay(Date(), calendar: PlayActivity.calendar())

        drawActivity(model, ActivityView())
        // Played before there was a log.
        model.recordPlayback(of: game, duration: 600)
        drawActivity(model, ActivityView())
        drawActivity(model, ActivityView(scale: .week))
        model.finishedPlaying(game, duration: 900, markFinished: false, session: session(of: game, seconds: 900))
        for scale in ActivityScale.allCases {
            drawActivity(model, ActivityView(scale: scale))
            drawActivity(model, ActivityView(scale: scale), size: CGSize(width: 1000, height: 820), sizeClass: .regular)
        }
        drawActivity(model, ActivityView(scale: .month, day: today))
    }

    private func drawActivity(
        _ model: AppModel, _ view: ActivityView, size: CGSize = CGSize(width: 390, height: 844),
        sizeClass: UserInterfaceSizeClass = .compact
    ) {
        let host = UIHostingController(
            rootView: view.environmentObject(model).environment(\.horizontalSizeClass, sizeClass)
        )
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = host
        window.makeKeyAndVisible()
        // The log is read off the main thread.
        settle { try? await Task.sleep(nanoseconds: 300_000_000) }
        host.view.layoutIfNeeded()
        XCTAssertEqual(host.view.bounds.size, size)
        window.isHidden = true
    }

    func testRenPyGameLaunchesWithItsEngine() throws {
        try addGame(named: "RenPy Game", engine: .renpy)
        let model = makeModel()
        settle { await model.refreshLibrary() }
        let game = try XCTUnwrap(model.games.first)

        model.launch(game)
        let configuration = try model.launchConfiguration(for: game)

        XCTAssertEqual(model.player?.id, game.id)
        XCTAssertEqual(configuration.engine, .renpy)
        XCTAssertEqual(configuration.entryPoint.standardizedFileURL, configuration.gameDirectory.standardizedFileURL)
    }

    func testOnscripterGameLaunchesWithItsEngine() throws {
        try addGame(named: "ONS Game", engine: .onscripter)
        let model = makeModel()
        settle { await model.refreshLibrary() }
        let game = try XCTUnwrap(model.games.first)

        model.launch(game)
        let configuration = try model.launchConfiguration(for: game)

        XCTAssertEqual(model.player?.id, game.id)
        XCTAssertEqual(configuration.engine, .onscripter)
        XCTAssertEqual(configuration.entryPoint.standardizedFileURL, configuration.gameDirectory.standardizedFileURL)
    }

    func testLaunchConfigurationCarriesTheStoredRendererRawValue() throws {
        try addGame(named: "Example")
        let model = makeModel()
        settle { await model.refreshLibrary() }
        model.settings.renderer = .softwareMetal
        let game = try XCTUnwrap(model.games.first)

        let configuration = try model.launchConfiguration(for: game)

        XCTAssertEqual(configuration.renderer, .softwareMetal)
        XCTAssertEqual(configuration.renderer.rawValue, "software-metal")
        XCTAssertTrue(configuration.respectSilentMode)
        XCTAssertEqual(configuration.gameTitle, "Example")
    }

    func testPatchVideoSkipListIsOffByDefaultAndOptIn() throws {
        try addGame(named: "Example")
        let model = makeModel()
        settle { await model.refreshLibrary() }
        let game = try XCTUnwrap(model.games.first)

        XCTAssertFalse(model.settings.skipPatchVideos)
        XCTAssertNil(try model.launchConfiguration(for: game).skippedMovies)

        model.settings.skipPatchVideos = true
        let list = try XCTUnwrap(try model.launchConfiguration(for: game).skippedMovies)
        XCTAssertTrue(list.split(separator: "\n").contains("signature.wmv"))
    }

    func testSettingsPersistRawValuesAndReloadAcrossInstances() throws {
        let model = makeModel()
        model.settings.renderer = .softwareMetal
        model.settings.respectSilentMode = false
        model.settings.sort = .title
        model.settings.superResolution = .lanczos

        let data = try XCTUnwrap(defaults.data(forKey: "settings.v1"))
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        XCTAssertEqual(json["renderer"] as? String, "software-metal")
        XCTAssertEqual(json["respectSilentMode"] as? Bool, false)
        XCTAssertEqual(json["sort"] as? String, "title")
        XCTAssertEqual(json["superResolution"] as? String, "lanczos")

        let reloaded = makeModel()
        XCTAssertEqual(reloaded.settings.renderer, .softwareMetal)
        XCTAssertFalse(reloaded.settings.respectSilentMode)
        XCTAssertEqual(reloaded.settings.sort, .title)
        XCTAssertEqual(reloaded.settings.superResolution, .lanczos)
    }

    func testRemovedEmotePerformanceOptionsStillDecode() throws {
        // The Emote performance experiments and the candidate animation mode
        // were removed. Settings saved while they existed must still load,
        // keeping every other preference.
        let saved = try JSONDecoder().decode(PlayerSettings.self, from: Data("""
            {"experimentalEmote":true,"performance":true,"emoteNodeCache":true,"emoteCaptureCache":true,"emoteLocalUpdate":true,\
            "emoteRegionCopy":true,"emoteAsyncAlpha":true,"emoteExperimentalBounds":true,"emoteLocalPoseCache":true}
            """.utf8))
        XCTAssertTrue(saved.performance)
        let reencoded = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
        XCTAssertFalse(reencoded.contains("experimentalEmote"))
        XCTAssertFalse(reencoded.contains("emoteNodeCache"))
        XCTAssertFalse(reencoded.contains("emoteAsyncAlpha"))
    }

    func testLegacyDisplayTextAndUnknownValuesMigrate() throws {
        let legacy: [String: Any] = [
            "renderer": "OpenGL ES", "appearance": "浅色",
            "sort": "名称", "background": "纯黑",
            "floatingButton": false, "idleOpacity": 0.5,
            "threeFingerMenu": false, "performance": true, "listLayout": true
        ]
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: "settings.v1")

        let model = makeModel()

        // The OpenGL option no longer exists, so it falls back to the default.
        XCTAssertEqual(model.settings.renderer, .metal)
        XCTAssertEqual(model.settings.appearance, .light)
        XCTAssertEqual(model.settings.sort, .title)
        XCTAssertEqual(model.settings.background, .black)
        // Unrelated fields must survive the migration.
        XCTAssertEqual(model.settings.idleOpacity, 0.5)
        XCTAssertTrue(model.settings.performance)
        XCTAssertFalse(model.settings.floatingButton)
    }

    func testPartialSettingsFileKeepsDefaultsForAbsentKeys() throws {
        defaults.set(
            try JSONSerialization.data(withJSONObject: ["performance": true]),
            forKey: "settings.v1"
        )
        let model = makeModel()
        XCTAssertTrue(model.settings.performance)
        XCTAssertEqual(model.settings.renderer, .metal)
        XCTAssertEqual(model.settings.idleOpacity, PlayerSettings().idleOpacity)
        XCTAssertTrue(model.settings.respectSilentMode)
        XCTAssertTrue(model.settings.tapStopsSkip)
    }

    func testRefreshRecoversFromAnUnreadableLibraryOnceRepaired() throws {
        try addGame(named: "Example")
        try repository.ensureStructure()
        try Data("broken".utf8).write(to: repository.libraryURL)

        let model = makeModel()
        XCTAssertNotNil(model.alert)

        // Still unreadable: refresh reports it and changes nothing.
        settle { await model.refreshLibrary() }
        XCTAssertTrue(model.games.isEmpty)

        try FileManager.default.removeItem(at: repository.libraryURL)
        model.alert = nil
        settle { await model.refreshLibrary() }

        XCTAssertNil(model.alert)
        XCTAssertEqual(model.games.map(\.folderName), ["Example"])
    }

    func testLaunchRoutesASupportedGameToThePlayerWithoutStartingTheRuntime() throws {
        try addGame(named: "Example")
        let model = makeModel()
        settle { await model.refreshLibrary() }
        let game = try XCTUnwrap(model.games.first)

        model.launch(game)

        // PlayerView owns the start call; AppModel only routes.
        XCTAssertEqual(model.player?.id, game.id)
        XCTAssertNil(model.alert)
        XCTAssertTrue(session.startedConfigurations.isEmpty)
    }

    func testLaunchFromACardLiftsTheCoverBeforePresentingThePlayer() throws {
        try XCTSkipIf(UIAccessibility.isReduceMotionEnabled, "Reduce Motion presents the player directly")
        try addGame(named: "Example")
        let model = makeModel()
        settle { await model.refreshLibrary() }
        let game = try XCTUnwrap(model.games.first)

        model.launch(game, from: LaunchSourceFrames.cardKey(game.id))
        let transition = try XCTUnwrap(model.launchTransition)
        XCTAssertEqual(transition.direction, .entering)
        XCTAssertNil(model.player, "the player waits until the cover hides the library")

        // A second tap while the cover lifts does nothing.
        model.launch(game, from: LaunchSourceFrames.cardKey(game.id))
        XCTAssertEqual(model.launchTransition, transition)

        model.coverDidLift(transition)
        XCTAssertEqual(model.player?.id, game.id)

        model.closePlayer(game)
        XCTAssertNil(model.player)
        XCTAssertEqual(model.launchTransition?.direction, .leaving)
    }

    func testLaunchFromTheGamePageClosesItOnlyOnceTheCoverHidesIt() throws {
        try XCTSkipIf(UIAccessibility.isReduceMotionEnabled, "Reduce Motion presents the player directly")
        try addGame(named: "Example")
        let model = makeModel()
        settle { await model.refreshLibrary() }
        let game = try XCTUnwrap(model.games.first)

        var closed = 0
        model.launch(game, from: LaunchSourceFrames.pageBannerKey) { closed += 1 }
        let transition = try XCTUnwrap(model.launchTransition)
        XCTAssertEqual(closed, 0)
        XCTAssertNil(model.player)

        model.coverDidLift(transition)
        XCTAssertEqual(closed, 1)
        // On a fresh simulator the host app shows its welcome guide, a sheet
        // too, so the player comes only after the full wait for sheets.
        settle {
            for _ in 0..<200 where model.player == nil {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        XCTAssertEqual(model.player?.id, game.id)
        XCTAssertEqual(closed, 1)
        model.closePlayer(game)
    }

    func testUpdateCoverStoresTheImageAndKeepsTheRecordInPlace() throws {
        try addGame(named: "Example")
        let model = makeModel()
        settle { await model.refreshLibrary() }
        let game = try XCTUnwrap(model.games.first)

        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        settle { await model.updateCover(game, image: image) }

        XCTAssertNil(model.alert)
        XCTAssertEqual(model.games.count, 1)
        let updated = try XCTUnwrap(model.games.first)
        XCTAssertEqual(updated.id, game.id)
        XCTAssertEqual(updated.customCoverName, "\(game.id.uuidString).jpg")
        XCTAssertNotNil(model.coverURL(updated))
    }

    func testSortPreferenceOrdersTheFilteredList() throws {
        try addGame(named: "Beta")
        try addGame(named: "Alpha")
        let model = makeModel()
        settle { await model.refreshLibrary() }

        model.settings.sort = .title
        XCTAssertEqual(model.searchResults("").map(\.title), ["Alpha", "Beta"])

        XCTAssertEqual(model.searchResults("alp").map(\.title), ["Alpha"])
    }

    // MARK: Bangumi and VNDB

    func testASessionMovesAGameWithoutStatusToPlayingAndOffersUndo() throws {
        try addGame(named: "Example")
        let model = makeModel()
        settle { await model.refreshLibrary() }
        let game = try XCTUnwrap(model.games.first)

        model.finishedPlaying(game, duration: 600, markFinished: false)

        let playing = try XCTUnwrap(model.record(game.id))
        XCTAssertEqual(playing.listEntry.status, .playing)
        XCTAssertNotNil(playing.listEntry.startedAt)
        XCTAssertEqual(playing.launchCount, 1)
        // Not linked, so nothing waits to be sent.
        XCTAssertEqual(playing.listEntry.pendingSync, [])
        XCTAssertEqual(model.toast?.gameID, game.id)

        model.undoToast()

        XCTAssertNil(model.toast)
        XCTAssertNil(model.record(game.id)?.listEntry.status)
        XCTAssertNil(model.record(game.id)?.listEntry.startedAt)
        XCTAssertNil(try repository.load().first?.listEntry.status)
    }

    func testShortSessionsAndFinishedGamesKeepTheirStatus() throws {
        try addGame(named: "Example")
        let model = makeModel()
        settle { await model.refreshLibrary() }
        let game = try XCTUnwrap(model.games.first)

        model.finishedPlaying(game, duration: 20, markFinished: false)
        XCTAssertNil(model.record(game.id)?.listEntry.status)
        XCTAssertNil(model.toast)

        model.setStatus(.finished, for: game)
        model.finishedPlaying(game, duration: 600, markFinished: false)
        XCTAssertEqual(model.record(game.id)?.listEntry.status, .finished)
        XCTAssertNil(model.toast)
    }

    func testAutomaticStatusCanBeTurnedOff() throws {
        try addGame(named: "Example")
        let model = makeModel()
        settle { await model.refreshLibrary() }
        let game = try XCTUnwrap(model.games.first)

        model.settings.autoStatus = false
        model.finishedPlaying(game, duration: 600, markFinished: false)

        XCTAssertNil(model.record(game.id)?.listEntry.status)
    }

    func testChangesToALinkedGameWaitForAConnectedAccount() throws {
        try addGame(named: "Example")
        let model = makeModel()
        settle { await model.refreshLibrary() }
        let game = try XCTUnwrap(model.games.first)
        model.updateRecord(game.id) { $0.link = GameLink(vndbID: "v1") }

        model.saveRating(8, comment: " ", finished: true, for: game)

        let entry = try XCTUnwrap(model.record(game.id)?.listEntry)
        XCTAssertEqual(entry.status, .finished)
        XCTAssertEqual(entry.rating, 8)
        XCTAssertNil(entry.comment)
        XCTAssertNotNil(entry.finishedAt)
        XCTAssertEqual(entry.pendingSync, [.vndb])
        // No VNDB account yet, so it is not counted as waiting.
        XCTAssertEqual(model.pendingSyncCount, 0)
    }

    func testLinkedGamesShowTheChosenTitleAndAreSearchableByIt() throws {
        try addGame(named: "Example")
        let model = makeModel()
        settle { await model.refreshLibrary() }
        let game = try XCTUnwrap(model.games.first)
        model.updateRecord(game.id) {
            $0.link = GameLink(metadata: LinkedMetadata(
                originalTitle: "なつかげ回廊",
                romanizedTitle: "Natsukage Kairou",
                chineseTitle: "夏影回廊"
            ))
        }
        let linked = try XCTUnwrap(model.record(game.id))

        model.settings.titleDisplay = .romanized
        XCTAssertEqual(model.displayTitle(linked), "Natsukage Kairou")
        model.settings.titleDisplay = .chinese
        XCTAssertEqual(model.displayTitle(linked), "夏影回廊")
        model.settings.titleDisplay = .folder
        XCTAssertEqual(model.displayTitle(linked), "Example")

        XCTAssertEqual(model.searchResults("natsukage").map(\.id), [game.id])
    }

    func testNewSettingsDefaultWhenAbsent() throws {
        defaults.set(Data(#"{"renderer":"metal"}"#.utf8), forKey: "settings.v1")
        let model = makeModel()

        XCTAssertTrue(model.settings.autoStatus)
        XCTAssertEqual(model.settings.blurImages, .explicit)
        XCTAssertEqual(model.settings.titleDisplay, .automatic)
        XCTAssertEqual(model.settings.bannerArt, .screenshot)
        XCTAssertEqual(model.settings.superResolution, .off)
    }

    func testTheHideSensitiveImagesSwitchBecomesABlurLevel() throws {
        defaults.set(Data(#"{"hideSensitiveImages":false}"#.utf8), forKey: "settings.v1")
        XCTAssertEqual(makeModel().settings.blurImages, .off)
        // The rewritten file has only the new setting.
        XCTAssertEqual(makeModel().settings.blurImages, .off)

        defaults.set(Data(#"{"hideSensitiveImages":true}"#.utf8), forKey: "settings.v1")
        let model = makeModel()
        XCTAssertEqual(model.settings.blurImages, .explicit)
        model.settings.blurImages = .suggestive
        XCTAssertEqual(makeModel().settings.blurImages, .suggestive)
    }

    func testCoversBlurByTheirOwnRatingUnlessThePlayerSaysOtherwise() throws {
        try addGame(named: "Example")
        let model = makeModel()
        _ = try repository.scan()
        settle { await model.refreshLibrary() }
        let id = try XCTUnwrap(model.games.first).id
        try repository.writeArtwork(Data([1]), named: "banner.jpg")
        model.updateRecord(id) {
            $0.link = GameLink(
                metadata: LinkedMetadata(screenshots: [
                    ArtworkCandidate(url: "shot", rating: .explicit, aspectRatio: 16.0 / 9.0)
                ]),
                bannerName: "banner.jpg",
                bannerSource: "shot"
            )
        }
        func cover() throws -> (art: ArtworkFile, game: GameRecord) {
            let game = try XCTUnwrap(model.record(id))
            return (try XCTUnwrap(model.coverArt(game)), game)
        }
        let first = try cover()
        XCTAssertEqual(first.art.rating, .explicit)
        XCTAssertTrue(model.blurs(first.art, of: first.game))
        XCTAssertTrue(model.isCoverConcealed(first.game))

        // A tap shows it, without saving anything.
        let key = RevealedImages.key(first.art, of: first.game)
        RevealedImages.library.toggle(key)
        XCTAssertFalse(model.isCoverConcealed(first.game))
        RevealedImages.library.sceneChanged(to: .inactive)
        XCTAssertTrue(model.isCoverConcealed(first.game), "the app switcher gets the blurred cover")
        RevealedImages.library.sceneChanged(to: .active)
        XCTAssertFalse(model.isCoverConcealed(first.game))
        RevealedImages.library.sceneChanged(to: .background)
        RevealedImages.library.sceneChanged(to: .active)
        XCTAssertTrue(model.isCoverConcealed(first.game))

        // "Always Show Cover" outlives a scan and a relaunch.
        model.setBlurred(false, first.art, of: first.game)
        _ = try repository.scan()
        let reloaded = try XCTUnwrap(makeModel().record(id))
        XCTAssertFalse(model.blurs(first.art, of: reloaded))

        let shown = try cover()
        model.setBlurred(true, shown.art, of: shown.game)
        let blurredAgain = try cover()
        XCTAssertTrue(model.blurs(blurredAgain.art, of: blurredAgain.game))
        XCTAssertTrue(blurredAgain.game.blurChoices.isEmpty, "that is what its rating says")
    }

    /// Runs a MainActor async call to completion from a synchronous test.
    private func settle(_ operation: @escaping @MainActor () async -> Void) {
        let finished = expectation(description: "async")
        Task { @MainActor in
            await operation()
            finished.fulfill()
        }
        // The simulator can hold the main thread well over 10 s the first time it
        // draws the launch stage an earlier test put up.
        wait(for: [finished], timeout: 60)
    }
}
