import Metal
#if canImport(MetalFX) && !targetEnvironment(simulator)
import MetalFX
#endif

/// Enlarges one picture after another with a Super Resolution method. Keeps
/// the textures it works in, so use one scaler per command queue.
///
/// Main thread only, like the engines that call it.
final class SuperResolutionScaler {
    private let shaders: SuperResolutionShaders
    private var device: MTLDevice { shaders.device }
    private var textures: [Role: MTLTexture] = [:]
    #if canImport(MetalFX) && !targetEnvironment(simulator)
    private var spatialScaler: MTLFXSpatialScaler?
    private var spatialScalerKey: [Int] = []
    #endif

    private enum Role: Hashable {
        case acrossPass
        case animeFeatures(Int)
        case animeDoubled
        case metalFXInput
        case metalFXOutput
    }

    init?() {
        guard let shaders = SuperResolutionShaders.shared else { return nil }
        self.shaders = shaders
    }

    static let supportsMetalFX: Bool = {
        #if canImport(MetalFX) && !targetEnvironment(simulator)
        guard let device = MTLCreateSystemDefaultDevice() else { return false }
        return MTLFXSpatialScalerDescriptor.supportsDevice(device)
        #else
        return false
        #endif
    }()

    /// Encodes `source` enlarged into `rect` of `target`, with black around
    /// it. False, with `target` untouched, when the method can't run: its
    /// shaders are still compiling, or the device lacks MetalFX.
    func encode(
        _ method: SuperResolutionMethod,
        from source: MTLTexture,
        to target: MTLTexture,
        in rect: CGRect,
        nearestWhenOff: Bool = false,
        commandBuffer: MTLCommandBuffer
    ) -> Bool {
        guard shaders.isReady, rect.width >= 1, rect.height >= 1,
              shaders.pipeline(.copy, for: target.pixelFormat) != nil else { return false }
        switch method {
        case .off:
            return copy(source, to: target, in: rect, nearest: nearestWhenOff, commandBuffer)
        case .lanczos:
            return resample(source, to: target, in: rect, lanczos: true, commandBuffer)
        case .anime4K:
            guard let doubled = anime4K(source, commandBuffer) else { return false }
            return resample(doubled, to: target, in: rect, lanczos: false, commandBuffer)
        case .metalFX:
            return metalFX(source, to: target, in: rect, commandBuffer)
        }
    }

    // MARK: Methods

    private func copy(
        _ source: MTLTexture, to target: MTLTexture, in rect: CGRect, nearest: Bool, _ commandBuffer: MTLCommandBuffer
    ) -> Bool {
        var parameters = SuperResolutionShaders.Parameters()
        parameters.origin = SIMD2(Float(rect.minX), Float(rect.minY))
        parameters.size = SIMD2(Float(rect.width), Float(rect.height))
        parameters.filter = nearest ? 1 : 0
        return draw(.copy, [source], to: target, in: rect, parameters, commandBuffer)
    }

    private func resample(
        _ source: MTLTexture, to target: MTLTexture, in rect: CGRect, lanczos: Bool, _ commandBuffer: MTLCommandBuffer
    ) -> Bool {
        // Whole pixels: the first pass's columns have to line up with the
        // target's.
        let rect = Self.wholePixels(rect)
        guard let across = texture(.acrossPass, Int(rect.width), source.height, .rgba16Float) else { return false }
        var parameters = SuperResolutionShaders.Parameters()
        parameters.filter = lanczos ? 1 : 0
        parameters.size = SIMD2(Float(rect.width), Float(source.height))
        parameters.axis = SIMD2(1, 0)
        guard draw(.resample, [source, source], to: across, in: nil, parameters, commandBuffer) else { return false }
        parameters.origin = SIMD2(Float(rect.minX), Float(rect.minY))
        parameters.size = SIMD2(Float(rect.width), Float(rect.height))
        parameters.axis = SIMD2(0, 1)
        parameters.clampsHalos = lanczos ? 1 : 0
        return draw(.resample, [across, source], to: target, in: rect, parameters, commandBuffer)
    }

