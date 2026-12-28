// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import VNCore

/// A game's saves at a glance, for its page and the library menu.
struct SavesSummary: Equatable, Sendable {
    var count = 0
    var byteCount: Int64 = 0
    /// "Quick Save" or "No.12" for ONScripter, the file name otherwise.
    var latestName: String?
    var latestDate: Date?
}

/// A patch the game can be played with: a startup file the engine sees, a
/// patch Mikage added, or both.
struct PatchChoice: Identifiable, Equatable {
    /// The startup file's path; nil for a patch the runtime finds itself.
    var startup: String?
    var installed: InstalledPatch?

    var id: String { startup ?? installed?.id.uuidString ?? "" }
}

enum SavesError: LocalizedError {
    case nothingToImport

    var errorDescription: String? {
        String(localized: "There are no save files in what you picked.")
    }
}

extension AppModel {
    // MARK: Saves

    /// "Quick Save" or "No.12".
    nonisolated static func slotName(_ save: ONSSave) -> String {
        save.isQuickSave ? String(localized: "Quick Save") : "No.\(save.slot)"
    }

    /// Counts the saves off the main thread: ONScripter slots for
    /// ONScripter, files in savedata otherwise.
    func savesSummary(_ game: GameRecord) async -> SavesSummary {
        guard let directory = try? repository.savesURL(for: game) else { return SavesSummary() }
        let ons = game.engine == .onscripter
        return await Task.detached(priority: .utility) {
            if ons {
                let saves = ONSSaveFiles.saves(in: directory).values.sorted { $0.date > $1.date }
                return SavesSummary(
                    count: saves.count,
                    byteCount: saves.reduce(0) { $0 + $1.byteCount },
                    latestName: saves.first.map(Self.slotName),
                    latestDate: saves.first?.date
                )
            }
            let files = SaveFiles.list(in: directory)
            return SavesSummary(
                count: files.count,
                byteCount: files.reduce(0) { $0 + $1.byteCount },
                latestName: files.first.map { ($0.relativePath as NSString).lastPathComponent },
                latestDate: files.first?.date
            )
        }.value
    }

    /// What a card's long-press menu says about a game's files. Read off the
    /// main actor: a library has one menu per card.
    func menuFacts(_ game: GameRecord) async -> GameMenuFacts {
        let repository = self.repository
        return await Task.detached(priority: .utility) {
            GameMenuFacts(game, in: repository)
        }.value
    }

    func saveBackups(_ game: GameRecord) async -> [SaveBackup] {
        let store = repository.saveBackups(for: game.id)
        return await Task.detached(priority: .utility) { store.list() }.value
    }

    /// Copies savedata into a new backup. Returns false when there was
    /// nothing to back up.
    @discardableResult
    func backUpSaves(_ game: GameRecord, reason: SaveBackup.Reason = .manual, patchName: String? = nil) async throws -> Bool {
        let saves = try repository.savesURL(for: game)
        let store = repository.saveBackups(for: game.id)
        AppDiagnostics.shared.event("saves", "backup", ["folder": game.folderName, "reason": reason.rawValue])
        return try await Task.detached(priority: .userInitiated) {
            try store.backUp(saves, reason: reason, patchName: patchName) != nil
        }.value
    }

    /// Puts a backup's saves back, after backing up the current ones.
    func restoreSaves(_ backup: SaveBackup, for game: GameRecord) async throws {
        let saves = try repository.savesURL(for: game)
        let store = repository.saveBackups(for: game.id)
        AppDiagnostics.shared.event("saves", "restore", ["folder": game.folderName, "backup": backup.id])
        try await Task.detached(priority: .userInitiated) {
            try store.restore(backup, into: saves)
        }.value
    }

