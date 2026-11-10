import Foundation

/// What falls from the sky and what settles on the windows.
public enum SnowSeason: String, Codable, CaseIterable, Sendable {
    case winter, spring, summer, autumn

    /// Kind of the stateless GPU field.
    public var fieldKind: ParticleKind {
        switch self {
        case .winter: return .snow
        case .spring: return .petal
        case .summer: return .raindrop
        case .autumn: return .leaf
        }
    }

    /// What builds up in the drift heightmap. Rain runs off; autumn leaves lie one by one (`SettledLeaf`).
    public var layer: SnowLayer? {
        switch self {
        case .winter: return .snow
        case .spring: return .petals
        case .summer, .autumn: return nil
        }
    }

    /// GPU field density relative to snow of the same snowfall mode.
    public var fieldDensityScale: Double {
        switch self {
        case .winter: return 1
        case .spring: return 0.2
        case .summer: return 0.8
        case .autumn: return 0.045
        }
    }

    /// Fall speed of the GPU field relative to snow.
    public var fallScale: Double {
        switch self {
        case .winter: return 1
        case .spring: return 0.55
        case .summer: return 7.5
        case .autumn: return 0.62
        }
    }
}

/// Material of the drift heightmap.
public enum SnowLayer: Sendable {
    case snow
    /// A thin pink layer of sakura petals (at most `SnowWorld.petalLayerDepth`).
    case petals
}

/// An autumn leaf lying on a window's top edge. It rides with the window (`offset` from its left edge).
public struct SettledLeaf: Sendable {
    public var surfaceID: UInt32
    public var offset: Double
    /// Rotation of the leaf's long axis (≈ 0 or π: lying flat, stem left or right).
    public var angle: Double
    /// Half length in points.
    public var size: Double
    /// 0 … 1: shape and colour.
    public var seed: Double
    /// Seconds since it landed (a short rocking settle).
    public internal(set) var age: Double
    /// Points above the edge: a leaf landing on another one lies a little higher.
    public var rise: Double
}

/// A summer-night firefly: wanders near window edges and the bottom of the screen, avoids the cursor.
public struct Firefly: Sendable {
    public internal(set) var position: Point
    var velocity: Point
    var target: Point
    var retarget: Double
    var speed: Double
    var rate: Double
    public var phase: Double
    /// Halo radius in points.
    public var size: Double
    /// 0 … 1: colour pick.
    public var seed: Double
    var fade: Double
    var leaving: Bool
    /// Current brightness 0 … 1 (pulse × fade in/out).
    public internal(set) var glow: Double
}

extension SnowWorld {
    /// Petals never pile up: the layer stays this thin.
    public static let petalLayerDepth = 3.5
    /// At most this many leaves lie on one window; the oldest blows away when another lands.
    public static let leafLimit = 40
    /// Upper bound of fireflies on one screen.
    public static let fireflyLimit = 12

    /// Whether falling snow, chunks and thrown balls add to the drifts right now.
    var snowSettles: Bool {
        configuration.accumulation && configuration.season == .winter && layer == .snow && !layerClearing
    }

    /// Height limit of the current heightmap material.
    var layerMaxDepth: Double {
        layer == .petals ? min(Self.petalLayerDepth, configuration.maxDepth) : configuration.maxDepth
    }

    /// Number of fireflies a summer night wants on this screen.
    public var fireflyTarget: Int {
        guard configuration.season == .summer, configuration.night else { return 0 }
        return max(5, min(Self.fireflyLimit, Int(width * height / 1_250_000 * 6)))
    }

    /// Where a settled leaf lies, or nil when its window is gone.
    public func leafPosition(_ leaf: SettledLeaf) -> Point? {
        guard let s = surfaceIndex(leaf.surfaceID) else { return nil }
        let g = surfaces[s].geometry
        return Point(g.x + leaf.offset, g.y - leaf.size * 0.34 - leaf.rise)
    }

    // MARK: Switching seasons

