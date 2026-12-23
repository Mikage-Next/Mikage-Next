import KRKRRuntime
import Metal
import MikageEngines
import ONSRuntime
import QuartzCore
import UIKit

// The three engines that compose the whole game at its own resolution and
// scale it at the very end. The others draw at the screen's size, where there
// is nothing left to enlarge.

private func frameRenderer(_ context: UnsafeMutableRawPointer?) -> SuperResolutionRenderer? {
    context.map { Unmanaged<SuperResolutionRenderer>.fromOpaque($0).takeUnretainedValue() }
}

private func metalObject<T>(_ pointer: UnsafeMutableRawPointer?, as type: T.Type) -> T? {
    pointer.flatMap { Unmanaged<AnyObject>.fromOpaque($0).takeUnretainedValue() as? T }
}

/// The renderer an engine holds a pointer to stays alive with its
/// `GameSuperResolution`, which detaches it before going away.
private func pointer(to renderer: SuperResolutionRenderer) -> UnsafeMutableRawPointer {
    Unmanaged.passUnretained(renderer).toOpaque()
}

// MARK: KiriKiri

private let krkrFrameScaler: MikageKRKRFrameScaler = { context, commandBuffer, source, target, x, y, width, height in
    guard let renderer = frameRenderer(context),
          let commandBuffer = metalObject(commandBuffer, as: MTLCommandBuffer.self),
          let source = metalObject(source, as: MTLTexture.self),
          let target = metalObject(target, as: MTLTexture.self) else { return false }
    return renderer.draw(source, to: target, in: CGRect(x: x, y: y, width: width, height: height),
                         commandBuffer: commandBuffer)
}

extension SuperResolutionEngine {
    static let kiriKiri = SuperResolutionEngine { renderer in
        guard let renderer else { return MikageKRKRSetFrameScaler(nil, nil) }
        return MikageKRKRSetFrameScaler(krkrFrameScaler, pointer(to: renderer))
    }
}

// MARK: CMVS

private let cmvsFrameScaler: cmvs_frame_scaler = { context, queue, source, target, x, y, width, height in
    guard let renderer = frameRenderer(context),
          let queue = metalObject(queue, as: MTLCommandQueue.self),
          let source = metalObject(source, as: MTLTexture.self),
          let target = metalObject(target, as: MTLTexture.self),
          let commandBuffer = queue.makeCommandBuffer() else { return 0 }
    let drawn = renderer.draw(source, to: target, in: CGRect(x: x, y: y, width: width, height: height),
                              commandBuffer: commandBuffer)
    // Even when nothing was drawn it may hold a copy for the comparison.
    commandBuffer.commit()
    return drawn ? 1 : 0
}

extension SuperResolutionEngine {
    /// `session` returns nil once the game has closed.
    static func cmvs(_ session: @escaping () -> OpaquePointer?) -> SuperResolutionEngine {
        SuperResolutionEngine { renderer in
            guard let session = session() else { return false }
            if let renderer {
                cmvs_set_frame_scaler(session, cmvsFrameScaler, pointer(to: renderer))
            } else {
                cmvs_set_frame_scaler(session, nil, nil)
            }
            return true
        }
    }
}

// MARK: ONScripter

/// ONScripter's frames are made on the CPU and shown by SDL, which can't lend
/// its drawable. They are enlarged into this view instead, over SDL's; SDL
/// keeps drawing underneath and shows through whenever this one is hidden.
@MainActor
final class ONSSuperResolutionView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }

    private var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }
    private let queue: MTLCommandQueue?
    /// The newest frames; one may still be read by the GPU while the next is
    /// written.
    private var frames: [MTLTexture] = []
    private var nextFrame = 0
    private let inFlight = DispatchSemaphore(value: 3)
    fileprivate weak var renderer: SuperResolutionRenderer?

    override init(frame: CGRect) {
        queue = SuperResolutionShaders.shared?.device.makeCommandQueue()
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        isOpaque = true
        backgroundColor = .black
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        if let metalLayer {
            metalLayer.device = queue?.device
            metalLayer.pixelFormat = .bgra8Unorm
            metalLayer.isOpaque = true
        }
    }

    required init?(coder: NSCoder) { nil }

    var engine: SuperResolutionEngine {
        SuperResolutionEngine(attach: { [weak self] renderer in
            guard let self, self.queue != nil else { return renderer == nil }
            self.renderer = renderer
            guard renderer != nil else {
                self.isHidden = true
                return MikageONSSetFrameScaler(nil, nil)
            }
            return MikageONSSetFrameScaler(onsFrameScaler, Unmanaged.passUnretained(self).toOpaque())
        }, plainScalingIsNearest: true)
    }

    fileprivate func show(_ frame: MikageONSFrame?) {
        guard let frame, let renderer, let metalLayer, let queue, window != nil,
              frame.drawableWidth > 0, frame.drawableHeight > 0,
              inFlight.wait(timeout: .now() + .milliseconds(50)) == .success else {
            isHidden = true
            return
        }
        guard let source = upload(frame), let commandBuffer = queue.makeCommandBuffer() else {
            inFlight.signal()
            isHidden = true
            return
        }
        commandBuffer.addCompletedHandler { [inFlight] _ in inFlight.signal() }
        let size = CGSize(width: Int(frame.drawableWidth), height: Int(frame.drawableHeight))
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
        let rect = CGRect(x: Int(frame.x), y: Int(frame.y), width: Int(frame.shownWidth), height: Int(frame.shownHeight))
        guard let drawable = metalLayer.nextDrawable(),
              renderer.draw(source, to: drawable.texture, in: rect, commandBuffer: commandBuffer) else {
            commandBuffer.commit()
            isHidden = true
            return
        }
        if isHidden {
            // Appears together with its new picture, not with an old one.
            metalLayer.presentsWithTransaction = true
            commandBuffer.commit()
            commandBuffer.waitUntilScheduled()
            drawable.present()
            isHidden = false
        } else {
            metalLayer.presentsWithTransaction = false
            commandBuffer.present(drawable)
            commandBuffer.commit()
        }
    }

    private func upload(_ frame: MikageONSFrame) -> MTLTexture? {
        guard let pixels = frame.pixels, let device = queue?.device else { return nil }
        let width = Int(frame.width), height = Int(frame.height)
        let format: MTLPixelFormat = frame.bgra ? .bgra8Unorm : .rgba8Unorm
        if frames.first.map({ $0.width != width || $0.height != height || $0.pixelFormat != format }) ?? true {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.usage = .shaderRead
            descriptor.storageMode = .shared
            // One for each frame that may be in flight.
            frames = (0..<3).compactMap { _ in device.makeTexture(descriptor: descriptor) }
            nextFrame = 0
        }
        guard frames.count == 3 else { return nil }
        let texture = frames[nextFrame]
        nextFrame = (nextFrame + 1) % frames.count
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                        withBytes: pixels, bytesPerRow: Int(frame.pitch))
        return texture
    }
}

private let onsFrameScaler: MikageONSFrameScaler = { frame, context in
    guard let context else { return }
    let view = Unmanaged<ONSSuperResolutionView>.fromOpaque(context).takeUnretainedValue()
    MainActor.assumeIsolated { view.show(frame?.pointee) }
}
