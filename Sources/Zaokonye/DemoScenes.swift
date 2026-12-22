import AppKit
import Metal
import SnowCore

/// Renders frames of a world off screen, through the same pipelines as the live overlay.
@MainActor
final class OffscreenTarget {
    let width: Int, height: Int
    private let context: MetalContext
    private let texture: MTLTexture
    private let bytes: MTLBuffer
    private let rowBytes: Int

    init(context: MetalContext, width: Int, height: Int) throws {
        self.context = context; self.width = width; self.height = height
        rowBytes = (width * 4 + 255) & ~255
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget]; descriptor.storageMode = .private
        guard let texture = context.device.makeTexture(descriptor: descriptor),
              let bytes = context.device.makeBuffer(length: rowBytes * height, options: .storageModeShared) else { throw RenderFailure.pipeline }
        self.texture = texture; self.bytes = bytes
    }

    func render(_ frame: SnowFrameRenderer, opacity: Double = 0.95) throws -> CGImage {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let command = context.queue.makeCommandBuffer() else { throw RenderFailure.pipeline }
        frame.encode(command: command, pass: pass, opacity: opacity, tint: SIMD3(1, 1, 1))
        guard let blit = command.makeBlitCommandEncoder() else { throw RenderFailure.pipeline }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: bytes,
                  destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * height)
        blit.endEncoding(); command.commit(); command.waitUntilCompleted()
        if let error = command.error { throw error }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let provider = CGDataProvider(data: Data(bytes: bytes.contents(), count: bytes.length) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { throw RenderFailure.pipeline }
        return image
    }
}

/// README pictures: `--diagnostics --demo <folder>` draws a neutral desktop (nobody's real windows) with the
/// app's own snow, petals, rain and leaves over it. Writes one PNG per season, and with `--reel` the frames
/// of the animation.
@MainActor
enum DemoScenes {
    static let size = CGSize(width: 1280, height: 800)
    private static let note = CGRect(x: 96, y: 236, width: 500, height: 330)
    private static let photo = CGRect(x: 760, y: 178, width: 410, height: 282)
    private static let folders = CGRect(x: 660, y: 512, width: 470, height: 190)

    enum Scene: String, CaseIterable {
        case winter, newyear, spring, summer, autumn
        var season: SnowSeason {
            switch self {
            case .winter, .newyear: return .winter
            case .spring: return .spring
            case .summer: return .summer
            case .autumn: return .autumn
            }
        }
        var dark: Bool { self != .spring && self != .autumn }
    }

    static func run(arguments: [String], context: MetalContext, folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = try OffscreenTarget(context: context, width: Int(size.width) * 2, height: Int(size.height) * 2)
        if arguments.contains("--reel") { return try reel(context: context, target: target, folder: folder) }
        for scene in Scene.allCases {
            let stage = Stage(scene, context: context)
            if scene == .winter { stage.advance(1.4) }
            if scene == .newyear { stage.salute = true; try stage.play(3.2, target) }
            try write(stage.picture(target), to: folder.appendingPathComponent("\(scene.rawValue).png"))
        }
    }

    /// Winter with a shaken window, fireworks, then the other three seasons; cross-faded, 15 frames a second.
    private static func reel(context: MetalContext, target: OffscreenTarget, folder: URL) throws {
        let parts: [(Scene, Double)] = [(.winter, 3.8), (.newyear, 2.6), (.spring, 2.2), (.summer, 2.2), (.autumn, 2.4)]
        let fps = 15.0, fade = 0.35
        var index = 0
        var last: CGImage?
        for (scene, seconds) in parts {
            let stage = Stage(scene, context: context)
            if scene == .newyear { stage.salute = true; try stage.play(1.4, target) }
            var current: CGImage?
            for k in 0..<Int(seconds * fps) {
                let time = Double(k) / fps
                if scene == .winter { stage.shake(time - 1.1) }
                let image = try stage.picture(target)
                var output = image
                if let last, time < fade { output = blend(last, image, amount: time / fade) }
                try write(output, to: folder.appendingPathComponent(String(format: "%04d.png", index)), scale: 0.375)
                index += 1
                current = image
                if scene == .winter {
                    // The shake needs the window's position at every simulation step, not once per picture.
                    for step in 0..<4 { stage.shake(time - 1.1 + Double(step) / 60); stage.advance(1.0 / 60) }
                } else if scene == .newyear { try stage.play(1 / fps, target)
                } else { stage.advance(1 / fps) }
            }
            last = current
        }
    }

