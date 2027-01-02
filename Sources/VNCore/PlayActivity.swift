import Foundation

/// A day of the Gregorian calendar, wherever it was spent.
public struct PlayDay: Codable, Comparable, Hashable, Sendable {
    public var year: Int
    public var month: Int
    public var day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// The day of `date` on `calendar`'s clock.
    public init(_ date: Date, calendar: Calendar) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    /// Noon, which every day has: some days start at 1 AM.
    public func noon(in calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) ?? .distantPast
    }

    public func adding(_ count: Int, _ unit: Calendar.Component = .day, calendar: Calendar) -> PlayDay {
        PlayDay(calendar.date(byAdding: unit, value: count, to: noon(in: calendar)) ?? .distantPast, calendar: calendar)
    }

    public static func < (lhs: PlayDay, rhs: PlayDay) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }
}

/// What the Activity tab shows at a time.
public enum ActivityScale: String, CaseIterable, Identifiable, Sendable {
    case week, month, year, all
    public var id: String { rawValue }
}

/// One week, month or year.
public struct ActivityPeriod: Equatable, Sendable {
    public let scale: ActivityScale
    public let first: PlayDay
    public let last: PlayDay

    /// The week, month or year `day` is in. Weeks start on the calendar's
    /// first weekday. `.all` has no days of its own and gives the year.
    public init(_ scale: ActivityScale, containing day: PlayDay, calendar: Calendar) {
        self.scale = scale
        switch scale {
        case .week:
            let weekday = calendar.component(.weekday, from: day.noon(in: calendar))
            first = day.adding(-((weekday - calendar.firstWeekday + 7) % 7), calendar: calendar)
            last = first.adding(6, calendar: calendar)
        case .month:
            first = PlayDay(year: day.year, month: day.month, day: 1)
            last = first.adding(1, .month, calendar: calendar).adding(-1, calendar: calendar)
        case .year, .all:
            first = PlayDay(year: day.year, month: 1, day: 1)
            last = PlayDay(year: day.year, month: 12, day: 31)
        }
    }

    public func contains(_ day: PlayDay) -> Bool { first <= day && day <= last }

    public func moved(by count: Int, calendar: Calendar) -> ActivityPeriod {
        let day: PlayDay
        switch scale {
        case .week: day = first.adding(7 * count, calendar: calendar)
        case .month: day = first.adding(count, .month, calendar: calendar)
        case .year, .all: day = PlayDay(year: first.year + count, month: 1, day: 1)
        }
        return ActivityPeriod(scale, containing: day, calendar: calendar)
    }

    public func days(calendar: Calendar) -> [PlayDay] {
        var days: [PlayDay] = []
        var day = first
        while day <= last {
            days.append(day)
            day = day.adding(1, calendar: calendar)
        }
        return days
    }
}

/// The play log by day, for the Activity tab.
///
/// A session that runs past midnight counts in both days, and as a launch on
/// the day it started. Sessions under a minute count as launches only. Days
/// are the ones on the clock where the game was played.
public struct PlayActivity: Equatable, Sendable {
    /// The part of a session that fell on one day.
    public struct Part: Equatable, Identifiable, Sendable {
        public var sessionID: UUID
        public var gameID: UUID
        public var title: String
        public var engine: String
        public var start: Date
        public var end: Date
        public var seconds: Int
        public var timeZone: TimeZone

        /// A session has one part a day at most, and days are shown singly.
        public var id: UUID { sessionID }
    }

    public struct GameTime: Equatable, Identifiable, Sendable {
        public var gameID: UUID
        public var seconds: Int
        public var id: UUID { gameID }

        public init(gameID: UUID, seconds: Int) {
            self.gameID = gameID
            self.seconds = seconds
        }
    }

    public struct Summary: Equatable, Sendable {
        public var seconds = 0
        /// The games played, longest first.
        public var games: [GameTime] = []
        public var activeDays = 0
        public var launches = 0
    }

    private struct Day: Equatable, Sendable {
        var parts: [Part] = []
        var launches = 0
        var seconds: Int { parts.reduce(0) { $0 + $1.seconds } }
    }

    public static let minimumSeconds = 60