    /// Deletes one save file (or an ONScripter slot) after a backup, so it
    /// can be brought back.
    func deleteSave(_ game: GameRecord, onsSlot: Int? = nil, file: String? = nil) async throws {
        let saves = try repository.savesURL(for: game)
        let store = repository.saveBackups(for: game.id)
        AppDiagnostics.shared.event("saves", "delete", ["folder": game.folderName, "slot": onsSlot.map(String.init) ?? file ?? ""])
        try await Task.detached(priority: .userInitiated) {
            try store.backUp(saves, reason: .beforeDelete)
            if let onsSlot {
                try ONSSaveFiles.delete(slot: onsSlot, in: saves)
            } else if let file {
                try SaveFiles.delete(file, in: saves)
            }
        }.value
    }

    /// Copies saves from a zip Export made, another archive, or a folder
    /// into savedata, after a backup. Files with the same name are replaced.
    /// Returns the number of files copied.
    func importSaves(from url: URL, for game: GameRecord) async throws -> Int {
        let saves = try repository.savesURL(for: game)
        let store = repository.saveBackups(for: game.id)
        AppDiagnostics.shared.event("saves", "import", ["folder": game.folderName])
        return try await Task.detached(priority: .userInitiated) {
            let staging = try Self.stage(url, purpose: "SaveImports")
            defer { try? FileManager.default.removeItem(at: staging) }
            let root = SaveFiles.importRoot(in: staging)
            guard SaveFiles.hasFiles(in: root) else { throw SavesError.nothingToImport }
            try store.backUp(saves, reason: .beforeImport)
            return try SaveFiles.merge(from: root, into: saves)
        }.value
    }

    // MARK: Patches

    func installedPatches(_ game: GameRecord) -> [InstalledPatch] {
        repository.patches(for: game.id).list()
    }

    /// The Play With list: the folder's startup files (the original first),
    /// each with the patch Mikage added for it, then added patches that
    /// add no startup file of their own.
    func patchChoices(_ game: GameRecord) -> [PatchChoice] {
        let installed = installedPatches(game)
        var choices = startupChoices(game).map { file in
            PatchChoice(startup: file.relativePath, installed: installed.first {
                $0.startup.map(GameScanner.normalized) == GameScanner.normalized(file.relativePath)
            })
        }
        let used = Set(choices.compactMap { $0.installed?.id })
        choices += installed.filter { !used.contains($0.id) }.map { PatchChoice(startup: nil, installed: $0) }
        return choices
    }

    /// Reads a picked folder, ZIP, RAR or 7z, or a single file into a
    /// staging folder and lists what adding it would do.
    func preparePatch(from url: URL, for game: GameRecord) async throws -> PatchPlan {
        let gameDirectory = try repository.directory(for: game)
        let savesFolder = try repository.savesURL(for: game).lastPathComponent
        let name = url.lastPathComponent
        return try await Task.detached(priority: .userInitiated) {
            let staging = try Self.stage(url, purpose: "PatchStaging")
            do {
                let root = Patches.contentRoot(of: staging, gameDirectory: gameDirectory)
                return try Patches.plan(name: name, source: root, gameDirectory: gameDirectory, savesFolder: savesFolder)
            } catch {
                try? FileManager.default.removeItem(at: staging)
                throw error
            }
        }.value
    }

    /// Copies a prepared patch into the game folder, backing up the saves
    /// first when asked, and plays with it when asked and it adds a
    /// startup file.
    func addPatch(_ plan: PatchPlan, to game: GameRecord, backUp: Bool, playWith: Bool) async throws {
        let gameDirectory = try repository.directory(for: game)
        let saves = try repository.savesURL(for: game)
        let backups = repository.saveBackups(for: game.id)
        let store = repository.patches(for: game.id)
        let engine = game.engine
        AppDiagnostics.shared.event("patches", "add", ["folder": game.folderName, "patch": plan.name, "files": String(plan.files.count)])
        let patch = try await Task.detached(priority: .userInitiated) {
            if backUp {
                try backups.backUp(saves, reason: .beforeAddingPatch, patchName: plan.name)
            }
            return try store.install(plan, into: gameDirectory, engine: engine)
        }.value
        discardPatchStaging()
        if playWith, let startup = patch.startup {
            chooseStartup(startup, for: game)
        }
        await refreshLibrary(showErrors: false, offerNewGames: false)
    }

