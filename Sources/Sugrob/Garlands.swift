import Foundation
import SnowCore
import simd

/// One light on a garland, in overlay (top-left origin) points.
struct GarlandBulb: Equatable {
    var position: Point
    /// Linear RGB, not premultiplied.
    var color: SIMD3<Float>
    /// 0…1 brightness for this frame, already scaled by the user's brightness.
    var brightness: Float
    var radius: Float
}

/// A wire strung along the visible part of a window's top edge.
struct GarlandStrand: Equatable {
    var surfaceID: UInt32
    /// Polyline of the sagging wire.
    var wire: [Point]
    var bulbs: [GarlandBulb]
}

/// Garlands that decorate without getting in the way:
/// - only on windows wide enough (≥ 180 pt) and never on the active window or the screen floor;
/// - the wire sits on the window's top edge and sags at most ~4 pt into the title bar, clear of
///   the traffic-light buttons (the first 84 pt of the edge stay free);
/// - bulbs are tiny (1.5–2.1 pt) and dim by default; brightness follows the user's slider;
/// - only exposed stretches of an edge get lights (a window covering part of the edge breaks the wire);
/// - geometry is pure: same input → same output, so it can be cached until windows move.
/// Where garlands may go. Mac windows keep their traffic-light corner free; iPhone cards have none.
struct GarlandOptions: Equatable {
    var minimumWidth = 180.0
    var leadingInset = 84.0
    var maxStrands = 8
    static let mac = GarlandOptions()
    static let phone = GarlandOptions(minimumWidth: 120, leadingInset: 16, maxStrands: 5)
}

enum GarlandLayout {
    static let minimumWidth = 180.0
    static let trafficLightsInset = 84.0
    static let endInset = 18.0
    static let anchorSpacing = 64.0
    static let maxSag = 4.0
    static let bulbSpacing = 16.0
    static let maxStrands = 8

    /// Palette: warm white, amber, berry red, pine green, ice blue. Festive adds gold and magenta.
    static let calmPalette: [SIMD3<Float>] = [
        SIMD3(1.0, 0.86, 0.62), SIMD3(1.0, 0.68, 0.28), SIMD3(0.95, 0.30, 0.34),
        SIMD3(0.36, 0.86, 0.52), SIMD3(0.48, 0.70, 1.0)
    ]
    static let festivePalette: [SIMD3<Float>] = calmPalette + [SIMD3(1.0, 0.82, 0.30), SIMD3(0.92, 0.42, 0.95)]

    /// Static geometry for the given surfaces (wire + bulb anchor points). Rebuild only when surfaces change.
    static func strands(for surfaces: [SurfaceGeometry], activeID: UInt32?, festive: Bool,
                        options: GarlandOptions = .mac) -> [GarlandStrand] {
        let palette = festive ? festivePalette : calmPalette
        var result: [GarlandStrand] = []
        // Widest windows first: a few good garlands beat a dozen tiny ones.
        let candidates = surfaces
            .filter { $0.id != 0 && $0.id != activeID && $0.width >= options.minimumWidth }
            .sorted { $0.width > $1.width }
        for surface in candidates {
            for span in exposedSpans(of: surface, leadingInset: options.leadingInset) {
                guard result.count < options.maxStrands else { return result }
                if let strand = strand(on: surface, from: span.lowerBound, to: span.upperBound, palette: palette) {
                    result.append(strand)
                }
            }
        }
        return result
    }

    /// Per-frame brightness: calm mode breathes slowly and out of phase; festive mode adds a soft chase.
    static func animate(_ strands: [GarlandStrand], time: Double, brightness: Double, festive: Bool) -> [GarlandStrand] {
        let level = Float(min(1, max(0, brightness)))
        return strands.map { strand in
            var copy = strand
            for i in copy.bulbs.indices {
                let phase = Double(i) * 0.83 + Double(strand.surfaceID % 17) * 0.37
                var glow = 0.62 + 0.38 * sin(time * 0.9 + phase)          // slow breathing
                if festive {
                    let chase = 0.5 + 0.5 * sin(time * 3.2 - Double(i) * 0.55)
                    glow = 0.45 + 0.55 * max(glow * 0.6, chase)
                }
                copy.bulbs[i].brightness = Float(glow) * level
            }
            return copy
        }
    }

    // MARK: Geometry

    private static func exposedSpans(of surface: SurfaceGeometry, leadingInset: Double) -> [ClosedRange<Double>] {
        let left = surface.x + leadingInset
        let right = surface.x + surface.width - endInset
        guard right - left >= 60 else { return [] }
        var spans: [ClosedRange<Double>] = []
        var start: Double?
        for i in 0..<surface.binCount {
            let x = surface.x + Double(i) * SurfaceGeometry.spacing
            let usable = x >= left && x <= right && surface.exposed[i]
            if usable, start == nil { start = x }
            if !usable || i == surface.binCount - 1, let s = start {
                let end = usable ? x : x - SurfaceGeometry.spacing
                if end - s >= 60 { spans.append(s...end) }
                start = nil
            }
        }
        return spans
    }

