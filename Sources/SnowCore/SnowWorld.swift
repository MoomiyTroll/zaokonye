import Foundation

public enum Snowfall: String, Codable, CaseIterable, Sendable {
    case light, steady, blizzard
    public var title: String {
        switch self { case .light: return T("Лёгкий", "Light"); case .steady: return T("Ровный", "Steady"); case .blizzard: return T("Метель", "Blizzard") }
    }
    /// Simulated flakes born per second (per 1.25 M square points). These are the few that land on drifts
    /// and react to the mitten; the bulk of the snowfall is drawn by the GPU (`snowFields`).
    public var birthRate: Double {
        switch self { case .light: return 10; case .steady: return 18; case .blizzard: return 40 }
    }
    public var speed: Double {
        switch self { case .light: return 0.7; case .steady: return 1; case .blizzard: return 1.9 }
    }
}

public enum SnowTool: String, Codable, CaseIterable, Sendable {
    case mitten, shovel, snowball, finger
    public var title: String {
        switch self { case .mitten: return T("Варежка", "Mitten"); case .shovel: return T("Лопата", "Shovel"); case .snowball: return T("Снежки", "Snowballs"); case .finger: return T("Палец", "Finger") }
    }
    public var symbol: String {
        switch self { case .mitten: return "hand.draw"; case .shovel: return "square.stack.3d.down.right"; case .snowball: return "circle.dotted.circle"; case .finger: return "hand.point.up.left" }
    }
    public var hint: String {
        switch self {
        case .mitten: return T("Сталкивайте снег курсором — сугроб падает кусками.", "Push snow with the cursor and the drift falls in chunks.")
        case .shovel: return T("Проведите по сугробу, чтобы расчистить широкую полосу.", "Sweep along a drift to clear a wide strip.")
        case .snowball: return T("Тяните снег вдоль края окна. Сложите три шара в снеговика.", "Drag snow along a window edge. Stack three balls into a snowman.")
        case .finger: return T("Проведите по сугробу с зажатой кнопкой — останется узкая борозда.", "Hold the button and draw a thin groove in the drift.")
        }
    }
}

public struct SnowConfiguration: Sendable {
    public var snowfall: Snowfall = .steady
    public var wind = Point()
    public var accumulation = true
    public var maxDepth: Double = 22
    public var quality: Double = 1
    /// Drifts on the active window slowly thaw and drip.
    public var melting = true
    /// Icicles grow from the top edge of windows and the Dock under long-standing drifts.
    public var icicles = true
    /// Frost creeps in from the screen corners while the Mac is idle.
    public var frost = true
    /// The snowman is alive: walks, hops, climbs onto windows, can be knocked off and reassembles.
    public var livingSnowman = true
    /// What falls and what settles: snow (winter), sakura petals, warm rain, maple leaves. Icicles, frost
    /// and snowmen are winter-only.
    public var season: SnowSeason = .winter
    /// Local night (20:00–06:00): fireflies come out in summer.
    public var night = false
    public init() {}
}

public struct SnowParticle: Sendable {
    public var position: Point
    public var velocity: Point
    public var radius: Double
    public var opacity: Double
    public var phase: Double
    public var debris: Bool
    public var lifetime: Double
    /// Snow (flakes and debris puffs) or a seasonal kind: a flying petal, leaf or rain splash droplet.
    public var kind: ParticleKind = .snow
    /// Rotation in radians (petals and leaves).
    public var angle: Double = 0
    var spin: Double = 0
    /// Seconds before a lifted leaf may settle again (infinite while it blows away).
    var settleDelay: Double = 0
}

public struct SnowSurface: Sendable {
    public var geometry: SurfaceGeometry
    public var depths: [Double]
    /// 0 … 1 per bin: snow pressed by the finger tool keeps its shape instead of settling.
    public internal(set) var packed: [Double]
    /// Smoothed window velocity, points per second.
    public internal(set) var velocity = Point()
    /// Seconds this drift has stood with real snow on it (drives icicles).
    public internal(set) var age = 0.0
    /// Decaying count of recent direction reversals.
    public internal(set) var shake = 0.0
    var pendingShift = Point()
    var lastSign = (x: 0, y: 0)
    var spill = 0.0
    /// Per bin: 1 open sky, 0.1 sheltered by an edge above, 0 covered (analytic accumulation).
    var exposure: [Double]
    init(geometry: SurfaceGeometry, depths: [Double]) {
        self.geometry = geometry; self.depths = depths
        packed = Array(repeating: 0, count: depths.count)
        exposure = geometry.exposed.map { $0 ? 1 : 0 }
    }
    public func height(at x: Double) -> Double? {
        guard let i = geometry.bin(at: x), geometry.exposed[i] else { return nil }
        return geometry.y - depths[i]
    }
}

