import AppKit
import MetalKit

public enum DisplayError: Error {
    case resource(String)
}

/// Counters for every way one display refresh can end.
public struct DrawingStages: Equatable, Sendable {
    public var draws: Int
    public var gateClosed: Int
    public var noDrawable: Int
    public var noPass: Int
    public var failed: Int
    public var committed: Int
    public var finished: Int
    public var errors: Int
    public var givenUp: Int
    public var lastError: String?

    public init(draws: Int = 0, gateClosed: Int = 0, noDrawable: Int = 0, noPass: Int = 0, failed: Int = 0,
                committed: Int = 0, finished: Int = 0, errors: Int = 0, givenUp: Int = 0, lastError: String? = nil) {
        (self.draws, self.gateClosed, self.noDrawable, self.noPass, self.failed) = (draws, gateClosed, noDrawable, noPass, failed)
        (self.committed, self.finished, self.errors, self.givenUp) = (committed, finished, errors, givenUp)
        self.lastError = lastError
    }

    public var description: String {
        let parts: [(String, Int)] = [
            ("draw called", draws), ("last frame still out", gateClosed), ("no drawable", noDrawable),
            ("no render pass", noPass), ("setup failed", failed), ("committed", committed),
            ("finished", finished), ("finished with an error", errors), ("given up", givenUp),
        ]
        let text = parts.map { "\($0.0) \($0.1)" }.joined(separator: " | ")
        return lastError.map { text + " | last error: " + $0 } ?? text
    }
}

/// Keeps at most one frame's worth of work queued on the GPU, gives up on frames that never
/// come back, and backs off when the layer runs out of drawables.
public final class FrameGate: @unchecked Sendable {
    private struct Ledger {
        var latest = 0
        var abandonedThrough = 0
        var outstanding = 0
        var lastCommit = 0.0
        var shutUntil = 0.0
        var backoff = 1.0
        var abandoned = 0
        var done = 0
        var failures = 0
        var lastError: String?
    }

    private static let frameTimeout = 1.0
    private static let longestBackoff = 32.0

    private let lock = NSLock()
    private var ledger = Ledger()

    public init() {}

    private func access<T>(_ body: (inout Ledger) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&ledger)
    }

    public var stalledFrames: Int { access { $0.abandoned } }

    public func adding(to stages: DrawingStages) -> DrawingStages {
        access { l in
            var merged = stages
            merged.finished = l.done
            merged.errors = l.failures
            merged.givenUp = l.abandoned
            merged.lastError = l.lastError
            return merged
        }
    }

    public func isOpen(now: Double) -> Bool {
        access { l in
            if now < l.shutUntil { return false }
            if l.outstanding == 0 { return true }
            if now - l.lastCommit < Self.frameTimeout { return false }
            l.abandoned += l.outstanding
            l.abandonedThrough = l.latest
            l.outstanding = 0
            return true
        }
    }

    public func committed(now: Double) -> Int {
        access { l in
            l.latest += 1
            l.outstanding += 1
            l.lastCommit = now
            return l.latest
        }
    }

    public func completed(_ number: Int, error: String? = nil) {
        access { l in
            if number > l.abandonedThrough { l.outstanding -= 1 }
            l.backoff = 1
            l.done += 1
            if let error {
                l.failures += 1
                l.lastError = error
            }
        }
    }

    public func starved(now: Double) {
        access { l in
            l.shutUntil = now + l.backoff
            l.backoff = min(l.backoff * 2, Self.longestBackoff)
        }
    }
}

/// How the bytes of a picture handed to the display stand for its pixels. Only `rgba` is
/// ready to show; the others are a guest's video memory as it lies, and the GPU turns them
/// into colours while it draws.
public enum PictureFormat: UInt32, Sendable {
    /// Four bytes a pixel: red, green, blue, alpha.
    case rgba
    /// Four bytes a pixel: red, green, blue and a byte that is not looked at. Always opaque.
    case rgbx
    /// Two bytes a pixel, the first RRRRGGGG and the second BBBBxxxx; a nibble n is the
    /// level n × 17. Always opaque.
    case rgb444
    /// Two bits a pixel, four pixels a byte from its top bits down; level n is the shade
    /// 255 − n × 85, so 0 is white. Always opaque.
    case gray2

    /// Bytes in one texel of the texture that carries this format, and pixels in it.
    var texelBytes: Int { [4, 4, 2, 1][Int(rawValue)] }
    var texelPixels: Int { self == .gray2 ? 4 : 1 }

