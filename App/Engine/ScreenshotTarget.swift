// SPDX-License-Identifier: GPL-3.0-or-later
import UIKit
import VNCore

/// Where a game's screenshots go: the screenshot library, under the game.
struct ScreenshotTarget {
    let store: ScreenshotStore
    let gameID: UUID
    let title: String
    /// Draw the stats HUD, when shown, over the game.
    var includesHUD = false

    /// A new file for the engine to write itself.
    func newFileURL() throws -> URL {
        try store.newFileURL(gameID: gameID, title: title)
    }

    /// Encodes the image as PNG off the main thread and saves it.
    func save(_ image: UIImage, completion: @escaping @MainActor (Bool) -> Void) {
        let store = store
        let gameID = gameID
        let title = title
        let date = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            let saved = image.pngData().map { data in
                (try? store.save(data, gameID: gameID, title: title, date: date)) != nil
            } ?? false
            Task { @MainActor in completion(saved) }
        }
    }
}