public struct Snowball: Sendable {
    public var id: UInt64
    public var position: Point
    public var radius: Double
    public var velocity = Point()
    public var surfaceID: UInt32?
    public var supportingBall: UInt64?
    /// In flight after a throw: flies toward the glass and splats.
    public internal(set) var thrown = false
    /// 0 … 1 progress of a throw towards the glass.
    public internal(set) var flight = 0.0
    /// Snowman head: −1 looks left, 1 looks right; eased so the carrot turns.
    public internal(set) var facing = 1.0
    var flightDuration = 0.5
    var ignoredSurfaceID: UInt32?
    var ignoreTimer = 0.0
    /// Perspective shrink while a thrown ball travels away.
    public var depthScale: Double { thrown ? 1 - 0.3 * flight : 1 }
    init(id: UInt64, position: Point, radius: Double, surfaceID: UInt32? = nil) {
        self.id = id; self.position = position; self.radius = radius; self.surfaceID = surfaceID
    }
}

struct RandomSource {
    var state: UInt64
    mutating func unit() -> Double {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return Double(state >> 11) / Double(UInt64(1) << 53)
    }
    mutating func value(_ lower: Double, _ upper: Double) -> Double { lower + unit() * (upper - lower) }
}

/// All coordinates are logical points with a top-left origin, independent of the UI and GPU.
public final class SnowWorld {
    var pendingEvents: [SnowEvent] = []
    /// Winter seconds each window has been on screen (eaves icicles).
    var windowWinterAge: [UInt32: Double] = [:]
    public let width: Double
    public let height: Double
    public var configuration = SnowConfiguration()
    public internal(set) var particles: [SnowParticle] = []
    public internal(set) var surfaces: [SnowSurface] = []
    public internal(set) var balls: [Snowball] = []
    /// Living snowmen (`configuration.livingSnowman`). Their balls leave `balls` when they come alive,
    /// so `snowmanHeads` lists only static stacks.
    public internal(set) var snowmen: [SnowmanCharacter] = []
    var heldSnowmanID: UInt64?
    var pendingLife: [UInt64: Double] = [:]
    var lifeRandom = RandomSource(state: 0x534E_4F57_4D41_4E)
    public var chunks: [SnowChunk] { chunkSystem.chunks }
    public internal(set) var elapsed: Double = 0
    public internal(set) var draggingID: UInt64?
    /// Frontmost application window; its drift thaws when `configuration.melting` is on.
    public var activeSurfaceID: UInt32?
    /// Speeds up icicle ageing and growth (diagnostics, demos). 1 = real time.
    public var icicleTimeScale = 1.0
    /// Seconds of no input at all before frost starts to creep in.
    public var frostDelay = 120.0
    /// Seconds frost needs to reach its full extent.
    public var frostGrowthDuration = 60.0
    public internal(set) var icicles: [Icicle] = []
    public internal(set) var fallingIcicles: [FallingIcicle] = []
    public internal(set) var shards: [IceShard] = []
    public internal(set) var drops: [WaterDrop] = []
    public internal(set) var splats: [SnowSplat] = []
    public internal(set) var frostLevel = 0.0
    public internal(set) var frostSegments: [FrostSegment] = []
    /// Cursor in this world's coordinates (may lie outside it on another display).
    public internal(set) var pointer: Point?
    public internal(set) var carving = false
    var random: RandomSource
    var winterRandom: RandomSource
    let chunkSystem: SnowChunkSystem
    private var birthBudget = 0.0
    var nextBallID: UInt64 = 1
    var nextWinterID: UInt64 = 1
    private var lastDrag = Point()
    private var dragOffset = Point()
    private var dragStartY = 0.0
    private var dragLifted = false
    var dragSamples: [(point: Point, time: Double)] = []
    var lastCarve = Point()
    var step = 0
    var meltDropTimer = 3.0
    var frostMelt: [Float] = []
    var frostColumns = 0
    var inputIdle = 0.0
    var strongInputAge = Double.infinity
    var pointerTravel = 0.0
    /// Clocks of the GPU snowfall (`snowFields`).
    public internal(set) var field = SnowFieldState()
    /// 0 … 1: the mitten pushes GPU flakes away from the cursor while it moves.
    public internal(set) var pointerPush = 0.0
    /// Living snowmen keep the tops of their hats below this y (e.g. under a header on iPhone).
    public var characterCeiling = 0.0
    /// Height of the menu bar (Mac): drifts never rise into it and the overlay never takes clicks there.
    public var topInset = 0.0
    /// Surfaces that never grow icicles (the Dock).
    public var icicleFreeSurfaceIDs: Set<UInt32> = []
    /// Drifts of windows that left the screen (other Space, minimised, hidden), restored when they return.
    var retired: [UInt32: RetiredDrift] = [:]
    static let retiredLifetime = 30.0 * 60
    static let retiredLimit = 64
    let fieldSeed: UInt32
    // Seasons (SnowWorld+Seasons.swift).
    /// What the drift heightmap holds: snow, or a thin layer of sakura petals.
    public internal(set) var layer: SnowLayer = .snow
    /// Autumn leaves lying one by one on window tops.
    public internal(set) var leaves: [SettledLeaf] = []
    /// Summer-night fireflies.
    public internal(set) var fireflies: [Firefly] = []
    /// 0 … 1: the GPU field of a new season fades in after a switch.
    public internal(set) var seasonFade = 1.0
    /// 0 … 1: snowmen and snowballs melting away outside winter.
    public internal(set) var snowmanMelt = 0.0
    /// Seasonal interaction (petals blown, leaves rustled) wants display-rate frames until then.
    public internal(set) var seasonalFastUntil = -Double.infinity
    var appliedSeason: SnowSeason = .winter
    var layerClearing = false
    var layerCheckTimer = 0.0
    var seasonRandom: RandomSource
    var splashBudget = 0.0
    var leafBudget = 0.0
    var faceDropTimer = 1.0
    var petalShedTimer = 0.0
    var seasonDropTimer = 0.0
    var shelterSlant = 0.0
    var accumulationTimer = 0.0
    var settleTimer = 0.0
    /// Last time something reshaped a drift by hand (brush, drag, groove, chunk, shake): drifts settle at
    /// 15 Hz for a few seconds after that, otherwise in the 4 Hz batch.
    var lastDisturbance = -Double.infinity
    /// Landed simulated flakes, applied to the drifts in the next batch.
    var pendingDeposits: [(id: UInt32, bin: Int, amount: Double)] = []

