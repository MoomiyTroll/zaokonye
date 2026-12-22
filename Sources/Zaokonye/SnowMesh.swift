import Foundation
import simd
import SnowCore

struct GPUVertex {
    var position: SIMD2<Float>
    var uv: SIMD2<Float>
    var color: SIMD4<Float>
    var style: SIMD2<Float>
}

/// Material ids understood by Snow.metal (`style.x`).
enum SnowStyle {
    /// Glowing bulb / spark. uv = −1…1 over the halo quad, color.rgb = light, color.a = brightness,
    /// `style.y` = core radius as a fraction of the halo radius.
    static let glow: Float = 17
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
    /// Twig (snowman arm). uv = (points along, −1 … 1 across), color = bark colour + opacity, `style.y` = seed.
    static let twig: Float = 15
    /// Knitted beanie. uv = −1 … 1 hat box (y down, rim at 1), color = yarn colour + opacity,
    /// `style.y` = 0 for the hat, 1 for the pompom (uv = unit disc).
    static let beanie: Float = 16
    // Seasons. Seasonal sprites keep their own colours (no wallpaper tint), like the props.
    /// Sakura petal. uv = −1…1 box: u along the petal (claw at −1, notched tip at 1), v across;
    /// `style.y` = seed 0…1, plus 2 when its back faces the viewer.
    static let petal: Float = 18
    /// Autumn leaf (maple or oak by seed, see `leafAspect`). uv box: u from the stem (−1) to the tip (1);
    /// `style.y` as for the petal.
    static let leaf: Float = 19
    /// Rain streak (GPU field). uv = (across, −1 tail … 1 head).
    static let rain: Float = 20
    /// Splash droplet. uv = unit disc.
    static let splash: Float = 21
    /// Firefly light. uv = −1…1 over the halo, color.a = brightness, `style.y` = colour pick 0…1.
    static let firefly: Float = 22
    /// Thin layer of fallen petals on an edge; vertex layout as `drift`.
    static let petalBed: Float = 23

    /// Width of a leaf's box relative to its length. Maple leaves are nearly round, oak leaves slender.
    /// Mirrors `leafIsMaple` in Snow.metal.
    static func leafAspect(_ seed: Double) -> Double {
        (seed * 7.3).truncatingRemainder(dividingBy: 1) < 0.62 ? 0.92 : 0.56
    }
}

enum SnowMesh {
    /// macOS 26 window corner radius in points. Drifts round off over it instead of floating past it.
    static let cornerRadius = SurfaceGeometry.cornerRadius
    /// Feather band drawn above a crest so its edge is antialiased in the shader.
    private static let crestMargin = 2.5
    /// Contact shadow band drawn below the window edge.
    private static let shadowMargin = 5.0

    /// Surface geometry by id without a per-frame dictionary (there are only a handful of surfaces).
    private static func geometry(_ world: SnowWorld, _ id: UInt32) -> SurfaceGeometry? {
        world.surfaces.first { $0.geometry.id == id }?.geometry
    }

    /// Behind the drifts: snowball splats on the glass and hanging icicles.
    static func under(_ vertices: inout [GPUVertex], world: SnowWorld, opacity alpha: Float) {
        for splat in world.splats {
            guard let g = geometry(world, splat.surfaceID) else { continue }
            splatDecal(&vertices, splat: splat, at: Point(g.x + splat.offset.x, g.y + splat.offset.y), opacity: alpha)
        }
        for icicle in world.icicles where icicle.length > 0.4 {
            guard let g = geometry(world, icicle.surfaceID) else { continue }
            let root = icicle.onBottom
                ? Point(g.x + icicle.fraction * g.width, g.y + g.height - 0.6)
                : Point(g.x + icicle.fraction * g.width, g.y - 1.2)
            iceSpike(&vertices, root: root, axis: Point(0, 1), length: icicle.length + (icicle.onBottom ? 0.6 : 1.2), width: icicle.width,
                     seed: icicle.seed, drip: icicle.drip, opacity: alpha)
        }
    }

    /// In front of the drifts, behind the airborne snow: drops, chunks, falling icicles, shards.
    static func over(_ vertices: inout [GPUVertex], world: SnowWorld, opacity alpha: Float) {
        for drop in world.drops { waterDrop(&vertices, drop: drop, opacity: alpha) }
        for chunk in world.chunks { chunkBody(&vertices, chunk: chunk, opacity: alpha * Float(chunk.opacity)) }
        for piece in world.fallingIcicles {
            iceSpike(&vertices, root: piece.root, axis: piece.axis, length: piece.length, width: piece.width,
                     seed: piece.seed, drip: -1, opacity: alpha)
        }
        for shard in world.shards { iceShard(&vertices, shard: shard, opacity: alpha) }
    }

    /// Balls, static snowman faces and living snowmen.
    static func front(_ vertices: inout [GPUVertex], world: SnowWorld, opacity: Float) {
        // Outside winter snowmen and balls melt away (fade) before they are removed.
        let alpha = opacity * Float(1 - world.snowmanMelt * world.snowmanMelt)
        guard alpha > 0.001 else { return }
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
        if world.balls.count >= 3 {
            for head in world.snowmanHeads {
                snowmanFace(&vertices, head: head, blink: world.blink(for: head), gaze: world.gaze(for: head), opacity: alpha)
            }
        }
        for snowman in world.snowmen { livingSnowman(&vertices, snowman, world: world, opacity: alpha) }
    }

