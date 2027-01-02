import Foundation

/// A stretch of play without leaving the game. Only time in the foreground
/// counts, so a session has one for each time the player came back to it.
public struct PlayStretch: Codable, Equatable, Sendable {
    public var start: Date
    public var seconds: Int

    public var end: Date { start.addingTimeInterval(TimeInterval(seconds)) }

    public init(start: Date, seconds: Int) {
        self.start = start
        self.seconds = seconds
    }
}

/// One game, from starting it to returning to the library.
///
/// The title and engine are written down with it, so the days spent on a game
/// still read well once the game is deleted.
public struct PlaySession: Codable, Equatable, Identifiable, Sendable {
    public enum Ending: String, Codable, Sendable {
        case quit
        /// Left with Finished in the game's menu.
        case finished
        case failed
        /// Mikage was closed, by the system or from the app switcher, while
        /// the game ran. The session was put together at the next launch.
        case interrupted
    }

    public var id: UUID
    public var gameID: UUID
    public var title: String
    /// `EngineID`'s raw value, as text so that a log keeps reading whatever
    /// engines come and go.
    public var engine: String
    public var startedAt: Date
    public var endedAt: Date
    /// Where the device's clock was, for the day and the hour it was played.
    public var timeZone: String
    public var stretches: [PlayStretch]
    public var ending: Ending?
    /// Screenshots taken during the session that were there at its end.
    public var screenshots: Int?

    public var seconds: Int { stretches.reduce(0) { $0 + $1.seconds } }

    public init(
        id: UUID = UUID(),
        gameID: UUID,
        title: String,
        engine: EngineID,
        startedAt: Date,
        endedAt: Date? = nil,
        timeZone: TimeZone = .current,
        stretches: [PlayStretch] = [],
        ending: Ending? = nil,
        screenshots: Int? = nil
    ) {
        self.id = id
        self.gameID = gameID
        self.title = title
        self.engine = engine.rawValue
        self.startedAt = startedAt
        self.endedAt = endedAt ?? startedAt
        self.timeZone = timeZone.identifier
        self.stretches = stretches
        self.ending = ending
        self.screenshots = screenshots
    }

    /// Counts one second of play that ends at `now`. `resuming` starts a new
    /// stretch, after the game was away from the foreground.
    public mutating func count(at now: Date, resuming: Bool) {
        if resuming || stretches.isEmpty {
            stretches.append(PlayStretch(start: now.addingTimeInterval(-1), seconds: 1))
        } else {
            stretches[stretches.count - 1].seconds += 1
        }
        endedAt = now
    }
}

/// What the library knew about a game when it was last played, kept so a
/// summary of a year can name its maker and tags without the game.
public struct PlayedGame: Codable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var originalTitle: String?
    public var chineseTitle: String?
    public var engine: String
    public var addedAt: Date
    public var developer: String?
    public var released: String?
    public var tags: [String]
    /// How long the game usually takes, in minutes, as the services say.
    public var usualMinutes: Int?
    public var bangumiID: Int?
    public var vndbID: String?
    /// Play time and launches from before the log began.
    public var earlierPlayTime: TimeInterval
    public var earlierLaunches: Int

    /// `game` as it was before the session being logged.
    public init(_ game: GameRecord) {
        let metadata = game.link?.metadata
        id = game.id
        title = game.title
        originalTitle = metadata?.originalTitle
        chineseTitle = metadata?.chineseTitle
        engine = game.engine.rawValue
        addedAt = game.addedAt
        developer = metadata?.developer
        released = metadata?.released
        tags = Array((metadata?.tags ?? []).prefix(12))
        usualMinutes = metadata?.lengths.max { $0.votes < $1.votes }?.minutes
        bangumiID = game.link?.bangumiID
        vndbID = game.link?.vndbID
        earlierPlayTime = game.playTime
        earlierLaunches = game.launchCount
    }
}

/// Something that happened to a game outside of play.
public struct PlayChange: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// `value` is the new `PlayStatus`, nil when it was cleared.
        case status
        /// `value` is the new rating out of 10, nil when it was cleared.
        case rating
        /// The game and its record were deleted.
        case removed
    }

    public var at: Date
    public var gameID: UUID
    public var title: String
    public var kind: Kind
    public var value: String?

    public init(at: Date = Date(), gameID: UUID, title: String, kind: Kind, value: String? = nil) {
        self.at = at
        self.gameID = gameID
        self.title = title
        self.kind = kind
        self.value = value
    }
}