    func markDisturbed() { lastDisturbance = elapsed }
    static let frostCell = 20.0
    let frostSeed: UInt64

    struct RetiredDrift {
        var depths: [Double]
        var packed: [Double]
        var age: Double
        var retiredAt: Double
    }

    public init(width: Double, height: Double, seed: UInt64 = 0x57494E544552) {
        self.width = max(1, width); self.height = max(1, height)
        random = RandomSource(state: seed == 0 ? 1 : seed)
        winterRandom = RandomSource(state: (seed ^ 0x49434943) | 1)
        seasonRandom = RandomSource(state: (seed ^ 0x5345_4153_4F4E) | 1)
        frostSeed = (seed &* 0x9E37_79B9) ^ 0x46524F5354
        chunkSystem = SnowChunkSystem(seed: seed ^ 0x534E4F574348554E)
        fieldSeed = UInt32(truncatingIfNeeded: seed ^ (seed >> 32))
    }

    public func warmStart() {
        guard configuration.season == .winter else {
            if configuration.season == .autumn {
                for _ in 0..<8 { spawnFallingLeaves(dt: 3); if let k = particles.indices.last { particles[k].position.y = random.value(0, height * 0.8) } }
            }
            return
        }
        let count = Int(min(500, width * height / 7000) * configuration.quality)
        for _ in 0..<count { spawn(scattered: true) }
    }