    /// Simulated particles (flakes that land, debris, seasonal petals, leaves, splashes) as instances,
    /// then settled leaves and fireflies.
    static func particles(_ output: inout [GPUParticle], world: SnowWorld, opacity: Float) {
        let upright = SIMD2<Float>(1, 0)
        let time = world.elapsed
        for particle in world.particles {
            let a = Float(particle.opacity) * opacity
            let position = point(particle.position.x, particle.position.y)
            if particle.kind != .snow {
                if let instance = seasonal(particle, position: position, opacity: a, time: time) { output.append(instance) }
                continue
            }
            if particle.debris {
                output.append(GPUParticle(position: position, axis: upright, radius: Float(particle.radius),
                                          opacity: a * 0.9, style: SnowStyle.flake, param: 0))
                continue
            }
            // 0.8 … 3.2 pt radius maps to far … near.
            let depth = Float(min(1, max(0, (particle.radius - 0.8) / 2.4)))
            if particle.radius > 2.4 {
                output.append(GPUParticle(position: position, axis: upright, radius: Float(particle.radius * 1.3 * flakeHalo),
                                          opacity: a, style: SnowStyle.crystal, param: Float(particle.phase)))
            } else {
                // Far flakes stay tight and dim, near ones open up into a soft bokeh disc. The quad is
                // enlarged by `flakeHalo` to leave room for a faint cool rim that reads on light wallpapers.
                let spread = 1 + Double(depth) * 0.9
                output.append(GPUParticle(position: position, axis: upright, radius: Float(particle.radius * spread * flakeHalo),
                                          opacity: a * (0.62 + 0.38 * depth), style: SnowStyle.flake, param: depth))
            }
        }
    }

    private static func seasonal(_ particle: SnowParticle, position: SIMD2<Float>, opacity a: Float, time: Double) -> GPUParticle? {
        let seed = particle.phase / (2 * .pi)
        switch particle.kind {
        case .petal, .leaf:
            // Tumbling: the box narrows across as the petal or leaf turns edge-on, and shows its back past 90°.
            let leaf = particle.kind == .leaf
            let flip = time * (leaf ? 1.1 + 1.8 * seed : 2 + 3 * seed) + particle.phase * 3
            let c = cos(flip)
            let across = particle.radius * (leaf ? SnowStyle.leafAspect(seed) : 0.62) * max(0.13, abs(c))
            let axis = SIMD2<Float>(Float(cos(particle.angle)), Float(sin(particle.angle))) * Float(particle.radius / across)
            return GPUParticle(position: position, axis: axis, radius: Float(across), opacity: a,
                               style: leaf ? SnowStyle.leaf : SnowStyle.petal, param: Float(seed + (c < 0 ? 2 : 0)))
        case .raindrop:
            let speed = hypot(particle.velocity.x, particle.velocity.y)
            let direction = speed > 1 ? SIMD2<Float>(Float(particle.velocity.x / speed), Float(particle.velocity.y / speed)) : SIMD2<Float>(1, 0)
            return GPUParticle(position: position, axis: direction * Float(1 + min(1.5, speed * 0.006)),
                               radius: Float(particle.radius), opacity: a, style: SnowStyle.splash, param: 0)
        default:
            return nil
        }
    }

    /// Autumn leaves lying on window tops and summer-night fireflies.
    static func seasonalExtras(_ output: inout [GPUParticle], world: SnowWorld, opacity: Float) {
        for leaf in world.leaves {
            guard let p = world.leafPosition(leaf) else { continue }
            // Seen from the front a lying leaf is foreshortened; it rocks for a moment after landing.
            let rock = leaf.age < 1.4 ? sin(leaf.age * 11) * 0.3 * (1 - leaf.age / 1.4) : 0
            let angle = leaf.angle + rock
            let across = leaf.size * SnowStyle.leafAspect(leaf.seed) * 0.6
            let axis = SIMD2<Float>(Float(cos(angle)), Float(sin(angle))) * Float(leaf.size / across)
            output.append(GPUParticle(position: point(p.x, p.y), axis: axis, radius: Float(across), opacity: opacity,
                                      style: SnowStyle.leaf, param: Float(leaf.seed)))
        }
        for firefly in world.fireflies where firefly.glow > 0.004 {
            output.append(GPUParticle(position: point(firefly.position.x, firefly.position.y), axis: SIMD2(1, 0),
                                      radius: Float(firefly.size), opacity: Float(firefly.glow) * opacity,
                                      style: SnowStyle.firefly, param: Float(firefly.seed)))
        }
    }