    /// Takes a patch Mikage added out again and puts back what it replaced,
    /// after backing up the saves. Plays with Automatic again if the game
    /// was set to it.
    func removePatch(_ patch: InstalledPatch, from game: GameRecord) async throws {
        let gameDirectory = try repository.directory(for: game)
        let saves = try repository.savesURL(for: game)
        let backups = repository.saveBackups(for: game.id)
        let store = repository.patches(for: game.id)
        AppDiagnostics.shared.event("patches", "remove", ["folder": game.folderName, "patch": patch.name])
        try await Task.detached(priority: .userInitiated) {
            try backups.backUp(saves, reason: .beforeRemovingPatch, patchName: patch.name)
            try store.remove(patch, from: gameDirectory)
        }.value
        let current = record(game.id) ?? game
        if let chosen = current.chosenStartup,
           patch.files.contains(where: { GameScanner.normalized($0) == GameScanner.normalized(chosen) }) {
            chooseStartup(nil, for: current)
        }
        await refreshLibrary(showErrors: false, offerNewGames: false)
    }

    /// Drops staged patches that were not added.
    func discardPatchStaging() {
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: Self.stagingRoot(purpose: "PatchStaging"))
        }
    }

    /// Files' own path for a file or folder inside the game folder.
    func filesAppURL(for game: GameRecord, relativePath: String) -> URL? {
        guard let directory = try? repository.directory(for: game),
              let url = try? GameScanner.containedURL(relativePath, in: directory) else { return nil }
        var isDirectory = ObjCBool(false)
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        let folder = exists && isDirectory.boolValue ? url : url.deletingLastPathComponent()
        guard let path = folder.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: "shareddocuments://\(path)")
    }

    // MARK: Staging

    private nonisolated static func stagingRoot(purpose: String) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mikage/\(purpose)", isDirectory: true)
    }

    /// Copies a picked folder or file, or extracts a ZIP, RAR or 7z, into a
    /// new folder in Caches.
    private nonisolated static func stage(_ url: URL, purpose: String) throws -> URL {
        let fm = FileManager.default
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let staging = stagingRoot(purpose: purpose).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            if isDirectory {
                try fm.copyItem(at: url, to: staging.appendingPathComponent(url.lastPathComponent, isDirectory: true))
            } else if ArchiveFormat(fileName: url.lastPathComponent) != nil {
                let reader = ArchiveReader(parts: [url])
                let listing = try reader.list()
                if let free = ArchiveReader.freeSpace(at: staging) {
                    let needed = listing.entries.reduce(Int64(0)) { $0 + $1.size }
                    if needed > free { throw ArchiveReaderError.notEnoughSpace(needed: needed, free: free) }
                }
                try reader.extract(root: [], encoding: ArchiveNames.detect(listing.entries), into: staging) { _, _ in true }
            } else {
                try fm.copyItem(at: url, to: staging.appendingPathComponent(url.lastPathComponent))
            }
            return staging
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }
}

struct GameMenuFacts {
    /// "3 saves", with the patch in use.
    let savesSubtitle: String
    let screenshotCount: Int

    init(_ game: GameRecord, in repository: LibraryRepository) {
        var count = 0
        if let directory = try? repository.savesURL(for: game) {
            count = game.engine == .onscripter
                ? ONSSaveFiles.saves(in: directory).count
                : SaveFiles.list(in: directory).count
        }
        var parts = [String(localized: "\(count) saves")]
        // Only a file that is a patch: one Mikage added, or one named for a
        // language; not the game's own data.xp3 or disc image.
        let added = repository.patches(for: game.id).list()
        if let target = game.launchTarget, target != ".",
           added.contains(where: { $0.startup == target }) || Patches.language(of: target) != nil {
            parts.append(target)
        } else if let last = added.last {
            parts.append(last.name)
        }
        savesSubtitle = parts.joined(separator: " · ")
        screenshotCount = repository.screenshots.count(gameID: game.id)
    }
}
