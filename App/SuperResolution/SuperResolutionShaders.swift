import Foundation
import Metal

/// The Metal programs behind Super Resolution. They are compiled from source
/// the first time a method is used, like the engines' own shaders, so the app
/// builds without the Metal toolchain and starts without the cost.
final class SuperResolutionShaders: @unchecked Sendable {
    enum Program: String, CaseIterable {
        case copy = "sr_copy"
        case resample = "sr_resample"
        case animeConv1 = "anime4k_conv_1"
        case animeConv2 = "anime4k_conv_2"
        case animeConv3 = "anime4k_conv_3"
        case animeConv4 = "anime4k_conv_4"
        case animeDepthToSpace = "anime4k_depth_to_space"
    }

    /// The order matches `Parameters` in the shader source.
    struct Parameters {
        /// Where the picture starts in the target, and its size there.
        var origin = SIMD2<Float>(0, 0)
        var size = SIMD2<Float>(1, 1)
        /// 1 along the axis this pass resizes.
        var axis = SIMD2<Float>(1, 0)
        /// `sr_copy`: 1 takes the nearest pixel, 0 blends them.
        /// `sr_resample`: 1 is Lanczos, 0 is Catmull-Rom.
        var filter: Float = 0
        /// Keeps the result within the neighboring pixels of the game's own
        /// picture, which removes the halos Lanczos draws around lines.
        var clampsHalos: Float = 0
    }

    static let shared = MTLCreateSystemDefaultDevice().map(SuperResolutionShaders.init)

    let device: MTLDevice

    private struct Key: Hashable {
        let program: Program
        let format: MTLPixelFormat
    }
    private enum State {
        case idle
        case compiling([() -> Void])
        case ready([Key: MTLRenderPipelineState])
        case failed
    }
    // Main thread only.
    private var state = State.idle

    private init(device: MTLDevice) {
        self.device = device
    }

    var isReady: Bool {
        if case .ready = state { return true }
        return false
    }

