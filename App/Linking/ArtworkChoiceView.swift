import SwiftUI
import VNCore

/// Picks the card art for a linked game from the screenshots and covers
/// Bangumi, VNDB and NextMoe supplied, widest 16:9 images first, then 4:3.
/// AI-redrawn images from NextMoe are marked. Also the
/// step right after linking, pushed inside the match sheet. Images the
/// blur setting covers stay in their place, blurred: the first tap shows
/// one, the next picks it.
struct ArtworkChoiceView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let game: GameRecord
    /// Shown as the last step of linking, which `onFinish` closes.
    var afterLinking = false
    var onFinish: (() -> Void)?

    @State private var saving: String?
    @StateObject private var revealed = RevealedImages()

    private var current: GameRecord { model.record(game.id) ?? game }

    private var candidates: [ArtworkCandidate] {
        current.link?.metadata.cardArt ?? []
    }

    private func blurs(_ candidate: ArtworkCandidate) -> Bool {
        current.blurChoices[candidate.url] ?? model.settings.blurImages.blurs(candidate.rating)
    }

    private func concealed(_ candidate: ArtworkCandidate) -> Bool {
        blurs(candidate) && !revealed.shows(candidate.url)
    }

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 12)]

    var body: some View {
        Group {
            if afterLinking {
                content
            } else {
                NavigationStack { content }
                    .interactiveDismissDisabled(saving != nil)
            }
        }
        .blursInBackground(revealed)
    }

    private func finish() {
        if let onFinish { onFinish() } else { dismiss() }
    }

    private var content: some View {
        ScrollView {
            if afterLinking {
                Text("Linked. Pick the cover for this game, or keep Mikage’s choice.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }
            if candidates.isEmpty {
                Text("Bangumi and VNDB have no images for this game.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
            } else {
                blurSummary
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(candidates, id: \.url) { candidate in
                        tile(candidate)
                    }
                }
                .padding(16)
            }
        }
        .background(AppBackground())
        .navigationTitle("Choose Cover")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(afterLinking)
        .toolbar {
            ToolbarItem(placement: afterLinking ? .confirmationAction : .cancellationAction) {
                Button(afterLinking ? LocalizedStringKey("Done") : LocalizedStringKey("Cancel")) { finish() }
                    .disabled(saving != nil)
            }
        }
    }

    /// How many images are blurred, with a way to show them all at once.
    @ViewBuilder
    private var blurSummary: some View {
        let all = candidates
        let covered = all.filter(blurs)
        if !covered.isEmpty {
            let concealedCount = covered.filter(concealed).count
            HStack {
                Group {
                    if concealedCount > 0 {
                        Text("\(concealedCount) of \(all.count) images blurred")
                    } else {
                        Text("Showing every image")
                    }
                }
                .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button {
                    if concealedCount > 0 {
                        revealed.show(covered.map(\.url))
                    } else {
                        revealed.hide(covered.map(\.url))
                    }
                } label: {
                    Text(concealedCount > 0 ? LocalizedStringKey("Show All") : LocalizedStringKey("Blur Again"))
                        .fontWeight(.semibold)
                        .foregroundStyle(.tint)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 16)
            .padding(.bottom, -12)
        }
    }

    private func pick(_ candidate: ArtworkCandidate) {
        guard saving == nil else { return }
        guard !concealed(candidate) else {
            revealed.toggle(candidate.url)
            return
        }
        saving = candidate.url
        Task {
            await model.chooseCardArt(candidate, for: current)
            saving = nil
            finish()
        }
    }

    private func tile(_ candidate: ArtworkCandidate) -> some View {
        let selected = current.link?.bannerChoice == candidate.url
        let blurs = blurs(candidate)
        let concealed = concealed(candidate)
        return VStack(alignment: .leading, spacing: 6) {
            Button { pick(candidate) } label: {
                RemoteThumbnail(url: candidate.url, blurred: concealed, blurRadius: 16)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 3)
                    }
                    .overlay {
                        if saving == candidate.url {
                            ProgressView()
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if candidate.isAIRedraw {
                            Text("AI")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.black.opacity(0.6), in: Capsule())
                                .padding(6)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(caption(for: candidate, blurs: blurs))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .blurAccessibility(blurs: blurs, concealed: concealed) { revealed.toggle(candidate.url) }
            .overlay {
                if blurs {
                    BlurToggle(concealed: concealed, spoken: false) { revealed.toggle(candidate.url) }
                }
            }
            caption(for: candidate, blurs: blurs)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { pick(candidate) }
                .accessibilityHidden(true)
        }
    }

    /// The image's shape, then why it is blurred: "16:9 · Explicit".
    private func caption(for candidate: ArtworkCandidate, blurs: Bool) -> Text {
        var caption = label(for: candidate)
        if candidate.isAIRedraw {
            caption = caption + Text(verbatim: " · ") + Text("AI redraw")
        }
        if blurs, let rating = candidate.rating {
            caption = caption + Text(verbatim: " · ") + Text(rating.displayName)
        }
        return caption
    }

    private func label(for candidate: ArtworkCandidate) -> Text {
        switch LinkedMetadata.cardRank(candidate) {
        case 0: return Text(verbatim: "16:9")
        case 1: return Text(verbatim: "4:3")
        case 2: return Text("Wide")
        case 3: return Text("Image")
        default: return Text("Cover")
        }
    }
}