    func updateSeason(dt: Double) {
        let season = configuration.season
        if season != appliedSeason {
            let previous = appliedSeason
            appliedSeason = season
            seasonFade = 0
            // Drifts of hidden windows would come back in the wrong material.
            retired.removeAll(); pendingDeposits.removeAll()
            checkLayer()
            if previous == .winter {
                // Flakes still in the air melt away instead of landing.
                for i in particles.indices where particles[i].kind == .snow && !particles[i].debris {
                    particles[i].lifetime = min(particles[i].lifetime, seasonRandom.value(0.3, 1.4))
                }
            }
            seasonalFastUntil = elapsed + 3
        }
        if seasonFade < 1 { seasonFade = min(1, seasonFade + dt / 1.8) }
        if layerClearing { clearLayer(dt: dt) }
        if season != .winter, !(balls.isEmpty && snowmen.isEmpty) {
            meltSnowmen(dt: dt)
        } else if snowmanMelt > 0 {
            // Back in winter what is left firms up again.
            snowmanMelt = season == .winter ? max(0, snowmanMelt - dt / 2) : 0
        }
    }

    /// Starts clearing an incompatible layer, or switches the material when the heightmap is empty.
    func checkLayer() {
        let wanted = configuration.season.layer
        if wanted == layer { layerClearing = false; return }
        guard !layerClearing else { return }
        let hasDepth = surfaces.contains { surface in surface.depths.contains { $0 > 0.02 } }
        if hasDepth { layerClearing = true } else if let wanted { layer = wanted }
    }

    /// Snow melts down over a few seconds (dripping); petals blow off in the wind.
    func clearLayer(dt: Double) {
        let petals = layer == .petals
        let keep = exp(-dt / (petals ? 0.7 : 1.1))
        var remaining = false
        for s in surfaces.indices {
            for i in surfaces[s].depths.indices where surfaces[s].depths[i] > 0 {
                var next = surfaces[s].depths[i] * keep - dt * 0.5
                if next < 0.03 { next = 0 } else { remaining = true }
                surfaces[s].depths[i] = next
                if surfaces[s].packed[i] > 0 { surfaces[s].packed[i] = 0 }
            }
        }
        if petals {
            petalShedTimer -= dt
            while petalShedTimer <= 0 {
                petalShedTimer += 0.03
                if let p = randomLayerPoint(minDepth: 0.4) {
                    launchPetal(at: p, velocity: Point(effectiveWind.x * 90 + seasonRandom.value(-40, 60), -seasonRandom.value(40, 130)))
                }
            }
        } else {
            seasonDropTimer -= dt
            if seasonDropTimer <= 0 {
                seasonDropTimer = seasonRandom.value(0.25, 0.6)
                let windows = surfaces.indices.filter { surfaces[$0].geometry.id != 0 }
                if !windows.isEmpty { spawnMeltDrop(windows[Int(seasonRandom.unit() * Double(windows.count)) % windows.count]) }
            }
        }
        if !remaining {
            layerClearing = false
            if let wanted = configuration.season.layer { layer = wanted }
        }
    }

    /// A random point on top of the layer where it is at least `minDepth` deep.
    func randomLayerPoint(minDepth: Double) -> Point? {
        guard !surfaces.isEmpty else { return nil }
        for _ in 0..<6 {
            let s = Int(seasonRandom.unit() * Double(surfaces.count)) % surfaces.count
            let n = surfaces[s].depths.count
            guard n > 0 else { continue }
            let i = Int(seasonRandom.unit() * Double(n)) % n
            let depth = surfaces[s].depths[i]
            guard depth >= minDepth else { continue }
            let g = surfaces[s].geometry
            return Point(g.x + Double(i) * SurfaceGeometry.spacing, g.y - depth * seasonRandom.value(0.3, 1))
        }
        return nil
    }

    /// Snowmen and snowballs slump and fade over ~6 s, dripping; then they are gone.
    func meltSnowmen(dt: Double) {
        snowmanMelt = min(1, snowmanMelt + dt / 6)
        seasonDropTimer -= dt
        if seasonDropTimer <= 0, drops.count < 40 {
            seasonDropTimer = seasonRandom.value(0.15, 0.4)
            var feet: [(Point, Double)] = balls.map { (Point($0.position.x, $0.position.y + $0.radius * 0.8), $0.radius) }
            feet += snowmen.map { ($0.foot, $0.baseRadius) }
            if !feet.isEmpty {
                let (foot, radius) = feet[Int(seasonRandom.unit() * Double(feet.count)) % feet.count]
                drops.append(WaterDrop(position: Point(foot.x + seasonRandom.value(-radius, radius) * 0.6, foot.y),
                                       velocity: Point(), radius: seasonRandom.value(1.1, 1.8), lifetime: 4, surfaceID: nil,
                                       offset: Point(), stuck: 0, hang: seasonRandom.value(0, 0.3), sourceSurfaceID: UInt32.max))
            }
        }
        if snowmanMelt >= 1 {
            balls.removeAll(); snowmen.removeAll(); pendingLife.removeAll()
            draggingID = nil; heldSnowmanID = nil
            snowmanMelt = 0
        }
    }

