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
    let pipeline: MTLRenderPipelineState

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw RenderFailure.unavailable }
        guard let queue = device.makeCommandQueue() else { throw RenderFailure.pipeline }
        self.device = device; self.queue = queue
        guard let url = Bundle.module.url(forResource: "Snow", withExtension: "metal") else { throw RenderFailure.missingShader }
        let source = try String(contentsOf: url, encoding: .utf8)
        let library = try device.makeLibrary(source: source, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Sugrob / transparent snow"
        descriptor.vertexFunction = library.makeFunction(name: "snowVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "snowFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        let blend = descriptor.colorAttachments[0]!
        blend.isBlendingEnabled = true
        blend.sourceRGBBlendFactor = .one
        blend.destinationRGBBlendFactor = .oneMinusSourceAlpha
        blend.sourceAlphaBlendFactor = .one
        blend.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    /// Diagnostics render. `scale` 2 matches a Retina display; `backdrop` draws plain window panes
    /// behind the snow so poses next to windows read in the picture.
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
        pass.colorAttachments[0].clearColor = CommandLine.arguments.contains("--light")
            ? MTLClearColor(red: 0.86, green: 0.88, blue: 0.9, alpha: 1)
            : MTLClearColor(red: 0.045, green: 0.075, blue: 0.09, alpha: 1)
        if let encoder = command.makeRenderCommandEncoder(descriptor: pass) {
            let light = CommandLine.arguments.contains("--light")
            let pane: SIMD4<Float> = light ? SIMD4(0.975, 0.975, 0.98, 1) : SIMD4(0.12, 0.135, 0.16, 1)
            let bar: SIMD4<Float> = light ? SIMD4(0.92, 0.925, 0.935, 1) : SIMD4(0.165, 0.18, 0.21, 1)
            var vertices: [GPUVertex] = []
            for rect in backdrop {
                for (r, color) in [(rect, pane), (Rect(x: rect.x, y: rect.y, width: rect.width, height: min(28, rect.height)), bar)] {
                    func v(_ x: Double, _ y: Double) -> GPUVertex {
                        GPUVertex(position: SIMD2(Float(x), Float(y)), uv: .zero, color: color, style: SIMD2(SnowStyle.flat, 0))
                    }
                    vertices.append(contentsOf: [v(r.x, r.y), v(r.maxX, r.y), v(r.maxX, r.maxY), v(r.x, r.y), v(r.maxX, r.maxY), v(r.x, r.maxY)])
                }
            }
            vertices += SnowMesh.vertices(world: world, opacity: 1)
            if !vertices.isEmpty, let buffer = device.makeBuffer(bytes: vertices, length: vertices.count * MemoryLayout<GPUVertex>.stride, options: []) {
                var viewport = SIMD2<Float>(Float(world.width), Float(world.height))
                encoder.setRenderPipelineState(pipeline)
                encoder.setVertexBuffer(buffer, offset: 0, index: 0)
                encoder.setVertexBytes(&viewport, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
                var time = shaderTime(world.elapsed)
                encoder.setFragmentBytes(&time, length: MemoryLayout<Float>.stride, index: 0)
                var tintValue = SIMD4<Float>(tint, 1)
                encoder.setFragmentBytes(&tintValue, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertices.count)
            }
            encoder.endEncoding()
        }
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

/// Sparkle clock for the shader, wrapped so Float precision holds over long sessions.
private func shaderTime(_ elapsed: Double) -> Float {
    Float(elapsed.truncatingRemainder(dividingBy: 2048))
}

@MainActor
final class SnowRenderer: NSObject, MTKViewDelegate {
    let context: MetalContext
    let world: SnowWorld
    var opacity: Double = 1
    /// Multiplier for snow colour, e.g. picked up from the wallpaper. (1,1,1) = pure snow.
    var tint = SIMD3<Float>(1, 1, 1)
    var beforeFrame: (() -> Void)?
    private var previousTime: CFTimeInterval = 0
    private var buffers: [MTLBuffer?] = [nil, nil, nil]
    private var frameIndex = 0
    private let inFlight = DispatchSemaphore(value: 3)

    init(context: MetalContext, world: SnowWorld) {
        self.context = context; self.world = world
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
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let command = context.queue.makeCommandBuffer() else { inFlight.signal(); return }
        encode(command: command, pass: pass)
        command.present(drawable)
        let semaphore = inFlight
        command.addCompletedHandler { _ in semaphore.signal() }
        command.commit(); frameIndex += 1
    }

    /// Diagnostics: one frame of the live path into an offscreen target.
    func benchFrame(pass: MTLRenderPassDescriptor, delta: Double, completed: @escaping @Sendable (MTLCommandBuffer) -> Void) {
        guard inFlight.wait(timeout: .now()) == .success else { return }
        beforeFrame?()
        world.update(delta: delta)
        guard let command = context.queue.makeCommandBuffer() else { inFlight.signal(); return }
        encode(command: command, pass: pass)
        let semaphore = inFlight
        command.addCompletedHandler { buffer in completed(buffer); semaphore.signal() }
        command.commit(); frameIndex += 1
    }

    private func encode(command: MTLCommandBuffer, pass: MTLRenderPassDescriptor) {
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        let vertices = SnowMesh.vertices(world: world, opacity: opacity)
        if !vertices.isEmpty {
            let length = vertices.count * MemoryLayout<GPUVertex>.stride
            let index = frameIndex % 3
            if buffers[index] == nil || buffers[index]!.length < length {
                buffers[index] = context.device.makeBuffer(length: max(65536, length * 2), options: .storageModeShared)
            }
            if let buffer = buffers[index] {
                vertices.withUnsafeBytes { source in
                    if let pointer = source.baseAddress { memcpy(buffer.contents(), pointer, length) }
                }
                var viewport = SIMD2<Float>(Float(world.width), Float(world.height))
                encoder.setRenderPipelineState(context.pipeline)
                encoder.setVertexBuffer(buffer, offset: 0, index: 0)
                encoder.setVertexBytes(&viewport, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
                var time = shaderTime(world.elapsed)
                encoder.setFragmentBytes(&time, length: MemoryLayout<Float>.stride, index: 0)
                var tintValue = SIMD4<Float>(Self.sanitized(tint), 1)
                encoder.setFragmentBytes(&tintValue, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertices.count)
            }
        }
        encoder.endEncoding()
    }
}