    /// Plain window panes (diagnostic renders).
    static func backdrop(_ rects: [Rect], light: Bool) -> [GPUVertex] {
        let pane: SIMD4<Float> = light ? SIMD4(0.975, 0.975, 0.98, 1) : SIMD4(0.12, 0.135, 0.16, 1)
        let bar: SIMD4<Float> = light ? SIMD4(0.92, 0.925, 0.935, 1) : SIMD4(0.165, 0.18, 0.21, 1)
        var vertices: [GPUVertex] = []
        for rect in rects {
            for (r, color) in [(rect, pane), (Rect(x: rect.x, y: rect.y, width: rect.width, height: min(28, rect.height)), bar)] {
                func v(_ x: Double, _ y: Double) -> GPUVertex {
                    GPUVertex(position: SIMD2(Float(x), Float(y)), uv: .zero, color: color, style: SIMD2(SnowStyle.flat, 0))
                }
                vertices.append(contentsOf: [v(r.x, r.y), v(r.maxX, r.y), v(r.maxX, r.maxY), v(r.x, r.y), v(r.maxX, r.maxY), v(r.x, r.maxY)])
            }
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
        output.append(a); output.append(b); output.append(c); output.append(a); output.append(c); output.append(d)
    }

    private static func iceShard(_ output: inout [GPUVertex], shard: IceShard, opacity: Float) {
        let r = shard.size * 2.4
        let c = cos(shard.angle), s = sin(shard.angle)
        let color = SIMD4<Float>(1, 1, 1, opacity * Float(shard.opacity))
        for (x, y) in quadCorners {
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
        output.append(a); output.append(b); output.append(c); output.append(a); output.append(c); output.append(d)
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
        output.append(a); output.append(b); output.append(c); output.append(a); output.append(c); output.append(d)
    }

    /// Frost ferns and corner haze. Growth is revealed in the shader (`FrameUniforms`), so this mesh only
    /// changes when the cursor melts the frost or growth passes `horizon` (strokes born later are left out).
    static func frost(_ output: inout [GPUVertex], world: SnowWorld, opacity: Float, horizon: Double) {
        for segment in world.frostSegments where segment.birth < horizon {
            let mid = Point((segment.a.x + segment.b.x) / 2, (segment.a.y + segment.b.y) / 2)
            let a = Float((1 - world.frostClearance(at: mid)) * 0.34) * opacity
            guard a > 0.004 else { continue }
            let dx = segment.b.x - segment.a.x, dy = segment.b.y - segment.a.y
            let length = max(0.001, hypot(dx, dy))
            let half = segment.width / 2, pad = half + 0.9
            let nx = -dy / length * pad, ny = dx / length * pad
            let color = SIMD4<Float>(Float(half), Float(segment.birth), 0, a)
            func vertex(_ p: Point, _ t: Float, _ side: Double) -> GPUVertex {
                GPUVertex(position: point(p.x + nx * side, p.y + ny * side), uv: SIMD2(t, Float(pad * side)),
                          color: color, style: SIMD2(SnowStyle.frost, 0))
            }
            let v0 = vertex(segment.a, 0, -1), v1 = vertex(segment.b, 1, -1)
            let v2 = vertex(segment.b, 1, 1), v3 = vertex(segment.a, 0, 1)
            output.append(v0); output.append(v1); output.append(v2)
            output.append(v0); output.append(v2); output.append(v3)
        }
        // Milky haze that thickens towards each corner and recedes around the cursor.
        let reachX = world.width * FrostPattern.reach, reachY = world.height * FrostPattern.reach
        let cell = 24.0
        let columns = Int(ceil(reachX / cell)), rows = Int(ceil(reachY / cell))
        for corner in 0..<4 {
            let sx = corner % 2 == 0 ? 1.0 : -1.0, ox = sx > 0 ? 0.0 : world.width
            let sy = corner < 2 ? 1.0 : -1.0, oy = sy > 0 ? 0.0 : world.height
            func haze(_ i: Int, _ j: Int) -> (SIMD2<Float>, Float, Float) {
                let lx = min(reachX, Double(i) * cell), ly = min(reachY, Double(j) * cell)
                let n = sqrt(pow(lx / reachX, 2) + pow(ly / reachY, 2))
                let p = Point(ox + sx * lx, oy + sy * ly)
                let clear = n < 1 ? 1 - world.frostClearance(at: p) : 0
                return (point(p.x, p.y), Float(n), Float(clear) * opacity)
            }
            for j in 0..<rows {
                for i in 0..<columns {
                    let c00 = haze(i, j), c10 = haze(i + 1, j), c11 = haze(i + 1, j + 1), c01 = haze(i, j + 1)
                    guard min(c00.1, c10.1, c11.1, c01.1) < Float(min(1, horizon)),
                          max(c00.2, c10.2, c11.2, c01.2) > 0.002 else { continue }
                    func vertex(_ c: (SIMD2<Float>, Float, Float)) -> GPUVertex {
                        GPUVertex(position: c.0, uv: SIMD2(c.1, 0), color: SIMD4(1, 1, 1, c.2), style: SIMD2(SnowStyle.frostHaze, 0))
                    }
                    output.append(vertex(c00)); output.append(vertex(c10)); output.append(vertex(c11))
                    output.append(vertex(c00)); output.append(vertex(c11)); output.append(vertex(c01))
                }
            }
        }
    }

    private static func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    // MARK: Drifts

    static func drift(_ output: inout [GPUVertex], surface: SnowSurface, world: SnowWorld, opacity: Float) {
        let s = surface.geometry
        let isGround = s.id == 0
        let rightEdge = s.x + s.width
        let seed = s.y * 17.0
        let material = world.layer == .petals ? SnowStyle.petalBed : SnowStyle.drift
        // Petals lying on the edge poke out above the thin layer: a taller band above the crest.
        let margin = world.layer == .petals ? 5.0 : crestMargin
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
                let top0 = c0 - margin, top1 = c1 - margin
                let bottom0 = b0 + shadowMargin, bottom1 = b1 + shadowMargin
                // Sparkle channel 1 = loose snow … 0.001 = fully pressed (0 would read as "no glints" only).
                let k0 = max(0.001, 1 - firmness(x0)), k1 = max(0.001, 1 - firmness(x1))
                let a = driftVertex(x0, top0, crest: c0, base: b0, shade: shade0, contact: contact, sparkle: k0, seed: seed, opacity: opacity, style: material)
                let b = driftVertex(x1, top1, crest: c1, base: b1, shade: shade1, contact: contact, sparkle: k1, seed: seed, opacity: opacity, style: material)
                let c = driftVertex(x1, bottom1, crest: c1, base: b1, shade: shade1, contact: contact, sparkle: k1, seed: seed, opacity: opacity, style: material)
                let d = driftVertex(x0, bottom0, crest: c0, base: b0, shade: shade0, contact: contact, sparkle: k0, seed: seed, opacity: opacity, style: material)
                output.append(a); output.append(b); output.append(c); output.append(a); output.append(c); output.append(d)
            }
        }
    }

