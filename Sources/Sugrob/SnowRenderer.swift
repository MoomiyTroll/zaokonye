import AppKit
import MetalKit
import SnowCore

enum RenderFailure: LocalizedError {
    case unavailable, missingShader, pipeline
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Не удалось подключить Metal. Проверьте поддержку видеокарты."
        case .missingShader: return "В приложении отсутствует Snow.metal. Пересоберите Сугроб скриптом scripts/build.sh."
        case .pipeline: return "Не удалось создать графическую очередь Metal."
        }
    }
}

final class MetalContext {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipelines: SnowPipelines
    /// The mesh pipeline (kept for callers that draw plain triangle lists).
    var pipeline: MTLRenderPipelineState { pipelines.mesh }

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw RenderFailure.unavailable }
        guard let queue = device.makeCommandQueue() else { throw RenderFailure.pipeline }
        self.device = device; self.queue = queue
        guard let url = Self.shaderURL() else { throw RenderFailure.missingShader }
        let source = try String(contentsOf: url, encoding: .utf8)
        pipelines = try SnowPipelines(device: device, source: source)
    }

    /// Finds Snow.metal without `Bundle.module`: SwiftPM's accessor looks next to the .app (or at the absolute
    /// .build path baked into the binary) and traps when it is missing. scripts/build.sh puts the resource
    /// bundle in Contents/Resources; `swift run` and diagnostics find it next to the executable.
    static func shaderURL() -> URL? {
        let name = "Sugrob_Sugrob.bundle"
        var roots: [URL] = []
        if let resources = Bundle.main.resourceURL { roots.append(resources) }
        roots.append(Bundle.main.bundleURL)
        if let executable = Bundle.main.executableURL { roots.append(executable.deletingLastPathComponent()) }
        for root in roots {
            let candidate = root.appendingPathComponent(name)
            if let bundle = Bundle(url: candidate), let url = bundle.url(forResource: "Snow", withExtension: "metal") { return url }
            let direct = candidate.appendingPathComponent("Snow.metal")
            if FileManager.default.fileExists(atPath: direct.path) { return direct }
        }
        return Bundle.main.url(forResource: "Snow", withExtension: "metal")
    }

    /// Diagnostics render through the live frame path. `scale` 2 matches a Retina display; `backdrop` draws
    /// plain window panes behind the snow so poses next to windows read in the picture.
    @MainActor
    func renderPNG(world: SnowWorld, to url: URL, tint: SIMD3<Float> = SIMD3(1, 1, 1), scale: Int = 1,
                   backdrop: [Rect] = []) throws {
        let scale = max(1, min(4, scale))
        let width = Int(world.width) * scale, height = Int(world.height) * scale
        let rowBytes = (width * 4 + 255) & ~255
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget]; descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor), let command = queue.makeCommandBuffer(),
              let bytes = device.makeBuffer(length: rowBytes * height, options: .storageModeShared) else { throw RenderFailure.pipeline }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
        // `--light` renders on a light wallpaper tone to check that snow still reads there.
        let light = CommandLine.arguments.contains("--light")
        pass.colorAttachments[0].clearColor = light
            ? MTLClearColor(red: 0.86, green: 0.88, blue: 0.9, alpha: 1)
            : MTLClearColor(red: 0.045, green: 0.075, blue: 0.09, alpha: 1)
        let frame = SnowFrameRenderer(pipelines: pipelines, world: world)
        frame.encode(command: command, pass: pass, opacity: 1, tint: tint, backdrop: SnowMesh.backdrop(backdrop, light: light))
        guard let blit = command.makeBlitCommandEncoder() else { throw RenderFailure.pipeline }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: bytes,
                  destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * height)
        blit.endEncoding(); command.commit(); command.waitUntilCompleted()
        if let error = command.error { throw error }
        let data = Data(bytes: bytes.contents(), count: bytes.length)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw RenderFailure.pipeline }
        try png.write(to: url)
    }
}

