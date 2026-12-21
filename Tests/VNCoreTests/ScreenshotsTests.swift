// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import VNCore

final class ScreenshotsTests: XCTestCase {
    private var root: URL!
    private var store: ScreenshotStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Screenshots-\(UUID().uuidString)", isDirectory: true)
        store = ScreenshotStore(root: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testSaveListsNewestFirstAcrossGames() throws {
        let first = UUID()
        let second = UUID()
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try store.save(Data([1]), gameID: first, title: "One", date: old)
        try store.save(Data([2, 2]), gameID: second, title: "Two", date: old.addingTimeInterval(60))
        try store.save(Data([3]), gameID: first, title: "One", date: old.addingTimeInterval(120))

        let all = store.list()
        XCTAssertEqual(all.map(\.gameID), [first, second, first])
        XCTAssertEqual(all[1].byteCount, 2)
        XCTAssertEqual(store.list(gameID: first).count, 2)
        XCTAssertEqual(store.count(gameID: second), 1)
        XCTAssertEqual(store.title(for: second), "Two")
        XCTAssertTrue(all.allSatisfy { $0.url.pathExtension == "png" })
    }

    func testSameSecondGetsANewName() throws {
        let game = UUID()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let a = try store.save(Data([1]), gameID: game, title: "Game", date: date)
        let b = try store.save(Data([2]), gameID: game, title: "Game", date: date)
        XCTAssertNotEqual(a.url, b.url)
        XCTAssertTrue(b.url.lastPathComponent.hasPrefix("Screenshot "))
        XCTAssertTrue(b.url.deletingPathExtension().lastPathComponent.hasSuffix(" 2"))
    }

    func testTitleFollowsTheLatestName() throws {
        let game = UUID()
        _ = try store.newFileURL(gameID: game, title: "Old Name")
        _ = try store.newFileURL(gameID: game, title: "New Name")
        XCTAssertEqual(store.title(for: game), "New Name")
        // Nothing written yet: an engine fills the file in.
        XCTAssertEqual(store.list(gameID: game).count, 0)
    }

    func testDeleteRemovesEmptyGameFolderAndIgnoresOutsideFiles() throws {
        let game = UUID()
        let shot = try store.save(Data([1]), gameID: game, title: "Game")
        let outside = root.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString).png")
        try Data([9]).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }

        try store.delete([shot, Screenshot(url: outside, gameID: nil, date: Date(), byteCount: 1)])
        XCTAssertFalse(FileManager.default.fileExists(atPath: shot.url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.folder(for: game).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
        XCTAssertTrue(store.list().isEmpty)
    }
}