    public func setSurfaces(_ geometries: [SurfaceGeometry]) {
        let old = Dictionary(surfaces.map { ($0.geometry.id, $0) }, uniquingKeysWith: { a, _ in a })
        surfaces = geometries.map { geometry in
            var surface = SnowSurface(geometry: geometry, depths: Array(repeating: 0.0, count: geometry.binCount))
            if let previous = old[geometry.id] {
                for i in surface.depths.indices {
                    // Resample by relative width when a window is resized.
                    let index = min(previous.depths.count - 1,
                                    Int(Double(i) / Double(max(1, surface.depths.count - 1)) * Double(previous.depths.count - 1)))
                    surface.depths[i] = geometry.exposed[i] ? previous.depths[index] : 0
                    surface.packed[i] = previous.packed[index]
                }
                surface.velocity = previous.velocity; surface.age = previous.age; surface.shake = previous.shake
                surface.lastSign = previous.lastSign; surface.spill = previous.spill
                // Motion is converted to velocity once per simulation step. A jump larger than a
                // fast drag between two reads is a Space switch or display change, not motion.
                let shift = Point(geometry.x - previous.geometry.x, geometry.y - previous.geometry.y)
                let pending = Point(previous.pendingShift.x + shift.x, previous.pendingShift.y + shift.y)
                surface.pendingShift = hypot(shift.x, shift.y) > 260 ? Point() : pending
            }
            if old[geometry.id] == nil, geometry.id != 0, let saved = retired.removeValue(forKey: geometry.id) {
                // The window is back (Space switch, unminimised): its drift comes back with it.
                let n = surface.depths.count, m = saved.depths.count
                for i in 0..<n where m > 0 {
                    let index = min(m - 1, Int(Double(i) / Double(max(1, n - 1)) * Double(m - 1)))
                    surface.depths[i] = geometry.exposed[i] ? saved.depths[index] : 0
                    surface.packed[i] = saved.packed[index]
                }
                surface.age = saved.age
            }
            return surface
        }
        let current = Set(geometries.map(\.id))
        for (id, previous) in old where id != 0 && !current.contains(id) && previous.depths.contains(where: { $0 > 0.5 }) {
            retired[id] = RetiredDrift(depths: previous.depths, packed: previous.packed, age: previous.age, retiredAt: elapsed)
        }
        if !retired.isEmpty {
            retired = retired.filter { elapsed - $0.value.retiredAt < Self.retiredLifetime }
            if retired.count > Self.retiredLimit {
                let keep = retired.sorted { $0.value.retiredAt > $1.value.retiredAt }.prefix(Self.retiredLimit)
                retired = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
            }
        }
        for i in balls.indices {
            guard let id = balls[i].surfaceID, let previous = old[id] else { continue }
            if let current = surfaces.first(where: { $0.geometry.id == id }) {
                balls[i].position.x += current.geometry.x - previous.geometry.x
                balls[i].position.y += current.geometry.y - previous.geometry.y
            } else { balls[i].surfaceID = nil }
        }
        // Living snowmen and their resting pieces ride along with their windows.
        for i in snowmen.indices {
            if let id = snowmen[i].surfaceID, id != 0, let previous = old[id],
               let current = surfaces.first(where: { $0.geometry.id == id }), snowmen[i].state.isGrounded || snowmen[i].state == .assembling {
                let dx = current.geometry.x - previous.geometry.x, dy = current.geometry.y - previous.geometry.y
                snowmen[i].foot.x += dx; snowmen[i].foot.y += dy
                for k in snowmen[i].pieces.indices {
                    snowmen[i].pieces[k].position.x += dx; snowmen[i].pieces[k].position.y += dy
                    snowmen[i].pieces[k].start.x += dx; snowmen[i].pieces[k].start.y += dy
                }
            }
            for k in snowmen[i].pieces.indices {
                guard let id = snowmen[i].pieces[k].surfaceID, id != 0, let previous = old[id],
                      snowmen[i].state == .shattered else { continue }
                if let current = surfaces.first(where: { $0.geometry.id == id }) {
                    snowmen[i].pieces[k].position.x += current.geometry.x - previous.geometry.x
                    snowmen[i].pieces[k].position.y += current.geometry.y - previous.geometry.y
                } else { snowmen[i].pieces[k].surfaceID = nil }
            }
        }
        updateExposure()
    }

    public func seedSnow(depth: Double = 10) {
        guard seedSeason(depth: depth) else { return }
        let depth = layer == .petals ? min(depth, Self.petalLayerDepth * 0.92) : depth
        for s in surfaces.indices {
            for i in surfaces[s].depths.indices {
                let wave = 0.72 + 0.18 * sin(Double(i) * 0.14) + 0.1 * cos(Double(i) * 0.37)
                let headroom = topInset > 0 ? max(0, surfaces[s].geometry.y - topInset - 2) : .infinity
                surfaces[s].depths[i] = surfaces[s].geometry.exposed[i] ? min(layerMaxDepth, headroom, depth * wave) : 0
            }
        }
    }

    public func clear() {
        for i in surfaces.indices {
            surfaces[i].depths = Array(repeating: 0, count: surfaces[i].depths.count)
            surfaces[i].packed = Array(repeating: 0, count: surfaces[i].depths.count)
            surfaces[i].age = 0; surfaces[i].spill = 0
        }
        balls.removeAll(); draggingID = nil; carving = false
        snowmen.removeAll(); heldSnowmanID = nil; pendingLife.removeAll()
        retired.removeAll(); pendingDeposits.removeAll()
        chunkSystem.clear()
        particles.removeAll(where: \.debris)
        icicles.removeAll(); fallingIcicles.removeAll(); shards.removeAll(); drops.removeAll(); splats.removeAll()
        leaves.removeAll(); snowmanMelt = 0; layerClearing = false
    }

