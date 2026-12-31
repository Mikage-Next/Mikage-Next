import Foundation

/// How revealing or violent one image is, as VNDB and NextMoe rate each of
/// theirs. It describes the image, not the game: most R18 games have a cover
/// that is safe.
public enum ImageRating: Int, Codable, Comparable, Sendable {
    case safe
    case suggestive
    case explicit

    public static func < (lhs: ImageRating, rhs: ImageRating) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// VNDB's flags are averages of its users' votes, each from 0 to 2, one
    /// for sexual content and one for violence; the higher one counts. Nil
    /// when nobody voted.
    public init?(sexual: Double?, violence: Double?) {
        guard let value = [sexual, violence].compactMap({ $0 }).max() else { return nil }
        self = value >= 1.5 ? .explicit : value >= 0.5 ? .suggestive : .safe
    }

    /// NextMoe's words for the same two flags.
    public init?(sexual: String?, violence: String?) {
        guard let rating = [sexual, violence].compactMap({ $0.flatMap(Self.init(word:)) }).max() else { return nil }
        self = rating
    }

    private init?(word: String) {
        switch word.lowercased() {
        case "safe", "tame": self = .safe
        case "suggestive", "violent": self = .suggestive
        case "explicit", "brutal": self = .explicit
        default: return nil
        }
    }
}

/// Which images are blurred until the player taps them. An image nobody
/// rated is never blurred by itself.
public enum ImageBlur: String, Codable, CaseIterable, Hashable, Sendable {
    case off
    case explicit
    case suggestive

    public func blurs(_ rating: ImageRating?) -> Bool {
        guard let rating else { return false }
        switch self {
        case .off: return false
        case .explicit: return rating >= .explicit
        case .suggestive: return rating >= .suggestive
        }
    }
}
