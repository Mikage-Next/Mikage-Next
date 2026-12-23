import Metal
import UIKit

/// How an engine hands its frames over. All of it runs on the main thread.
struct SuperResolutionEngine {
    /// Attaches `renderer` to the engine, or detaches it with nil. Attaching
    /// also makes the engine show its current picture again, so a new method
    /// or a comparison doesn't wait for the game to change it. False when
    /// this game can't be enlarged.
    let attach: (SuperResolutionRenderer?) -> Bool
    /// The engine's plain scaling repeats pixels instead of blending them.
    var plainScalingIsNearest = false
}

/// Draws an engine's frames in place of its plain scaling, and keeps a copy of
/// one when asked. Called by the engines while they present, on the main
/// thread.
final class SuperResolutionRenderer {
    /// One frame of the game, for the comparison in the menu.
    struct Still {
        let texture: MTLTexture
        /// The size the game has on the screen, in pixels.
        let shownSize: CGSize
    }

    var method = SuperResolutionMethod.off
    var onStill: ((Still?) -> Void)?
    private let scaler = SuperResolutionScaler()

    /// Below this there is nothing to sharpen: the game already has about as
    /// many pixels as the screen.
    static let minimumScale = 1.15

    /// True when the frame was encoded into `target`; otherwise the engine
    /// scales it as usual.
    func draw(_ source: MTLTexture, to target: MTLTexture, in rect: CGRect, commandBuffer: MTLCommandBuffer) -> Bool {
        if let onStill {
            self.onStill = nil
            keepStill(of: source, shownSize: rect.size, commandBuffer: commandBuffer, completion: onStill)
        }
        guard method != .off, let scaler,
              rect.height >= CGFloat(source.height) * Self.minimumScale else { return false }
        return scaler.encode(method, from: source, to: target, in: rect, commandBuffer: commandBuffer)
    }

    private func keepStill(
        of source: MTLTexture, shownSize: CGSize, commandBuffer: MTLCommandBuffer, completion: @escaping (Still?) -> Void
    ) {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: source.pixelFormat, width: source.width, height: source.height, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .private
        guard let copy = source.device.makeTexture(descriptor: descriptor),
              let blit = commandBuffer.makeBlitCommandEncoder() else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        blit.copy(from: source, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: source.width, height: source.height, depth: 1),
                  to: copy, destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        commandBuffer.addCompletedHandler { buffer in
            let still = buffer.status == .completed ? Still(texture: copy, shownSize: shownSize) : nil
            DispatchQueue.main.async { completion(still) }
        }
    }
}

/// Super Resolution for the running game: applies the chosen method and makes
/// the menu's comparison pictures.
@MainActor
final class GameSuperResolution: ObservableObject {
    @Published private(set) var method: SuperResolutionMethod
    /// The engine hands its frames over and the game is smaller than the
    /// screen.
    @Published private(set) var isAvailable = false
    /// The same piece of one frame, enlarged by the engine and by `method`.
    @Published private(set) var plainPicture: UIImage?
    @Published private(set) var methodPicture: UIImage?

    /// The methods the menu offers.
    let methods = SuperResolutionMethod.allCases.filter(\.isSupported)

    private let engine: SuperResolutionEngine
    private let onChange: (SuperResolutionMethod) -> Void
    private let renderer = SuperResolutionRenderer()
    private let comparer = SuperResolutionComparer()
    private var still: SuperResolutionRenderer.Still?
    /// The comparison's size in pixels, while its page is open.
    private var comparisonSize: CGSize?
    private var stopped = false
    private var refused = false

    init(
        method: SuperResolutionMethod,
        engine: SuperResolutionEngine,
        onChange: @escaping (SuperResolutionMethod) -> Void
    ) {
        self.method = method.isSupported ? method : .off
        self.engine = engine
        self.onChange = onChange
    }

    /// `gameSize` is the game's resolution, zero until known; `screen` the
    /// window in pixels.
    func update(gameSize: CGSize, screen: CGSize) {
        guard !stopped, !refused, gameSize.width > 0, gameSize.height > 0 else { return }
        let scale = min(screen.width / gameSize.width, screen.height / gameSize.height)
        let available = SuperResolutionShaders.shared != nil && scale >= SuperResolutionRenderer.minimumScale
        guard available != isAvailable else { return }
        isAvailable = available
        apply()
    }

    func select(_ method: SuperResolutionMethod) {
        guard method != self.method, methods.contains(method) else { return }
        AppDiagnostics.shared.event("superResolution", "method", ["method": method.rawValue])
        self.method = method
        onChange(method)
        apply()
        updateMethodPicture()
    }

    /// The game is ending; its engine must not call back any more.
    func stop() {
        stopped = true
        isAvailable = false
        renderer.onStill = nil
        _ = engine.attach(nil)
        closeComparison()
    }

