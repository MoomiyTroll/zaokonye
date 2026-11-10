import Foundation
import Metal
import SnowCore
import simd

/// What the garland and salute passes need from the settings each frame (read on the main thread).
struct FestiveConfig: Equatable {
    var garlands = false
    var brightness = 0.6
    /// New Year window: brighter palette and a soft chase.
    var festive = false
    /// Midnight salute running, or the user pressed «Салют».
    var salute = false
    /// Seconds of launches for a salute that starts now: 90 at midnight, a short show on demand.
    var saluteDuration = 90.0
}

/// Ring of shared vertex buffers for a pass; three slots match the renderer's three frames in flight.
private struct VertexRing {
    private var buffers: [MTLBuffer?] = [nil, nil, nil]

    mutating func upload(_ vertices: [GPUVertex], frame: Int, device: MTLDevice) -> MTLBuffer? {
        guard !vertices.isEmpty else { return nil }
        let length = vertices.count * MemoryLayout<GPUVertex>.stride
        let slot = frame % 3
        if buffers[slot] == nil || buffers[slot]!.length < length {
            buffers[slot] = device.makeBuffer(length: max(16_384, length * 2), options: .storageModeShared)
        }
        guard let buffer = buffers[slot] else { return nil }
        vertices.withUnsafeBytes { source in
            if let base = source.baseAddress { buffer.contents().copyMemory(from: base, byteCount: length) }
        }
        return buffer
    }
}

private enum GlowGeometry {
    /// Quad for a glowing light: the halo is `haloScale` × the bulb radius.
    static func bulb(_ out: inout [GPUVertex], at p: Point, radius: Float, color: SIMD3<Float>, level: Float,
                     haloScale: Float = 4.5) {
        guard level > 0.005 else { return }
        let r = Double(radius * haloScale)
        let c = SIMD4<Float>(color, min(1, level))
        let style = SIMD2<Float>(SnowStyle.glow, 1 / haloScale)
        let corners: [(Double, Double)] = [(-1, -1), (1, -1), (1, 1), (-1, -1), (1, 1), (-1, 1)]
        for (x, y) in corners {
            out.append(GPUVertex(position: SIMD2(Float(p.x + x * r), Float(p.y + y * r)), uv: SIMD2(Float(x), Float(y)),
                                 color: c, style: style))
        }
    }

    /// Thin flat segment (premultiplied colour) between a and b.
    static func line(_ out: inout [GPUVertex], _ a: Point, _ b: Point, width: Double, color: SIMD4<Float>) {
        let dx = b.x - a.x, dy = b.y - a.y
        let length = max(1e-6, hypot(dx, dy))
        let nx = -dy / length * width / 2, ny = dx / length * width / 2
        let p = [Point(a.x + nx, a.y + ny), Point(b.x + nx, b.y + ny), Point(b.x - nx, b.y - ny), Point(a.x - nx, a.y - ny)]
        let style = SIMD2<Float>(SnowStyle.flat, 0)
        for i in [0, 1, 2, 0, 2, 3] {
            out.append(GPUVertex(position: SIMD2(Float(p[i].x), Float(p[i].y)), uv: .zero, color: color, style: style))
        }
    }
}

/// Light strings along window top edges, drawn right after the drifts so snow never hides them
/// and falling snow passes in front. Geometry is cached until the windows or the active window change.
final class GarlandPass: SnowRenderPass {
    let stage: SnowPassStage = .afterSurfaces
    var config: () -> FestiveConfig
    var options: GarlandOptions = .mac
    private var ring = VertexRing()
    private var scratch: [GPUVertex] = []
    private var cached: [GarlandStrand] = []
    private var cacheKey: [Double] = []

    init(config: @escaping () -> FestiveConfig) { self.config = config }