    private static func strand(on surface: SurfaceGeometry, from left: Double, to right: Double,
                               palette: [SIMD3<Float>]) -> GarlandStrand? {
        let length = right - left
        let segments = max(1, Int((length / anchorSpacing).rounded()))
        let segmentLength = length / Double(segments)
        let edgeY = surface.y + 1.0
        // Catenary-like sag per segment: parabola, deeper for longer segments, capped.
        let sag = min(maxSag, segmentLength * 0.06)
        func y(at x: Double) -> Double {
            let t = (x - left) / segmentLength
            let local = t - floor(t)
            return edgeY + sag * 4 * local * (1 - local)
        }
        var wire: [Point] = []
        let step = 4.0
        var x = left
        while x < right { wire.append(Point(x, y(at: x))); x += step }
        wire.append(Point(right, y(at: right)))

        var bulbs: [GarlandBulb] = []
        let count = Int(length / bulbSpacing)
        guard count >= 3 else { return nil }
        let seed = UInt64(surface.id) &* 0x9E37_79B9
        for i in 0..<count {
            let bx = left + (Double(i) + 0.5) * length / Double(count)
            let colorIndex = Int((UInt64(i) &+ seed) % UInt64(palette.count))
            let radius = Float(1.5 + 0.6 * Double((UInt64(i) &* 7 &+ seed) % 5) / 4)
            // Bulbs hang just under the wire.
            bulbs.append(GarlandBulb(position: Point(bx, y(at: bx) + 1.6), color: palette[colorIndex],
                                     brightness: 0.6, radius: radius))
        }
        return GarlandStrand(surfaceID: surface.id, wire: wire, bulbs: bulbs)
    }
}

// MARK: - New Year salute

/// A short midnight salute: rockets rise from the bottom of the screen and burst into sparks
/// that fall with gravity and fade. Pure simulation; the renderer draws `sparks` and `rockets`.
struct SaluteSimulation {
    struct Rocket { var position: Point; var velocity: Point; var color: SIMD3<Float>; var fuse: Double }
    struct Spark { var position: Point; var velocity: Point; var color: SIMD3<Float>; var life: Double; var maxLife: Double }

    private(set) var rockets: [Rocket] = []
    private(set) var sparks: [Spark] = []
    private(set) var elapsed = 0.0
    let width: Double, height: Double
    /// Launch window in seconds; after it only the remaining sparks finish.
    var duration = 90.0
    private var nextLaunch = 0.0
    private var random: UInt64

    init(width: Double, height: Double, seed: UInt64 = 0x5A1_07E) {
        self.width = max(1, width); self.height = max(1, height)
        random = seed == 0 ? 1 : seed
    }

    var isFinished: Bool { elapsed > duration && rockets.isEmpty && sparks.isEmpty }

    mutating func update(delta: Double) {
        guard delta.isFinite, delta > 0 else { return }
        let dt = min(delta, 1.0 / 25)
        elapsed += dt
        if elapsed < duration, elapsed >= nextLaunch {
            launch()
            // Denser in the first seconds, then calmer.
            nextLaunch = elapsed + (elapsed < 8 ? value(0.25, 0.6) : value(0.8, 2.2))
        }
        var keptRockets: [Rocket] = []
        for var rocket in rockets {
            rocket.velocity.y += 160 * dt
            rocket.position.x += rocket.velocity.x * dt
            rocket.position.y += rocket.velocity.y * dt
            rocket.fuse -= dt
            if rocket.fuse <= 0 || rocket.velocity.y > -40 { burst(rocket) } else { keptRockets.append(rocket) }
        }
        rockets = keptRockets
        var keptSparks: [Spark] = []
        keptSparks.reserveCapacity(sparks.count)
        for var spark in sparks {
            spark.velocity.y += 90 * dt
            spark.velocity.x *= exp(-1.4 * dt); spark.velocity.y *= exp(-0.9 * dt)
            spark.position.x += spark.velocity.x * dt
            spark.position.y += spark.velocity.y * dt
            spark.life -= dt
            if spark.life > 0, spark.position.y < height + 20 { keptSparks.append(spark) }
        }
        sparks = keptSparks
    }

    /// Spark alpha 0…1 (fast fade at the end, slight flicker).
    func alpha(of spark: Spark) -> Float {
        let t = max(0, spark.life / spark.maxLife)
        let flicker = 0.85 + 0.15 * sin(spark.life * 40 + spark.position.x)
        return Float(min(1, t * 1.6) * flicker)
    }

    private mutating func launch() {
        guard rockets.count < 6 else { return }
        let palette = GarlandLayout.festivePalette
        let color = palette[Int(unit() * Double(palette.count)) % palette.count]
        rockets.append(Rocket(position: Point(value(width * 0.15, width * 0.85), height + 4),
                              velocity: Point(value(-40, 40), -value(height * 0.75, height * 1.05)),
                              color: color, fuse: value(1.0, 1.6)))
    }

    private mutating func burst(_ rocket: Rocket) {
        let count = min(130, 2400 - sparks.count)
        guard count > 0 else { return }
        let speed = value(140, 240)
        for _ in 0..<count {
            // A sphere of sparks seen from the side: random directions, speeds filling the disc.
            let angle = value(0, 2 * .pi)
            let v = speed * (0.25 + 0.75 * sqrt(unit()))
            let tint = unit() < 0.2 ? SIMD3<Float>(1, 0.95, 0.85) : rocket.color
            let life = value(1.2, 2.0)
            sparks.append(Spark(position: rocket.position, velocity: Point(cos(angle) * v, sin(angle) * v),
                                color: tint, life: life, maxLife: life))
        }
    }

    private mutating func unit() -> Double {
        random ^= random << 13; random ^= random >> 7; random ^= random << 17
        return Double(random >> 11) / Double(UInt64(1) << 53)
    }
    private mutating func value(_ a: Double, _ b: Double) -> Double { a + unit() * (b - a) }
}

/// Countdown text for the last minute of the year ("10", "9", … "1").
enum NewYearCountdown {
    static func label(for holiday: Holiday) -> String? {
        if case let .countdown(seconds) = holiday, seconds <= 10, seconds > 0 { return "\(seconds)" }
        return nil
    }
}
