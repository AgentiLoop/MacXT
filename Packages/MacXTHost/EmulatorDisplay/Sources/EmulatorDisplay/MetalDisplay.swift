// The guest's picture in a window: drawing it with Metal, and when. From CLEANROOM_II.md,
// sections 4.2 to 4.4.
// Manual: none; Mac-side drawing through Metal, no hardware modelled.
import AppKit
import MetalKit
import os

public enum DisplayError: Error { case resource(String) }

@MainActor
open class MetalDisplay: NSObject, MTKViewDelegate {
    public let device: any MTLDevice
    public var onRefresh: (() -> Void)?
    public private(set) var failure: String?
    public private(set) var hasUnshownPicture = true { didSet { if hasUnshownPicture { wake() } } }
    public var stages: DrawingStages { gate.adding(to: counters) }

    private let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState
    private let picture: PictureMemory
    private let gate = FrameGate()
    private var counters = DrawingStages()

    /// The view whose drawing rests while the picture stands still; nil: it draws at every refresh.
    public weak var restingView: MTKView? { didSet { wake() } }
    /// So long after the last change the display is looked at no more: three of the guest's frames, so that
    /// it draws on while something moves.
    static let restAfter = 0.05
    private var stillSince: Double?
    /// Whether drawing rests, for whoever has something new to tell on another thread.
    public nonisolated let isResting = OSAllocatedUnfairLock(initialState: false)

    /// The guest's formats are taken apart here, so that the processor never converts a pixel. Each
    /// has one load for a pixel. (`uchar4` is a load of four bytes; every rgba row begins on one.)
    private static let shaders = """
    #include <metal_stdlib>
    using namespace metal;
    struct Raster { float4 position [[position]]; float2 uv; };
    struct Picture { uint width, height, row, format; };
    vertex Raster screenVertex(uint index [[vertex_id]]) {
        const float2 positions[4] = {float2(-1,1), float2(-1,-1), float2(1,1), float2(1,-1)};
        const float2 coordinates[4] = {float2(0,0), float2(0,1), float2(1,0), float2(1,1)};
        return {float4(positions[index],0,1), coordinates[index]};
    }
    fragment float4 screenFragment(Raster in [[stage_in]], device const uchar *bytes [[buffer(0)]], constant Picture &picture [[buffer(1)]]) {
        uint x = min(uint(in.uv.x * picture.width), picture.width - 1);
        uint y = min(uint(in.uv.y * picture.height), picture.height - 1);
        device const uchar *row = bytes + y * picture.row;
        switch (picture.format) {
        case 3: {
            uint level = row[x / 4] >> ((3 - x % 4) * 2) & 3;
            return float4(float3(float(3 - level) / 3.0), 1);
        }
        case 2: {
            uint2 pair = uint2(((device const uchar2 *)row)[x]);
            return float4(pair.x >> 4, pair.x & 15, pair.y >> 4, 15) / 15.0;
        }
        default: {
            float4 pixel = float4(((device const uchar4 *)row)[x]);
            return float4(pixel.rgb, picture.format == 1 ? 255.0 : pixel.a) / 255.0;
        }
        }
    }
    """

