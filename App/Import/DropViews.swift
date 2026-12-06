import SwiftUI
import VNCore

/// "Add N Games": what a drop holds, sorted into folders, archives, archives
/// missing a part, and files that can't be added.
struct DropReviewView: View {
    @EnvironmentObject private var model: AppModel
    @State private var pickingPart = false
    @State private var expanded: Set<String> = []

    var body: some View {
        NavigationStack {
            Group {
                if let review = model.dropReview {
                    list(review)
                } else {
                    Color.clear
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { title }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.cancelDrop() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        model.confirmDrop()
                    } label: {
                        Text("Add").bold()
                    }
                    .disabled(!canAdd)
                }
            }
        }
        .acceptsGameDrops()
        .fileImporter(
            isPresented: $pickingPart,
            allowedContentTypes: LibraryView.archiveTypes + [.data],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                model.addDroppedFiles(urls)
            }
        }
    }

    private var canAdd: Bool {
        guard let review = model.dropReview else { return false }
        return !review.sorting && review.addCount > 0 && review.undecided.isEmpty
    }

    private var title: some View {
        VStack(spacing: 0) {
            if let review = model.dropReview {
                Text("Add \(review.addCount) Games").font(.headline)
                Text("from \(review.urls.count) dropped items")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func list(_ review: DropReview) -> some View {
        let names = model.dropFolderNames(review)
        return List {
            if review.sorting {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Looking for games…").foregroundStyle(.secondary)
                }
            }
            if !review.contents.folders.isEmpty {
                Section {
                    ForEach(review.contents.folders) { folder in
                        if folder.isCollection {
                            collectionRow(folder, review: review, names: names)
                        } else if let game = folder.games.first {
                            gameRow(game, review: review, names: names, indented: false)
                        }
                    }
                } header: {
                    Text("Folders · \(review.contents.folders.count)")
                } footer: {
                    if !review.undecided.isEmpty {
                        Text("Choose the engine for folders Mikage didn’t recognize, or leave them out.")
                    }
                }
            }
            if !review.contents.complete.isEmpty {
                Section {
                    ForEach(review.contents.complete) { archiveRow($0) }
                } header: {
                    Text("Archives · \(review.contents.complete.count)")
                } footer: {
                    Text("Archives whose game folder, engine and names are clear are imported straight away. Any that need a choice open the Import Archive sheet, one at a time.")
                }
            }
            if !review.contents.incomplete.isEmpty {
                Section {
                    ForEach(review.contents.incomplete) { missingRow($0) }
                } header: {
                    Text("Needs Attention · \(review.contents.incomplete.count)")
                } footer: {
                    Text("Drop the missing part on this sheet, or pick it. Without it the other parts are skipped.")
                }
            }
            if !review.contents.others.isEmpty {
                Section {
                    ForEach(review.contents.others, id: \.self) { url in
                        row(icon: "doc", tint: .secondary, name: url.lastPathComponent, mono: true,
                            detail: Text("Not a folder or an archive"))
                    }
                } header: {
                    Text("Not Added · \(review.contents.others.count)")
                }
            }
        }
    }

    // MARK: Rows

    private func gameRow(_ game: DroppedGame, review: DropReview, names: [String: String], indented: Bool) -> some View {
        let included = !review.excluded.contains(game.id)
        let name = names[game.id] ?? game.name
        let renamed = included && name != game.name
        return HStack(spacing: 12) {
            Button {
                model.setDropGame(game, included: !included)
            } label: {
                Image(systemName: included ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(included ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(included ? Text("Included") : Text("Left out"))
            Image(systemName: "folder").foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: game.name).lineLimit(1).truncationMode(.middle)
                if renamed {
                    Text("Already in your library · added as “\(name)”")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    Text("Copy · \(AppModel.size(game.byteCount))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            engineMenu(game, review: review)
        }
        .padding(.leading, indented ? 28 : 0)
        .opacity(included ? 1 : 0.5)
    }

    private func engineMenu(_ game: DroppedGame, review: DropReview) -> some View {
        Menu {
            ForEach(game.engines + EngineID.allCases.filter { !game.engines.contains($0) }) { engine in
                Button(engine.displayName) { model.setDropEngine(engine, for: game) }
            }
        } label: {
            if let engine = review.engine(of: game) {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark").foregroundStyle(Color.archiveGreen)
                    Text(verbatim: engine.displayName)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            } else {
                Text("Choose Engine")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder
    private func collectionRow(_ folder: DroppedFolder, review: DropReview, names: [String: String]) -> some View {
        let open = expanded.contains(folder.id)
        let chosen = folder.games.filter { !review.excluded.contains($0.id) }.count
        Button {
            if open { expanded.remove(folder.id) } else { expanded.insert(folder.id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "folder.fill").foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: folder.name).foregroundStyle(.primary)
                    Text("\(folder.games.count) games inside · \(AppModel.size(folder.byteCount))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(chosen == folder.games.count ? String(localized: "Add All \(chosen)") : String(localized: "Add \(chosen) of \(folder.games.count)"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Image(systemName: open ? "chevron.up" : "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if open {
            ForEach(folder.games) { game in
                gameRow(game, review: review, names: names, indented: true)
            }
        }
    }

    private func archiveRow(_ archive: DroppedArchive) -> some View {
        let format = ArchiveFormat(fileName: archive.first.lastPathComponent)?.displayName ?? ""
        let detail: Text = archive.parts.count > 1
            ? Text("\(format) in \(archive.parts.count) parts · \(AppModel.size(archive.byteCount)) · all parts here")
            : Text(verbatim: "\(format) · \(AppModel.size(archive.byteCount))")
        let name = archive.parts.count > 1
            ? "\(archive.first.lastPathComponent) … \(archive.parts[archive.parts.count - 1].lastPathComponent)"
            : archive.first.lastPathComponent
        return row(icon: archive.parts.count > 1 ? "doc.on.doc" : "doc.zipper", tint: .accentColor, name: name, mono: true, detail: detail)
    }

    private func missingRow(_ archive: DroppedArchive) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.on.doc").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: archive.parts.map(\.lastPathComponent).joined(separator: ", "))
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("“\(archive.missingPart ?? "")” is missing.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Spacer(minLength: 8)
            Button("Add Missing Part…") { pickingPart = true }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    private func row(icon: String, tint: Color, name: String, mono: Bool, detail: Text) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                    .font(mono ? .callout.monospaced() : .body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                detail.font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Library cards

/// The cards under Recently Added while games are added: the archive being
/// extracted, folders being copied, and what waits.
struct ImportCardGrid: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var columns: [GridItem] {
        if model.settings.listLayout { return [GridItem(.flexible())] }
        return [GridItem(.adaptive(minimum: sizeClass == .regular ? 180 : 150), spacing: 12)]
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: 12) {
            if let extraction = model.extraction {
                Button {
                    model.showExtractionSheet = true
                } label: {
                    ExtractionCard(extraction: extraction)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Extracting \(extraction.archiveName), \(Int(extraction.fraction * 100))%"))
            }
            ForEach(model.folderCopies) { copy in
                FolderCopyCard(copy: copy)
                    .contextMenu {
                        if !copy.started {
                            Button("Don’t Add", role: .destructive) {
                                model.folderCopies.removeAll { $0.id == copy.id }
                            }
                        }
                    }
            }
            ForEach(Array(model.queuedArchiveNames.enumerated()), id: \.offset) { _, name in
                WaitingArchiveCard(name: name)
            }
        }
    }
}

/// A folder from a drop being copied, or waiting its turn.
struct FolderCopyCard: View {
    let copy: FolderCopy

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { tile }
                .clipped()
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: copy.folderName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(copy.started ? String(localized: "Copying · \(copy.engine.displayName)") : String(localized: "Waiting"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .opacity(copy.started ? 1 : 0.6)
        .accessibilityElement(children: .combine)
    }

    private var tile: some View {
        GeometryReader { proxy in
            ZStack {
                Rectangle()
                    .fill(Color.accentColor.opacity(0.18))
                    .frame(width: proxy.size.width * copy.fraction)
                    .frame(maxWidth: .infinity, alignment: .leading)
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .padding(8)
                VStack(spacing: 4) {
                    Image(systemName: "folder").font(.title2).foregroundStyle(.tint)
                    if copy.started {
                        Text(verbatim: "\(Int(copy.fraction * 100))%")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                    }
                }
            }
        }
    }
}

/// An archive waiting for the one being extracted.
struct WaitingArchiveCard: View {
    let name: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                            .padding(8)
                        Image(systemName: "doc.zipper").font(.title2).foregroundStyle(.secondary)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                    .font(.subheadline.weight(.semibold).monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("Waiting").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .opacity(0.6)
        .accessibilityElement(children: .combine)
    }
}
