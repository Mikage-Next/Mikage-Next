import Metal
import SwiftUI

/// Settings › Super Resolution: a sample picture both ways, and the method.
struct SuperResolutionSettingsView: View {
    @Binding var method: SuperResolutionMethod

    @StateObject private var preview = SuperResolutionPreview()
    @Environment(\.displayScale) private var displayScale

    private static let previewHeight: CGFloat = 210

    var body: some View {
        List {
            Section {
                GeometryReader { geometry in
                    SuperResolutionComparison(
                        plain: preview.plainPicture, enlarged: preview.methodPicture, method: method, dragDistance: 8
                    )
                    .onAppear { show(method, in: geometry.size) }
                    .onChange(of: geometry.size) { show(method, in: $0) }
                    .onChange(of: method) { show($0, in: geometry.size) }
                }
                .frame(height: Self.previewHeight)
                .listRowInsets(EdgeInsets())
            }

            Section {
                ForEach(SuperResolutionMethod.allCases, id: \.self) { row($0) }
            } header: {
                Text("Method")
            } footer: {
                Text("Sharpens low-resolution KiriKiri, CMVS and ONScripter games. Other games keep their own picture. While you play, change it from the floating button’s menu.")
            }
        }
        .navigationTitle("Super Resolution")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ choice: SuperResolutionMethod) -> some View {
        Button { method = choice } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(choice.displayName)
                        .foregroundStyle(choice.isSupported ? .primary : .secondary)
                    Text(choice.summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if method == choice {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(.tint)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!choice.isSupported)
        .accessibilityAddTraits(method == choice ? .isSelected : [])
        .accessibilityIdentifier("super-resolution-\(choice.rawValue)")
    }

    private func show(_ method: SuperResolutionMethod, in size: CGSize) {
        preview.show(method, size: CGSize(width: (size.width * displayScale).rounded(),
                                          height: (size.height * displayScale).rounded()))
    }
}

/// The sample picture's two versions. It shows a scene of The Question,
/// Ren'Py's sample game (MIT), drawn at the size of an old game.
@MainActor
private final class SuperResolutionPreview: ObservableObject {
    @Published private(set) var plainPicture: UIImage?
    @Published private(set) var methodPicture: UIImage?

    private let comparer = SuperResolutionComparer()
    private lazy var sample = Self.sampleTexture()
    private var size = CGSize.zero
    private var method = SuperResolutionMethod.off

    /// As much as a 640x480 game grows on a phone.
    private static let scale: CGFloat = 2.44

    func show(_ method: SuperResolutionMethod, size: CGSize) {
        guard let comparer, let sample, size.width >= 1, size.height >= 1 else { return }
        let shownSize = CGSize(width: CGFloat(sample.width) * Self.scale, height: CGFloat(sample.height) * Self.scale)
        if size != self.size {
            self.size = size
            comparer.cancel()
            comparer.render(sample, with: .off, shownSize: shownSize, size: size) { [weak self] in
                self?.plainPicture = $0
            }
        } else if method == self.method {
            return
        }
        self.method = method
        guard method != .off else {
            methodPicture = nil
            return
        }
        comparer.render(sample, with: method, shownSize: shownSize, size: size) { [weak self] image in
            guard self?.method == method else { return }
            self?.methodPicture = image
        }
    }

    private static func sampleTexture() -> MTLTexture? {
        guard let image = UIImage(named: "SuperResolutionSample")?.cgImage,
              let device = SuperResolutionShaders.shared?.device else { return nil }
        let width = image.width, height = image.height, pitch = width * 4
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: pitch,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue).union(.byteOrder32Big).rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let pixels = context.data, let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                        withBytes: pixels, bytesPerRow: context.bytesPerRow)
        return texture
    }
}
