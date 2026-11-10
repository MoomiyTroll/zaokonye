import Foundation
import SnowCore
import simd

struct GPUVertex {
    var position: SIMD2<Float>
    var uv: SIMD2<Float>
    var color: SIMD4<Float>
    var style: SIMD2<Float>
}

/// Material ids understood by Snow.metal (`style.x`).
enum SnowStyle {
    /// Falling flake, soft round. `style.y` = depth 0 (far) … 1 (near).
    static let flake: Float = 0
    /// Packed snowball, volumetric. `style.y` = radius in points (grain scale).
    static let snowball: Float = 1
    /// Flat untextured triangle.
    static let flat: Float = 2
    /// Six-arm crystal. `style.y` = rotation.
    static let crystal: Float = 3
    /// Drift / chunk body. uv = (distance below crest, distance below base), `style.y` = sparkle coordinate,
    /// color = (slope light, contact shadow strength, sparkle strength, opacity). For chunks sparkle is −1 and
    /// `style.y` is the distance to the chunk's ends instead.
    static let drift: Float = 4
    /// Soft elliptical contact shadow.
    static let shadow: Float = 5
    /// Glossy coal.
    static let coal: Float = 6
    /// Carrot cone. uv = (0 at base … 1 at tip, −1 top … 1 bottom).
    static let carrot: Float = 7
    /// Knitted scarf. uv = (points along length, −1 … 1 across), `style.y` = total length.
    static let scarf: Float = 8
    /// Translucent icicle. uv = (points across from the axis, points along from the root),
    /// color = (length, half width at root, seed, tip drop 0…1), `style.y` = opacity.
    static let icicle: Float = 9
    /// Ice splinter. uv = −1…1 quad, color.a = opacity, `style.y` = seed (twinkle phase).
    static let shard: Float = 10
    /// Water drop with a streak. uv = (across, along) in drop radii, 0 at the head centre and negative
    /// towards the tail; color = (tail length in radii, –, –, opacity).
    static let drop: Float = 11
    /// Snowball splash on glass. uv = position in splat radii (y down), color = (seed, smear length in radii,
    /// rotation, opacity).
    static let splat: Float = 12
    /// Frost fern stroke. uv = (along 0…1, points across), color = (half width, –, –, opacity).
    static let frost: Float = 13
    /// Frost haze near the corners. color.a = per-vertex opacity, the shader adds a crystalline grain.
    static let frostHaze: Float = 14
}

enum SnowMesh {
    /// macOS 26 window corner radius in points. Drifts round off over it instead of floating past it.
    static let cornerRadius = SurfaceGeometry.cornerRadius
    /// Feather band drawn above a crest so its edge is antialiased in the shader.
    private static let crestMargin = 2.5
    /// Contact shadow band drawn below the window edge.
    private static let shadowMargin = 5.0

