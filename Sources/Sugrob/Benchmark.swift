import AppKit
import Metal
import SnowCore

/// `--diagnostics --bench <seconds>`: drives the live render path headless (offscreen target, no window)
/// at a fixed frame rate and reports process CPU, CPU time per frame and GPU time per frame.
///
/// Options: `--snowfall light|steady|blizzard`, `--size 2560x1440` (points), `--scale 2`, `--fps 60`,
/// `--wind x,y`, `--idle` (paused overlay: no frames, only the app's timers are absent too — measures 0 baseline).
/// The numbers cover this process only; WindowServer's compositing of the overlay window is not included.
@MainActor
enum Benchmark {
    static func run(arguments: [String], context: MetalContext) -> [String: Any] {
        func value(_ flag: String) -> String? {
            arguments.firstIndex(of: flag).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        }
        let seconds = value("--bench").flatMap(Double.init) ?? 10
        let fps = value("--fps").flatMap(Double.init) ?? 60
        let scale = value("--scale").flatMap(Int.init) ?? 2
        let size = value("--size").map { $0.split(separator: "x").compactMap { Double($0) } } ?? [2560, 1440]
        let width = size.count == 2 ? size[0] : 2560, height = size.count == 2 ? size[1] : 1440
        let world = SnowWorld(width: width, height: height)
        if let raw = value("--snowfall"), let snowfall = Snowfall(rawValue: raw) { world.configuration.snowfall = snowfall }
        if let raw = value("--wind") {
            let parts = raw.split(separator: ",").compactMap { Double($0) }
            if parts.count == 2 { world.configuration.wind = Point(parts[0], parts[1]) }
        }
        // A typical desktop: a few overlapping windows and a Dock.
        let sx = width / 1440, sy = height / 900
        let windows = [
            WindowFrame(id: 1, rect: Rect(x: 130 * sx, y: 275 * sy, width: 650 * sx, height: 360 * sy)),
            WindowFrame(id: 2, rect: Rect(x: 865 * sx, y: 450 * sy, width: 420 * sx, height: 300 * sy)),
            WindowFrame(id: 4, rect: Rect(x: 300 * sx, y: 120 * sy, width: 520 * sx, height: 240 * sy)),
            WindowFrame(id: 3, rect: Rect(x: 440 * sx, y: 815 * sy, width: 560 * sx, height: 74 * sy))
        ]
        world.setSurfaces(SurfaceResolver.resolve(windows: windows, width: width, height: height))
        world.warmStart(); world.seedSnow(depth: 15)
        // Reach the steady state of the snowfall before measuring.
        for _ in 0..<1800 { world.update(delta: 1.0 / 60) }

        let renderer = SnowRenderer(context: context, world: world)
        renderer.opacity = 0.88
        renderer.beforeFrame = {
            // Roughly what DesktopOverlay.prepareFrame does with a resting cursor.
            let p = Point(width * 0.6, height * 0.4)
            world.setPointer(p)
            _ = world.hitTest(p, tool: .mitten)
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Int(width) * scale,
                                                                  height: Int(height) * scale, mipmapped: false)
        descriptor.usage = [.renderTarget]; descriptor.storageMode = .private
        guard let target = context.device.makeTexture(descriptor: descriptor) else { return ["bench": "no texture"] }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        final class GPUClock: @unchecked Sendable {
            let lock = NSLock(); var total = 0.0; var count = 0
            func add(_ seconds: Double) { lock.lock(); total += seconds; count += 1; lock.unlock() }
        }
        let gpu = GPUClock()
        var frames = 0
        var frameCPU = 0.0
        let idle = arguments.contains("--idle")
        func cpuSeconds() -> Double {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
                 + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
        }
        let cpuStart = cpuSeconds(), wallStart = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1 / fps, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard !idle else { return }
                let t0 = CACurrentMediaTime()
                renderer.benchFrame(pass: pass, delta: 1 / fps) { buffer in
                    if buffer.gpuEndTime > buffer.gpuStartTime { gpu.add(buffer.gpuEndTime - buffer.gpuStartTime) }
                }
                frameCPU += CACurrentMediaTime() - t0
                frames += 1
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
        timer.invalidate()
        let wall = CACurrentMediaTime() - wallStart
        let cpu = cpuSeconds() - cpuStart
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        return [
            "bench": ["seconds": wall, "fps": fps, "frames": frames, "pixels": "\(Int(width) * scale)x\(Int(height) * scale)",
                      "snowfall": world.configuration.snowfall.rawValue,
                      "cpuPercentOfOneCore": cpu / wall * 100,
                      "cpuMsPerFrame": frames > 0 ? frameCPU / Double(frames) * 1000 : 0,
                      "gpuMsPerFrame": gpu.count > 0 ? gpu.total / Double(gpu.count) * 1000 : 0,
                      "particles": world.particles.count,
                      "vertices": SnowMesh.vertices(world: world, opacity: 1).count] as [String: Any]
        ]
    }
}
