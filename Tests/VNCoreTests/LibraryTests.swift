import XCTest
@testable import VNCore

final class LibraryTests: XCTestCase {
    private var sandbox: URL!
    private var documents: URL!
    private var metadata: URL!
    private var repository: LibraryRepository!

    override func setUpWithError() throws {
        sandbox = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        documents = sandbox.appendingPathComponent("Documents", isDirectory: true)
        metadata = sandbox.appendingPathComponent("Application Support/Mikage", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        repository = LibraryRepository(documentsRoot: documents, metadataRoot: metadata)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: sandbox)
    }

    private func directory(_ relativePath: String) throws -> URL {
        let result = sandbox.appendingPathComponent(relativePath, isDirectory: true)
        try FileManager.default.createDirectory(at: result, withIntermediateDirectories: true)
        return result
    }

    private func write(_ bytes: [UInt8], named name: String, in folder: URL) throws {
        try Data(bytes).write(to: folder.appendingPathComponent(name))
    }

    private func script(in folder: URL) throws {
        try Data("// sample".utf8).write(to: folder.appendingPathComponent("startup.tjs"))
    }

    private func xp3(named name: String, in folder: URL) throws {
        try write([0x58, 0x50, 0x33, 0x0D, 0x0A, 0x20, 0x0A, 0x1A, 0x8B, 0x67, 0x01], named: name, in: folder)
    }

    /// A minimal Windows executable: one PE section ending at 0x300, then
    /// an XP3 archive when `appendingXP3` is set.
    private func executable(named name: String, in folder: URL, appendingXP3: Bool = true) throws {
        var bytes = [UInt8](repeating: 0, count: 0x300)
        bytes[0] = 0x4D; bytes[1] = 0x5A
        bytes[0x3C] = 0x40
        bytes.replaceSubrange(0x40..<0x44, with: [0x50, 0x45, 0, 0])
        bytes[0x40 + 6] = 1
        // Section table right after the 20-byte COFF header (no optional header).
        bytes[0x58 + 16] = 0x00; bytes[0x58 + 17] = 0x01
        bytes[0x58 + 20] = 0x00; bytes[0x58 + 21] = 0x02
        if appendingXP3 {
            bytes += [0x58, 0x50, 0x33, 0x0D, 0x0A, 0x20, 0x0A, 0x1A, 0x8B, 0x67, 0x01]
        }
        try write(bytes, named: name, in: folder)
    }

    private func png(named name: String, in folder: URL) throws {
        let encoded = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        try XCTUnwrap(Data(base64Encoded: encoded)).write(to: folder.appendingPathComponent(name))
    }

    func testGamesLiveInDocumentsWithoutEngineFolders() throws {
        try repository.ensureStructure()
        _ = try repository.scan()
        for engine in EngineID.allCases {
            XCTAssertFalse(FileManager.default.fileExists(atPath: documents.appendingPathComponent(engine.documentsDirectoryName).path))
        }
        XCTAssertEqual(repository.gamesRoot.standardizedFileURL, documents.standardizedFileURL)
        XCTAssertTrue(repository.libraryURL.path.hasPrefix(metadata.path))
    }

    func testScanUsesDirectChildrenOnlyAndSkipsUnrecognizedFolders() throws {
        try repository.ensureStructure()
        let wrapper = repository.gamesRoot.appendingPathComponent("Wrapper")
        let nested = wrapper.appendingPathComponent("Nested/Game")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try script(in: nested)

        XCTAssertTrue(try repository.scan().active.isEmpty)
    }

    func testKnownFolderKeepsItsEngineWhenNothingIsDetected() throws {
        try repository.ensureStructure()
        let folder = repository.gamesRoot.appendingPathComponent("Broken")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try repository.save([GameRecord(title: "Broken", engine: .kirikiri, folderName: "Broken", availability: .missing)])

        let game = try repository.scan().active[0]
        XCTAssertEqual(game.engine, .kirikiri)
        XCTAssertEqual(game.availability, .invalid(String(localized: "No valid startup.tjs or XP3 found")))
    }

    func testImportKeepsTheChosenEngine() throws {
        let source = try directory("Upload/Unrecognized")
        try Data("readme".utf8).write(to: source.appendingPathComponent("readme.txt"))
        try repository.importFolder(source, engine: .artemis)
        let game = try repository.scan().active[0]
        XCTAssertEqual(game.engine, .artemis)
        XCTAssertEqual(game.folderName, "Unrecognized")
    }

    func testEngineFoldersMoveIntoDocumentsOnce() throws {
        let fm = FileManager.default
        let krkrGame = documents.appendingPathComponent("krkr/Example", isDirectory: true)
        let onsGame = documents.appendingPathComponent("ons/Example", isDirectory: true)
        try fm.createDirectory(at: krkrGame, withIntermediateDirectories: true)
        try fm.createDirectory(at: onsGame, withIntermediateDirectories: true)
        try script(in: krkrGame)
        try Data("ons".utf8).write(to: onsGame.appendingPathComponent("0.txt"))
        var krkrRecord = GameRecord(title: "Example", engine: .kirikiri, folderName: "Example", availability: .ready)
        krkrRecord.playTime = 11
        var onsRecord = GameRecord(title: "Example", engine: .onscripter, folderName: "Example", availability: .ready)
        onsRecord.playTime = 22
        try repository.save([krkrRecord, onsRecord])

        let games = try repository.scan().active
        XCTAssertFalse(fm.fileExists(atPath: documents.appendingPathComponent("krkr").path))
        XCTAssertFalse(fm.fileExists(atPath: documents.appendingPathComponent("ons").path))
        XCTAssertEqual(Set(games.map(\.folderName)), ["Example", "Example 2"])
        let kirikiri = try XCTUnwrap(games.first { $0.engine == .kirikiri })
        let onscripter = try XCTUnwrap(games.first { $0.engine == .onscripter })
        XCTAssertEqual(kirikiri.id, krkrRecord.id)
        XCTAssertEqual(kirikiri.playTime, 11)
        XCTAssertEqual(onscripter.id, onsRecord.id)
        XCTAssertEqual(onscripter.playTime, 22)
        XCTAssertNotEqual(kirikiri.folderName, onscripter.folderName)

        // Later, a game folder that happens to be called "krkr" stays put.
        let later = documents.appendingPathComponent("krkr", isDirectory: true)
        try fm.createDirectory(at: later, withIntermediateDirectories: true)
        try script(in: later)
        XCTAssertTrue(try repository.scan().active.contains { $0.folderName == "krkr" })
    }

    func testDropTipsStayUntilThePlayersOwnGameArrives() throws {
        let fm = FileManager.default
        let tips = LibraryRepository.dropTipNames.map { documents.appendingPathComponent($0) }
        XCTAssertEqual(tips.count, 2)
        _ = try repository.scan()
        XCTAssertTrue(tips.allSatisfy { fm.fileExists(atPath: $0.path) })

        let bundled = try directory("Bundle/BuiltInGames/renpy/The Question/game")
        try Data("label start:".utf8).write(to: bundled.appendingPathComponent("script.rpy"))
        try repository.installBuiltInGames(from: sandbox.appendingPathComponent("Bundle/BuiltInGames", isDirectory: true))
        XCTAssertEqual(try repository.scan().active.count, 1)
        XCTAssertTrue(tips.allSatisfy { fm.fileExists(atPath: $0.path) })

        let game = repository.gamesRoot.appendingPathComponent("Example")
        try fm.createDirectory(at: game, withIntermediateDirectories: true)
        try script(in: game)
        XCTAssertEqual(try repository.scan().active.count, 2)
        XCTAssertTrue(tips.allSatisfy { !fm.fileExists(atPath: $0.path) })
    }

    func testStartupScriptWinsAndXP3UsesFixedPriority() throws {
        let folder = try directory("Game")
        try xp3(named: "data.xp3", in: folder)
        try xp3(named: "启动游戏.xp3", in: folder)
        XCTAssertEqual(try GameScanner.launchTarget(in: folder, engine: .kirikiri, preferredLanguages: ["zh-Hans"])?.relativePath, "启动游戏.xp3")
        // 启动游戏 is Chinese; other readers get the untagged archive.
        XCTAssertEqual(try GameScanner.launchTarget(in: folder, engine: .kirikiri, preferredLanguages: ["en"])?.relativePath, "data.xp3")

        // startup.tjs leads the untagged files, but a file in the player's
        // language still wins.
        try script(in: folder)
        let target = try GameScanner.launchTarget(in: folder, engine: .kirikiri, preferredLanguages: ["en"])
        XCTAssertEqual(target?.kind, .directory)
        XCTAssertEqual(target?.relativePath, ".")
        XCTAssertEqual(try GameScanner.launchTarget(in: folder, engine: .kirikiri, preferredLanguages: ["zh-Hans"])?.relativePath, "启动游戏.xp3")
    }

