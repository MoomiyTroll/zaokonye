import Foundation

/// An icicle hanging from a window's top edge, below a long-standing drift.
/// Its root sits on the window edge at `fraction` of the surface width, so it follows moves and resizes.
public struct Icicle: Sendable {
    public var id: UInt64
    public var surfaceID: UInt32
    public var fraction: Double
    public var length: Double
    public var targetLength: Double
    /// Width at the root, points.
    public var width: Double
    /// Stable 0…1 value for irregular ripples in the shader.
    public var seed: Double
    /// 0 … 1 swelling of the water drop at the tip.
    public var drip: Double
    var growthSpeed: Double
    /// Hangs from the window's bottom edge (eaves) instead of its top edge under the drift.
    public var onBottom = false
}

/// A broken icicle tumbling down. `position` is the centre of the icicle; at angle 0 it points down.
public struct FallingIcicle: Sendable {
    public var position: Point
    public var velocity: Point
    public var angle: Double
    public var angularVelocity: Double
    public var length: Double
    public var width: Double
    public var seed: Double
    var sourceSurfaceID: UInt32
    var lifetime: Double
    /// Root → tip unit vector.
    public var axis: Point { Point(-sin(angle), cos(angle)) }
    public var root: Point { Point(position.x - axis.x * length / 2, position.y - axis.y * length / 2) }
    public var tip: Point { Point(position.x + axis.x * length / 2, position.y + axis.y * length / 2) }
    var lowest: Double { max(root.y, tip.y) }
}

/// A glittering splinter of a shattered icicle.
public struct IceShard: Sendable {
    public var position: Point
    public var velocity: Point
    public var angle: Double
    public var spin: Double
    public var size: Double
    public var lifetime: Double
    public var maxLifetime: Double
    public var seed: Double
    var floorY: Double
    var floorLeft: Double
    var floorRight: Double
    public var opacity: Double { min(1, max(0, lifetime / maxLifetime) * 2.2) }
}

/// Melt water. While `surfaceID` is set the drop clings to that window's side edge and runs down it.
public struct WaterDrop: Sendable {
    public var position: Point
    public var velocity: Point
    public var radius: Double
    public var lifetime: Double
    public var surfaceID: UInt32?
    /// Offset from the surface origin while clinging.
    var offset: Point
    var stuck: Double
    var hang: Double
    var sourceSurfaceID: UInt32
    /// A summer rain drop running down the window face (at `offset.x`) instead of a side edge.
    var onFace = false
    public var opacity: Double { min(1, max(0, lifetime) / 0.4) }
    /// Visible streak length: drops stretch with speed.
    public var streak: Double { radius * 2 + min(16, hypot(velocity.x, velocity.y) * 0.035) }
}

/// A flattened snowball splash stuck to a window face (or the desktop, surface 0).
public struct SnowSplat: Sendable {
    public var id: UInt64
    public var surfaceID: UInt32
    /// Offset from the surface origin (window top-left).
    public var offset: Point
    public var radius: Double
    public var age: Double
    public var seed: Double
    public var angle: Double
    /// Points slid down the glass so far; the shader stretches a trail by this.
    public var slid: Double
    var slideSpeed: Double
    public var opacity: Double {
        let fadeIn = min(1, age / 0.05)
        return fadeIn * (1 - smoothstep(6.5, 9.5, age))
    }
}

/// One stroke of a frost fern. `birth` is the growth level (0…1) at which it appears.
public struct FrostSegment: Sendable {
    public var a: Point
    public var b: Point
    public var width: Double
    public var birth: Double
}

func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let t = min(1, max(0, (x - a) / (b - a)))
    return t * t * (3 - 2 * t)
}

/// Feathery dendritic frost growing from the four screen corners, deterministic per seed.
public enum FrostPattern {
    /// Fraction of the screen width/height frost may reach from each corner.
    public static let reach = 0.22
    public static let segmentBudget = 6500

    public static func generate(width: Double, height: Double, seed: UInt64) -> [FrostSegment] {
        var random = RandomSource(state: seed == 0 ? 7 : seed)
        let reachX = max(40, width * reach), reachY = max(40, height * reach)
        var output: [FrostSegment] = []
        output.reserveCapacity(segmentBudget)
        func norm(_ p: Point) -> Double { sqrt(pow(p.x / reachX, 2) + pow(p.y / reachY, 2)) }

        for corner in 0..<4 {
            let sx = corner % 2 == 0 ? 1.0 : -1.0, ox = sx > 0 ? 0.0 : width
            let sy = corner < 2 ? 1.0 : -1.0, oy = sy > 0 ? 0.0 : height
            func toWorld(_ p: Point) -> Point { Point(ox + sx * p.x, oy + sy * p.y) }
            func add(_ a: Point, _ b: Point, width w: Double, birth: Double) {
                guard output.count < segmentBudget, norm(b) <= 1, norm(a) <= 1,
                      a.x >= 0, a.y >= 0, b.x >= 0, b.y >= 0 else { return }
                output.append(FrostSegment(a: toWorld(a), b: toWorld(b), width: w, birth: min(1, max(0, birth))))
            }
            /// A feathery frond: a gently curling stem with short forward-swept barbs on both sides.
            func frond(from start: Point, angle: Double, length: Double, curl: Double, width w: Double, birth: Double) {
                var p = start, a = angle, travelled = 0.0
                let step = 3.2
                while travelled < length, output.count < segmentBudget {
                    let q = Point(p.x + cos(a) * step, p.y + sin(a) * step)
                    let k = travelled / max(length, 1)
                    let b = birth + travelled / (reachX + reachY) * 1.4
                    add(p, q, width: w * (1 - 0.55 * k), birth: b)
                    let barb = (1 - k * 0.75) * random.value(2.2, 4.2) * min(1, length / 18)
                    if barb > 0.9 {
                        for side in [-1.0, 1.0] where random.unit() < 0.88 {
                            let ba = a + side * random.value(0.7, 0.95)
                            add(q, Point(q.x + cos(ba) * barb, q.y + sin(ba) * barb), width: 0.4, birth: b + 0.01)
                        }
                    }
                    a += curl + random.value(-0.05, 0.05)
                    p = q; travelled += step
                }
            }
            let trunks = 4 + Int(random.unit() * 2)
            for _ in 0..<trunks {
                let alongX = random.unit() < 0.5
                let start = random.value(0, 0.55) * (alongX ? reachX : reachY)
                var p = alongX ? Point(start, 0) : Point(0, start)
                var angle = alongX ? random.value(0.35, 1.2) : .pi / 2 - random.value(0.35, 1.2)
                let curl = random.value(-0.018, 0.018)
                let limit = random.value(0.6, 1.0)
                var side = random.unit() < 0.5 ? 1.0 : -1.0
                var step = 0
                while norm(p) < limit, output.count < segmentBudget {
                    let next = Point(p.x + cos(angle) * 4, p.y + sin(angle) * 4)
                    let n = norm(p)
                    let birth = n * 0.88 + 0.02
                    add(p, next, width: 1.1 - 0.55 * n, birth: birth)
                    step += 1
                    if step % 2 == 0 {
                        // Fronds shorten towards the growing tip, like a fern leaf.
                        let remaining = max(0, limit - n)
                        let length = (8 + remaining * 70) * random.value(0.55, 1.0)
                        frond(from: next, angle: angle + side * random.value(0.6, 0.95), length: length,
                              curl: -side * random.value(0.01, 0.035), width: 0.75, birth: birth + 0.015)
                        side = -side
                    }
                    angle += curl + random.value(-0.05, 0.05)
                    p = next
                }
            }
        }
        return output
    }
}
