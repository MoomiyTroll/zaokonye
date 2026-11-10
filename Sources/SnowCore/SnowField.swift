import Foundation

/// Airborne particle kinds. The raw value is what the GPU sees: `kind` of a procedural field and of every
/// CPU particle instance. Snow.metal maps a kind to a material in `particleStyle`.
/// Fields of every kind share the same stateless motion; `fieldSway` and the shader's per-kind sprite differ.
public enum ParticleKind: UInt32, Sendable, CaseIterable {
    /// Round flake; crystals for the mid-sized ones.
    case snow = 0
    /// Puff of knocked snow (short-lived, gravity).
    case debris = 1
    case petal = 2
    case raindrop = 3
    case firefly = 4
    case leaf = 5

    /// Side-to-side sway relative to snow in the GPU field. Mirrored by `kindSway` in Snow.metal.
    public var fieldSway: Double {
        switch self {
        case .petal: return 2.4
        case .raindrop: return 0.06
        case .leaf: return 3.0
        default: return 1
        }
    }
}

/// Stateless falling snow, drawn on the GPU.
///
/// Every flake is a pure function of its index, the field's seed and a few integrated clocks
/// (`SnowFieldState`). Nothing is stored per flake, so tens of thousands of flakes cost the CPU nothing.
/// The math is mirrored exactly by `fieldVertex` in Snow.metal; `SnowField.flake(_:)` is the Swift copy
/// used by checks and diagnostics.
///
/// Wrapping: every flake's fall speed is quantised so that it travels a whole number of screen heights
/// while `fall` runs through one `fallPeriod`; the same trick for wind (`driftPeriods` screen widths) and sway
/// (`timePeriod`). The CPU wraps the clocks without any flake jumping, and Float precision stays bounded.
public struct SnowField: Sendable, Equatable {
    public static let fallPeriod = 512.0
    public static let driftPeriods = 64.0
    public static let timePeriod = 2048.0
    /// Flakes wrap this far outside the screen.
    public static let margin = 24.0

    public var kind: ParticleKind
    public var count: Int
    public var firstIndex: UInt32
    /// 0 = far … 1 = near.
    public var depthLow: Double
    public var depthHigh: Double
    /// > 1 puts more flakes in the far part of the range.
    public var depthBias: Double
    public var seed: UInt32

    public init(kind: ParticleKind = .snow, count: Int, firstIndex: UInt32 = 0, depthLow: Double, depthHigh: Double,
                depthBias: Double = 1.5, seed: UInt32 = 0x5EED) {
        self.kind = kind; self.count = count; self.firstIndex = firstIndex
        self.depthLow = depthLow; self.depthHigh = depthHigh; self.depthBias = depthBias; self.seed = seed
    }

    /// One flake at the given state, exactly as the vertex shader places it.
    public struct Flake: Sendable {
        public var position: Point
        public var radius: Double
        public var depth: Double
        public var opacity: Double
        /// Points per second at fall rate 1.
        public var speed: Double
    }

    /// Integer hash shared with Snow.metal (`fieldHash`).
    public static func hash(_ value: UInt32) -> UInt32 {
        var x = value
        x ^= x >> 16; x = x &* 0x7FEB_352D
        x ^= x >> 15; x = x &* 0x846C_A68B
        x ^= x >> 16
        return x
    }

    static func unit(_ index: UInt32, _ slot: UInt32, _ seed: UInt32) -> Double {
        Double(hash(index &* 8 &+ slot &+ seed &* 0x9E37_79B9) >> 8) / 16_777_216.0
    }