    public func update(delta: Double) {
        guard delta.isFinite, delta > 0 else { return }
        let dt = min(delta, 1.0 / 25)
        elapsed += dt; step += 1
        updateField(dt: dt)
        updateSeason(dt: dt)
        let winter = configuration.season == .winter
        let area = min(3.5, max(0.22, width * height / 1_250_000))
        // Simulated flakes (the ones that land and react to the mitten) only fall in winter.
        birthBudget += winter ? configuration.snowfall.birthRate * area * configuration.quality * dt : 0
        let births = Int(birthBudget)
        birthBudget -= Double(births)
        let limit = Int(1200 * configuration.quality)
        for _ in 0..<min(births, max(0, limit - particles.count)) { spawn(scattered: false) }

        // In-place compaction: no per-frame allocation.
        let windX = effectiveWind.x * 160
        let settles = snowSettles
        var kept = 0
        for index in particles.indices {
            var particle = particles[index]
            let before = particle.position
            if particle.kind != .snow {
                if stepSeasonal(&particle, from: before, dt: dt, windX: windX) { particles[kept] = particle; kept += 1 }
                continue
            }
            if particle.debris {
                particle.velocity.y += 220 * dt
                particle.lifetime -= dt
                particle.opacity = min(particle.opacity, particle.lifetime * 1.4)
                particle.position.x += particle.velocity.x * dt
                particle.position.y += particle.velocity.y * dt
            } else {
                let sway = sin(elapsed * 0.8 + particle.phase) * (9 + particle.radius * 4)
                particle.position.x += (particle.velocity.x + windX + sway) * dt
                particle.position.y += max(10, particle.velocity.y * configuration.snowfall.speed + configuration.wind.y * 45) * dt
                if particle.position.x < -12 { particle.position.x = width + 10 }
                if particle.position.x > width + 12 { particle.position.x = -10 }
                // Flakes still in the air when winter ends fade out (their lifetime is cut on the switch).
                if particle.lifetime < 100 {
                    particle.lifetime -= dt
                    particle.opacity = min(particle.opacity, max(0, particle.lifetime))
                }
                if settles, deposit(from: before, particle: particle) { continue }
            }
            if particle.position.y < height + 20, particle.lifetime > 0 { particles[kept] = particle; kept += 1 }
        }
        if kept < particles.count { particles.removeLast(particles.count - kept) }
        updateSurfaceMotion(dt: dt)
        // Slow surface processes run on a fixed real-time cadence, independent of the frame rate, and in
        // batches so drifts change (and their cached meshes rebuild) a few times a second, not every frame.
        let busy = elapsed - lastDisturbance < 3
        settleTimer += dt
        if busy, settleTimer >= 1.0 / 15 { settleTimer = 0; settlePiles(flowScale: 1) }
        accumulationTimer += dt
        if accumulationTimer >= 0.25 {
            let span = accumulationTimer
            accumulationTimer = 0
            if !busy { settleTimer = 0; settlePiles(flowScale: min(3.75, span * 15)) }
            applyPendingDeposits()
            if abs(shelterSlant - max(-3, min(3, effectiveWind.x * 160 / max(20, 60 * fieldFallRate)))) > 0.15 { updateExposure() }
            if configuration.accumulation { accumulate(dt: span) }
            updateThaw(dt: span)
            updateSeasonBatch(dt: span)
        }
        updateBalls(dt: dt)
        let impacts = chunkSystem.update(delta: dt, surfaces: surfaces, width: width, height: height, wind: configuration.wind)
        for impact in impacts {
            emit(.chunkLanded(at: impact.position, size: impact.area))
            if snowSettles { depositChunk(impact) }
            for _ in 0..<min(4, max(1, Int(impact.area / 40))) { burst(at: impact.position) }
        }
        updateIcicles(dt: dt)
        updateIce(dt: dt)
        updateDrops(dt: dt)
        updateSplats(dt: dt)
        updateFrost(dt: dt)
        updateSnowmen(dt: dt)
        updateSeasonalLife(dt: dt)
    }

    public func brush(at p: Point, tool: SnowTool, velocity: Point = Point()) {
        guard tool == .mitten || tool == .shovel, p.x >= 0, p.x <= width, p.y >= 0, p.y <= height else { return }
        let radius = tool == .shovel ? 85.0 : 29.0
        var dust: [Point] = []
        var scraped = 0.0
        let petals = layer == .petals
        for s in surfaces.indices {
            let geometry = surfaces[s].geometry
            guard abs(p.y - geometry.y) < radius + configuration.maxDepth else { continue }
            var removedSamples: [RemovedSnowSample] = []
            for i in surfaces[s].depths.indices where surfaces[s].depths[i] > 0.1 {
                let x = geometry.x + Double(i) * SurfaceGeometry.spacing
                let top = Point(x, geometry.y - surfaces[s].depths[i] * 0.5)
                let distance = p.distance(to: top)
                if distance < radius {
                    let oldTop = geometry.y - surfaces[s].depths[i]
                    let removed = surfaces[s].depths[i] * (1 - distance / radius)
                    surfaces[s].depths[i] -= removed
                    scraped += removed
                    if removed > 0.6 {
                        removedSamples.append(RemovedSnowSample(x: x, top: oldTop, bottom: geometry.y - surfaces[s].depths[i]))
                    }
                    if dust.count < 8, removed > 0.3, i % 4 == 0 { dust.append(top) }
                }
            }
            // Petals don't break off in slabs: they fly up (below).
            if !petals { chunkSystem.detach(removedSamples, surfaceID: geometry.id, cursor: p, velocity: velocity, tool: tool) }
        }
        if scraped > 0 { markDisturbed() }
        if petals {
            scatterPetals(from: dust, removed: scraped, cursor: p, velocity: velocity)
            if tool == .mitten { pointerPush = 1 }
            return
        }
        for point in dust { burst(at: point) }
        // One scrape event per brush stroke step: summed removed depth, 0 … 40 for the sound engine.
        if scraped > 1.5 { emit(.scraped(at: p, amount: min(40, scraped))) }
        if tool == .mitten {
            pointerPush = 1
            for i in particles.indices where !particles[i].debris && particles[i].position.distance(to: p) < 42 {
                let direction = particles[i].position.x >= p.x ? 1.0 : -1.0
                particles[i].position.x += direction * 4
            }
        }
    }

