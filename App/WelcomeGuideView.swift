import SwiftUI
import VNCore

/// Shown once on first launch, and again from Settings: what Mikage does,
/// how to add a first game, drag and drop, signing in to Bangumi and VNDB,
/// and the floating game controls with a pick of the quick actions.
struct WelcomeGuideView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var page = Page.welcome
    @State private var choice: GameChoice?
    @State private var tokenService: MetadataService?
    @State private var showingBangumiSignIn = false

    /// Set once the guide has been seen, so it doesn't open again by itself.
    static let seenKey = "welcomeGuide.seen"

    enum Page: Int, CaseIterable {
        case welcome
        case addGame
        case how
        case dragDrop
        case accounts
        case controls
        case quickActions
    }

    /// What the first game looks like, which decides the "how" page.
    enum GameChoice {
        case folder
        case archive
        case noGame
    }

    private static let accent = Color(red: 94 / 255, green: 92 / 255, blue: 230 / 255)
    private static let capsuleFill = Color(red: 230 / 255, green: 230 / 255, blue: 251 / 255)
    private static let capsuleInk = Color(red: 70 / 255, green: 68 / 255, blue: 200 / 255)

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .frame(maxWidth: 520)
            ScrollView {
                Group {
                    switch page {
                    case .welcome: welcome
                    case .addGame: addGame
                    case .how: how
                    case .dragDrop: dragDrop
                    case .accounts: accounts
                    case .controls: controls
                    case .quickActions: quickActions
                    }
                }
                .id(page)
                .padding(.horizontal, 28)
                .padding(.top, 20)
                .padding(.bottom, 20)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
                .accessibilityValue(Text("Page \(page.rawValue + 1) of \(Page.allCases.count)"))
            }
            footer
                .padding(.horizontal, 28)
                .padding(.bottom, 20)
                .frame(maxWidth: 520)
        }
        .background(AppBackground())
        .animation(.easeInOut(duration: 0.25), value: page)
        .interactiveDismissDisabled(page != .quickActions)
        .sheet(item: $tokenService) { service in
            TokenEntryView(service: service).environmentObject(model)
        }
        .sheet(isPresented: $showingBangumiSignIn) {
            BangumiSignInView {
                try await model.connectBangumiWithWebSession()
            }
        }
    }

    // MARK: Chrome

    private var topBar: some View {
        HStack {
            Button {
                if let previous = Page(rawValue: page.rawValue - 1) { page = previous }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .background(.regularMaterial, in: Circle())
            }
            .buttonStyle(.plain)
            .opacity(page == .welcome ? 0 : 1)
            .disabled(page == .welcome)
            .accessibilityLabel(Text("Back"))
            Spacer()
            HStack(spacing: 7) {
                ForEach(Page.allCases, id: \.self) { item in
                    Circle()
                        .fill(item == page ? Self.accent : Color(red: 199 / 255, green: 199 / 255, blue: 204 / 255))
                        .frame(width: 7, height: 7)
                }
            }
            .accessibilityHidden(true)
            Spacer()
            Button {
                finish()
            } label: {
                Text("Skip Guide")
                    .font(.body)
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 18)
                    .frame(height: 44)
                    .background(.regularMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            .opacity(page == .quickActions ? 0 : 1)
            .disabled(page == .quickActions)
        }
    }

    // MARK: Pages

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 34) {
            (Text("Welcome to") + Text(verbatim: "\nMikage").foregroundColor(.accentColor))
                .font(.largeTitle.weight(.bold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 26) {
                feature("books.vertical.fill", .indigo,
                        Text("Thirteen Engines, One Library"),
                        Text("KiriKiri, ONScripter, Artemis, Ren’Py, Siglus, FVP, BGI, YU-RIS, CMVS, SoftPAL, Silky, TyranoScript and BSXX games run natively."))
                feature("folder.fill.badge.plus", .blue,
                        Text("Drop In Game Folders"),
                        Text("Copy a game’s folder or archive into Mikage › Documents in the Files app, or drag it onto the library."))
                feature("magnifyingglass.circle.fill", .orange,
                        Text("Matched with Bangumi & VNDB"),
                        Text("Covers, studio and synopsis are filled in. You confirm each match."))
                feature("circle.grid.cross.fill", .green,
                        Text("Controls That Float"),
                        Text("Skip, Auto, Save and the backlog are one tap away in every game."))
            }
        }
        .transition(.opacity)
    }

    private var addGame: some View {
        VStack(spacing: 18) {
            Image(systemName: "folder.fill")
                .font(.system(size: 50, weight: .regular))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("Add a Game")
                .font(.largeTitle.weight(.bold))
                .multilineTextAlignment(.center)
            Text("What does the first game you want to play look like?")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            VStack(spacing: 0) {
                choiceRow(.folder, "folder.fill", .blue,
                          Text("A Game Folder"), Text("Copied from a PC or another device"))
                Divider().padding(.leading, 66)
                choiceRow(.archive, "doc.zipper", .orange,
                          Text("A ZIP, RAR or 7z File"), Text("Archives inside archives are fine too"))
                Divider().padding(.leading, 66)
                choiceRow(.noGame, "clock", Color(.systemGray),
                          Text("I Don’t Have One Yet"), Text("See where games go, for later"))
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.top, 8)
            Text("You can add more games at any time.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .transition(.opacity)
    }

    private var how: some View {
        VStack(spacing: 18) {
            Image(systemName: "square.and.arrow.down.fill")
                .font(.system(size: 50, weight: .regular))
                .foregroundStyle(.blue)
                .accessibilityHidden(true)
            Text(howTitle)
                .font(.largeTitle.weight(.bold))
                .multilineTextAlignment(.center)
            Text(howText)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            filesCard
            Button {
                openDocumentsInFiles()
            } label: {
                Text("Open Files")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Self.capsuleInk)
                    .padding(.horizontal, 22)
                    .frame(height: 44)
                    .background(Self.capsuleFill, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .transition(.opacity)
    }

    private var howTitle: LocalizedStringKey {
        switch choice {
        case .archive: return "Add the Archive"
        case .noGame: return "When You Have One"
        case .folder, nil: return "Copy the Folder"
        }
    }

    private var howText: LocalizedStringKey {
        switch choice {
        case .archive: return "Put the ZIP, RAR or 7z file in Mikage › Documents, or tap + in the library. Mikage unpacks it for you."
        case .noGame: return "No hurry. Games go in Mikage › Documents in the Files app, as a folder or an archive."
        case .folder, nil: return "In the Files app, copy the whole game folder into Mikage › Documents. It shows up the next time you open the app."
        }
    }

    /// A small picture of the Documents folder in the Files app.
    private var filesCard: some View {
        let secondary = Color(red: 108 / 255, green: 108 / 255, blue: 112 / 255)
        return VStack(alignment: .leading, spacing: 0) {
            Group {
                if UIDevice.current.userInterfaceIdiom == .pad {
                    Text("Files › On My iPad › Mikage")
                } else {
                    Text("Files › On My iPhone › Mikage")
                }
            }
            .font(.footnote)
            .foregroundStyle(secondary)
            Text("Documents")
                .font(.title2.weight(.bold))
                .padding(.top, 2)
                .padding(.bottom, 12)
            HStack(alignment: .top, spacing: 10) {
                filesItem(symbol: "folder.fill", tint: Color(red: 90 / 255, green: 200 / 255, blue: 250 / 255),
                          name: choice == .archive ? "Game.zip" : "Game folder",
                          isArchive: choice == .archive)
                filesItem(symbol: "folder.fill", tint: Color(red: 90 / 255, green: 200 / 255, blue: 250 / 255),
                          name: howSecondName,
                          isArchive: choice != .folder && choice != nil)
                    .id(howSecondName)
                VStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Add Here")
                        .font(.caption)
                }
                .foregroundStyle(Self.capsuleInk)
                .frame(maxWidth: .infinity, minHeight: 74)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color(red: 199 / 255, green: 198 / 255, blue: 245 / 255), lineWidth: 1.5)
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// File names for the Files picture; `Game folder` and `Another game`
    /// for a folder, a ZIP and a split RAR for an archive, one of each when
    /// there is no game yet.
    private var howSecondName: String {
        switch choice {
        case .folder, nil: return "Another game"
        case .archive: return "Game.part2.rar"
        case .noGame: return "Game.zip"
        }
    }

    private func filesItem(symbol: String, tint: Color, name: String, isArchive: Bool) -> some View {
        VStack(spacing: 6) {
            Image(systemName: isArchive ? "doc.zipper" : symbol)
                .font(.system(size: 36))
                .foregroundStyle(isArchive ? Color(red: 142 / 255, green: 142 / 255, blue: 147 / 255) : tint)
                .frame(height: 44)
            Text(LocalizedStringKey(name))
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }

    private var dragDrop: some View {
        VStack(spacing: 18) {
            Image(systemName: "square.and.arrow.down.on.square.fill")
                .font(.system(size: 50, weight: .regular))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("Drag and Drop")
                .font(.largeTitle.weight(.bold))
                .multilineTextAlignment(.center)
            Text("Drag game folders or archives from Files or another app onto the library. Mikage adds them for you.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            dropPicture
            Text("On iPad, drag from Files in Split View or Slide Over. Let go on the red strip to cancel.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .transition(.opacity)
    }

    /// The library under the drop overlay, as a still picture.
    private var dropPicture: some View {
        let folderBlue = Color(red: 90 / 255, green: 200 / 255, blue: 250 / 255)
        return ZStack(alignment: .topLeading) {
            Color(uiColor: .secondarySystemGroupedBackground)
            Text("Library")
                .font(.title2.weight(.bold))
                .padding(.leading, 16)
                .padding(.top, 14)
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 185 / 255, green: 193 / 255, blue: 230 / 255),
                                              Color(red: 110 / 255, green: 120 / 255, blue: 168 / 255)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 92, height: 128)
                .offset(x: 16, y: 52)
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 233 / 255, green: 200 / 255, blue: 214 / 255),
                                              Color(red: 165 / 255, green: 112 / 255, blue: 138 / 255)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 92, height: 128)
                .offset(x: 120, y: 52)
            VStack(spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Self.accent.opacity(0.1))
                        .overlay {
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .strokeBorder(Self.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                        }
                    VStack(spacing: 8) {
                        Image(systemName: "plus")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(Self.accent)
                            .frame(width: 56, height: 56)
                            .background(Self.accent.opacity(0.2), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        Text("Drop to Add Games")
                            .font(.title3.bold())
                        Text("Game folders, ZIP, RAR and 7z archives, and archive parts")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        HStack(spacing: 6) {
                            dropChip("folder", Text("\(2) folders"))
                            dropChip("doc.zipper", Text("\(3) archive files"))
                        }
                        .padding(.top, 2)
                    }
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 36))
                            .foregroundStyle(folderBlue.opacity(0.6))
                            .offset(x: 6, y: -5)
                        Image(systemName: "folder.fill")
                            .font(.system(size: 36))
                            .foregroundStyle(folderBlue)
                        Text(verbatim: "5")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(minWidth: 20, minHeight: 20)
                            .background(Capsule().fill(Color.blue))
                            .offset(x: 8, y: -8)
                    }
                    .rotationEffect(.degrees(-8))
                    .shadow(color: .black.opacity(0.22), radius: 6, y: 5)
                    .padding(.top, 18)
                    .padding(.trailing, 20)
                }
                HStack(spacing: 8) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                    Text("Drop Here to Cancel")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(Color.red)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.red.opacity(0.12)))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.red.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemBackground).opacity(0.72))
        }
        .frame(height: 300)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Drop to Add Games"))
    }

    private func dropChip(_ icon: String, _ label: Text) -> some View {
        Label { label } icon: { Image(systemName: icon) }
            .font(.caption)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color(.systemFill), in: Capsule())
    }

    private var accounts: some View {
        VStack(spacing: 18) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 50, weight: .regular))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("Sync Your Lists")
                .font(.largeTitle.weight(.bold))
                .multilineTextAlignment(.center)
            Text("Sign in to keep play status, ratings and finish dates in sync with your accounts.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            VStack(spacing: 0) {
                accountRow(.bangumi)
                Divider().padding(.leading, 66)
                accountRow(.vndb)
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.top, 8)
            Text("Matching works without an account. You can sign in later in Settings › Accounts & Sync.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .transition(.opacity)
    }

    private var controls: some View {
        VStack(spacing: 18) {
            Text("Game Controls")
                .font(.largeTitle.weight(.bold))
            Text("Floating buttons sit in the black bars beside the game.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            FloatingControlsMap(
                showsMenuButton: true,
                actions: model.settings.quickActions,
                showsStats: true,
                numbered: true
            )
            .frame(maxWidth: 334)
            .padding(.vertical, 6)
            VStack(alignment: .leading, spacing: 18) {
                numbered(1, Text("Quick Actions"),
                         Text("One tap to Quick Save, Skip and more. You pick them on the next page."))
                numbered(2, Text("Menu Button"),
                         Text("Backlog, saves, Auto, Skip, Mouse mode and Quit. Drag it anywhere."))
                numbered(3, Text("Stats"),
                         Text("Frame rate at a glance. Tap it for more, or turn it off in the menu."))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .transition(.opacity)
    }

    private var quickActions: some View {
        let picked = model.settings.quickActions
        let full = picked.count >= QuickActionKind.limit
        return VStack(spacing: 18) {
            Text("Quick Actions")
                .font(.largeTitle.weight(.bold))
            Text("Pick up to two buttons to float beside the game. Each runs with one tap.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            FloatingControlsMap(
                showsMenuButton: true,
                actions: picked,
                showsStats: true
            )
            .frame(maxWidth: 334)
            VStack(spacing: 8) {
                HStack {
                    Text("Tap to add or remove")
                    Spacer()
                    Text("\(picked.count)/2")
                        .monospacedDigit()
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(QuickActionKind.allCases) { kind in
                        quickTile(kind, slot: picked.firstIndex(of: kind), full: full)
                    }
                }
            }
            Text("Skip also skips unread text, like holding Ctrl. Change these later in Settings › Floating Button.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .transition(.opacity)
    }

    private func quickTile(_ kind: QuickActionKind, slot: Int?, full: Bool) -> some View {
        let on = slot != nil
        return Button {
            toggle(kind)
        } label: {
            VStack(spacing: 6) {
                Image(systemName: kind.symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .frame(height: 24)
                Text(kind.displayName)
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(on ? Color.white : Self.accent)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .frame(height: 64)
            .background(on ? Self.accent : Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(alignment: .topTrailing) {
                if let slot {
                    Text(verbatim: "\(slot + 1)")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Self.capsuleInk)
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Color.white))
                        .padding(6)
                        .accessibilityHidden(true)
                }
            }
            .opacity(!on && full ? 0.4 : 1)
        }
        .buttonStyle(.plain)
        .disabled(!on && full)
        .accessibilityLabel(Text(verbatim: kind.displayName))
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    private func toggle(_ kind: QuickActionKind) {
        var picks = model.settings.quickActions
        if let index = picks.firstIndex(of: kind) {
            picks.remove(at: index)
        } else if picks.count < QuickActionKind.limit {
            picks.append(kind)
        } else {
            return
        }
        model.settings.quickActions = picks
    }

    // MARK: Parts

    @ViewBuilder
    private var footer: some View {
        VStack(spacing: 12) {
            if page == .welcome {
                Text("Mikage never changes your game files.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Button {
                if let next = Page(rawValue: page.rawValue + 1) {
                    page = next
                } else {
                    finish()
                }
            } label: {
                Text(buttonTitle)
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: 14))
            .disabled(page == .addGame && choice == nil)
            .accessibilityIdentifier("welcome-guide-next")
        }
    }

    private var buttonTitle: LocalizedStringKey {
        switch page {
        case .accounts: return model.accounts.isEmpty ? "Not Now" : "Continue"
        case .quickActions: return "Start Playing"
        default: return "Continue"
        }
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: Self.seenKey)
        dismiss()
    }

    /// Opens the Files app at Mikage's Documents folder.
    private func openDocumentsInFiles() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let path = documents.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? documents.path
        if let url = URL(string: "shareddocuments://" + path) {
            openURL(url)
        }
    }

    private func choiceRow(_ option: GameChoice, _ symbol: String, _ color: Color, _ title: Text, _ detail: Text) -> some View {
        Button {
            choice = option
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 20))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(color, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    title.font(.body.weight(.semibold)).foregroundStyle(.primary)
                    detail.font(.footnote).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "checkmark")
                    .font(.body.weight(.bold))
                    .foregroundStyle(Self.accent)
                    .opacity(choice == option ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(choice == option ? [.isButton, .isSelected] : [.isButton])
    }

    private func feature(_ symbol: String, _ color: Color, _ title: Text, _ detail: Text) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 30))
                .foregroundStyle(color)
                .frame(width: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                title.font(.headline)
                detail.font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func numbered(_ number: Int, _ title: Text, _ detail: Text) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text(verbatim: "\(number)")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.black)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.yellow))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                title.font(.headline)
                detail.font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func accountRow(_ service: MetadataService) -> some View {
        let account = model.accounts[service]
        return HStack(spacing: 12) {
            ServiceAccountIcon(service: service, account: account)
            VStack(alignment: .leading, spacing: 2) {
                Text(service.displayName)
                    .font(.body.weight(.semibold))
                if let account {
                    Text("@\(account.username) · Connected")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Not Connected")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if account != nil {
                Image(systemName: "checkmark")
                    .font(.body.weight(.bold))
                    .foregroundStyle(.green)
                    .accessibilityLabel(Text("Signed In"))
            } else {
                Button("Sign In") {
                    if service == .bangumi, AppModel.bangumiApp != nil {
                        showingBangumiSignIn = true
                    } else {
                        tokenService = service
                    }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}
