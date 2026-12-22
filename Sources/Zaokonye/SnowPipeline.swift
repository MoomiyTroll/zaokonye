import Foundation
import Metal
import simd
import SnowCore

// Platform-neutral GPU side of the snow, shared by the Mac overlay, diagnostics and the iPhone app.
//
// Frame layout (back to front) — `SnowPassStage` marks where extra passes (garlands, seasonal effects) go:
//   .background passes
//   far procedural snow field           (fieldVertex, no per-flake data)
//   frost                               (cached mesh, rebuilt when the cursor melts it or it grows a step)
//   splats, icicles                     (dynamic mesh)
//   drifts                              (cached mesh per surface, rebuilt only when a surface changes)
//   .afterSurfaces passes               ← garlands on window edges
//   drops, chunks, falling ice, shards  (dynamic mesh)
//   simulated particles                 (particleVertex: flakes, debris, petals, leaves, splashes, fireflies)
//   .afterParticles passes              ← seasonal particles with their own simulation
//   balls, snowmen                      (dynamic mesh)
//   near procedural snow field
//   .foreground passes

/// Simulated particle instance. Mirrors `ParticleInstance` in Snow.metal.
struct GPUParticle {
    var position: SIMD2<Float>
    /// Unit direction of the quad's u axis times stretch; (1, 0) = upright and round.
    var axis: SIMD2<Float>
    /// Half size of the quad in points.
    var radius: Float
    var opacity: Float
    var style: Float
    var param: Float
}

/// Mirrors `FieldUniforms` in Snow.metal (80 bytes).
struct FieldUniforms {
    var viewport: SIMD2<Float>
    var pointer: SIMD2<Float>
    var fall: Float
    var drift: Float
    var time: Float
    var fallRate: Float
    var windSpeed: Float
    var turbulence: Float
    var pointerPush: Float
    var opacity: Float
    var depthLow: Float
    var depthHigh: Float
    var depthBias: Float
    var sizeScale: Float
    var firstIndex: UInt32
    var seed: UInt32
    var kind: UInt32
    var pad: UInt32 = 0
}

/// Mirrors `FrameUniforms` in Snow.metal (fragment buffer 2).
struct FrameUniforms {
    var frostGrown: Float = 0
    var frostStrength: Float = 0
    var pad = SIMD2<Float>(0, 0)
}

enum SnowPassStage: Int, CaseIterable {
    case background, afterSurfaces, afterParticles, foreground
}

/// What an extra pass gets to draw with. Bindings set by the frame: fragment buffers 0 (time), 1 (tint),
/// 2 (FrameUniforms). A pass sets its own pipeline and vertex buffers; `pipelines` has the shared ones.
struct SnowPassContext {
    let encoder: MTLRenderCommandEncoder
    let pipelines: SnowPipelines
    let world: SnowWorld
    let viewport: SIMD2<Float>
    let opacity: Float
    let frameIndex: Int
}

/// An extra render pass, e.g. garlands along window edges. Register with `SnowFrameRenderer.passes`.
@MainActor
protocol SnowRenderPass: AnyObject {
    var stage: SnowPassStage { get }
    /// Whether the pass needs frames at the display rate right now (animation, interaction).
    var needsFastFrames: Bool { get }
    func encode(_ context: SnowPassContext)
}

extension SnowRenderPass {
    var needsFastFrames: Bool { false }
}

/// Render pipeline states built from Snow.metal.
final class SnowPipelines {
    let device: MTLDevice
    let mesh: MTLRenderPipelineState
    let particles: MTLRenderPipelineState
    let field: MTLRenderPipelineState

