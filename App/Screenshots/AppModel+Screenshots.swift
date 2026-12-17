// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import VNCore

/// The screenshots of one game in the screenshot library.
struct ScreenshotGroup: Identifiable {
    /// The record id's string, or "" for files of no game.
    var id: String
    var gameID: UUID?
    var title: String
    var screenshots: [Screenshot]
}

extension AppModel {
    /// Newest first, read off the main thread.
    func screenshots(for gameID: UUID?) async -> [Screenshot] {
        let store = repository.screenshots
        return await Task.detached(priority: .userInitiated) {
            store.list(gameID: gameID)
        }.value
    }

    /// How many screenshots the game has, for the library's menu.
    func screenshotCount(_ game: GameRecord) -> Int {
        repository.screenshots.count(gameID: game.id)
    }

    /// The screenshots by game, the game with the newest first.
    func screenshotGroups(_ screenshots: [Screenshot]) -> [ScreenshotGroup] {
        var groups: [ScreenshotGroup] = []
        var index: [String: Int] = [:]
        for screenshot in screenshots {
            let key = screenshot.gameID?.uuidString ?? ""
            if let at = index[key] {
                groups[at].screenshots.append(screenshot)
            } else {
                index[key] = groups.count
                groups.append(ScreenshotGroup(
                    id: key,
                    gameID: screenshot.gameID,
                    title: screenshotTitle(screenshot.gameID),
                    screenshots: [screenshot]
                ))
            }
        }
        return groups
    }

    /// The game's name as the library shows it; the name noted with its
    /// screenshots once the game has left the library.
    func screenshotTitle(_ gameID: UUID?) -> String {
        guard let gameID else { return String(localized: "Other Screenshots") }
        if let game = record(gameID) {
            return displayTitle(game)
        }
        return repository.screenshots.title(for: gameID) ?? String(localized: "Removed Game")
    }

    func deleteScreenshots(_ screenshots: [Screenshot]) {
        do {
            try repository.screenshots.delete(screenshots)
            AppDiagnostics.shared.event("screenshots", "deleted", ["count": String(screenshots.count)])
        } catch {
            alert = String(localized: "Couldn’t delete the screenshots: \(error.localizedDescription)")
        }
    }
}