@MainActor
final class SnowRenderer: NSObject, MTKViewDelegate {
    let context: MetalContext
    let world: SnowWorld
    let frame: SnowFrameRenderer
    var opacity: Double = 1
    /// Multiplier for snow colour, e.g. picked up from the wallpaper. (1,1,1) = pure snow.
    var tint = SIMD3<Float>(1, 1, 1)
    var beforeFrame: (() -> Void)?
    /// Adaptive frame pacing (desktop overlay): the display rate while something moves fast or the user
    /// interacts, `calmFramesPerSecond` for plain snowfall. Off by default so embedders keep their own rate.
    var adaptivePacing = false
    var calmFramesPerSecond = 30
    var fastFramesPerSecond = 60
    /// Extra reason to run fast, decided by the owner (cursor near snow, window being dragged …).
    var interacting: () -> Bool = { false }
    private var previousTime: CFTimeInterval = 0
    private let inFlight = DispatchSemaphore(value: 3)
    private var fastUntil: CFTimeInterval = 0

    init(context: MetalContext, world: SnowWorld) {
        self.context = context; self.world = world
        frame = SnowFrameRenderer(pipelines: context.pipelines, world: world)
    }

    func configure(_ view: MTKView) {
        view.device = context.device
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.framebufferOnly = true
        view.layer?.isOpaque = false
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.preferredFramesPerSecond = 60
        view.delegate = self
    }

    func resetClock() { previousTime = 0 }

    static func sanitized(_ tint: SIMD3<Float>) -> SIMD3<Float> {
        let finite = SIMD3<Float>(tint.x.isFinite ? tint.x : 1, tint.y.isFinite ? tint.y : 1, tint.z.isFinite ? tint.z : 1)
        return simd_clamp(finite, SIMD3(repeating: 0.4), SIMD3(repeating: 1.2))
    }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard inFlight.wait(timeout: .now()) == .success else { return }
        let time = CACurrentMediaTime()
        beforeFrame?()
        if !view.isPaused {
            world.update(delta: previousTime == 0 ? 1.0 / 60 : time - previousTime)
        }
        previousTime = time
        if adaptivePacing { pace(view, now: time) }
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let command = context.queue.makeCommandBuffer() else { inFlight.signal(); return }
        frame.encode(command: command, pass: pass, opacity: opacity, tint: Self.sanitized(tint))
        command.present(drawable)
        let semaphore = inFlight
        command.addCompletedHandler { _ in semaphore.signal() }
        command.commit()
    }

    /// Picks the frame rate for the next frames. Fast mode lingers a moment so it doesn't flap.
    func pace(_ view: MTKView, now: CFTimeInterval) {
        if interacting() || frame.wantsFastFrames { fastUntil = now + 0.8 }
        let target = now < fastUntil ? fastFramesPerSecond : calmFramesPerSecond
        if view.preferredFramesPerSecond != target { view.preferredFramesPerSecond = target }
    }

    /// Current pacing decision (diagnostics).
    func pacedRate(now: CFTimeInterval) -> Int {
        if interacting() || frame.wantsFastFrames { fastUntil = now + 0.8 }
        return now < fastUntil ? fastFramesPerSecond : calmFramesPerSecond
    }

    /// Diagnostics: one frame of the live path into an offscreen target.
    func benchFrame(pass: MTLRenderPassDescriptor, delta: Double, completed: @escaping @Sendable (MTLCommandBuffer) -> Void) {
        guard inFlight.wait(timeout: .now()) == .success else { return }
        beforeFrame?()
        world.update(delta: delta)
        guard let command = context.queue.makeCommandBuffer() else { inFlight.signal(); return }
        frame.encode(command: command, pass: pass, opacity: opacity, tint: Self.sanitized(tint))
        let semaphore = inFlight
        command.addCompletedHandler { buffer in completed(buffer); semaphore.signal() }
        command.commit()
    }
}