    init(device: MTLDevice, source: String, pixelFormat: MTLPixelFormat = .bgra8Unorm) throws {
        self.device = device
        let library = try device.makeLibrary(source: source, options: nil)
        func make(_ vertex: String, _ label: String) throws -> MTLRenderPipelineState {
            guard let vertexFunction = library.makeFunction(name: vertex),
                  let fragment = library.makeFunction(name: "snowFragment") else {
                throw NSError(domain: "Zaokonye", code: 1, userInfo: [NSLocalizedDescriptionKey: T("Snow.metal: нет функции \(vertex)", "Snow.metal: missing function \(vertex)")])
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = "Zaokonye / \(label)"
            descriptor.vertexFunction = vertexFunction
            descriptor.fragmentFunction = fragment
            descriptor.colorAttachments[0].pixelFormat = pixelFormat
            let blend = descriptor.colorAttachments[0]!
            blend.isBlendingEnabled = true
            blend.sourceRGBBlendFactor = .one
            blend.destinationRGBBlendFactor = .oneMinusSourceAlpha
            blend.sourceAlphaBlendFactor = .one
            blend.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        mesh = try make("snowVertex", "mesh")
        particles = try make("particleVertex", "particles")
        field = try make("fieldVertex", "field")
    }
}

/// Tracks which frames the GPU has finished, so cached buffers can be reused safely.
final class FrameFence: @unchecked Sendable {
    private let lock = NSLock()
    private var done = -1
    var completed: Int { lock.lock(); defer { lock.unlock() }; return done }
    func complete(_ frame: Int) { lock.lock(); if frame > done { done = frame }; lock.unlock() }
}

/// A vertex buffer that changes rarely. Rewrites go to a slot no frame in flight still reads.
final class CachedBuffer {
    private var slots: [(buffer: MTLBuffer, lastUsed: Int)] = []
    private var current: Int?
    private(set) var count = 0
    private(set) var uploads = 0

    var buffer: MTLBuffer? { current.map { slots[$0].buffer } }

    func upload<T>(_ items: [T], device: MTLDevice, frame: Int, completed: Int) {
        count = items.count
        guard !items.isEmpty else { return }
        let length = items.count * MemoryLayout<T>.stride
        uploads += 1
        var pick: Int?
        for k in slots.indices where k != current && slots[k].lastUsed <= completed && slots[k].buffer.length >= length {
            pick = k; break
        }
        if pick == nil {
            guard let buffer = device.makeBuffer(length: max(32_768, length * 3 / 2), options: .storageModeShared) else { count = 0; return }
            if slots.count < 3 {
                slots.append((buffer, -1)); pick = slots.count - 1
            } else if let free = slots.indices.first(where: { $0 != current && slots[$0].lastUsed <= completed }) {
                slots[free] = (buffer, -1); pick = free
            } else {
                slots.append((buffer, -1)); pick = slots.count - 1
            }
        }
        guard let index = pick else { return }
        items.withUnsafeBytes { source in
            if let base = source.baseAddress { memcpy(slots[index].buffer.contents(), base, length) }
        }
        current = index
    }

    func markUsed(frame: Int) { if let current { slots[current].lastUsed = frame } }
    func invalidate() { count = 0 }
}

/// Builds and encodes one frame of a SnowWorld. Owns all GPU buffers; nothing is allocated per frame once
/// the buffers have grown to the scene.
@MainActor
final class SnowFrameRenderer {
    let pipelines: SnowPipelines
    let world: SnowWorld
    let fence = FrameFence()
    /// Extra passes (garlands, seasonal effects), drawn at their stage.
    var passes: [SnowRenderPass] = []
    /// Multiplier for GPU field flake size (1 = default).
    var flakeScale: Float = 1

    private var dynamicBuffers: [MTLBuffer?] = [nil, nil, nil]
    private var particleBuffers: [MTLBuffer?] = [nil, nil, nil]
    private let drifts = CachedBuffer()
    private let frost = CachedBuffer()
    private var driftCache: [UInt32: DriftEntry] = [:]
    private var driftScratch: [GPUVertex] = []
    private var dynamicScratch: [GPUVertex] = []
    private var particleScratch: [GPUParticle] = []
    private var cachedOpacity: Float = -1
    private var driftLayer: SnowLayer = .snow
    private var frostKey = FrostKey()
    private var frostPointer: Point?
    private var frostBuiltAt = -1.0
    private(set) var frameIndex = 0
    /// Diagnostics: vertices and instances of the last frame.
    private(set) var stats = Stats()

    struct Stats {
        var meshVertices = 0, driftVertices = 0, frostVertices = 0, particles = 0, fieldFlakes = 0
        var driftUploads = 0, frostUploads = 0
        /// Bytes the CPU wrote into GPU buffers this frame.
        var bytesWritten = 0
    }

    private struct DriftEntry {
        var geometry: SurfaceGeometry
        var depths: [Double]
        var packed: [Double]
        var vertices: [GPUVertex]
        var seen = true
    }

    private struct FrostKey: Equatable {
        var visible = false
        var horizon = -1.0
        var melt: [Float] = []
    }

    init(pipelines: SnowPipelines, world: SnowWorld) {
        self.pipelines = pipelines; self.world = world
    }

    /// Frees cached geometry (memory warning). Buffers are rebuilt on the next frame.
    func purge() {
        dynamicBuffers = [nil, nil, nil]; particleBuffers = [nil, nil, nil]
        driftCache.removeAll(); drifts.invalidate(); frost.invalidate(); frostKey = FrostKey()
        driftScratch = []; dynamicScratch = []; particleScratch = []
    }

    /// Encodes the frame into `pass`. The caller commits; `command` gets the fence's completion handler.
    func encode(command: MTLCommandBuffer, pass: MTLRenderPassDescriptor, opacity: Double, tint: SIMD3<Float>,
                backdrop: [GPUVertex] = []) {
        let frame = frameIndex
        frameIndex += 1
        let fence = self.fence
        command.addCompletedHandler { _ in fence.complete(frame) }
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        let alpha = Float(opacity)
        let completed = fence.completed
        let device = pipelines.device
        var stats = Stats()

        if alpha != cachedOpacity {
            cachedOpacity = alpha
            driftCache.removeAll(); frostKey = FrostKey()
        }
        updateDrifts(opacity: alpha, frame: frame, completed: completed, stats: &stats)
        updateFrost(opacity: alpha, frame: frame, completed: completed, stats: &stats)

        // Dynamic geometry: one buffer, three ranges.
        dynamicScratch.removeAll(keepingCapacity: true)
        dynamicScratch.append(contentsOf: backdrop)
        let backdropRange = 0..<dynamicScratch.count
        SnowMesh.under(&dynamicScratch, world: world, opacity: alpha)
        let underRange = backdropRange.upperBound..<dynamicScratch.count
        SnowMesh.over(&dynamicScratch, world: world, opacity: alpha)
        let overRange = underRange.upperBound..<dynamicScratch.count
        SnowMesh.front(&dynamicScratch, world: world, opacity: alpha)
        let frontRange = overRange.upperBound..<dynamicScratch.count
        let slot = frame % 3
        let dynamic = write(dynamicScratch, into: &dynamicBuffers[slot], device: device, stats: &stats)

        particleScratch.removeAll(keepingCapacity: true)
        SnowMesh.particles(&particleScratch, world: world, opacity: alpha)
        SnowMesh.seasonalExtras(&particleScratch, world: world, opacity: alpha)
        let particles = write(particleScratch, into: &particleBuffers[slot], device: device, stats: &stats)

        var viewport = SIMD2<Float>(Float(world.width), Float(world.height))
        var time = Float(world.elapsed.truncatingRemainder(dividingBy: 2048))
        encoder.setFragmentBytes(&time, length: MemoryLayout<Float>.stride, index: 0)
        var tintValue = SIMD4<Float>(tint, 1)
        encoder.setFragmentBytes(&tintValue, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
        var uniforms = frameUniforms()
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 2)

        let context = SnowPassContext(encoder: encoder, pipelines: pipelines, world: world, viewport: viewport,
                                      opacity: alpha, frameIndex: frame)
        func runPasses(_ stage: SnowPassStage) {
            for pass in passes where pass.stage == stage { pass.encode(context) }
        }
        func drawMesh(_ buffer: MTLBuffer?, _ range: Range<Int>) {
            guard let buffer, !range.isEmpty else { return }
            encoder.setRenderPipelineState(pipelines.mesh)
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.setVertexBytes(&viewport, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: range.lowerBound, vertexCount: range.count)
        }
        let fields = world.snowFields
        func drawField(_ index: Int) {
            guard fields.indices.contains(index), fields[index].count > 0 else { return }
            var uniforms = fieldUniforms(fields[index], opacity: alpha)
            encoder.setRenderPipelineState(pipelines.field)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<FieldUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: fields[index].count)
            stats.fieldFlakes += fields[index].count
        }

        drawMesh(dynamic, backdropRange)
        runPasses(.background)
        drawField(0)
        if frost.count > 0 { drawMesh(frost.buffer, 0..<frost.count); frost.markUsed(frame: frame) }
        drawMesh(dynamic, underRange)
        if drifts.count > 0 { drawMesh(drifts.buffer, 0..<drifts.count); drifts.markUsed(frame: frame) }
        runPasses(.afterSurfaces)
        drawMesh(dynamic, overRange)
        if let particles, !particleScratch.isEmpty {
            encoder.setRenderPipelineState(pipelines.particles)
            encoder.setVertexBuffer(particles, offset: 0, index: 0)
            encoder.setVertexBytes(&viewport, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: particleScratch.count)
        }
        runPasses(.afterParticles)
        drawMesh(dynamic, frontRange)
        drawField(1)
        runPasses(.foreground)
        encoder.endEncoding()

        stats.meshVertices = dynamicScratch.count + drifts.count + frost.count
        stats.driftVertices = drifts.count; stats.frostVertices = frost.count
        stats.particles = particleScratch.count
        self.stats = stats
    }

    /// True while something on screen moves fast enough to deserve the display rate.
    var wantsFastFrames: Bool {
        if passes.contains(where: \.needsFastFrames) { return true }
        if world.draggingID != nil || world.carving || world.holdingSnowman { return true }
        if !world.chunks.isEmpty || !world.fallingIcicles.isEmpty || !world.shards.isEmpty { return true }
        if world.balls.contains(where: { $0.thrown || $0.velocity.y != 0 || $0.velocity.x != 0 }) { return true }
        if world.particles.contains(where: \.debris) { return true }
        // Petals blown off, leaves rustled, a season switching (rain, calm leaves and fireflies stay calm).
        if world.elapsed < world.seasonalFastUntil { return true }
        return world.snowmen.contains { $0.state != .idle && $0.state != .sitting }
    }

    // MARK: Building

    private func write<T>(_ items: [T], into slot: inout MTLBuffer?, device: MTLDevice, stats: inout Stats) -> MTLBuffer? {
        guard !items.isEmpty else { return slot }
        let length = items.count * MemoryLayout<T>.stride
        if slot == nil || slot!.length < length {
            slot = device.makeBuffer(length: max(65_536, length * 2), options: .storageModeShared)
        }
        guard let buffer = slot else { return nil }
        items.withUnsafeBytes { source in
            if let base = source.baseAddress { memcpy(buffer.contents(), base, length) }
        }
        stats.bytesWritten += length
        return buffer
    }

    private func updateDrifts(opacity: Float, frame: Int, completed: Int, stats: inout Stats) {
        // Snow and petals mesh with different materials.
        if world.layer != driftLayer { driftLayer = world.layer; driftCache.removeAll() }
        guard world.configuration.accumulation else {
            if drifts.count > 0 { drifts.invalidate(); driftCache.removeAll() }
            return
        }
        var changed = false
        for key in driftCache.keys { driftCache[key]?.seen = false }
        for surface in world.surfaces {
            let id = surface.geometry.id
            if var entry = driftCache[id], entry.geometry == surface.geometry, entry.depths == surface.depths,
               entry.packed == surface.packed {
                entry.seen = true
                driftCache[id] = entry
                continue
            }
            var vertices = driftCache[id]?.vertices ?? []
            vertices.removeAll(keepingCapacity: true)
            SnowMesh.drift(&vertices, surface: surface, world: world, opacity: opacity)
            driftCache[id] = DriftEntry(geometry: surface.geometry, depths: surface.depths, packed: surface.packed, vertices: vertices)
            changed = true
        }
        let stale = driftCache.filter { !$0.value.seen }.map(\.key)
        if !stale.isEmpty { changed = true; for key in stale { driftCache.removeValue(forKey: key) } }
        guard changed else { return }
        driftScratch.removeAll(keepingCapacity: true)
        // Surfaces are drawn in world order (top to bottom), as before.
        for surface in world.surfaces { if let entry = driftCache[surface.geometry.id] { driftScratch.append(contentsOf: entry.vertices) } }
        drifts.upload(driftScratch, device: pipelines.device, frame: frame, completed: completed)
        stats.driftUploads += 1
        stats.bytesWritten += driftScratch.count * MemoryLayout<GPUVertex>.stride
    }

    private func updateFrost(opacity: Float, frame: Int, completed: Int, stats: inout Stats) {
        let visible = world.configuration.frost && world.frostLevel > 0.001
        guard visible else {
            if frostKey.visible { frost.invalidate(); frostKey = FrostKey() }
            return
        }
        // Strokes and haze are revealed in the shader; the mesh only covers what grows within the next step.
        let grown = world.frostLevel * 1.06
        let horizon = min(1.2, (grown / 0.1).rounded(.down) * 0.1 + 0.2)
        let melt = world.frostMeltField
        if frostKey.visible, frostKey.horizon == horizon, frostKey.melt == melt { return }
        // Melt holes regrow every frame while the Mac idles: a few rebuilds a second are plenty for that,
        // while the cursor carving a hole gets one per frame.
        let pointerMoved = world.pointer != frostPointer
        if frostKey.visible, frostKey.horizon == horizon, !pointerMoved, world.elapsed - frostBuiltAt < 0.2 { return }
        frostPointer = world.pointer; frostBuiltAt = world.elapsed
        frostKey = FrostKey(visible: true, horizon: horizon, melt: melt)
        driftScratch.removeAll(keepingCapacity: true)
        SnowMesh.frost(&driftScratch, world: world, opacity: opacity, horizon: horizon)
        frost.upload(driftScratch, device: pipelines.device, frame: frame, completed: completed)
        stats.frostUploads += 1
        stats.bytesWritten += driftScratch.count * MemoryLayout<GPUVertex>.stride
    }

    private func frameUniforms() -> FrameUniforms {
        let level = world.configuration.frost ? world.frostLevel : 0
        let t = min(1, max(0, level / 0.5))
        return FrameUniforms(frostGrown: Float(level * 1.06), frostStrength: Float(t * t * (3 - 2 * t) * 0.13))
    }

    private func fieldUniforms(_ field: SnowField, opacity: Float) -> FieldUniforms {
        let state = world.field
        let pointer = world.pointer ?? Point(-10_000, -10_000)
        let fade = world.seasonFade
        return FieldUniforms(viewport: SIMD2(Float(world.width), Float(world.height)),
                             pointer: SIMD2(Float(pointer.x), Float(pointer.y)),
                             fall: Float(state.fall), drift: Float(state.drift), time: Float(state.time),
                             fallRate: Float(state.fallRate), windSpeed: Float(state.windSpeed),
                             turbulence: Float(state.turbulence), pointerPush: Float(world.pointerPush),
                             opacity: opacity * Float(fade * fade * (3 - 2 * fade)), depthLow: Float(field.depthLow), depthHigh: Float(field.depthHigh),
                             depthBias: Float(field.depthBias), sizeScale: flakeScale,
                             firstIndex: field.firstIndex, seed: field.seed, kind: field.kind.rawValue)
    }
}
