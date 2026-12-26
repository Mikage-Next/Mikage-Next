import Foundation

/// Narrows the library to some of its games. Choices in one group widen the
/// result (Playing or Finished); different groups narrow it (and BGI).
public struct LibraryFilter: Equatable, Sendable {
    public enum Status: Hashable, CaseIterable, Sendable {
        case playing, finished, wish, onHold, dropped, noStatus

        public init(_ status: PlayStatus?) {
            switch status {
            case .playing: self = .playing
            case .finished: self = .finished
            case .wish: self = .wish
            case .onHold: self = .onHold
            case .dropped: self = .dropped
            case nil: self = .noStatus
            }
        }

        /// Nil for games without a status.
        public var playStatus: PlayStatus? {
            switch self {
            case .playing: return .playing
            case .finished: return .finished
            case .wish: return .wish
            case .onHold: return .onHold
            case .dropped: return .dropped
            case .noStatus: return nil
            }
        }
    }

    public enum Played: Hashable, CaseIterable, Sendable {
        case notPlayed, played
    }

    /// The typical length the linked sites report, not this device's playtime.
    public enum Length: Hashable, CaseIterable, Sendable {
        case under10Hours, from10To30Hours, over30Hours

        public init(minutes: Int) {
            if minutes < 10 * 60 {
                self = .under10Hours
            } else if minutes <= 30 * 60 {
                self = .from10To30Hours
            } else {
                self = .over30Hours
            }
        }
    }

    public enum Group: CaseIterable, Sendable {
        case status, played, engine, length, developer
    }

    public var statuses: Set<Status> = []
    /// One choice at most: both together would be every game.
    public var played: Played?
    public var engines: Set<EngineID> = []
    public var lengths: Set<Length> = []
    public var developers: Set<String> = []

    public init() {}

    public var isActive: Bool { self != LibraryFilter() }

    /// How many choices are on.
    public var count: Int {
        statuses.count + (played == nil ? 0 : 1) + engines.count + lengths.count + developers.count
    }

    public func matches(_ game: GameRecord) -> Bool {
        Group.allCases.allSatisfy { matches(game, in: $0) }
    }

    func matches(_ game: GameRecord, in group: Group) -> Bool {
        switch group {
        case .status:
            return statuses.isEmpty || statuses.contains(game.filterStatus)
        case .played:
            return played == nil || played == game.filterPlayed
        case .engine:
            return engines.isEmpty || engines.contains(game.engine)
        case .length:
            return lengths.isEmpty || game.filterLength.map(lengths.contains) == true
        case .developer:
            return developers.isEmpty || game.filterDeveloper.map(developers.contains) == true
        }
    }
}

/// The choices a library offers under a filter, each with the number of games
/// it would show. A choice's count follows the other groups but not its own,
/// so it says what picking it brings.
public struct LibraryFilterOptions: Equatable, Sendable {
    /// Only choices some game in the library has are listed, plus chosen
    /// ones; a count can still be 0 under the other groups' choices.
    public private(set) var statuses: [LibraryFilter.Status: Int] = [:]
    public private(set) var played: [LibraryFilter.Played: Int] = [:]
    public private(set) var engines: [EngineID: Int] = [:]
    public private(set) var lengths: [LibraryFilter.Length: Int] = [:]
    public private(set) var developers: [String: Int] = [:]

    public init(games: [GameRecord], filter: LibraryFilter) {
        for status in filter.statuses { statuses[status] = 0 }
        for engine in filter.engines { engines[engine] = 0 }
        for length in filter.lengths { lengths[length] = 0 }
        for developer in filter.developers { developers[developer] = 0 }
        if let choice = filter.played { played[choice] = 0 }

        for game in games {
            let failed = LibraryFilter.Group.allCases.filter { !filter.matches(game, in: $0) }
            func step(_ group: LibraryFilter.Group) -> Int {
                failed.allSatisfy { $0 == group } ? 1 : 0
            }
            statuses[game.filterStatus, default: 0] += step(.status)
            played[game.filterPlayed, default: 0] += step(.played)
            engines[game.engine, default: 0] += step(.engine)
            if let length = game.filterLength { lengths[length, default: 0] += step(.length) }
            if let developer = game.filterDeveloper { developers[developer, default: 0] += step(.developer) }
        }
    }
}

extension GameRecord {
    var filterStatus: LibraryFilter.Status { .init(listEntry.status) }

    var filterPlayed: LibraryFilter.Played {
        lastPlayedAt == nil && launchCount == 0 ? .notPlayed : .played
    }

    var filterLength: LibraryFilter.Length? {
        link?.metadata.typicalLength.map { .init(minutes: $0.minutes) }
    }

    var filterDeveloper: String? {
        guard let name = link?.metadata.developer?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        return name
    }
}
