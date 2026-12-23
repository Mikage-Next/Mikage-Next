import SwiftUI

/// A round button in the game menu's header.
struct MenuCircleButton: View {
    let symbol: String
    let label: Text
    var on = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 44, height: 44)
        }
        .buttonStyle(MenuTileStyle(on: on, radius: 22))
        .accessibilityLabel(label)
    }
}

/// One of the pages that share the game menu's panel. They slide like pushed
/// screens, or fade into each other with Reduce Motion.
struct MenuPage: ViewModifier {
    let isShown: Bool
    /// Where the page waits, in points from its place.
    let away: CGFloat
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isShown ? 1 : 0)
            .animation(.easeInOut(duration: reduceMotion ? 0.2 : 0.3), value: isShown)
            .offset(x: isShown || reduceMotion ? 0 : away)
            .animation(.timingCurve(0.32, 0.72, 0, 1, duration: 0.42), value: isShown)
            .allowsHitTesting(isShown)
            .accessibilityHidden(!isShown)
    }
}

/// Opens Super Resolution from the menu's header; lit while it is on, dimmed
/// when this game can't use it.
struct SuperResolutionMenuButton: View {
    let superResolution: GameSuperResolution?
    let action: () -> Void

    var body: some View {
        if let superResolution {
            Live(superResolution: superResolution, action: action)
        } else {
            Self.button(on: false, available: false, action: action)
        }
    }

    private struct Live: View {
        @ObservedObject var superResolution: GameSuperResolution
        let action: () -> Void

        var body: some View {
            SuperResolutionMenuButton
                .button(on: superResolution.isAvailable && superResolution.method != .off,
                        available: superResolution.isAvailable, action: action)
                .accessibilityValue(Text(superResolution.isAvailable
                    ? superResolution.method.displayName
                    : String(localized: "Not available for this game")))
        }
    }

    fileprivate static func button(on: Bool, available: Bool, action: @escaping () -> Void) -> some View {
        MenuCircleButton(symbol: "sparkle.magnifyingglass", label: Text("Super Resolution"), on: on, action: action)
            .disabled(!available)
            .opacity(available ? 1 : 0.42)
            .accessibilityIdentifier("game-menu-super-resolution")
    }
}

/// The page itself: one frame of the running game both ways, and the methods.
struct SuperResolutionMenuPage: View {
    @ObservedObject var superResolution: GameSuperResolution
    let isShown: Bool
    /// The panel is too narrow for two columns.
    let stacked: Bool
    let onBack: () -> Void
    let onClose: () -> Void

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                MenuCircleButton(symbol: "chevron.backward", label: Text("Back"), action: onBack)
                Text("Super Resolution")
                    .font(.system(size: 17, weight: .bold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                MenuCircleButton(symbol: "xmark", label: Text("Close Menu"), action: onClose)
            }
            if stacked {
                ScrollView {
                    VStack(spacing: 12) {
                        comparison
                            .frame(height: 200)
                        VStack(spacing: 8) {
                            ForEach(superResolution.methods, id: \.self) { tile($0).frame(height: 56) }
                        }
                    }
                }
            } else {
                HStack(spacing: 16) {
                    comparison
                        .frame(maxWidth: .infinity)
                    VStack(spacing: 8) {
                        ForEach(superResolution.methods, id: \.self) { tile($0) }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var comparison: some View {
        GeometryReader { geometry in
            SuperResolutionComparison(
                plain: superResolution.plainPicture,
                enlarged: superResolution.methodPicture,
                method: superResolution.method,
                dragDistance: stacked ? 8 : 0
            )
            .onChange(of: isShown) { shown in
                guard shown else { return }
                superResolution.openComparison(size: CGSize(
                    width: (geometry.size.width * displayScale).rounded(),
                    height: (geometry.size.height * displayScale).rounded()))
            }
            // With the menu; going back keeps the picture while it slides.
            .onDisappear { superResolution.closeComparison() }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func tile(_ method: SuperResolutionMethod) -> some View {
        let selected = superResolution.method == method
        return Button { superResolution.select(method) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(method.displayName)
                        .font(.system(size: 15, weight: .semibold))
                    Text(method.shortSummary)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.8))
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .bold))
                }
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(MenuTileStyle(on: selected, radius: 18))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("game-menu-super-resolution-\(method.rawValue)")
    }
}
