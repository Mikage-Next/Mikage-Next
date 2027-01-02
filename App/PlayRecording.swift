import Foundation
import UIKit
import VNCore

/// Writes down the session being played, from the engine starting to the
/// return to the library.
@MainActor
final class PlayRecorder {
    /// How many seconds of play may be lost when the system closes Mikage
    /// without warning. Leaving the foreground always saves first.
    private static let saveInterval = 30

    private let store: PlayLogStore
    private var session: PlaySession
    private var resuming = true

    init(store: PlayLogStore, game: GameRecord, title: String) {
        self.store = store
        session = PlaySession(gameID: game.id, title: title, engine: game.engine, startedAt: Date())
        store.saveOpenLater(session)
    }

    /// Another second was played.
    func count() {
        session.count(at: Date(), resuming: resuming)
        resuming = false
        if session.seconds % Self.saveInterval == 0 { store.saveOpenLater(session) }
    }

    /// The game left the foreground, where the system may close Mikage.
    func pause() {
        guard !resuming else { return }
        resuming = true
        store.saveOpen(session)
    }

    func end(_ ending: PlaySession.Ending) -> PlaySession {
        session.ending = ending
        session.endedAt = Date()
        return session
    }
}

extension AppModel {
    /// Adds a finished session to the play log. `game` is the record from
    /// before the session, whose totals tell what the log has missed.
    func log(_ session: PlaySession, of game: GameRecord) {
        var session = session
        session.screenshots = repository.screenshots.list(gameID: game.id)
            .filter { $0.date >= session.startedAt }.count
        do {
            try playLog.close(session)
        } catch {
            AppDiagnostics.shared.event("library", "playLog.failed", ["error": error.localizedDescription])
            // Left there, the next launch would count it a second time.
            playLog.discardOpenSession()
        }
        playLog.note(PlayedGame(game))
        playLogRevision += 1
    }

    /// Takes up the session that was being played when Mikage was closed, by
    /// the system or from the app switcher. Without this it would count
    /// neither in the log nor in the game's play time.
    func recoverInterruptedSession() {
        guard libraryReadable, FileManager.default.fileExists(atPath: playLog.openSessionURL.path) else { return }
        guard var session = playLog.openSession(),
              !playLog.load().sessions.contains(where: { $0.id == session.id }) else {
            playLog.discardOpenSession()
            return
        }
        AppDiagnostics.shared.event("library", "playLog.recovered", ["seconds": String(session.seconds)])
        session.ending = .interrupted
        guard let game = record(session.gameID) else {
            try? playLog.close(session)
            return
        }
        log(session, of: game)
        updateRecord(game.id) { record in
            record.lastPlayedAt = max(record.lastPlayedAt ?? .distantPast, session.endedAt)
            record.playTime += TimeInterval(session.seconds)
            record.launchCount += 1
        }
    }

    /// Notes a new status or rating in the play log, with its date: the
    /// library keeps only the newest, and dates only when asked to.
    func logChanges(of game: GameRecord, from old: ListEntry) {
        let new = game.listEntry
        let title = displayTitle(game)
        if new.status != old.status {
            playLog.add(PlayChange(gameID: game.id, title: title, kind: .status, value: new.status?.rawValue))
        }
        if new.rating != old.rating {
            playLog.add(PlayChange(gameID: game.id, title: title, kind: .rating, value: new.rating.map { String($0) }))
        }
    }

    /// Notes what was known about a game whose record is going away.
    func logRemoval(of game: GameRecord) {
        if game.launchCount > 0 { playLog.note(PlayedGame(game)) }
        playLog.add(PlayChange(gameID: game.id, title: displayTitle(game), kind: .removed))
    }

    /// The play log by day, read off the main thread.
    func loadPlayActivity() async -> PlayActivity {
        let playLog = self.playLog
        return await Task.detached(priority: .userInitiated) { PlayActivity(playLog.load()) }.value
    }
}