    /// One desktop: a world, its renderer and the drawn windows.
    @MainActor
    private final class Stage {
        let scene: Scene
        let world: SnowWorld
        let frame: SnowFrameRenderer
        var salute = false
        private var noteOffset = 0.0
        private let wallpaper: CGImage

        init(_ scene: Scene, context: MetalContext) {
            self.scene = scene
            world = SnowWorld(width: size.width, height: size.height, seed: 2026)
            world.configuration.season = scene.season
            world.configuration.night = scene == .summer
            world.configuration.snowfall = scene == .winter || scene == .spring || scene == .autumn ? .blizzard : .steady
            world.configuration.wind = Point(scene == .summer ? 0.05 : 0.14, 0)
            frame = SnowFrameRenderer(pipelines: context.pipelines, world: world)
            wallpaper = Self.wallpaper(scene)
            placeWindows()
            world.warmStart()
            world.update(delta: 1.0 / 60)
            world.seedSnow(depth: 17)
            if scene.season == .winter {
                // Icicles need many real minutes: grow them quickly, then return to normal time.
                world.icicleTimeScale = 300
                advance(5)
                world.icicleTimeScale = 1
                world.spawnSnowman(at: Point(folders.midX, world.surfaces.first { $0.geometry.id == 3 }?.height(at: folders.midX) ?? folders.minY))
                world.setPointer(Point(folders.midX + 70, folders.minY - 60))
                advance(0.6)
                world.snowmanPerform(.wave)
            } else {
                advance(scene == .autumn ? 40 : 14)
            }
            let festive = FestiveConfig(garlands: scene.season == .winter || scene == .summer, brightness: 0.85, festive: scene.season == .winter)
            frame.passes = [GarlandPass(config: { festive }),
                            SalutePass(config: { [weak self] in FestiveConfig(salute: self?.salute ?? false, saluteDuration: 12) })]
        }

        func shake(_ time: Double) {
            let length = 0.95
            noteOffset = time > 0 && time < length ? sin(time * 2 * .pi * 4) * 64 * sin(time / length * .pi) : 0
            placeWindows()
        }

        private func placeWindows() {
            func frame(_ id: UInt32, _ r: CGRect) -> WindowFrame { WindowFrame(id: id, rect: Rect(x: r.minX, y: r.minY, width: r.width, height: r.height)) }
            world.setSurfaces(SurfaceResolver.resolve(windows: [frame(3, folders), frame(2, photo), frame(1, note.offsetBy(dx: noteOffset, dy: 0))],
                                                      width: size.width, height: size.height))
        }

        func advance(_ seconds: Double) {
            for _ in 0..<max(1, Int((seconds * 60).rounded())) { world.update(delta: 1.0 / 60) }
        }

        /// Advances with rendered frames: the fireworks live in a render pass and move only when it draws.
        func play(_ seconds: Double, _ target: OffscreenTarget) throws {
            for _ in 0..<max(1, Int((seconds * 30).rounded())) { advance(1.0 / 30); _ = try target.render(frame) }
        }

        func picture(_ target: OffscreenTarget) throws -> CGImage {
            let snow = try target.render(frame)
            return draw(width: target.width, height: target.height) { context in
                context.draw(self.wallpaper, in: CGRect(origin: .zero, size: size))
                self.windows()
                NSGraphicsContext.current?.cgContext.draw(snow, in: CGRect(origin: .zero, size: size))
            }
        }

