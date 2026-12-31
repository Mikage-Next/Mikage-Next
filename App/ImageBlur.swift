import SwiftUI
import VNCore

/// The blurred images the player tapped to see. Nothing here is saved, and
/// none of it is on `AppModel`: showing one cover must not draw the whole
/// library again.
final class RevealedImages: ObservableObject {
    /// For the covers of games in the library, by `key(_:of:)`. Sheets that
    /// show images from the web keep one of their own, by address.
    static let library = RevealedImages()

    @Published private var shown: Set<String> = []
    /// Mikage isn't in front, so the app switcher gets the blurred images.
    @Published private var covered = false

    static func key(_ art: ArtworkFile, of game: GameRecord) -> String {
        "\(game.id.uuidString)|\(art.imageID)"
    }

    func shows(_ id: String) -> Bool { !covered && shown.contains(id) }

    func toggle(_ id: String) {
        withAnimation(.easeInOut(duration: 0.25)) {
            if shown.remove(id) == nil { shown.insert(id) }
        }
    }

    func show(_ ids: [String]) {
        withAnimation(.easeInOut(duration: 0.25)) { shown.formUnion(ids) }
    }

    func hide(_ ids: [String]) {
        withAnimation(.easeInOut(duration: 0.25)) { shown.subtract(ids) }
    }

    func sceneChanged(to phase: ScenePhase) {
        if covered != (phase != .active) { covered = phase != .active }
        if phase == .background, !shown.isEmpty { shown = [] }
    }
}

private struct SceneBlur: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    let revealed: RevealedImages

    func body(content: Content) -> some View {
        content.onChange(of: scenePhase) { revealed.sceneChanged(to: $0) }
    }
}

extension View {
    /// Blurs what `revealed` shows again while Mikage isn't in front.
    func blursInBackground(_ revealed: RevealedImages) -> some View {
        modifier(SceneBlur(revealed: revealed))
    }

    /// What VoiceOver says and offers for a picture that may be blurred, on
    /// the button it is part of.
    func blurAccessibility(blurs: Bool, concealed: Bool, toggle: @escaping () -> Void) -> some View {
        accessibilityValue(concealed ? Text("Cover blurred") : Text(verbatim: ""))
            .accessibilityActions {
                if blurs {
                    Button(action: toggle) {
                        Text(concealed ? LocalizedStringKey("Show Cover") : LocalizedStringKey("Hide Cover"))
                    }
                }
            }
    }
}

// MARK: - Controls

/// Laid over a picture that is blurred by default. While it is blurred, a tap
/// anywhere on it shows it; after that only the eye in the corner blurs it
/// again, and other taps reach what is below.
struct BlurToggle: View {
    let concealed: Bool
    /// The eye's diameter.
    var eye: CGFloat = 30
    /// For thumbnails too small to aim at the eye: the whole picture blurs it
    /// again too.
    var usesWholeImage = false
    /// False where the button below already offers this to VoiceOver.
    var spoken = true
    let action: () -> Void

    private var inset: CGFloat { eye >= 28 ? 8 : 4 }

