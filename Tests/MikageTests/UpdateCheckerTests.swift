import XCTest
@testable import Mikage
@testable import VNCore

@MainActor
final class UpdateCheckerTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    private var answer: Result<AppRelease, Error>!
    private var asked = 0

    override func setUpWithError() throws {
        suite = "moe.cheney233.mikage.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        answer = .success(release("0.3.0"))
        asked = 0
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func release(_ version: String) -> AppRelease {
        AppRelease(
            version: version, publishedAt: nil,
            pageURL: URL(string: "https://github.com/Mikage-Next/Mikage-Next/releases/tag/v\(version)")!,
            ipaURL: nil, ipaSize: nil, body: ""
        )
    }

    private func checker(_ current: String = "0.2.0") -> UpdateChecker {
        UpdateChecker(currentVersion: current, defaults: defaults) { [unowned self] in
            self.asked += 1
            return try self.answer.get()
        }
    }

    func testChecksOnceADayAndNeverDuringAGame() async {
        let updates = checker(), start = Date()
        await updates.checkIfDue(playing: true, now: start)
        XCTAssertEqual(asked, 0)
        await updates.checkIfDue(playing: false, now: start)
        await updates.checkIfDue(playing: false, now: start.addingTimeInterval(80_000))
        XCTAssertEqual(asked, 1)
        await checker().checkIfDue(playing: false, now: start.addingTimeInterval(80_000))
        XCTAssertEqual(asked, 1, "the next launch remembers")
        await updates.checkIfDue(playing: false, now: start.addingTimeInterval(90_000))
        XCTAssertEqual(asked, 2)
    }

    func testAFailureIsOnlyShownWhenAskedFor() async {
        answer = .failure(URLError(.notConnectedToInternet))
        let updates = checker(), start = Date()
        await updates.checkIfDue(playing: false, now: start)
        XCTAssertFalse(updates.failed)
        XCTAssertNil(updates.lastChecked)
        await updates.checkIfDue(playing: false, now: start.addingTimeInterval(60))
        XCTAssertEqual(asked, 1, "not again at once")
        await updates.checkNow()
        XCTAssertTrue(updates.failed)
        answer = .success(release("0.2.0"))
        await updates.checkNow()
        XCTAssertFalse(updates.failed)
        XCTAssertNotNil(updates.lastChecked)
        XCTAssertNil(updates.available)
        XCTAssertFalse(updates.wantsCapsule)
        XCTAssertEqual(updates.badge, 0)
    }

    func testCapsuleComesOnceThenTheBadgeUntilThePageIsOpened() async {
        let updates = checker()
        await updates.checkIfDue(playing: false)
        XCTAssertTrue(updates.wantsCapsule)
        updates.showCapsule()
        XCTAssertTrue(updates.showsCapsule)
        XCTAssertEqual(updates.badge, 0)
        updates.hideCapsule()
        XCTAssertFalse(updates.wantsCapsule)
        XCTAssertEqual(updates.badge, 1)

        let relaunched = checker()
        XCTAssertFalse(relaunched.wantsCapsule)
        XCTAssertEqual(relaunched.badge, 1)
        relaunched.markSeen()
        XCTAssertEqual(relaunched.badge, 0)
        XCTAssertEqual(relaunched.available?.version, "0.3.0", "the row stays until it is installed")

        answer = .success(release("0.4.0"))
        await relaunched.checkIfDue(playing: false, now: Date().addingTimeInterval(90_000))
        XCTAssertTrue(relaunched.wantsCapsule)
        XCTAssertNil(checker("0.4.0").available, "installed")
    }

    func testAskingInAboutNeedsNoCapsule() async {
        let updates = checker()
        await updates.checkNow()
        XCTAssertNotNil(updates.available)
        XCTAssertFalse(updates.wantsCapsule)
        XCTAssertEqual(updates.badge, 1)
    }
}
