// Metal presentation and frame gating from CLEANROOM_II.md, sections 4.1–4.6.
// Manual: none; Mac-side drawing through Metal, no hardware modelled.
import AppKit
import MetalKit

public enum DisplayError: Error { case resource(String) }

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
        self.draws = draws; self.gateClosed = gateClosed; self.noDrawable = noDrawable; self.noPass = noPass
        self.failed = failed; self.committed = committed; self.finished = finished; self.errors = errors
        self.givenUp = givenUp; self.lastError = lastError
    }
    public var description: String {
        let values = [draws, gateClosed, noDrawable, noPass, failed, committed, finished, errors, givenUp]
        let labels = ["draw called", "last frame still out", "no drawable", "no render pass", "setup failed", "committed", "finished", "finished with an error", "given up"]
        return zip(labels, values).map { "\($0) \($1)" }.joined(separator: " | ") + (lastError.map { " | last error: " + $0 } ?? "")
    }
}

public final class FrameGate: @unchecked Sendable {
    private let lock = NSLock()
    private var newest = 0
    private var abandoned = 0
    private var outstanding = 0
    private var committedAt = 0.0
    private var closedUntil = 0.0
    private var backoff = 1.0
    private var totals = DrawingStages()
    public init() {}
    public var stalledFrames: Int {
        lock.lock(); defer { lock.unlock() }
        return totals.givenUp
    }
    public func adding(to stages: DrawingStages) -> DrawingStages {
        lock.lock(); defer { lock.unlock() }
        var result = stages
        result.finished = totals.finished
        result.errors = totals.errors
        result.givenUp = totals.givenUp
        result.lastError = totals.lastError
        return result
    }
    /// No frame committed to the GPU is still unfinished.
    public var isIdle: Bool {
        lock.lock(); defer { lock.unlock() }
        return outstanding == 0
    }
    public func isOpen(now: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard now >= closedUntil else { return false }
        if outstanding == 0 { return true }
        guard now - committedAt >= 1 else { return false }
        totals.givenUp += outstanding
        outstanding = 0
        abandoned = newest
        return true
    }
    public func committed(now: Double) -> Int {
        lock.lock(); defer { lock.unlock() }
        newest += 1
        outstanding += 1
        committedAt = now
        return newest
    }
    public func completed(_ number: Int, error: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        if number > abandoned { outstanding -= 1 }
        backoff = 1
        totals.finished += 1
        if let error { totals.errors += 1; totals.lastError = error }
    }
    public func starved(now: Double) {
        lock.lock(); defer { lock.unlock() }
        closedUntil = now + backoff
        backoff = min(32, backoff * 2)
    }
}

public enum PictureFormat: UInt32, Sendable {
    case rgba, rgbx, rgb444, gray2
    public func rowBytes(width: Int) -> Int {
        switch self {
        case .rgba, .rgbx: return width * 4
        case .rgb444: return width * 2
        case .gray2: return (width + 3) / 4
        }
    }
}

@MainActor
open class MetalDisplay: NSObject, MTKViewDelegate {
    public let device: any MTLDevice
    public var onRefresh: (() -> Void)?
    public private(set) var failure: String?
    public private(set) var hasUnshownPicture = true
    public var stages: DrawingStages { gate.adding(to: counters) }
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState
    private var picture: any MTLTexture
    private var pictureWidth: Int
    private var pictureHeight: Int
    private var format = PictureFormat.rgbx
    private var counters = DrawingStages()
    private let gate = FrameGate()
    /// The bytes and layout of what `picture` holds, kept (the array is shared, not copied) so
    /// that the next upload of the same layout can replace only the lines that differ.
    private var shownBytes: [UInt8] = []
    private var shownLayout: PictureLayout?
    private struct PictureLayout: Equatable {
        let format: PictureFormat
        let width: Int, height: Int, rowBytes: Int
    }