    /// Whether the overlay should take the mouse at `p`. Drifts, balls, icicles and the living snowman take
    /// clicks with the snowball and finger tools; with the mitten and shovel only while `alternate` (⌥) is held,
    /// so icicles over tabs, title bars and the Dock never swallow ordinary clicks. Never inside `topInset`.
    public func hitTest(_ p: Point, tool: SnowTool = .snowball, alternate: Bool = false) -> Bool {
        if draggingID != nil || carving || heldSnowmanID != nil { return true }
        guard p.y >= topInset else { return false }
        let grabbing = tool == .snowball || tool == .finger
        if grabbing || alternate {
            if icicleIndex(at: p) != nil { return true }
            if !snowmen.isEmpty, snowmanIndex(at: p) != nil { return true }
        }
        guard grabbing else { return false }
        if tool == .snowball, balls.contains(where: { $0.position.distance(to: p) < $0.radius + 5 }) { return true }
        // Petals can't be rolled or carved: clicks pass through to the window.
        guard layer == .snow else { return false }
        return surfaces.contains { surface in
            guard let i = surface.geometry.bin(at: p.x), surface.geometry.exposed[i], surface.depths[i] > 1 else { return false }
            return p.y > surface.geometry.y - surface.depths[i] - 8 && p.y < surface.geometry.y + 3
        }
    }

    @discardableResult public func beginDrag(at p: Point, time: Double? = nil) -> Bool {
        if let ball = balls.reversed().first(where: { $0.position.distance(to: p) <= $0.radius + 5 }) {
            draggingID = ball.id
            dragOffset = Point(ball.position.x - p.x, ball.position.y - p.y)
        } else if layer == .snow, configuration.season == .winter, let surface = surfaces.first(where: {
            guard let i = $0.geometry.bin(at: p.x) else { return false }
            return $0.geometry.exposed[i] && $0.depths[i] > 1 && abs(p.y - $0.geometry.y) < $0.depths[i] + 12
        }) {
            guard balls.count < 36 else { return false }
            let radius = 7.0
            let ball = Snowball(id: nextBallID, position: Point(p.x, surface.geometry.y - radius - 2),
                                radius: radius, surfaceID: surface.geometry.id)
            nextBallID += 1
            balls.append(ball); draggingID = ball.id
            dragOffset = Point(0, ball.position.y - p.y)
        } else { return false }
        lastDrag = p
        dragStartY = p.y; dragLifted = false
        dragSamples = [(p, time ?? elapsed)]
        return true
    }

    public func drag(to p: Point, time: Double? = nil) {
        guard let id = draggingID, let b = balls.firstIndex(where: { $0.id == id }) else { return }
        dragSamples.append((p, time ?? elapsed))
        if dragSamples.count > 8 { dragSamples.removeFirst(dragSamples.count - 8) }
        let distance = min(80, abs(p.x - lastDrag.x))
        if abs(p.y - dragStartY) > 14 { dragLifted = true }
        balls[b].position = Point(min(width - balls[b].radius, max(balls[b].radius, p.x + dragOffset.x)),
                                  p.y + dragOffset.y)
        balls[b].surfaceID = nil; balls[b].supportingBall = nil
        if distance > 0.5 && !dragLifted {
            markDisturbed()
            for s in surfaces.indices {
                guard abs(p.y - surfaces[s].geometry.y) < 34,
                      let i = surfaces[s].geometry.bin(at: p.x), surfaces[s].geometry.exposed[i] else { continue }
                var volume = 0.0
                for j in max(0, i - 3)...min(surfaces[s].depths.count - 1, i + 3) {
                    let removed = min(surfaces[s].depths[j], distance * 0.32)
                    surfaces[s].depths[j] -= removed; volume += removed * SurfaceGeometry.spacing
                }
                balls[b].radius = min(44, sqrt(balls[b].radius * balls[b].radius + volume * 0.35))
                balls[b].position.y = surfaces[s].geometry.y - balls[b].radius
                balls[b].surfaceID = surfaces[s].geometry.id
            }
        }
        balls[b].velocity = Point()
        lastDrag = p
    }