    /// Key light from the upper left: rising slopes catch it, falling ones turn slightly cooler.
    private static func slopeLight(_ rise: Double) -> Float {
        Float(1 + max(-1, min(1, -rise / 4)) * 0.07)
    }

    private static func driftVertex(_ x: Double, _ y: Double, crest: Double, base: Double, shade: Float, contact: Float,
                                    sparkle: Float, seed: Double, opacity: Float, style: Float = SnowStyle.drift) -> GPUVertex {
        GPUVertex(position: point(x, y), uv: SIMD2(Float(y - crest), Float(y - base)),
                  color: SIMD4(shade, contact, sparkle, opacity), style: SIMD2(style, Float(x + seed)))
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
            output.append(a); output.append(b); output.append(c); output.append(a); output.append(c); output.append(d)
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
            output.append(a); output.append(b); output.append(c); output.append(a); output.append(c); output.append(d)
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

    /// Two triangles of a unit quad; static so building a quad allocates nothing.
    private static let quadCorners: [(Double, Double)] = [(-1, -1), (1, -1), (1, 1), (-1, -1), (1, 1), (-1, 1)]

    private static func disc(_ output: inout [GPUVertex], at p: Point, radius r: Double, color: SIMD4<Float>,
                             style: Float, parameter: Float) {
        ellipse(&output, center: p, rx: r, ry: r, color: color, style: style, parameter: parameter)
    }

    private static func ellipse(_ output: inout [GPUVertex], center p: Point, rx: Double, ry: Double, color: SIMD4<Float>,
                                style: Float, parameter: Float = 0) {
        for (x, y) in quadCorners {
            output.append(GPUVertex(position: point(p.x + x * rx, p.y + y * ry), uv: SIMD2(Float(x), Float(y)),
                                    color: color, style: SIMD2(style, parameter)))
        }
    }
}

// MARK: Living snowman

extension SnowMesh {
    private static let bark = SIMD3<Float>(0.34, 0.23, 0.15)
    /// Deep indigo yarn; the pompom is cream, matching the scarf stripes.
    private static let yarn = SIMD3<Float>(0.19, 0.24, 0.40)
    private static let cream = SIMD3<Float>(0.94, 0.90, 0.83)
    private static let wine = SIMD3<Float>(0.56, 0.13, 0.17)

