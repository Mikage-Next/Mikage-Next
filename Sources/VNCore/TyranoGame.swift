// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
#if canImport(Compression)
import Compression
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Bytes read at an offset: a file, or an app.asar rebuilt by a patch.
private protocol TyranoByteSource: AnyObject {
    var size: UInt64 { get }
    func read(at offset: UInt64, count: Int) throws -> Data
}

/// Where a TyranoScript game's web files are.
public enum TyranoSource: Equatable, Sendable {
    /// The game's files as they are: `relativePath` is the folder holding
    /// index.html, tyrano/ and data/ ("." for the game folder itself).
    case folder(relativePath: String)
    /// Electron export: resources/app.asar (unpacked files in app.asar.unpacked).
    case asar(relativePath: String)
    /// NW.js export: a zip file (package.nw, app.nw) or an exe with the zip appended.
    case zip(relativePath: String)
}

public enum TyranoGameError: LocalizedError, Equatable, Sendable {
    case notFound
    case badAsar
    case badZip
    case unsupportedZipEntry(String)
    case unsafePath(String)
    /// A translation patch in resources/app was made for another build of
    /// the game's app.asar.
    case patchMismatch
    case badPatch

    public var errorDescription: String? {
        switch self {
        case .notFound:
            return String(localized: "No TyranoScript game was found in the folder.")
        case .badAsar:
            return String(localized: "The game’s app.asar file is damaged or not supported.")
        case .badZip:
            return String(localized: "The game’s zip archive is damaged or not supported.")
        case .unsupportedZipEntry(let name):
            return String(localized: "The game’s archive stores “\(name)” in a way Mikage can’t unpack.")
        case .unsafePath(let name):
            return String(localized: "The game’s archive has an unsafe file path: \(name)")
        case .patchMismatch:
            return String(localized: "The translation patch in resources/app doesn’t match this version of the game’s app.asar.")
        case .badPatch:
            return String(localized: "The translation patch in resources/app is damaged or not supported.")
        }
    }
}

/// What a game's data/system/Config.tjs says about it.
public struct TyranoConfig: Equatable, Sendable {
    public var title: String?
    public var width: Int?
    public var height: Int?
    public var projectID: String?

    public init(title: String? = nil, width: Int? = nil, height: Int? = nil, projectID: String? = nil) {
        self.title = title
        self.width = width
        self.height = height
        self.projectID = projectID
    }
}

/// Finds a TyranoScript game's web files and unpacks them when they are
/// inside an Electron app.asar or an NW.js zip. Mikage runs the game's own
/// copy of the engine (tyrano/) in a web view; it ships none of it.
public enum TyranoGame {
    private static let configPath = ["data", "system", "Config.tjs"]
    private static let workFolderName = ".mikage-tyrano"
    private static let chunkSize = 1 << 20
    /// The asar header is JSON; a real one is a few hundred KB at most.
    private static let maximumAsarHeader = 64 << 20
    private static let maximumZipDirectory = 256 << 20

    // MARK: - Locating

    /// Looks for the game in the order folder, app.asar, zip. The first hit
    /// wins. Nil when `directory` holds no TyranoScript game.
    public static func locate(in directory: URL) throws -> TyranoSource? {
        let fm = FileManager.default
        guard isDirectory(directory) else { return nil }
        let rootNames = try fm.contentsOfDirectory(atPath: directory.path)

        var folders: [[String]] = [[], ["resources", "app"], ["package.nw"], ["app.nw"], ["www"]]
        for name in rootNames.sorted() where name.lowercased().hasSuffix(".app") {
            folders.append([name, "Contents", "Resources", "app.nw"])
        }
        for components in folders {
            guard let found = resolve(components, in: directory), isDirectory(found.url),
                  isTyranoFolder(found.url) else { continue }
            return .folder(relativePath: found.relativePath)
        }

        if let found = resolve(["resources", "app.asar"], in: directory), isFile(found.url) {
            // The import probe writes empty skeleton files; take those as is.
            let size = fileSize(found.url)
            if size < 16 { return .asar(relativePath: found.relativePath) }
            if let file = try? RandomAccessFile(url: found.url),
               let archive = try? readAsarHeader(file),
               asarNode(["tyrano"], in: archive.files)?["files"] is [String: Any],
               let config = asarNode(configPath, in: archive.files),
               config["files"] == nil {
                return .asar(relativePath: found.relativePath)
            }
        }

        var zips: [String] = []
        for name in ["package.nw", "app.nw"] {
            if let found = resolve([name], in: directory), isFile(found.url) { zips.append(found.relativePath) }
        }
        zips += rootNames.filter { $0.lowercased().hasSuffix(".exe") }.sorted().filter {
            isFile(directory.appendingPathComponent($0))
        }
        for name in zips where !name.hasPrefix(".") {
            guard let file = try? RandomAccessFile(url: directory.appendingPathComponent(name)),
                  let entries = try? readZipDirectory(file),
                  zipPrefix(for: entries) != nil else { continue }
            return .zip(relativePath: name)
        }
        return nil
    }