    func testStartupFollowsThePlayersLanguage() throws {
        let folder = try directory("Game")
        try xp3(named: "data.xp3", in: folder)
        try executable(named: "Game_CHS.exe", in: folder)
        try executable(named: "Game_EN.exe", in: folder)
        try executable(named: "Game_CHT.exe", in: folder)
        try executable(named: "Launcher.exe", in: folder, appendingXP3: false)

        let candidates = try GameScanner.startupCandidates(in: folder, engine: .kirikiri).map(\.relativePath)
        XCTAssertEqual(candidates, ["Game_CHS.exe", "Game_CHT.exe", "Game_EN.exe", "data.xp3"])
        func pick(_ languages: [String]) throws -> String? {
            try GameScanner.launchTarget(in: folder, engine: .kirikiri, preferredLanguages: languages)?.relativePath
        }
        XCTAssertEqual(try pick(["zh-Hans-CN"]), "Game_CHS.exe")
        XCTAssertEqual(try pick(["zh-Hant-TW"]), "Game_CHT.exe")
        XCTAssertEqual(try pick(["zh-HK"]), "Game_CHT.exe")
        XCTAssertEqual(try pick(["en-US"]), "Game_EN.exe")
        XCTAssertEqual(try pick(["ja-JP"]), "data.xp3")
        XCTAssertEqual(try pick(["fr-FR", "en-GB"]), "Game_EN.exe")
        XCTAssertEqual(try GameScanner.launchTarget(in: folder, engine: .kirikiri, preferredLanguages: ["zh-Hans"])?.kind, .archive)

        try FileManager.default.removeItem(at: folder.appendingPathComponent("Game_CHT.exe"))
        XCTAssertEqual(try pick(["zh-Hant"]), "Game_CHS.exe")
    }

    /// An executable whose strings name `files`, the way SiglusEngine stores
    /// them (UTF-16).
    private func siglusExecutable(named name: String, in folder: URL, naming files: [String]) throws {
        var bytes: [UInt8] = [0x4D, 0x5A] + [UInt8](repeating: 0, count: 62)
        for file in files {
            let units: [UInt16] = Array("\\\(file)".utf16)
            for unit in units {
                bytes.append(UInt8(unit & 0xFF))
                bytes.append(UInt8(unit >> 8))
            }
            bytes += [0, 0, 0x41, 0x42]
        }
        try write(bytes, named: name, in: folder)
    }

    func testPatchedSiglusExecutablesAreStartupFiles() throws {
        let folder = try directory("Siglus")
        for file in ["Scene.pck", "Gameexe.dat", "Scene.chs", "Gameexe.chs"] {
            try Data("x".utf8).write(to: folder.appendingPathComponent(file))
        }
        try siglusExecutable(named: "SiglusEngine.exe", in: folder, naming: ["Scene.pck", "Gameexe.dat", "Gameexe.ini"])
        try siglusExecutable(named: "SiglusEngineCHS.exe", in: folder, naming: ["Scene.chs", "Gameexe.chs"])
        // Names the folder doesn't have are not this executable's files.
        try siglusExecutable(named: "Config.exe", in: folder, naming: ["Scene.cfg"])

        XCTAssertEqual(
            GameScanner.siglusResourceNames(of: folder.appendingPathComponent("SiglusEngineCHS.exe"), in: folder),
            SiglusResourceNames(scene: "Scene.chs", gameexe: "Gameexe.chs")
        )
        XCTAssertEqual(GameScanner.siglusResourceNames(of: folder.appendingPathComponent("SiglusEngine.exe"), in: folder), SiglusResourceNames())
        // SiglusEngine.exe is listed for its name; it loads the originals.
        XCTAssertEqual(
            try GameScanner.startupCandidates(in: folder, engine: .siglus).map(\.relativePath),
            [".", "SiglusEngine.exe", "SiglusEngineCHS.exe"]
        )

        func pick(_ languages: [String]) throws -> StartupFile? {
            try GameScanner.launchTarget(in: folder, engine: .siglus, preferredLanguages: languages)
        }
        XCTAssertEqual(try pick(["zh-Hans-CN"]), StartupFile(.archive, "SiglusEngineCHS.exe"))
        XCTAssertEqual(try pick(["ja-JP"]), StartupFile(.directory, "."))
    }

    func testLanguageNamedSiglusExecutablesAreStartupFiles() throws {
        let folder = try directory("SiglusNamed")
        for file in ["Scene.pck", "Gameexe.dat", "Scene.cn", "Gameexe.cn"] {
            try Data("x".utf8).write(to: folder.appendingPathComponent(file))
        }
        // Packed executables: no resource names can be read from them.
        for name in ["SiglusEngine.exe", "Rewrite中文.exe", "Rewrite_CHS.exe", "Config.exe"] {
            try Data("MZ".utf8).write(to: folder.appendingPathComponent(name))
        }

        XCTAssertEqual(
            Set(try GameScanner.startupCandidates(in: folder, engine: .siglus).map(\.relativePath)),
            [".", "Rewrite_CHS.exe", "Rewrite中文.exe", "SiglusEngine.exe"]
        )
        // The folder's only renamed copies are the ones they load.
        XCTAssertEqual(
            GameScanner.siglusResourceNames(of: folder.appendingPathComponent("Rewrite中文.exe"), in: folder),
            SiglusResourceNames(scene: "Scene.cn", gameexe: "Gameexe.cn")
        )
        XCTAssertEqual(GameScanner.siglusResourceNames(of: folder.appendingPathComponent("SiglusEngine.exe"), in: folder), SiglusResourceNames())
        let chinese = try XCTUnwrap(GameScanner.launchTarget(in: folder, engine: .siglus, preferredLanguages: ["zh-Hans-CN"]))
        XCTAssertEqual(chinese.kind, .archive)
        XCTAssertEqual(try GameScanner.launchTarget(in: folder, engine: .siglus, preferredLanguages: ["ja-JP"]), StartupFile(.directory, "."))
        XCTAssertEqual(StartupLanguage.tags(in: "Rewrite汉化.exe"), [.simplifiedChinese])
    }

    func testSiglusExecutablesNamedForTheGameAreStartupFiles() throws {
        let folder = try directory("銀色、遥か")
        for file in ["Scene.pck", "Gameexe.dat", "Scene.chs", "Gameexe.chs"] {
            try Data("x".utf8).write(to: folder.appendingPathComponent(file))
        }
        for name in ["銀色遥か.exe", "銀色遥か設定.exe", "unins000.exe", "Config.exe"] {
            try Data("MZ".utf8).write(to: folder.appendingPathComponent(name))
        }
        // An untagged executable that loads the renamed copies.
        try siglusExecutable(named: "GinHaru.exe", in: folder, naming: ["Scene.chs", "Gameexe.chs"])

        XCTAssertEqual(
            Set(try GameScanner.startupCandidates(in: folder, engine: .siglus).map(\.relativePath)),
            [".", "GinHaru.exe", "銀色遥か.exe", "銀色遥か設定.exe"]
        )
        // A translation beats the original for anyone but a Japanese reader.
        XCTAssertEqual(
            try GameScanner.launchTarget(in: folder, engine: .siglus, preferredLanguages: ["zh-Hans-CN"]),
            StartupFile(.archive, "GinHaru.exe")
        )
        XCTAssertEqual(
            try GameScanner.launchTarget(in: folder, engine: .siglus, preferredLanguages: ["ja-JP", "zh-Hans-CN"]),
            StartupFile(.directory, ".")
        )
    }