    static func livingSnowman(_ out: inout [GPUVertex], _ c: SnowmanCharacter, world: SnowWorld, opacity: Float) {
        if c.state.isBroken { snowmanPieces(&out, c, world: world, opacity: opacity); return }
        let rig = c.rig()
        let rb = rig.baseRadius, rm = rig.middleRadius, rh = rig.headRadius
        let white = SIMD4<Float>(1, 1, 1, opacity)
        if c.state.isGrounded {
            let fade = Float(max(0, 1 - c.lift / 14))
            ellipse(&out, center: Point(rig.foot.x + rb * 0.08, rig.foot.y - 1.2), rx: rb * 1.15 * (1 + max(0, c.squash) * 0.5),
                    ry: max(2.2, rb * 0.25), color: SIMD4(0, 0, 0, 0.34 * opacity * fade), style: SnowStyle.shadow)
        }
        // Arms go behind the body so their roots disappear into the middle ball.
        twigArm(&out, from: rig.leftShoulder, to: rig.leftHand, seed: 0.31, opacity: opacity)
        twigArm(&out, from: rig.rightShoulder, to: rig.rightHand, seed: 0.77, opacity: opacity)
        ellipse(&out, center: rig.base, rx: rb * rig.baseScale.x, ry: rb * rig.baseScale.y, color: white,
                style: SnowStyle.snowball, parameter: Float(rb))
        ellipse(&out, center: Point(rig.middle.x + rm * 0.05, rig.middle.y + rm * rig.middleScale.y * 0.9),
                rx: rm * 0.75, ry: max(1.8, rm * 0.2), color: SIMD4(0, 0, 0, 0.22 * opacity), style: SnowStyle.shadow)
        ellipse(&out, center: rig.middle, rx: rm * rig.middleScale.x, ry: rm * rig.middleScale.y, color: white,
                style: SnowStyle.snowball, parameter: Float(rm))
        buttons(&out, center: rig.middle, r: rm, facing: c.facing, angle: rig.tilt, opacity: opacity)
        ellipse(&out, center: Point(rig.head.x + rh * 0.05, rig.head.y + rh * rig.headScale.y * 0.9),
                rx: rh * 0.72, ry: max(1.6, rh * 0.2), color: SIMD4(0, 0, 0, 0.2 * opacity), style: SnowStyle.shadow)
        ellipse(&out, center: rig.head, rx: rh * rig.headScale.x, ry: rh * rig.headScale.y, color: white,
                style: SnowStyle.snowball, parameter: Float(rh))
        let headAngle = rig.tilt + rig.headTilt
        livingScarf(&out, c, rig: rig, world: world, opacity: opacity)
        let surprised = c.state == .falling || c.state == .held || c.state == .teetering
        let tip = characterFace(&out, center: rig.head, r: rh, look: c.look, angle: headAngle, gaze: world.gaze(for: c),
                                blink: world.blink(for: c), surprised: surprised, opacity: opacity)
        if c.hatOn { beanie(&out, anchor: rig.hatAnchor, r: rh, angle: headAngle, opacity: opacity) }
        if c.state == .sneezing, c.stateTime < 1.15 {
            // A snowflake drifts down and settles on the carrot just before the sneeze.
            let t = c.stateTime
            let flake = t < 0.75 ? Point(tip.x + sin(t * 7) * 3 * (1 - t / 0.75), tip.y - 2 - 40 * (1 - t / 0.75)) : Point(tip.x, tip.y - 2)
            disc(&out, at: flake, radius: 3.4, color: SIMD4(1, 1, 1, opacity), style: SnowStyle.crystal, parameter: Float(t * 0.8))
        }
    }

    private static func rotated(_ center: Point, _ x: Double, _ y: Double, _ angle: Double) -> Point {
        let c = cos(angle), s = sin(angle)
        return Point(center.x + x * c - y * s, center.y + x * s + y * c)
    }

    private static func buttons(_ out: inout [GPUVertex], center: Point, r: Double, facing: Double, angle: Double, opacity: Float) {
        let ink = SIMD4<Float>(1, 1, 1, opacity)
        for k in -1...1 {
            let p = rotated(center, facing * r * 0.13 * (1 - abs(Double(k)) * 0.2), Double(k) * r * 0.36, angle)
            disc(&out, at: p, radius: max(1.0, r * 0.09), color: ink, style: SnowStyle.coal, parameter: 0)
        }
    }

    /// Eyes, smile (or a round "o" when startled) and the carrot; returns the carrot tip.
    @discardableResult
    private static func characterFace(_ out: inout [GPUVertex], center h: Point, r: Double, look: Double, angle: Double,
                                      gaze: Point, blink: Double, surprised: Bool, opacity: Float) -> Point {
        let ink = SIMD4<Float>(1, 1, 1, opacity)
        let facing = max(-1, min(1, look))
        let turn = facing * r * 0.08
        let eyeShift = Point(gaze.x * r * 0.06, gaze.y * r * 0.05)
        let eye = max(1.3, r * 0.11) * (surprised ? 1.15 : 1)
        let lid = max(0.14, 1 - blink * 0.86)
        for side in [-1.0, 1.0] {
            let squeeze = 1 - max(0, -side * facing) * 0.18
            ellipse(&out, center: rotated(h, side * r * 0.29 * squeeze + turn + eyeShift.x, -r * 0.2 + eyeShift.y, angle),
                    rx: eye * squeeze, ry: eye * lid, color: ink, style: SnowStyle.coal)
        }
        if surprised {
            ellipse(&out, center: rotated(h, turn * 0.8, r * 0.45, angle), rx: max(1.1, r * 0.08), ry: max(1.3, r * 0.1),
                    color: ink, style: SnowStyle.coal)
        } else {
            for k in -2...2 {
                let u = Double(k)
                disc(&out, at: rotated(h, u * r * 0.12 + turn * 0.8, r * (0.45 - 0.024 * u * u), angle),
                     radius: max(0.75, r * 0.048), color: ink, style: SnowStyle.coal, parameter: 0)
            }
        }
        let direction = facing >= 0 ? 1.0 : -1.0
        let reach = r * 0.75 * max(0.22, abs(facing))
        let top = rotated(h, turn - direction * r * 0.04, -r * 0.04, angle)
        let bottom = rotated(h, turn - direction * r * 0.04, r * 0.2, angle)
        let tip = rotated(h, turn + direction * reach, r * 0.1, angle)
        carrotTriangle(&out, top: top, tip: tip, bottom: bottom, opacity: opacity)
        return tip
    }

