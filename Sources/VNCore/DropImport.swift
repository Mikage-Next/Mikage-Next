import Foundation

// Sorting the files and folders dropped on Mikage into what can be added:
// game folders, folders that hold several games, archives (split parts put
// together) and the rest.

/// A game folder found in a drop.
public struct DroppedGame: Sendable, Equatable, Identifiable {
    public var url: URL
    /// Engines recognized in the folder; empty when none was.
    public var engines: [EngineID]
    public var byteCount: Int64

    public var id: String { url.standardizedFileURL.path }
    /// The folder's name; a disc image (a dropped .iso) is named without
    /// its extension, as the folder it gets.
    public var name: String {
        let isFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        return isFile ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
    }

    public init(url: URL, engines: [EngineID], byteCount: Int64) {
        self.url = url
        self.engines = engines
        self.byteCount = byteCount
    }
}

/// A dropped folder: a game itself, or a folder that holds several.
public struct DroppedFolder: Sendable, Equatable, Identifiable {
    public var url: URL
    /// The folder itself when it is a game (or nothing in it was recognized);
    /// otherwise the games found inside it.
    public var games: [DroppedGame]
    /// Whether `games` were found inside the folder rather than being it.
    public var isCollection: Bool

    public var id: String { url.standardizedFileURL.path }
    public var name: String { url.lastPathComponent }
    public var byteCount: Int64 { games.reduce(0) { $0 + $1.byteCount } }
}

/// An archive in a drop, with all of its parts that were dropped.
public struct DroppedArchive: Sendable, Equatable, Identifiable {
    /// The files in reading order.
    public var parts: [URL]
    /// The part that is missing, or nil when the set is complete.
    public var missingPart: String?
    public var byteCount: Int64

    public var id: String { parts[0].standardizedFileURL.path }
    public var first: URL { parts[0] }
    public var isSplit: Bool { parts.count > 1 || missingPart != nil }
}

/// Everything in one drop, sorted.
public struct DropContents: Sendable, Equatable {
    public var folders: [DroppedFolder] = []
    public var archives: [DroppedArchive] = []
    /// Dropped files that are neither folders nor archives.
    public var others: [URL] = []

    public init(folders: [DroppedFolder] = [], archives: [DroppedArchive] = [], others: [URL] = []) {
        self.folders = folders
        self.archives = archives
        self.others = others
    }

    public var complete: [DroppedArchive] { archives.filter { $0.missingPart == nil } }
    public var incomplete: [DroppedArchive] { archives.filter { $0.missingPart != nil } }
    public var isEmpty: Bool { folders.isEmpty && archives.isEmpty && others.isEmpty }
}

public enum DropSorter {
    /// How deep a dropped folder is searched for games.
    static let collectionDepth = 2

    /// Sorts `urls` (files and folders). Archive files are grouped across the
    /// whole drop, so parts dropped together form one archive, wherever in
    /// the list they are.
    public static func sort(_ urls: [URL]) -> DropContents {
        var contents = DropContents()
        var archiveFiles: [URL] = []
        var seen = Set<String>()
        for url in urls {
            guard seen.insert(url.standardizedFileURL.path).inserted else { continue }
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            if isDirectory {
                contents.folders.append(folder(url))
            } else if ArchiveFileName(url.lastPathComponent) != nil {
                archiveFiles.append(url)
            } else if DiscImage.isBSXXImage(url) {
                // A BSXX package disc image is played as it is: it gets a
                // folder of its own, like a game folder.
                let game = DroppedGame(url: url, engines: [.bsxx], byteCount: fileSize(url))
                contents.folders.append(DroppedFolder(url: url, games: [game], isCollection: false))
            } else {
                contents.others.append(url)
            }
        }
        for set in ArchiveParts.group(archiveFiles) {
            contents.archives.append(DroppedArchive(
                parts: set,
                missingPart: ArchiveParts.missingPart(in: set),
                byteCount: set.reduce(0) { $0 + fileSize($1) }
            ))
        }
        return contents
    }

    /// A dropped folder as a game, or as the games inside it.
    static func folder(_ url: URL) -> DroppedFolder {
        let engines = (try? GameScanner.detectEngines(in: url)) ?? []
        if engines.isEmpty {
            let inside = gamesInside(url, depth: collectionDepth)
            if !inside.isEmpty {
                return DroppedFolder(url: url, games: inside, isCollection: true)
            }
        }
        return DroppedFolder(url: url, games: [DroppedGame(url: url, engines: engines, byteCount: folderSize(url))], isCollection: false)
    }

    /// The game folders inside `url`, `depth` levels down at most. A folder
    /// recognized as a game is not searched further.
    static func gamesInside(_ url: URL, depth: Int) -> [DroppedGame] {
        guard depth > 0 else { return [] }
        let children = ((try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]
        )) ?? [])
            .filter {
                let values = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                return values?.isDirectory == true && values?.isSymbolicLink != true
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var games: [DroppedGame] = []
        for child in children {
            let engines = (try? GameScanner.detectEngines(in: child)) ?? []
            if engines.isEmpty {
                games += gamesInside(child, depth: depth - 1)
            } else {
                games.append(DroppedGame(url: child, engines: engines, byteCount: folderSize(child)))
            }
        }
        return games
    }

    static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    /// Total size of the files in a folder.
    public static func folderSize(_ url: URL) -> Int64 {
        guard let walker = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: []
        ) else { return 0 }
        var total: Int64 = 0
        for case let item as URL in walker {
            let values = try? item.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
        }
        return total
    }
}

extension LibraryRepository {
    /// Copies a game folder into the library as `folderName`, file by file so
    /// `progress` can follow the bytes copied; returning false from it stops
    /// the copy and nothing is added. Like `importFolder`, the copy goes to a
    /// staging folder first and is moved in when complete.
    public func copyGameFolder(
        _ source: URL,
        folderName: String,
        engine: EngineID,
        addedAt: Date = Date(),
        progress: (_ copiedBytes: Int64) -> Bool
    ) throws {
        let staging = try makeStagingDirectory()
        defer { try? FileManager.default.removeItem(at: staging) }
        let fm = FileManager.default
        // A disc image (a dropped .iso) is copied into the new folder.
        if (try? source.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            try fm.copyItem(at: source, to: staging.appendingPathComponent(source.lastPathComponent))
            if !progress(DropSorter.fileSize(source)) { throw CocoaError(.userCancelled) }
            try adoptStagedFolder(staging, folderName: folderName, engine: engine, addedAt: addedAt)
            return
        }
        guard let walker = fm.enumerator(
            at: source,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
            options: []
        ) else { throw LibraryError.noGame }
        // Compared resolved, since the enumerator may report /private/var
        // for a source given as /var.
        let base = source.resolvingSymlinksInPath().pathComponents.count
        var copied: Int64 = 0
        for case let item as URL in walker {
            let values = try item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
            if values.isSymbolicLink == true { throw LibraryError.symbolicLink }
            let relative = item.resolvingSymlinksInPath().pathComponents.dropFirst(base)
            let target = relative.reduce(staging) { $0.appendingPathComponent($1) }
            if values.isDirectory == true {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
            } else {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: item, to: target)
                copied += Int64(values.fileSize ?? 0)
            }
            if !progress(copied) { throw CocoaError(.userCancelled) }
        }
        try adoptStagedFolder(staging, folderName: folderName, engine: engine, addedAt: addedAt)
    }
}