    private func apply() {
        guard !stopped, isAvailable, method != .off || renderer.onStill != nil else {
            _ = engine.attach(nil)
            return
        }
        renderer.method = method
        if !engine.attach(renderer) {
            AppDiagnostics.shared.event("superResolution", "engine.refused")
            refused = true
            isAvailable = false
            return
        }
        guard method != .off, let shaders = SuperResolutionShaders.shared, !shaders.isReady else { return }
        // Frames keep the engine's scaling until the shaders are compiled.
        shaders.prepare { [weak self] in
            if shaders.isReady { self?.apply() }
        }
    }

    // MARK: Comparison

    /// Takes one frame of the game, a new one each time, and shows it both
    /// ways.
    func openComparison(size: CGSize) {
        guard isAvailable, size.width >= 1, size.height >= 1 else { return }
        comparisonSize = size
        renderer.onStill = { [weak self] still in self?.received(still) }
        apply()
    }

    func closeComparison() {
        comparisonSize = nil
        still = nil
        plainPicture = nil
        methodPicture = nil
        comparer?.cancel()
        if renderer.onStill != nil {
            renderer.onStill = nil
            apply()
        }
    }

    private func received(_ still: SuperResolutionRenderer.Still?) {
        // Only needed for this frame when the method is off.
        if method == .off { apply() }
        guard let still, let size = comparisonSize else { return }
        self.still = still
        comparer?.render(still.texture, with: .off, nearestWhenOff: engine.plainScalingIsNearest,
                         shownSize: still.shownSize, size: size) { [weak self] image in
            guard self?.comparisonSize != nil else { return }
            self?.plainPicture = image
        }
        updateMethodPicture()
    }

    private func updateMethodPicture() {
        guard let still, let size = comparisonSize, method != .off else {
            methodPicture = nil
            return
        }
        let method = method
        comparer?.render(still.texture, with: method, shownSize: still.shownSize, size: size) { [weak self] image in
            guard let self, self.comparisonSize != nil, self.method == method else { return }
            self.methodPicture = image
        }
    }
}

/// Enlarges a still picture off screen and cuts a piece out of it at the size
/// it has on the screen, so that the comparison shows what the player gets.
@MainActor
final class SuperResolutionComparer {
    private let shaders: SuperResolutionShaders
    private let queue: MTLCommandQueue
    private let scaler: SuperResolutionScaler
    private var generation = 0

    init?() {
        guard let shaders = SuperResolutionShaders.shared,
              let queue = shaders.device.makeCommandQueue(),
              let scaler = SuperResolutionScaler() else { return nil }
        self.shaders = shaders
        self.queue = queue
        self.scaler = scaler
    }

    /// Drops the pictures still being made.
    func cancel() {
        generation += 1
    }

    /// Calls back with `size` pixels of `source` enlarged to `shownSize`, or
    /// nil when the method can't run.
    func render(
        _ source: MTLTexture,
        with method: SuperResolutionMethod,
        nearestWhenOff: Bool = false,
        shownSize: CGSize,
        size: CGSize,
        completion: @escaping (UIImage?) -> Void
    ) {
        let generation = generation
        shaders.prepare { [weak self] in
            guard let self, self.generation == generation else { return }
            self.draw(source, with: method, nearestWhenOff: nearestWhenOff, shownSize: shownSize, size: size) { image in
                guard self.generation == generation else { return }
                completion(image)
            }
        }
    }

    private func draw(
        _ source: MTLTexture,
        with method: SuperResolutionMethod,
        nearestWhenOff: Bool,
        shownSize: CGSize,
        size: CGSize,
        completion: @escaping (UIImage?) -> Void
    ) {
        // Never smaller than the comparison, which has to be filled.
        let fill = max(1, size.width / shownSize.width, size.height / shownSize.height)
        let width = Int((shownSize.width * fill).rounded()), height = Int((shownSize.height * fill).rounded())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let target = shaders.device.makeTexture(descriptor: descriptor),
              let commandBuffer = queue.makeCommandBuffer(),
              scaler.encode(method, from: source, to: target,
                            in: CGRect(x: 0, y: 0, width: width, height: height),
                            nearestWhenOff: nearestWhenOff, commandBuffer: commandBuffer) else {
            completion(nil)
            return
        }
        let columns = min(Int(size.width), width), rows = min(Int(size.height), height)
        // Around the middle, a little lower: faces and the first line of
        // text rather than the sky.
        let region = MTLRegionMake2D((width - columns) / 2, Int(Double(height - rows) * 0.62), columns, rows)
        commandBuffer.addCompletedHandler { buffer in
            let image = buffer.status == .completed ? Self.image(of: target, region: region) : nil
            DispatchQueue.main.async { completion(image) }
        }
        commandBuffer.commit()
    }

    nonisolated private static func image(of texture: MTLTexture, region: MTLRegion) -> UIImage? {
        let width = region.size.width, height = region.size.height, pitch = width * 4
        var pixels = Data(count: pitch * height)
        pixels.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            texture.getBytes(base, bytesPerRow: pitch, from: region, mipmapLevel: 0)
        }
        guard let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: pitch,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue).union(.byteOrder32Big),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
              ) else { return nil }
        return UIImage(cgImage: image)
    }
}