    private static func isTyranoFolder(_ url: URL) -> Bool {
        guard let tyrano = resolve(["tyrano"], in: url), isDirectory(tyrano.url),
              let config = resolve(configPath, in: url), isFile(config.url) else { return false }
        return true
    }

    // MARK: - Preparing

    /// The folder holding the game's index.html. A plain folder is used as
    /// it is; an asar or zip is unpacked once into `.mikage-tyrano/web` in
    /// the game folder and reused while the source file is unchanged.
    public static func prepare(gameDirectory: URL, progress: ((Double) -> Void)? = nil) throws -> URL {
        guard let source = try locate(in: gameDirectory) else { throw TyranoGameError.notFound }
        let sourcePath: String
        let kind: String
        switch source {
        case .folder(let relativePath):
            return url(relativePath, in: gameDirectory)
        case .asar(let relativePath):
            sourcePath = relativePath
            kind = "asar"
        case .zip(let relativePath):
            sourcePath = relativePath
            kind = "zip"
        }

        let fm = FileManager.default
        let sourceURL = url(sourcePath, in: gameDirectory)
        let work = gameDirectory.appendingPathComponent(workFolderName, isDirectory: true)
        let web = work.appendingPathComponent("web", isDirectory: true)
        let partial = work.appendingPathComponent("web.partial", isDirectory: true)
        let markerURL = work.appendingPathComponent("source.json", isDirectory: false)
        var marker = try currentMarker(kind: kind, path: sourcePath, url: sourceURL)
        let patch: AsarPatch?
        if case .asar = source {
            patch = try AsarPatch.find(in: gameDirectory)
            marker.patch = patch?.targetSHA256
        } else {
            patch = nil
        }

        if let data = try? Data(contentsOf: markerURL),
           let stored = try? JSONDecoder().decode(SourceMarker.self, from: data),
           stored.sameSource(as: marker), isDirectory(web) {
            return web
        }

        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        if fm.fileExists(atPath: partial.path) { try fm.removeItem(at: partial) }
        try fm.createDirectory(at: partial, withIntermediateDirectories: true)
        let tracker = ProgressTracker(callback: progress)
        tracker.callback?(0)
        do {
            switch source {
            case .asar:
                let file = try RandomAccessFile(url: sourceURL)
                var asar: TyranoByteSource = file
                if let patch { asar = try patch.apply(to: file) }
                try extractAsar(from: asar, unpackedBeside: sourceURL, to: partial, tracker: tracker)
            case .zip:
                marker.prefix = try extractZip(from: sourceURL, to: partial, tracker: tracker)
            case .folder:
                break
            }
        } catch {
            try? fm.removeItem(at: partial)
            throw error
        }
        if fm.fileExists(atPath: web.path) {
            _ = try fm.replaceItemAt(web, withItemAt: partial)
        } else {
            try fm.moveItem(at: partial, to: web)
        }
        try JSONEncoder().encode(marker).write(to: markerURL, options: .atomic)
        tracker.callback?(1)
        return web
    }

    /// Identifies the file a cached unpacking came from.
    private struct SourceMarker: Codable {
        var kind: String
        var path: String
        var size: Int64
        /// Milliseconds since 1970.
        var modified: Int64
        /// The zip's single top folder ("" or "name/"), when it has one.
        var prefix: String?
        /// The SHA-256 a translation patch in resources/app builds, when one
        /// was applied, so adding or changing the patch unpacks again.
        var patch: String?

        func sameSource(as other: SourceMarker) -> Bool {
            kind == other.kind && path == other.path && size == other.size && modified == other.modified
                && patch == other.patch
        }
    }

    private static func currentMarker(kind: String, path: String, url: URL) throws -> SourceMarker {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let modified = ((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1000
        return SourceMarker(kind: kind, path: path, size: size, modified: Int64(modified.rounded()), prefix: nil, patch: nil)
    }

    private final class ProgressTracker {
        let callback: ((Double) -> Void)?
        var total: UInt64 = 0
        var done: UInt64 = 0

        init(callback: ((Double) -> Void)?) { self.callback = callback }

        func add(_ bytes: UInt64) {
            done += bytes
            callback?(total > 0 ? min(1, Double(done) / Double(total)) : 1)
        }
    }

    // MARK: - Config and entry page

    /// The title, size and project id from data/system/Config.tjs.
    public static func config(webRoot: URL) -> TyranoConfig {
        var result = TyranoConfig()
        guard let found = resolve(configPath, in: webRoot), let data = try? Data(contentsOf: found.url) else {
            return result
        }
        var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .shiftJIS)
            ?? String(decoding: data, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        for rawLine in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix(";"), let equals = line.firstIndex(of: "=") else { continue }
            let key = line[line.index(after: line.startIndex)..<equals].trimmingCharacters(in: .whitespaces)
            let value = configValue(String(line[line.index(after: equals)...]))
            switch key {
            case "System.title": result.title = value.isEmpty ? nil : value
            case "scWidth": result.width = Int(value)
            case "scHeight": result.height = Int(value)
            case "projectID": result.projectID = value.isEmpty ? nil : value
            default: break
            }
        }
        return result
    }

    /// A value up to its closing quote, or up to a trailing `;` or comment.
    private static func configValue(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespaces)
        if let quote = text.first, quote == "\"" || quote == "'" {
            let rest = text.dropFirst()
            if let close = rest.firstIndex(of: quote) { return String(rest[rest.startIndex..<close]) }
            return String(rest)
        }
        var end = text.endIndex
        if let semicolon = text.firstIndex(of: ";") { end = semicolon }
        if let comment = text.range(of: "//"), comment.lowerBound < end { end = comment.lowerBound }
        return text[text.startIndex..<end].trimmingCharacters(in: .whitespaces)
    }