    func meltIcicles(dt: Double) {
        guard !icicles.isEmpty else { return }
        for k in icicles.indices.reversed() {
            icicles[k].length -= dt * 6
            icicles[k].drip = min(1, icicles[k].drip + dt * 0.8)
            if icicles[k].length < 0.5 { icicles.remove(at: k) }
        }
    }

    /// Diagnostics and the «fill» action outside winter. Returns true when the heightmap should be seeded.
    func seedSeason(depth: Double) -> Bool {
        let season = configuration.season
        if let wanted = season.layer {
            if layer != wanted {
                for s in surfaces.indices {
                    surfaces[s].depths = Array(repeating: 0, count: surfaces[s].depths.count)
                    surfaces[s].packed = Array(repeating: 0, count: surfaces[s].depths.count)
                }
                layer = wanted
            }
            layerClearing = false
            return true
        }
        if season == .autumn { seedLeaves() }
        return false
    }

    func seedLeaves() {
        for s in surfaces.indices {
            let g = surfaces[s].geometry
            let open = g.exposed.filter { $0 }.count
            let count = min(Self.leafLimit, Int(Double(open) * SurfaceGeometry.spacing / 34))
            for _ in 0..<count {
                let i = Int(seasonRandom.unit() * Double(g.binCount)) % g.binCount
                guard g.exposed[i] else { continue }
                let x = g.x + Double(i) * SurfaceGeometry.spacing + seasonRandom.value(0, SurfaceGeometry.spacing)
                guard x > 0, x < width else { continue }
                var leaf = SnowParticle(position: Point(x, g.y), velocity: Point(), radius: seasonRandom.value(7.5, 12),
                                        opacity: 1, phase: seasonRandom.value(0, 2 * .pi), debris: false, lifetime: 1, kind: .leaf)
                leaf.angle = seasonRandom.value(0, 2 * .pi)
                settleLeaf(leaf, on: s)
            }
        }
        for k in leaves.indices { leaves[k].age = 10 }
    }

    /// Batched upkeep (4 Hz): layer material, leaves on vanished or covered edges, leaves blowing away.
    func updateSeasonBatch(dt: Double) {
        if !layerClearing { checkLayer() }
        guard !leaves.isEmpty else { return }
        let autumn = configuration.season == .autumn
        var lifted = 0
        var k = leaves.count - 1
        while k >= 0 {
            defer { k -= 1 }
            guard let s = surfaceIndex(leaves[k].surfaceID) else { leaves.remove(at: k); continue }
            let g = surfaces[s].geometry
            let x = g.x + leaves[k].offset
            if let i = g.bin(at: x), g.exposed[i] {
                // Outside autumn they blow away, a few at a time.
                if !autumn, lifted < max(3, leaves.count / 5) {
                    lifted += 1
                    blowLeafAway(k)
                }
            } else {
                // Covered by a window in front or off the edge: it slides off and falls.
                liftLeaf(k, velocity: Point(seasonRandom.value(-20, 20), 10), settleDelay: 0.4)
            }
        }
    }

    func blowLeafAway(_ k: Int) {
        let direction = effectiveWind.x != 0 ? (effectiveWind.x > 0 ? 1.0 : -1.0) : (seasonRandom.unit() < 0.5 ? -1.0 : 1.0)
        liftLeaf(k, velocity: Point(direction * seasonRandom.value(90, 220), -seasonRandom.value(120, 260)), settleDelay: .infinity)
    }

    // MARK: Seasonal life