    func testSiglusExecutablesPackedWithEnigmaVirtualBoxAreTranslations() throws {
        let folder = try directory("Packed")
        for file in ["Scene.pck", "Gameexe.dat"] {
            try Data("x".utf8).write(to: folder.appendingPathComponent(file))
        }
        // A PE image whose only section is ".enigma1".
        var image = [UInt8](repeating: 0, count: 0x200)
        image[0] = 0x4D
        image[1] = 0x5A
        image[0x3C] = 0x80
        image.replaceSubrange(0x80..<0x84, with: [0x50, 0x45, 0, 0])
        image[0x86] = 1
        image.replaceSubrange(0x98..<0xA0, with: Array(".enigma1".utf8))
        try Data(image).write(to: folder.appendingPathComponent("Patch.exe"))
        try Data("MZ".utf8).write(to: folder.appendingPathComponent("Other.exe"))

        XCTAssertTrue(GameScanner.isEnigmaPacked(folder.appendingPathComponent("Patch.exe")))
        XCTAssertFalse(GameScanner.isEnigmaPacked(folder.appendingPathComponent("Other.exe")))
        XCTAssertEqual(
            try GameScanner.startupCandidates(in: folder, engine: .siglus).map(\.relativePath),
            [".", "Patch.exe"]
        )
        XCTAssertEqual(
            try GameScanner.launchTarget(in: folder, engine: .siglus, preferredLanguages: ["zh-Hans-CN"]),
            StartupFile(.archive, "Patch.exe")
        )
    }

    func testTranslatingStartupWinsAmongTheSameLanguage() {
        let candidates = [
            StartupFile(.directory, "."),
            StartupFile(.archive, "Game_CHS.exe"),
            StartupFile(.archive, "SiglusEngineCHS.exe"),
            StartupFile(.archive, "Game_EN.exe"),
        ]
        XCTAssertEqual(
            GameScanner.preferredStartup(among: candidates, languages: ["zh-Hans"], translating: ["SiglusEngineCHS.exe"]),
            StartupFile(.archive, "SiglusEngineCHS.exe")
        )
        // The bonus never outranks a language the player puts first.
        XCTAssertEqual(
            GameScanner.preferredStartup(among: candidates, languages: ["en", "zh-Hans"], translating: ["SiglusEngineCHS.exe"]),
            StartupFile(.archive, "Game_EN.exe")
        )
        XCTAssertTrue(GameScanner.carriesGameName("RewriteHF.exe", gameName: GameScanner.nameKey("Rewrite")))
        XCTAssertFalse(GameScanner.carriesGameName("ab.exe", gameName: GameScanner.nameKey("ab")))
    }

    func testCapitalTagsRunIntoANameCount() {
        XCTAssertEqual(StartupLanguage.tags(in: "SiglusEngineCHS.exe"), [.simplifiedChinese])
        XCTAssertEqual(StartupLanguage.tags(in: "GameEN.exe"), [.english])
        XCTAssertEqual(StartupLanguage.tags(in: "CHTLauncher.exe"), [.traditionalChinese])
        XCTAssertEqual(StartupLanguage.tags(in: "Golden.exe"), [])
        XCTAssertEqual(StartupLanguage.tags(in: "ScEngine.exe"), [])
        XCTAssertEqual(StartupLanguage.tags(in: "SiglusEngine.exe"), [])
    }

    func testPrepareLaunchRefreshesAutomaticChoiceAndUsesLatestPreference() throws {
        try repository.ensureStructure()
        let folder = try directory("Documents/Example")
        try xp3(named: "data.xp3", in: folder)
        let game = try XCTUnwrap(repository.scan().active.first)

        // A patch added after scanning is immediately eligible at launch.
        try xp3(named: "Game_CHS.xp3", in: folder)
        let automatic = try repository.prepareLaunch(for: game.id, preferredLanguages: ["zh-Hans"])
        XCTAssertEqual(automatic.launchTarget, "Game_CHS.xp3")
        XCTAssertNil(automatic.chosenStartup)

        // Launch reads the persisted choice, not the stale caller's record.
        _ = try repository.chooseStartup("data.xp3", for: game)
        let manual = try repository.prepareLaunch(for: game.id, preferredLanguages: ["zh-Hans"])
        XCTAssertEqual(manual.launchTarget, "data.xp3")
        XCTAssertEqual(manual.chosenStartup, "data.xp3")

        try FileManager.default.removeItem(at: folder.appendingPathComponent("data.xp3"))
        let fallback = try repository.prepareLaunch(for: game.id, preferredLanguages: ["zh-Hans"])
        XCTAssertEqual(fallback.launchTarget, "Game_CHS.xp3")
        XCTAssertNil(fallback.chosenStartup)
        XCTAssertNil(try repository.load().first?.chosenStartup)
    }

    func testPrepareLaunchPreservesChoiceWhenDirectoryIsUnavailable() throws {
        try repository.ensureStructure()
        let folder = try directory("Documents/Example")
        try xp3(named: "data.xp3", in: folder)
        let game = try XCTUnwrap(repository.scan().active.first)
        _ = try repository.chooseStartup("data.xp3", for: game)
        try FileManager.default.moveItem(at: folder, to: sandbox.appendingPathComponent("Moved"))
        XCTAssertThrowsError(try repository.prepareLaunch(for: game.id))
        XCTAssertEqual(try repository.load().first?.chosenStartup, "data.xp3")
    }

    func testResolutionReportsMissingChoiceAndNoCandidates() throws {
        let folder = try directory("Empty")
        let result = try GameScanner.resolveStartup(
            in: folder, engine: .kirikiri, chosenStartup: "gone.xp3"
        )
        XCTAssertNil(result.selected)
        XCTAssertEqual(result.reason, .noCandidate)
        XCTAssertEqual(result.discardedUserChoice, "gone.xp3")
    }

    func testChosenStartupSurvivesScansUntilItsFileIsGone() throws {
        try repository.ensureStructure()
        let folder = repository.gamesRoot.appendingPathComponent("Example")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try xp3(named: "data.xp3", in: folder)
        try xp3(named: "patch.xp3", in: folder)
        let game = try XCTUnwrap(repository.scan().active.first)
        XCTAssertEqual(game.launchTarget, "data.xp3")
        XCTAssertEqual(try repository.startupCandidates(for: game).map(\.relativePath), ["data.xp3", "patch.xp3"])

        let chosen = try repository.chooseStartup("patch.xp3", for: game)
        XCTAssertEqual(chosen.chosenStartup, "patch.xp3")
        XCTAssertEqual(chosen.launchTarget, "patch.xp3")
        XCTAssertEqual(try repository.scan().active.first?.launchTarget, "patch.xp3")
        XCTAssertThrowsError(try repository.chooseStartup("missing.xp3", for: game))

        try FileManager.default.removeItem(at: folder.appendingPathComponent("patch.xp3"))
        let rescanned = try XCTUnwrap(repository.scan().active.first)
        XCTAssertEqual(rescanned.launchTarget, "data.xp3")
        XCTAssertNil(rescanned.chosenStartup)

        try xp3(named: "patch.xp3", in: folder)
        let automatic = try repository.chooseStartup(nil, for: rescanned)
        XCTAssertNil(automatic.chosenStartup)
        XCTAssertEqual(automatic.launchTarget, "data.xp3")
    }

    func testUnknownXP3FallsBackToNaturalOrderAndRejectsDisguisedArchive() throws {
        let folder = try directory("Game")
        try xp3(named: "part10.xp3", in: folder)
        try xp3(named: "part2.xp3", in: folder)
        try Data("invalid".utf8).write(to: folder.appendingPathComponent("启动游戏.xp3"))
        XCTAssertEqual(try GameScanner.launchTarget(in: folder, engine: .kirikiri)?.relativePath, "part2.xp3")
    }

    func testCoverPriorityAndRootOnlyScanning() throws {
        let folder = try directory("Example")
        let nested = folder.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try png(named: "Example.png", in: folder)
        try png(named: "cover.png", in: folder)
        try png(named: "folder.png", in: nested)
        XCTAssertEqual(try GameScanner.detectedCover(in: folder), "cover.png")
    }

    func testScanPreservesUUIDAndHistoryThenRestoresMissingGame() throws {
        try repository.ensureStructure()
        let gameFolder = repository.gamesRoot.appendingPathComponent("Example")
        try FileManager.default.createDirectory(at: gameFolder, withIntermediateDirectories: true)
        try script(in: gameFolder)

        var first = try repository.scan().active[0]
        first.playTime = 42
        first.lastPlayedAt = Date(timeIntervalSince1970: 100)
        try repository.save([first])

        try FileManager.default.removeItem(at: gameFolder)
        let missing = try repository.scan()
        XCTAssertTrue(missing.active.isEmpty)
        XCTAssertEqual(missing.missing.first?.id, first.id)

        try FileManager.default.createDirectory(at: gameFolder, withIntermediateDirectories: true)
        try script(in: gameFolder)
        let restored = try repository.scan().active[0]
        XCTAssertEqual(restored.id, first.id)
        XCTAssertEqual(restored.playTime, 42)
    }