    private static func carrotTriangle(_ out: inout [GPUVertex], top: Point, tip: Point, bottom: Point, opacity: Float) {
        let colors = SIMD4<Float>(1, 1, 1, opacity)
        out.append(GPUVertex(position: point(top.x, top.y), uv: SIMD2(0, -1), color: colors, style: SIMD2(SnowStyle.carrot, 0)))
        out.append(GPUVertex(position: point(tip.x, tip.y), uv: SIMD2(1, 0), color: colors, style: SIMD2(SnowStyle.carrot, 0)))
        out.append(GPUVertex(position: point(bottom.x, bottom.y), uv: SIMD2(0, 1), color: colors, style: SIMD2(SnowStyle.carrot, 0)))
    }

    /// Knitted beanie with a pompom. `anchor` is the middle of the rim; the hat rises along −y rotated by `angle`.
    private static func beanie(_ out: inout [GPUVertex], anchor: Point, r: Double, angle: Double, opacity: Float) {
        let hw = r * 0.98, hh = r * 1.0, pad = 1.14
        let color = SIMD4<Float>(yarn.x, yarn.y, yarn.z, opacity)
        func vertex(_ u: Double, _ v: Double) -> GPUVertex {
            let p = rotated(anchor, u * hw, (v - 1) / 2 * hh, angle)
            return GPUVertex(position: point(p.x, p.y), uv: SIMD2(Float(u), Float(v)), color: color, style: SIMD2(SnowStyle.beanie, 0))
        }
        let a = vertex(-pad, -pad), b = vertex(pad, -pad), c = vertex(pad, pad), d = vertex(-pad, pad)
        out.append(contentsOf: [a, b, c, a, c, d])
        let pom = r * 0.3
        let center = rotated(anchor, 0, -hh - pom * 0.15, angle)
        let pomColor = SIMD4<Float>(cream.x, cream.y, cream.z, opacity)
        for (x, y) in [(-1.15, -1.15), (1.15, -1.15), (1.15, 1.15), (-1.15, -1.15), (1.15, 1.15), (-1.15, 1.15)] {
            out.append(GPUVertex(position: point(center.x + x * pom, center.y + y * pom), uv: SIMD2(Float(x), Float(y)),
                                 color: pomColor, style: SIMD2(SnowStyle.beanie, 1)))
        }
    }

    /// A stick arm: a slightly bent twig with a side fork and two tiny fingers at the hand.
    private static func twigArm(_ out: inout [GPUVertex], from a: Point, to b: Point, seed: Float, opacity: Float) {
        let length = a.distance(to: b)
        guard length > 1.5 else { return }
        let direction = Point((b.x - a.x) / length, (b.y - a.y) / length)
        let width = max(1.2, length * 0.085)
        twig(&out, from: a, to: b, w0: width, w1: width * 0.55, bend: 0.06, seed: seed, opacity: opacity)
        func turned(_ angle: Double) -> Point {
            let c = cos(angle), s = sin(angle)
            return Point(direction.x * c - direction.y * s, direction.x * s + direction.y * c)
        }
        // Forks lean upwards whichever way the arm points.
        let up = turned(0.6).y < turned(-0.6).y ? 1.0 : -1.0
        let forkRoot = Point(a.x + direction.x * length * 0.55, a.y + direction.y * length * 0.55)
        let fork = turned(0.62 * up)
        twig(&out, from: forkRoot, to: Point(forkRoot.x + fork.x * length * 0.32, forkRoot.y + fork.y * length * 0.32),
             w0: width * 0.6, w1: width * 0.32, bend: -0.1, seed: seed + 0.2, opacity: opacity)
        for angle in [0.5, -0.45] {
            let finger = turned(angle * up)
            twig(&out, from: b, to: Point(b.x + finger.x * length * 0.2, b.y + finger.y * length * 0.2),
                 w0: width * 0.5, w1: width * 0.3, bend: 0, seed: seed + Float(angle), opacity: opacity)
        }
    }

