import SwiftUI
import VNCore

/// The Activity tab: how long was played and what, by week, month or year, or
/// over all time. The cover on top is the game played longest in what shows
/// below it.
///
/// Weeks, months and years come from the play log, which began with the version
/// that added this tab. All Time reads the totals kept with each game, which
/// are as old as the library.
struct ActivityView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var revealed = RevealedImages.library
    @State private var activity = PlayActivity()
    @State private var loaded = false
    /// Nil until one is picked: a log with nothing in it opens on All Time.
    @State private var pickedScale: ActivityScale?
    /// The week, month or year on screen; nil for the current one.
    @State private var shownPeriod: ActivityPeriod?
    /// A day tapped in the week's chart or the month's calendar.
    @State private var pickedDay: PlayDay?
    @State private var detailGame: GameRecord?
    @State private var headerHeight: CGFloat = 0
    /// Read again when Mikage comes back, which may be on another day.
    @State private var now = Date()

    init(scale: ActivityScale? = nil, day: PlayDay? = nil) {
        _pickedScale = State(initialValue: scale)
        _pickedDay = State(initialValue: day)
    }

    private var regular: Bool { sizeClass == .regular }
    private var calendar: Calendar { PlayActivity.calendar() }
    private var today: PlayDay { PlayDay(now, calendar: calendar) }
    private var scale: ActivityScale { pickedScale ?? (activity.isEmpty ? .all : .week) }
    private var period: ActivityPeriod {
        shownPeriod ?? ActivityPeriod(scale, containing: today, calendar: calendar)
    }

    var body: some View {
        let content = ActivityContent(
            model: model, activity: activity, scale: scale, period: period, day: pickedDay
        )
        NavigationStack {
            GeometryReader { proxy in
                let topInset = proxy.safeAreaInsets.top
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        hero(content, topInset: topInset)
                        sections(content, width: proxy.size.width)
                            .padding(.horizontal, 16)
                            .padding(.top, 18)
                            .padding(.bottom, 24)
                    }
                }
                .ignoresSafeArea(edges: .top)
                .overlay(alignment: .top) {
                    header(content, topInset: topInset)
                        .background(
                            GeometryReader { header in
                                Color.clear.preference(key: HeaderHeightKey.self, value: header.size.height)
                            }
                        )
                        .ignoresSafeArea(edges: .top)
                }
                .onPreferenceChange(HeaderHeightKey.self) { headerHeight = $0 }
            }
            .background(AppBackground())
            .toolbar(.hidden, for: .navigationBar)
        }
        .task(id: model.playLogRevision) {
            let read = await model.loadPlayActivity()
            guard !Task.isCancelled else { return }
            activity = read
            loaded = true
            now = Date()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { now = Date() }
        }
        .sheet(item: $detailGame) {
            GameDetailView(game: $0).environmentObject(model)
        }
    }

    // MARK: Header

    private func header(_ content: ActivityContent, topInset: CGFloat) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Activity")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                // Kept when there is none, so the title stays where it is.
                Text("\(content.games.count) games")
                    .font(.subheadline.weight(.semibold))
                    .opacity(content.games.isEmpty ? 0 : 1)
                    .accessibilityHidden(content.games.isEmpty)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            Spacer(minLength: 0)
            if content.hasPlayed { scalePicker }
        }
        .foregroundStyle(.white)
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .padding(.top, topInset + 6)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity)
        .background(alignment: .top) {
            ProgressiveHeaderBlur()
        }
        .environment(\.colorScheme, .dark)
    }

    /// Whole words on iPad. An iPhone has no room for four of them next to
    /// the title, so they are cut to a letter or two.
    private var scalePicker: some View {
        HStack(spacing: 0) {
            ForEach(ActivityScale.allCases) { choice in
                let selected = choice == scale
                Button { show(choice) } label: {
                    Text(regular ? choice.title : choice.shortTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, regular ? 12 : 6)
                        .frame(minWidth: 34, minHeight: 34)
                        .background(selected ? Color.indigo : Color.clear, in: Capsule())
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(choice.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("activity-scale-\(choice.rawValue)")
            }
        }
        .padding(.horizontal, 5)
        .nativeGlassCapsule()
    }

    private func show(_ choice: ActivityScale) {
        withAnimation(.easeOut(duration: 0.2)) {
            pickedScale = choice
            shownPeriod = nil
            pickedDay = nil
        }
    }

    // MARK: Hero

    private func hero(_ content: ActivityContent, topInset: CGFloat) -> some View {
        CoverHero(
            url: content.cover.flatMap { model.coverURL($0) },
            concealed: content.cover.map { isConcealed($0) } ?? false,
            topInset: topInset,
            headerHeight: headerHeight,
            height: coverHeroHeight(regular: regular, topInset: topInset)
        ) {
            HStack(alignment: .bottom, spacing: 12) {
                // Nothing is said until the log is read, rather than zeros.
                if content.hasPlayed && loaded {
                    totals(content)
                }
                Spacer(minLength: 0)
                if content.hasLog && scale != .all { arrows(content) }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, regular ? 28 : 20)
            .padding(.bottom, regular ? 26 : 22)
        }
    }

    private func isConcealed(_ game: GameRecord) -> Bool {
        guard let art = model.coverArt(game), model.blurs(art, of: game) else { return false }
        return !revealed.shows(RevealedImages.key(art, of: game))
    }

    private func totals(_ content: ActivityContent) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: content.label)
                .font(.caption.weight(.semibold))
                .tracking(2)
                .opacity(0.9)
            Text(verbatim: content.seconds == 0 ? String(localized: "\(0) min") : TimeInterval(content.seconds).playTimeSummary)
                .font(regular ? .largeTitle.bold() : .title.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            facts(content)
                .font(.subheadline.weight(.medium))
        }
        .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
        .accessibilityElement(children: .combine)
        // The cover says which game it was, but not to VoiceOver.
        .accessibilityValue(content.topTitle.map { Text("Most Played: \($0)") } ?? Text(verbatim: ""))
    }

    @ViewBuilder
    private func facts(_ content: ActivityContent) -> some View {
        let facts = content.facts
        if facts.isEmpty {
            // Only said of now: an earlier week just had nothing in it.
            if shownPeriod == nil, let last = content.lastPlayedTitle {
                Text("Last played: \(last)").lineLimit(1)
            }
        } else {
            ViewThatFits(in: .horizontal) {
                Text(verbatim: facts.joined(separator: " · ")).lineLimit(1)
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(facts, id: \.self) { Text(verbatim: $0).lineLimit(1).minimumScaleFactor(0.7) }
                }
            }
        }
    }

    private func arrows(_ content: ActivityContent) -> some View {
        HStack(spacing: 0) {
            arrow("chevron.left", label: scale.previousLabel, enabled: content.canGoBack, by: -1)
            arrow("chevron.right", label: scale.nextLabel, enabled: !period.contains(today), by: 1)
        }
        .nativeGlassCapsule()
    }

    private func arrow(_ symbol: String, label: String, enabled: Bool, by count: Int) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.2)) {
                let moved = period.moved(by: count, calendar: calendar)
                shownPeriod = moved.contains(today) ? nil : moved
                pickedDay = nil
            }
        } label: {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .opacity(enabled ? 1 : 0.35)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    // MARK: Sections

    @ViewBuilder
    private func sections(_ content: ActivityContent, width: CGFloat) -> some View {
        if !loaded {
            EmptyView()
        } else if !content.hasPlayed {
            ActivityMessage(
                title: "Nothing Played Yet",
                detail: "Play a game, and what you played and for how long is kept here."
            )
        } else if scale == .all {
            list(content, columns: regular ? 2 : 1)
        } else if !content.hasLog {
            ActivityMessage(
                title: "Starts With Your Next Game",
                detail: "Days show up here as you play. Time from before this update is under All."
            )
        } else if regular && width >= 700 {
            HStack(alignment: .top, spacing: 16) {
                chart(content)
                    .frame(width: min(470, (width - 48) * 0.53))
                list(content, columns: 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            VStack(alignment: .leading, spacing: 20) {
                chart(content)
                list(content, columns: 1)
            }
        }
    }

    private func chart(_ content: ActivityContent) -> some View {
        Group {
            switch scale {
            case .week:
                WeekChart(
                    activity: activity, days: period.days(calendar: calendar), today: today,
                    picked: pickedDay, height: regular ? 220 : 120, pick: pick
                )
            case .month:
                MonthCalendar(
                    content: content, period: period, calendar: calendar, today: today,
                    picked: pickedDay, pick: pick
                )
            case .year, .all:
                YearGrid(content: content, year: period.first.year, today: today) { month in
                    withAnimation(.easeOut(duration: 0.2)) {
                        pickedScale = .month
                        let opened = ActivityPeriod(.month, containing: month, calendar: calendar)
                        shownPeriod = opened.contains(today) ? nil : opened
                        pickedDay = nil
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
    }

    private func pick(_ day: PlayDay) {
        withAnimation(.easeOut(duration: 0.2)) { pickedDay = pickedDay == day ? nil : day }
    }

    @ViewBuilder
    private func list(_ content: ActivityContent, columns: Int) -> some View {
        if !content.rows.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(pickedDay == nil ? LocalizedStringKey("Games") : LocalizedStringKey("Sessions"))
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: columns), spacing: 12
                ) {
                    ForEach(content.rows) { row in
                        ActivityRow(row: row, barWidth: regular ? 165 : 120) {
                            detailGame = model.record(row.game.id)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Content

/// What the tab shows for one scale, period and day.
@MainActor
struct ActivityContent {
    struct Row: Identifiable {
        let id: UUID
        let game: GameRecord
        let title: String
        let detail: String
        /// The bar's length, 0 to 1; nil for a session, which has none.
        let fraction: Double?
        /// Its folder is there, so it has a page to open.
        let opens: Bool
    }

    let label: String
    let seconds: Int
    let games: [PlayActivity.GameTime]
    let facts: [String]
    let rows: [Row]
    /// The game on the cover.
    let cover: GameRecord?
    let topTitle: String?
    let lastPlayedTitle: String?
    /// Something was played, whether the log has it or not.
    let hasPlayed: Bool
    let hasLog: Bool
    let canGoBack: Bool
    let activity: PlayActivity
    private let model: AppModel

    init(model: AppModel, activity: PlayActivity, scale: ActivityScale, period: ActivityPeriod, day: PlayDay?) {
        self.model = model
        self.activity = activity
        hasLog = !activity.isEmpty
        let library = model.games + model.missingGames
        hasPlayed = hasLog || library.contains { $0.launchCount > 0 }
        canGoBack = activity.firstDay.map { $0 < period.first } ?? false
        let format = ActivityFormat()

        var facts: [String] = []
        if scale == .all {
            label = String(localized: "All Time")
            let played = library.filter { $0.playTime >= TimeInterval(PlayActivity.minimumSeconds) }
            // Two records never share an id, but a damaged library must not crash here.
            games = PlayActivity.ranked(
                Dictionary(played.map { ($0.id, Int($0.playTime)) }, uniquingKeysWith: max)
            )
            seconds = games.reduce(0) { $0 + $1.seconds }
            let activeDays = activity.activeDays
            if activeDays > 0, let first = activity.firstDay {
                let days = String(localized: "\(activeDays) active days")
                facts.append(String(localized: "\(days) since \(format.since(first))"))
            }
            let launches = library.reduce(0) { $0 + $1.launchCount }
            if launches > 0 { facts.append(String(localized: "\(launches) launches")) }
        } else {
            let summary = day.map { activity.summary(on: $0) } ?? activity.summary(of: period)
            label = day.map(format.day) ?? format.title(period)
            games = summary.games
            seconds = summary.seconds
            if day == nil, summary.activeDays > 0 {
                facts.append(String(localized: "\(summary.activeDays) active days"))
            }
            if summary.launches > 0 { facts.append(String(localized: "\(summary.launches) launches")) }
        }
        self.facts = facts

        func game(_ id: UUID) -> GameRecord { Self.game(id, model: model, activity: activity) }
        func title(_ id: UUID) -> String { model.displayTitle(game(id)) }

        let playable = Set(model.games.map(\.id))
        if let day {
            rows = activity.parts(on: day).map { part in
                Row(
                    id: part.sessionID, game: game(part.gameID), title: title(part.gameID),
                    detail: "\(format.hours(part)) · \(TimeInterval(part.seconds).playTimeSummary)",
                    fraction: nil, opens: playable.contains(part.gameID)
                )
            }
        } else {
            let longest = Double(max(games.first?.seconds ?? 1, 1))
            rows = games.map { time in
                Row(
                    id: time.gameID, game: game(time.gameID), title: title(time.gameID),
                    detail: TimeInterval(time.seconds).playTimeSummary,
                    fraction: Double(time.seconds) / longest, opens: playable.contains(time.gameID)
                )
            }
        }

        let latest = library.filter { $0.lastPlayedAt != nil }
            .max { ($0.lastPlayedAt ?? .distantPast) < ($1.lastPlayedAt ?? .distantPast) }
        topTitle = games.first.map { title($0.gameID) }
        lastPlayedTitle = latest.map { model.displayTitle($0) }
        cover = games.first.map { game($0.gameID) } ?? latest ?? library.max { $0.addedAt < $1.addedAt }
    }

    /// A game's record, or a stand-in with its title for one since deleted.
    func game(_ id: UUID) -> GameRecord { Self.game(id, model: model, activity: activity) }

    func title(_ id: UUID) -> String { model.displayTitle(game(id)) }

    private static func game(_ id: UUID, model: AppModel, activity: PlayActivity) -> GameRecord {
        if let record = model.record(id) { return record }
        let name = activity.name(of: id)
        let title = name?.title ?? ""
        return GameRecord(
            id: id, title: title, engine: name.flatMap { EngineID(rawValue: $0.engine) } ?? .kirikiri,
            folderName: title, availability: .missing
        )
    }
}

/// Dates and times as the tab writes them: in the language the app is shown
/// in, with the device's 12 or 24 hours.
struct ActivityFormat {
    private let locale: Locale
    private let calendar = PlayActivity.calendar()

    init() {
        var parts = Locale.Components(locale: .current)
        parts.languageComponents = Locale.Language.Components(
            identifier: Bundle.main.preferredLocalizations.first ?? "en"
        )
        parts.hourCycle = Locale.current.hourCycle
        locale = Locale(components: parts)
    }

    private func style() -> Date.FormatStyle { Date.FormatStyle(locale: locale, calendar: calendar) }

    func title(_ period: ActivityPeriod) -> String {
        let first = period.first.noon(in: calendar)
        switch period.scale {
        case .week:
            if period.contains(PlayDay(Date(), calendar: calendar)) { return String(localized: "This Week") }
            var style = Date.IntervalFormatStyle(locale: locale, calendar: calendar).month(.abbreviated).day()
            if period.last.year != PlayDay(Date(), calendar: calendar).year { style = style.year() }
            return style.format(first..<period.last.noon(in: calendar))
        case .month:
            return first.formatted(style().year().month(.wide))
        case .year, .all:
            return first.formatted(style().year())
        }
    }

    func day(_ day: PlayDay) -> String {
        day.noon(in: calendar).formatted(style().weekday(.wide).month(.abbreviated).day())
    }

    /// The day the log began: the month is enough once it is another year.
    func since(_ day: PlayDay) -> String {
        let date = day.noon(in: calendar)
        return day.year == PlayDay(Date(), calendar: calendar).year
            ? date.formatted(style().month(.abbreviated).day())
            : date.formatted(style().year().month(.abbreviated))
    }

    func month(_ day: PlayDay) -> String { day.noon(in: calendar).formatted(style().month(.abbreviated)) }

    func fullMonth(_ day: PlayDay) -> String { day.noon(in: calendar).formatted(style().year().month(.wide)) }

    /// From when to when, on the clock where it was played.
    func hours(_ part: PlayActivity.Part) -> String {
        Date.IntervalFormatStyle(
            locale: locale, calendar: PlayActivity.calendar(in: part.timeZone), timeZone: part.timeZone
        ).hour().minute().format(part.start..<max(part.start, part.end))
    }

    /// One letter a weekday, starting on the calendar's first.
    var weekdayLetters: [String] {
        var calendar = self.calendar
        calendar.locale = locale
        let letters = calendar.veryShortStandaloneWeekdaySymbols
        return (0..<7).map { letters[($0 + calendar.firstWeekday - 1) % 7] }
    }
}

extension ActivityScale {
    var title: String {
        switch self {
        case .week: return String(localized: "Week")
        case .month: return String(localized: "Month")
        case .year: return String(localized: "Year")
        case .all: return String(localized: "All Time")
        }
    }

    var shortTitle: String {
        switch self {
        case .week: return String(localized: "activity.week.short", defaultValue: "W")
        case .month: return String(localized: "activity.month.short", defaultValue: "M")
        case .year: return String(localized: "activity.year.short", defaultValue: "Y")
        case .all: return String(localized: "activity.all.short", defaultValue: "All")
        }
    }

    var previousLabel: String {
        switch self {
        case .week: return String(localized: "Previous Week")
        case .month: return String(localized: "Previous Month")
        case .year, .all: return String(localized: "Previous Year")
        }
    }

    var nextLabel: String {
        switch self {
        case .week: return String(localized: "Next Week")
        case .month: return String(localized: "Next Month")
        case .year, .all: return String(localized: "Next Year")
        }
    }
}

// MARK: - Parts

private struct ActivityMessage: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.bar")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.title3.bold())
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }
}

/// How long was played on each day of a week.
private struct WeekChart: View {
    let activity: PlayActivity
    let days: [PlayDay]
    let today: PlayDay
    let picked: PlayDay?
    let height: CGFloat
    let pick: (PlayDay) -> Void

    /// Room above the tallest bar.
    private let headroom: CGFloat = 8

    /// The top line, in hours, and how far apart the lines are.
    private var axis: (top: Int, step: Int) {
        let longest = days.map { activity.seconds(on: $0) }.max() ?? 0
        let hours = max(1, Int((Double(longest) / 3600).rounded(.up)))
        let step = max(1, Int((Double(hours) / 4).rounded(.up)))
        return (((hours + step - 1) / step) * step, step)
    }

    var body: some View {
        let axis = self.axis
        let format = ActivityFormat()
        let letters = format.weekdayLetters
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(Array(days.enumerated()), id: \.element) { index, day in
                bar(day, letter: letters[index], top: axis.top, format: format)
            }
            // The hours are written here, clear of the bars.
            Color.clear.frame(width: 38, height: 1)
        }
        .background(alignment: .top) { lines(axis) }
    }

    private func lines(_ axis: (top: Int, step: Int)) -> some View {
        ZStack(alignment: .topTrailing) {
            ForEach(Array(stride(from: 0, through: axis.top, by: axis.step)), id: \.self) { hour in
                VStack(alignment: .trailing, spacing: 2) {
                    Rectangle()
                        .fill(Color(uiColor: .separator))
                        .frame(height: 1)
                    if hour > 0 {
                        Text("\(hour) hr")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .offset(y: height - CGFloat(hour) / CGFloat(axis.top) * (height - headroom))
            }
        }
        .accessibilityHidden(true)
    }

    private func bar(_ day: PlayDay, letter: String, top: Int, format: ActivityFormat) -> some View {
        let seconds = activity.seconds(on: day)
        let marked = day == today || day == picked
        return Button { pick(day) } label: {
            VStack(spacing: 6) {
                UnevenTopBar()
                    .fill(Color.indigo.opacity(picked == nil || picked == day ? 1 : 0.35))
                    .frame(width: 22, height: CGFloat(seconds) / CGFloat(top * 3600) * (height - headroom))
                    .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .bottom)
                Text(verbatim: letter)
                    .font(.caption.weight(marked ? .bold : .regular))
                    .foregroundStyle(marked ? Color.primary : Color.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(seconds < PlayActivity.minimumSeconds)
        .accessibilityLabel(format.day(day))
        .accessibilityValue(
            seconds > 0 ? Text(verbatim: TimeInterval(seconds).playTimeSummary) : Text("Not played")
        )
        .accessibilityAddTraits(day == picked ? .isSelected : [])
    }
}

/// A bar rounded at its end and square at the axis.
private struct UnevenTopBar: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = min(4, rect.height, rect.width / 2)
        return Path(UIBezierPath(
            roundedRect: rect, byRoundingCorners: [.topLeft, .topRight],
            cornerRadii: CGSize(width: radius, height: radius)
        ).cgPath)
    }
}

/// A month with the cover of the game played longest on each day.
private struct MonthCalendar: View {
    let content: ActivityContent
    let period: ActivityPeriod
    let calendar: Calendar
    let today: PlayDay
    let picked: PlayDay?
    let pick: (PlayDay) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)

    var body: some View {
        let format = ActivityFormat()
        let letters = format.weekdayLetters
        let weekday = calendar.component(.weekday, from: period.first.noon(in: calendar))
        let blanks = (weekday - calendar.firstWeekday + 7) % 7
        LazyVGrid(columns: columns, spacing: 4) {
            ForEach(0..<7, id: \.self) { index in
                Text(verbatim: letters[index])
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 2)
                    .accessibilityHidden(true)
            }
            ForEach(0..<blanks, id: \.self) { _ in
                Color.clear.accessibilityHidden(true)
            }
            ForEach(period.days(calendar: calendar), id: \.self) { day in
                cell(day, format: format)
            }
        }
    }

    @ViewBuilder
    private func cell(_ day: PlayDay, format: ActivityFormat) -> some View {
        let games = content.activity.summary(on: day).games
        if let top = games.first {
            Button { pick(day) } label: {
                ActivityTile(game: content.game(top.gameID), radius: 10) {
                    Text(verbatim: "\(day.day)")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, day == today ? 6 : 0)
                        .frame(minHeight: 17)
                        .background(day == today ? Color.indigo : Color.clear, in: Capsule())
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 4)
                }
                .overlay {
                    if day == picked {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.indigo, lineWidth: 3)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(format.day(day))
            .accessibilityValue(Text(verbatim: ([
                TimeInterval(content.activity.seconds(on: day)).playTimeSummary
            ] + games.map { content.title($0.gameID) }).joined(separator: ", ")))
            .accessibilityAddTraits(day == picked ? .isSelected : [])
        } else {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    Text(verbatim: "\(day.day)")
                        .font(.subheadline.weight(day == today ? .bold : .regular))
                        .foregroundStyle(day == today ? Color.indigo : Color.secondary)
                }
                .accessibilityHidden(true)
        }
    }
}

/// Twelve months, each with the cover of the game played longest in it.
private struct YearGrid: View {
    let content: ActivityContent
    let year: Int
    let today: PlayDay
    let open: (PlayDay) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)

    var body: some View {
        let format = ActivityFormat()
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(1...12, id: \.self) { month in
                cell(PlayDay(year: year, month: month, day: 1), format: format)
            }
        }
    }

    @ViewBuilder
    private func cell(_ month: PlayDay, format: ActivityFormat) -> some View {
        let summary = content.activity.summary(
            from: month, through: PlayDay(year: month.year, month: month.month, day: 31)
        )
        let current = month.year == today.year && month.month == today.month
        if let top = summary.games.first {
            Button { open(month) } label: {
                ActivityTile(game: content.game(top.gameID), radius: 14) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: format.month(month))
                            .font(.footnote.weight(.bold))
                            .padding(.horizontal, current ? 6 : 0)
                            .background(current ? Color.indigo : Color.clear, in: Capsule())
                            .padding(.leading, current ? -6 : 0)
                        Text(verbatim: Self.short(summary.seconds))
                            .font(.caption.weight(.medium))
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 8)
                    .padding(.trailing, 4)
                    .padding(.bottom, 6)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(format.fullMonth(month))
            .accessibilityValue(Text(verbatim: [
                TimeInterval(summary.seconds).playTimeSummary,
                String(localized: "Most Played: \(content.title(top.gameID))")
            ].joined(separator: ", ")))
        } else {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    Text(verbatim: format.month(month))
                        .font(.subheadline.weight(current ? .bold : .regular))
                        .foregroundStyle(current ? Color.indigo : Color.secondary)
                }
                .accessibilityHidden(true)
        }
    }

    /// Whole hours: a tile has no room for the minutes.
    private static func short(_ seconds: Int) -> String {
        seconds >= 3600 ? String(localized: "\(seconds / 3600) hr") : String(localized: "\(seconds / 60) min")
    }
}

/// A square of a game's cover, darkened at the bottom for white text.
private struct ActivityTile<Label: View>: View {
    let game: GameRecord
    let radius: CGFloat
    @ViewBuilder let label: () -> Label

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { GameCover(game: game) }
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.06), location: 0.2),
                        .init(color: .black.opacity(0.78), location: 0.92)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .overlay(alignment: .bottom) {
                label()
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.55), radius: 3)
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/// A game with its time as a bar, or one session with its hours, on the card
/// of the library's list layout.
private struct ActivityRow: View {
    let row: ActivityContent.Row
    let barWidth: CGFloat
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                GameCover(game: row.game)
                    .frame(width: 96, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: row.title)
                        .font(.headline)
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        if let fraction = row.fraction {
                            Capsule()
                                .fill(Color.indigo)
                                .frame(width: max(6, barWidth * fraction), height: 6)
                        }
                        Text(verbatim: row.detail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!row.opens)
        .accessibilityLabel(row.title)
        .accessibilityValue(row.detail)
    }
}