    var textureFormat: MTLPixelFormat {
        switch self {
        case .rgba, .rgbx: .rgba8Unorm
        case .rgb444: .rg8Unorm
        case .gray2: .r8Unorm
        }
    }

    /// Bytes a row of `width` pixels takes, without any gap after it.
    public func rowBytes(width: Int) -> Int { (width + texelPixels - 1) / texelPixels * texelBytes }
}

/// Presents the guest's picture in an MTKView, aspect-fit, with nearest-pixel sampling.
@MainActor
open class MetalDisplay: NSObject, MTKViewDelegate {
    public let device: any MTLDevice
    public var onRefresh: (() -> Void)?
    public private(set) var failure: String?
    public private(set) var hasUnshownPicture = true

    public var stages: DrawingStages { gate.adding(to: tally) }

    private let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState
    private var picture: any MTLTexture
    /// What the texture holds: its format, and its size in pixels (a texel may hold several).
    private var shape = Shape(kind: PictureFormat.rgba.rawValue, width: 0, height: 0)
    private var tally = DrawingStages()
    private let gate = FrameGate()
    nonisolated(unsafe) private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    /// As the fragment function reads it.
    private struct Shape {
        var kind: UInt32
        var width: UInt32
        var height: UInt32
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Corner { float4 at [[position]]; float2 uv; };
    struct Shape { uint kind; uint width; uint height; };

    vertex Corner screenVertex(uint id [[vertex_id]]) {
        float2 p = float2(id == 1 ? 3.0 : -1.0, id == 2 ? 3.0 : -1.0);
        Corner c;
        c.at = float4(p, 0.0, 1.0);
        c.uv = float2(p.x + 1.0, 1.0 - p.y) * 0.5;
        return c;
    }

    static uint byteOf(float part) { return uint(part * 255.0 + 0.5); }