    /// index.html (any case), else the first .html file at the root by name.
    public static func entryPage(webRoot: URL) -> String? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: webRoot.path) else { return nil }
        if let index = names.first(where: { $0.lowercased() == "index.html" }) { return index }
        return names.filter { $0.lowercased().hasSuffix(".html") }.sorted().first
    }

    // MARK: - File helpers

    private static func isDirectory(_ url: URL) -> Bool {
        var flag = ObjCBool(false)
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &flag) && flag.boolValue
    }

    private static func isFile(_ url: URL) -> Bool {
        var flag = ObjCBool(false)
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &flag) && !flag.boolValue
    }

    private static func fileSize(_ url: URL) -> UInt64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
    }

    /// `relativePath` ("." or components joined by "/") under `base`.
    private static func url(_ relativePath: String, in base: URL) -> URL {
        var result = base
        for component in relativePath.split(separator: "/") where component != "." {
            result = result.appendingPathComponent(String(component))
        }
        return result
    }

    /// Follows `components` under `base`, matching each name exactly first
    /// and then ignoring case (games made on Windows differ in case from
    /// what the engine asks for).
    private static func resolve(_ components: [String], in base: URL) -> (url: URL, relativePath: String)? {
        let fm = FileManager.default
        var current = base
        var actual: [String] = []
        for component in components {
            let exact = current.appendingPathComponent(component)
            if fm.fileExists(atPath: exact.path) {
                current = exact
                actual.append(component)
                continue
            }
            guard let names = try? fm.contentsOfDirectory(atPath: current.path),
                  let match = names.first(where: { $0.caseInsensitiveCompare(component) == .orderedSame }) else {
                return nil
            }
            current = current.appendingPathComponent(match)
            actual.append(match)
        }
        return (current, actual.isEmpty ? "." : actual.joined(separator: "/"))
    }

    /// The parts of an archive path, refusing absolute paths, drive letters
    /// and "..".
    private static func safeComponents(_ path: String) throws -> [String] {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        if normalized.hasPrefix("/") { throw TyranoGameError.unsafePath(path) }
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if let first = parts.first, first.count == 2, first.hasSuffix(":") { throw TyranoGameError.unsafePath(path) }
        var result: [String] = []
        for part in parts {
            if part == "." { continue }
            if part == ".." { throw TyranoGameError.unsafePath(path) }
            result.append(part)
        }
        return result
    }

    /// Runs `body` in its own autorelease pool where there is one, so
    /// chunked copies of large files don't pile up chunks until they finish.
    private static func pooled<T>(_ body: () throws -> T) rethrows -> T {
        #if canImport(ObjectiveC)
        return try autoreleasepool(invoking: body)
        #else
        return try body()
        #endif
    }

    private final class RandomAccessFile: TyranoByteSource {
        let handle: FileHandle
        let size: UInt64

        init(url: URL) throws {
            let opened = try FileHandle(forReadingFrom: url)
            let end = try opened.seekToEnd()
            handle = opened
            size = end
        }

        deinit { try? handle.close() }

        func read(at offset: UInt64, count: Int) throws -> Data {
            guard count > 0 else { return Data() }
            try handle.seek(toOffset: offset)
            return try handle.read(upToCount: count) ?? Data()
        }
    }

    /// Opens (creating or truncating) `url` for writing, with its folders.
    private static func createOutput(_ url: URL) throws -> FileHandle {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard fm.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return try FileHandle(forWritingTo: url)
    }

    /// Copies `length` bytes from `source` at `offset` in chunks.
    private static func copy(
        from source: TyranoByteSource, offset: UInt64, length: UInt64,
        to output: FileHandle, tracker: ProgressTracker, corrupt: TyranoGameError
    ) throws {
        var position = offset
        var remaining = length
        while remaining > 0 {
            let count = Int(min(UInt64(chunkSize), remaining))
            try pooled {
                let chunk = try source.read(at: position, count: count)
                guard chunk.count == count else { throw corrupt }
                try output.write(contentsOf: chunk)
            }
            position += UInt64(count)
            remaining -= UInt64(count)
            tracker.add(UInt64(count))
        }
    }

    private static func number(_ value: Any?) -> UInt64? {
        if let number = value as? NSNumber { return number.uint64Value }
        if let int = value as? Int { return int >= 0 ? UInt64(int) : nil }
        if let string = value as? String { return UInt64(string) }
        return nil
    }

    // MARK: - asar

    private struct AsarArchive {
        var files: [String: Any]
        var dataStart: UInt64
        var fileSize: UInt64
    }

    private static func le16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private static func le32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(le16(bytes, offset)) | UInt32(le16(bytes, offset + 2)) << 16
    }

    private static func le64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        UInt64(le32(bytes, offset)) | UInt64(le32(bytes, offset + 4)) << 32
    }

    /// Reads the JSON header: four UInt32 (4, pickle size, payload size, JSON
    /// length), the JSON, then the file data at 8 + pickle size.
    private static func readAsarHeader(_ file: TyranoByteSource) throws -> AsarArchive {
        let prefix = [UInt8](try file.read(at: 0, count: 16))
        guard prefix.count == 16, le32(prefix, 0) == 4 else { throw TyranoGameError.badAsar }
        let pickleSize = UInt64(le32(prefix, 4))
        let jsonLength = UInt64(le32(prefix, 12))
        guard jsonLength > 0, jsonLength <= UInt64(maximumAsarHeader), 16 + jsonLength <= file.size,
              jsonLength <= pickleSize, 8 + pickleSize <= file.size else {
            throw TyranoGameError.badAsar
        }
        let json = try file.read(at: 16, count: Int(jsonLength))
        guard json.count == Int(jsonLength),
              let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let files = object["files"] as? [String: Any] else {
            throw TyranoGameError.badAsar
        }
        return AsarArchive(files: files, dataStart: 8 + pickleSize, fileSize: file.size)
    }

    /// The node at `components` below `files`, names matched ignoring case.
    private static func asarNode(_ components: [String], in files: [String: Any]) -> [String: Any]? {
        var current = files
        for (index, component) in components.enumerated() {
            guard let key = current.keys.first(where: { $0.caseInsensitiveCompare(component) == .orderedSame }),
                  let node = current[key] as? [String: Any] else { return nil }
            if index == components.count - 1 { return node }
            guard let children = node["files"] as? [String: Any] else { return nil }
            current = children
        }
        return nil
    }

    private static func asarTotalSize(_ files: [String: Any]) -> UInt64 {
        var total: UInt64 = 0
        for case let node as [String: Any] in files.values {
            if let children = node["files"] as? [String: Any] {
                total += asarTotalSize(children)
            } else if node["link"] == nil {
                total += number(node["size"]) ?? 0
            }
        }
        return total
    }

    private static func extractAsar(
        from file: TyranoByteSource, unpackedBeside asarURL: URL, to destination: URL, tracker: ProgressTracker
    ) throws {
        let fm = FileManager.default
        guard file.size >= 16 else { throw TyranoGameError.badAsar }
        let archive = try readAsarHeader(file)
        tracker.total = asarTotalSize(archive.files)
        let unpackedRoot = URL(fileURLWithPath: asarURL.path + ".unpacked", isDirectory: true)

        func walk(_ files: [String: Any], _ folder: [String]) throws {
            for (name, value) in files.sorted(by: { $0.key < $1.key }) {
                guard let node = value as? [String: Any] else { throw TyranoGameError.badAsar }
                let parts = try safeComponents(name)
                guard parts.count == 1 else { throw TyranoGameError.unsafePath(name) }
                let path = folder + parts
                var target = destination
                for component in path { target = target.appendingPathComponent(component) }
                if let children = node["files"] as? [String: Any] {
                    try fm.createDirectory(at: target, withIntermediateDirectories: true)
                    try walk(children, path)
                    continue
                }
                if node["link"] != nil { continue }
                guard let size = number(node["size"]) else { throw TyranoGameError.badAsar }
                let output = try createOutput(target)
                defer { try? output.close() }
                if node["unpacked"] as? Bool == true {
                    var original = unpackedRoot
                    for component in path { original = original.appendingPathComponent(component) }
                    guard isFile(original) else { continue }
                    let source = try RandomAccessFile(url: original)
                    try copy(from: source, offset: 0, length: min(size, source.size), to: output, tracker: tracker, corrupt: .badAsar)
                } else {
                    guard let offset = number(node["offset"]),
                          offset <= UInt64.max - archive.dataStart - size,
                          archive.dataStart + offset + size <= archive.fileSize else {
                        throw TyranoGameError.badAsar
                    }
                    try copy(from: file, offset: archive.dataStart + offset, length: size, to: output, tracker: tracker, corrupt: .badAsar)
                }
            }
        }
        try walk(archive.files, [])
    }

    // MARK: - zip

    private struct ZipEntry {
        var name: String
        var flags: UInt16
        var method: UInt16
        var compressedSize: UInt64
        var size: UInt64
        /// Position of the local header in the file, the exe's own bytes
        /// before an appended archive included.
        var localOffset: UInt64

        var isDirectory: Bool { name.hasSuffix("/") }
    }

    /// Reads the central directory. The archive may follow an executable, so
    /// every offset in it is shifted by where the archive actually starts.
    private static func readZipDirectory(_ file: RandomAccessFile) throws -> [ZipEntry] {
        let tailSize = Int(min(file.size, 65_557))
        guard tailSize >= 22 else { throw TyranoGameError.badZip }
        let tailStart = file.size - UInt64(tailSize)
        let tail = [UInt8](try file.read(at: tailStart, count: tailSize))
        guard tail.count == tailSize else { throw TyranoGameError.badZip }
        var found: Int?
        var index = tail.count - 22
        while index >= 0 {
            if tail[index] == 0x50, tail[index + 1] == 0x4b, tail[index + 2] == 0x05, tail[index + 3] == 0x06 {
                found = index
                break
            }
            index -= 1
        }
        guard let eocd = found else { throw TyranoGameError.badZip }
        let eocdPosition = tailStart + UInt64(eocd)
        var count = UInt64(le16(tail, eocd + 10))
        var directorySize = UInt64(le32(tail, eocd + 12))
        var directoryOffset = UInt64(le32(tail, eocd + 16))
        var directoryEnd = eocdPosition

        if count == 0xFFFF || directorySize == 0xFFFF_FFFF || directoryOffset == 0xFFFF_FFFF {
            // ZIP64: the locator sits just before the end record.
            guard eocd >= 20, le32(tail, eocd - 20) == 0x0706_4b50 else { throw TyranoGameError.badZip }
            let locatorPosition = eocdPosition - 20
            let recordOffset = le64(tail, eocd - 20 + 8)
            var record: [UInt8] = []
            var recordPosition: UInt64 = 0
            for candidate in [recordOffset, locatorPosition >= 56 ? locatorPosition - 56 : recordOffset]
            where candidate <= file.size && file.size - candidate >= 56 {
                let bytes = [UInt8](try file.read(at: candidate, count: 56))
                if bytes.count == 56, le32(bytes, 0) == 0x0606_4b50 {
                    record = bytes
                    recordPosition = candidate
                    break
                }
            }
            guard record.count == 56 else { throw TyranoGameError.badZip }
            count = le64(record, 32)
            directorySize = le64(record, 40)
            directoryOffset = le64(record, 48)
            directoryEnd = recordPosition
        }

        guard directorySize <= UInt64(maximumZipDirectory), directorySize <= directoryEnd,
              directoryOffset <= directoryEnd - directorySize else {
            throw TyranoGameError.badZip
        }
        let base = directoryEnd - directorySize - directoryOffset
        let directory = [UInt8](try file.read(at: base + directoryOffset, count: Int(directorySize)))
        guard directory.count == Int(directorySize) else { throw TyranoGameError.badZip }

        var entries: [ZipEntry] = []
        var position = 0
        while UInt64(entries.count) < count, position + 46 <= directory.count {
            guard le32(directory, position) == 0x0201_4b50 else { throw TyranoGameError.badZip }
            let flags = le16(directory, position + 8)
            let method = le16(directory, position + 10)
            var compressedSize = UInt64(le32(directory, position + 20))
            var size = UInt64(le32(directory, position + 24))
            let nameLength = Int(le16(directory, position + 28))
            let extraLength = Int(le16(directory, position + 30))
            let commentLength = Int(le16(directory, position + 32))
            var localOffset = UInt64(le32(directory, position + 42))
            let nameStart = position + 46
            let extraStart = nameStart + nameLength
            let next = extraStart + extraLength + commentLength
            guard next <= directory.count else { throw TyranoGameError.badZip }

            if size == 0xFFFF_FFFF || compressedSize == 0xFFFF_FFFF || localOffset == 0xFFFF_FFFF {
                // The ZIP64 extra field holds, in order, only the values that
                // overflowed.
                var cursor = extraStart
                var needsExtra = true
                while needsExtra, cursor + 4 <= extraStart + extraLength {
                    let id = le16(directory, cursor)
                    let length = Int(le16(directory, cursor + 2))
                    let dataStart = cursor + 4
                    guard dataStart + length <= extraStart + extraLength else { throw TyranoGameError.badZip }
                    if id == 0x0001 {
                        var field = dataStart
                        if size == 0xFFFF_FFFF {
                            guard field + 8 <= dataStart + length else { throw TyranoGameError.badZip }
                            size = le64(directory, field)
                            field += 8
                        }
                        if compressedSize == 0xFFFF_FFFF {
                            guard field + 8 <= dataStart + length else { throw TyranoGameError.badZip }
                            compressedSize = le64(directory, field)
                            field += 8
                        }
                        if localOffset == 0xFFFF_FFFF {
                            guard field + 8 <= dataStart + length else { throw TyranoGameError.badZip }
                            localOffset = le64(directory, field)
                        }
                        needsExtra = false
                    }
                    cursor = dataStart + length
                }
                if needsExtra { throw TyranoGameError.badZip }
            }

            let nameBytes = Data(directory[nameStart..<extraStart])
            let name = zipName(nameBytes, utf8Flag: flags & 0x0800 != 0).replacingOccurrences(of: "\\", with: "/")
            entries.append(ZipEntry(
                name: name, flags: flags, method: method,
                compressedSize: compressedSize, size: size, localOffset: base + localOffset
            ))
            position = next
        }
        return entries
    }

    /// UTF-8 when flagged; else UTF-8 if it decodes, Shift-JIS, or lossy.
    private static func zipName(_ bytes: Data, utf8Flag: Bool) -> String {
        if let utf8 = String(data: bytes, encoding: .utf8) { return utf8 }
        if !utf8Flag, let shiftJIS = String(data: bytes, encoding: .shiftJIS) { return shiftJIS }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The single top folder ("" for none, else "name/") the game's files
    /// sit under, or nil when the zip isn't a TyranoScript game.
    private static func zipPrefix(for entries: [ZipEntry]) -> String? {
        let target = "data/system/config.tjs"
        let lowerNames = entries.map { $0.name.lowercased() }
        for (index, entry) in entries.enumerated() {
            let lower = lowerNames[index]
            let prefix: String
            if lower == target {
                prefix = ""
            } else if lower.hasSuffix("/" + target) {
                prefix = String(entry.name.dropLast(target.count))
            } else {
                continue
            }
            if !prefix.isEmpty, prefix.dropLast().contains("/") { continue }
            let tyrano = (prefix + "tyrano/").lowercased()
            if lowerNames.contains(where: { $0.hasPrefix(tyrano) }) { return prefix }
        }
        return nil
    }

    /// Extracts the game's files and returns the prefix folder they were
    /// under ("" or "name/").
    private static func extractZip(from zipURL: URL, to destination: URL, tracker: ProgressTracker) throws -> String {
        let file = try RandomAccessFile(url: zipURL)
        let entries = try readZipDirectory(file)
        guard let prefix = zipPrefix(for: entries) else { throw TyranoGameError.badZip }
        let lowerPrefix = prefix.lowercased()

        // Check every path before writing anything.
        var selected: [(entry: ZipEntry, components: [String])] = []
        for entry in entries {
            _ = try safeComponents(entry.name)
            guard entry.name.lowercased().hasPrefix(lowerPrefix) else { continue }
            let relative = try safeComponents(String(entry.name.dropFirst(prefix.count)))
            if relative.isEmpty { continue }
            selected.append((entry, relative))
        }
        tracker.total = selected.reduce(0) { $0 + ($1.entry.isDirectory ? 0 : $1.entry.size) }

        let fm = FileManager.default
        for (entry, components) in selected {
            var target = destination
            for component in components { target = target.appendingPathComponent(component) }
            if entry.isDirectory {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            if entry.flags & 1 != 0 { throw TyranoGameError.unsupportedZipEntry(entry.name) }
            guard entry.method == 0 || entry.method == 8 else { throw TyranoGameError.unsupportedZipEntry(entry.name) }
            let header = [UInt8](try file.read(at: entry.localOffset, count: 30))
            guard header.count == 30, le32(header, 0) == 0x0403_4b50 else { throw TyranoGameError.badZip }
            let dataOffset = entry.localOffset + 30 + UInt64(le16(header, 26)) + UInt64(le16(header, 28))
            guard dataOffset + entry.compressedSize <= file.size else { throw TyranoGameError.badZip }

            let output = try createOutput(target)
            defer { try? output.close() }
            if entry.method == 0 {
                guard entry.compressedSize == entry.size else { throw TyranoGameError.badZip }
                try copy(from: file, offset: dataOffset, length: entry.size, to: output, tracker: tracker, corrupt: .badZip)
            } else if entry.size > 0 {
                try inflate(
                    from: file, offset: dataOffset, compressedSize: entry.compressedSize,
                    expectedSize: entry.size, to: output, tracker: tracker
                )
            }
        }
        return prefix
    }

    /// Inflates raw DEFLATE data with the system's Compression framework.
    private static func inflate(
        from source: RandomAccessFile, offset: UInt64, compressedSize: UInt64, expectedSize: UInt64,
        to output: FileHandle, tracker: ProgressTracker
    ) throws {
        #if canImport(Compression)
        let sourceCapacity = 1 << 18
        let outputCapacity = 1 << 20
        let input = UnsafeMutablePointer<UInt8>.allocate(capacity: sourceCapacity)
        let produced = UnsafeMutablePointer<UInt8>.allocate(capacity: outputCapacity)
        defer {
            input.deallocate()
            produced.deallocate()
        }
        var stream = compression_stream(
            dst_ptr: produced, dst_size: 0, src_ptr: UnsafePointer(input), src_size: 0, state: nil
        )
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw TyranoGameError.badZip
        }
        defer { compression_stream_destroy(&stream) }

        var position = offset
        var remaining = compressedSize
        var written: UInt64 = 0
        var finished = false
        var idleRounds = 0
        while !finished {
            if stream.src_size == 0, remaining > 0 {
                let count = Int(min(UInt64(sourceCapacity), remaining))
                let chunk = try source.read(at: position, count: count)
                guard chunk.count == count else { throw TyranoGameError.badZip }
                chunk.withUnsafeBytes { raw in
                    if let base = raw.baseAddress { memcpy(input, base, count) }
                }
                stream.src_ptr = UnsafePointer(input)
                stream.src_size = count
                position += UInt64(count)
                remaining -= UInt64(count)
            }
            stream.dst_ptr = produced
            stream.dst_size = outputCapacity
            let flags = remaining == 0 ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            let status = compression_stream_process(&stream, flags)
            guard status == COMPRESSION_STATUS_OK || status == COMPRESSION_STATUS_END else {
                throw TyranoGameError.badZip
            }
            let count = outputCapacity - stream.dst_size
            if count > 0 {
                try pooled { try output.write(contentsOf: Data(bytes: produced, count: count)) }
                written += UInt64(count)
                tracker.add(UInt64(count))
                idleRounds = 0
            } else {
                idleRounds += 1
            }
            if status == COMPRESSION_STATUS_END {
                finished = true
            } else if idleRounds > 4, stream.src_size == 0, remaining == 0 {
                // Finalizing makes no progress: the data is cut short.
                throw TyranoGameError.badZip
            }
        }
        guard written == expectedSize else { throw TyranoGameError.badZip }
        #else
        throw TyranoGameError.unsupportedZipEntry("deflate")
        #endif
    }

    // MARK: - app.asar translation patches

    /// A binary patch for app.asar shipped as an Electron app folder
    /// (resources/app: main.js, X.json, X.bin.gz) that rebuilds a translated
    /// app.asar on a PC's first launch. Mikage can't run main.js, so it reads
    /// the patch itself and unpacks the rebuilt archive without writing it.
    ///
    /// X.json: `size` and `sha256` of the result, `sources` (size and
    /// sha256 of each app.asar build it applies to) and `parts`, in order:
    /// `[offset, length]` copies from the gunzipped X.bin.gz;
    /// `[offset for source 0, offset for source 1, ..., length]` copies from
    /// app.asar at the offset for the matching source.
    private struct AsarPatch {
        var targetSize: UInt64
        var targetSHA256: String
        var sources: [(size: UInt64, sha256: String)]
        var parts: [[UInt64]]
        var literalURL: URL

        static func find(in gameDirectory: URL) throws -> AsarPatch? {
            guard let folder = TyranoGame.resolve(["resources", "app"], in: gameDirectory),
                  TyranoGame.isDirectory(folder.url) else { return nil }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.url.path)) ?? []
            for name in names.sorted() where name.lowercased().hasSuffix(".json") {
                let stem = String(name.dropLast(5))
                guard let literal = names.first(where: { $0.caseInsensitiveCompare(stem + ".bin.gz") == .orderedSame }),
                      let data = try? Data(contentsOf: folder.url.appendingPathComponent(name)),
                      let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      object["parts"] != nil, object["sources"] != nil else { continue }
                guard let size = TyranoGame.number(object["size"]), let sha = object["sha256"] as? String,
                      let rawSources = object["sources"] as? [[String: Any]], !rawSources.isEmpty,
                      let rawParts = object["parts"] as? [[Any]] else { throw TyranoGameError.badPatch }
                var sources: [(size: UInt64, sha256: String)] = []
                for item in rawSources {
                    guard let itemSize = TyranoGame.number(item["size"]), let itemSHA = item["sha256"] as? String else {
                        throw TyranoGameError.badPatch
                    }
                    sources.append((itemSize, itemSHA.lowercased()))
                }
                var parts: [[UInt64]] = []
                for raw in rawParts {
                    let values = raw.compactMap { TyranoGame.number($0) }
                    guard values.count == raw.count, values.count == 2 || values.count == sources.count + 1 else {
                        throw TyranoGameError.badPatch
                    }
                    parts.append(values)
                }
                return AsarPatch(
                    targetSize: size, targetSHA256: sha.lowercased(), sources: sources, parts: parts,
                    literalURL: folder.url.appendingPathComponent(literal)
                )
            }
            return nil
        }

        /// The patched app.asar read through `file`, checked against the
        /// patch's SHA-256. `file` itself when it is already the patched
        /// build (the patch was installed on a PC before copying).
        func apply(to file: RandomAccessFile) throws -> TyranoByteSource {
            let hash = try TyranoGame.sha256(of: file)
            if file.size == targetSize, hash == targetSHA256 { return file }
            guard let basis = sources.firstIndex(where: { $0.size == file.size && $0.sha256 == hash }) else {
                throw TyranoGameError.patchMismatch
            }
            let literal = try TyranoGame.gunzip(Data(contentsOf: literalURL))
            var segments: [PatchedAsar.Segment] = []
            var total: UInt64 = 0
            for part in parts {
                let length = part[part.count - 1]
                let fromLiteral = part.count == 2
                let start = fromLiteral ? part[0] : part[basis]
                let available = fromLiteral ? UInt64(literal.count) : file.size
                guard length > 0, start <= available, length <= available - start else { throw TyranoGameError.badPatch }
                segments.append(.init(start: total, length: length, fromLiteral: fromLiteral, sourceOffset: start))
                total += length
            }
            guard total == targetSize else { throw TyranoGameError.badPatch }
            let patched = PatchedAsar(file: file, literal: literal, segments: segments, size: total)
            guard try TyranoGame.sha256(of: patched) == targetSHA256 else { throw TyranoGameError.badPatch }
            return patched
        }
    }

    /// The patched app.asar as a byte source over the original and the
    /// patch's literal bytes.
    private final class PatchedAsar: TyranoByteSource {
        struct Segment {
            var start: UInt64
            var length: UInt64
            var fromLiteral: Bool
            var sourceOffset: UInt64
        }

        let file: RandomAccessFile
        let literal: Data
        let segments: [Segment]
        let size: UInt64

        init(file: RandomAccessFile, literal: Data, segments: [Segment], size: UInt64) {
            self.file = file
            self.literal = literal
            self.segments = segments
            self.size = size
        }

        func read(at offset: UInt64, count: Int) throws -> Data {
            guard count > 0, offset < size else { return Data() }
            var result = Data()
            result.reserveCapacity(count)
            var position = offset
            let end = min(size, offset + UInt64(count))
            // Segments are in order; find the first one holding `offset`.
            var low = 0
            var high = segments.count - 1
            while low < high {
                let middle = (low + high + 1) / 2
                if segments[middle].start <= position { low = middle } else { high = middle - 1 }
            }
            var index = low
            while position < end, index < segments.count {
                let segment = segments[index]
                let inside = position - segment.start
                let take = min(segment.length - inside, end - position)
                let from = segment.sourceOffset + inside
                if segment.fromLiteral {
                    let lower = literal.startIndex + Int(from)
                    result.append(literal[lower..<(lower + Int(take))])
                } else {
                    let chunk = try file.read(at: from, count: Int(take))
                    guard chunk.count == Int(take) else { throw TyranoGameError.badAsar }
                    result.append(chunk)
                }
                position += take
                index += 1
            }
            return result
        }
    }

    private static func sha256(of source: TyranoByteSource) throws -> String {
        #if canImport(CryptoKit)
        var hasher = SHA256()
        var position: UInt64 = 0
        let step = 4 << 20
        while position < source.size {
            let count = Int(min(UInt64(step), source.size - position))
            try pooled {
                let chunk = try source.read(at: position, count: count)
                guard chunk.count == count else { throw TyranoGameError.badAsar }
                hasher.update(data: chunk)
            }
            position += UInt64(count)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        #else
        throw TyranoGameError.badPatch
        #endif
    }

    /// Unpacks a gzip member (RFC 1952) whose data is raw DEFLATE.
    private static func gunzip(_ data: Data) throws -> Data {
        #if canImport(Compression)
        let bytes = [UInt8](data)
        guard bytes.count >= 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else { throw TyranoGameError.badPatch }
        let flags = bytes[3]
        var index = 10
        if flags & 4 != 0 {
            guard index + 2 <= bytes.count else { throw TyranoGameError.badPatch }
            index += 2 + Int(le16(bytes, index))
        }
        for flag in [UInt8(8), UInt8(16)] where flags & flag != 0 {
            while index < bytes.count, bytes[index] != 0 { index += 1 }
            index += 1
        }
        if flags & 2 != 0 { index += 2 }
        guard index < bytes.count - 8 else { throw TyranoGameError.badPatch }
        let expected = Int(le32(bytes, bytes.count - 4))
        guard expected > 0, expected <= 512 << 20 else { throw TyranoGameError.badPatch }
        var output = Data(count: expected + 1)
        let produced = output.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) -> Int in
            bytes.withUnsafeBufferPointer { source in
                compression_decode_buffer(
                    target.bindMemory(to: UInt8.self).baseAddress!, expected + 1,
                    source.baseAddress! + index, bytes.count - 8 - index,
                    nil, COMPRESSION_ZLIB
                )
            }
        }
        guard produced == expected else { throw TyranoGameError.badPatch }
        output.count = produced
        return output
        #else
        throw TyranoGameError.badPatch
        #endif
    }

}
