import SwiftUI
import UIKit
import VNCore

/// Finds out whether GitHub has a newer Mikage. It asks at most once a day by
/// itself, never while a game is open, and keeps quiet when that fails.
///
/// An object of its own, because everything that observes the model draws
/// again when it publishes, the whole library included.
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    /// The newest release GitHub told about, newer than this copy or not.
    @Published private(set) var release: AppRelease?
    @Published private(set) var lastChecked: Date?
    @Published private(set) var checking = false
    /// The check someone asked for got no answer.
    @Published private(set) var failed = false
    /// The capsule over the library, shown once for each version.
    @Published private(set) var showsCapsule = false
    /// The Update page, opened from the capsule.
    @Published var showsPage = false
    /// The last versions the capsule told about and the page was opened for.
    @Published private var announced: String?
    @Published private var seen: String?

    let currentVersion: String
    private let defaults: UserDefaults
    private let fetch: () async throws -> AppRelease
    private var lastAttempt: Date?

    private enum Key {
        static let release = "updates.release"
        static let lastChecked = "updates.lastChecked"
        static let announced = "updates.announced"
        static let seen = "updates.seen"
    }

    init(
        currentVersion: String = AppBuildInfo().version,
        defaults: UserDefaults = .standard,
        fetch: @escaping () async throws -> AppRelease = { try await AppRelease.latest() }
    ) {
        self.currentVersion = currentVersion
        self.defaults = defaults
        self.fetch = fetch
        release = defaults.data(forKey: Key.release).flatMap { try? JSONDecoder().decode(AppRelease.self, from: $0) }
        lastChecked = defaults.object(forKey: Key.lastChecked) as? Date
        announced = defaults.string(forKey: Key.announced)
        seen = defaults.string(forKey: Key.seen)
    }

    /// The release to update to, if there is one.
    var available: AppRelease? {
        guard let release, release.isNewer(than: currentVersion) else { return nil }
        return release
    }

    /// The Settings badge: from when the capsule leaves until the page is opened.
    var badge: Int {
        guard let available, !showsCapsule else { return 0 }
        return available.version == seen ? 0 : 1
    }

    /// A version the capsule hasn't told about yet.
    var wantsCapsule: Bool {
        guard let available, !showsCapsule else { return false }
        return available.version != announced && available.version != seen
    }

    /// The check Mikage makes by itself when it opens or comes back.
    func checkIfDue(playing: Bool, now: Date = Date()) async {
        guard !playing, !checking else { return }
        // A clock set back must not stop the checks.
        if let lastChecked, (0..<86_400).contains(now.timeIntervalSince(lastChecked)) { return }
        if let lastAttempt, (0..<3_600).contains(now.timeIntervalSince(lastAttempt)) { return }
        await check(asked: false, now: now)
    }

    /// The check someone asked for in About.
    func checkNow() async {
        guard !checking else { return }
        await check(asked: true, now: Date())
    }

    private func check(asked: Bool, now: Date) async {
        checking = true
        failed = false
        lastAttempt = now
        defer { checking = false }
        do {
            let newest = try await fetch()
            release = newest
            lastChecked = now
            defaults.set(try? JSONEncoder().encode(newest), forKey: Key.release)
            defaults.set(now, forKey: Key.lastChecked)
            // About has just said so itself.
            if asked, available != nil { markAnnounced() }
            AppDiagnostics.shared.event("updates", "checked", ["newest": newest.version, "current": currentVersion])
        } catch {
            failed = asked
            AppDiagnostics.shared.event("updates", "check.failed", ["error": error.localizedDescription])
        }
    }

    func showCapsule() {
        guard wantsCapsule else { return }
        markAnnounced()
        showsCapsule = true
    }

    func hideCapsule() {
        showsCapsule = false
    }

    func markSeen() {
        guard let version = available?.version, seen != version else { return }
        seen = version
        defaults.set(version, forKey: Key.seen)
    }

    private func markAnnounced() {
        announced = available?.version
        defaults.set(announced, forKey: Key.announced)
    }
}

/// The capsule that appears over the library when a check found an update.
/// It starts as the app's mark, opens to one line, and drops toward the
/// Settings tab, where the badge takes over.
struct UpdateCapsule: View {
    let version: String
    let open: () -> Void
    let dismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                AppMark()
                    .frame(width: 28, height: 28)
                if expanded || reduceMotion {
                    HStack(spacing: 10) {
                        Text("Mikage \(version) Available")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.trailing, 8)
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 48)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .nativeGlassCapsule()
        .highPriorityGesture(
            DragGesture(minimumDistance: 10).onEnded { drag in
                if drag.translation.height > 10 { dismiss() }
            }
        )
        .accessibilityLabel(Text("Mikage \(version) Available"))
        .accessibilityHint(Text("Shows the update"))
        .accessibilityAction(.escape) { dismiss() }
        .task {
            UIAccessibility.post(notification: .announcement, argument: String(localized: "Mikage \(version) Available"))
            try? await Task.sleep(nanoseconds: 350_000_000)
            withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) { expanded = true }
            // VoiceOver takes longer to get here.
            let seconds: UInt64 = UIAccessibility.isVoiceOverRunning ? 20 : 6
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { expanded = false }
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            dismiss()
        }
    }

    /// Where it comes from and goes to. The Settings tab is a little right of
    /// the middle on iPhone; on iPad it is in the sidebar or at the top, so
    /// the capsule only drops away.
    static func transition(reduceMotion: Bool, towardSettings: Bool) -> AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .scale(scale: 0.3).combined(with: .offset(y: 40)).combined(with: .opacity),
            removal: .scale(scale: 0.3)
                .combined(with: .offset(x: towardSettings ? 50 : 0, y: 56))
                .combined(with: .opacity)
        )
    }
}

