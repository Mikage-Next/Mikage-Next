// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import VNCore

/// The screenshot library: what the in-game Screenshot saves, one game's or
/// every game's by game. Tap one to view it; Select picks several to share
/// or delete.
struct ScreenshotLibraryView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    /// One game's screenshots; every game's when nil.
    let gameID: UUID?
    /// A Done button, for the library opened as a sheet of its own.
    var showsDone = false

    @State private var screenshots: [Screenshot] = []
    @State private var loaded = false
    @State private var selecting = false
    @State private var selection = Set<String>()
    @State private var viewing: ScreenshotViewerItem?
    @State private var sharing: ShareItems?
    @State private var confirmDelete = false

    private static let spacing: CGFloat = 4

    var body: some View {
        ScrollView {
            if loaded && screenshots.isEmpty {
                emptyState
            } else if gameID == nil {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(model.screenshotGroups(screenshots)) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(verbatim: group.title)
                                    .font(.headline)
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                Text(verbatim: "\(group.screenshots.count)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 16)
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isHeader)
                            grid(group.screenshots)
                        }
                    }
                }
                .padding(.vertical, 12)
            } else {
                grid(screenshots)
                    .padding(.vertical, 12)
            }
        }
        .background(AppBackground())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .task { await reload() }
        .fullScreenCover(item: $viewing) { item in
            ScreenshotViewer(screenshots: item.screenshots, start: item.start) { deleted in
                model.deleteScreenshots([deleted])
                Task { await reload() }
            }
        }
        .sheet(item: $sharing) { items in
            ActivitySheet(items: items.urls)
        }
        .confirmationDialog(
            Text("Delete \(selection.count) screenshots?"),
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                model.deleteScreenshots(selected)
                selection = []
                selecting = false
                Task { await reload() }
            }
        } message: {
            Text("They are removed from Mikage and can’t be brought back.")
        }
    }

    private var title: String {
        guard let gameID else { return String(localized: "Screenshots") }
        return model.screenshotTitle(gameID)
    }

    private var selected: [Screenshot] {
        screenshots.filter { selection.contains($0.id) }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if showsDone && !selecting {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { dismiss() }
            }
        }
        if !screenshots.isEmpty {
            ToolbarItem(placement: .primaryAction) {
                Button(selecting ? LocalizedStringKey("Done") : LocalizedStringKey("Select")) {
                    selecting.toggle()
                    selection = []
                }
                .accessibilityIdentifier("screenshots-select")
            }
        }
        if selecting {
            ToolbarItemGroup(placement: .bottomBar) {
                Button {
                    sharing = ShareItems(urls: selected.map(\.url))
                } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .disabled(selection.isEmpty)
                Spacer()
                Text(selection.isEmpty ? String(localized: "Select Screenshots") : String(localized: "\(selection.count) Selected"))
                    .font(.subheadline)
                Spacer()
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .disabled(selection.isEmpty)
            }
        }
    }

    private func grid(_ items: [Screenshot]) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 150), spacing: Self.spacing)],
            spacing: Self.spacing
        ) {
            ForEach(items) { screenshot in
                Button {
                    if selecting {
                        if selection.contains(screenshot.id) {
                            selection.remove(screenshot.id)
                        } else {
                            selection.insert(screenshot.id)
                        }
                    } else {
                        viewing = ScreenshotViewerItem(screenshots: items, start: screenshot.id)
                    }
                } label: {
                    ScreenshotThumbnail(url: screenshot.url)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .overlay(alignment: .bottomTrailing) {
                            if selecting {
                                Image(systemName: selection.contains(screenshot.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(Color.white, selection.contains(screenshot.id) ? Color.accentColor : Color.black.opacity(0.25))
                                    .padding(6)
                            }
                        }
                        .opacity(selecting && !selection.contains(screenshot.id) ? 0.8 : 1)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if !selecting {
                        Button {
                            sharing = ShareItems(urls: [screenshot.url])
                        } label: {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                        Button(role: .destructive) {
                            model.deleteScreenshots([screenshot])
                            Task { await reload() }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
                .accessibilityLabel(Text(screenshot.date.formatted(date: .abbreviated, time: .shortened)))
                .accessibilityAddTraits(selection.contains(screenshot.id) ? .isSelected : [])
            }
        }
        .padding(.horizontal, Self.spacing)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "camera")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("No Screenshots")
                .font(.title3.weight(.semibold))
            Text("Take one in a game with Screenshot in the game menu or the quick actions. They’re kept here.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }

    private func reload() async {
        screenshots = await model.screenshots(for: gameID)
        let ids = Set(screenshots.map(\.id))
        selection = selection.filter { ids.contains($0) }
        if screenshots.isEmpty { selecting = false }
        loaded = true
    }
}

/// Files to share, for `.sheet(item:)`.
struct ShareItems: Identifiable {
    let id = UUID()
    let urls: [URL]
}

struct ScreenshotViewerItem: Identifiable {
    let id = UUID()
    let screenshots: [Screenshot]
    let start: String
}

/// A screenshot decoded at the size it is shown, through the cover cache.
struct ScreenshotThumbnail: View {
    @Environment(\.displayScale) private var displayScale
    let url: URL
    var contentMode: ContentMode = .fill
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if contentMode == .fill {
                    Color(uiColor: .secondarySystemGroupedBackground)
                }
                if let image = image ?? CoverCache.shared.cached(url, size: proxy.size, scale: displayScale) {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                }
            }
            .task(id: "\(url.path)|\(Int(proxy.size.width))x\(Int(proxy.size.height))") {
                guard proxy.size.width > 0, proxy.size.height > 0 else { return }
                image = await CoverCache.shared.image(for: url, size: proxy.size, scale: displayScale)
            }
        }
    }
}

/// One screenshot at a time, full screen; swipe for the others.
struct ScreenshotViewer: View {
    @Environment(\.dismiss) private var dismiss
    @State private var screenshots: [Screenshot]
    @State private var current: String
    @State private var chromeHidden = false
    @State private var sharing: ShareItems?
    @State private var confirmDelete = false
    let onDelete: (Screenshot) -> Void

    init(screenshots: [Screenshot], start: String, onDelete: @escaping (Screenshot) -> Void) {
        _screenshots = State(initialValue: screenshots)
        _current = State(initialValue: start)
        self.onDelete = onDelete
    }

    private var shown: Screenshot? {
        screenshots.first { $0.id == current }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $current) {
                ForEach(screenshots) { screenshot in
                    ScreenshotThumbnail(url: screenshot.url, contentMode: .fit)
                        .ignoresSafeArea()
                        .tag(screenshot.id)
                        .accessibilityLabel(Text(screenshot.date.formatted(date: .abbreviated, time: .shortened)))
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) { chromeHidden.toggle() }
            }
            if !chromeHidden {
                chrome
                    .transition(.opacity)
            }
        }
        .statusBarHidden(chromeHidden)
        .sheet(item: $sharing) { items in
            ActivitySheet(items: items.urls)
        }
        .confirmationDialog("Delete this screenshot?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { deleteShown() }
        }
    }

    private var chrome: some View {
        VStack {
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Close")
                Spacer()
                if let shown {
                    VStack(spacing: 1) {
                        Text(shown.date.formatted(date: .abbreviated, time: .omitted))
                            .font(.subheadline.weight(.semibold))
                        Text(shown.date.formatted(date: .omitted, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }
            .padding(.horizontal, 8)
            .background(.black.opacity(0.35))
            Spacer()
            HStack {
                Button {
                    if let shown { sharing = ShareItems(urls: [shown.url]) }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.title3)
                        .frame(width: 52, height: 44)
                }
                .accessibilityLabel("Share")
                Spacer()
                Button {
                    confirmDelete = true
                } label: {
                    Image(systemName: "trash")
                        .font(.title3)
                        .frame(width: 52, height: 44)
                }
                .accessibilityLabel("Delete")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .background(.black.opacity(0.35))
        }
        .foregroundStyle(.white)
    }

    private func deleteShown() {
        guard let shown, let index = screenshots.firstIndex(of: shown) else { return }
        onDelete(shown)
        screenshots.remove(at: index)
        guard !screenshots.isEmpty else {
            dismiss()
            return
        }
        current = screenshots[min(index, screenshots.count - 1)].id
    }
}