    func testImportPreservesFolderNameAndRejectsNormalizedCollision() throws {
        let source = try directory("Upload/Example")
        try script(in: source)
        try repository.importFolder(source, engine: .kirikiri)
        let imported = repository.gamesRoot.appendingPathComponent("Example")
        XCTAssertTrue(FileManager.default.fileExists(atPath: imported.appendingPathComponent("startup.tjs").path))
        XCTAssertThrowsError(try repository.importFolder(source, engine: .kirikiri)) {
            XCTAssertEqual($0 as? LibraryError, .duplicateName("Example"))
        }
        let differentlyCased = try directory("Another/eXaMpLe")
        try script(in: differentlyCased)
        XCTAssertThrowsError(try repository.importFolder(differentlyCased, engine: .kirikiri)) {
            XCTAssertEqual($0 as? LibraryError, .duplicateName("eXaMpLe"))
        }
    }

    func testEngineDetectionReturnsAllMatches() throws {
        let source = try directory("Mixed")
        try script(in: source)
        try Data("ons".utf8).write(to: source.appendingPathComponent("0.txt"))
        XCTAssertEqual(try GameScanner.detectEngines(in: source), [.kirikiri, .onscripter])
    }

    func testRenPyGameLaunchesFromItsFolder() throws {
        try repository.ensureStructure()
        let renpy = repository.gamesRoot.appendingPathComponent("RenPy Game")
        try FileManager.default.createDirectory(at: renpy.appendingPathComponent("game"), withIntermediateDirectories: true)
        try Data("label start:".utf8).write(to: renpy.appendingPathComponent("game/script.rpy"))
        let game = try repository.scan().active[0]
        XCTAssertEqual(game.engine, .renpy)
        XCTAssertEqual(game.availability, .ready)
        XCTAssertEqual(game.launchTargetKind, .directory)
        XCTAssertEqual(game.launchTarget, ".")
    }

    func testSiglusGameLaunchesFromItsFolder() throws {
        try repository.ensureStructure()
        let siglus = repository.gamesRoot.appendingPathComponent("Siglus Game")
        try FileManager.default.createDirectory(at: siglus, withIntermediateDirectories: true)
        try Data("pck".utf8).write(to: siglus.appendingPathComponent("scene.pck"))
        XCTAssertEqual(try GameScanner.detectEngines(in: siglus), [.siglus])
        let game = try repository.scan().active[0]
        XCTAssertEqual(game.engine, .siglus)
        XCTAssertEqual(game.availability, .ready)
        XCTAssertEqual(game.launchTarget, ".")
    }

    func testFVPGameStartsFromItsScripts() throws {
        try repository.ensureStructure()
        let fvp = repository.gamesRoot.appendingPathComponent("FVP Game")
        try FileManager.default.createDirectory(at: fvp, withIntermediateDirectories: true)
        try Data("hcb".utf8).write(to: fvp.appendingPathComponent("Memoria.hcb"))
        try Data("bin".utf8).write(to: fvp.appendingPathComponent("graph.bin"))
        XCTAssertEqual(try GameScanner.detectEngines(in: fvp), [.fvp])
        var game = try repository.scan().active[0]
        XCTAssertEqual(game.engine, .fvp)
        XCTAssertEqual(game.availability, .ready)
        XCTAssertEqual(game.launchTargetKind, .archive)
        XCTAssertEqual(game.launchTarget, "Memoria.hcb")
        XCTAssertEqual(repository.textEncoding(for: game), .shiftJIS)

        // A translation patch starts first and is read as GBK.
        try Data("bch".utf8).write(to: fvp.appendingPathComponent("Memoria.bch"))
        _ = try repository.scan()
        game = try repository.load().first { $0.engine == .fvp }!
        XCTAssertEqual(try GameScanner.startupCandidates(in: fvp, engine: .fvp).map(\.relativePath), ["Memoria.bch", "Memoria.hcb"])
        XCTAssertEqual(game.launchTarget, "Memoria.bch")
        XCTAssertEqual(repository.textEncoding(for: game), .gbk)

        // The player's choice wins and survives a rescan.
        game = try repository.chooseTextEncoding(.utf8, for: game)
        _ = try repository.scan()
        game = try repository.load().first { $0.id == game.id }!
        XCTAssertEqual(game.textEncoding, .utf8)
        XCTAssertEqual(repository.textEncoding(for: game), .utf8)
    }

    func testCMVSGameStartsFromItsFolder() throws {
        let folder = try directory("Aoitori")
        // Windows-cased folders, a patch launcher and its Longinus.dat.
        let pack = folder.appendingPathComponent("Data/Pack", isDirectory: true)
        try FileManager.default.createDirectory(at: pack, withIntermediateDirectories: true)
        try Data("PS2A".utf8).write(to: pack.appendingPathComponent("start.ps3"))
        try Data("CPZ7".utf8).write(to: pack.appendingPathComponent("script.cpz"))
        try Data("MZ".utf8).write(to: folder.appendingPathComponent("cmvs64.exe"))
        try Data("Longinus".utf8).write(to: folder.appendingPathComponent("Longinus.dat"))
        XCTAssertEqual(try GameScanner.detectEngines(in: folder), [.cmvs])
        XCTAssertEqual(try GameScanner.startupCandidates(in: folder, engine: .cmvs).map(\.relativePath), ["."])
        XCTAssertEqual(GameTextEncoding.choices(for: .cmvs), [.shiftJIS, .gbk])

        // Builds before 2013 (Miranosu) start from start.ps2.
        let older = try directory("Miranosu")
        let olderPack = older.appendingPathComponent("data/pack", isDirectory: true)
        try FileManager.default.createDirectory(at: olderPack, withIntermediateDirectories: true)
        try Data("PS2A".utf8).write(to: olderPack.appendingPathComponent("start.ps2"))
        XCTAssertEqual(try GameScanner.detectEngines(in: older), [.cmvs])

        // CPZ archives without the start script are not a game yet.
        let incomplete = try directory("Incomplete")
        let incompletePack = incomplete.appendingPathComponent("data/pack", isDirectory: true)
        try FileManager.default.createDirectory(at: incompletePack, withIntermediateDirectories: true)
        try Data("CPZ7".utf8).write(to: incompletePack.appendingPathComponent("script.cpz"))
        XCTAssertEqual(try GameScanner.detectEngines(in: incomplete), [])
    }

    func testSoftPALGameStartsFromItsFolder() throws {
        let folder = try directory("Koikake")
        // The script archive beside the others, the launcher in dll/.
        try Data("PAC \u{0}\u{0}".utf8).write(to: folder.appendingPathComponent("DATA.PAC"))
        try Data("PAC ".utf8).write(to: folder.appendingPathComponent("bgm.pac"))
        try Data("MZ".utf8).write(to: folder.appendingPathComponent("koikake.exe"))
        XCTAssertEqual(try GameScanner.detectEngines(in: folder), [.softpal])
        XCTAssertEqual(try GameScanner.startupCandidates(in: folder, engine: .softpal).map(\.relativePath), ["."])
        XCTAssertEqual(GameTextEncoding.choices(for: .softpal), [.shiftJIS, .gbk])

        // Another engine's data.pac is not a SoftPAL game.
        let other = try directory("Other")
        try Data("KCAP".utf8).write(to: other.appendingPathComponent("data.pac"))
        XCTAssertEqual(try GameScanner.detectEngines(in: other), [])
    }