    fragment float4 screenFragment(Corner c [[stage_in]], texture2d<float> image [[texture(0)]],
                                   constant Shape &shape [[buffer(0)]]) {
        constexpr sampler pixels(coord::normalized, address::clamp_to_edge, filter::nearest);
        if (shape.kind == 0) { return image.sample(pixels, c.uv); }
        if (shape.kind == 1) { return float4(image.sample(pixels, c.uv).rgb, 1.0); }

        // Video memory as the guest wrote it: find the pixel, then take its bits apart.
        uint x = min(uint(c.uv.x * float(shape.width)), shape.width - 1);
        uint y = min(uint(c.uv.y * float(shape.height)), shape.height - 1);
        if (shape.kind == 2) {
            float4 pair = image.read(uint2(x, y));
            uint high = byteOf(pair.r), low = byteOf(pair.g);
            return float4(float3(float(high >> 4), float(high & 15), float(low >> 4)) * 17.0 / 255.0, 1.0);
        }
        uint four = byteOf(image.read(uint2(x >> 2, y)).r);
        uint level = (four >> (6 - (x & 3) * 2)) & 3;
        float shade = float(255 - level * 85) / 255.0;
        return float4(shade, shade, shade, 1.0);
    }
    """

    public init(device: any MTLDevice, width: Int, height: Int) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw DisplayError.resource("command queue") }
        self.queue = queue

        let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
        let description = MTLRenderPipelineDescriptor()
        description.vertexFunction = library.makeFunction(name: "screenVertex")
        description.fragmentFunction = library.makeFunction(name: "screenFragment")
        description.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try device.makeRenderPipelineState(descriptor: description)

        guard let texture = Self.pictureTexture(on: device, format: .rgba, width: width, height: height) else {
            throw DisplayError.resource("framebuffer texture")
        }
        picture = texture
        shape = Shape(kind: PictureFormat.rgba.rawValue, width: UInt32(width), height: UInt32(height))
        super.init()

        upload([UInt8](repeating: 0, count: width * height * 4), format: .rgbx, width: width, height: height, rowBytes: width * 4)
        watch(NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidWakeNotification)
        watch(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification)
    }

    deinit {
        for (center, token) in observers { center.removeObserver(token) }
    }

    private func watch(_ center: NotificationCenter, _ name: Notification.Name) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hasUnshownPicture = true }
        }
        observers.append((center, token))
    }

    private static func pictureTexture(on device: any MTLDevice, format: PictureFormat,
                                       width: Int, height: Int) -> (any MTLTexture)? {
        let texels = (width + format.texelPixels - 1) / format.texelPixels
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format.textureFormat, width: texels,
                                                            height: height, mipmapped: false)
        spec.storageMode = .shared
        spec.usage = .shaderRead
        return device.makeTexture(descriptor: spec)
    }

    public func upload(_ pixels: [UInt8], width: Int, height: Int) {
        guard width > 0, width <= pixels.count / 4 else { return }
        upload(pixels, format: .rgba, width: width, height: height, rowBytes: width * 4)
    }

    /// Takes a picture of `width` × `height` pixels whose rows begin `rowBytes` apart in
    /// `bytes`. The last row need not be followed by the gap the others have. Bytes that do
    /// not reach the end of the last row leave the picture as it was.
    public func upload(_ bytes: [UInt8], format: PictureFormat, width: Int, height: Int, rowBytes: Int) {
        guard width > 0, height > 0, rowBytes > 0,
              width <= Int(UInt32.max), height <= Int(UInt32.max) else { return }
        let texels = width / format.texelPixels + (width % format.texelPixels == 0 ? 0 : 1)
        guard texels <= bytes.count / format.texelBytes else { return }
        let row = texels * format.texelBytes
        guard rowBytes >= row, height - 1 <= (bytes.count - row) / rowBytes else { return }
        if picture.pixelFormat != format.textureFormat || picture.width != texels || picture.height != height {
            guard let resized = Self.pictureTexture(on: device, format: format, width: width, height: height) else { return }
            picture = resized
        }
        shape = Shape(kind: format.rawValue, width: UInt32(width), height: UInt32(height))
        hasUnshownPicture = true
        bytes.withUnsafeBytes {
            guard let base = $0.baseAddress else { return }
            // Whole rows with their gaps in one go; a last row that stops short of its gap by itself.
            let whole = height <= $0.count / rowBytes ? height : height - 1
            if whole > 0 {
                picture.replace(region: MTLRegionMake2D(0, 0, texels, whole), mipmapLevel: 0,
                                withBytes: base, bytesPerRow: rowBytes)
            }
            if whole < height {
                picture.replace(region: MTLRegionMake2D(0, whole, texels, 1), mipmapLevel: 0,
                                withBytes: base + whole * rowBytes, bytesPerRow: row)
            }
        }
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        hasUnshownPicture = true
    }

    public func draw(in view: MTKView) {
        tally.draws += 1
        guard gate.isOpen(now: Self.clock()) else {
            tally.gateClosed += 1
            return
        }
        onRefresh?()
        guard hasUnshownPicture else { return }

        let asked = Self.clock()
        guard let drawable = view.currentDrawable else {
            tally.noDrawable += 1
            let now = Self.clock()
            if now - asked > 0.5 { gate.starved(now: now) }
            return
        }
        guard let pass = view.currentRenderPassDescriptor else {
            tally.noPass += 1
            return
        }
        do {
            let size = drawable.texture
            let buffer = try encode(into: pass, width: size.width, height: size.height)
            buffer.present(drawable)
            let number = gate.committed(now: asked)
            let gate = self.gate
            buffer.addCompletedHandler { done in
                gate.completed(number, error: done.error.map { "\($0)" })
            }
            buffer.commit()
            tally.committed += 1
            hasUnshownPicture = false
            failure = nil
        } catch {
            tally.failed += 1
            failure = "\(error)"
        }
    }

    public func renderOffscreen(width: Int, height: Int) throws -> [UInt8] {
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        spec.storageMode = .shared
        spec.usage = .renderTarget
        guard let target = device.makeTexture(descriptor: spec) else { throw DisplayError.resource("test render target") }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        pass.colorAttachments[0].storeAction = .store

        let buffer = try encode(into: pass, width: width, height: height)
        buffer.commit()
        buffer.waitUntilCompleted()
        if let error = buffer.error { throw error }

        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes {
            guard let base = $0.baseAddress else { return }
            target.getBytes(base, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        return bytes
    }

    /// Records one aspect-fit draw of the picture; never waits for the GPU.
    private func encode(into pass: MTLRenderPassDescriptor, width: Int, height: Int) throws -> any MTLCommandBuffer {
        guard let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else {
            throw DisplayError.resource("render encoder")
        }
        let source = (w: Double(shape.width), h: Double(shape.height))
        let target = (w: Double(width), h: Double(height))
        let scale = min(target.w / source.w, target.h / source.h)
        let fitted = (w: source.w * scale, h: source.h * scale)
        encoder.setViewport(MTLViewport(originX: (target.w - fitted.w) / 2, originY: (target.h - fitted.h) / 2,
                                        width: fitted.w, height: fitted.h, znear: 0, zfar: 1))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(picture, index: 0)
        var shape = shape
        encoder.setFragmentBytes(&shape, length: MemoryLayout<Shape>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return buffer
    }

    private static func clock() -> Double { ProcessInfo.processInfo.systemUptime }
}