    static func vertices(world: SnowWorld, opacity: Double) -> [GPUVertex] {
        var vertices: [GPUVertex] = []
        let frostVisible = world.configuration.frost && world.frostLevel > 0.001
        vertices.reserveCapacity(world.particles.count * 6 + 12000 + (frostVisible ? world.frostSegments.count * 6 + 6000 : 0))
        let alpha = Float(opacity)
        if frostVisible { frost(&vertices, world: world, opacity: alpha) }
        let geometry = Dictionary(world.surfaces.map { ($0.geometry.id, $0.geometry) }, uniquingKeysWith: { a, _ in a })
        for splat in world.splats {
            guard let g = geometry[splat.surfaceID] else { continue }
            splatDecal(&vertices, splat: splat, at: Point(g.x + splat.offset.x, g.y + splat.offset.y), opacity: alpha)
        }
        for icicle in world.icicles where icicle.length > 0.4 {
            guard let g = geometry[icicle.surfaceID] else { continue }
            let root = Point(g.x + icicle.fraction * g.width, g.y - 1.2)
            iceSpike(&vertices, root: root, axis: Point(0, 1), length: icicle.length + 1.2, width: icicle.width,
                     seed: icicle.seed, drip: icicle.drip, opacity: alpha)
        }
        if world.configuration.accumulation {
            for surface in world.surfaces { drift(&vertices, surface: surface, world: world, opacity: alpha) }
        }
        for drop in world.drops { waterDrop(&vertices, drop: drop, opacity: alpha) }
        for chunk in world.chunks { chunkBody(&vertices, chunk: chunk, opacity: alpha * Float(chunk.opacity)) }
        for piece in world.fallingIcicles {
            iceSpike(&vertices, root: piece.root, axis: piece.axis, length: piece.length, width: piece.width,
                     seed: piece.seed, drip: -1, opacity: alpha)
        }
        for shard in world.shards { iceShard(&vertices, shard: shard, opacity: alpha) }
        for particle in world.particles {
            let a = Float(particle.opacity) * alpha
            if particle.debris {
                disc(&vertices, at: particle.position, radius: particle.radius,
                     color: SIMD4(1, 1, 1, a * 0.9), style: SnowStyle.flake, parameter: 0)
                continue
            }
            // 0.8 … 3.2 pt radius maps to far … near.
            let depth = Float(min(1, max(0, (particle.radius - 0.8) / 2.4)))
            if particle.radius > 2.4 {
                disc(&vertices, at: particle.position, radius: particle.radius * 1.3 * flakeHalo,
                     color: SIMD4(1, 1, 1, a), style: SnowStyle.crystal, parameter: Float(particle.phase))
            } else {
                // Far flakes stay tight and dim, near ones open up into a soft bokeh disc. The quad is
                // enlarged by `flakeHalo` to leave room for a faint cool rim that reads on light wallpapers.
                let spread = 1 + Double(depth) * 0.9
                disc(&vertices, at: particle.position, radius: particle.radius * spread * flakeHalo,
                     color: SIMD4(1, 1, 1, a * (0.62 + 0.38 * depth)), style: SnowStyle.flake, parameter: depth)
            }
        }
        for ball in world.balls {
            let r = ball.radius * ball.depthScale
            if ball.surfaceID != nil {
                ellipse(&vertices, center: Point(ball.position.x + r * 0.08, ball.position.y + r * 0.9),
                        rx: r * 1.12, ry: max(2.2, r * 0.24), color: SIMD4(0, 0, 0, 0.34 * alpha), style: SnowStyle.shadow)
            } else if ball.supportingBall != nil {
                // Stacked: a tight occlusion on the ball below, kept inside its silhouette.
                ellipse(&vertices, center: Point(ball.position.x + r * 0.05, ball.position.y + r * 0.92),
                        rx: r * 0.72, ry: max(1.8, r * 0.18), color: SIMD4(0, 0, 0, 0.22 * alpha), style: SnowStyle.shadow)
            }
            disc(&vertices, at: ball.position, radius: r, color: SIMD4(1, 1, 1, alpha),
                 style: SnowStyle.snowball, parameter: Float(r))
        }
        for head in world.snowmanHeads {
            snowmanFace(&vertices, head: head, blink: world.blink(for: head), gaze: world.gaze(for: head), opacity: alpha)
        }
        return vertices
    }

    /// Flake quads are this much larger than the flake so the shader can add its rim.
    static let flakeHalo = 1.35

    // MARK: Winter details

