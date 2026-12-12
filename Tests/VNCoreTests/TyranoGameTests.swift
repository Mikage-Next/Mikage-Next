// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
#if canImport(Compression)
import Compression
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif
@testable import VNCore

final class TyranoGameTests: XCTestCase {
    private var sandbox: URL!

    override func setUpWithError() throws {
        sandbox = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: sandbox)
    }

    private let configText = ";System.title = \"Sample Story\";\n;scWidth = 1280;\n;scHeight = 720 ;\n;projectID = \"sample_project\";\n"

    private func directory(_ relativePath: String) throws -> URL {
        let result = sandbox.appendingPathComponent(relativePath, isDirectory: true)
        try FileManager.default.createDirectory(at: result, withIntermediateDirectories: true)
        return result
    }

    private func write(_ text: String, to relativePath: String, in folder: URL) throws {
        let url = folder.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func le16(_ value: UInt16) -> Data { Data([UInt8(value & 0xFF), UInt8(value >> 8)]) }

    private func le32(_ value: UInt32) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8(value >> 24)])
    }

    // MARK: - Plain folders

    func testPlainLayoutIsDetected() throws {
        let folder = try directory("Plain")
        try write("<html></html>", to: "index.html", in: folder)
        try write("// engine", to: "tyrano/libs.js", in: folder)
        try write(configText, to: "data/system/Config.tjs", in: folder)
        XCTAssertEqual(try GameScanner.detectEngines(in: folder), [.tyrano])
        XCTAssertEqual(try GameScanner.startupCandidates(in: folder, engine: .tyrano).map(\.relativePath), ["."])
        XCTAssertEqual(try TyranoGame.locate(in: folder), .folder(relativePath: "."))
        XCTAssertEqual(GameTextEncoding.choices(for: .tyrano), [])
        XCTAssertEqual(try TyranoGame.prepare(gameDirectory: folder).standardizedFileURL, folder.standardizedFileURL)

        // A Windows-made folder may differ in case.
        let cased = try directory("Cased")
        try write("// engine", to: "Tyrano/libs.js", in: cased)
        try write(configText, to: "Data/System/config.tjs", in: cased)
        XCTAssertEqual(try GameScanner.detectEngines(in: cased), [.tyrano])
    }

    func testResourcesAppLayoutIsDetected() throws {
        let folder = try directory("Electron")
        try write("// engine", to: "resources/app/tyrano/libs.js", in: folder)
        try write(configText, to: "resources/app/data/system/Config.tjs", in: folder)
        try write("<html></html>", to: "resources/app/index.html", in: folder)
        XCTAssertEqual(try GameScanner.detectEngines(in: folder), [.tyrano])
        XCTAssertEqual(try TyranoGame.locate(in: folder), .folder(relativePath: "resources/app"))
        let root = try TyranoGame.prepare(gameDirectory: folder)
        XCTAssertEqual(root.lastPathComponent, "app")
        XCTAssertEqual(TyranoGame.entryPage(webRoot: root), "index.html")
    }

    func testOtherFolderIsNotDetected() throws {
        let folder = try directory("Other")
        try write("arc", to: "system.arc", in: folder)
        try write("// engine", to: "tyrano/libs.js", in: folder)
        XCTAssertNil(try TyranoGame.locate(in: folder))
        // system.arc makes it a BGI folder; it must not also count as TyranoScript.
        XCTAssertFalse(try GameScanner.detectEngines(in: folder).contains(.tyrano))
        XCTAssertEqual(try GameScanner.startupCandidates(in: folder, engine: .tyrano), [])
    }

    // MARK: - asar

    /// An asar holding `files` (path, bytes, unpacked) in the format Electron
    /// writes: four UInt32 of header sizes, the JSON, then the file data.
    private func makeAsar(_ files: [(path: String, data: Data, unpacked: Bool)]) throws -> (archive: Data, unpacked: [String: Data]) {
        var root: [String: Any] = [:]
        var payload = Data()
        var unpackedFiles: [String: Data] = [:]
        for file in files {
            var node: [String: Any] = ["size": file.data.count]
            if file.unpacked {
                node["unpacked"] = true
                unpackedFiles[file.path] = file.data
            } else {
                node["offset"] = String(payload.count)
                payload.append(file.data)
            }
            let parts = file.path.split(separator: "/").map(String.init)
            func insert(_ files: inout [String: Any], _ parts: ArraySlice<String>) {
                guard let first = parts.first else { return }
                if parts.count == 1 {
                    files[first] = node
                    return
                }
                var directory = (files[first] as? [String: Any])?["files"] as? [String: Any] ?? [:]
                insert(&directory, parts.dropFirst())
                files[first] = ["files": directory]
            }
            insert(&root, parts[...])
        }
        let json = try JSONSerialization.data(withJSONObject: ["files": root])
        let padded = (json.count + 3) & ~3
        var archive = Data()
        archive.append(le32(4))
        archive.append(le32(UInt32(8 + padded)))
        archive.append(le32(UInt32(4 + padded)))
        archive.append(le32(UInt32(json.count)))
        archive.append(json)
        archive.append(Data(count: padded - json.count))
        archive.append(payload)
        return (archive, unpackedFiles)
    }

    func testAsarGameIsDetectedAndUnpacked() throws {
        let folder = try directory("Asar")
        let libs = Data("var libs = 1;".utf8)
        let index = Data("<html>index</html>".utf8)
        let config = Data(configText.utf8)
        let sound = Data((0..<3000).map { UInt8($0 % 251) })
        let built = try makeAsar([
            (path: "tyrano/libs.js", data: libs, unpacked: false),
            (path: "index.html", data: index, unpacked: false),
            (path: "data/system/Config.tjs", data: config, unpacked: false),
            (path: "data/bgm/theme.mp3", data: sound, unpacked: true)
        ])
        let resources = try directory("Asar/resources")
        try built.archive.write(to: resources.appendingPathComponent("app.asar"))
        for (path, data) in built.unpacked {
            let url = resources.appendingPathComponent("app.asar.unpacked/" + path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }

        XCTAssertEqual(try GameScanner.detectEngines(in: folder), [.tyrano])
        XCTAssertEqual(try TyranoGame.locate(in: folder), .asar(relativePath: "resources/app.asar"))

        var lastProgress = 0.0
        let root = try TyranoGame.prepare(gameDirectory: folder) { lastProgress = $0 }
        XCTAssertEqual(lastProgress, 1)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("tyrano/libs.js")), libs)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("index.html")), index)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("data/system/Config.tjs")), config)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("data/bgm/theme.mp3")), sound)

        // The second call finds the marker and leaves the files alone.
        let marked = root.appendingPathComponent("marker-check.txt")
        try Data("kept".utf8).write(to: marked)
        let again = try TyranoGame.prepare(gameDirectory: folder)
        XCTAssertEqual(again.standardizedFileURL, root.standardizedFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marked.path))

        let settings = TyranoGame.config(webRoot: root)
        XCTAssertEqual(settings, TyranoConfig(title: "Sample Story", width: 1280, height: 720, projectID: "sample_project"))
        XCTAssertEqual(TyranoGame.entryPage(webRoot: root), "index.html")
    }

    func testEmptyAsarSkeletonIsAccepted() throws {
        let folder = try directory("Skeleton")
        try write("", to: "resources/app.asar", in: folder)
        XCTAssertEqual(try GameScanner.detectEngines(in: folder), [.tyrano])
    }

    // MARK: - zip

    private func crc32(_ data: Data) -> UInt32 {
        var table = [UInt32](repeating: 0, count: 256)
        for index in 0..<256 {
            var value = UInt32(index)
            for _ in 0..<8 { value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
            table[index] = value
        }
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }

    /// A zip with the given entries, preceded by `prefix` junk bytes (an
    /// executable) the way NW.js packs its games.
    private func makeZip(_ entries: [(name: String, data: Data, deflate: Bool)], junk: Int) -> Data {
        var output = Data((0..<junk).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        var archive = Data()
        var central = Data()
        for entry in entries {
            var stored = entry.data
            var method: UInt16 = 0
            #if canImport(Compression)
            if entry.deflate {
                let capacity = entry.data.count + 1024
                var buffer = [UInt8](repeating: 0, count: capacity)
                let count = entry.data.withUnsafeBytes { source in
                    compression_encode_buffer(&buffer, capacity,
                                              source.bindMemory(to: UInt8.self).baseAddress!, entry.data.count,
                                              nil, COMPRESSION_ZLIB)
                }
                XCTAssertGreaterThan(count, 0)
                stored = Data(buffer[0..<count])
                method = 8
            }
            #endif
            let name = Data(entry.name.utf8)
            let crc = crc32(entry.data)
            let offset = UInt32(archive.count)
            archive.append(le32(0x0403_4b50))
            archive.append(le16(20))
            archive.append(le16(0))
            archive.append(le16(method))
            archive.append(le32(0))
            archive.append(le32(crc))
            archive.append(le32(UInt32(stored.count)))
            archive.append(le32(UInt32(entry.data.count)))
            archive.append(le16(UInt16(name.count)))
            archive.append(le16(0))
            archive.append(name)
            archive.append(stored)

            central.append(le32(0x0201_4b50))
            central.append(le16(20))
            central.append(le16(20))
            central.append(le16(0))
            central.append(le16(method))
            central.append(le32(0))
            central.append(le32(crc))
            central.append(le32(UInt32(stored.count)))
            central.append(le32(UInt32(entry.data.count)))
            central.append(le16(UInt16(name.count)))
            central.append(le16(0))
            central.append(le16(0))
            central.append(le16(0))
            central.append(le16(0))
            central.append(le32(0))
            central.append(le32(offset))
            central.append(name)
        }
        let directoryOffset = UInt32(archive.count)
        archive.append(central)
        archive.append(le32(0x0605_4b50))
        archive.append(le16(0))
        archive.append(le16(0))
        archive.append(le16(UInt16(entries.count)))
        archive.append(le16(UInt16(entries.count)))
        archive.append(le32(UInt32(central.count)))
        archive.append(le32(directoryOffset))
        archive.append(le16(0))
        output.append(archive)
        return output
    }

    func testZipAppendedToExecutableIsDetectedAndUnpacked() throws {
        let folder = try directory("Nwjs")
        let libs = Data("var libs = 2;".utf8)
        let index = Data("<html>zip</html>".utf8)
        let config = Data(configText.utf8)
        let script = Data(String(repeating: "[l][r]\n", count: 400).utf8)
        let zip = makeZip([
            (name: "game/", data: Data(), deflate: false),
            (name: "game/index.html", data: index, deflate: false),
            (name: "game/tyrano/libs.js", data: libs, deflate: false),
            (name: "game/data/system/Config.tjs", data: config, deflate: false),
            (name: "game/data/scenario/first.ks", data: script, deflate: true)
        ], junk: 1000)
        try zip.write(to: folder.appendingPathComponent("Game.exe"))

        XCTAssertEqual(try GameScanner.detectEngines(in: folder), [.tyrano])
        XCTAssertEqual(try TyranoGame.locate(in: folder), .zip(relativePath: "Game.exe"))

        let root = try TyranoGame.prepare(gameDirectory: folder)
        // The zip's top folder is dropped while unpacking.
        XCTAssertEqual(root.lastPathComponent, "web")
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("index.html")), index)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("tyrano/libs.js")), libs)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("data/system/Config.tjs")), config)
        #if canImport(Compression)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("data/scenario/first.ks")), script)
        #endif
        // A second launch reuses the unpacked folder.
        XCTAssertEqual(try TyranoGame.prepare(gameDirectory: folder).standardizedFileURL, root.standardizedFileURL)
    }

    func testZipEntryOutsideTheFolderIsRefused() throws {
        let folder = try directory("Evil")
        let zip = makeZip([
            (name: "tyrano/libs.js", data: Data("x".utf8), deflate: false),
            (name: "data/system/Config.tjs", data: Data(configText.utf8), deflate: false),
            (name: "../escaped", data: Data("x".utf8), deflate: false)
        ], junk: 0)
        try zip.write(to: folder.appendingPathComponent("package.nw"))
        XCTAssertEqual(try TyranoGame.locate(in: folder), .zip(relativePath: "package.nw"))
        XCTAssertThrowsError(try TyranoGame.prepare(gameDirectory: folder)) { error in
            XCTAssertEqual(error as? TyranoGameError, .unsafePath("../escaped"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.appendingPathComponent("escaped").path))
    }

    // MARK: - app.asar translation patch

    #if canImport(Compression) && canImport(CryptoKit)
    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func gzip(_ data: Data) -> Data {
        let capacity = data.count + 1024
        var buffer = [UInt8](repeating: 0, count: capacity)
        let count = data.withUnsafeBytes { source in
            compression_encode_buffer(&buffer, capacity, source.bindMemory(to: UInt8.self).baseAddress!,
                                      data.count, nil, COMPRESSION_ZLIB)
        }
        var out = Data([0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff])
        out.append(contentsOf: buffer[0..<count])
        out.append(le32(crc32(data)))
        out.append(le32(UInt32(data.count)))
        return out
    }

    /// A game with a Japanese app.asar and a patch folder (resources/app)
    /// that rebuilds a translated one: the start comes from app.asar, the
    /// rest from the patch's literal bytes.
    private func makePatchedGame(_ name: String) throws -> (folder: URL, original: Data, translated: Data) {
        let config = Data(configText.utf8)
        let original = try makeAsar([
            (path: "data/system/Config.tjs", data: config, unpacked: false),
            (path: "tyrano/libs.js", data: Data("var libs = 1;".utf8), unpacked: false),
            (path: "index.html", data: Data("<html>jp</html>".utf8), unpacked: false),
            (path: "data/scenario/first.ks", data: Data("こんにちは".utf8), unpacked: false)
        ]).archive
        let translated = try makeAsar([
            (path: "data/system/Config.tjs", data: config, unpacked: false),
            (path: "tyrano/libs.js", data: Data("var libs = 1;".utf8), unpacked: false),
            (path: "index.html", data: Data("<html>zh</html>".utf8), unpacked: false),
            (path: "data/scenario/first.ks", data: Data("你好，世界".utf8), unpacked: false)
        ]).archive
        var common = 0
        while common < min(original.count, translated.count),
              original[original.startIndex + common] == translated[translated.startIndex + common] { common += 1 }
        XCTAssertGreaterThan(common, 16)
        let literal = translated.subdata(in: (translated.startIndex + common)..<translated.endIndex)
        let other = original + Data([0])
        let manifest: [String: Any] = [
            "size": translated.count,
            "sha256": sha256(translated),
            "sources": [["size": original.count, "sha256": sha256(original)],
                        ["size": other.count, "sha256": sha256(other)]],
            "parts": [[0, 0, common], [0, literal.count]]
        ]
        let folder = try directory(name)
        let resources = try directory(name + "/resources")
        try original.write(to: resources.appendingPathComponent("app.asar"))
        try write("// patch installer", to: "resources/app/main.js", in: folder)
        try JSONSerialization.data(withJSONObject: manifest)
            .write(to: resources.appendingPathComponent("app/game-patch.json"))
        try gzip(literal).write(to: resources.appendingPathComponent("app/game-patch.bin.gz"))
        return (folder, original, translated)
    }

    func testAsarPatchFolderIsAppliedWhileUnpacking() throws {
        let game = try makePatchedGame("Patched")
        XCTAssertEqual(try TyranoGame.locate(in: game.folder), .asar(relativePath: "resources/app.asar"))
        let root = try TyranoGame.prepare(gameDirectory: game.folder)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("data/scenario/first.ks"), encoding: .utf8), "你好，世界")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("index.html"), encoding: .utf8), "<html>zh</html>")
        // The original app.asar is left as it was.
        XCTAssertEqual(try Data(contentsOf: game.folder.appendingPathComponent("resources/app.asar")), game.original)
    }

    func testAsarPatchAddedLaterUnpacksAgain() throws {
        let game = try makePatchedGame("Later")
        let patchFolder = game.folder.appendingPathComponent("resources/app")
        let aside = game.folder.appendingPathComponent("patch-aside")
        try FileManager.default.moveItem(at: patchFolder, to: aside)
        var root = try TyranoGame.prepare(gameDirectory: game.folder)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("data/scenario/first.ks"), encoding: .utf8), "こんにちは")
        try FileManager.default.moveItem(at: aside, to: patchFolder)
        root = try TyranoGame.prepare(gameDirectory: game.folder)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("data/scenario/first.ks"), encoding: .utf8), "你好，世界")
    }

    func testAsarAlreadyPatchedOnAPCIsUsedAsIs() throws {
        let game = try makePatchedGame("Installed")
        try game.translated.write(to: game.folder.appendingPathComponent("resources/app.asar"))
        let root = try TyranoGame.prepare(gameDirectory: game.folder)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("data/scenario/first.ks"), encoding: .utf8), "你好，世界")
    }

    func testAsarPatchForAnotherBuildIsRefused() throws {
        let game = try makePatchedGame("Mismatch")
        var changed = game.original
        changed.append(contentsOf: [1, 2, 3])
        try changed.write(to: game.folder.appendingPathComponent("resources/app.asar"))
        XCTAssertThrowsError(try TyranoGame.prepare(gameDirectory: game.folder)) { error in
            XCTAssertEqual(error as? TyranoGameError, .patchMismatch)
        }
    }
    #endif

}
