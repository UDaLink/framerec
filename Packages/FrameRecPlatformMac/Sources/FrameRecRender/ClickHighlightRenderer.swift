import Foundation
import CoreVideo
import Metal
import FrameRecCore

/// Draws click rings into a BGRA frame with one small GPU pass.
///
/// The capture backend only calls this while a click is fading. Frames without
/// an active ring bypass the renderer entirely, which is what keeps the default
/// native-pointer path at zero additional work.
public final class ClickHighlightRenderer {
    public enum RenderError: LocalizedError {
        case noDevice
        case pipeline(String)
        case texture(String)

        public var errorDescription: String? {
            switch self {
            case .noDevice: return "No Metal device is available"
            case .pipeline(let message): return "Could not build the click renderer: \(message)"
            case .texture(let message): return "Could not map the video frame: \(message)"
            }
        }
    }

    private struct QuadUniforms {
        var center: SIMD2<Float>
        var size: SIMD2<Float>
        var viewport: SIMD2<Float>
        var opacity: Float
        var color: SIMD4<Float>
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let textureCache: CVMetalTextureCache
    private let basePipeline: MTLRenderPipelineState
    private let ringPipeline: MTLRenderPipelineState

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw RenderError.noDevice
        }
        guard let queue = device.makeCommandQueue() else {
            throw RenderError.pipeline("no command queue")
        }
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        guard let cache else {
            throw RenderError.pipeline("no texture cache")
        }

        let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
        guard let baseVertex = library.makeFunction(name: "framerec_base_vertex"),
              let baseFragment = library.makeFunction(name: "framerec_base_fragment"),
              let ringVertex = library.makeFunction(name: "framerec_ring_vertex"),
              let ringFragment = library.makeFunction(name: "framerec_ring_fragment") else {
            throw RenderError.pipeline("missing shader function")
        }

        let baseDescriptor = MTLRenderPipelineDescriptor()
        baseDescriptor.vertexFunction = baseVertex
        baseDescriptor.fragmentFunction = baseFragment
        baseDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm

        let ringDescriptor = MTLRenderPipelineDescriptor()
        ringDescriptor.vertexFunction = ringVertex
        ringDescriptor.fragmentFunction = ringFragment
        ringDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        ringDescriptor.colorAttachments[0].isBlendingEnabled = true
        ringDescriptor.colorAttachments[0].rgbBlendOperation = .add
        ringDescriptor.colorAttachments[0].alphaBlendOperation = .add
        ringDescriptor.colorAttachments[0].sourceRGBBlendFactor = .one
        ringDescriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        ringDescriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        ringDescriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        self.device = device
        self.queue = queue
        self.textureCache = cache
        self.basePipeline = try device.makeRenderPipelineState(descriptor: baseDescriptor)
        self.ringPipeline = try device.makeRenderPipelineState(descriptor: ringDescriptor)
    }

    @discardableResult
    public func render(
        base: CVPixelBuffer,
        into output: CVPixelBuffer,
        rings: [ClickRing],
        color: SIMD4<Float> = SIMD4<Float>(1.0, 0.62, 0.24, 1.0)
    ) -> Bool {
        guard !rings.isEmpty else { return false }
        let width = CVPixelBufferGetWidth(output)
        let height = CVPixelBufferGetHeight(output)
        guard width > 0, height > 0,
              CVPixelBufferGetWidth(base) == width,
              CVPixelBufferGetHeight(base) == height else { return false }

        var baseTexture: CVMetalTexture?
        var outputTexture: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, textureCache, base, nil, .bgra8Unorm, width, height, 0, &baseTexture
        )
        CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, textureCache, output, nil, .bgra8Unorm, width, height, 0, &outputTexture
        )
        guard let baseTexture, let outputTexture,
              let baseMTL = CVMetalTextureGetTexture(baseTexture),
              let outputMTL = CVMetalTextureGetTexture(outputTexture) else { return false }

        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = outputMTL
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

        guard let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            return false
        }

        encoder.setRenderPipelineState(basePipeline)
        encoder.setFragmentTexture(baseMTL, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

        encoder.setRenderPipelineState(ringPipeline)
        let viewport = SIMD2<Float>(Float(width), Float(height))
        for ring in rings {
            let radius = Float(max(2, ring.radius))
            var uniforms = QuadUniforms(
                center: SIMD2<Float>(Float(ring.position.x), Float(ring.position.y)),
                size: SIMD2<Float>(radius * 2 + 4, radius * 2 + 4),
                viewport: viewport,
                opacity: Float(min(1, max(0, ring.opacity))),
                color: color
            )
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<QuadUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<QuadUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        return commandBuffer.status == .completed
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct BaseOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex BaseOut framerec_base_vertex(uint vid [[vertex_id]]) {
        float2 positions[4] = { float2(-1.0, -1.0), float2(1.0, -1.0),
                                float2(-1.0, 1.0), float2(1.0, 1.0) };
        float2 uvs[4] = { float2(0.0, 1.0), float2(1.0, 1.0),
                          float2(0.0, 0.0), float2(1.0, 0.0) };
        BaseOut out;
        out.position = float4(positions[vid], 0.0, 1.0);
        out.uv = uvs[vid];
        return out;
    }

    fragment float4 framerec_base_fragment(BaseOut in [[stage_in]],
                                            texture2d<float> base [[texture(0)]]) {
        constexpr sampler s(address::clamp_to_edge, filter::linear);
        return base.sample(s, in.uv);
    }

    struct QuadUniforms {
        float2 center;
        float2 size;
        float2 viewport;
        float opacity;
        float4 color;
    };

    struct RingOut {
        float4 position [[position]];
        float2 local;
        float opacity;
        float4 color;
    };

    vertex RingOut framerec_ring_vertex(uint vid [[vertex_id]],
                                         constant QuadUniforms &u [[buffer(0)]]) {
        float2 corners[4] = { float2(0.0, 0.0), float2(1.0, 0.0),
                              float2(0.0, 1.0), float2(1.0, 1.0) };
        float2 corner = corners[vid];
        float2 pixel = u.center + (corner - 0.5) * u.size;
        RingOut out;
        out.position = float4(pixel.x / u.viewport.x * 2.0 - 1.0,
                              1.0 - pixel.y / u.viewport.y * 2.0,
                              0.0, 1.0);
        out.local = corner;
        out.opacity = u.opacity;
        out.color = u.color;
        return out;
    }

    fragment float4 framerec_ring_fragment(RingOut in [[stage_in]]) {
        float2 p = (in.local - 0.5) * 2.0;
        float r = length(p);
        float outer = 1.0 - smoothstep(0.82, 1.0, r);
        float inner = smoothstep(0.56, 0.72, r);
        float alpha = outer * inner * in.opacity;
        return float4(in.color.rgb * alpha, alpha);
    }
    """
}