    /// Icicle (hanging or falling): a quad along `axis` from `root`, long enough for the tip drop.
    private static func iceSpike(_ output: inout [GPUVertex], root: Point, axis: Point, length: Double, width: Double,
                                 seed: Double, drip: Double, opacity: Float) {
        let half = width / 2
        let across = half * 1.4 + 1.2
        let extent = length + 2.6 + max(0, drip) * 2.6
        let normal = Point(-axis.y, axis.x)
        let color = SIMD4<Float>(Float(length), Float(half), Float(seed), Float(drip))
        func vertex(_ u: Double, _ v: Double) -> GPUVertex {
            GPUVertex(position: point(root.x + normal.x * u + axis.x * v, root.y + normal.y * u + axis.y * v),
                      uv: SIMD2(Float(u), Float(v)), color: color, style: SIMD2(SnowStyle.icicle, opacity))
        }
        let a = vertex(-across, -1), b = vertex(across, -1), c = vertex(across, extent), d = vertex(-across, extent)
        output.append(contentsOf: [a, b, c, a, c, d])
    }

    private static func iceShard(_ output: inout [GPUVertex], shard: IceShard, opacity: Float) {
        let r = shard.size * 2.4
        let c = cos(shard.angle), s = sin(shard.angle)
        let color = SIMD4<Float>(1, 1, 1, opacity * Float(shard.opacity))
        let corners: [(Double, Double)] = [(-1, -1), (1, -1), (1, 1), (-1, -1), (1, 1), (-1, 1)]
        for (x, y) in corners {
            let px = shard.position.x + (x * c - y * s) * r, py = shard.position.y + (x * s + y * c) * r
            output.append(GPUVertex(position: point(px, py), uv: SIMD2(Float(x), Float(y)), color: color,
                                    style: SIMD2(SnowStyle.shard, Float(shard.seed))))
        }
    }

    private static func waterDrop(_ output: inout [GPUVertex], drop: WaterDrop, opacity: Float) {
        let r = drop.radius
        let speed = hypot(drop.velocity.x, drop.velocity.y)
        let axis = speed > 1 ? Point(drop.velocity.x / speed, drop.velocity.y / speed) : Point(0, 1)
        let normal = Point(-axis.y, axis.x)
        // Swelling before it lets go: a hanging drop grows towards full size.
        let tail = max(0.6, (drop.streak - r) / r)
        let color = SIMD4<Float>(Float(tail), 0, 0, opacity * Float(drop.opacity))
        func vertex(_ u: Double, _ v: Double) -> GPUVertex {
            GPUVertex(position: point(drop.position.x + (normal.x * u + axis.x * v) * r,
                                      drop.position.y + (normal.y * u + axis.y * v) * r),
                      uv: SIMD2(Float(u), Float(v)), color: color, style: SIMD2(SnowStyle.drop, 0))
        }
        let a = vertex(-1.5, -tail - 0.5), b = vertex(1.5, -tail - 0.5), c = vertex(1.5, 1.5), d = vertex(-1.5, 1.5)
        output.append(contentsOf: [a, b, c, a, c, d])
    }

    private static func splatDecal(_ output: inout [GPUVertex], splat: SnowSplat, at p: Point, opacity: Float) {
        let r = splat.radius
        let smear = splat.slid / r
        let color = SIMD4<Float>(Float(splat.seed), Float(smear), Float(splat.angle), opacity * Float(splat.opacity))
        let top = -1.6 - smear, bottom = 1.75
        func vertex(_ u: Double, _ v: Double) -> GPUVertex {
            GPUVertex(position: point(p.x + u * r, p.y + v * r), uv: SIMD2(Float(u), Float(v)), color: color,
                      style: SIMD2(SnowStyle.splat, 0))
        }
        let a = vertex(-1.6, top), b = vertex(1.6, top), c = vertex(1.6, bottom), d = vertex(-1.6, bottom)
        output.append(contentsOf: [a, b, c, a, c, d])
    }