    public init(device: any MTLDevice, width: Int, height: Int) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw DisplayError.resource("command queue") }
        self.queue = queue
        let library = try device.makeLibrary(source: Self.shaders, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "screenVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "screenFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        guard let picture = PictureMemory(device: device, width: width, height: height) else {
            throw DisplayError.resource("framebuffer texture")
        }
        self.picture = picture
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(screenChanged), name: NSWorkspace.screensDidWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func screenChanged() { hasUnshownPicture = true }

    // MARK: The picture

    public func upload(_ pixels: [UInt8], width: Int, height: Int) {
        guard width > 0, width <= pixels.count / 4 else { return }
        upload(pixels, format: .rgba, width: width, height: height, rowBytes: width * 4)
    }

    public func upload(_ bytes: [UInt8], format: PictureFormat, width: Int, height: Int, rowBytes: Int) {
        guard let layout = PictureLayout(format, width: width, height: height, stride: rowBytes, byteCount: bytes.count),
              bytes.withUnsafeBytes({ picture.take($0, layout) }) else { return }
        hasUnshownPicture = true
    }

    // MARK: Rest

    /// Something is new, or may be. The next frame is drawn at the display's next refresh.
    public func wake() {
        stillSince = nil
        guard isResting.withLock({ let was = $0; $0 = false; return was }) else { return }
        restingView?.isPaused = false
    }

    /// Nothing was new at this refresh.
    private func rest(_ view: MTKView, now: Double) {
        guard view === restingView else { return }
        let since = stillSince ?? now
        stillSince = since
        guard now - since >= Self.restAfter else { return }
        isResting.withLock { $0 = true }
        view.isPaused = true
        // What came in just before that was not told of.
        onRefresh?()
    }

    // MARK: Drawing

    /// A frame of the picture as it is now, in the middle of a target of this size, as large as
    /// its shape lets it be. It is not committed yet.
    func frame(in pass: MTLRenderPassDescriptor, width: Int, height: Int) throws -> any MTLCommandBuffer {
        guard let command = queue.makeCommandBuffer() else { throw DisplayError.resource("command buffer") }
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw DisplayError.resource("render encoder") }
        let layout = picture.layout
        let scale = min(Double(width) / Double(layout.width), Double(height) / Double(layout.height))
        let w = Double(layout.width) * scale, h = Double(layout.height) * scale
        encoder.setViewport(MTLViewport(originX: (Double(width) - w) / 2, originY: (Double(height) - h) / 2, width: w, height: h, znear: 0, zfar: 1))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBuffer(picture.buffer, offset: 0, index: 0)
        var facts = SIMD4(UInt32(layout.width), UInt32(layout.height), UInt32(layout.row), layout.format.rawValue)
        encoder.setFragmentBytes(&facts, length: MemoryLayout.size(ofValue: facts), index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        picture.isRead(by: command)
        return command
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { hasUnshownPicture = true }

    public func draw(in view: MTKView) {
        counters.draws += 1
        guard gate.isOpen(now: ProcessInfo.processInfo.systemUptime) else { counters.gateClosed += 1; return }
        onRefresh?()
        let now = ProcessInfo.processInfo.systemUptime
        guard hasUnshownPicture else { return rest(view, now: now) }
        stillSince = nil
        guard let drawable = view.currentDrawable else {
            counters.noDrawable += 1
            let after = ProcessInfo.processInfo.systemUptime
            if after - now > 0.5 { gate.starved(now: after) }
            return
        }
        guard let pass = view.currentRenderPassDescriptor else { counters.noPass += 1; return }
        do {
            let command = try frame(in: pass, width: drawable.texture.width, height: drawable.texture.height)
            command.present(drawable)
            let number = gate.committed(now: now)
            command.addCompletedHandler { [gate] in gate.completed(number, error: $0.error.map { String(describing: $0) }) }
            command.commit()
            counters.committed += 1
            hasUnshownPicture = false
            failure = nil
        } catch {
            counters.failed += 1
            failure = String(describing: error)
        }
    }

    public func renderOffscreen(width: Int, height: Int) throws -> [UInt8] {
        let (target, pass) = try offscreenTarget(width: width, height: height)
        let command = try frame(in: pass, width: width, height: height)
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        return Self.bytes(of: target)
    }

    /// A target whose bytes can be read, and the pass that makes it black before drawing.
    func offscreenTarget(width: Int, height: Int) throws -> (any MTLTexture, MTLRenderPassDescriptor) {
        guard width > 0, height > 0 else { throw DisplayError.resource("test render target") }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .renderTarget
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw DisplayError.resource("test render target") }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        return (texture, pass)
    }

    static func bytes(of texture: any MTLTexture) -> [UInt8] {
        let row = texture.width * 4
        var result = [UInt8](repeating: 0, count: row * texture.height)
        result.withUnsafeMutableBytes { texture.getBytes($0.baseAddress!, bytesPerRow: row, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0) }
        return result
    }
}
