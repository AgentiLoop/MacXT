import MetalKit
import AppKit

@MainActor
open class MetalDisplay: NSObject, MTKViewDelegate {
    public let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState
    private var texture: any MTLTexture

    public init(device: any MTLDevice, width: Int, height: Int) throws {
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
        guard let texture = Self.texture(width: width, height: height, device: device) else { throw DisplayError.resource("framebuffer texture") }
        self.texture = texture
        super.init()
        upload([UInt8](repeating: 255, count: width * height * 4), width: width, height: height)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displaysChanged),
            name: NSWorkspace.screensDidWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(displaysChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    private static func texture(width: Int, height: Int, device: any MTLDevice) -> (any MTLTexture)? {
        let image = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
            width: width, height: height, mipmapped: false)
        image.storageMode = .shared
        image.usage = .shaderRead
        return device.makeTexture(descriptor: image)
    }

    /// Called at every display refresh before the picture is drawn, to `upload` a new one.
    public var onRefresh: (() -> Void)?
    private var needsRedraw = true
    // Closed while a frame is on the GPU. The texture is replaced only while it is open.
    private let gate = FrameGate()
    /// Why the last frame could not be drawn; nil once one was.
    public private(set) var failure: String?
    private var counted = DrawingStages()
    /// How often each step of drawing was taken, with what Metal reported of the frames.
    public var stages: DrawingStages { gate.adding(to: counted) }
    /// True while a picture was handed over that no frame has shown yet.
    public var hasUnshownPicture: Bool { needsRedraw }