    private static func frost(_ output: inout [GPUVertex], world: SnowWorld, opacity: Float) {
        let level = world.frostLevel
        let grown = level * 1.06
        for segment in world.frostSegments where segment.birth < grown {
            let visible = smooth(segment.birth, segment.birth + 0.06, grown)
            let mid = Point((segment.a.x + segment.b.x) / 2, (segment.a.y + segment.b.y) / 2)
            let a = Float(visible * (1 - world.frostClearance(at: mid)) * 0.34) * opacity
            guard a > 0.004 else { continue }
            let dx = segment.b.x - segment.a.x, dy = segment.b.y - segment.a.y
            let length = max(0.001, hypot(dx, dy))
            let half = segment.width / 2, pad = half + 0.9
            let nx = -dy / length * pad, ny = dx / length * pad
            let color = SIMD4<Float>(Float(half), 0, 0, a)
            func vertex(_ p: Point, _ t: Float, _ side: Double) -> GPUVertex {
                GPUVertex(position: point(p.x + nx * side, p.y + ny * side), uv: SIMD2(t, Float(pad * side)),
                          color: color, style: SIMD2(SnowStyle.frost, 0))
            }
            let v0 = vertex(segment.a, 0, -1), v1 = vertex(segment.b, 1, -1)
            let v2 = vertex(segment.b, 1, 1), v3 = vertex(segment.a, 0, 1)
            output.append(contentsOf: [v0, v1, v2, v0, v2, v3])
        }
        // Milky haze that thickens towards each corner and recedes around the cursor.
        let reachX = world.width * FrostPattern.reach, reachY = world.height * FrostPattern.reach
        let cell = 24.0
        let columns = Int(ceil(reachX / cell)), rows = Int(ceil(reachY / cell))
        let strength = smooth(0, 0.5, level) * 0.13
        for corner in 0..<4 {
            let sx = corner % 2 == 0 ? 1.0 : -1.0, ox = sx > 0 ? 0.0 : world.width
            let sy = corner < 2 ? 1.0 : -1.0, oy = sy > 0 ? 0.0 : world.height
            func haze(_ i: Int, _ j: Int) -> (SIMD2<Float>, Float) {
                let lx = min(reachX, Double(i) * cell), ly = min(reachY, Double(j) * cell)
                let n = sqrt(pow(lx / reachX, 2) + pow(ly / reachY, 2))
                let p = Point(ox + sx * lx, oy + sy * ly)
                var a = strength * (1 - smooth(0.05, 1, n)) * (1 - smooth(grown - 0.18, grown, n))
                if a > 0.001 { a *= 1 - world.frostClearance(at: p) }
                return (point(p.x, p.y), Float(a) * opacity)
            }
            for j in 0..<rows {
                for i in 0..<columns {
                    let c00 = haze(i, j), c10 = haze(i + 1, j), c11 = haze(i + 1, j + 1), c01 = haze(i, j + 1)
                    guard max(c00.1, c10.1, c11.1, c01.1) > 0.002 else { continue }
                    func vertex(_ c: (SIMD2<Float>, Float)) -> GPUVertex {
                        GPUVertex(position: c.0, uv: .zero, color: SIMD4(1, 1, 1, c.1), style: SIMD2(SnowStyle.frostHaze, 0))
                    }
                    output.append(contentsOf: [vertex(c00), vertex(c10), vertex(c11), vertex(c00), vertex(c11), vertex(c01)])
                }
            }
        }
    }

    private static func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    // MARK: Drifts