    func testSilkyGameStartsFromItsFolder() throws {
        // Patch.xml lists the archives; the launcher sits beside them.
        let fuyukuru = try directory("Fuyukuru")
        try Data("<GameFile/>".utf8).write(to: fuyukuru.appendingPathComponent("Patch.xml"))
        try Data("arc".utf8).write(to: fuyukuru.appendingPathComponent("script.arc"))
        try Data("MZ".utf8).write(to: fuyukuru.appendingPathComponent("fuyukuru.exe"))
        XCTAssertEqual(try GameScanner.detectEngines(in: fuyukuru), [.silky])
        XCTAssertEqual(try GameScanner.startupCandidates(in: fuyukuru, engine: .silky).map(\.relativePath), ["."])
        XCTAssertEqual(GameTextEncoding.choices(for: .silky), [])

        // FileInfo.xml (Japanese builds), with a translation folder.
        let kimaten = try directory("Kimaten2")
        try Data("<GameFile/>".utf8).write(to: kimaten.appendingPathComponent("FILEINFO.XML"))
        try Data("arc".utf8).write(to: kimaten.appendingPathComponent("Script.arc"))
        try FileManager.default.createDirectory(at: kimaten.appendingPathComponent("kimaten2_chs", isDirectory: true), withIntermediateDirectories: true)
        XCTAssertEqual(try GameScanner.detectEngines(in: kimaten), [.silky])

        // updateInfo.json (the later builds).
        let doukyuusei = try directory("Doukyuusei")
        try Data("{}".utf8).write(to: doukyuusei.appendingPathComponent("updateInfo.json"))
        try Data("arc".utf8).write(to: doukyuusei.appendingPathComponent("image.arc"))
        XCTAssertEqual(try GameScanner.detectEngines(in: doukyuusei), [.silky])

        // script.arc alone is told by the game's executable.
        let apeiria = try directory("Apeiria")
        try Data("arc".utf8).write(to: apeiria.appendingPathComponent("script.arc"))
        XCTAssertEqual(try GameScanner.detectEngines(in: apeiria), [])
        try Data("MZ".utf8).write(to: apeiria.appendingPathComponent("Apeiria.exe"))
        XCTAssertEqual(try GameScanner.detectEngines(in: apeiria), [.silky])

        // A listing without archives is not a game.
        let listing = try directory("Listing")
        try Data("<GameFile/>".utf8).write(to: listing.appendingPathComponent("Patch.xml"))
        XCTAssertEqual(try GameScanner.detectEngines(in: listing), [])

        // A BGI folder is not a Silky game, whatever else sits beside it.
        let bgi = try directory("BGI Game")
        try Data("arc".utf8).write(to: bgi.appendingPathComponent("SYSTEM.ARC"))
        try Data("arc".utf8).write(to: bgi.appendingPathComponent("data01000.arc"))
        try Data("arc".utf8).write(to: bgi.appendingPathComponent("script.arc"))
        try Data("<GameFile/>".utf8).write(to: bgi.appendingPathComponent("Patch.xml"))
        try Data("MZ".utf8).write(to: bgi.appendingPathComponent("doujin.exe"))
        XCTAssertEqual(try GameScanner.detectEngines(in: bgi), [.bgi])
        XCTAssertEqual(try GameScanner.startupCandidates(in: bgi, engine: .silky), [])
    }

    /// A tiny disc image: an ISO 9660 volume descriptor in sector 16 and a
    /// directory record naming `name` (8-bit, or UTF-16 big-endian as
    /// Joliet and 16-bit UDF names are) in sector 20.
    private func discImage(named file: String, in folder: URL, naming name: String?, wide: Bool = false, descriptor: Bool = true) throws {
        var bytes = [UInt8](repeating: 0, count: 24 * 2048)
        if descriptor {
            bytes[16 * 2048] = 1
            bytes.replaceSubrange(16 * 2048 + 1 ..< 16 * 2048 + 6, with: Array("CD001".utf8))
        }
        if let name {
            let encoded = wide ? Array(name.utf8).flatMap { [UInt8(0), $0] } : Array(name.utf8)
            bytes.replaceSubrange(20 * 2048 + 33 ..< 20 * 2048 + 33 + encoded.count, with: encoded)
        }
        try write(bytes, named: file, in: folder)
    }

    func testBSXXGameStartsFromItsFolderOrDiscImage() throws {
        // bsxx.dat in the folder, or in Files/ as the installer leaves it.
        let folder = try directory("Shinshoku")
        try Data("BSXScript".utf8).write(to: folder.appendingPathComponent("BSXX.DAT"))
        XCTAssertEqual(try GameScanner.detectEngines(in: folder), [.bsxx])
        XCTAssertEqual(try GameScanner.startupCandidates(in: folder, engine: .bsxx).map(\.relativePath), ["."])
        XCTAssertEqual(GameTextEncoding.choices(for: .bsxx), [])
        let installer = try directory("Yakata")
        try Data("x".utf8).write(to: installer.appendingPathComponent("INSTALL.DAT"))
        let files = try directory("Yakata/Files")
        try Data("BSXScript".utf8).write(to: files.appendingPathComponent("bsxx.dat"))
        XCTAssertEqual(try GameScanner.detectEngines(in: installer), [.bsxx])

        // A package disc image holding bsxx.dat is read in place; each one
        // is a startup file of its own.
        let disc = try directory("Kss")
        try discImage(named: "kss.iso", in: disc, naming: "BSXX.DAT;1")
        try Data("mds".utf8).write(to: disc.appendingPathComponent("kss.mds"))
        XCTAssertEqual(try GameScanner.detectEngines(in: disc), [.bsxx])
        let startup = try GameScanner.startupCandidates(in: disc, engine: .bsxx)
        XCTAssertEqual(startup.map(\.relativePath), ["kss.iso"])
        XCTAssertEqual(startup.map(\.kind), [.archive])
        // A patch copied next to the image (loose bsxx.dat, bsxx.cfg) is
        // laid over it by the runtime: still one game, the image.
        try Data("BSXScript".utf8).write(to: disc.appendingPathComponent("bsxx.dat"))
        try Data("cfg".utf8).write(to: disc.appendingPathComponent("bsxx.cfg"))
        XCTAssertEqual(try GameScanner.detectEngines(in: disc), [.bsxx])
        XCTAssertEqual(try GameScanner.startupCandidates(in: disc, engine: .bsxx).map(\.relativePath), ["kss.iso"])
        // Joliet (UTF-16) names, in an Alcohol .mdf.
        let joliet = try directory("Kutsujoku2")
        try discImage(named: "ktjk2.mdf", in: joliet, naming: "bsxx.dat", wide: true)
        XCTAssertEqual(try GameScanner.detectEngines(in: joliet), [.bsxx])

        // Other images are not BSXX games: no bsxx.dat, no descriptor.
        let other = try directory("Other Disc")
        try discImage(named: "game.iso", in: other, naming: "SETUP.EXE;1")
        try discImage(named: "fake.iso", in: other, naming: "BSXX.DAT;1", descriptor: false)
        XCTAssertEqual(try GameScanner.detectEngines(in: other), [])
    }

