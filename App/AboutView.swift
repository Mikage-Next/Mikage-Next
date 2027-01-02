import SwiftUI
import UIKit

/// Settings › About Mikage: the app, its version, whether there is a newer
/// one, where its source lives, and the engine runtimes and libraries it is built from.
struct AboutView: View {
    @ObservedObject private var updates = UpdateChecker.shared
    @State private var copied = false

    private let buildInfo = AppBuildInfo()
    private let catalog = LicenseCatalog.shared

    var body: some View {
        Form {
            Section {
                header
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }

            Section {
                UpdateCheckRow(updates: updates)
                Link(destination: AboutCredits.sourceURL) {
                    HStack {
                        SettingLabel("Source Code", systemImage: "chevron.left.forwardslash.chevron.right")
                        Spacer()
                        Text(verbatim: "GitHub")
                            .foregroundStyle(.secondary)
                    }
                    .foregroundStyle(Color.primary)
                }
            } footer: {
                UpdateCheckFooter(updates: updates)
            }

            Section {
                ForEach(engines) { engine in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: engine.engine ?? engine.name)
                            Text(verbatim: engine.runtime ?? engine.name)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        LicenseBadge(license: engine.spdx)
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
                }
            } header: {
                Text("Engines")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Each engine is a separate open-source runtime built into the app.")
                    Text("TyranoScript games run with the game’s own engine in WebKit; no TyranoScript code ships with Mikage.")
                }
            }

            Section {
                NavigationLink {
                    LicensesView()
                } label: {
                    HStack {
                        Text("Open-Source Licenses")
                        Spacer()
                        Text(verbatim: "\(catalog?.itemCount ?? 0)")
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                VStack(spacing: 4) {
                    Text("Mikage is free software under GPL-3.0-or-later.")
                    Text("The app includes no game content.")
                }
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .padding(.top, 14)
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("About Mikage")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var header: some View {
        VStack(spacing: 0) {
            AppMark()
                .frame(width: 92, height: 92)
            Text(verbatim: "Mikage")
                .font(.title.weight(.heavy))
                .padding(.top, 16)
            Text("A visual novel player for many engines")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            Button {
                UIPasteboard.general.string = "\(buildInfo.versionLine)\n\(buildInfo.headLine)"
                withAnimation { copied = true }
                Task {
                    try? await Task.sleep(nanoseconds: 1_600_000_000)
                    withAnimation { copied = false }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(verbatim: versionText)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(.primary)
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tint)
                }
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 14)
            .accessibilityLabel(Text("Copy Version"))
            .accessibilityValue(Text(verbatim: versionText))
            Text("Copied version and HEAD")
                .font(.caption)
                .foregroundStyle(.green)
                .opacity(copied ? 1 : 0)
                .padding(.top, 6)
                .accessibilityHidden(!copied)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }

    private var engines: [LicenseCatalog.Item] {
        catalog?.section("engines")?.items ?? []
    }

    private var versionText: String {
        let revision = buildInfo.sourceRevision == "unknown" ? "" : " · \(buildInfo.sourceRevision)"
        return "\(buildInfo.version) (\(buildInfo.build))\(revision)"
    }
}

/// The app's mark: a white tile with the accent moon.
struct AppMark: View {
    var body: some View {
        GeometryReader { proxy in
            let side = proxy.size.width
            RoundedRectangle(cornerRadius: side * 0.24, style: .continuous)
                .fill(Color.white)
                .overlay(
                    RoundedRectangle(cornerRadius: side * 0.24, style: .continuous)
                        .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5)
                )
                .overlay(
                    Image(systemName: "moon.stars.fill")
                        .font(.system(size: side * 0.5, weight: .semibold))
                        .foregroundStyle(Color(FloatingButtonStyle.accent))
                )
                .shadow(color: .black.opacity(0.12), radius: side * 0.11, y: side * 0.045)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

enum AboutCredits {
    static let sourceURL = URL(string: "https://github.com/Mikage-Next/Mikage-Next")!
}