    public func endDrag(time: Double? = nil) {
        guard let id = draggingID, let b = balls.firstIndex(where: { $0.id == id }) else { draggingID = nil; return }
        if let velocity = releaseVelocity(at: time ?? elapsed) {
            let speed = hypot(velocity.x, velocity.y)
            if speed > 380 && (dragLifted || speed > 1100) {
                throwBall(b, velocity: velocity); draggingID = nil; return
            }
        }
        let candidate = balls[b]
        // Magnetism makes hand-built stacks stable without precise pixel placement.
        let support = balls.filter {
            $0.id != id && !dependsOn($0, ballID: id) && $0.position.y > candidate.position.y &&
            abs($0.position.x - candidate.position.x) < max(20, $0.radius * 0.95) &&
            abs(($0.position.y - $0.radius) - (candidate.position.y + candidate.radius)) < 34
        }.min { $0.position.distance(to: candidate.position) < $1.position.distance(to: candidate.position) }
        if let support {
            balls[b].position = Point(support.position.x, support.position.y - support.radius - candidate.radius + 1)
            balls[b].supportingBall = support.id; balls[b].surfaceID = nil
        }
        draggingID = nil
    }

    public var snowmanHeads: [Snowball] {
        balls.filter { head in
            guard let midID = head.supportingBall, let middle = balls.first(where: { $0.id == midID }),
                  middle.supportingBall != nil,
                  !balls.contains(where: { $0.supportingBall == head.id }) else { return false }
            return true
        }
    }

    func spawn(scattered: Bool) {
        let radius = random.value(0.8, 3.2)
        particles.append(SnowParticle(position: Point(random.value(0, width), scattered ? random.value(0, height) : -6),
            velocity: Point(random.value(-9, 9), random.value(24, 62) + radius * 9), radius: radius,
            opacity: random.value(0.35, 0.88), phase: random.value(0, .pi * 2), debris: false, lifetime: 1000))
    }

    private func deposit(from before: Point, particle: SnowParticle) -> Bool {
        for s in surfaces.indices {
            guard let i = surfaces[s].geometry.bin(at: particle.position.x), surfaces[s].geometry.exposed[i] else { continue }
            let top = surfaces[s].geometry.y - surfaces[s].depths[i]
            guard before.y <= top, particle.position.y >= top else { continue }
            // Applied in the next batch: a single flake is a fraction of a point, a quarter second later.
            if pendingDeposits.count < 4096 { pendingDeposits.append((surfaces[s].geometry.id, i, particle.radius * 0.19)) }
            return true
        }
        return false
    }

    func applyPendingDeposits() {
        guard !pendingDeposits.isEmpty else { return }
        for deposit in pendingDeposits {
            guard let s = surfaceIndex(deposit.id) else { continue }
            let i = deposit.bin
            guard i < surfaces[s].depths.count else { continue }
            for j in max(0, i - 2)...min(surfaces[s].depths.count - 1, i + 2) where surfaces[s].geometry.exposed[j] {
                let weight = exp(-Double((j - i) * (j - i)) / 2)
                surfaces[s].depths[j] = min(capacity(id: deposit.id, bin: j), surfaces[s].depths[j] + deposit.amount * weight)
            }
        }
        pendingDeposits.removeAll(keepingCapacity: true)
    }

    private func settlePiles(flowScale: Double) {
        for s in surfaces.indices {
            guard surfaces[s].depths.count > 2 else { continue }
            let old = surfaces[s].depths
            let id = surfaces[s].geometry.id
            for i in 1..<(old.count - 1) where surfaces[s].geometry.exposed[i] {
                // Pressed snow (finger grooves and their walls) holds its shape.
                let firm = surfaces[s].packed[i]
                let flow = 0.04 * flowScale * (1 - firm)
                let limit = capacity(id: id, bin: i) + 5 * firm
                let next = min(limit, old[i] * (1 - 2 * flow) + (old[i - 1] + old[i + 1]) * flow)
                // Changes below a hair are dropped so settled drifts stop changing (and stop remeshing).
                if abs(next - old[i]) > 0.002 { surfaces[s].depths[i] = next }
            }
        }
    }

    func depositChunk(_ impact: SnowChunkImpact) {
        guard let s = surfaces.firstIndex(where: { $0.geometry.id == impact.surfaceID }),
              let center = surfaces[s].geometry.bin(at: impact.position.x) else { return }
        let radius = min(9, max(2, Int(sqrt(impact.area) / SurfaceGeometry.spacing)))
        let indices = Array(max(0, center - radius)...min(surfaces[s].depths.count - 1, center + radius))
            .filter { surfaces[s].geometry.exposed[$0] }
        let weights = indices.map { index in exp(-pow(Double(index - center) / Double(radius), 2) * 2) }
        let sum = weights.reduce(0, +)
        guard sum > 0 else { return }
        markDisturbed()
        for (index, weight) in zip(indices, weights) {
            let addedDepth = impact.area * weight / sum / SurfaceGeometry.spacing
            surfaces[s].depths[index] = min(capacity(id: impact.surfaceID, bin: index), surfaces[s].depths[index] + addedDepth)
        }
    }