    private static func drift(_ output: inout [GPUVertex], surface: SnowSurface, world: SnowWorld, opacity: Float) {
        let s = surface.geometry
        let isGround = s.id == 0
        let rightEdge = s.x + s.width
        let seed = s.y * 17.0
        let end = surface.depths.count - 1
        guard end > 0 else { return }

        // Linear depth between bins, rounded at the window corners.
        func depth(_ x: Double) -> Double {
            let f = max(0, min(Double(end), (x - s.x) / SurfaceGeometry.spacing))
            let i = min(end - 1, Int(f))
            let t = f - Double(i)
            return surface.depths[i] * (1 - t) + surface.depths[i + 1] * t
        }
        func cornerDistance(_ x: Double) -> Double { min(x - s.x, rightEdge - x) }
        // Pressed snow (finger grooves) gets no glints and a denser look in the shader.
        func firmness(_ x: Double) -> Float {
            let f = max(0, min(Double(end), (x - s.x) / SurfaceGeometry.spacing))
            let i = min(end - 1, Int(f))
            let t = f - Double(i)
            return Float(surface.packed[i] * (1 - t) + surface.packed[i + 1] * t)
        }
        func base(_ x: Double) -> Double {
            guard !isGround else { return s.y }
            let dx = cornerDistance(x)
            guard dx < cornerRadius else { return s.y }
            let k = cornerRadius - max(0, dx)
            // Follow the corner only partly: the bank overhangs it as a small lip instead of hooking down.
            return s.y + (cornerRadius - sqrt(max(0, cornerRadius * cornerRadius - k * k))) * 0.3
        }
        func crest(_ x: Double) -> Double {
            var h = depth(x)
            if !isGround {
                // Quarter-ellipse cap: the bank rolls over the rounded corner like a lip.
                let u = min(1, max(0, (cornerDistance(x) - cornerRadius * 0.18) / (cornerRadius * 0.9)))
                h *= sqrt(max(0, 1 - (1 - u) * (1 - u)))
            }
            return base(x) - h
        }

        for i in 0..<end where s.exposed[i] && s.exposed[i + 1] {
            let left = s.x + Double(i) * SurfaceGeometry.spacing
            let right = min(rightEdge, left + SurfaceGeometry.spacing)
            guard right > left, right >= 0, left <= world.width,
                  surface.depths[i] + surface.depths[i + 1] > 0.15 else { continue }
            let nearCorner = !isGround && (left - s.x < cornerRadius * 1.2 || rightEdge - right < cornerRadius * 1.2)
            let steps = nearCorner ? 4 : 1
            let contact: Float = isGround ? 0 : 1
            for step in 0..<steps {
                let x0 = left + (right - left) * Double(step) / Double(steps)
                let x1 = left + (right - left) * Double(step + 1) / Double(steps)
                let c0 = crest(x0), c1 = crest(x1), b0 = base(x0), b1 = base(x1)
                guard (b0 - c0) + (b1 - c1) > 0.1 else { continue }
                let shade0 = slopeLight(crest(x0 + 2) - crest(x0 - 2))
                let shade1 = slopeLight(crest(x1 + 2) - crest(x1 - 2))
                let top0 = c0 - crestMargin, top1 = c1 - crestMargin
                let bottom0 = b0 + shadowMargin, bottom1 = b1 + shadowMargin
                // Sparkle channel 1 = loose snow … 0.001 = fully pressed (0 would read as "no glints" only).
                let k0 = max(0.001, 1 - firmness(x0)), k1 = max(0.001, 1 - firmness(x1))
                let a = driftVertex(x0, top0, crest: c0, base: b0, shade: shade0, contact: contact, sparkle: k0, seed: seed, opacity: opacity)
                let b = driftVertex(x1, top1, crest: c1, base: b1, shade: shade1, contact: contact, sparkle: k1, seed: seed, opacity: opacity)
                let c = driftVertex(x1, bottom1, crest: c1, base: b1, shade: shade1, contact: contact, sparkle: k1, seed: seed, opacity: opacity)
                let d = driftVertex(x0, bottom0, crest: c0, base: b0, shade: shade0, contact: contact, sparkle: k0, seed: seed, opacity: opacity)
                output.append(contentsOf: [a, b, c, a, c, d])
            }
        }
    }

    /// Key light from the upper left: rising slopes catch it, falling ones turn slightly cooler.
    private static func slopeLight(_ rise: Double) -> Float {
        Float(1 + max(-1, min(1, -rise / 4)) * 0.07)
    }