    public func flake(_ i: Int, state: SnowFieldState, width: Double, height: Double) -> Flake {
        let index = firstIndex &+ UInt32(i)
        func u(_ slot: UInt32) -> Double { Self.unit(index, slot, seed) }
        let m = Self.margin
        let spanX = width + 2 * m, spanY = height + 2 * m
        let depth = depthLow + (depthHigh - depthLow) * pow(u(0), depthBias)
        var radius = 0.5 + 2.3 * pow(depth, 1.3)
        if depth > 0.92 { radius += (depth - 0.92) / 0.08 * 3.0 }
        let parallax = 0.55 + 0.7 * depth
        let speed = (22 + 30 * u(1) + radius * 8) * parallax
        let n = max(1, (speed * Self.fallPeriod / spanY).rounded())
        let fallSpeed = n * spanY / Self.fallPeriod
        let response = ((0.4 + 0.8 * depth) * 64).rounded() / 64
        let amplitude = (6 + radius * 4) * (0.6 + 0.8 * u(2)) * kind.fieldSway
        let step = 2 * Double.pi / Self.timePeriod
        let frequency = max(1, ((0.5 + 0.6 * u(3)) / step).rounded()) * step
        let phase = u(4) * 2 * .pi
        let turbulence = state.turbulence
        var x = u(5) * spanX + state.drift * response
            + sin(state.time * frequency + phase) * amplitude * (1 + turbulence)
            + sin(state.time * frequency * 3 + phase * 1.7) * amplitude * 0.6 * turbulence
        var y = u(6) * spanY + state.fall * fallSpeed + cos(state.time * frequency * 2 + phase) * amplitude * 0.3 * turbulence
        x = x - spanX * floor(x / spanX) - m
        y = y - spanY * floor(y / spanY) - m
        var opacity = (0.28 + 0.62 * depth) * (0.75 + 0.25 * u(7))
        if depth > 0.92 { opacity *= 0.45 }
        return Flake(position: Point(x, y), radius: radius, depth: depth, opacity: opacity, speed: fallSpeed)
    }
}

/// Clocks that drive the GPU fields. All wrapped (see `SnowField`).
public struct SnowFieldState: Sendable, Equatable {
    /// Integrated fall, seconds at rate 1, wrapped to `SnowField.fallPeriod`.
    public internal(set) var fall = 0.0
    /// Integrated sideways travel in points at response 1, wrapped to `driftPeriods` screen widths.
    public internal(set) var drift = 0.0
    /// Sway clock, wrapped to `SnowField.timePeriod`.
    public internal(set) var time = 0.0
    /// Current fall rate (1 = steady snow without wind).
    public internal(set) var fallRate = 1.0
    /// Current sideways speed in points per second at response 1 (wind plus gusts).
    public internal(set) var windSpeed = 0.0
    /// 0 … 1: extra flutter during gusts.
    public internal(set) var turbulence = 0.0
    /// Extra wind from blizzard gusts, in `SnowConfiguration.wind` units.
    public internal(set) var gust = 0.0
    public init() {}

    mutating func advance(dt: Double, fallRate: Double, windSpeed: Double, spanX: Double) {
        self.fallRate = fallRate; self.windSpeed = windSpeed
        fall += fallRate * dt
        if fall >= SnowField.fallPeriod { fall -= SnowField.fallPeriod * floor(fall / SnowField.fallPeriod) }
        let driftSpan = spanX * SnowField.driftPeriods
        drift += windSpeed * dt
        if drift >= driftSpan || drift < 0 { drift -= driftSpan * floor(drift / driftSpan) }
        time += dt
        if time >= SnowField.timePeriod { time -= SnowField.timePeriod }
    }
}

extension Snowfall {
    /// GPU flakes per million square points (at quality 1).
    public var fieldDensity: Double {
        switch self { case .light: return 600; case .steady: return 1500; case .blizzard: return 2700 }
    }
    /// Analytic accumulation on open surface, points of depth per second.
    public var accumulationRate: Double {
        switch self { case .light: return 0.05; case .steady: return 0.11; case .blizzard: return 0.3 }
    }
    /// > 1: more far, tiny flakes.
    var depthBias: Double {
        switch self { case .light: return 1.3; case .steady: return 1.5; case .blizzard: return 1.8 }
    }
}

extension SnowWorld {
    /// The GPU flake fields for the current snowfall and screen: one behind the drifts (far) and one in front of
    /// everything (near). Counts scale with screen area and `configuration.quality`.
    public var snowFields: [SnowField] {
        let snowfall = configuration.snowfall
        let season = configuration.season
        let density = snowfall.fieldDensity * season.fieldDensityScale
        let total = min(16_000, Int(density * width * height / 1_000_000 * configuration.quality))
        guard total > 0 else { return [] }
        let kind = season.fieldKind
        // Big petals and leaves keep a larger share in the near field so they read as individual things.
        let far = Int(Double(total) * (kind == .snow || kind == .raindrop ? 0.64 : 0.55))
        return [
            SnowField(kind: kind, count: far, firstIndex: 0, depthLow: 0, depthHigh: 0.55, depthBias: snowfall.depthBias, seed: fieldSeed),
            SnowField(kind: kind, count: total - far, firstIndex: 100_000, depthLow: 0.55, depthHigh: 1, depthBias: 1.25, seed: fieldSeed)
        ]
    }