    func updateSeasonalLife(dt: Double) {
        switch configuration.season {
        case .summer:
            spawnRainSplashes(dt: dt)
            spawnFaceDrops(dt: dt)
        case .autumn:
            spawnFallingLeaves(dt: dt)
        case .winter, .spring:
            break
        }
        if !leaves.isEmpty {
            for k in leaves.indices where leaves[k].age < 2 { leaves[k].age += dt }
        }
        updateFireflies(dt: dt)
    }

    /// Steps a seasonal particle. Returns false when it is gone (expired, off screen or settled as a leaf).
    func stepSeasonal(_ p: inout SnowParticle, from before: Point, dt: Double, windX: Double) -> Bool {
        let t = elapsed
        switch p.kind {
        case .raindrop:
            // Splash droplet: a short ballistic hop.
            p.velocity.y += 900 * dt
            p.position.x += p.velocity.x * dt; p.position.y += p.velocity.y * dt
            p.lifetime -= dt
            p.opacity = min(p.opacity, max(0, p.lifetime / 0.12))
            return p.lifetime > 0 && p.position.y < height + 10
        case .petal:
            let seed = p.phase
            let flutter = sin(t * 1.7 + seed * 5) * 24 + sin(t * 3.3 + seed * 11) * 10
            let targetX = windX * 0.7 + flutter
            let targetY = 24 + 12 * sin(t * 2.3 + seed * 3)
            p.velocity.x += (targetX - p.velocity.x) * min(1, dt * 1.5)
            p.velocity.y += (targetY - p.velocity.y) * min(1, dt * 1.1)
            p.position.x += p.velocity.x * dt; p.position.y += p.velocity.y * dt
            p.angle += p.spin * dt
            p.lifetime -= dt
            p.opacity = min(p.opacity, max(0, p.lifetime / 0.9))
            return p.lifetime > 0 && p.position.y < height + 30 && p.position.x > -60 && p.position.x < width + 60
        case .leaf:
            let seed = p.phase
            // A falling leaf swings like a pendulum: sideways at the ends of the swing, faster at the bottom.
            let swing = sin(t * 1.25 + seed * 4)
            let targetX = windX * 0.6 + swing * 46
            let targetY = 30 + 34 * pow(cos(t * 1.25 + seed * 4), 2)
            let response = p.settleDelay.isInfinite ? 0.6 : 1.3
            p.velocity.x += (targetX - p.velocity.x) * min(1, dt * response)
            p.velocity.y += (targetY - p.velocity.y) * min(1, dt * response)
            p.position.x += p.velocity.x * dt; p.position.y += p.velocity.y * dt
            p.angle += (p.spin + swing * 1.4) * dt
            p.spin *= exp(-dt * 0.25)
            p.lifetime -= dt
            if p.settleDelay.isInfinite {
                p.opacity = min(p.opacity, max(0, p.lifetime / 1.2))
            } else {
                p.settleDelay -= dt
                if p.settleDelay <= 0, p.velocity.y > 0 {
                    let rest = p.radius * 0.34
                    for s in surfaces.indices {
                        let g = surfaces[s].geometry
                        guard let i = g.bin(at: p.position.x), g.exposed[i] else { continue }
                        let top = g.y - rest
                        if before.y <= top, p.position.y >= top {
                            settleLeaf(p, on: s)
                            return false
                        }
                    }
                }
            }
            return p.lifetime > 0 && p.position.y < height + 40 && p.position.y > -400
                && p.position.x > -120 && p.position.x < width + 120
        default:
            return false
        }
    }

    // MARK: Petals

    func launchPetal(at p: Point, velocity: Point) {
        guard particles.count < 700 else { return }
        var petal = SnowParticle(position: p, velocity: velocity, radius: seasonRandom.value(2.6, 4.0), opacity: 0.95,
                                 phase: seasonRandom.value(0, 2 * .pi), debris: false, lifetime: seasonRandom.value(2.8, 4.8),
                                 kind: .petal)
        petal.angle = seasonRandom.value(0, 2 * .pi)
        petal.spin = seasonRandom.value(-5, 5)
        particles.append(petal)
    }