    private static func twig(_ out: inout [GPUVertex], from a: Point, to b: Point, w0: Double, w1: Double, bend: Double,
                             seed: Float, opacity: Float) {
        let length = a.distance(to: b)
        guard length > 0.5 else { return }
        let normal = Point(-(b.y - a.y) / length, (b.x - a.x) / length)
        let control = Point((a.x + b.x) / 2 + normal.x * bend * length, (a.y + b.y) / 2 + normal.y * bend * length)
        let color = SIMD4<Float>(bark.x, bark.y, bark.z, opacity)
        let segments = 3
        var stations: [(Point, Point, Double, Double)] = []   // centre, normal, half width, along
        for k in 0...segments {
            let t = Double(k) / Double(segments)
            let p = Point((1 - t) * (1 - t) * a.x + 2 * (1 - t) * t * control.x + t * t * b.x,
                          (1 - t) * (1 - t) * a.y + 2 * (1 - t) * t * control.y + t * t * b.y)
            let d = Point(2 * (1 - t) * (control.x - a.x) + 2 * t * (b.x - control.x),
                          2 * (1 - t) * (control.y - a.y) + 2 * t * (b.y - control.y))
            let dl = max(0.001, hypot(d.x, d.y))
            // +0.8 pt beyond the visible width leaves room for the antialiased edge.
            let half = (w0 + (w1 - w0) * t) / 2 + 0.8
            stations.append((p, Point(-d.y / dl, d.x / dl), half, t * length))
        }
        for k in 0..<segments {
            let (p0, n0, h0, l0) = stations[k], (p1, n1, h1, l1) = stations[k + 1]
            let e0 = Float(h0 / (h0 - 0.8)), e1 = Float(h1 / (h1 - 0.8))
            func vertex(_ p: Point, _ n: Point, _ h: Double, _ along: Double, _ side: Double, _ edge: Float) -> GPUVertex {
                GPUVertex(position: point(p.x + n.x * h * side, p.y + n.y * h * side), uv: SIMD2(Float(along), Float(side) * edge),
                          color: color, style: SIMD2(SnowStyle.twig, seed))
            }
            let v0 = vertex(p0, n0, h0, l0, -1, e0), v1 = vertex(p1, n1, h1, l1, -1, e1)
            let v2 = vertex(p1, n1, h1, l1, 1, e1), v3 = vertex(p0, n0, h0, l0, 1, e0)
            out.append(contentsOf: [v0, v1, v2, v0, v2, v3])
        }
    }

    /// Scarf around the neck with a tail that streams against motion and with the wind.
    private static func livingScarf(_ out: inout [GPUVertex], _ c: SnowmanCharacter, rig: SnowmanRig, world: SnowWorld, opacity: Float) {
        let rh = rig.headRadius
        let angle = rig.tilt
        let neck = rotated(rig.head, 0, rh * 0.8, angle)
        let color = SIMD4<Float>(wine.x, wine.y, wine.z, opacity)
        let band = max(3, rh * 0.3)
        var stations: [(Point, Double)] = []
        var length = 0.0
        for k in 0...6 {
            let u = Double(k) / 6 * 2 - 1
            let p = rotated(neck, u * rh * 0.84, rh * 0.1 * (1 - u * u), angle)
            if let last = stations.last { length += last.0.distance(to: p) }
            stations.append((p, length))
        }
        let normal = Point(-sin(angle), cos(angle))
        for k in 0..<6 {
            let (c0, l0) = stations[k], (c1, l1) = stations[k + 1]
            let h = band / 2
            let a = GPUVertex(position: point(c0.x - normal.x * h, c0.y - normal.y * h), uv: SIMD2(Float(l0), -1), color: color, style: SIMD2(SnowStyle.scarf, Float(length)))
            let b = GPUVertex(position: point(c1.x - normal.x * h, c1.y - normal.y * h), uv: SIMD2(Float(l1), -1), color: color, style: SIMD2(SnowStyle.scarf, Float(length)))
            let d = GPUVertex(position: point(c1.x + normal.x * h, c1.y + normal.y * h), uv: SIMD2(Float(l1), 1), color: color, style: SIMD2(SnowStyle.scarf, Float(length)))
            let e = GPUVertex(position: point(c0.x + normal.x * h, c0.y + normal.y * h), uv: SIMD2(Float(l0), 1), color: color, style: SIMD2(SnowStyle.scarf, Float(length)))
            out.append(contentsOf: [a, b, d, a, d, e])
        }
        // Tail: hangs down, streams back against the motion and with the wind, flutters a little.
        let wind = world.configuration.wind.x
        var drag = Point(-c.velocity.x * 0.0016 + wind * 0.9 - c.facing * 0.12, 1 - c.velocity.y * 0.0016)
        if c.state == .walking { drag.x -= c.facing * 0.35 }
        let base = atan2(drag.x, max(-0.6, drag.y))
        let speed = hypot(c.velocity.x, c.velocity.y)
        let amplitude = 0.06 + 0.2 * min(1, abs(wind) + speed / 500 + (c.state == .walking ? 0.4 : 0))
        let time = world.elapsed
        let tailLength = rh * 1.0, width = max(3, rh * 0.27)
        var p = rotated(neck, -c.facing * rh * 0.3, rh * 0.02, angle)
        var along = 0.0
        var previousNormal: Point?
        let segments = 3
        for k in 0..<segments {
            let phi = base * (0.75 + 0.12 * Double(k)) + sin(time * 9 + Double(c.id % 13) - Double(k) * 1.1) * amplitude
            let step = tailLength / Double(segments)
            let next = Point(p.x + sin(phi) * step, p.y + cos(phi) * step)
            let n = Point(cos(phi), -sin(phi))
            let n0 = previousNormal ?? n
            let w0 = width / 2 * (1 - 0.08 * Double(k)), w1 = width / 2 * (1 - 0.08 * Double(k + 1))
            let total = Float(tailLength)
            let v0 = GPUVertex(position: point(p.x - n0.x * w0, p.y - n0.y * w0), uv: SIMD2(Float(along), -1), color: color, style: SIMD2(SnowStyle.scarf, total))
            let v1 = GPUVertex(position: point(p.x + n0.x * w0, p.y + n0.y * w0), uv: SIMD2(Float(along), 1), color: color, style: SIMD2(SnowStyle.scarf, total))
            let v2 = GPUVertex(position: point(next.x + n.x * w1, next.y + n.y * w1), uv: SIMD2(Float(along + step), 1), color: color, style: SIMD2(SnowStyle.scarf, total))
            let v3 = GPUVertex(position: point(next.x - n.x * w1, next.y - n.y * w1), uv: SIMD2(Float(along + step), -1), color: color, style: SIMD2(SnowStyle.scarf, total))
            out.append(contentsOf: [v0, v1, v2, v0, v2, v3])
            p = next; along += step; previousNormal = n
        }
    }