    private var days: [PlayDay: Day] = [:]
    /// Titles as last written, for games no longer in the library.
    private var names: [UUID: (title: String, engine: String)] = [:]
    /// The day the log began.
    public private(set) var firstDay: PlayDay?

    public init() {}

    public init(_ log: PlayLog) {
        for session in log.sessions.sorted(by: { $0.startedAt < $1.startedAt }) {
            let zone = TimeZone(identifier: session.timeZone) ?? .current
            let calendar = Self.calendar(in: zone)
            names[session.gameID] = (session.title, session.engine)
            let opened = PlayDay(session.startedAt, calendar: calendar)
            days[opened, default: Day()].launches += 1
            firstDay = min(firstDay ?? opened, opened)
            guard session.seconds >= Self.minimumSeconds else { continue }

            var parts: [PlayDay: Part] = [:]
            for stretch in session.stretches {
                for piece in Self.split(stretch, calendar: calendar) {
                    let day = PlayDay(piece.start, calendar: calendar)
                    if var part = parts[day] {
                        part.end = piece.end
                        part.seconds += piece.seconds
                        parts[day] = part
                    } else {
                        parts[day] = Part(
                            sessionID: session.id, gameID: session.gameID, title: session.title,
                            engine: session.engine, start: piece.start, end: piece.end,
                            seconds: piece.seconds, timeZone: zone
                        )
                    }
                }
            }
            for (day, part) in parts { days[day, default: Day()].parts.append(part) }
        }
    }

    public static func == (lhs: PlayActivity, rhs: PlayActivity) -> Bool {
        lhs.days == rhs.days && lhs.firstDay == rhs.firstDay
            && lhs.names.mapValues(\.title) == rhs.names.mapValues(\.title)
    }

    /// Days and months are counted the Gregorian way, also on a device set to
    /// another calendar; only the week's first day follows the device.
    public static func calendar(in zone: TimeZone = .current) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        calendar.firstWeekday = Calendar.current.firstWeekday
        return calendar
    }

    private static func split(_ stretch: PlayStretch, calendar: Calendar) -> [PlayStretch] {
        var pieces: [PlayStretch] = []
        var start = stretch.start
        var left = stretch.seconds
        while left > 0 {
            guard let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: start)) else { break }
            let today = min(left, max(1, Int(next.timeIntervalSince(start).rounded(.up))))
            pieces.append(PlayStretch(start: start, seconds: today))
            left -= today
            start = next
        }
        return pieces
    }

    // MARK: Reading

    /// Nothing but launches under a minute, or nothing at all.
    public var isEmpty: Bool { !days.values.contains { !$0.parts.isEmpty } }

    public func name(of gameID: UUID) -> (title: String, engine: String)? { names[gameID] }

    /// The sessions of one day, in the order they were played.
    public func parts(on day: PlayDay) -> [Part] { days[day]?.parts ?? [] }

    public func seconds(on day: PlayDay) -> Int { days[day]?.seconds ?? 0 }

    public func summary(from first: PlayDay, through last: PlayDay) -> Summary {
        var summary = Summary()
        var games: [UUID: Int] = [:]
        for (day, content) in days where first <= day && day <= last {
            let seconds = content.seconds
            summary.seconds += seconds
            summary.launches += content.launches
            if seconds >= Self.minimumSeconds { summary.activeDays += 1 }
            for part in content.parts { games[part.gameID, default: 0] += part.seconds }
        }
        summary.games = Self.ranked(games)
        return summary
    }

    public func summary(of period: ActivityPeriod) -> Summary { summary(from: period.first, through: period.last) }

    public func summary(on day: PlayDay) -> Summary { summary(from: day, through: day) }

    /// Days played since the log began.
    public var activeDays: Int { days.values.filter { $0.seconds >= Self.minimumSeconds }.count }

    /// Longest first; equal times in a fixed order, so lists don't jump.
    public static func ranked(_ games: [UUID: Int]) -> [GameTime] {
        games.map { GameTime(gameID: $0.key, seconds: $0.value) }
            .sorted { ($0.seconds, $1.gameID.uuidString) > ($1.seconds, $0.gameID.uuidString) }
    }
}