    /// The mitten, shovel or a shake scatters petals off the layer.
    func scatterPetals(from points: [Point], removed: Double, cursor: Point, velocity: Point) {
        guard removed > 0.2, !points.isEmpty else { return }
        let count = min(14, max(1, Int(removed / 1.1)))
        let push = Point(max(-500, min(500, velocity.x)) * 0.35, max(-500, min(500, velocity.y)) * 0.2)
        for k in 0..<count {
            let p = points[k % points.count]
            let away = p.x >= cursor.x ? 1.0 : -1.0
            launchPetal(at: Point(p.x + seasonRandom.value(-4, 4), p.y - seasonRandom.value(0, 2)),
                        velocity: Point(push.x + away * seasonRandom.value(20, 90), push.y - seasonRandom.value(60, 170)))
        }
        seasonalFastUntil = elapsed + 2.5
    }

    // MARK: Leaves

    func spawnFallingLeaves(dt: Double) {
        let area = min(3.5, max(0.22, width * height / 1_250_000))
        leafBudget += 0.45 * area * configuration.snowfall.speed * configuration.quality * dt
        guard leafBudget >= 1 else { return }
        leafBudget -= 1
        let flying = particles.reduce(0) { $0 + ($1.kind == .leaf ? 1 : 0) }
        guard flying < 26 else { return }
        var leaf = SnowParticle(position: Point(seasonRandom.value(-20, width + 20), -24),
                                velocity: Point(effectiveWind.x * 80, seasonRandom.value(30, 50)),
                                radius: seasonRandom.value(7.5, 12), opacity: 1, phase: seasonRandom.value(0, 2 * .pi),
                                debris: false, lifetime: 90, kind: .leaf)
        leaf.angle = seasonRandom.value(0, 2 * .pi)
        leaf.spin = seasonRandom.value(-2.2, 2.2)
        particles.append(leaf)
    }

    func settleLeaf(_ p: SnowParticle, on s: Int) {
        let g = surfaces[s].geometry
        var onSurface = 0, oldest: Int?
        for k in leaves.indices where leaves[k].surfaceID == g.id {
            onSurface += 1
            if oldest == nil { oldest = k }
        }
        if onSurface >= Self.leafLimit, let oldest {
            liftLeaf(oldest, velocity: Point(seasonRandom.value(-70, 70), -seasonRandom.value(80, 150)), settleDelay: 0.8)
        }
        let x = p.position.x
        var rise = 0.0
        for leaf in leaves where leaf.surfaceID == g.id && abs(g.x + leaf.offset - x) < (leaf.size + p.radius) * 0.55 {
            rise = max(rise, leaf.rise + 1.3)
        }
        let stemLeft = cos(p.angle) < 0
        leaves.append(SettledLeaf(surfaceID: g.id, offset: x - g.x,
                                  angle: (stemLeft ? Double.pi : 0) + seasonRandom.value(-0.32, 0.32),
                                  size: p.radius, seed: p.phase / (2 * .pi), age: 0, rise: min(rise, 4.5)))
    }

    /// Takes the leaf off its edge and sends it flying.
    func liftLeaf(_ k: Int, velocity: Point, settleDelay: Double) {
        let leaf = leaves.remove(at: k)
        let p = leafPosition(leaf) ?? Point(leaf.offset, height)
        var flying = SnowParticle(position: p, velocity: velocity, radius: leaf.size, opacity: 1,
                                  phase: leaf.seed * 2 * .pi, debris: false,
                                  lifetime: settleDelay.isInfinite ? seasonRandom.value(3, 6) : 60, kind: .leaf)
        flying.angle = leaf.angle
        flying.spin = seasonRandom.value(3, 7) * (seasonRandom.unit() < 0.5 ? -1 : 1)
        flying.settleDelay = settleDelay
        if particles.count < 2700 { particles.append(flying) }
        seasonalFastUntil = elapsed + 2
    }

    /// A shaken window throws its leaves off.
    func liftLeaves(on surfaceID: UInt32, velocity: Point) {
        for k in leaves.indices.reversed() where leaves[k].surfaceID == surfaceID {
            liftLeaf(k, velocity: Point(velocity.x * 0.3 + seasonRandom.value(-80, 80), -seasonRandom.value(90, 200)),
                     settleDelay: 0.7)
        }
    }

