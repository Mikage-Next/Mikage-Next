import XCTest
@testable import VNCore

final class LibraryFilterTests: XCTestCase {
    private func game(
        _ title: String,
        _ engine: EngineID,
        status: PlayStatus? = nil,
        played: Bool = false,
        hours: Int? = nil,
        developer: String? = nil
    ) -> GameRecord {
        var link: GameLink?
        if hours != nil || developer != nil {
            link = GameLink(vndbID: "v1", metadata: LinkedMetadata(
                developer: developer,
                lengths: hours.map { [PlayLength(source: "vndb", minutes: $0 * 60, votes: 3)] } ?? []
            ))
        }
        return GameRecord(
            title: title,
            engine: engine,
            folderName: title,
            lastPlayedAt: played ? Date() : nil,
            launchCount: played ? 1 : 0,
            availability: .ready,
            link: link,
            listEntry: ListEntry(status: status)
        )
    }

    private var games: [GameRecord] {
        [
            game("A", .bgi, status: .playing, played: true, hours: 50, developer: "Makura"),
            game("B", .bgi, status: .finished, played: true, hours: 30, developer: "KeroQ"),
            game("C", .cmvs, status: .finished, played: true, hours: 9, developer: " KeroQ "),
            game("D", .renpy)
        ]
    }

    private func titles(_ filter: LibraryFilter) -> [String] {
        games.filter(filter.matches).map(\.title)
    }

    func testChoicesWidenInAGroupAndNarrowAcrossGroups() {
        var filter = LibraryFilter()
        XCTAssertFalse(filter.isActive)
        XCTAssertEqual(titles(filter), ["A", "B", "C", "D"])
        filter.statuses = [.playing, .finished]
        XCTAssertEqual(titles(filter), ["A", "B", "C"])
        filter.engines = [.bgi]
        XCTAssertEqual(titles(filter), ["A", "B"])
        filter.lengths = [.over30Hours]
        XCTAssertEqual(titles(filter), ["A"])
        XCTAssertTrue(filter.isActive)
        XCTAssertEqual(filter.count, 4)
    }

    func testGamesWithoutAStatusLengthOrDeveloper() {
        var filter = LibraryFilter()
        filter.statuses = [.noStatus]
        XCTAssertEqual(titles(filter), ["D"])
        filter = LibraryFilter()
        filter.played = .notPlayed
        XCTAssertEqual(titles(filter), ["D"])
        filter = LibraryFilter()
        filter.lengths = Set(LibraryFilter.Length.allCases)
        XCTAssertEqual(titles(filter), ["A", "B", "C"])
        filter = LibraryFilter()
        filter.developers = ["KeroQ"]
        XCTAssertEqual(titles(filter), ["B", "C"])
    }

    func testLengthBoundaries() {
        XCTAssertEqual(LibraryFilter.Length(minutes: 599), .under10Hours)
        XCTAssertEqual(LibraryFilter.Length(minutes: 600), .from10To30Hours)
        XCTAssertEqual(LibraryFilter.Length(minutes: 1800), .from10To30Hours)
        XCTAssertEqual(LibraryFilter.Length(minutes: 1801), .over30Hours)
    }

    func testCountsFollowTheOtherGroupsButNotTheirOwn() {
        var filter = LibraryFilter()
        filter.statuses = [.playing]
        filter.engines = [.bgi]
        let options = LibraryFilterOptions(games: games, filter: filter)
        // Under BGI, whatever the status.
        XCTAssertEqual(options.statuses, [.playing: 1, .finished: 1, .noStatus: 0])
        // Under Playing, whatever the engine.
        XCTAssertEqual(options.engines, [.bgi: 1, .cmvs: 0, .renpy: 0])
        // Under both.
        XCTAssertEqual(options.developers, ["Makura": 1, "KeroQ": 0])
        XCTAssertEqual(options.played, [.played: 1, .notPlayed: 0])
    }

    func testAChoiceNoGameHasAnymoreIsStillListed() {
        var filter = LibraryFilter()
        filter.engines = [.siglus]
        let options = LibraryFilterOptions(games: games, filter: filter)
        XCTAssertEqual(options.engines[.siglus], 0)
        XCTAssertNil(options.engines[.kirikiri])
        XCTAssertTrue(titles(filter).isEmpty)
    }
}