    /// A shattered (or reassembling) snowman: every part on its own.
    private static func snowmanPieces(_ out: inout [GPUVertex], _ c: SnowmanCharacter, world: SnowWorld, opacity: Float) {
        let white = SIMD4<Float>(1, 1, 1, opacity)
        let order: [SnowmanPieceKind] = [.leftArm, .rightArm, .scarf, .base, .middle, .head, .carrot, .hat]
        for kind in order {
            guard let piece = c.pieces.first(where: { $0.kind == kind }) else { continue }
            let p = piece.position
            let direction = Point(cos(piece.angle), sin(piece.angle))
            switch kind {
            case .base, .middle, .head:
                let r = piece.size
                if piece.surfaceID != nil {
                    ellipse(&out, center: Point(p.x + r * 0.08, p.y + r * 0.9), rx: r * 1.1, ry: max(2, r * 0.24),
                            color: SIMD4(0, 0, 0, 0.3 * opacity), style: SnowStyle.shadow)
                }
                disc(&out, at: p, radius: r, color: white, style: SnowStyle.snowball, parameter: Float(r))
                if kind == .middle { buttons(&out, center: p, r: r, facing: 1, angle: piece.angle, opacity: opacity) }
                if kind == .head {
                    characterFace(&out, center: p, r: r, look: c.state == .assembling ? c.look : 1, angle: piece.angle,
                                  gaze: Point(), blink: c.state == .shattered ? 0.35 : 0, surprised: c.state == .shattered, opacity: opacity)
                }
            case .leftArm, .rightArm:
                let half = piece.size / 2
                twigArm(&out, from: Point(p.x - direction.x * half, p.y - direction.y * half),
                        to: Point(p.x + direction.x * half, p.y + direction.y * half), seed: kind == .leftArm ? 0.31 : 0.77, opacity: opacity)
            case .carrot:
                let half = piece.size / 2, w = piece.size * 0.2
                let normal = Point(-direction.y, direction.x)
                let base = Point(p.x - direction.x * half, p.y - direction.y * half)
                carrotTriangle(&out, top: Point(base.x - normal.x * w, base.y - normal.y * w),
                               tip: Point(p.x + direction.x * half, p.y + direction.y * half),
                               bottom: Point(base.x + normal.x * w, base.y + normal.y * w), opacity: opacity)
            case .scarf:
                let color = SIMD4<Float>(wine.x, wine.y, wine.z, opacity)
                let length = piece.size, h = max(1.5, length * 0.11)
                let normal = Point(-direction.y, direction.x)
                for k in 0..<4 {
                    let t0 = Double(k) / 4 - 0.5, t1 = Double(k + 1) / 4 - 0.5
                    let wave0 = sin(t0 * 7 + piece.angle) * h * 0.6, wave1 = sin(t1 * 7 + piece.angle) * h * 0.6
                    let c0 = Point(p.x + direction.x * t0 * length + normal.x * wave0, p.y + direction.y * t0 * length + normal.y * wave0)
                    let c1 = Point(p.x + direction.x * t1 * length + normal.x * wave1, p.y + direction.y * t1 * length + normal.y * wave1)
                    let l0 = Float((t0 + 0.5) * length), l1 = Float((t1 + 0.5) * length), total = Float(length)
                    let v0 = GPUVertex(position: point(c0.x - normal.x * h, c0.y - normal.y * h), uv: SIMD2(l0, -1), color: color, style: SIMD2(SnowStyle.scarf, total))
                    let v1 = GPUVertex(position: point(c1.x - normal.x * h, c1.y - normal.y * h), uv: SIMD2(l1, -1), color: color, style: SIMD2(SnowStyle.scarf, total))
                    let v2 = GPUVertex(position: point(c1.x + normal.x * h, c1.y + normal.y * h), uv: SIMD2(l1, 1), color: color, style: SIMD2(SnowStyle.scarf, total))
                    let v3 = GPUVertex(position: point(c0.x + normal.x * h, c0.y + normal.y * h), uv: SIMD2(l0, 1), color: color, style: SIMD2(SnowStyle.scarf, total))
                    out.append(contentsOf: [v0, v1, v2, v0, v2, v3])
                }
            case .hat:
                beanie(&out, anchor: p, r: piece.size, angle: piece.angle, opacity: opacity)
            }
        }
    }
}