    private func anime4K(_ source: MTLTexture, _ commandBuffer: MTLCommandBuffer) -> MTLTexture? {
        let convolutions: [SuperResolutionShaders.Program] = [.animeConv1, .animeConv2, .animeConv3, .animeConv4]
        var input = source
        for (index, program) in convolutions.enumerated() {
            guard let output = texture(.animeFeatures(index % 2), source.width, source.height, .rgba16Float),
                  draw(program, [input], to: output, in: nil, nil, commandBuffer) else { return nil }
            input = output
        }
        guard let doubled = texture(.animeDoubled, source.width * 2, source.height * 2, .rgba16Float),
              draw(.animeDepthToSpace, [source, input], to: doubled, in: nil, nil, commandBuffer) else { return nil }
        return doubled
    }

    private func metalFX(
        _ source: MTLTexture, to target: MTLTexture, in rect: CGRect, _ commandBuffer: MTLCommandBuffer
    ) -> Bool {
        #if canImport(MetalFX) && !targetEnvironment(simulator)
        guard Self.supportsMetalFX else { return false }
        let rect = Self.wholePixels(rect)
        let width = Int(rect.width), height = Int(rect.height)
        // It only enlarges.
        guard width >= source.width, height >= source.height else { return false }
        let key = [source.width, source.height, width, height]
        if spatialScaler == nil || spatialScalerKey != key {
            let descriptor = MTLFXSpatialScalerDescriptor()
            descriptor.inputWidth = source.width
            descriptor.inputHeight = source.height
            descriptor.outputWidth = width
            descriptor.outputHeight = height
            descriptor.colorTextureFormat = .rgba8Unorm
            descriptor.outputTextureFormat = .rgba8Unorm
            // Game pictures are already encoded for the display.
            descriptor.colorProcessingMode = .perceptual
            spatialScaler = descriptor.makeSpatialScaler(device: device)
            spatialScalerKey = key
            textures[.metalFXInput] = nil
            textures[.metalFXOutput] = nil
        }
        guard let spatialScaler,
              let input = texture(.metalFXInput, source.width, source.height, .rgba8Unorm,
                                  usage: spatialScaler.colorTextureUsage),
              let output = texture(.metalFXOutput, width, height, .rgba8Unorm,
                                   usage: spatialScaler.outputTextureUsage) else { return false }
        // Opaque, private and in the scaler's format, whatever the engine
        // draws into.
        var parameters = SuperResolutionShaders.Parameters()
        parameters.size = SIMD2(Float(source.width), Float(source.height))
        parameters.filter = 1
        guard draw(.copy, [source], to: input, in: nil, parameters, commandBuffer) else { return false }
        spatialScaler.colorTexture = input
        spatialScaler.outputTexture = output
        spatialScaler.inputContentWidth = source.width
        spatialScaler.inputContentHeight = source.height
        spatialScaler.encode(commandBuffer: commandBuffer)
        return copy(output, to: target, in: rect, nearest: true, commandBuffer)
        #else
        return false
        #endif
    }

    // MARK: Drawing

    private static func wholePixels(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(),
               width: max(1, rect.width.rounded()), height: max(1, rect.height.rounded()))
    }

    private func texture(
        _ role: Role, _ width: Int, _ height: Int, _ format: MTLPixelFormat, usage: MTLTextureUsage = []
    ) -> MTLTexture? {
        if let texture = textures[role], texture.width == width, texture.height == height {
            return texture
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = usage.union([.renderTarget, .shaderRead])
        descriptor.storageMode = .private
        let texture = device.makeTexture(descriptor: descriptor)
        textures[role] = texture
        return texture
    }

    /// Draws one full pass; `rect` limits it, black around.
    private func draw(
        _ program: SuperResolutionShaders.Program,
        _ sources: [MTLTexture],
        to target: MTLTexture,
        in rect: CGRect?,
        _ parameters: SuperResolutionShaders.Parameters?,
        _ commandBuffer: MTLCommandBuffer
    ) -> Bool {
        guard let pipeline = shaders.pipeline(program, for: target.pixelFormat) else { return false }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = rect == nil ? .dontCare : .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.label = program.rawValue
        encoder.setRenderPipelineState(pipeline)
        if let rect {
            encoder.setViewport(MTLViewport(originX: rect.minX, originY: rect.minY,
                                            width: rect.width, height: rect.height, znear: 0, zfar: 1))
        }
        if var parameters {
            encoder.setFragmentBytes(&parameters, length: MemoryLayout.stride(ofValue: parameters), index: 0)
        }
        for (index, source) in sources.enumerated() {
            encoder.setFragmentTexture(source, index: index)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }
}
