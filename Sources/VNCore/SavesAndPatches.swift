// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

// MARK: - Save files

/// One file in a game's savedata folder, for engines whose save format
/// Mikage doesn't read: shown by name, date and size.
public struct SaveFileInfo: Equatable, Sendable, Identifiable {
    /// Path inside the savedata folder.
    public var relativePath: String
    public var date: Date
    public var byteCount: Int64

    public var id: String { relativePath }

    public init(relativePath: String, date: Date, byteCount: Int64) {
        self.relativePath = relativePath
        self.date = date
        self.byteCount = byteCount
    }
}

public enum SaveFiles {
    /// Every file in `directory` and its subfolders, newest first. Hidden
    /// files are left out.
    public static func list(in directory: URL) -> [SaveFileInfo] {
        let fm = FileManager.default
        let base = directory.standardizedFileURL.resolvingSymlinksInPath()
        guard let enumerator = fm.enumerator(
            at: base,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var files: [SaveFileInfo] = []
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard path.hasPrefix(prefix) else { continue }
            files.append(SaveFileInfo(
                relativePath: String(path.dropFirst(prefix.count)),
                date: values.contentModificationDate ?? .distantPast,
                byteCount: Int64(values.fileSize ?? 0)
            ))
        }
        return files.sorted {
            $0.date != $1.date ? $0.date > $1.date
                : $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending
        }
    }

    public static func delete(_ relativePath: String, in directory: URL) throws {
        try FileManager.default.removeItem(at: GameScanner.containedURL(relativePath, in: directory))
    }