    private static func driftVertex(_ x: Double, _ y: Double, crest: Double, base: Double, shade: Float, contact: Float,
                                    sparkle: Float, seed: Double, opacity: Float) -> GPUVertex {
        GPUVertex(position: point(x, y), uv: SIMD2(Float(y - crest), Float(y - base)),
                  color: SIMD4(shade, contact, sparkle, opacity), style: SIMD2(SnowStyle.drift, Float(x + seed)))
    }

    // MARK: Chunks

    private static func chunkBody(_ output: inout [GPUVertex], chunk: SnowChunk, opacity: Float) {
        let columns = chunk.columns
        guard columns.count > 1, let first = columns.first?.x, let last = columns.last?.x else { return }
        let pad = 1.2 // room for the antialiased side edge
        for k in 0..<(columns.count - 1) {
            var l = columns[k], r = columns[k + 1]
            if k == 0 { l.x -= pad }
            if k == columns.count - 2 { r.x += pad }
            let shade = slopeLight(r.top - l.top)
            func vertex(_ column: SnowChunkColumn, _ localY: Double) -> GPUVertex {
                let p = chunk.transformed(Point(column.x, localY))
                // Negative sparkle channel tells the shader that style.y is the distance to the chunk's ends.
                let side = min(column.x - first, last - column.x)
                return GPUVertex(position: point(p.x, p.y),
                                 uv: SIMD2(Float(localY - column.top), Float(localY - column.bottom)),
                                 color: SIMD4(shade, 0, -1, opacity), style: SIMD2(SnowStyle.drift, Float(side)))
            }
            let a = vertex(l, l.top - 1.6), b = vertex(r, r.top - 1.6)
            let c = vertex(r, r.bottom + 1.2), d = vertex(l, l.bottom + 1.2)
            output.append(contentsOf: [a, b, c, a, c, d])
        }
    }

    // MARK: Snowman

