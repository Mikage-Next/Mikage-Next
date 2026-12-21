// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A screenshot taken in a game, kept in Mikage's screenshot library.
public struct Screenshot: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public let url: URL
    /// The game's record id; nil for a file in no game's folder.
    public let gameID: UUID?
    public let date: Date
    public let byteCount: Int64

    public init(url: URL, gameID: UUID?, date: Date, byteCount: Int64) {
        self.url = url
        self.gameID = gameID
        self.date = date
        self.byteCount = byteCount
    }
}

/// The screenshot library: `<root>/<record id>/<name>.png`, with the game's
/// title in `<root>/<record id>/game.json` so the screenshots of a game that
/// has since left the library still show its name.
public struct ScreenshotStore: Sendable {
    public static let fileExtension = "png"
    private static let infoName = "game.json"

    private struct Info: Codable {
        var title: String
    }

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public func folder(for gameID: UUID) -> URL {
        root.appendingPathComponent(gameID.uuidString, isDirectory: true)
    }

    /// A new, unused file for a screenshot of the game taken at `date`, such
    /// as "Screenshot 2026-12-17 10.43.21.png" (local time), with the game's
    /// folder made and its title noted. Nothing is written at the URL.
    public func newFileURL(gameID: UUID, title: String, date: Date = Date()) throws -> URL {
        let fm = FileManager.default
        let folder = folder(for: gameID)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try noteTitle(title, in: folder)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let base = "Screenshot \(formatter.string(from: date))"
        var name = base
        var suffix = 1
        while fm.fileExists(atPath: folder.appendingPathComponent("\(name).\(Self.fileExtension)").path) {
            suffix += 1
            name = "\(base) \(suffix)"
        }
        return folder.appendingPathComponent("\(name).\(Self.fileExtension)")
    }

    /// Writes PNG data as a new screenshot of the game.
    @discardableResult
    public func save(_ png: Data, gameID: UUID, title: String, date: Date = Date()) throws -> Screenshot {
        let url = try newFileURL(gameID: gameID, title: title, date: date)
        try png.write(to: url, options: .atomic)
        // The library sorts by the file's date.
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        return Screenshot(url: url, gameID: gameID, date: date, byteCount: Int64(png.count))
    }

    /// The screenshots of one game, or of every game when `gameID` is nil,
    /// newest first.
    public func list(gameID: UUID? = nil) -> [Screenshot] {
        let folders: [URL]
        if let gameID {
            folders = [folder(for: gameID)]
        } else {
            folders = gameFolders()
        }
        return folders.flatMap { folder -> [Screenshot] in
            let id = UUID(uuidString: folder.lastPathComponent)
            return files(in: folder).map { url in
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                return Screenshot(
                    url: url,
                    gameID: id,
                    date: values?.contentModificationDate ?? .distantPast,
                    byteCount: Int64(values?.fileSize ?? 0)
                )
            }
        }
        .sorted { $0.date != $1.date ? $0.date > $1.date : $0.url.lastPathComponent > $1.url.lastPathComponent }
    }

    /// How many screenshots the game has, without reading their dates.
    public func count(gameID: UUID) -> Int {
        files(in: folder(for: gameID)).count
    }

    /// The title noted when the game's first screenshot was taken.
    public func title(for gameID: UUID) -> String? {
        guard let data = try? Data(contentsOf: folder(for: gameID).appendingPathComponent(Self.infoName)),
              let info = try? JSONDecoder().decode(Info.self, from: data) else { return nil }
        return info.title
    }

    /// Deletes the files, and a game's folder once it holds none.
    public func delete(_ screenshots: [Screenshot]) throws {
        let fm = FileManager.default
        var folders = Set<URL>()
        for screenshot in screenshots {
            // Only files inside the library.
            let folder = screenshot.url.deletingLastPathComponent()
            guard folder.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path else {
                continue
            }
            if fm.fileExists(atPath: screenshot.url.path) {
                try fm.removeItem(at: screenshot.url)
            }
            folders.insert(folder)
        }
        for folder in folders where files(in: folder).isEmpty {
            try? fm.removeItem(at: folder)
        }
    }

    private func gameFolders() -> [URL] {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return folders.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    private func files(in folder: URL) -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return urls.filter { $0.pathExtension.lowercased() == Self.fileExtension }
    }

    private func noteTitle(_ title: String, in folder: URL) throws {
        let url = folder.appendingPathComponent(Self.infoName)
        if let data = try? Data(contentsOf: url),
           let info = try? JSONDecoder().decode(Info.self, from: data),
           info.title == title {
            return
        }
        try JSONEncoder().encode(Info(title: title)).write(to: url, options: .atomic)
    }
}

extension LibraryRepository {
    /// Screenshots taken in games, one folder per record id. Kept when a
    /// game leaves the library.
    public var screenshotsRoot: URL { metadataRoot.appendingPathComponent("Screenshots", isDirectory: true) }

    public var screenshots: ScreenshotStore { ScreenshotStore(root: screenshotsRoot) }
}
