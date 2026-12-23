import Foundation

/// How the picture of a low-resolution game is enlarged to the screen.
enum SuperResolutionMethod: String, StoredSetting {
    /// The engine's own plain scaling.
    case off
    case lanczos
    case anime4K = "anime4k"
    case metalFX = "metalfx"

    static let legacyValues: [String: Self] = [:]
    static let storageDefault: Self = .off

    init(from decoder: Decoder) throws { self = try Self.decodeLenient(from: decoder) }

    var isSupported: Bool { self != .metalFX || SuperResolutionScaler.supportsMetalFX }

    var displayName: String {
        switch self {
        case .off: return String(localized: "Off")
        case .lanczos: return "Lanczos"
        case .anime4K: return "Anime4K"
        case .metalFX: return "MetalFX"
        }
    }

    /// Under the name in Settings.
    var summary: String {
        switch self {
        case .off: return String(localized: "The picture is only stretched to fit")
        case .lanczos: return String(localized: "Crisper edges for little extra work")
        case .anime4K: return String(localized: "Cleanest lines and text, made for drawn art")
        case .metalFX:
            return isSupported
                ? String(localized: "Apple’s upscaler, built into iOS")
                : String(localized: "Not supported by this device")
        }
    }

    /// Under the name in the game menu, where there is less room.
    var shortSummary: String {
        switch self {
        case .off: return String(localized: "Only stretched to fit")
        case .lanczos: return String(localized: "Crisper edges")
        case .anime4K: return String(localized: "Cleanest lines and text")
        case .metalFX: return String(localized: "Apple’s upscaler")
        }
    }
}