public struct PlayLog: Equatable, Sendable {
    public var sessions: [PlaySession] = []
    public var games: [UUID: PlayedGame] = [:]
    public var changes: [PlayChange] = []

    public init() {}
}

/// Every session played, in `play-log.jsonl` beside the library: one JSON
/// object a line, only ever added to. It stays on the device.
///
/// A line that can't be read is skipped, so neither an interrupted write nor a
/// kind of line a later version adds costs the rest. The session being played
/// is in a file of its own, written again as it goes on, so that it isn't lost
/// when the system closes Mikage.
public final class PlayLogStore: @unchecked Sendable {
    private struct Line: Codable {
        var session: PlaySession?
        var game: PlayedGame?
        var change: PlayChange?
    }

    public let logURL: URL
    public let openSessionURL: URL
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "moe.cheney233.mikage.play-log", qos: .utility)
    /// The newest `PlayedGame` of each game in the log; nil until it is read.
    private var knownGames: [UUID: PlayedGame]?
    /// Sessions that ended, so a late write can't bring one back as open.
    private var closed: Set<UUID> = []

    public init(root: URL) {
        logURL = root.appendingPathComponent("play-log.jsonl")
        openSessionURL = root.appendingPathComponent("play-session.json")
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    // MARK: The session being played

    public func saveOpen(_ session: PlaySession) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed.contains(session.id), let data = try? Self.encoder().encode(session) else { return }
        try? data.write(to: openSessionURL, options: .atomic)
    }

    /// `saveOpen` without waiting for the disk.
    public func saveOpenLater(_ session: PlaySession) {
        queue.async { self.saveOpen(session) }
    }

    /// The session that was being played when Mikage was last closed.
    public func openSession() -> PlaySession? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: openSessionURL) else { return nil }
        return try? Self.decoder().decode(PlaySession.self, from: data)
    }

    // MARK: The log

    /// Adds a session that ended.
    public func close(_ session: PlaySession) throws {
        lock.lock()
        defer { lock.unlock() }
        closed.insert(session.id)
        try append(Line(session: session))
        try? FileManager.default.removeItem(at: openSessionURL)
    }

    /// Removes the open session without logging it: it is in the log already,
    /// or can't be read.
    public func discardOpenSession() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: openSessionURL)
    }

    /// Notes what is known about a game, when it differs from last time.
    public func note(_ game: PlayedGame) {
        queue.async {
            self.lock.lock()
            defer { self.lock.unlock() }
            let known = self.knownGames ?? self.read().games
            self.knownGames = known
            var game = game
            if let old = known[game.id] {
                game.earlierPlayTime = old.earlierPlayTime
                game.earlierLaunches = old.earlierLaunches
            }
            guard known[game.id] != game, (try? self.append(Line(game: game))) != nil else { return }
            self.knownGames?[game.id] = game
        }
    }

    public func add(_ change: PlayChange) {
        queue.async {
            self.lock.lock()
            defer { self.lock.unlock() }
            try? self.append(Line(change: change))
        }
    }

    public func load() -> PlayLog {
        lock.lock()
        defer { lock.unlock() }
        return read()
    }

    /// Returns once everything queued is on disk.
    public func waitForWrites() {
        queue.sync {}
    }

    private func read() -> PlayLog {
        var log = PlayLog()
        guard let data = try? Data(contentsOf: logURL) else { return log }
        let decoder = Self.decoder()
        var seen = Set<UUID>()
        for text in data.split(separator: UInt8(ascii: "\n")) {
            guard let line = try? decoder.decode(Line.self, from: Data(text)) else { continue }
            if let session = line.session, seen.insert(session.id).inserted { log.sessions.append(session) }
            if let game = line.game { log.games[game.id] = game }
            if let change = line.change { log.changes.append(change) }
        }
        return log
    }

    private func append(_ line: Line) throws {
        var data = try Self.encoder().encode(line)
        data.append(UInt8(ascii: "\n"))
        guard FileManager.default.fileExists(atPath: logURL.path) else {
            try FileManager.default.createDirectory(
                at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: logURL, options: .atomic)
            return
        }
        let handle = try FileHandle(forUpdating: logURL)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        if end > 0 {
            // A write cut short leaves half a line; start after it.
            try handle.seek(toOffset: end - 1)
            if try handle.read(upToCount: 1) != Data([UInt8(ascii: "\n")]) {
                data.insert(UInt8(ascii: "\n"), at: data.startIndex)
            }
            try handle.seekToEnd()
        }
        try handle.write(contentsOf: data)
        try handle.synchronize()
    }
}
