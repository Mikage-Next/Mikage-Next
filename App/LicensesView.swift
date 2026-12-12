// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The bundled license inventory: `Mikage.app/Licenses/licenses.json` plus
/// one text file per license under `Licenses/texts/`. Generated at build time
/// so the About page can never drift from what ships.
struct LicenseCatalog: Decodable, Sendable {
    struct Section: Decodable, Identifiable, Sendable {
        let id: String
        let items: [Item]
    }

    struct Item: Decodable, Identifiable, Hashable, Sendable {
        let id: String
        let name: String
        let version: String
        let spdx: String
        let usedFor: String
        let engine: String?
        let runtime: String?
        let source: String
        let homepage: String?
        let texts: [String]
    }

    let generated: String
    let appCommit: String
    let sections: [Section]

    /// Decoded once; nil when the bundle has no usable `licenses.json`.
    nonisolated static let shared: LicenseCatalog? = load()

    nonisolated static func load() -> LicenseCatalog? {
        guard let url = Bundle.main.url(forResource: "licenses", withExtension: "json", subdirectory: "Licenses"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LicenseCatalog.self, from: data)
    }

    nonisolated func section(_ id: String) -> Section? {
        sections.first { $0.id == id }
    }

    nonisolated var itemCount: Int {
        sections.reduce(0) { $0 + $1.items.count }
    }

    /// Reads one bundled text file such as `texts/ab12.txt`. Does file IO:
    /// call it off the main thread.
    nonisolated static func text(at path: String) -> String? {
        let base = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        guard let url = Bundle.main.url(forResource: base, withExtension: "txt", subdirectory: "Licenses/texts") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// Shortens an SPDX expression for a badge: "MIT OR Apache-2.0" becomes
    /// "MIT / Apache-2.0", "A AND B" becomes "A & B", "GPL-3.0-or-later"
    /// becomes "GPL-3.0+" and custom LicenseRef- ids lose the prefix.
    nonisolated static func shortLicense(_ spdx: String) -> String {
        spdx
            .replacingOccurrences(of: "LicenseRef-", with: "")
            .replacingOccurrences(of: " AND ", with: " & ")
            .replacingOccurrences(of: " OR ", with: " / ")
            .replacingOccurrences(of: "-or-later", with: "+")
            .replacingOccurrences(of: "-only", with: "")
    }
}

struct LicenseBadge: View {
    let license: String

    var body: some View {
        Text(verbatim: LicenseCatalog.shortLicense(license))
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// About › Open-Source Licenses: every bundled component, grouped.
struct LicensesView: View {
    @State private var query = ""

    private let catalog = LicenseCatalog.shared

    private static let order: [(id: String, title: LocalizedStringKey)] = [
        ("app", "App"),
        ("engines", "Engine Runtimes"),
        ("libraries", "Libraries"),
        ("crates", "Rust Crates"),
        ("content", "Fonts & Content"),
    ]

    var body: some View {
        Group {
            if let catalog {
                list(catalog)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "doc.text")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("License list unavailable in this build.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(AppBackground())
        .navigationTitle("Licenses")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func list(_ catalog: LicenseCatalog) -> some View {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return List {
            ForEach(Self.order, id: \.id) { entry in
                let items = filtered(catalog.section(entry.id)?.items ?? [], needle)
                if !items.isEmpty {
                    Section {
                        ForEach(items) { item in
                            NavigationLink {
                                LicenseTextView(item: item)
                            } label: {
                                row(item)
                            }
                        }
                    } header: {
                        HStack(spacing: 0) {
                            Text(entry.title)
                            Text(verbatim: " · \(items.count)")
                        }
                    }
                }
            }
            Text("Every license text ships inside Mikage and opens without a connection.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        .scrollContentBackground(.hidden)
        .searchable(text: $query)
    }

    private func filtered(_ items: [LicenseCatalog.Item], _ needle: String) -> [LicenseCatalog.Item] {
        guard !needle.isEmpty else { return items }
        return items.filter {
            $0.name.localizedCaseInsensitiveContains(needle)
                || $0.spdx.localizedCaseInsensitiveContains(needle)
                || $0.usedFor.localizedCaseInsensitiveContains(needle)
        }
    }

    private func row(_ item: LicenseCatalog.Item) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(verbatim: item.name)
                    .foregroundStyle(.primary)
                if !item.version.isEmpty {
                    Text(verbatim: item.version)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                LicenseBadge(license: item.spdx)
            }
            if !item.usedFor.isEmpty {
                Text(verbatim: item.usedFor)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// One component's license: where it applies, where the text came from, and
/// the bundled text itself.
struct LicenseTextView: View {
    let item: LicenseCatalog.Item

    @State private var texts: [String]?

    private let buildInfo = AppBuildInfo()

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                card
                textCard
                Text("Bundled with build \(buildInfo.sourceRevision)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity)
            }
            .padding(16)
        }
        .background(AppBackground())
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let texts {
                ToolbarItem(placement: .navigationBarTrailing) {
                    ShareLink(item: texts.joined(separator: "\n\n"))
                }
            }
        }
        .task {
            let paths = item.texts
            texts = await Task.detached(priority: .userInitiated) {
                paths.compactMap { LicenseCatalog.text(at: $0) }
            }.value
        }
    }

    private var card: some View {
        VStack(spacing: 0) {
            infoRow("License") {
                Text(verbatim: item.spdx)
                    .fontWeight(.semibold)
                    .foregroundStyle(.tint)
            }
            infoRow("Used for") {
                Text(verbatim: item.usedFor)
                    .foregroundStyle(.secondary)
            }
            infoRow("Text from") {
                Text(verbatim: item.source)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            if !item.version.isEmpty {
                infoRow("Version") {
                    Text(verbatim: item.version)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func infoRow<Value: View>(_ title: LocalizedStringKey, @ViewBuilder value: () -> Value) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
            Spacer(minLength: 12)
            value()
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
        .frame(minHeight: 40)
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var textCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let texts {
                ForEach(Array(texts.enumerated()), id: \.offset) { index, text in
                    if index > 0 { Divider() }
                    Text(verbatim: text)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