    /// Leaves under a moving cursor lift and flutter off, away from it.
    func rustleLeaves(around p: Point, moved: Point) {
        guard !leaves.isEmpty else { return }
        let speed = hypot(moved.x, moved.y)
        guard speed > 1.5 else { return }
        var k = leaves.count - 1
        while k >= 0 {
            defer { k -= 1 }
            guard let q = leafPosition(leaves[k]) else { continue }
            let dx = q.x - p.x, dy = q.y - p.y
            let d = hypot(dx, dy)
            guard d < 20 + leaves[k].size * 0.6 else { continue }
            let ax = d > 0.01 ? dx / d : (moved.x >= 0 ? 1 : -1)
            let kick = Point(ax * seasonRandom.value(50, 120) + max(-40, min(40, moved.x)) * 6,
                             -seasonRandom.value(110, 230) + min(0, moved.y) * 3)
            liftLeaf(k, velocity: kick, settleDelay: 0.6)
        }
    }

    // MARK: Rain

    func spawnRainSplashes(dt: Double) {
        var edge = 0.0
        for surface in surfaces { edge += Double(surface.geometry.exposed.reduce(0) { $0 + ($1 ? 1 : 0) }) }
        edge *= SurfaceGeometry.spacing
        splashBudget += edge * 0.03 * configuration.snowfall.speed * configuration.quality * seasonFade * dt
        var spawned = 0
        while splashBudget >= 1, spawned < 12 {
            splashBudget -= 1; spawned += 1
            guard particles.count < 900, !surfaces.isEmpty else { continue }
            let s = Int(seasonRandom.unit() * Double(surfaces.count)) % surfaces.count
            let g = surfaces[s].geometry
            let i = Int(seasonRandom.unit() * Double(g.binCount)) % g.binCount
            guard g.exposed[i] else { continue }
            let x = g.x + Double(i) * SurfaceGeometry.spacing + seasonRandom.value(0, SurfaceGeometry.spacing)
            guard x > 0, x < width else { continue }
            let droplets = seasonRandom.unit() < 0.4 ? 3 : 2
            for _ in 0..<droplets {
                var drop = SnowParticle(position: Point(x, g.y - 0.8),
                                        velocity: Point(seasonRandom.value(-70, 70) + effectiveWind.x * 30, -seasonRandom.value(55, 150)),
                                        radius: seasonRandom.value(0.6, 1.1), opacity: 0.9, phase: 0, debris: false,
                                        lifetime: seasonRandom.value(0.18, 0.36), kind: .raindrop)
                drop.angle = 0
                particles.append(drop)
            }
        }
        if splashBudget > 4 { splashBudget = 4 }
    }

    /// A few drops land on a window face just under its top edge and run down the glass.
    func spawnFaceDrops(dt: Double) {
        faceDropTimer -= dt
        guard faceDropTimer <= 0 else { return }
        faceDropTimer = seasonRandom.value(0.35, 1.1) / max(0.5, configuration.snowfall.speed)
        guard drops.count < 40, drops.reduce(0, { $0 + ($1.onFace ? 1 : 0) }) < 10 else { return }
        let windows = surfaces.indices.filter { surfaces[$0].geometry.id != 0 && surfaces[$0].geometry.height > 60 }
        guard !windows.isEmpty else { return }
        let g = surfaces[windows[Int(seasonRandom.unit() * Double(windows.count)) % windows.count]].geometry
        let r = SurfaceGeometry.cornerRadius
        guard g.width > 2 * r + 8 else { return }
        let x = seasonRandom.value(g.x + r, g.x + g.width - r)
        guard x > 2, x < width - 2, let i = g.bin(at: x), g.exposed[i] else { return }
        var drop = WaterDrop(position: Point(x, g.y + 2), velocity: Point(), radius: seasonRandom.value(1.3, 2.1),
                             lifetime: seasonRandom.value(2.5, 6), surfaceID: g.id,
                             offset: Point(x - g.x, seasonRandom.value(1.5, 8)), stuck: seasonRandom.value(0.2, 0.9),
                             hang: 0, sourceSurfaceID: g.id)
        drop.onFace = true
        drops.append(drop)
    }

    // MARK: Fireflies