    /// Whether `directory` holds at least one file.
    public static func hasFiles(in directory: URL) -> Bool {
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        ) else { return false }
        for case let url as URL in enumerator where (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            return true
        }
        return false
    }

    /// Copies everything in `source` into `saves`, replacing files with the
    /// same path and keeping the others. Returns the number of files copied.
    @discardableResult
    public static func merge(from source: URL, into saves: URL) throws -> Int {
        let fm = FileManager.default
        try fm.createDirectory(at: saves, withIntermediateDirectories: true)
        var copied = 0
        for file in list(in: source) {
            let from = try GameScanner.containedURL(file.relativePath, in: source)
            let to = saves.appendingPathComponent(file.relativePath)
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: to.path) { try fm.removeItem(at: to) }
            try fm.copyItem(at: from, to: to)
            copied += 1
        }
        return copied
    }

    /// The folder in an imported folder or extracted zip that holds the
    /// saves: a savedata folder inside it (or `save`, a BSXX game's folder
    /// as the PC version keeps it), or a single folder that wraps
    /// everything (what Export's zip holds), else the folder itself.
    public static func importRoot(in folder: URL) -> URL {
        let fm = FileManager.default
        var current = folder
        for _ in 0..<4 {
            let entries = ((try? fm.contentsOfDirectory(at: current, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
                .filter { $0.lastPathComponent != "__MACOSX" }
            let names = [LibraryRepository.savesFolderName, "save"].map(GameScanner.normalized)
            if let saves = entries.first(where: { names.contains(GameScanner.normalized($0.lastPathComponent)) }),
               (try? saves.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                return saves
            }
            guard entries.count == 1, let only = entries.first,
                  (try? only.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { break }
            current = only
        }
        return current
    }
}

// MARK: - Backups

/// A copy of a game's savedata folder that Mikage keeps outside the game
/// folder.
public struct SaveBackup: Codable, Equatable, Sendable, Identifiable {
    public enum Reason: String, Codable, Sendable {
        case manual
        case beforeAddingPatch
        case beforeRemovingPatch
        case beforeRestore
        case beforeImport
        case beforeDelete
    }

    /// The backup's folder name.
    public var id: String
    public var date: Date
    public var reason: Reason
    public var fileCount: Int
    public var byteCount: Int64
    /// The patch added or removed, for those reasons.
    public var patchName: String?

    public init(id: String, date: Date, reason: Reason, fileCount: Int, byteCount: Int64, patchName: String? = nil) {
        self.id = id
        self.date = date
        self.reason = reason
        self.fileCount = fileCount
        self.byteCount = byteCount
        self.patchName = patchName
    }
}

/// The backups of one game's saves: `<root>/<id>/info.json` and
/// `<root>/<id>/savedata/`. The newest `keep` are kept.
public struct SaveBackupStore: Sendable {
    public static let keep = 5
    private static let infoName = "info.json"

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// Newest first; folders without readable info are left out.
    public func list() -> [SaveBackup] {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(Self.infoName)),
                  var backup = try? decoder.decode(SaveBackup.self, from: data) else { return nil }
            backup.id = folder.lastPathComponent
            return backup
        }
        .sorted { $0.date != $1.date ? $0.date > $1.date : $0.id > $1.id }
    }

    /// The backed-up savedata folder.
    public func savesURL(for backup: SaveBackup) throws -> URL {
        try GameScanner.containedURL(backup.id, in: root).appendingPathComponent(LibraryRepository.savesFolderName, isDirectory: true)
    }

    /// Copies `saves` into a new backup. Returns nil, and writes nothing,
    /// when there are no saves to copy. `keeping` is never pruned.
    @discardableResult
    public func backUp(
        _ saves: URL,
        reason: SaveBackup.Reason,
        patchName: String? = nil,
        date: Date = Date(),
        keeping: String? = nil
    ) throws -> SaveBackup? {
        guard SaveFiles.hasFiles(in: saves) else { return nil }
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        var id = formatter.string(from: date)
        var suffix = 1
        while fm.fileExists(atPath: root.appendingPathComponent(id).path) {
            suffix += 1
            id = formatter.string(from: date) + "-\(suffix)"
        }
        let folder = root.appendingPathComponent(id, isDirectory: true)
        let staging = root.appendingPathComponent(".\(id).partial", isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            try fm.copyItem(at: saves, to: staging.appendingPathComponent(LibraryRepository.savesFolderName, isDirectory: true))
            let files = SaveFiles.list(in: staging.appendingPathComponent(LibraryRepository.savesFolderName, isDirectory: true))
            let backup = SaveBackup(
                id: id, date: date, reason: reason,
                fileCount: files.count, byteCount: files.reduce(0) { $0 + $1.byteCount },
                patchName: patchName
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(backup).write(to: staging.appendingPathComponent(Self.infoName), options: .atomic)
            try fm.moveItem(at: staging, to: folder)
            prune(keeping: keeping)
            return backup
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    /// Replaces `saves` with the backup's copy, after backing up what is
    /// there now. Returns that new backup, if there was anything to copy.
    @discardableResult
    public func restore(_ backup: SaveBackup, into saves: URL, date: Date = Date()) throws -> SaveBackup? {
        let fm = FileManager.default
        let source = try savesURL(for: backup)
        guard fm.fileExists(atPath: source.path) else { throw LibraryError.noGame }
        let before = try backUp(saves, reason: .beforeRestore, date: date, keeping: backup.id)
        let parent = saves.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".\(LibraryRepository.savesFolderName).restoring", isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.copyItem(at: source, to: staging)
        if fm.fileExists(atPath: saves.path) {
            try fm.removeItem(at: saves)
        }
        try fm.moveItem(at: staging, to: saves)
        prune(keeping: nil)
        return before
    }

    public func delete(_ backup: SaveBackup) throws {
        try FileManager.default.removeItem(at: GameScanner.containedURL(backup.id, in: root))
    }

    /// Drops the oldest backups beyond `keep`, never `keeping`.
    private func prune(keeping: String?) {
        let fm = FileManager.default
        var extra = list().count - Self.keep
        guard extra > 0 else { return }
        for backup in list().reversed() where extra > 0 && backup.id != keeping {
            if (try? fm.removeItem(at: root.appendingPathComponent(backup.id))) != nil { extra -= 1 }
        }
    }
}

// MARK: - Patches

/// A patch Mikage copied into a game folder, with what it needs to take it
/// out again: `<root>/<id>/patch.json` and the game files it replaced in
/// `<root>/<id>/originals/`.
public struct InstalledPatch: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    /// The picked folder, archive or executable.
    public var name: String
    public var addedAt: Date
    /// Every file the patch put in the game folder, relative to it.
    public var files: [String]
    /// The files among them that replaced the game's own.
    public var replaced: [String]
    /// Folders the patch created, deepest first, removed again when empty.
    public var createdFolders: [String]
    /// The startup file the patch added, if the engine sees one.
    public var startup: String?
    /// "zh-Hans", "zh-Hant", "en" or "ja", from the names.
    public var language: String?

    public init(
        id: UUID = UUID(), name: String, addedAt: Date = Date(), files: [String], replaced: [String],
        createdFolders: [String] = [], startup: String? = nil, language: String? = nil
    ) {
        self.id = id
        self.name = name
        self.addedAt = addedAt
        self.files = files
        self.replaced = replaced
        self.createdFolders = createdFolders
        self.startup = startup
        self.language = language
    }
}

/// What a patch would do to a game folder, shown before it is added.
public struct PatchPlan: Equatable, Sendable {
    public struct File: Equatable, Sendable, Identifiable {
        /// Path in the game folder (and in the staged patch).
        public var relativePath: String
        public var byteCount: Int64
        /// The game folder already has a file at this path.
        public var replaces: Bool
        /// A file at the folder's top that an engine starts from (.exe, .xp3,
        /// .bch).
        public var looksLikeStartup: Bool
        public var language: String?

        public var id: String { relativePath }
    }

    public var name: String
    /// The folder the files are copied from.
    public var source: URL
    public var files: [File]
    public var language: String?

    public var byteCount: Int64 { files.reduce(0) { $0 + $1.byteCount } }
    public var replacedCount: Int { files.filter(\.replaces).count }
}

public enum PatchError: LocalizedError, Equatable {
    case empty
    case tooManyFiles(Int)

    public var errorDescription: String? {
        switch self {
        case .empty:
            return String(localized: "There are no files to add in this patch.")
        case .tooManyFiles(let count):
            return String(localized: "This patch holds \(count) files, more than a patch usually does. Is it a whole game? Add it from the library instead.")
        }
    }
}

public enum Patches {
    static let maximumFiles = 20_000

    /// The language a file name is tagged with: "zh-Hans", "zh-Hant", "en"
    /// or "ja", Chinese first.
    public static func language(of fileName: String) -> String? {
        let tags = StartupLanguage.tags(in: fileName)
        for (language, code) in [(StartupLanguage.simplifiedChinese, "zh-Hans"), (.traditionalChinese, "zh-Hant"), (.english, "en"), (.japanese, "ja")]
            where tags.contains(language) {
            return code
        }
        return nil
    }

    /// The folder in a staged patch whose files go into the game folder:
    /// folders that wrap everything are stepped into, unless the game folder
    /// has a folder by that name (a patch of only `Pk/` keeps it).
    public static func contentRoot(of staged: URL, gameDirectory: URL) -> URL {
        let fm = FileManager.default
        var current = staged
        for _ in 0..<4 {
            let entries = ((try? fm.contentsOfDirectory(at: current, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
                .filter { $0.lastPathComponent != "__MACOSX" }
            guard entries.count == 1, let only = entries.first,
                  (try? only.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { break }
            var isDirectory = ObjCBool(false)
            if let inGame = try? GameScanner.containedURL(only.lastPathComponent, in: gameDirectory),
               fm.fileExists(atPath: inGame.path, isDirectory: &isDirectory), isDirectory.boolValue {
                break
            }
            current = only
        }
        return current
    }

    /// Lists what copying `source` into `gameDirectory` would add and replace.
    /// The saves folder (savedata, or `savesFolder` such as BSXX's `save`)
    /// is never touched.
    public static func plan(name: String, source: URL, gameDirectory: URL, savesFolder: String? = nil) throws -> PatchPlan {
        let fm = FileManager.default
        let saveFolders = Set([LibraryRepository.savesFolderName, savesFolder].compactMap { $0.map(GameScanner.normalized) })
        var files: [PatchPlan.File] = []
        for file in SaveFiles.list(in: source) {
            let parts = file.relativePath.split(separator: "/").map(String.init)
            guard let first = parts.first, !saveFolders.contains(GameScanner.normalized(first)),
                  !ArchiveNames.isIgnorable(parts) else { continue }
            let target = try GameScanner.containedURL(file.relativePath, in: gameDirectory)
            var isDirectory = ObjCBool(false)
            let exists = fm.fileExists(atPath: target.path, isDirectory: &isDirectory)
            let ext = GameScanner.normalized((file.relativePath as NSString).pathExtension)
            files.append(PatchPlan.File(
                relativePath: file.relativePath,
                byteCount: file.byteCount,
                replaces: exists && !isDirectory.boolValue,
                looksLikeStartup: parts.count == 1 && ["exe", "xp3", "bch"].contains(ext),
                language: language(of: parts[parts.count - 1])
            ))
            if files.count > maximumFiles { throw PatchError.tooManyFiles(files.count) }
        }
        guard !files.isEmpty else { throw PatchError.empty }
        files.sort {
            if $0.looksLikeStartup != $1.looksLikeStartup { return $0.looksLikeStartup }
            if $0.replaces != $1.replaces { return !$0.replaces }
            return $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending
        }
        let language = files.first(where: { $0.looksLikeStartup && $0.language != nil })?.language
            ?? Self.language(of: name)
            ?? files.compactMap(\.language).first
        return PatchPlan(name: name, source: source, files: files, language: language)
    }
}

/// The patches Mikage added to one game, kept at `root`.
public struct PatchStore: Sendable {
    private static let manifestName = "patch.json"
    private static let originalsName = "originals"

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// Oldest first.
    public func list() -> [InstalledPatch] {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(Self.manifestName)) else { return nil }
            return try? decoder.decode(InstalledPatch.self, from: data)
        }
        .sorted { $0.addedAt < $1.addedAt }
    }

    /// Copies the plan's files into `gameDirectory`, after moving each game
    /// file it replaces into the store. On failure everything copied so far
    /// is taken out again and the originals put back.
    public func install(_ plan: PatchPlan, into gameDirectory: URL, engine: EngineID, date: Date = Date()) throws -> InstalledPatch {
        let fm = FileManager.default
        let id = UUID()
        let folder = root.appendingPathComponent(id.uuidString, isDirectory: true)
        let originals = folder.appendingPathComponent(Self.originalsName, isDirectory: true)
        try fm.createDirectory(at: originals, withIntermediateDirectories: true)
        let before = Set(((try? GameScanner.startupCandidates(in: gameDirectory, engine: engine)) ?? []).map(\.relativePath))

        // Whole seconds, as the manifest stores them.
        var patch = InstalledPatch(id: id, name: plan.name, addedAt: Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down)), files: [], replaced: [], language: plan.language)
        var created = Set<String>()
        do {
            for file in plan.files {
                let from = try GameScanner.containedURL(file.relativePath, in: plan.source)
                let to = try GameScanner.containedURL(file.relativePath, in: gameDirectory)
                // Folders the patch makes, so removing it can take them out.
                let parts = file.relativePath.split(separator: "/").map(String.init)
                for depth in stride(from: 1, to: parts.count, by: 1) {
                    let path = parts.prefix(depth).joined(separator: "/")
                    if !created.contains(path), !fm.fileExists(atPath: gameDirectory.appendingPathComponent(path).path) {
                        created.insert(path)
                    }
                }
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                var isDirectory = ObjCBool(false)
                if fm.fileExists(atPath: to.path, isDirectory: &isDirectory) {
                    if isDirectory.boolValue { continue }
                    let saved = originals.appendingPathComponent(file.relativePath)
                    try fm.createDirectory(at: saved.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: to, to: saved)
                    patch.replaced.append(file.relativePath)
                }
                patch.files.append(file.relativePath)
                try fm.copyItem(at: from, to: to)
            }
            patch.createdFolders = created.sorted { $0.split(separator: "/").count > $1.split(separator: "/").count }
            let after = (try? GameScanner.startupCandidates(in: gameDirectory, engine: engine)) ?? []
            let added = Set(patch.files.map(GameScanner.normalized))
            patch.startup = after.first { !before.contains($0.relativePath) && added.contains(GameScanner.normalized($0.relativePath)) }?.relativePath
                ?? after.first { added.contains(GameScanner.normalized($0.relativePath)) }?.relativePath
            if let startup = patch.startup, let language = Patches.language(of: startup) {
                patch.language = language
            }
            try write(patch)
            return patch
        } catch {
            patch.createdFolders = created.sorted { $0.split(separator: "/").count > $1.split(separator: "/").count }
            try? takeOut(patch, from: gameDirectory)
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    /// Deletes the patch's files from `gameDirectory` and puts back the game
    /// files it replaced.
    public func remove(_ patch: InstalledPatch, from gameDirectory: URL) throws {
        try takeOut(patch, from: gameDirectory)
        try FileManager.default.removeItem(at: root.appendingPathComponent(patch.id.uuidString, isDirectory: true))
    }

    private func takeOut(_ patch: InstalledPatch, from gameDirectory: URL) throws {
        let fm = FileManager.default
        let originals = root.appendingPathComponent(patch.id.uuidString, isDirectory: true)
            .appendingPathComponent(Self.originalsName, isDirectory: true)
        let replaced = Set(patch.replaced)
        for path in patch.files {
            let target = try GameScanner.containedURL(path, in: gameDirectory)
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            if replaced.contains(path) {
                let saved = originals.appendingPathComponent(path)
                if fm.fileExists(atPath: saved.path) {
                    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: saved, to: target)
                }
            }
        }
        for path in patch.createdFolders {
            guard let folder = try? GameScanner.containedURL(path, in: gameDirectory),
                  let contents = try? fm.contentsOfDirectory(atPath: folder.path),
                  contents.allSatisfy({ $0 == ".DS_Store" }) else { continue }
            try? fm.removeItem(at: folder)
        }
    }

    private func write(_ patch: InstalledPatch) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let folder = root.appendingPathComponent(patch.id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try encoder.encode(patch).write(to: folder.appendingPathComponent(Self.manifestName), options: .atomic)
    }
}

// MARK: - Repository

extension LibraryRepository {
    /// Backups of each game's saves, one folder per record id.
    public var saveBackupsRoot: URL { metadataRoot.appendingPathComponent("SaveBackups", isDirectory: true) }
    /// Patches Mikage added, one folder per record id.
    public var patchesRoot: URL { metadataRoot.appendingPathComponent("Patches", isDirectory: true) }

    public func saveBackups(for id: UUID) -> SaveBackupStore {
        SaveBackupStore(root: saveBackupsRoot.appendingPathComponent(id.uuidString, isDirectory: true))
    }

    public func patches(for id: UUID) -> PatchStore {
        PatchStore(root: patchesRoot.appendingPathComponent(id.uuidString, isDirectory: true))
    }

    /// Forgets a game's backups and patch records, once its folder is gone.
    func removeSavesAndPatchesRecords(for id: UUID) {
        let fm = FileManager.default
        try? fm.removeItem(at: saveBackupsRoot.appendingPathComponent(id.uuidString, isDirectory: true))
        try? fm.removeItem(at: patchesRoot.appendingPathComponent(id.uuidString, isDirectory: true))
    }
}