    private static func snowmanFace(_ output: inout [GPUVertex], head: Snowball, blink: Double, gaze: Point, opacity: Float) {
        let p = head.position, r = head.radius
        let facing = max(-1, min(1, head.facing))
        let ink = SIMD4<Float>(1, 1, 1, opacity)
        let eye = max(1.4, r * 0.11)
        // The face turns towards the cursor; coal eyes follow it and close to slits when blinking.
        let turn = facing * r * 0.07
        let look = Point(gaze.x * r * 0.06, gaze.y * r * 0.05)
        let lid = max(0.14, 1 - blink * 0.86)
        for side in [-1.0, 1.0] {
            // The far eye is slightly foreshortened when the head is turned.
            let squeeze = 1 - max(0, -side * facing) * 0.18
            ellipse(&output, center: Point(p.x + side * r * 0.29 * squeeze + turn + look.x, p.y - r * 0.22 + look.y),
                    rx: eye * squeeze, ry: eye * lid, color: ink, style: SnowStyle.coal)
        }
        for i in -1...1 {
            disc(&output, at: Point(p.x + Double(i) * r * 0.2 + turn * 0.8, p.y + r * (0.46 - abs(Double(i)) * 0.06)),
                 radius: max(0.9, r * 0.055), color: ink, style: SnowStyle.coal, parameter: 0)
        }
        // Carrot: base around the nose point, tip pointing to the side the snowman faces.
        // Mid-turn it points at the viewer and appears shorter.
        let reach = r * 0.7 * max(0.22, abs(facing)), direction = facing >= 0 ? 1.0 : -1.0
        let nose = p.x + turn
        let top = point(nose - direction * r * 0.04, p.y - r * 0.03), bottom = point(nose - direction * r * 0.04, p.y + r * 0.22)
        let tip = point(nose + direction * reach, p.y + r * 0.15)
        let colors = SIMD4<Float>(1, 1, 1, opacity)
        output.append(GPUVertex(position: top, uv: SIMD2(0, -1), color: colors, style: SIMD2(SnowStyle.carrot, 0)))
        output.append(GPUVertex(position: tip, uv: SIMD2(1, 0), color: colors, style: SIMD2(SnowStyle.carrot, 0)))
        output.append(GPUVertex(position: bottom, uv: SIMD2(0, 1), color: colors, style: SIMD2(SnowStyle.carrot, 0)))

        // Scarf: a band that follows the curve of the neck, plus a hanging tail.
        let band = max(3, r * 0.26)
        let wine = SIMD4<Float>(0.56, 0.13, 0.17, opacity)
        let segments = 6
        var length = 0.0
        var previous: (Point, Double)?
        var stations: [(Point, Double)] = []
        for k in 0...segments {
            let u = Double(k) / Double(segments) * 2 - 1
            let center = Point(p.x + u * r * 0.8, p.y + r * 0.7 + r * 0.09 * (1 - u * u))
            if let previous { length += previous.0.distance(to: center) }
            stations.append((center, length)); previous = (center, length)
        }
        for k in 0..<segments {
            let (c0, l0) = stations[k], (c1, l1) = stations[k + 1]
            let h = band / 2
            let a = GPUVertex(position: point(c0.x, c0.y - h), uv: SIMD2(Float(l0), -1), color: wine, style: SIMD2(SnowStyle.scarf, Float(length)))
            let b = GPUVertex(position: point(c1.x, c1.y - h), uv: SIMD2(Float(l1), -1), color: wine, style: SIMD2(SnowStyle.scarf, Float(length)))
            let c = GPUVertex(position: point(c1.x, c1.y + h), uv: SIMD2(Float(l1), 1), color: wine, style: SIMD2(SnowStyle.scarf, Float(length)))
            let d = GPUVertex(position: point(c0.x, c0.y + h), uv: SIMD2(Float(l0), 1), color: wine, style: SIMD2(SnowStyle.scarf, Float(length)))
            output.append(contentsOf: [a, b, c, a, c, d])
        }
        let tailWidth = max(3, r * 0.24), tailLength = r * 0.78
        let root = Point(p.x + r * 0.3, p.y + r * 0.74)
        let lean = r * 0.12
        let tl = point(root.x, root.y), tr = point(root.x + tailWidth, root.y)
        let br = point(root.x + tailWidth + lean, root.y + tailLength), bl = point(root.x + lean, root.y + tailLength)
        let tail = Float(tailLength)
        let v0 = GPUVertex(position: tl, uv: SIMD2(0, -1), color: wine, style: SIMD2(SnowStyle.scarf, tail))
        let v1 = GPUVertex(position: tr, uv: SIMD2(0, 1), color: wine, style: SIMD2(SnowStyle.scarf, tail))
        let v2 = GPUVertex(position: br, uv: SIMD2(tail, 1), color: wine, style: SIMD2(SnowStyle.scarf, tail))
        let v3 = GPUVertex(position: bl, uv: SIMD2(tail, -1), color: wine, style: SIMD2(SnowStyle.scarf, tail))
        output.append(contentsOf: [v0, v1, v2, v0, v2, v3])
    }

    // MARK: Primitives

    private static func point(_ x: Double, _ y: Double) -> SIMD2<Float> { SIMD2(Float(x), Float(y)) }

    private static func disc(_ output: inout [GPUVertex], at p: Point, radius r: Double, color: SIMD4<Float>,
                             style: Float, parameter: Float) {
        ellipse(&output, center: p, rx: r, ry: r, color: color, style: style, parameter: parameter)
    }

    private static func ellipse(_ output: inout [GPUVertex], center p: Point, rx: Double, ry: Double, color: SIMD4<Float>,
                                style: Float, parameter: Float = 0) {
        let corners: [(Double, Double)] = [(-1, -1), (1, -1), (1, 1), (-1, -1), (1, 1), (-1, 1)]
        for (x, y) in corners {
            output.append(GPUVertex(position: point(p.x + x * rx, p.y + y * ry), uv: SIMD2(Float(x), Float(y)),
                                    color: color, style: SIMD2(style, parameter)))
        }
    }
}
