import XCTest
@testable import VNCore

final class PlayLogTests: XCTestCase {
    private var root: URL!
    private let tokyo = TimeZone(identifier: "Asia/Tokyo")!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    private func session(
        _ start: String, seconds: Int, game: UUID = UUID(), title: String = "Game", zone: TimeZone? = nil
    ) -> PlaySession {
        let start = date(start)
        return PlaySession(
            gameID: game, title: title, engine: .kirikiri, startedAt: start,
            endedAt: start.addingTimeInterval(TimeInterval(seconds)), timeZone: zone ?? tokyo,
            stretches: [PlayStretch(start: start, seconds: seconds)], ending: .quit
        )
    }

    private func activity(_ sessions: [PlaySession]) -> PlayActivity {
        var log = PlayLog()
        log.sessions = sessions
        return PlayActivity(log)
    }

    // MARK: Counting

    func testSecondsAreCountedInStretches() {
        var session = PlaySession(gameID: UUID(), title: "A", engine: .renpy, startedAt: date("2027-01-02T10:00:00Z"))
        let start = session.startedAt
        for second in 1...5 { session.count(at: start.addingTimeInterval(TimeInterval(second)), resuming: false) }
        session.count(at: start.addingTimeInterval(600), resuming: true)
        session.count(at: start.addingTimeInterval(601), resuming: false)

        XCTAssertEqual(session.seconds, 7)
        XCTAssertEqual(session.stretches, [
            PlayStretch(start: start, seconds: 5),
            PlayStretch(start: start.addingTimeInterval(599), seconds: 2)
        ])
        XCTAssertEqual(session.endedAt, start.addingTimeInterval(601))
    }

    // MARK: Files

    func testTheLogReadsBackWhatWasWritten() throws {
        let store = PlayLogStore(root: root)
        let first = session("2027-01-02T10:00:00Z", seconds: 90)
        let second = session("2027-01-02T12:00:00Z", seconds: 30)
        try store.close(first)
        try store.close(second)
        store.add(PlayChange(at: first.startedAt, gameID: first.gameID, title: "Game", kind: .status, value: "finished"))
        store.waitForWrites()

        let log = PlayLogStore(root: root).load()
        XCTAssertEqual(log.sessions, [first, second])
        XCTAssertEqual(log.changes.map(\.value), ["finished"])
    }

    func testALineCutShortOrUnknownCostsOnlyItself() throws {
        let store = PlayLogStore(root: root)
        let first = session("2027-01-02T10:00:00Z", seconds: 90)
        let second = session("2027-01-02T12:00:00Z", seconds: 90)
        try store.close(first)
        let handle = try FileHandle(forWritingTo: store.logURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"later\":{\"a\":1}}\n{\"session\":{\"id\":\"".utf8))
        try handle.close()
        try store.close(second)