    private static let shaders = """
    #include <metal_stdlib>
    using namespace metal;
    struct Raster { float4 position [[position]]; float2 uv; };
    vertex Raster screenVertex(uint index [[vertex_id]]) {
        const float2 positions[4] = {float2(-1,1), float2(-1,-1), float2(1,1), float2(1,-1)};
        const float2 coordinates[4] = {float2(0,0), float2(0,1), float2(1,0), float2(1,1)};
        return {float4(positions[index],0,1), coordinates[index]};
    }
    fragment float4 screenFragment(Raster in [[stage_in]], texture2d<uint, access::read> bytes [[texture(0)]], constant uint3 &layout [[buffer(0)]]) {
        uint x = min(uint(in.uv.x * layout.x), layout.x - 1);
        uint y = min(uint(in.uv.y * layout.y), layout.y - 1);
        if (layout.z == 3) {
            uint packed = bytes.read(uint2(x / 4,y)).r;
            float gray = float(3 - ((packed >> ((3 - x % 4) * 2)) & 3)) / 3.0;
            return float4(gray,gray,gray,1);
        }
        if (layout.z == 2) {
            uint rg = bytes.read(uint2(x * 2,y)).r;
            uint bx = bytes.read(uint2(x * 2 + 1,y)).r;
            return float4(float(rg >> 4),float(rg & 15),float(bx >> 4),15) / 15.0;
        }
        uint offset = x * 4;
        return float4(float(bytes.read(uint2(offset,y)).r),float(bytes.read(uint2(offset+1,y)).r),float(bytes.read(uint2(offset+2,y)).r),layout.z == 1 ? 255.0 : float(bytes.read(uint2(offset+3,y)).r)) / 255.0;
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
        guard width > 0, height > 0, width <= Int(UInt32.max), height <= Int(UInt32.max),
              let texture = Self.texture(device: device, bytes: PictureFormat.rgbx.rowBytes(width: width), height: height) else {
            throw DisplayError.resource("framebuffer texture")
        }
        picture = texture
        pictureWidth = width
        pictureHeight = height
        super.init()
        let black = [UInt8](repeating: 0, count: width * 4 * height)
        black.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, width * 4, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width * 4) }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(screenChanged), name: NSWorkspace.screensDidWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }
    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
    @objc private func screenChanged() { hasUnshownPicture = true }
    private static func texture(device: any MTLDevice, bytes: Int, height: Int) -> (any MTLTexture)? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Uint, width: bytes, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        return device.makeTexture(descriptor: descriptor)
    }
    public func upload(_ pixels: [UInt8], width: Int, height: Int) {
        guard width > 0, width <= pixels.count / 4 else { return }
        upload(pixels, format: .rgba, width: width, height: height, rowBytes: width * 4)
    }
    public func upload(_ bytes: [UInt8], format: PictureFormat, width: Int, height: Int, rowBytes: Int) {
        guard width > 0, height > 0, rowBytes > 0, width <= Int(UInt32.max), height <= Int(UInt32.max) else { return }
        let row = format.rowBytes(width: width)
        guard bytes.count >= row, rowBytes >= row, height - 1 <= (bytes.count - row) / rowBytes else { return }
        let layout = PictureLayout(format: format, width: width, height: height, rowBytes: rowBytes)
        // The same layout as the picture held, and no frame still being drawn from it (the
        // gate says so): the texture is kept and only the lines that changed are replaced.
        // Otherwise a new texture is made and filled whole, as the previous picture may
        // still be read by the GPU.
        let texture: any MTLTexture
        var lines = 0..<height
        if layout == shownLayout, shownBytes.count == bytes.count, gate.isIdle {
            texture = picture
            lines = Self.changedLines(shownBytes, bytes, row: row, rowBytes: rowBytes, height: height)
        } else {
            guard let fresh = Self.texture(device: device, bytes: row, height: height) else { return }
            texture = fresh
        }
        // One copy for the lines to replace: Metal steps through the source by `rowBytes`,
        // taking `row` bytes from each line. When the last line is shorter than `rowBytes`
        // (no padding after it), that line is copied on its own so nothing past the end is read.
        if !lines.isEmpty {
            bytes.withUnsafeBytes { source in
                let whole = bytes.count / rowBytes >= height ? height : height - 1
                let stepped = lines.lowerBound..<min(lines.upperBound, whole)
                if !stepped.isEmpty {
                    texture.replace(region: MTLRegionMake2D(0, stepped.lowerBound, row, stepped.count), mipmapLevel: 0,
                                    withBytes: source.baseAddress!.advanced(by: stepped.lowerBound * rowBytes), bytesPerRow: rowBytes)
                }
                if lines.upperBound > whole {
                    texture.replace(region: MTLRegionMake2D(0, whole, row, 1), mipmapLevel: 0,
                                    withBytes: source.baseAddress!.advanced(by: whole * rowBytes), bytesPerRow: row)
                }
            }
        }
        picture = texture
        pictureWidth = width
        pictureHeight = height
        self.format = format
        shownBytes = bytes
        shownLayout = layout
        hasUnshownPicture = true
    }
    /// The lines, from the first to the last, in which `new` differs from `old` (two pictures
    /// of the same layout and length); empty when they are the same.
    public static func changedLines(_ old: [UInt8], _ new: [UInt8], row: Int, rowBytes: Int, height: Int) -> Range<Int> {
        old.withUnsafeBytes { before in
            new.withUnsafeBytes { after in
                func same(_ line: Int) -> Bool {
                    memcmp(before.baseAddress! + line * rowBytes, after.baseAddress! + line * rowBytes, row) == 0
                }
                var first = 0
                while first < height, same(first) { first += 1 }
                if first == height { return 0..<0 }
                var last = height - 1
                while last > first, same(last) { last -= 1 }
                return first..<last + 1
            }
        }
    }
    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { hasUnshownPicture = true }
    private func encode(pass: MTLRenderPassDescriptor, width: Int, height: Int) throws -> any MTLCommandBuffer {
        guard let command = queue.makeCommandBuffer() else { throw DisplayError.resource("command buffer") }
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw DisplayError.resource("render encoder") }
        let scale = min(Double(width) / Double(pictureWidth), Double(height) / Double(pictureHeight))
        let w = Double(pictureWidth) * scale, h = Double(pictureHeight) * scale
        encoder.setViewport(MTLViewport(originX: (Double(width) - w) / 2, originY: (Double(height) - h) / 2, width: w, height: h, znear: 0, zfar: 1))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(picture, index: 0)
        var layout = SIMD3<UInt32>(UInt32(pictureWidth), UInt32(pictureHeight), format.rawValue)
        encoder.setFragmentBytes(&layout, length: MemoryLayout.size(ofValue: layout), index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        return command
    }
    public func draw(in view: MTKView) {
        counters.draws += 1
        guard gate.isOpen(now: ProcessInfo.processInfo.systemUptime) else { counters.gateClosed += 1; return }
        onRefresh?()
        guard hasUnshownPicture else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard let drawable = view.currentDrawable else {
            counters.noDrawable += 1
            let after = ProcessInfo.processInfo.systemUptime
            if after - now > 0.5 { gate.starved(now: after) }
            return
        }
        guard let pass = view.currentRenderPassDescriptor else { counters.noPass += 1; return }
        do {
            let command = try encode(pass: pass, width: drawable.texture.width, height: drawable.texture.height)
            command.present(drawable)
            let number = gate.committed(now: now)
            let gate = self.gate
            command.addCompletedHandler { gate.completed(number, error: $0.error.map { String(describing: $0) }) }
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
        let command = try encode(pass: pass, width: width, height: height)
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        var result = [UInt8](repeating: 0, count: width * height * 4)
        result.withUnsafeMutableBytes { texture.getBytes($0.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0) }
        return result
    }
}