    func updateFireflies(dt: Double) {
        let wanted = fireflyTarget
        guard wanted > 0 || !fireflies.isEmpty else { return }
        let active = fireflies.reduce(0) { $0 + ($1.leaving ? 0 : 1) }
        if active < wanted, seasonRandom.unit() < dt * 2.5 {
            let start = fireflyDestination()
            fireflies.append(Firefly(position: start, velocity: Point(), target: fireflyDestination(),
                                     retarget: seasonRandom.value(4, 9), speed: seasonRandom.value(11, 21),
                                     rate: seasonRandom.value(0.9, 1.7), phase: seasonRandom.unit(),
                                     size: seasonRandom.value(11, 16), seed: seasonRandom.unit(), fade: 0, leaving: false, glow: 0))
        } else if active > wanted, let k = fireflies.firstIndex(where: { !$0.leaving }) {
            fireflies[k].leaving = true
        }
        let t = elapsed
        let avoid = 150.0
        for k in fireflies.indices {
            var f = fireflies[k]
            f.fade = f.leaving ? max(0, f.fade - dt / 1.6) : min(1, f.fade + dt / 2.2)
            f.retarget -= dt
            if f.retarget <= 0 || f.position.distance(to: f.target) < 10 {
                f.target = fireflyDestination(); f.retarget = seasonRandom.value(5, 11)
            }
            let tx = f.target.x - f.position.x, ty = f.target.y - f.position.y
            let distance = max(0.001, hypot(tx, ty))
            let pace = min(f.speed, distance * 0.8)
            let ph = f.phase * 6.2832
            let wanderX = sin(t * 0.83 + ph * 7.1) * 9 + sin(t * 2.1 + ph * 3) * 4
            let wanderY = cos(t * 0.67 + ph * 5.3) * 7 + sin(t * 1.7 + ph) * 3
            var ax = (tx / distance * pace + wanderX - f.velocity.x) * 1.1
            var ay = (ty / distance * pace + wanderY - f.velocity.y) * 1.1
            if let pointer {
                let dx = f.position.x - pointer.x, dy = f.position.y - pointer.y
                let d = hypot(dx, dy)
                if d < avoid, d > 0.1 {
                    let k = 1 - d / avoid
                    ax += dx / d * 700 * k * k; ay += dy / d * 700 * k * k
                }
            }
            f.velocity.x += ax * dt; f.velocity.y += ay * dt
            let v = hypot(f.velocity.x, f.velocity.y)
            if v > 110 { f.velocity.x *= 110 / v; f.velocity.y *= 110 / v }
            f.position.x += f.velocity.x * dt; f.position.y += f.velocity.y * dt
            let top = max(8, topInset + 8)
            if f.position.x < 6 { f.position.x = 6; f.velocity.x = abs(f.velocity.x) }
            if f.position.x > width - 6 { f.position.x = width - 6; f.velocity.x = -abs(f.velocity.x) }
            if f.position.y < top { f.position.y = top; f.velocity.y = abs(f.velocity.y) }
            if f.position.y > height - 6 { f.position.y = height - 6; f.velocity.y = -abs(f.velocity.y) }
            // Slow flashes with long dim pauses.
            let s = sin(t * f.rate + ph)
            let flash = pow(max(0, s), 3)
            f.glow = (0.3 + 0.7 * flash) * f.fade
            fireflies[k] = f
        }
        fireflies.removeAll { $0.leaving && $0.fade <= 0 }
    }

    /// Somewhere near an edge: above a window's top, beside a window, or low over the bottom of the screen.
    func fireflyDestination() -> Point {
        let r = seasonRandom.unit()
        let windows = surfaces.filter { $0.geometry.id != 0 }
        var p: Point
        if r < 0.42 || windows.isEmpty {
            p = Point(seasonRandom.value(30, max(31, width - 30)), height - seasonRandom.value(14, 110))
        } else {
            let g = windows[Int(seasonRandom.unit() * Double(windows.count)) % windows.count].geometry
            if r < 0.8 {
                p = Point(seasonRandom.value(g.x + 10, g.x + max(11, g.width - 10)), g.y - seasonRandom.value(8, 46))
            } else {
                let x = seasonRandom.unit() < 0.5 ? g.x - seasonRandom.value(6, 26) : g.x + g.width + seasonRandom.value(6, 26)
                p = Point(x, g.y + seasonRandom.value(14, max(20, min(g.height, 220))))
            }
        }
        return Point(min(width - 10, max(10, p.x)), min(height - 8, max(topInset + 12, p.y)))
    }
}