        // MARK: Drawing (AppKit coordinates: origin at the bottom left)

        private func windows() {
            window(photo, title: T("Горы", "Mountains")) { r in Self.mountains(r) }
            window(folders, title: T("Папки", "Folders")) { r in
                let names = [T("Проекты", "Projects"), T("Фото", "Photos"), T("Музыка", "Music"), T("Рецепты", "Recipes")]
                for (i, name) in names.enumerated() {
                    let x = r.minX + 18 + Double(i) * 111
                    NSImage(named: NSImage.folderName)?.draw(in: NSRect(x: x + 18, y: r.maxY - 92, width: 68, height: 68))
                    text(name, size: 12, in: NSRect(x: x, y: r.maxY - 118, width: 104, height: 18), centered: true)
                }
            }
            window(note.offsetBy(dx: noteOffset, dy: 0), title: T("Заметка", "Note")) { r in
                text(T("Планы на выходные", "Weekend plans"), size: 21, bold: true, in: NSRect(x: r.minX + 26, y: r.maxY - 60, width: 420, height: 30))
                let lines = [T("Прогулка в парке", "A walk in the park"), T("Испечь имбирное печенье", "Bake gingerbread"),
                             T("Дочитать книгу", "Finish the book"), T("Позвать друзей на чай", "Tea with friends")]
                for (i, line) in lines.enumerated() {
                    let y = r.maxY - 102 - Double(i) * 32
                    color(0x5B6CFF).setStroke()
                    let box = NSBezierPath(roundedRect: NSRect(x: r.minX + 27, y: y + 3, width: 15, height: 15), xRadius: 4, yRadius: 4)
                    box.lineWidth = 1.5; box.stroke()
                    text(line, size: 15, in: NSRect(x: r.minX + 54, y: y, width: 400, height: 22))
                }
            }
        }