/// The row at the top of Settings while there is an update.
struct UpdateAvailableRow: View {
    let release: AppRelease
    let currentVersion: String

    var body: some View {
        HStack(spacing: 12) {
            AppMark()
                .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text("Update Available")
                    .font(.body.weight(.semibold))
                Text(verbatim: "Mikage \(release.version) · \(String(localized: "You have \(currentVersion)"))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// About's first row: checks when tapped and answers in its own line, or
/// leads to the Update page when there is an update.
struct UpdateCheckRow: View {
    @ObservedObject var updates: UpdateChecker

    var body: some View {
        if let release = updates.available {
            NavigationLink {
                UpdateView(updates: updates)
            } label: {
                HStack {
                    SettingLabel("Update Available", systemImage: "arrow.triangle.2.circlepath")
                    Spacer()
                    Text(verbatim: release.version)
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            Button {
                Task { await updates.checkNow() }
            } label: {
                HStack {
                    SettingLabel("Check for Updates", systemImage: "arrow.triangle.2.circlepath")
                    Spacer()
                    state
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                // Not the tint a button in a form gives its label.
                .foregroundStyle(Color.primary)
            }
            .accessibilityIdentifier("check-for-updates")
        }
    }

    @ViewBuilder
    private var state: some View {
        if updates.checking {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Checking…")
            }
        } else if updates.failed {
            Text("Couldn’t Check")
                .foregroundStyle(.orange)
        } else if updates.lastChecked != nil {
            HStack(spacing: 4) {
                Image(systemName: "checkmark.circle")
                    .foregroundStyle(.green)
                Text("Up to Date")
            }
        }
    }
}

/// The line under `UpdateCheckRow`.
struct UpdateCheckFooter: View {
    @ObservedObject var updates: UpdateChecker

    var body: some View {
        if updates.failed {
            Text("Couldn’t reach GitHub. Check your connection, then tap to try again.")
        } else if updates.available != nil {
            Text("You have \(updates.currentVersion)")
        } else if let date = updates.lastChecked {
            Text("Last checked: \(Self.format(date)). Checks GitHub once a day, never during a game.")
        } else {
            Text("Checks GitHub once a day, never during a game.")
        }
    }

    /// "Today at 2:20 PM".
    private static func format(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter.string(from: date)
    }
}

/// What is new in the release, and the way to it. Mikage can't install it
/// itself: the IPA is unsigned.
struct UpdateView: View {
    @ObservedObject var updates: UpdateChecker
    @Environment(\.openURL) private var openURL
    @State private var copied = false

    var body: some View {
        Form {
            if let release = updates.available {
                Section {
                    header(release)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                }
                if let notes = ReleaseNotes(release.body, chinese: Self.chineseUI) {
                    Section("What’s New") {
                        ReleaseNotesList(notes: notes)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Update")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { updates.markSeen() }
    }

    private func header(_ release: AppRelease) -> some View {
        VStack(spacing: 0) {
            AppMark()
                .frame(width: 92, height: 92)
            Text(verbatim: "Mikage \(release.version)")
                .font(.title.weight(.heavy))
                .padding(.top, 16)
            Text(verbatim: details(release))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 2)
            Button {
                openURL(release.pageURL)
            } label: {
                HStack(spacing: 8) {
                    Text("Go to Release Page")
                    Image(systemName: "arrow.up.right")
                        .font(.footnote.weight(.bold))
                }
                .font(.body.weight(.semibold))
                .frame(maxWidth: 420, minHeight: 32)
            }
            .nativeGlassButtonStyle(prominent: true)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .padding(.top, 20)
            if let ipa = release.ipaURL {
                Button {
                    UIPasteboard.general.string = ipa.absoluteString
                    withAnimation { copied = true }
                    Task {
                        try? await Task.sleep(nanoseconds: 1_600_000_000)
                        withAnimation { copied = false }
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .accessibilityHidden(true)
                        copied ? Text("Copied") : Text("Copy IPA URL")
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.tint)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }

    /// "Jan 10 · 109 MB · You have 0.2.0".
    private func details(_ release: AppRelease) -> String {
        var parts: [String] = []
        if let date = release.publishedAt {
            let thisYear = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
            var style = Date.FormatStyle(locale: Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en"))
                .month(.abbreviated).day()
            if !thisYear { style = style.year() }
            parts.append(date.formatted(style))
        }
        if let size = release.ipaSize { parts.append(AppModel.size(size)) }
        parts.append(String(localized: "You have \(updates.currentVersion)"))
        return parts.joined(separator: " · ")
    }

    /// Release notes are written in Chinese and English; Japanese reads the
    /// English ones.
    private static var chineseUI: Bool {
        Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true
    }
}

private struct ReleaseNotesList: View {
    let notes: ReleaseNotes

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(notes.lines.enumerated()), id: \.offset) { index, line in
                switch line {
                case .heading(let text):
                    Text(Self.inline(text))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, index == 0 ? 0 : 6)
                        .accessibilityAddTraits(.isHeader)
                case .item(let text):
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Circle()
                            .fill(.tint)
                            .frame(width: 5, height: 5)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 3 }
                            .accessibilityHidden(true)
                        Text(Self.inline(text))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.subheadline)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }

    private static func inline(_ markdown: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
    }
}
