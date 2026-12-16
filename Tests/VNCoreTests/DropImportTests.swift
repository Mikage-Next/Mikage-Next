import XCTest
@testable import VNCore

final class DropImportTests: XCTestCase {
    private var sandbox: URL!

    override func setUpWithError() throws {
        sandbox = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: sandbox)
    }

    /// Writes small files at these paths in the sandbox.
    private func make(_ files: [String]) throws {
        for path in files {
            let url = sandbox.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
    }

    private func url(_ path: String) -> URL { sandbox.appendingPathComponent(path) }

    func testSortsFoldersArchivesAndOthers() throws {
        try make([
            "Sakura/Scene.pck", "Sakura/Gameexe.dat",
            "Collection/A/Scene.pck", "Collection/Sub/B/Scene.pck", "Collection/notes.txt",
            "senren.part2.rar", "senren.part1.rar", "amatsu.7z",
            "koikake.part2.rar",
            "readme.txt"
        ])
        let contents = DropSorter.sort([
            url("Sakura"), url("Collection"),
            url("senren.part2.rar"), url("amatsu.7z"), url("senren.part1.rar"),
            url("koikake.part2.rar"), url("readme.txt")
        ])

        XCTAssertEqual(contents.folders.map(\.name), ["Sakura", "Collection"])
        XCTAssertFalse(contents.folders[0].isCollection)
        XCTAssertEqual(contents.folders[0].games.first?.engines, [.siglus])
        XCTAssertTrue(contents.folders[1].isCollection)
        XCTAssertEqual(contents.folders[1].games.map(\.name), ["A", "B"])

        XCTAssertEqual(contents.complete.map { $0.parts.map(\.lastPathComponent) },
                       [["senren.part1.rar", "senren.part2.rar"], ["amatsu.7z"]])
        XCTAssertEqual(contents.incomplete.map(\.missingPart), ["koikake.part1.rar"])
        XCTAssertEqual(contents.others.map(\.lastPathComponent), ["readme.txt"])
    }

    func testADroppedBSXXDiscImageIsAGame() throws {
        var bytes = [UInt8](repeating: 0, count: 24 * 2048)
        bytes.replaceSubrange(16 * 2048 + 1 ..< 16 * 2048 + 6, with: Array("CD001".utf8))
        bytes.replaceSubrange(20 * 2048 ..< 20 * 2048 + 10, with: Array("BSXX.DAT;1".utf8))
        try Data(bytes).write(to: url("ktjk.iso"))
        let contents = DropSorter.sort([url("ktjk.iso")])
        XCTAssertEqual(contents.others, [])
        XCTAssertEqual(contents.folders.flatMap(\.games).map(\.engines), [[.bsxx]])
        XCTAssertEqual(contents.folders.first?.games.first?.name, "ktjk")

        // Copied in, it gets a folder of its own.
        let repository = LibraryRepository(
            documentsRoot: sandbox.appendingPathComponent("Documents", isDirectory: true),
            metadataRoot: sandbox.appendingPathComponent("Metadata", isDirectory: true)
        )
        try repository.copyGameFolder(url("ktjk.iso"), folderName: "ktjk", engine: .bsxx) { _ in true }
        XCTAssertTrue(FileManager.default.fileExists(atPath: repository.gamesRoot.appendingPathComponent("ktjk/ktjk.iso").path))
    }

    func testUnrecognizedFolderIsOneGameWithoutEngine() throws {
        try make(["Mystery/data.bin"])
        let contents = DropSorter.sort([url("Mystery")])
        XCTAssertEqual(contents.folders.count, 1)
        XCTAssertFalse(contents.folders[0].isCollection)
        XCTAssertEqual(contents.folders[0].games.first?.engines, [])
    }

    func testAMissingPartDroppedLaterCompletesTheSet() throws {
        try make(["k.part2.rar", "k.part1.rar"])
        XCTAssertEqual(DropSorter.sort([url("k.part2.rar")]).incomplete.count, 1)
        let again = DropSorter.sort([url("k.part2.rar"), url("k.part1.rar")])
        XCTAssertTrue(again.incomplete.isEmpty)
        XCTAssertEqual(again.complete.first?.parts.map(\.lastPathComponent), ["k.part1.rar", "k.part2.rar"])
    }

    func testCopiesAGameFolderWithProgress() throws {
        try make(["Game/Scene.pck", "Game/bgm/a.ogg"])
        let documents = sandbox.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let repository = LibraryRepository(documentsRoot: documents, metadataRoot: sandbox.appendingPathComponent("meta"))
        var last: Int64 = 0
        try repository.copyGameFolder(url("Game"), folderName: "Game 2", engine: .siglus) { done in
            last = done
            return true
        }
        XCTAssertEqual(last, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: documents.appendingPathComponent("Game 2/bgm/a.ogg").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url("Game/Scene.pck").path), "the original stays")
    }

    func testCopiedGamesKeepTheDateTheyWereGiven() throws {
        try make(["A/Scene.pck", "B/Scene.pck"])
        let documents = sandbox.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let repository = LibraryRepository(documentsRoot: documents, metadataRoot: sandbox.appendingPathComponent("meta"))
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        // B finishes first but was picked second.
        try repository.copyGameFolder(url("B"), folderName: "B", engine: .siglus, addedAt: start.addingTimeInterval(-1)) { _ in true }
        try repository.copyGameFolder(url("A"), folderName: "A", engine: .siglus, addedAt: start) { _ in true }
        let records = try repository.load()
        XCTAssertEqual(records.first { $0.folderName == "A" }?.addedAt, start)
        XCTAssertEqual(records.first { $0.folderName == "B" }?.addedAt, start.addingTimeInterval(-1))
    }

    func testStoppingACopyAddsNothing() throws {
        try make(["Game/Scene.pck", "Game/b.bin"])
        let documents = sandbox.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let repository = LibraryRepository(documentsRoot: documents, metadataRoot: sandbox.appendingPathComponent("meta"))
        XCTAssertThrowsError(try repository.copyGameFolder(url("Game"), folderName: "Game", engine: .siglus) { _ in false })
        let left = try FileManager.default.contentsOfDirectory(atPath: documents.path).filter { !$0.hasPrefix(".") }
        XCTAssertEqual(left, [], "no game folder and no staging folder left")
    }
}