        private func window(_ top: CGRect, title: String, content: (NSRect) -> Void) {
            let r = NSRect(x: top.minX, y: size.height - top.maxY, width: top.width, height: top.height)
            let shape = NSBezierPath(roundedRect: r, xRadius: 13, yRadius: 13)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.42); shadow.shadowBlurRadius = 30; shadow.shadowOffset = NSSize(width: 0, height: -14)
            shadow.set()
            (scene.dark ? color(0x20232E) : color(0xFAFAFB)).setFill(); shape.fill()
            NSGraphicsContext.restoreGraphicsState()
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            let bar = NSRect(x: r.minX, y: r.maxY - 30, width: r.width, height: 30)
            (scene.dark ? color(0x2C303D) : color(0xECECEF)).setFill(); bar.fill()
            for (i, hex) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
                color(hex).setFill(); NSBezierPath(ovalIn: NSRect(x: r.minX + 13 + Double(i) * 20, y: bar.midY - 6, width: 12, height: 12)).fill()
            }
            text(title, size: 13, bold: true, in: NSRect(x: r.minX + 84, y: bar.minY + 6, width: 200, height: 18))
            content(NSRect(x: r.minX, y: r.minY, width: r.width, height: r.height - 30))
            NSGraphicsContext.restoreGraphicsState()
            NSColor.white.withAlphaComponent(scene.dark ? 0.12 : 0.5).setStroke()
            shape.lineWidth = 0.75; shape.stroke()
        }

        private func text(_ string: String, size: Double, bold: Bool = false, in rect: NSRect, centered: Bool = false) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = centered ? .center : .left
            NSAttributedString(string: string, attributes: [.font: NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular),
                .foregroundColor: scene.dark ? color(0xE8EBF5) : color(0x23252E), .paragraphStyle: paragraph]).draw(in: rect)
        }

        private static func mountains(_ r: NSRect) {
            NSGradient(starting: color(0xF6B98A), ending: color(0x39538F))?.draw(in: r, angle: 90)
            color(0xFFF3D6).setFill(); NSBezierPath(ovalIn: NSRect(x: r.minX + r.width * 0.62, y: r.minY + r.height * 0.52, width: 40, height: 40)).fill()
            for (hex, points) in [(0x2C3F6E, [0, 0.42, 0.2, 0.62, 0.42, 0.3, 0.7, 0.54, 1, 0.28]), (0x1D2C52, [0, 0.2, 0.3, 0.36, 0.55, 0.16, 0.8, 0.3, 1, 0.12])] {
                let path = NSBezierPath(); path.move(to: r.origin)
                for k in stride(from: 0, to: points.count, by: 2) { path.line(to: NSPoint(x: r.minX + r.width * points[k], y: r.minY + r.height * points[k + 1])) }
                path.line(to: NSPoint(x: r.maxX, y: r.minY)); path.close(); color(hex).setFill(); path.fill()
            }
        }

        private static func wallpaper(_ scene: Scene) -> CGImage {
            let (top, bottom, hills): (Int, Int, [Int])
            switch scene {
            case .winter, .newyear: (top, bottom, hills) = (0x101A3F, 0x5B6FAE, [0x34457F, 0x25346A, 0x182451])
            case .spring: (top, bottom, hills) = (0x7FA8D9, 0xF5D3DC, [0xA9B9D6, 0x8FA9A5, 0x6D8F7B])
            case .summer: (top, bottom, hills) = (0x0D1B33, 0x2F5A72, [0x23485B, 0x183748, 0x0F2633])
            case .autumn: (top, bottom, hills) = (0x5D6F8C, 0xF0C58E, [0xA9785A, 0x85543F, 0x5B382F])
            }
            return draw(width: Int(size.width) * 2, height: Int(size.height) * 2) { _ in
                let w = Double(size.width), h = Double(size.height)
                NSGradient(starting: color(bottom), ending: color(top))?.draw(in: NSRect(x: 0, y: 0, width: w, height: h), angle: 90)
                for (i, hex) in hills.enumerated() {
                    let k = Double(i), path = NSBezierPath()
                    path.move(to: .zero)
                    for x in stride(from: 0.0, through: w, by: 4) {
                        let t = x / w * 2 * .pi
                        path.line(to: NSPoint(x: x, y: h * (0.42 - k * 0.12) + sin(t * (1.1 + k * 0.5) + k * 2) * h * 0.05 + sin(t * 3.1 + k) * h * 0.018))
                    }
                    path.line(to: NSPoint(x: w, y: 0)); path.close(); color(hex).setFill(); path.fill()
                }
            }
        }
    }

    // MARK: Helpers

    private static func color(_ hex: Int) -> NSColor {
        NSColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
    }

    /// Draws in points of the 1280 × 800 desktop into a bitmap of any size.
    private static func draw(width: Int, height: Int, _ body: (CGContext) -> Void) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.interpolationQuality = .high
        context.scaleBy(x: Double(width) / size.width, y: Double(height) / size.height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        body(context)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    private static func blend(_ a: CGImage, _ b: CGImage, amount: Double) -> CGImage {
        draw(width: b.width, height: b.height) { context in
            context.draw(a, in: CGRect(origin: .zero, size: size))
            context.setAlpha(amount)
            context.draw(b, in: CGRect(origin: .zero, size: size))
        }
    }

    private static func write(_ image: CGImage, to url: URL, scale: Double = 1) throws {
        let output = scale == 1 ? image : draw(width: Int(Double(image.width) * scale), height: Int(Double(image.height) * scale)) {
            $0.draw(image, in: CGRect(origin: .zero, size: size))
        }
        guard let data = CaptureMedia.pngData(output) else { throw RenderFailure.pipeline }
        try data.write(to: url)
    }
}
