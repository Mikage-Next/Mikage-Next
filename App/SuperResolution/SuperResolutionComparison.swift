import SwiftUI

/// One picture enlarged two ways, the engine's on the left of a line the
/// player drags and Super Resolution's on the right. Only the left one when
/// Super Resolution is off.
struct SuperResolutionComparison: View {
    let plain: UIImage?
    let enlarged: UIImage?
    let method: SuperResolutionMethod
    /// How far a finger moves before it drags the line; more where the page
    /// around scrolls.
    var dragDistance: CGFloat = 0

    @State private var split: CGFloat = 0.5

    private let knob: CGFloat = 32

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                Color(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1E / 255)
                if let plain {
                    picture(plain, size)
                }
                if method != .off {
                    if let enlarged {
                        picture(enlarged, size)
                            .mask(alignment: .trailing) {
                                Rectangle().frame(width: size.width * (1 - split))
                            }
                    }
                    tags
                    line(size)
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: dragDistance)
                    .onChanged { split = min(max($0.location.x / max(size.width, 1), 0), 1) },
                including: method == .off ? .none : .all
            )
        }
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Comparison"))
        .accessibilityValue(method == .off
            ? Text(method.displayName)
            : Text("\(SuperResolutionMethod.off.displayName) \(Int((split * 100).rounded()))%, \(method.displayName) \(100 - Int((split * 100).rounded()))%"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: split = min(split + 0.1, 1)
            case .decrement: split = max(split - 0.1, 0)
            @unknown default: break
            }
        }
    }

    private func picture(_ image: UIImage, _ size: CGSize) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: size.width, height: size.height)
            .clipped()
    }

    private var tags: some View {
        HStack {
            tag(SuperResolutionMethod.off.displayName)
            Spacer()
            tag(method.displayName)
        }
        .padding(10)
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    private func tag(_ name: String) -> some View {
        Text(name)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(.black.opacity(0.62), in: Capsule())
    }

    private func line(_ size: CGSize) -> some View {
        ZStack {
            Rectangle()
                .fill(.white)
                .frame(width: 2)
            Circle()
                .fill(.white)
                .frame(width: knob, height: knob)
                .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                .overlay {
                    Image(systemName: "chevron.left.chevron.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color(red: 0x3A / 255, green: 0x3A / 255, blue: 0x3C / 255))
                }
        }
        .position(x: size.width * split, y: size.height / 2)
    }
}