    func testBSXXSavesStayInTheGamesSaveFolder() throws {
        // Beside the disc image, as the Windows game writes them.
        let disc = try directory("Snk2")
        try discImage(named: "snk2.iso", in: disc, naming: "BSXX.DAT;1")
        XCTAssertEqual(LibraryRepository.savesDirectory(in: disc, engine: .bsxx).lastPathComponent, "save")
        XCTAssertEqual(LibraryRepository.savesDirectory(in: disc, engine: .bsxx).deletingLastPathComponent().lastPathComponent, "Snk2")
        XCTAssertEqual(LibraryRepository.savesDirectory(in: disc, engine: .siglus).lastPathComponent, "savedata")
        // An existing folder keeps its letter case.
        try FileManager.default.createDirectory(at: disc.appendingPathComponent("Save"), withIntermediateDirectories: true)
        XCTAssertEqual(LibraryRepository.savesDirectory(in: disc, engine: .bsxx).lastPathComponent, "Save")
        // Beside bsxx.dat when it sits in a subfolder.
        let installer = try directory("Yakata")
        let files = try directory("Yakata/Files")
        try Data("BSXScript".utf8).write(to: files.appendingPathComponent("bsxx.dat"))
        let saves = LibraryRepository.savesDirectory(in: installer, engine: .bsxx)
        XCTAssertEqual(saves.deletingLastPathComponent().lastPathComponent, "Files")

        // Saves an earlier build wrote to savedata move over; a file the
        // save folder has already wins.
        let old = try directory("Snk2/savedata")
        try Data("old common".utf8).write(to: old.appendingPathComponent("common.dat"))
        try Data("old slot".utf8).write(to: old.appendingPathComponent("no001"))
        let target = LibraryRepository.savesDirectory(in: disc, engine: .bsxx)
        try Data("pc common".utf8).write(to: target.appendingPathComponent("common.dat"))
        GameScanner.moveOldBSXXSaves(in: disc, to: target)
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("common.dat")), Data("pc common".utf8))
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("no001")), Data("old slot".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.appendingPathComponent("common.dat").path))
    }

    func testLooseBSXXDiscImageGetsAFolder() throws {
        try repository.ensureStructure()
        try discImage(named: "slie.iso", in: repository.gamesRoot, naming: "BSXX.DAT;1")
        try Data("mds".utf8).write(to: repository.gamesRoot.appendingPathComponent("slie.mds"))
        try Data("x".utf8).write(to: repository.gamesRoot.appendingPathComponent("notes.iso"))
        let snapshot = try repository.scan()
        let game = try XCTUnwrap(snapshot.active.first { $0.folderName == "slie" })
        XCTAssertEqual(game.engine, .bsxx)
        XCTAssertEqual(game.launchTarget, "slie.iso")
        let folder = repository.gamesRoot.appendingPathComponent("slie")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("slie.iso").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("slie.mds").path))
        // An image that is not a BSXX game stays where it is.
        XCTAssertTrue(FileManager.default.fileExists(atPath: repository.gamesRoot.appendingPathComponent("notes.iso").path))
    }

    func testGameLanguageIsKeptWithTheRecord() throws {
        try repository.ensureStructure()
        let folder = repository.gamesRoot.appendingPathComponent("Kimaten2")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("<GameFile/>".utf8).write(to: folder.appendingPathComponent("Patch.xml"))
        try Data("arc".utf8).write(to: folder.appendingPathComponent("script.arc"))
        _ = try repository.scan()
        var game = try repository.load().first { $0.folderName == "Kimaten2" }!
        XCTAssertEqual(game.engine, .silky)
        XCTAssertNil(repository.gameLanguage(for: game))
        game = try repository.chooseGameLanguage(.simplifiedChinese, for: game)
        _ = try repository.scan()
        game = try repository.load().first { $0.id == game.id }!
        XCTAssertEqual(repository.gameLanguage(for: game), .simplifiedChinese)
        game = try repository.chooseGameLanguage(nil, for: game)
        XCTAssertNil(repository.gameLanguage(for: game))
    }

    func testYurisGameStartsFromItsFolderOrAPackedPatch() throws {
        let folder = try directory("Erewhon")
        let pac = folder.appendingPathComponent("pac", isDirectory: true)
        try FileManager.default.createDirectory(at: pac, withIntermediateDirectories: true)
        try Data("YPF".utf8).write(to: pac.appendingPathComponent("bn.ypf"))
        XCTAssertEqual(try GameScanner.detectEngines(in: folder), [.yuris])
        XCTAssertEqual(try GameScanner.startupCandidates(in: folder, engine: .yuris).map(\.relativePath), ["."])

        // A Chinese patch packed with Enigma Virtual Box starts for Chinese
        // readers and is read as GBK; a plain executable is no startup file.
        var image = [UInt8](repeating: 0, count: 0x200)
        image[0] = 0x4D
        image[1] = 0x5A
        image[0x3C] = 0x80
        image.replaceSubrange(0x80..<0x84, with: [0x50, 0x45, 0, 0])
        image[0x86] = 1
        image.replaceSubrange(0x98..<0xA0, with: Array(".enigma1".utf8))
        try Data(image).write(to: folder.appendingPathComponent("erewhon_chs.exe"))
        try Data("MZ".utf8).write(to: folder.appendingPathComponent("erewhon.exe"))
        XCTAssertEqual(
            try GameScanner.startupCandidates(in: folder, engine: .yuris).map(\.relativePath),
            [".", "erewhon_chs.exe"]
        )
        XCTAssertEqual(try GameScanner.launchTarget(in: folder, engine: .yuris, preferredLanguages: ["zh-Hans-CN"])?.relativePath, "erewhon_chs.exe")
        XCTAssertEqual(try GameScanner.launchTarget(in: folder, engine: .yuris, preferredLanguages: ["ja-JP"])?.relativePath, ".")
    }

    func testFVPAutomaticEncoding() {
        XCTAssertEqual(GameScanner.fvpAutomaticEncoding(script: "Sakura.hcb"), .shiftJIS)
        XCTAssertEqual(GameScanner.fvpAutomaticEncoding(script: "MemoriaGBK.hcb"), .gbk)
        XCTAssertEqual(GameScanner.fvpAutomaticEncoding(script: "Patch.BCH"), .gbk)
        XCTAssertEqual(GameScanner.fvpAutomaticEncoding(script: "game_utf8.hcb"), .utf8)
        XCTAssertEqual(GameScanner.fvpAutomaticEncoding(script: nil), .shiftJIS)
    }

    func testBGIGameStartsFromItsFolder() throws {
        try repository.ensureStructure()
        let bgi = repository.gamesRoot.appendingPathComponent("BGI Game")
        try FileManager.default.createDirectory(at: bgi, withIntermediateDirectories: true)
        try Data("arc".utf8).write(to: bgi.appendingPathComponent("SYSTEM.ARC"))
        try Data("arc".utf8).write(to: bgi.appendingPathComponent("data01000.arc"))
        XCTAssertEqual(try GameScanner.detectEngines(in: bgi), [.bgi])
        var game = try repository.scan().active[0]
        XCTAssertEqual(game.engine, .bgi)
        XCTAssertEqual(game.availability, .ready)
        XCTAssertEqual(game.launchTargetKind, .directory)
        XCTAssertEqual(game.launchTarget, ".")
        XCTAssertEqual(repository.textEncoding(for: game), .shiftJIS)

        // UTF-8 isn't a BGI encoding: a stored choice of it is ignored.
        game = try repository.chooseTextEncoding(.utf8, for: game)
        XCTAssertEqual(repository.textEncoding(for: game), .shiftJIS)
        game = try repository.chooseTextEncoding(.gbk, for: game)
        _ = try repository.scan()
        game = try repository.load().first { $0.id == game.id }!
        XCTAssertEqual(repository.textEncoding(for: game), .gbk)
        XCTAssertEqual(GameTextEncoding.choices(for: .bgi), [.shiftJIS, .gbk])

        // Archives alone aren't a BGI game.
        let other = repository.gamesRoot.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("arc".utf8).write(to: other.appendingPathComponent("data01000.arc"))
        XCTAssertEqual(try GameScanner.detectEngines(in: other), [])
    }

    /// A minimal PE image with one section named `section`.
    private func peImage(section: String) -> Data {
        var bytes = [UInt8](repeating: 0, count: 0x200)
        bytes[0] = 0x4D; bytes[1] = 0x5A
        bytes[0x3C] = 0x80
        bytes.replaceSubrange(0x80..<0x84, with: [0x50, 0x45, 0, 0])
        bytes[0x86] = 1
        let name = Array(section.utf8)
        bytes.replaceSubrange(0x98..<(0x98 + name.count), with: name)
        return Data(bytes)
    }

    func testBGIPatchLaunchersAreStartupFiles() throws {
        try repository.ensureStructure()
        let bgi = repository.gamesRoot.appendingPathComponent("Subahibi")
        try FileManager.default.createDirectory(at: bgi, withIntermediateDirectories: true)
        try Data("arc".utf8).write(to: bgi.appendingPathComponent("system.arc"))
        try peImage(section: ".text").write(to: bgi.appendingPathComponent("BGI.exe"))
        try peImage(section: ".text").write(to: bgi.appendingPathComponent("Uninstaller.exe"))
        try peImage(section: ".enigma1").write(to: bgi.appendingPathComponent("BGI-CHS.exe"))
        try peImage(section: ".enigma1").write(to: bgi.appendingPathComponent("BGI_patch(new_episode_trans).exe"))
        let candidates = try GameScanner.startupCandidates(in: bgi, engine: .bgi)
        XCTAssertEqual(candidates.first, StartupFile(.directory, "."))
        XCTAssertEqual(Set(candidates.dropFirst().map(\.relativePath)), ["BGI-CHS.exe", "BGI_patch(new_episode_trans).exe"])
        XCTAssertEqual(candidates.dropFirst().map(\.kind), [.archive, .archive])
        XCTAssertEqual(GameScanner.preferredStartup(among: candidates, languages: ["zh-Hans-CN"])?.relativePath, "BGI-CHS.exe")
        XCTAssertEqual(GameScanner.preferredStartup(among: candidates, languages: ["ja-JP"])?.relativePath, ".")

        XCTAssertNil(GameScanner.bgiGameFont(in: bgi))
        try Data().write(to: bgi.appendingPathComponent("other.otf"))
        XCTAssertEqual(GameScanner.bgiGameFont(in: bgi)?.lastPathComponent, "other.otf")
        try Data().write(to: bgi.appendingPathComponent("Font.TTF"))
        XCTAssertEqual(GameScanner.bgiGameFont(in: bgi)?.lastPathComponent, "Font.TTF")
    }

    func testBGIAutomaticEncoding() {
        XCTAssertEqual(GameScanner.bgiAutomaticEncoding(folderName: "Tayutama 2"), .shiftJIS)
        XCTAssertEqual(GameScanner.bgiAutomaticEncoding(folderName: "Tayutama2_CHS"), .gbk)
        XCTAssertEqual(GameScanner.bgiAutomaticEncoding(folderName: "千恋万花汉化版"), .gbk)
        XCTAssertEqual(GameScanner.bgiAutomaticEncoding(folderName: "Game GBK v1.2"), .gbk)
        XCTAssertEqual(GameScanner.bgiAutomaticEncoding(folderName: "Game EN"), .shiftJIS)
        XCTAssertEqual(GameScanner.bgiAutomaticEncoding(folderName: "Subahibi", launcher: "BGI-CHS.exe"), .gbk)
        XCTAssertEqual(GameScanner.bgiAutomaticEncoding(folderName: "Subahibi", launcher: "BGI_patch(new_episode_trans).exe"), .gbk)
        XCTAssertEqual(GameScanner.bgiAutomaticEncoding(folderName: "Subahibi", launcher: "BGI_EN.exe"), .shiftJIS)
    }

    func testBuiltInGamesInstallOnceAndStayDeleted() throws {
        let bundled = try directory("Bundle/BuiltInGames/renpy/The Question/game")
        try Data("label start:".utf8).write(to: bundled.appendingPathComponent("script.rpy"))
        let root = sandbox.appendingPathComponent("Bundle/BuiltInGames", isDirectory: true)

        XCTAssertEqual(try repository.installBuiltInGames(from: root), ["renpy/The Question"])
        let game = try repository.scan().active[0]
        XCTAssertEqual(game.title, "The Question")
        XCTAssertEqual(game.engine, .renpy)
        XCTAssertEqual(game.availability, .ready)

        try repository.delete(game)
        XCTAssertEqual(try repository.installBuiltInGames(from: root), [])
        XCTAssertTrue(try repository.scan().active.isEmpty)
    }

    func testBuiltInGameGetsFilesANewerAppAdds() throws {
        let bundled = try directory("Bundle/BuiltInGames/renpy/The Question/game")
        try Data("label start:".utf8).write(to: bundled.appendingPathComponent("script.rpy"))
        let root = sandbox.appendingPathComponent("Bundle/BuiltInGames", isDirectory: true)
        try repository.installBuiltInGames(from: root)

        let installed = repository.gamesRoot.appendingPathComponent("The Question/game")
        try Data("changed by the game".utf8).write(to: installed.appendingPathComponent("script.rpy"))
        try Data("font".utf8).write(to: bundled.appendingPathComponent("SourceHanSansLite.ttf"))

        XCTAssertEqual(try repository.installBuiltInGames(from: root), [])
        XCTAssertEqual(try Data(contentsOf: installed.appendingPathComponent("SourceHanSansLite.ttf")), Data("font".utf8))
        XCTAssertEqual(try Data(contentsOf: installed.appendingPathComponent("script.rpy")), Data("changed by the game".utf8))
    }

    func testBuiltInGameKeepsAFolderAlreadyInTheLibrary() throws {
        let bundled = try directory("Bundle/BuiltInGames/renpy/The Question/game")
        try Data("label start:".utf8).write(to: bundled.appendingPathComponent("script.rpy"))
        try repository.ensureStructure()
        let existing = repository.gamesRoot.appendingPathComponent("The Question")
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: existing.appendingPathComponent("note.txt"))

        let root = sandbox.appendingPathComponent("Bundle/BuiltInGames", isDirectory: true)
        XCTAssertEqual(try repository.installBuiltInGames(from: root), [])
        XCTAssertEqual(try repository.installBuiltInGames(from: root), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: existing.appendingPathComponent("note.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: existing.appendingPathComponent("game").path))
    }

    func testRenPyFolderWithoutAGameIsInvalid() throws {
        try repository.ensureStructure()
        let renpy = repository.gamesRoot.appendingPathComponent("Empty")
        try FileManager.default.createDirectory(at: renpy, withIntermediateDirectories: true)
        try repository.save([GameRecord(title: "Empty", engine: .renpy, folderName: "Empty", availability: .missing)])
        try Data("readme".utf8).write(to: renpy.appendingPathComponent("README.txt"))
        let game = try repository.scan().active[0]
        XCTAssertEqual(game.engine, .renpy)
        XCTAssertFalse(game.availability.canLaunch)
        XCTAssertNotEqual(game.availability, .unsupported)
    }

    func testOnscripterGameLaunchesFromItsFolder() throws {
        try repository.ensureStructure()
        let ons = repository.gamesRoot.appendingPathComponent("ONS Game")
        try FileManager.default.createDirectory(at: ons, withIntermediateDirectories: true)
        try Data("ons".utf8).write(to: ons.appendingPathComponent("nscript.dat"))
        let game = try repository.scan().active[0]
        XCTAssertEqual(game.engine, .onscripter)
        XCTAssertEqual(game.availability, .ready)
        XCTAssertEqual(game.launchTargetKind, .directory)
        XCTAssertEqual(try repository.entryPoint(for: game).standardizedFileURL, try repository.directory(for: game).standardizedFileURL)
    }

    func testArtemisGameLaunchesFromItsFolder() throws {
        try repository.ensureStructure()
        let artemis = repository.gamesRoot.appendingPathComponent("Artemis Game")
        try FileManager.default.createDirectory(at: artemis, withIntermediateDirectories: true)
        try Data("pf8".utf8).write(to: artemis.appendingPathComponent("root.pfs"))
        let game = try repository.scan().active[0]
        XCTAssertEqual(game.engine, .artemis)
        XCTAssertEqual(game.availability, .ready)
        XCTAssertEqual(game.launchTargetKind, .directory)
        XCTAssertEqual(try GameScanner.detectEngines(in: artemis), [.artemis])
    }

    func testArtemisFolderWithoutDataIsInvalid() throws {
        try repository.ensureStructure()
        let artemis = repository.gamesRoot.appendingPathComponent("Empty")
        try FileManager.default.createDirectory(at: artemis, withIntermediateDirectories: true)
        try repository.save([GameRecord(title: "Empty", engine: .artemis, folderName: "Empty", availability: .missing)])
        try Data("readme".utf8).write(to: artemis.appendingPathComponent("readme.txt"))
        let game = try repository.scan().active[0]
        XCTAssertFalse(game.availability.canLaunch)
        XCTAssertNotEqual(game.availability, .unsupported)
    }

    func testOnscripterFolderWithoutScriptIsInvalid() throws {
        try repository.ensureStructure()
        let ons = repository.gamesRoot.appendingPathComponent("Archives Only")
        try FileManager.default.createDirectory(at: ons, withIntermediateDirectories: true)
        try Data("nsa".utf8).write(to: ons.appendingPathComponent("arc.nsa"))
        let game = try repository.scan().active[0]
        XCTAssertFalse(game.availability.canLaunch)
        XCTAssertNotEqual(game.availability, .unsupported)
    }

    func testOldUUIDLibraryIsIgnoredAndUntouched() throws {
        let old = documents.appendingPathComponent("Mikage/Games/old-uuid", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try script(in: old)
        XCTAssertTrue(try repository.scan().active.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path))
    }

    func testForgetMissingRecordDoesNotDeleteExternalFolder() throws {
        let source = try directory("External/Game")
        try script(in: source)
        var record = GameRecord(title: "Game", engine: .kirikiri, folderName: "Game", availability: .missing)
        record.playTime = 10
        try repository.save([record])
        try repository.forget(record)
        XCTAssertTrue(try repository.load().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testRelinkCopiesExternalFolderAndPreservesHiddenIdentity() throws {
        let source = try directory("External/Renamed Game")
        try script(in: source)
        var record = GameRecord(
            title: "Old Game",
            engine: .kirikiri,
            folderName: "Old Game",
            availability: .missing
        )
        record.playTime = 25
        try repository.save([record])

        try repository.relink(record, to: source)
        let linked = try repository.scan().active[0]
        XCTAssertEqual(linked.id, record.id)
        XCTAssertEqual(linked.folderName, "Renamed Game")
        XCTAssertEqual(linked.playTime, 25)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: repository.gamesRoot
                .appendingPathComponent("Renamed Game/startup.tjs").path
        ))
    }

    func testTraversalAndSymlinkEscapeRejected() throws {
        let root = try directory("Root")
        let outside = try directory("Outside")
        XCTAssertThrowsError(try GameScanner.containedURL("../Outside", in: root))
        XCTAssertThrowsError(try GameScanner.containedURL("/etc/passwd", in: root))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("link"),
            withDestinationURL: outside
        )
        XCTAssertThrowsError(try GameScanner.containedURL("link/file", in: root))
    }

    func testNewArtworkFileCanBeWritten() throws {
        let data = Data([0xFF, 0xD8, 0xFF])
        try repository.writeArtwork(data, named: "new-banner.jpg")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(repository.artworkURL(named: "new-banner.jpg"))), data)
        XCTAssertEqual(try GameScanner.containedURL("./a.jpg", in: repository.coversURL).lastPathComponent, "a.jpg")
    }

    func testCorruptV2LibraryIsNotTreatedAsEmpty() throws {
        try repository.ensureStructure()
        try Data("broken".utf8).write(to: repository.libraryURL)
        XCTAssertThrowsError(try repository.load())
    }

    func testScanReusesRecordedSizeUntilTheFolderChanges() throws {
        try repository.ensureStructure()
        let folder = repository.gamesRoot.appendingPathComponent("Example")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try script(in: folder)

        let first = try repository.scan().active[0]
        XCTAssertGreaterThan(first.byteCount, 0)
        XCTAssertNotNil(first.sizeMeasuredAt)

        // Rescanning an untouched folder keeps the recorded size and stamp.
        let unchanged = try repository.scan().active[0]
        XCTAssertEqual(unchanged.byteCount, first.byteCount)
        XCTAssertEqual(unchanged.sizeMeasuredAt, first.sizeMeasuredAt)

        // A new file in the game folder bumps its modification date, so the
        // size must be measured again.
        try Data(repeating: 0x41, count: 4096).write(to: folder.appendingPathComponent("extra.dat"))
        let grown = try repository.scan().active[0]
        XCTAssertEqual(grown.byteCount, first.byteCount + 4096)
        XCTAssertNotEqual(grown.sizeMeasuredAt, first.sizeMeasuredAt)
    }

    func testSetCustomCoverUpdatesOneRecordWithoutRescanning() throws {
        try repository.ensureStructure()
        let folder = repository.gamesRoot.appendingPathComponent("Example")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try script(in: folder)
        let game = try repository.scan().active[0]

        // A stale record in the file would be rewritten by a rescan; it must
        // survive, proving the cover write does not scan.
        var missing = GameRecord(title: "Gone", engine: .kirikiri, folderName: "Gone")
        missing.availability = .missing
        try repository.save(try repository.load() + [missing])

        let updated = try repository.setCustomCover(for: game.id, jpegData: Data("jpg".utf8))

        XCTAssertEqual(updated.id, game.id)
        XCTAssertEqual(updated.customCoverName, "\(game.id.uuidString).jpg")
        let stored = try repository.load()
        XCTAssertEqual(stored.count, 2)
        XCTAssertTrue(stored.contains { $0.folderName == "Gone" })
        XCTAssertNotNil(repository.coverURL(for: updated))
    }

    func testSetCustomCoverRejectsAnUnknownRecord() throws {
        try repository.ensureStructure()
        XCTAssertThrowsError(
            try repository.setCustomCover(for: UUID(), jpegData: Data("jpg".utf8))
        ) {
            XCTAssertEqual($0 as? LibraryError, .recordNotFound)
        }
    }

    func testMutateRereadsSoConcurrentScanCannotLoseHistory() throws {
        try repository.ensureStructure()
        let gameFolder = repository.gamesRoot.appendingPathComponent("Example")
        try FileManager.default.createDirectory(at: gameFolder, withIntermediateDirectories: true)
        try script(in: gameFolder)
        let first = try repository.scan().active[0]

        // A second game appears and is picked up by a scan that overlaps the
        // history write. Rebuilding from a stale snapshot would drop one of the
        // two changes; both must survive.
        let second = repository.gamesRoot.appendingPathComponent("Later")
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        try script(in: second)

        let scanner = LibraryRepository(documentsRoot: documents, metadataRoot: metadata)
        let finished = expectation(description: "scan")
        DispatchQueue.global().async {
            _ = try? scanner.scan()
            finished.fulfill()
        }
        try repository.mutate { records in
            guard let index = records.firstIndex(where: { $0.id == first.id }) else { return }
            records[index].playTime += 30
            records[index].launchCount += 1
        }
        wait(for: [finished], timeout: 5)

        let reloaded = try repository.load()
        let updated = try XCTUnwrap(reloaded.first { $0.id == first.id })
        XCTAssertEqual(updated.playTime, 30)
        XCTAssertEqual(updated.launchCount, 1)
        XCTAssertTrue(reloaded.contains { $0.folderName == "Later" })
    }

    func testHistoryFieldsSurviveRescanAndLegacyLibraryDecodes() throws {
        try repository.ensureStructure()
        let gameFolder = repository.gamesRoot.appendingPathComponent("Example")
        try FileManager.default.createDirectory(at: gameFolder, withIntermediateDirectories: true)
        try script(in: gameFolder)
        var record = try repository.scan().active[0]
        record.playTime = 90
        record.launchCount = 3
        try repository.save([record])
        let rescanned = try repository.scan().active[0]
        XCTAssertEqual(rescanned.playTime, 90)
        XCTAssertEqual(rescanned.launchCount, 3)

        // A library written before launchCount existed must still load.
        var document = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: repository.libraryURL))
                as? [String: Any]
        )
        var games = try XCTUnwrap(document["games"] as? [[String: Any]])
        games[0].removeValue(forKey: "launchCount")
        document["games"] = games
        try JSONSerialization.data(withJSONObject: document).write(to: repository.libraryURL)
        XCTAssertEqual(try repository.load().first?.launchCount, 0)
        XCTAssertEqual(try repository.load().first?.playTime, 90)
    }

    func testOffloadKeepsSavesAndReimportRestoresThem() throws {
        let source = try directory("Upload/Example")
        try script(in: source)
        try repository.importFolder(source, engine: .kirikiri)
        let game = try repository.scan().active[0]
        let saves = try repository.savesURL(for: game)
        try FileManager.default.createDirectory(at: saves, withIntermediateDirectories: true)
        try write([1, 2, 3], named: "data0.bmp", in: saves)

        try repository.offload(game)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try repository.directory(for: game).path))
        XCTAssertTrue(repository.hasKeptSaves(game))
        let removed = try repository.scan()
        XCTAssertTrue(removed.active.isEmpty)
        XCTAssertEqual(removed.missing.first?.id, game.id)

        try repository.importFolder(source, engine: .kirikiri)
        let restored = try repository.scan().active[0]
        XCTAssertEqual(restored.id, game.id)
        XCTAssertFalse(repository.hasKeptSaves(game))
        let data = try Data(contentsOf: saves.appendingPathComponent("data0.bmp"))
        XCTAssertEqual([UInt8](data), [1, 2, 3])
    }

    func testRestoreLeavesSavesTheGameAlreadyHas() throws {
        try repository.ensureStructure()
        let folder = repository.gamesRoot.appendingPathComponent("Example")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try script(in: folder)
        let game = try repository.scan().active[0]
        try repository.offload(game)
        _ = try repository.scan()

        let saves = folder.appendingPathComponent("savedata")
        try FileManager.default.createDirectory(at: saves, withIntermediateDirectories: true)
        try script(in: folder)
        try write([9], named: "new.bmp", in: saves)
        _ = try repository.scan()
        XCTAssertTrue(FileManager.default.fileExists(atPath: saves.appendingPathComponent("new.bmp").path))
        XCTAssertTrue(repository.hasKeptSaves(game))
    }

    func testDeleteRemovesFolderSavesAndRecord() throws {
        try repository.ensureStructure()
        let folder = repository.gamesRoot.appendingPathComponent("Example")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("savedata"), withIntermediateDirectories: true)
        try script(in: folder)
        let game = try repository.scan().active[0]
        try repository.delete(game)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertTrue(try repository.load().isEmpty)
    }
}