    var body: some View {
        Group {
            if concealed || usesWholeImage {
                Button(action: action) {
                    symbol
                        .padding(inset)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .contentShape(Rectangle())
                }
            } else {
                Button(action: action) {
                    symbol
                        .padding(inset)
                        .frame(minWidth: 44, minHeight: 44, alignment: .bottomTrailing)
                        .contentShape(Rectangle())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(concealed ? LocalizedStringKey("Show Cover") : LocalizedStringKey("Hide Cover"))
        .accessibilityHidden(!spoken)
    }

    private var symbol: some View {
        Image(systemName: concealed ? "eye" : "eye.slash")
            .font(.system(size: eye * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: eye, height: eye)
            // Keeps the white eye readable over a pale cover.
            .background(.black.opacity(0.25), in: Circle())
            .nativeGlassCapsule()
            .environment(\.colorScheme, .dark)
    }
}

/// `BlurToggle` for one of a game's covers; nothing when it isn't blurred.
struct GameBlurToggle: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var revealed = RevealedImages.library
    let game: GameRecord
    let art: ArtworkFile?
    var eye: CGFloat = 30
    var usesWholeImage = false
    var spoken = true

    var body: some View {
        if let art, model.blurs(art, of: game) {
            let key = RevealedImages.key(art, of: game)
            BlurToggle(
                concealed: !revealed.shows(key),
                eye: eye,
                usesWholeImage: usesWholeImage,
                spoken: spoken
            ) {
                revealed.toggle(key)
            }
        }
    }
}

/// Puts the blur control on a library card's cover. The card stays a button
/// that launches the game; only its blurred cover takes taps for itself.
struct CardBlurControls: ViewModifier {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var revealed = RevealedImages.library
    let game: GameRecord
    let list: Bool
    /// The cover's width over its height on a grid card.
    let coverAspect: CGFloat

    func body(content: Content) -> some View {
        let art = model.coverArt(game)
        let blurs = art.map { model.blurs($0, of: game) } ?? false
        let key = art.map { RevealedImages.key($0, of: game) } ?? ""
        // The cover is on the launch stage.
        let lifted = model.launchTransition?.liftedKey == LaunchSourceFrames.cardKey(game.id)
        content
            .blurAccessibility(blurs: blurs, concealed: blurs && !revealed.shows(key)) {
                revealed.toggle(key)
            }
            .overlay(alignment: list ? .leading : .top) {
                if blurs, !lifted {
                    if list {
                        GameBlurToggle(game: game, art: art, eye: 22, usesWholeImage: true, spoken: false)
                            .frame(width: 96, height: 54)
                            .padding(.leading, 10)
                    } else {
                        Color.clear
                            .aspectRatio(coverAspect, contentMode: .fit)
                            .overlay { GameBlurToggle(game: game, art: art, spoken: false) }
                    }
                }
            }
    }
}

/// "Always Show Cover" or "Blur Cover" in a game's menus: the player's word
/// on one image, over its rating and the setting.
struct BlurCoverMenuItem: View {
    let model: AppModel
    let game: GameRecord

    var body: some View {
        if let art = model.coverArt(game) {
            let blurs = model.blurs(art, of: game)
            Button { model.setBlurred(!blurs, art, of: game) } label: {
                Label {
                    Text(blurs ? LocalizedStringKey("Always Show Cover") : LocalizedStringKey("Blur Cover"))
                    Text(Self.rating(art.rating))
                } icon: {
                    Image(systemName: blurs ? "eye" : "eye.slash")
                }
            }
        }
    }

    private static func rating(_ rating: ImageRating?) -> LocalizedStringKey {
        switch rating {
        case .explicit: return "Rated Explicit"
        case .suggestive: return "Rated Suggestive"
        case .safe: return "Rated Safe"
        case nil: return "No Rating"
        }
    }
}

extension ImageRating {
    var displayName: String {
        switch self {
        case .safe: return String(localized: "Safe")
        case .suggestive: return String(localized: "Suggestive")
        case .explicit: return String(localized: "Explicit")
        }
    }
}

// MARK: - Blurred covers

/// The blurred stand-in for a cover file. It goes below the cover, which
/// fades in over it when shown and out from over it when blurred again.
struct BlurredCover: View {
    let url: URL?
    let blurred: Bool
    @ObservedObject private var covers = CoverCache.shared
    @State private var loaded: (url: URL, image: UIImage)?

    var body: some View {
        Color.clear
            .overlay {
                if let image = image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .task(id: "\(blurred)|\(url?.path ?? "none")|\(covers.generation)") {
                guard blurred, let url, let image = await CoverCache.shared.blurred(url),
                      !Task.isCancelled else { return }
                loaded = (url, image)
            }
    }

    private var image: UIImage? {
        guard let url else { return nil }
        if let loaded, loaded.url == url { return loaded.image }
        return blurred ? CoverCache.shared.cachedBlurred(url) : nil
    }
}

// MARK: - Model

extension AppModel {
    /// Whether an image of the game's is blurred until it is tapped: what the
    /// player chose for it, or else its rating and the setting.
    func blurs(_ art: ArtworkFile, of game: GameRecord) -> Bool {
        game.blurChoices[art.imageID] ?? settings.blurImages.blurs(art.rating)
    }

    /// The game's cover is blurred now: it blurs, and wasn't tapped.
    func isCoverConcealed(_ game: GameRecord) -> Bool {
        guard let art = coverArt(game), blurs(art, of: game) else { return false }
        return !RevealedImages.library.shows(RevealedImages.key(art, of: game))
    }

    func setBlurred(_ blurred: Bool, _ art: ArtworkFile, of game: GameRecord) {
        // Nothing to remember when it matches what the rating says.
        let byRating = settings.blurImages.blurs(art.rating)
        updateRecord(game.id) { $0.blurChoices[art.imageID] = blurred == byRating ? nil : blurred }
        // "Blur Cover" blurs it now, also when it was tapped before.
        if blurred { RevealedImages.library.hide([RevealedImages.key(art, of: game)]) }
    }
}