    func encode(_ context: SnowPassContext) {
        let settings = config()
        guard settings.garlands, context.opacity > 0 else { return }
        let world = context.world
        let geometries = world.surfaces.map(\.geometry)
        // Cheap key: ids, positions, widths, exposure counts, active window, festive palette.
        var key: [Double] = [Double(world.activeSurfaceID ?? 0), settings.festive ? 1 : 0]
        key.reserveCapacity(geometries.count * 5 + 2)
        for g in geometries { key += [Double(g.id), g.x, g.y, g.width, Double(g.exposed.lazy.filter { $0 }.count)] }
        if key != cacheKey {
            cacheKey = key
            cached = GarlandLayout.strands(for: geometries, activeID: world.activeSurfaceID, festive: settings.festive,
                                           options: options)
        }
        guard !cached.isEmpty else { return }
        let lit = GarlandLayout.animate(cached, time: world.elapsed, brightness: settings.brightness, festive: settings.festive)
        scratch.removeAll(keepingCapacity: true)
        let wire = SIMD4<Float>(0.05, 0.09, 0.07, 0.55) * context.opacity
        for strand in lit {
            for (a, b) in zip(strand.wire, strand.wire.dropFirst()) {
                GlowGeometry.line(&scratch, a, b, width: 0.9, color: wire)
            }
            for bulb in strand.bulbs {
                GlowGeometry.bulb(&scratch, at: bulb.position, radius: bulb.radius, color: bulb.color,
                                  level: bulb.brightness * context.opacity)
            }
        }
        guard let buffer = ring.upload(scratch, frame: context.frameIndex, device: context.pipelines.device) else { return }
        var viewport = context.viewport
        context.encoder.setRenderPipelineState(context.pipelines.mesh)
        context.encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        context.encoder.setVertexBytes(&viewport, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        context.encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: scratch.count)
    }
}

/// New Year midnight salute in front of everything. Asks for fast frames only while it runs.
final class SalutePass: SnowRenderPass {
    let stage: SnowPassStage = .foreground
    var config: () -> FestiveConfig
    private var simulation: SaluteSimulation?
    private var lastTime: Double?
    private var ring = VertexRing()
    private var scratch: [GPUVertex] = []

    init(config: @escaping () -> FestiveConfig) { self.config = config }

    var needsFastFrames: Bool { simulation != nil }

    func encode(_ context: SnowPassContext) {
        let world = context.world
        if config().salute, simulation == nil {
            var sim = SaluteSimulation(width: world.width, height: world.height,
                                       seed: UInt64(world.width * 31 + world.height + world.elapsed * 977) | 1)
            sim.duration = config().saluteDuration
            simulation = sim
        }
        guard var sim = simulation else { lastTime = nil; return }
        let now = world.elapsed
        sim.update(delta: lastTime.map { now - $0 } ?? 1.0 / 60)
        lastTime = now
        if sim.isFinished { simulation = nil; lastTime = nil; return }
        simulation = sim

        scratch.removeAll(keepingCapacity: true)
        for rocket in sim.rockets {
            // Rocket head plus a short fading trail.
            for k in 0..<5 {
                let t = Double(k) * 0.018
                let p = Point(rocket.position.x - rocket.velocity.x * t, rocket.position.y - rocket.velocity.y * t)
                GlowGeometry.bulb(&scratch, at: p, radius: Float(1.6 - Double(k) * 0.22), color: SIMD3(1, 0.9, 0.7),
                                  level: Float(1 - Double(k) * 0.18) * context.opacity, haloScale: 4)
            }
        }
        for spark in sim.sparks {
            GlowGeometry.bulb(&scratch, at: spark.position, radius: 1.3, color: spark.color,
                              level: sim.alpha(of: spark) * context.opacity, haloScale: 4)
        }
        guard let buffer = ring.upload(scratch, frame: context.frameIndex, device: context.pipelines.device) else { return }
        var viewport = context.viewport
        context.encoder.setRenderPipelineState(context.pipelines.mesh)
        context.encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        context.encoder.setVertexBytes(&viewport, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        context.encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: scratch.count)
    }
}
