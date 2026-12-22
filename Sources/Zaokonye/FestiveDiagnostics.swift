import AppKit
import Metal
import SnowCore

// MARK: - Diagnostics


/// `--diagnostics --festive <png> [--salute] [--calm] [--scale 2]`: renders a desktop with garlands
/// (and optionally the salute a few seconds in) offscreen, without any window.
@MainActor
enum FestiveDiagnostics {
    static func render(arguments: [String], context: MetalContext, to url: URL) throws {
        let scale = arguments.firstIndex(of: "--scale").flatMap { arguments.indices.contains($0 + 1) ? Int(arguments[$0 + 1]) : nil } ?? 2
        let world = SnowWorld(width: 1440, height: 900)
        world.setSurfaces(SurfaceResolver.resolve(windows: [
            WindowFrame(id: 4, rect: Rect(x: 980, y: 180, width: 360, height: 260)),
            WindowFrame(id: 1, rect: Rect(x: 130, y: 275, width: 650, height: 360)),
            WindowFrame(id: 2, rect: Rect(x: 865, y: 470, width: 470, height: 300)),
            WindowFrame(id: 3, rect: Rect(x: 440, y: 815, width: 560, height: 74))
        ], width: 1440, height: 900))
        world.activeSurfaceID = 2
        world.warmStart(); world.seedSnow(depth: 12)
        for _ in 0..<240 { world.update(delta: 1.0 / 60) }
        let config = FestiveConfig(garlands: true, brightness: 0.6, festive: !arguments.contains("--calm"),
                                   salute: arguments.contains("--salute"))
        let frame = SnowFrameRenderer(pipelines: context.pipelines, world: world)
        frame.passes = [GarlandPass(config: { config }), SalutePass(config: { config })]
        let width = Int(world.width) * scale, height = Int(world.height) * scale
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget]; descriptor.storageMode = .private
        let rowBytes = (width * 4 + 255) & ~255
        guard let texture = context.device.makeTexture(descriptor: descriptor),
              let bytes = context.device.makeBuffer(length: rowBytes * height, options: .storageModeShared) else { throw RenderFailure.pipeline }
        // The salute needs a few seconds of simulation: run frames, keep only the last.
        let frames = config.salute ? 150 : 1
        let panes = world.surfaces.filter { $0.geometry.id != 0 }.map {
            Rect(x: $0.geometry.x, y: $0.geometry.y, width: $0.geometry.width, height: $0.geometry.height)
        }
        for index in 0..<frames {
            guard let command = context.queue.makeCommandBuffer() else { throw RenderFailure.pipeline }
            if index > 0 { world.update(delta: 1.0 / 60) }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.045, green: 0.075, blue: 0.09, alpha: 1)
            frame.encode(command: command, pass: pass, opacity: 1, tint: SIMD3(1, 1, 1),
                         backdrop: SnowMesh.backdrop(panes, light: false))
            if index == frames - 1, let blit = command.makeBlitCommandEncoder() {
                blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                          sourceSize: MTLSize(width: width, height: height, depth: 1), to: bytes,
                          destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * height)
                blit.endEncoding()
            }
            command.commit(); command.waitUntilCompleted()
            if let error = command.error { throw error }
        }
        let data = Data(bytes: bytes.contents(), count: bytes.length)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw RenderFailure.pipeline }
        try png.write(to: url)
    }
}
