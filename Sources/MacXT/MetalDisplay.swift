import MetalKit
import SwiftUI

@MainActor
final class MetalDisplay: NSObject, MTKViewDelegate {
    let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState
    private let texture: any MTLTexture

    init(device: any MTLDevice) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw DisplayError.resource("command queue") }
        self.queue = queue
        let library = try device.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        struct Vertex { float4 position [[position]]; float2 uv; };
        vertex Vertex screenVertex(uint id [[vertex_id]]) {
            const float2 positions[] = {float2(-1,-1), float2(3,-1), float2(-1,3)};
            float2 p = positions[id];
            return {float4(p,0,1), float2((p.x+1)*0.5, (1-p.y)*0.5)};
        }
        fragment float4 screenFragment(Vertex in [[stage_in]], texture2d<float> image [[texture(0)]]) {
            constexpr sampler nearest(coord::normalized, address::clamp_to_edge, filter::nearest);
            return image.sample(nearest, in.uv);
        }
        """, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "screenVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "screenFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        let image = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
            width: NeXTBus.videoWidth, height: NeXTBus.videoHeight, mipmapped: false)
        image.storageMode = .shared
        image.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: image) else { throw DisplayError.resource("framebuffer texture") }
        self.texture = texture
        super.init()
        upload([UInt8](repeating: 255, count: NeXTBus.videoWidth * NeXTBus.videoHeight * 4))
    }

    func upload(_ pixels: [UInt8]) {
        precondition(pixels.count == NeXTBus.videoWidth * NeXTBus.videoHeight * 4)
        pixels.withUnsafeBytes { bytes in
            texture.replace(region: MTLRegionMake2D(0, 0, texture.width, texture.height),
                mipmapLevel: 0, withBytes: bytes.baseAddress!, bytesPerRow: texture.width * 4)
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let pass = view.currentRenderPassDescriptor else { return }
        do {
            let command = try encode(pass: pass, width: drawable.texture.width, height: drawable.texture.height)
            command.present(drawable)
            command.commit()
            // Keep the shared upload texture out of use before the next frame replaces it.
            command.waitUntilCompleted()
        } catch {
            view.isPaused = true
        }
    }

    private func encode(pass: MTLRenderPassDescriptor, width: Int, height: Int) throws -> any MTLCommandBuffer {
        guard let command = queue.makeCommandBuffer(), let encoder = command.makeRenderCommandEncoder(descriptor: pass)
        else { throw DisplayError.resource("render encoder") }
        let scale = min(Double(width) / Double(texture.width), Double(height) / Double(texture.height))
        let w = Double(texture.width) * scale
        let h = Double(texture.height) * scale
        encoder.setViewport(MTLViewport(originX: (Double(width) - w) / 2, originY: (Double(height) - h) / 2,
            width: w, height: h, znear: 0, zfar: 1))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return command
    }

    /// Uses the same render pipeline as the window; permits GPU checks without a visible desktop.
    func renderOffscreen(width: Int, height: Int) throws -> [UInt8] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
            width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .renderTarget
        guard let output = device.makeTexture(descriptor: descriptor) else { throw DisplayError.resource("test render target") }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = output
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        let command = try encode(pass: pass, width: width, height: height)
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { bytes in
            output.getBytes(bytes.baseAddress!, bytesPerRow: width * 4,
                from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        return pixels
    }
}

enum DisplayError: Error {
    case resource(String)
}

struct MetalScreen: NSViewRepresentable {
    let renderer: MetalDisplay
    let pixels: [UInt8]

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColorMake(0, 0, 0, 1)
        view.delegate = renderer
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        renderer.upload(pixels)
        view.setNeedsDisplay(view.bounds)
    }
}