        XCTAssertEqual(store.load().sessions, [first, second])
    }

    func testTheOpenSessionSurvivesAndIsGoneOnceClosed() throws {
        let store = PlayLogStore(root: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let open = session("2027-01-02T10:00:00Z", seconds: 90)
        store.saveOpen(open)
        XCTAssertEqual(PlayLogStore(root: root).openSession(), open)

        try store.close(open)
        // A write that was still waiting must not bring it back.
        store.saveOpen(open)
        XCTAssertNil(store.openSession())
        XCTAssertEqual(store.load().sessions, [open])
    }

    func testAGameIsNotedAgainOnlyWhenItChanged() throws {
        let store = PlayLogStore(root: root)
        var record = GameRecord(title: "A", engine: .fvp, folderName: "A", playTime: 500, launchCount: 4)
        store.note(PlayedGame(record))
        record.playTime = 900
        record.launchCount = 5
        store.note(PlayedGame(record))
        store.waitForWrites()
        XCTAssertEqual(try lines(store), 1)

        record.link = GameLink(vndbID: "v17", metadata: LinkedMetadata(developer: "Studio", tags: ["Drama"]))
        PlayLogStore(root: root).note(PlayedGame(record))
        let other = PlayLogStore(root: root)
        other.note(PlayedGame(record))
        other.waitForWrites()
        let game = try XCTUnwrap(other.load().games[record.id])
        XCTAssertEqual(game.developer, "Studio")
        XCTAssertEqual(game.tags, ["Drama"])
        // From before the log, whatever was played since.
        XCTAssertEqual(game.earlierPlayTime, 500)
        XCTAssertEqual(game.earlierLaunches, 4)
    }

    private func lines(_ store: PlayLogStore) throws -> Int {
        try String(contentsOf: store.logURL, encoding: .utf8).split(separator: "\n").count
    }

    // MARK: By day

    func testASessionPastMidnightCountsInBothDaysAndAsOneLaunch() {
        // 23:30 to 00:45 in Tokyo.
        let played = activity([session("2027-01-02T14:30:00Z", seconds: 75 * 60)])
        let saturday = played.summary(on: PlayDay(year: 2027, month: 1, day: 2))
        let sunday = played.summary(on: PlayDay(year: 2027, month: 1, day: 3))

        XCTAssertEqual(saturday.seconds, 30 * 60)
        XCTAssertEqual(saturday.launches, 1)
        XCTAssertEqual(sunday.seconds, 45 * 60)
        XCTAssertEqual(sunday.launches, 0)
        XCTAssertEqual(sunday.activeDays, 1)
        XCTAssertEqual(
            played.parts(on: PlayDay(year: 2027, month: 1, day: 3)).first?.start, date("2027-01-02T15:00:00Z")
        )
    }

    func testAMomentInAGameIsALaunchButNotAnActiveDay() {
        let played = activity([session("2027-01-02T03:00:00Z", seconds: 40)])
        let summary = played.summary(on: PlayDay(year: 2027, month: 1, day: 2))
        XCTAssertEqual(summary.launches, 1)
        XCTAssertEqual(summary.activeDays, 0)
        XCTAssertEqual(summary.seconds, 0)
        XCTAssertEqual(summary.games, [])
        XCTAssertTrue(played.isEmpty)
    }

    func testDaysFollowTheClockWhereItWasPlayed() {
        let newYork = TimeZone(identifier: "America/New_York")!
        let played = activity([session("2027-01-02T03:00:00Z", seconds: 600, zone: newYork)])
        XCTAssertEqual(played.seconds(on: PlayDay(year: 2027, month: 1, day: 1)), 600)
    }

    func testGamesAreRankedByTime() {
        let short = UUID(), long = UUID()
        let played = activity([
            session("2027-01-02T01:00:00Z", seconds: 600, game: short),
            session("2027-01-02T03:00:00Z", seconds: 500, game: long),
            session("2027-01-03T03:00:00Z", seconds: 500, game: long)
        ])
        let week = ActivityPeriod(.month, containing: PlayDay(year: 2027, month: 1, day: 2), calendar: PlayActivity.calendar(in: tokyo))
        XCTAssertEqual(played.summary(of: week).games.map(\.gameID), [long, short])
        XCTAssertEqual(played.summary(of: week).activeDays, 2)
        XCTAssertEqual(played.firstDay, PlayDay(year: 2027, month: 1, day: 2))
    }

    // MARK: Periods

    func testWeeksStartOnTheCalendarsFirstDay() {
        var calendar = PlayActivity.calendar(in: tokyo)
        let saturday = PlayDay(year: 2027, month: 1, day: 2)
        calendar.firstWeekday = 2
        XCTAssertEqual(ActivityPeriod(.week, containing: saturday, calendar: calendar).first, PlayDay(year: 2026, month: 12, day: 28))
        XCTAssertEqual(ActivityPeriod(.week, containing: saturday, calendar: calendar).last, PlayDay(year: 2027, month: 1, day: 3))
        calendar.firstWeekday = 1
        XCTAssertEqual(ActivityPeriod(.week, containing: saturday, calendar: calendar).first, PlayDay(year: 2026, month: 12, day: 27))
        calendar.firstWeekday = 7
        XCTAssertEqual(ActivityPeriod(.week, containing: saturday, calendar: calendar).first, saturday)
    }

    func testMonthsAndYearsMoveAcrossTheirEdges() {
        let calendar = PlayActivity.calendar(in: tokyo)
        let january = ActivityPeriod(.month, containing: PlayDay(year: 2027, month: 1, day: 31), calendar: calendar)
        XCTAssertEqual(january.days(calendar: calendar).count, 31)
        XCTAssertEqual(january.moved(by: 1, calendar: calendar).last, PlayDay(year: 2027, month: 2, day: 28))
        XCTAssertEqual(january.moved(by: -1, calendar: calendar).first, PlayDay(year: 2026, month: 12, day: 1))
        let year = ActivityPeriod(.year, containing: PlayDay(year: 2027, month: 6, day: 1), calendar: calendar)
        XCTAssertEqual(year.moved(by: -1, calendar: calendar).last, PlayDay(year: 2026, month: 12, day: 31))
    }

    func testAWeekKeepsSevenDaysWhenTheClocksChange() {
        let calendar = PlayActivity.calendar(in: TimeZone(identifier: "America/New_York")!)
        let week = ActivityPeriod(.week, containing: PlayDay(year: 2027, month: 3, day: 14), calendar: calendar)
        XCTAssertEqual(Set(week.days(calendar: calendar)).count, 7)
    }
}
