import Foundation

public enum Snowfall: String, Codable, CaseIterable, Sendable {
    case light, steady, blizzard
    public var title: String {
        switch self { case .light: return "Лёгкий"; case .steady: return "Ровный"; case .blizzard: return "Метель" }
    }
    public var birthRate: Double {
        switch self { case .light: return 24; case .steady: return 65; case .blizzard: return 155 }
    }
    public var speed: Double {
        switch self { case .light: return 0.7; case .steady: return 1; case .blizzard: return 1.65 }
    }
}

public enum SnowTool: String, Codable, CaseIterable, Sendable {
    case mitten, shovel, snowball, finger
    public var title: String {
        switch self { case .mitten: return "Варежка"; case .shovel: return "Лопата"; case .snowball: return "Снежки"; case .finger: return "Палец" }
    }
    public var symbol: String {
        switch self { case .mitten: return "hand.draw"; case .shovel: return "square.stack.3d.down.right"; case .snowball: return "circle.dotted.circle"; case .finger: return "hand.point.up.left" }
    }
    public var hint: String {
        switch self {
        case .mitten: return "Сталкивайте снег курсором — сугроб падает кусками."
        case .shovel: return "Проведите по сугробу, чтобы расчистить широкую полосу."
        case .snowball: return "Тяните снег вдоль края окна. Сложите три шара в снеговика."
        case .finger: return "Проведите по сугробу с зажатой кнопкой — останется узкая борозда."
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
    /// Icicles grow under long-standing drifts on window bottom edges and the Dock.
    public var icicles = true
    /// Frost creeps in from the screen corners while the Mac is idle.
    public var frost = true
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
}

public struct SnowSurface: Sendable {
    public var geometry: SurfaceGeometry
    public var depths: [Double]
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
    public let width: Double
    public let height: Double
    public var configuration = SnowConfiguration()
    public private(set) var particles: [SnowParticle] = []
    public private(set) var surfaces: [SnowSurface] = []
    public private(set) var balls: [Snowball] = []
    public var chunks: [SnowChunk] { chunkSystem.chunks }
    public private(set) var elapsed: Double = 0
    public private(set) var draggingID: UInt64?
    private var random: RandomSource
    private let chunkSystem: SnowChunkSystem
    private var birthBudget = 0.0
    private var nextBallID: UInt64 = 1
    private var lastDrag = Point()
    private var dragOffset = Point()
    private var dragStartY = 0.0
    private var dragLifted = false
    private var step = 0

    public init(width: Double, height: Double, seed: UInt64 = 0x57494E544552) {
        self.width = max(1, width); self.height = max(1, height)
        random = RandomSource(state: seed == 0 ? 1 : seed)
        chunkSystem = SnowChunkSystem(seed: seed ^ 0x534E4F574348554E)
    }

    public func warmStart() {
        let count = Int(min(800, width * height / 4200) * configuration.quality)
        for _ in 0..<count { spawn(scattered: true) }
    }

    public func setSurfaces(_ geometries: [SurfaceGeometry]) {
        let old = Dictionary(uniqueKeysWithValues: surfaces.map { ($0.geometry.id, $0) })
        surfaces = geometries.map { geometry in
            var depths = Array(repeating: 0.0, count: geometry.binCount)
            if let previous = old[geometry.id] {
                for i in depths.indices {
                    // Resample by relative width when a window is resized.
                    let index = min(previous.depths.count - 1,
                                    Int(Double(i) / Double(max(1, depths.count - 1)) * Double(previous.depths.count - 1)))
                    depths[i] = geometry.exposed[i] ? previous.depths[index] : 0
                }
            }
            return SnowSurface(geometry: geometry, depths: depths)
        }
        for i in balls.indices {
            guard let id = balls[i].surfaceID, let previous = old[id] else { continue }
            if let current = surfaces.first(where: { $0.geometry.id == id }) {
                balls[i].position.x += current.geometry.x - previous.geometry.x
                balls[i].position.y += current.geometry.y - previous.geometry.y
            } else { balls[i].surfaceID = nil }
        }
    }

    public func seedSnow(depth: Double = 10) {
        for s in surfaces.indices {
            for i in surfaces[s].depths.indices {
                let wave = 0.72 + 0.18 * sin(Double(i) * 0.14) + 0.1 * cos(Double(i) * 0.37)
                surfaces[s].depths[i] = surfaces[s].geometry.exposed[i] ? min(configuration.maxDepth, depth * wave) : 0
            }
        }
    }

    public func clear() {
        for i in surfaces.indices { surfaces[i].depths = Array(repeating: 0, count: surfaces[i].depths.count) }
        balls.removeAll(); draggingID = nil
        chunkSystem.clear()
        particles.removeAll(where: \.debris)
    }

    public func update(delta: Double) {
        guard delta.isFinite, delta > 0 else { return }
        let dt = min(delta, 1.0 / 25)
        elapsed += dt; step += 1
        let area = min(3.5, max(0.22, width * height / 1_250_000))
        birthBudget += configuration.snowfall.birthRate * area * configuration.quality * dt
        let births = Int(birthBudget)
        birthBudget -= Double(births)
        let limit = Int(2400 * configuration.quality)
        for _ in 0..<min(births, max(0, limit - particles.count)) { spawn(scattered: false) }

        var survivors: [SnowParticle] = []
        survivors.reserveCapacity(particles.count)
        for var particle in particles {
            let before = particle.position
            if particle.debris {
                particle.velocity.y += 220 * dt
                particle.lifetime -= dt
                particle.opacity = min(particle.opacity, particle.lifetime * 1.4)
                particle.position.x += particle.velocity.x * dt
                particle.position.y += particle.velocity.y * dt
            } else {
                let sway = sin(elapsed * 0.8 + particle.phase) * (9 + particle.radius * 4)
                particle.position.x += (particle.velocity.x + configuration.wind.x * 160 + sway) * dt
                particle.position.y += max(10, particle.velocity.y * configuration.snowfall.speed + configuration.wind.y * 45) * dt
                if particle.position.x < -12 { particle.position.x = width + 10 }
                if particle.position.x > width + 12 { particle.position.x = -10 }
                if configuration.accumulation, deposit(from: before, particle: particle) { continue }
            }
            if particle.position.y < height + 20, particle.lifetime > 0 { survivors.append(particle) }
        }
        particles = survivors
        if step % 4 == 0 { settlePiles() }
        updateBalls(dt: dt)
        let impacts = chunkSystem.update(delta: dt, surfaces: surfaces, width: width, height: height, wind: configuration.wind)
        for impact in impacts {
            if configuration.accumulation { depositChunk(impact) }
            for _ in 0..<min(4, max(1, Int(impact.area / 40))) { burst(at: impact.position) }
        }
    }

    public func brush(at p: Point, tool: SnowTool, velocity: Point = Point()) {
        guard tool != .snowball, p.x >= 0, p.x <= width, p.y >= 0, p.y <= height else { return }
        let radius = tool == .shovel ? 85.0 : 29.0
        var dust: [Point] = []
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
                    if removed > 0.6 {
                        removedSamples.append(RemovedSnowSample(x: x, top: oldTop, bottom: geometry.y - surfaces[s].depths[i]))
                    }
                    if dust.count < 8, removed > 0.3, i % 4 == 0 { dust.append(top) }
                }
            }
            chunkSystem.detach(removedSamples, surfaceID: geometry.id, cursor: p, velocity: velocity, tool: tool)
        }
        for point in dust { burst(at: point) }
        if tool == .mitten {
            for i in particles.indices where !particles[i].debris && particles[i].position.distance(to: p) < 42 {
                let direction = particles[i].position.x >= p.x ? 1.0 : -1.0
                particles[i].position.x += direction * 4
            }
        }
    }

    public func hitTest(_ p: Point) -> Bool {
        if draggingID != nil { return true }
        if balls.contains(where: { $0.position.distance(to: p) < $0.radius + 5 }) { return true }
        return surfaces.contains { surface in
            guard let i = surface.geometry.bin(at: p.x), surface.geometry.exposed[i], surface.depths[i] > 1 else { return false }
            return p.y > surface.geometry.y - surface.depths[i] - 8 && p.y < surface.geometry.y + 3
        }
    }

    @discardableResult public func beginDrag(at p: Point) -> Bool {
        if let ball = balls.reversed().first(where: { $0.position.distance(to: p) <= $0.radius + 5 }) {
            draggingID = ball.id
            dragOffset = Point(ball.position.x - p.x, ball.position.y - p.y)
        } else if let surface = surfaces.first(where: {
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
        return true
    }

    public func drag(to p: Point) {
        guard let id = draggingID, let b = balls.firstIndex(where: { $0.id == id }) else { return }
        let distance = min(80, abs(p.x - lastDrag.x))
        if abs(p.y - dragStartY) > 14 { dragLifted = true }
        balls[b].position = Point(min(width - balls[b].radius, max(balls[b].radius, p.x + dragOffset.x)),
                                  p.y + dragOffset.y)
        balls[b].surfaceID = nil; balls[b].supportingBall = nil
        if distance > 0.5 && !dragLifted {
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

    public func endDrag() {
        guard let id = draggingID, let b = balls.firstIndex(where: { $0.id == id }) else { return }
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

    private func spawn(scattered: Bool) {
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
            for j in max(0, i - 2)...min(surfaces[s].depths.count - 1, i + 2) where surfaces[s].geometry.exposed[j] {
                let weight = exp(-Double((j - i) * (j - i)) / 2)
                surfaces[s].depths[j] = min(capacity(id: surfaces[s].geometry.id, bin: j), surfaces[s].depths[j] + particle.radius * 0.19 * weight)
            }
            return true
        }
        return false
    }

    private func settlePiles() {
        for s in surfaces.indices {
            guard surfaces[s].depths.count > 2 else { continue }
            let old = surfaces[s].depths
            for i in 1..<(old.count - 1) where surfaces[s].geometry.exposed[i] {
                surfaces[s].depths[i] = min(capacity(id: surfaces[s].geometry.id, bin: i), old[i] * 0.92 + (old[i - 1] + old[i + 1]) * 0.04)
            }
        }
    }

    private func depositChunk(_ impact: SnowChunkImpact) {
        guard let s = surfaces.firstIndex(where: { $0.geometry.id == impact.surfaceID }),
              let center = surfaces[s].geometry.bin(at: impact.position.x) else { return }
        let radius = min(9, max(2, Int(sqrt(impact.area) / SurfaceGeometry.spacing)))
        let indices = Array(max(0, center - radius)...min(surfaces[s].depths.count - 1, center + radius))
            .filter { surfaces[s].geometry.exposed[$0] }
        let weights = indices.map { index in exp(-pow(Double(index - center) / Double(radius), 2) * 2) }
        let sum = weights.reduce(0, +)
        guard sum > 0 else { return }
        for (index, weight) in zip(indices, weights) {
            let addedDepth = impact.area * weight / sum / SurfaceGeometry.spacing
            surfaces[s].depths[index] = min(capacity(id: impact.surfaceID, bin: index), surfaces[s].depths[index] + addedDepth)
        }
    }

    private func burst(at p: Point) {
        guard particles.count < 2700 else { return }
        for _ in 0..<2 {
            particles.append(SnowParticle(position: p, velocity: Point(random.value(-85, 85), random.value(-95, -25)),
                radius: random.value(0.7, 1.8), opacity: 0.8, phase: 0, debris: true, lifetime: random.value(0.3, 0.8)))
        }
    }

    private func capacity(id: UInt32, bin: Int) -> Double {
        let phase = Double(id % 97) * 0.065
        let variation = 0.78 + 0.12 * sin(Double(bin) * 0.16 + phase) + 0.08 * cos(Double(bin) * 0.43 + phase * 0.6)
        return configuration.maxDepth * variation
    }

    private func updateBalls(dt: Double) {
        // Bottom to top ensures supporting balls are updated before their dependants.
        let order = balls.indices.sorted { balls[$0].position.y > balls[$1].position.y }
        for b in order where balls[b].id != draggingID {
            if let id = balls[b].supportingBall, let support = balls.first(where: { $0.id == id }), support.id != draggingID {
                balls[b].position = Point(support.position.x, support.position.y - support.radius - balls[b].radius + 1)
                balls[b].velocity = Point(); continue
            }
            balls[b].supportingBall = nil
            let restingSurface = balls[b].surfaceID
            let previousBottom = balls[b].position.y + balls[b].radius
            balls[b].velocity.y += 340 * dt
            balls[b].position.y += balls[b].velocity.y * dt
            balls[b].surfaceID = nil
            for surface in surfaces {
                guard let top = surface.height(at: balls[b].position.x),
                      previousBottom <= top + 5 || restingSurface == surface.geometry.id,
                      balls[b].position.y + balls[b].radius >= top else { continue }
                balls[b].position.y = top - balls[b].radius
                balls[b].velocity = Point(); balls[b].surfaceID = surface.geometry.id; break
            }
            for other in balls where other.id != balls[b].id && other.id != draggingID &&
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