    /// Shows the RGBA picture of a screen of the given size.
    public func upload(_ pixels: [UInt8], width: Int, height: Int) {
        precondition(pixels.count == width * height * 4)
        if texture.width != width || texture.height != height {
            // The frame on the GPU, if any, keeps the old texture until it is done.
            guard let texture = Self.texture(width: width, height: height, device: device) else { return }
            self.texture = texture
        }
        pixels.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return }
            texture.replace(region: MTLRegionMake2D(0, 0, texture.width, texture.height),
                mipmapLevel: 0, withBytes: baseAddress, bytesPerRow: texture.width * 4)
        }
        needsRedraw = true
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { needsRedraw = true }

    // What a display shows after it was off or was changed need not be the last picture.
    @objc private func displaysChanged(_ notification: Notification) { needsRedraw = true }

    /// Runs at the display's refresh rate and presents on its vertical sync, but only a
    /// picture that changed. It never waits for the GPU: while the last frame is still
    /// being drawn the refresh is skipped and the picture goes out at the next one.
    /// A frame that cannot be drawn is tried again at the next refresh.
    public func draw(in view: MTKView) {
        counted.draws += 1
        guard gate.isOpen(now: ProcessInfo.processInfo.systemUptime) else { counted.gateClosed += 1; return }
        onRefresh?()
        guard needsRedraw else { return }
        let asked = ProcessInfo.processInfo.systemUptime
        guard let drawable = view.currentDrawable else {
            counted.noDrawable += 1
            // With all of its drawables in use the layer waits a second for one.
            let now = ProcessInfo.processInfo.systemUptime
            if now - asked > 0.5 { gate.starved(now: now) }
            return
        }
        guard let pass = view.currentRenderPassDescriptor else { counted.noPass += 1; return }
        do {
            let command = try encode(pass: pass, width: drawable.texture.width, height: drawable.texture.height)
            command.present(drawable)
            command.addCompletedHandler(Self.completing(gate.committed(now: asked), gate))
            command.commit()
            counted.committed += 1
            needsRedraw = false
            failure = nil
        } catch {
            counted.failed += 1
            failure = String(describing: error)
        }
    }

    /// Metal calls the handler on its own thread, so it must not be bound to the main actor.
    private nonisolated static func completing(_ frame: Int, _ gate: FrameGate) -> MTLCommandBufferHandler {
        { command in gate.completed(frame, error: command.error.map { String(describing: $0) }) }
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
    public func renderOffscreen(width: Int, height: Int) throws -> [UInt8] {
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
        try pixels.withUnsafeMutableBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { throw DisplayError.resource("test pixel buffer") }
            output.getBytes(baseAddress, bytesPerRow: width * 4,
                from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        return pixels
    }
}

public enum DisplayError: Error {
    case resource(String)
}

/// Says whether the next frame may be drawn: not while the last one is on the GPU. Metal
/// reports the end of a frame on a thread of its own. A frame whose end is not reported
/// within a second is no longer waited for, so that it cannot keep every later picture
/// from being shown.
public final class FrameGate: @unchecked Sendable {
    public init() {}
    private let lock = NSLock()
    // The number of the last frame committed, the last one no longer waited for, and how
    // many are waited for.
    private var frame = 0
    private var forgotten = 0
    private var waiting = 0
    private var since = 0.0
    private var closedUntil = 0.0
    private var holdOff = 1.0
    private var stalled = 0
    private var finished = 0
    private var errors = 0
    private var lastError: String?

    /// How many frames were given up waiting for.
    public var stalledFrames: Int { lock.withLock { stalled } }

    /// `stages` with what happened to the frames that were committed.
    public func adding(to stages: DrawingStages) -> DrawingStages {
        lock.withLock {
            var stages = stages
            stages.finished = finished
            stages.errors = errors
            stages.givenUp = stalled
            stages.lastError = lastError
            return stages
        }
    }

    public func isOpen(now: Double) -> Bool {
        lock.withLock {
            if now < closedUntil { return false }
            if waiting == 0 { return true }
            if now - since < 1 { return false }
            stalled += waiting
            forgotten = frame
            waiting = 0
            return true
        }
    }

    /// A frame went to the GPU; the result is its number for `completed`.
    public func committed(now: Double) -> Int {
        lock.withLock {
            frame += 1
            waiting += 1
            since = now
            return frame
        }
    }

    /// Metal reported frame `number` finished, with `error` if it could not be shown.
    public func completed(_ number: Int, error: String? = nil) {
        lock.withLock {
            if number > forgotten { waiting -= 1 }
            holdOff = 1
            finished += 1
            if let error { errors += 1; lastError = error }
        }
    }

    /// The layer had no drawable to give within its second: frames given up for still
    /// hold them all. Asking again blocks the main thread as long, so the gate stays
    /// closed for a while, longer each time (32 seconds at most) until a frame ends.
    public func starved(now: Double) {
        lock.withLock {
            closedUntil = now + holdOff
            holdOff = min(holdOff * 2, 32)
        }
    }
}

/// How often each step of drawing a frame was taken (`MetalDisplay.draw`). In a report of
/// a picture that stands still, the step that no longer counts up is where drawing stops.
public struct DrawingStages: Equatable, Sendable {
    public init(draws: Int = 0, gateClosed: Int = 0, noDrawable: Int = 0, noPass: Int = 0,
                failed: Int = 0, committed: Int = 0, finished: Int = 0, errors: Int = 0,
                givenUp: Int = 0, lastError: String? = nil) {
        self.draws = draws; self.gateClosed = gateClosed; self.noDrawable = noDrawable
        self.noPass = noPass; self.failed = failed; self.committed = committed
        self.finished = finished; self.errors = errors; self.givenUp = givenUp; self.lastError = lastError
    }
    public var draws = 0
    public var gateClosed = 0
    public var noDrawable = 0
    public var noPass = 0
    public var failed = 0
    public var committed = 0
    // Counted by `FrameGate`: frames Metal reported finished, those of them with an
    // error, and frames no longer waited for.
    public var finished = 0
    public var errors = 0
    public var givenUp = 0
    public var lastError: String?

    public var description: String {
        "draw called \(draws) | last frame still out \(gateClosed) | no drawable \(noDrawable) | no render pass \(noPass)"
            + " | setup failed \(failed) | committed \(committed) | finished \(finished) | finished with an error \(errors)"
            + " | given up \(givenUp)" + (lastError.map { " | last error: \($0)" } ?? "")
    }
}

