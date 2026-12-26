import SwiftUI
import VNCore

extension LibraryFilter.Status {
    var displayName: String {
        playStatus?.displayName ?? String(localized: "No Status")
    }

    var symbol: String { playStatus?.symbol ?? "circle.dashed" }
    var color: Color { playStatus?.color ?? .secondary }
}

extension LibraryFilter.Played {
    var displayName: String {
        switch self {
        case .notPlayed: return String(localized: "Not Played")
        case .played: return String(localized: "Played")
        }
    }
}

extension LibraryFilter.Length {
    var displayName: String {
        switch self {
        case .under10Hours: return String(localized: "Under 10 hr")
        case .from10To30Hours: return String(localized: "10–30 hr")
        case .over30Hours: return String(localized: "Over 30 hr")
        }
    }
}

extension LibraryFilterOptions {
    var sortedStatuses: [LibraryFilter.Status] {
        LibraryFilter.Status.allCases.filter { statuses[$0] != nil }
    }

    var sortedDevelopers: [String] {
        developers.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

extension Set {
    fileprivate mutating func toggle(_ member: Element) {
        if remove(member) == nil { insert(member) }
    }
}

/// One choice of a filter. A choice that would show no game is dimmed.
struct FilterChip: View {
    let title: String
    var symbol: String?
    var symbolColor: Color = .secondary
    var count: Int?
    let isOn: Bool
    let action: () -> Void

    private var empty: Bool { count == 0 && !isOn }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol {
                    Image(systemName: symbol)
                        .imageScale(.medium)
                        .foregroundStyle(isOn ? Color.white : symbolColor)
                }
                Text(verbatim: title)
                    .fontWeight(.medium)
                    .foregroundStyle(isOn ? Color.white : Color.primary)
                if let count {
                    Text(verbatim: "\(count)")
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(isOn ? Color.white.opacity(0.85) : Color.secondary)
                }
            }
            .font(.subheadline)
            .lineLimit(1)
            .padding(.horizontal, 13)
            .frame(minHeight: 36)
            .background(
                isOn ? Color.indigo : Color(uiColor: .secondarySystemGroupedBackground),
                in: Capsule()
            )
            // 36 pt to look at, 44 pt to tap.
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(empty ? 0.4 : 1)
        .disabled(empty)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The row under the hero: every status, one tap away, and what the filter
/// sheet turned on, each with an x to take it off.
struct LibraryFilterBar: View {
    @EnvironmentObject private var model: AppModel
    let options: LibraryFilterOptions

    private var filter: LibraryFilter { model.libraryFilter }

    /// A library where no game has a status has nothing to pick here.
    static func isShown(_ options: LibraryFilterOptions, filter: LibraryFilter) -> Bool {
        filter.isActive || options.statuses.keys.contains { $0 != .noStatus }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(title: String(localized: "All"), isOn: !filter.isActive) {
                    change { $0 = LibraryFilter() }
                }
                if let played = filter.played {
                    removable(played.displayName) { $0.played = nil }
                }
                ForEach(filter.engines.sorted { $0.displayName < $1.displayName }) { engine in
                    removable(engine.displayName) { $0.engines.remove(engine) }
                }
                ForEach(LibraryFilter.Length.allCases.filter(filter.lengths.contains), id: \.self) { length in
                    removable(length.displayName) { $0.lengths.remove(length) }
                }
                ForEach(filter.developers.sorted(), id: \.self) { developer in
                    removable(developer) { $0.developers.remove(developer) }
                }
                ForEach(options.sortedStatuses, id: \.self) { status in
                    FilterChip(
                        title: status.displayName,
                        symbol: status.symbol,
                        symbolColor: status.color,
                        count: options.statuses[status],
                        isOn: filter.statuses.contains(status)
                    ) {
                        change { $0.statuses.toggle(status) }
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        .accessibilityIdentifier("library-filter-bar")
    }

    private func removable(_ title: String, _ remove: @escaping (inout LibraryFilter) -> Void) -> some View {
        Button {
            change(remove)
        } label: {
            HStack(spacing: 7) {
                Text(verbatim: title)
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.indigo)
            .lineLimit(1)
            .padding(.horizontal, 13)
            .frame(minHeight: 36)
            .background(Color.indigo.opacity(0.18), in: Capsule())
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove Filter: \(title)")
    }

    private func change(_ edit: (inout LibraryFilter) -> Void) {
        withAnimation(.easeOut(duration: 0.2)) { edit(&model.libraryFilter) }
    }
}

/// Every filter, opened from the library's header. Choices apply at once; the
/// button at the bottom says how many games they leave.
struct LibraryFilterSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    private var options: LibraryFilterOptions { model.libraryFilterOptions }

    var body: some View {
        let options = self.options
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    group("Status") {
                        ForEach(options.sortedStatuses, id: \.self) { status in
                            FilterChip(
                                title: status.displayName,
                                symbol: status.symbol,
                                symbolColor: status.color,
                                count: options.statuses[status],
                                isOn: model.libraryFilter.statuses.contains(status)
                            ) {
                                model.libraryFilter.statuses.toggle(status)
                            }
                        }
                    }
                    group("Played") {
                        ForEach(LibraryFilter.Played.allCases, id: \.self) { played in
                            let isOn = model.libraryFilter.played == played
                            FilterChip(title: played.displayName, count: options.played[played] ?? 0, isOn: isOn) {
                                model.libraryFilter.played = isOn ? nil : played
                            }
                        }
                    }
                    group("Engine") {
                        ForEach(EngineID.allCases.filter { options.engines[$0] != nil }) { engine in
                            FilterChip(
                                title: engine.displayName,
                                count: options.engines[engine],
                                isOn: model.libraryFilter.engines.contains(engine)
                            ) {
                                model.libraryFilter.engines.toggle(engine)
                            }
                        }
                    }
                    if !options.lengths.isEmpty, model.settings.useNextMoe || !model.libraryFilter.lengths.isEmpty {
                        group("Length") {
                            ForEach(LibraryFilter.Length.allCases, id: \.self) { length in
                                FilterChip(
                                    title: length.displayName,
                                    count: options.lengths[length] ?? 0,
                                    isOn: model.libraryFilter.lengths.contains(length)
                                ) {
                                    model.libraryFilter.lengths.toggle(length)
                                }
                            }
                        }
                    }
                    if !options.developers.isEmpty {
                        developerRow
                    }
                    let unmatched = model.displayedGames.filter { $0.link == nil }.count
                    if unmatched > 0 {
                        Text("\(unmatched) games aren’t matched to Bangumi or VNDB, so they have no length or developer.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .safeAreaInset(edge: .bottom) { showButton }
            .navigationTitle("Filter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Reset") { model.libraryFilter = LibraryFilter() }
                        .disabled(!model.libraryFilter.isActive)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func group<Chips: View>(
        _ title: LocalizedStringKey,
        @ViewBuilder chips: () -> Chips
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)
            // The chips bring their own 4 pt above and below.
            FlowLayout(spacing: 8, lineSpacing: 0) { chips() }
        }
    }

    private var developerRow: some View {
        NavigationLink {
            developerList
        } label: {
            HStack(spacing: 8) {
                Text("Developer")
                    .foregroundStyle(.primary)
                Spacer(minLength: 12)
                Group {
                    if model.libraryFilter.developers.isEmpty {
                        Text("Any").foregroundStyle(.secondary)
                    } else {
                        Text(verbatim: model.libraryFilter.developers.sorted().joined(separator: ", "))
                            .foregroundStyle(.tint)
                    }
                }
                .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var developerList: some View {
        let options = self.options
        return List(options.sortedDevelopers, id: \.self) { developer in
            let isOn = model.libraryFilter.developers.contains(developer)
            let count = options.developers[developer] ?? 0
            Button {
                model.libraryFilter.developers.toggle(developer)
            } label: {
                HStack {
                    Text(verbatim: developer)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 12)
                    Text(verbatim: "\(count)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(.tint)
                        .opacity(isOn ? 1 : 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(count == 0 && !isOn)
            .opacity(count == 0 && !isOn ? 0.4 : 1)
            .accessibilityAddTraits(isOn ? .isSelected : [])
        }
        .safeAreaInset(edge: .bottom) { showButton }
        .navigationTitle("Developer")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var showButton: some View {
        let count = model.libraryFilteredGames.count
        return Button {
            dismiss()
        } label: {
            Group {
                if model.libraryFilter.isActive {
                    Text("Show \(count) Games")
                } else {
                    Text("Show All \(count) Games")
                }
            }
            .font(.headline)
            .frame(maxWidth: .infinity)
        }
        .nativeGlassButtonStyle(prominent: true)
        .controlSize(.large)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