    /// Compiles everything off the main thread and calls back on it; at once
    /// when that is done already. Call on the main thread.
    func prepare(_ completion: @escaping () -> Void) {
        switch state {
        case .ready, .failed:
            completion()
        case .compiling(let waiting):
            state = .compiling(waiting + [completion])
        case .idle:
            state = .compiling([completion])
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let result = Result { try compile() }
                DispatchQueue.main.async { [self] in
                    guard case .compiling(let waiting) = state else { return }
                    switch result {
                    case .success(let pipelines):
                        state = .ready(pipelines)
                    case .failure(let error):
                        state = .failed
                        AppDiagnostics.shared.event("superResolution", "shaders.failed", ["error": error.localizedDescription])
                    }
                    waiting.forEach { $0() }
                }
            }
        }
    }

    func pipeline(_ program: Program, for format: MTLPixelFormat) -> MTLRenderPipelineState? {
        guard case .ready(let pipelines) = state else { return nil }
        return pipelines[Key(program: program, format: format)]
    }

    private func compile() throws -> [Key: MTLRenderPipelineState] {
        let library = try device.makeLibrary(source: Self.common + Anime4KShaders.source, options: nil)
        let vertex = library.makeFunction(name: "sr_vertex")
        var pipelines: [Key: MTLRenderPipelineState] = [:]
        for program in Program.allCases {
            let formats: [MTLPixelFormat]
            switch program {
            case .copy: formats = [.bgra8Unorm, .rgba8Unorm]
            case .resample: formats = [.bgra8Unorm, .rgba8Unorm, .rgba16Float]
            default: formats = [.rgba16Float]
            }
            let fragment = library.makeFunction(name: program.rawValue)
            for format in formats {
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.label = program.rawValue
                descriptor.vertexFunction = vertex
                descriptor.fragmentFunction = fragment
                descriptor.colorAttachments[0].pixelFormat = format
                pipelines[Key(program: program, format: format)] =
                    try device.makeRenderPipelineState(descriptor: descriptor)
            }
        }
        return pipelines
    }

    static let common = #"""
    #include <metal_stdlib>
    using namespace metal;

    struct RasterData {
        float4 position [[position]];
    };

    struct Parameters {
        float2 origin;
        float2 size;
        float2 axis;
        float filter;
        float clampsHalos;
    };

    vertex RasterData sr_vertex(uint id [[vertex_id]]) {
        return {float4(float((id << 1) & 2) * 2.0 - 1.0, float(id & 2) * 2.0 - 1.0, 0.0, 1.0)};
    }

    constexpr sampler srTexel(coord::pixel, address::clamp_to_edge, filter::nearest);

    // The game's alpha means nothing on screen, so every pass ignores it.
    fragment half4 sr_copy(RasterData in [[stage_in]],
                           constant Parameters &p [[buffer(0)]],
                           texture2d<half> image [[texture(0)]]) {
        constexpr sampler smooth(coord::normalized, address::clamp_to_edge, filter::linear);
        constexpr sampler nearest(coord::normalized, address::clamp_to_edge, filter::nearest);
        float2 uv = (in.position.xy - p.origin) / p.size;
        half3 color = p.filter > 0.5 ? image.sample(nearest, uv).rgb : image.sample(smooth, uv).rgb;
        return half4(color, 1.0h);
    }

    float catmullRom(float x) {
        x = abs(x);
        if (x < 1.0) return (1.5 * x - 2.5) * x * x + 1.0;
        if (x < 2.0) return ((-0.5 * x + 2.5) * x - 4.0) * x + 2.0;
        return 0.0;
    }

    float lanczos3(float x) {
        x = abs(x);
        if (x < 1e-4) return 1.0;
        if (x >= 3.0) return 0.0;
        float turn = M_PI_F * x;
        return 3.0 * sin(turn) * sin(turn / 3.0) / (turn * turn);
    }

    // Resizes along one axis. The first pass runs across, the second down,
    // from the first one's result.
    fragment half4 sr_resample(RasterData in [[stage_in]],
                               constant Parameters &p [[buffer(0)]],
                               texture2d<half> image [[texture(0)]],
                               texture2d<half> original [[texture(1)]]) {
        float2 place = in.position.xy - p.origin;
        float2 imageSize = float2(image.get_width(), image.get_height());
        float along = dot(place, p.axis);
        float ratio = dot(imageSize, p.axis) / dot(p.size, p.axis);
        // Shrinking widens the kernel so that no pixel is skipped.
        float stretch = max(ratio, 1.0);
        float center = along * ratio - 0.5;
        float first = floor(center);
        bool lanczos = p.filter > 0.5;
        int reach = int(ceil((lanczos ? 3.0 : 2.0) * stretch));
        float2 across = place * (1.0 - p.axis);
        float3 sum = float3(0.0);
        float total = 0.0;
        for (int i = 1 - reach; i <= reach; ++i) {
            float texel = first + float(i);
            float distance = (texel - center) / stretch;
            float weight = lanczos ? lanczos3(distance) : catmullRom(distance);
            sum += float3(image.sample(srTexel, across + p.axis * (texel + 0.5)).rgb) * weight;
            total += weight;
        }
        float3 color = sum / total;
        if (p.clampsHalos > 0.5) {
            float2 size = float2(original.get_width(), original.get_height());
            float2 low = floor(place * size / p.size - 0.5) + 0.5;
            float3 a = float3(original.sample(srTexel, low).rgb);
            float3 b = float3(original.sample(srTexel, low + float2(1.0, 0.0)).rgb);
            float3 c = float3(original.sample(srTexel, low + float2(0.0, 1.0)).rgb);
            float3 d = float3(original.sample(srTexel, low + float2(1.0, 1.0)).rgb);
            color = clamp(color, min(min(a, b), min(c, d)), max(max(a, b), max(c, d)));
        }
        return half4(half3(color), 1.0h);
    }

    """#
}