    func burst(at p: Point) {
        guard particles.count < 2700 else { return }
        for _ in 0..<2 {
            particles.append(SnowParticle(position: p, velocity: Point(random.value(-85, 85), random.value(-95, -25)),
                radius: random.value(0.7, 1.8), opacity: 0.8, phase: 0, debris: true, lifetime: random.value(0.3, 0.8)))
        }
    }

    func capacity(id: UInt32, bin: Int) -> Double {
        let phase = Double(id % 97) * 0.065
        let variation = 0.78 + 0.12 * sin(Double(bin) * 0.16 + phase) + 0.08 * cos(Double(bin) * 0.43 + phase * 0.6)
        let full = layerMaxDepth * variation
        // A maximised window's drift must not grow into the menu bar.
        if topInset > 0, let s = surfaceIndex(id) { return max(0, min(full, surfaces[s].geometry.y - topInset - 2)) }
        return full
    }

    private func updateBalls(dt: Double) {
        // Bottom to top ensures supporting balls are updated before their dependants.
        let order = balls.indices.sorted { balls[$0].position.y > balls[$1].position.y }
        var splatted: [UInt64] = []
        for b in order where balls[b].id != draggingID {
            if balls[b].thrown {
                if flyThrownBall(b, dt: dt) { splatted.append(balls[b].id) }
                continue
            }
            if let id = balls[b].supportingBall, let support = balls.first(where: { $0.id == id }),
               support.id != draggingID, !splatted.contains(support.id), !support.thrown {
                balls[b].position = Point(support.position.x, support.position.y - support.radius - balls[b].radius + 1)
                balls[b].velocity = Point(); continue
            }
            balls[b].supportingBall = nil
            if let ignored = balls[b].ignoredSurfaceID {
                // A toppled ball falls in front of its window until it is clear of the top edge.
                balls[b].ignoreTimer -= dt
                let edge = surfaces.first { $0.geometry.id == ignored }?.geometry
                if balls[b].ignoreTimer <= 0 || edge == nil || balls[b].position.y - balls[b].radius > edge!.y + 2 {
                    balls[b].ignoredSurfaceID = nil
                }
            }
            let restingSurface = balls[b].surfaceID
            let previousBottom = balls[b].position.y + balls[b].radius
            balls[b].velocity.y += 340 * dt
            balls[b].position.y += balls[b].velocity.y * dt
            // Knocked or toppled balls keep sideways momentum; friction stops them on a surface.
            if balls[b].velocity.x != 0 {
                balls[b].position.x += balls[b].velocity.x * dt
                if balls[b].position.x < balls[b].radius || balls[b].position.x > width - balls[b].radius {
                    balls[b].position.x = min(width - balls[b].radius, max(balls[b].radius, balls[b].position.x))
                    balls[b].velocity.x *= -0.3
                }
                if restingSurface != nil { balls[b].velocity.x *= exp(-5 * dt) }
                if abs(balls[b].velocity.x) < 2 { balls[b].velocity.x = 0 }
            }
            balls[b].surfaceID = nil
            for surface in surfaces where surface.geometry.id != balls[b].ignoredSurfaceID {
                guard let top = surface.height(at: balls[b].position.x),
                      previousBottom <= top + 5 || restingSurface == surface.geometry.id,
                      balls[b].position.y + balls[b].radius >= top else { continue }
                balls[b].position.y = top - balls[b].radius
                let sideways = balls[b].velocity.x
                balls[b].velocity = Point(sideways, 0); balls[b].surfaceID = surface.geometry.id; break
            }
            for other in balls where other.id != balls[b].id && other.id != draggingID && !other.thrown &&
                !dependsOn(other, ballID: balls[b].id) && other.position.y > balls[b].position.y {
                let sum = other.radius + balls[b].radius
                let dx = abs(other.position.x - balls[b].position.x)
                if dx < max(8, other.radius * 0.7), balls[b].position.distance(to: other.position) < sum {
                    balls[b].position = Point(other.position.x, other.position.y - sum + 1)
                    balls[b].supportingBall = other.id; balls[b].surfaceID = nil
                    balls[b].velocity = Point(); break
                }
            }
        }
        if !splatted.isEmpty { balls.removeAll { splatted.contains($0.id) } }
        balls.removeAll { $0.position.y > height + 100 }
    }

    private func dependsOn(_ ball: Snowball, ballID: UInt64) -> Bool {
        var supportID = ball.supportingBall
        var visited = Set<UInt64>()
        while let id = supportID, visited.insert(id).inserted {
            if id == ballID { return true }
            supportID = balls.first(where: { $0.id == id })?.supportingBall
        }
        return false
    }
}