    /// Flakes in the air: GPU fields plus simulated ones.
    public var flakesInAir: Int {
        snowFields.reduce(0) { $0 + $1.count } + particles.reduce(0) { $0 + ($1.debris || $1.kind != .snow ? 0 : 1) }
    }

    /// Effective sideways wind (configuration plus gusts), in `SnowConfiguration.wind` units.
    public var effectiveWind: Point { Point(configuration.wind.x + field.gust, configuration.wind.y) }

    /// Fall rate of the GPU fields: snowfall speed, sped up or held back by vertical wind.
    var fieldFallRate: Double {
        max(0.15, configuration.snowfall.speed * configuration.season.fallScale + configuration.wind.y * 0.75)
    }

    func updateField(dt: Double) {
        var target = 0.0
        if configuration.snowfall == .blizzard {
            let t = elapsed
            let n = sin(t * 0.31 + 1.2) * 0.6 + sin(t * 0.83 + 1.3) * 0.3 + sin(t * 1.9 + 0.4) * 0.1
            let gustiness = max(0, n)
            let direction = configuration.wind.x >= 0 ? 1.0 : -1.0
            field.gust = direction * (0.4 + 0.85 * gustiness)
            target = 0.3 + 0.7 * gustiness
        } else {
            field.gust = 0
        }
        // Turbulence scales the flakes' sway: eased, so switching snowfall never makes flakes jump.
        field.turbulence += (target - field.turbulence) * min(1, dt / 1.5)
        field.advance(dt: dt, fallRate: fieldFallRate, windSpeed: effectiveWind.x * 160,
                      spanX: width + 2 * SnowField.margin)
        pointerPush *= exp(-dt / 0.35)
        if pointerPush < 0.01 { pointerPush = 0 }
    }

    // MARK: Analytic accumulation

    /// Depth added to every open bin: rate × slow per-bin variation × wind bias × exposure.
    /// Bins covered by a window in front (`exposed == false`) get nothing; bins under another snow-catching
    /// edge higher up (along the wind slant) are sheltered and get a tenth.
    func accumulate(dt: Double) {
        // Only what the season lets settle: snow in winter, a thin petal layer in spring.
        guard let wanted = configuration.season.layer, wanted == layer, !layerClearing else { return }
        let rate = configuration.snowfall.accumulationRate * dt * (layer == .petals ? 0.12 : 1)
        guard rate > 0 else { return }
        let windBias = max(-1, min(1, effectiveWind.x)) * 0.4
        for s in surfaces.indices {
            let g = surfaces[s].geometry
            let count = surfaces[s].depths.count
            guard count > 1 else { continue }
            let phase = Double(g.id % 97) * 1.7
            let exposure = surfaces[s].exposure
            for i in 0..<count where g.exposed[i] && exposure[i] > 0 {
                let t = Double(i) / Double(count - 1)
                let variation = 0.72 + 0.2 * sin(Double(i) * 0.21 + phase) + 0.12 * sin(Double(i) * 0.057 + phase * 0.3)
                let bias = 1 + windBias * (2 * t - 1)
                let add = rate * variation * bias * exposure[i]
                let limit = capacity(id: g.id, bin: i)
                if surfaces[s].depths[i] < limit { surfaces[s].depths[i] = min(limit, surfaces[s].depths[i] + add) }
            }
        }
    }

    /// Recomputes `exposure` for every surface: 1 open sky, 0.1 under another edge upwind, 0 covered.
    func updateExposure() {
        let fall = max(20, 60 * fieldFallRate)
        let slant = max(-3, min(3, effectiveWind.x * 160 / fall))
        shelterSlant = slant
        for s in surfaces.indices {
            let g = surfaces[s].geometry
            var exposure = Array(repeating: 0.0, count: g.binCount)
            for i in 0..<g.binCount where g.exposed[i] {
                let x = g.x + Double(i) * SurfaceGeometry.spacing
                var sheltered = false
                for t in surfaces.indices where t != s {
                    let above = surfaces[t].geometry
                    guard above.y < g.y - 1 else { continue }
                    let source = x - slant * (g.y - above.y)
                    if let j = above.bin(at: source), above.exposed[j] { sheltered = true; break }
                }
                exposure[i] = sheltered ? 0.1 : 1
            }
            surfaces[s].exposure = exposure
        }
    }
}
