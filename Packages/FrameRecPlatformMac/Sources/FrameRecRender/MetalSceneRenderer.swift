import Foundation
import AVFoundation
import Metal
import MetalKit
import CoreVideo
import FrameRecCore
import FrameRecEncoder

/// The Metal side of composition: three tiny pipelines and one render target.
///
/// Everything is drawn as a quad, which is all a cursor, a click ripple and a
/// camera bubble need. No video effect graph, no Core Image context — a 4K frame
/// costs two full-screen passes plus a handful of small sprites.
final class MetalSceneRenderer {
    struct QuadUniforms {
        var rect: SIMD4<Float>
        var color: SIMD4<Float>
        /// x: corner radius in pixels, y: opacity, z/w: reserved
        var params: SIMD4<Float>
        var viewport: SIMD4<Float>
    }

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let basePipeline: MTLRenderPipelineState
    private let spritePipeline: MTLRenderPipelineState
    private let ringPipeline: MTLRenderPipelineState
    private var textureCache: CVMetalTextureCache?

    private(set) var cursorTexture: MTLTexture?

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw FrameRecError.compositionFailed("No Metal device is available")
        }
        guard let queue = device.makeCommandQueue() else {
            throw FrameRecError.compositionFailed("Could not create a Metal command queue")
        }
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: Self.shaderSource, options: nil)
        } catch {
            throw FrameRecError.compositionFailed("Shader compilation failed: \(error.localizedDescription)")
        }

        self.device = device
        self.commandQueue = queue
        self.basePipeline = try Self.makePipeline(device: device, library: library, fragment: "textured_fragment")
        self.spritePipeline = try Self.makePipeline(device: device, library: library, fragment: "textured_fragment")
        self.ringPipeline = try Self.makePipeline(device: device, library: library, fragment: "ring_fragment")

        CVMetalTextureCacheCreate(nil, nil, device, nil, &textureCache)
        cursorTexture = Self.makeCursorTexture(device: device)
    }

    var metalDevice: MTLDevice { device }

    // MARK: - Frame

    func render(
        base: CVPixelBuffer,
        into output: CVPixelBuffer,
        cursor: CursorRenderState?,
        cursorSize: CGSize,
        camera: CVPixelBuffer?,
        cameraRect: CGRect,
        cornerRadiusRatio: CGFloat
    ) -> Bool {
        guard let textureCache else {
            NSLog("[FrameRec] renderer has no texture cache")
            return false
        }
        let width = CVPixelBufferGetWidth(output)
        let height = CVPixelBufferGetHeight(output)
        guard width > 0, height > 0 else {
            NSLog("[FrameRec] renderer got an empty output buffer")
            return false
        }

        var baseTextureRef: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            nil, textureCache, base, nil, .bgra8Unorm, width, height, 0, &baseTextureRef
        )
        guard let baseTextureRef, let baseTexture = CVMetalTextureGetTexture(baseTextureRef) else {
            NSLog("[FrameRec] could not wrap the source frame as a texture")
            return false
        }

        var outputTextureRef: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            nil, textureCache, output, nil, .bgra8Unorm, width, height, 0, &outputTextureRef
        )
        guard let outputTextureRef, let outputTexture = CVMetalTextureGetTexture(outputTextureRef) else {
            NSLog("[FrameRec] could not wrap the output buffer as a texture")
            return false
        }

        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            NSLog("[FrameRec] could not allocate a command buffer")
            return false
        }

        let passDescriptor = MTLRenderPassDescriptor()
        passDescriptor.colorAttachments[0].texture = outputTexture
        passDescriptor.colorAttachments[0].loadAction = .clear
        passDescriptor.colorAttachments[0].storeAction = .store
        passDescriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
            NSLog("[FrameRec] could not create a render encoder")
            return false
        }

        var viewportUniforms = QuadUniforms(
            rect: SIMD4<Float>(0, 0, Float(width), Float(height)),
            color: SIMD4<Float>(1, 1, 1, 1),
            params: SIMD4<Float>(0, 1, 0, 0),
            viewport: SIMD4<Float>(Float(width), Float(height), 0, 0)
        )
        drawQuad(encoder: encoder, pipeline: basePipeline, texture: baseTexture, uniforms: &viewportUniforms)

        // The texture must be created at the buffer's own resolution; asking for
        // the on-screen bubble size makes CVMetalTextureCache reject the image,
        // which is why the camera bubble used to be missing from every export.
        if let camera,
           let cameraTexture = texture(
               from: camera,
               cache: textureCache,
               width: CVPixelBufferGetWidth(camera),
               height: CVPixelBufferGetHeight(camera)
           ) {
            // The corner radius is clamped by the shorter side; feeding half the
            // width into the shader turned the bubble into an ellipse whenever
            // the rect was wider than it was tall.
            let cornerRadius = Float(min(cameraRect.width, cameraRect.height) * cornerRadiusRatio)
            var cameraUniforms = QuadUniforms(
                rect: SIMD4<Float>(Float(cameraRect.origin.x), Float(cameraRect.origin.y), Float(cameraRect.width), Float(cameraRect.height)),
                color: SIMD4<Float>(1, 1, 1, 1),
                params: SIMD4<Float>(cornerRadius, 1, 0, 0),
                viewport: SIMD4<Float>(Float(width), Float(height), 0, 0)
            )
            drawQuad(encoder: encoder, pipeline: spritePipeline, texture: cameraTexture, uniforms: &cameraUniforms)
        }

        if let cursor, !cursor.activeHighlights.isEmpty {
            let radius = Float(max(cursor.highlightOpacity > 0 ? 1 : 0, 1))
            for highlight in cursor.activeHighlights {
                let ringSize = Float(64) * radius
                var ringUniforms = QuadUniforms(
                    rect: SIMD4<Float>(
                        Float(highlight.position.x) - ringSize / 2,
                        Float(highlight.position.y) - ringSize / 2,
                        ringSize,
                        ringSize
                    ),
                    color: SIMD4<Float>(1.0, 0.62, 0.24, 1),
                    params: SIMD4<Float>(0, Float(cursor.highlightOpacity), 0, 0),
                    viewport: SIMD4<Float>(Float(width), Float(height), 0, 0)
                )
                drawQuad(encoder: encoder, pipeline: ringPipeline, texture: nil, uniforms: &ringUniforms)
            }
        }

        if let cursor, cursor.isVisible, let cursorTexture {
            var spriteUniforms = QuadUniforms(
                rect: SIMD4<Float>(
                    Float(cursor.position.x),
                    Float(cursor.position.y),
                    Float(cursorSize.width),
                    Float(cursorSize.height)
                ),
                color: SIMD4<Float>(1, 1, 1, 1),
                params: SIMD4<Float>(0, 1, 0, 0),
                viewport: SIMD4<Float>(Float(width), Float(height), 0, 0)
            )
            drawQuad(encoder: encoder, pipeline: spritePipeline, texture: cursorTexture, uniforms: &spriteUniforms)
        }

        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        // Textures are transient; drop them with the frame so a long take does
        // not keep every decoded frame alive on the GPU.
        CVMetalTextureCacheFlush(textureCache, 0)
        if commandBuffer.status != .completed {
            NSLog("[FrameRec] GPU frame failed: %@", String(describing: commandBuffer.error))
            return false
        }
        return true
    }

    // MARK: - Helpers

    private func texture(
        from pixelBuffer: CVPixelBuffer,
        cache: CVMetalTextureCache,
        width: Int,
        height: Int
    ) -> MTLTexture? {
        var reference: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            nil, cache, pixelBuffer, nil, .bgra8Unorm, width, height, 0, &reference
        )
        guard let reference else { return nil }
        return CVMetalTextureGetTexture(reference)
    }

    private func drawQuad(
        encoder: MTLRenderCommandEncoder,
        pipeline: MTLRenderPipelineState,
        texture: MTLTexture?,
        uniforms: inout QuadUniforms
    ) {
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<QuadUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<QuadUniforms>.stride, index: 0)
        if let texture {
            encoder.setFragmentTexture(texture, index: 0)
        }
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private static func makePipeline(
        device: MTLDevice,
        library: MTLLibrary,
        fragment: String
    ) throws -> MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "quad_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: fragment)
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = .bgra8Unorm
        attachment.isBlendingEnabled = true
        attachment.rgbBlendOperation = .add
        attachment.alphaBlendOperation = .add
        // Premultiplied alpha: Core Graphics output and our ring shader both
        // deliver premultiplied colour.
        attachment.sourceRGBBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    /// Draws the macOS-style arrow once at 3× and uploads it. Regenerating this
    /// per frame would be silly; a pointer does not change shape.
    private static func makeCursorTexture(device: MTLDevice) -> MTLTexture? {
        let scale: CGFloat = 3
        let width = Int(13 * scale)
        let height = Int(19 * scale)
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }

        context.clear(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        context.scaleBy(x: scale, y: scale)

        let path = CGMutablePath()
        // Coordinates are y-up: the tip sits at the top-left.
        path.move(to: CGPoint(x: 0.5, y: 18.5))
        path.addLine(to: CGPoint(x: 0.5, y: 1.5))
        path.addLine(to: CGPoint(x: 5.0, y: 6.0))
        path.addLine(to: CGPoint(x: 8.0, y: 0.5))
        path.addLine(to: CGPoint(x: 10.4, y: 1.6))
        path.addLine(to: CGPoint(x: 7.4, y: 7.1))
        path.addLine(to: CGPoint(x: 12.6, y: 7.1))
        path.closeSubpath()

        context.addPath(path)
        context.setLineJoin(.round)
        context.setLineWidth(1.1)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.9))
        context.drawPath(using: .fillStroke)

        guard let image = context.makeImage() else { return nil }
        let loader = MTKTextureLoader(device: device)
        return try? loader.newTexture(cgImage: image, options: [
            .SRGB: false,
            .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
            .textureStorageMode: NSNumber(value: MTLStorageMode.private.rawValue)
        ])
    }

    // MARK: - Shaders

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct QuadUniforms {
        float4 rect;
        float4 color;
        float4 params;
        float4 viewport;
    };

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex VertexOut quad_vertex(uint vid [[vertex_id]], constant QuadUniforms &u [[buffer(0)]]) {
        float2 corners[4] = {
            float2(0.0, 0.0),
            float2(1.0, 0.0),
            float2(0.0, 1.0),
            float2(1.0, 1.0)
        };
        float2 corner = corners[vid];
        float2 pos = u.rect.xy + corner * u.rect.zw;
        float2 ndc = float2(
            pos.x / u.viewport.x * 2.0 - 1.0,
            1.0 - pos.y / u.viewport.y * 2.0
        );
        VertexOut out;
        out.position = float4(ndc, 0.0, 1.0);
        out.uv = corner;
        return out;
    }

    fragment float4 textured_fragment(
        VertexOut in [[stage_in]],
        texture2d<float> tex [[texture(0)]],
        constant QuadUniforms &u [[buffer(0)]]
    ) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float4 color = tex.sample(s, in.uv);

        float radius = u.params.x;
        if (radius > 0.5) {
            float2 p = in.uv * u.rect.zw;
            float2 halfSize = u.rect.zw * 0.5;
            float2 d = abs(p - halfSize) - (halfSize - float2(radius));
            float dist = length(max(d, float2(0.0))) + min(max(d.x, d.y), 0.0) - radius;
            float mask = 1.0 - smoothstep(-1.0, 1.0, dist);
            color.a *= mask;
            color.rgb *= mask;
        }

        color *= u.color;
        color *= u.params.y;
        return color;
    }

    fragment float4 ring_fragment(
        VertexOut in [[stage_in]],
        constant QuadUniforms &u [[buffer(0)]]
    ) {
        float2 p = (in.uv - 0.5) * 2.0;
        float r = length(p);
        float outer = 1.0 - smoothstep(0.72, 0.98, r);
        float inner = smoothstep(0.44, 0.62, r);
        float alpha = outer * inner * u.params.y;
        return float4(u.color.rgb * alpha, alpha);
    }
    """
}
