// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import VNCore

final class SavesAndPatchesTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SavesPatches-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ text: String, _ path: String, in folder: URL) throws {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ path: String, in folder: URL) -> String? {
        (try? Data(contentsOf: folder.appendingPathComponent(path))).flatMap { String(data: $0, encoding: .utf8) }
    }

    // MARK: Save files

    func testSaveFilesListsNewestFirstWithSubfolders() throws {
        let saves = root.appendingPathComponent("savedata")
        try write("a", "save1.dat", in: saves)
        try write("bb", "sub/save2.dat", in: saves)
        try write("x", ".hidden", in: saves)
        let old = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: saves.appendingPathComponent("save1.dat").path)
        let files = SaveFiles.list(in: saves)
        XCTAssertEqual(files.map(\.relativePath), ["sub/save2.dat", "save1.dat"])
        XCTAssertEqual(files.first?.byteCount, 2)
    }

    func testImportRootFindsSavedataAndWrapperFolders() throws {
        let exported = root.appendingPathComponent("export")
        try write("1", "savedata/a.sav", in: exported)
        XCTAssertEqual(SaveFiles.importRoot(in: exported).lastPathComponent, "savedata")

        let wrapped = root.appendingPathComponent("wrapped")
        try write("1", "Game Saves/a.sav", in: wrapped)
        XCTAssertEqual(SaveFiles.importRoot(in: wrapped).lastPathComponent, "Game Saves")

        // A BSXX game's save folder as the PC version keeps it.
        let pc = root.appendingPathComponent("SNK2")
        try write("1", "SNK2/save/no001", in: pc)
        XCTAssertEqual(SaveFiles.importRoot(in: pc).lastPathComponent, "save")

        let plain = root.appendingPathComponent("plain")
        try write("1", "a.sav", in: plain)
        try write("2", "b.sav", in: plain)
        XCTAssertEqual(SaveFiles.importRoot(in: plain).lastPathComponent, "plain")
    }

    func testMergeReplacesSameNamesAndKeepsOthers() throws {
        let saves = root.appendingPathComponent("savedata")
        try write("old", "a.sav", in: saves)
        try write("keep", "b.sav", in: saves)
        let incoming = root.appendingPathComponent("in")
        try write("new", "a.sav", in: incoming)
        try write("c", "dir/c.sav", in: incoming)
        XCTAssertEqual(try SaveFiles.merge(from: incoming, into: saves), 2)
        XCTAssertEqual(read("a.sav", in: saves), "new")
        XCTAssertEqual(read("b.sav", in: saves), "keep")
        XCTAssertEqual(read("dir/c.sav", in: saves), "c")
    }

    // MARK: Backups

    func testBackupSkipsEmptySavesAndKeepsFive() throws {
        let saves = root.appendingPathComponent("savedata")
        let store = SaveBackupStore(root: root.appendingPathComponent("backups"))
        XCTAssertNil(try store.backUp(saves, reason: .manual))
        try write("1", "a.sav", in: saves)
        for index in 0..<7 {
            try store.backUp(saves, reason: .manual, date: Date(timeIntervalSince1970: Double(1_000 + index)))
        }
        let list = store.list()
        XCTAssertEqual(list.count, SaveBackupStore.keep)
        XCTAssertEqual(list.first?.date, Date(timeIntervalSince1970: 1_006))
        XCTAssertEqual(list.last?.date, Date(timeIntervalSince1970: 1_002))
        XCTAssertEqual(list.first?.fileCount, 1)
    }

    func testRestoreReplacesSavesAndBacksUpCurrent() throws {
        let saves = root.appendingPathComponent("savedata")
        let store = SaveBackupStore(root: root.appendingPathComponent("backups"))
        try write("v1", "a.sav", in: saves)
        let first = try XCTUnwrap(try store.backUp(saves, reason: .manual, date: Date(timeIntervalSince1970: 10)))
        try write("v2", "a.sav", in: saves)
        try write("extra", "b.sav", in: saves)
        let before = try store.restore(first, into: saves, date: Date(timeIntervalSince1970: 20))
        XCTAssertEqual(before?.reason, .beforeRestore)
        XCTAssertEqual(read("a.sav", in: saves), "v1")
        XCTAssertNil(read("b.sav", in: saves))
        XCTAssertEqual(store.list().count, 2)
        let undo = try XCTUnwrap(before)
        try store.restore(undo, into: saves, date: Date(timeIntervalSince1970: 30))
        XCTAssertEqual(read("b.sav", in: saves), "extra")
    }

    func testRestoreKeepsTheBackupBeingRestoredWhenFull() throws {
        let saves = root.appendingPathComponent("savedata")
        let store = SaveBackupStore(root: root.appendingPathComponent("backups"))
        try write("oldest", "a.sav", in: saves)
        try store.backUp(saves, reason: .manual, date: Date(timeIntervalSince1970: 1))
        for index in 2...5 {
            try write("v\(index)", "a.sav", in: saves)
            try store.backUp(saves, reason: .manual, date: Date(timeIntervalSince1970: Double(index)))
        }
        let oldest = try XCTUnwrap(store.list().last)
        try store.restore(oldest, into: saves, date: Date(timeIntervalSince1970: 9))
        XCTAssertEqual(read("a.sav", in: saves), "oldest")
        XCTAssertEqual(store.list().count, SaveBackupStore.keep)
    }

    // MARK: Patches

    func testLanguageFromNames() {
        XCTAssertEqual(Patches.language(of: "SiglusEngineCHS.exe"), "zh-Hans")
        XCTAssertEqual(Patches.language(of: "SiglusEngine_CHT.exe"), "zh-Hant")
        XCTAssertEqual(Patches.language(of: "Game_EN.exe"), "en")
        XCTAssertNil(Patches.language(of: "Scene.pck"))
    }

    func testContentRootStepsIntoWrappersButNotGameFolders() throws {
        let game = root.appendingPathComponent("Game")
        try write("x", "Pk/data.pk", in: game)
        let wrapped = root.appendingPathComponent("stage1")
        try write("x", "Game_CHS/Game_CHS/SiglusEngineCHS.exe", in: wrapped)
        XCTAssertEqual(Patches.contentRoot(of: wrapped, gameDirectory: game).lastPathComponent, "Game_CHS")
        XCTAssertTrue(FileManager.default.fileExists(atPath: Patches.contentRoot(of: wrapped, gameDirectory: game).appendingPathComponent("SiglusEngineCHS.exe").path))

        let pkOnly = root.appendingPathComponent("stage2")
        try write("y", "Pk/chs.pk", in: pkOnly)
        XCTAssertEqual(Patches.contentRoot(of: pkOnly, gameDirectory: game), pkOnly)
    }

    func testPlanMarksReplacementsAndSkipsSavedata() throws {
        let game = root.appendingPathComponent("Game")
        try write("orig", "mov/op.mpg", in: game)
        try write("pck", "Scene.pck", in: game)
        let patch = root.appendingPathComponent("patch")
        try write("exe", "SiglusEngineCHS.exe", in: patch)
        try write("chs", "Scene.chs", in: patch)
        try write("new", "mov/op.mpg", in: patch)
        try write("save", "savedata/a.sav", in: patch)
        let plan = try Patches.plan(name: "Game_CHS.zip", source: patch, gameDirectory: game)
        XCTAssertEqual(plan.files.map(\.relativePath), ["SiglusEngineCHS.exe", "Scene.chs", "mov/op.mpg"])
        XCTAssertEqual(plan.files.map(\.replaces), [false, false, true])
        XCTAssertTrue(plan.files[0].looksLikeStartup)
        XCTAssertEqual(plan.language, "zh-Hans")
        XCTAssertEqual(plan.replacedCount, 1)
    }

    func testPlanSkipsTheEnginesOwnSaveFolder() throws {
        let game = root.appendingPathComponent("Game")
        try FileManager.default.createDirectory(at: game, withIntermediateDirectories: true)
        let patch = root.appendingPathComponent("patch")
        try write("dat", "bsxx.dat", in: patch)
        try write("s", "SAVE/slot1", in: patch)
        let plan = try Patches.plan(name: "chs.zip", source: patch, gameDirectory: game, savesFolder: "save")
        XCTAssertEqual(plan.files.map(\.relativePath), ["bsxx.dat"])
    }

    func testPlanOfNothingFails() throws {
        let game = root.appendingPathComponent("Game")
        try FileManager.default.createDirectory(at: game, withIntermediateDirectories: true)
        let patch = root.appendingPathComponent("patch")
        try write("save", "savedata/a.sav", in: patch)
        XCTAssertThrowsError(try Patches.plan(name: "x", source: patch, gameDirectory: game)) {
            XCTAssertEqual($0 as? PatchError, .empty)
        }
    }

    func testInstallAndRemoveRestoresOriginals() throws {
        let game = root.appendingPathComponent("Game")
        try write("orig", "mov/op.mpg", in: game)
        try write("cfg", "bsxx.cfg", in: game)
        let patch = root.appendingPathComponent("patch")
        try write("new", "mov/op.mpg", in: patch)
        try write("cfg-chs", "bsxx.cfg", in: patch)
        try write("added", "extra/deep/new.bin", in: patch)
        let store = PatchStore(root: root.appendingPathComponent("patches"))
        let plan = try Patches.plan(name: "chs.zip", source: patch, gameDirectory: game)
        let installed = try store.install(plan, into: game, engine: .bsxx)
        XCTAssertEqual(read("mov/op.mpg", in: game), "new")
        XCTAssertEqual(read("bsxx.cfg", in: game), "cfg-chs")
        XCTAssertEqual(read("extra/deep/new.bin", in: game), "added")
        XCTAssertEqual(Set(installed.replaced), ["mov/op.mpg", "bsxx.cfg"])
        XCTAssertEqual(store.list(), [installed])

        try store.remove(installed, from: game)
        XCTAssertEqual(read("mov/op.mpg", in: game), "orig")
        XCTAssertEqual(read("bsxx.cfg", in: game), "cfg")
        XCTAssertFalse(FileManager.default.fileExists(atPath: game.appendingPathComponent("extra").path))
        XCTAssertTrue(store.list().isEmpty)
    }

    func testInstallFindsTheStartupFileItAdds() throws {
        let game = root.appendingPathComponent("Game")
        // A KiriKiri game: data.xp3 is the original; the patch adds a
        // named start archive.
        let xp3 = Data([0x58, 0x50, 0x33, 0x0D, 0x0A, 0x20, 0x0A, 0x1A, 0x8B, 0x67, 0x01]) + Data(repeating: 0, count: 64)
        try FileManager.default.createDirectory(at: game, withIntermediateDirectories: true)
        try xp3.write(to: game.appendingPathComponent("data.xp3"))
        let patch = root.appendingPathComponent("patch")
        try FileManager.default.createDirectory(at: patch, withIntermediateDirectories: true)
        try xp3.write(to: patch.appendingPathComponent("启动游戏.xp3"))
        let store = PatchStore(root: root.appendingPathComponent("patches"))
        let plan = try Patches.plan(name: "patch", source: patch, gameDirectory: game)
        let installed = try store.install(plan, into: game, engine: .kirikiri)
        XCTAssertEqual(installed.startup, "启动游戏.xp3")
        XCTAssertEqual(installed.language, "zh-Hans")
    }
}
