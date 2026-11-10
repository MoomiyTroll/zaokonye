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
}

enum SnowMesh {
    /// macOS 26 window corner radius in points. Drifts round off over it instead of floating past it.
    static let cornerRadius = 14.0
    /// Feather band drawn above a crest so its edge is antialiased in the shader.
    private static let crestMargin = 2.5
    /// Contact shadow band drawn below the window edge.
    private static let shadowMargin = 5.0

    static func vertices(world: SnowWorld, opacity: Double) -> [GPUVertex] {
        var vertices: [GPUVertex] = []
        vertices.reserveCapacity(world.particles.count * 6 + 12000)
        let alpha = Float(opacity)
        if world.configuration.accumulation {
            for surface in world.surfaces { drift(&vertices, surface: surface, world: world, opacity: alpha) }
        }
        for chunk in world.chunks { chunkBody(&vertices, chunk: chunk, opacity: alpha * Float(chunk.opacity)) }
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
                disc(&vertices, at: particle.position, radius: particle.radius * 1.3,
                     color: SIMD4(1, 1, 1, a), style: SnowStyle.crystal, parameter: Float(particle.phase))
            } else {
                // Far flakes stay tight and dim, near ones open up into a soft bokeh disc.
                let spread = 1 + Double(depth) * 0.9
                disc(&vertices, at: particle.position, radius: particle.radius * spread,
                     color: SIMD4(1, 1, 1, a * (0.62 + 0.38 * depth)), style: SnowStyle.flake, parameter: depth)
            }
        }
        for ball in world.balls {
            let r = ball.radius
            if ball.surfaceID != nil {
                ellipse(&vertices, center: Point(ball.position.x + r * 0.08, ball.position.y + r * 0.9),
                        rx: r * 1.12, ry: max(2.2, r * 0.24), color: SIMD4(0, 0, 0, 0.34 * alpha), style: SnowStyle.shadow)
            } else if ball.supportingBall != nil {
                // Stacked: a tight occlusion on the ball below, kept inside its silhouette.
                ellipse(&vertices, center: Point(ball.position.x + r * 0.05, ball.position.y + r * 0.92),
                        rx: r * 0.72, ry: max(1.8, r * 0.18), color: SIMD4(0, 0, 0, 0.22 * alpha), style: SnowStyle.shadow)
            }
            disc(&vertices, at: ball.position, radius: ball.radius, color: SIMD4(1, 1, 1, alpha),
                 style: SnowStyle.snowball, parameter: Float(ball.radius))
        }
        for head in world.snowmanHeads { snowmanFace(&vertices, head: head, opacity: alpha) }
        return vertices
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
                let a = driftVertex(x0, top0, crest: c0, base: b0, shade: shade0, contact: contact, sparkle: 1, seed: seed, opacity: opacity)
                let b = driftVertex(x1, top1, crest: c1, base: b1, shade: shade1, contact: contact, sparkle: 1, seed: seed, opacity: opacity)
                let c = driftVertex(x1, bottom1, crest: c1, base: b1, shade: shade1, contact: contact, sparkle: 1, seed: seed, opacity: opacity)
                let d = driftVertex(x0, bottom0, crest: c0, base: b0, shade: shade0, contact: contact, sparkle: 1, seed: seed, opacity: opacity)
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

    private static func snowmanFace(_ output: inout [GPUVertex], head: Snowball, opacity: Float) {
        let p = head.position, r = head.radius
        let ink = SIMD4<Float>(1, 1, 1, opacity)
        let eye = max(1.4, r * 0.11)
        disc(&output, at: Point(p.x - r * 0.29, p.y - r * 0.22), radius: eye, color: ink, style: SnowStyle.coal, parameter: 0)
        disc(&output, at: Point(p.x + r * 0.29, p.y - r * 0.22), radius: eye, color: ink, style: SnowStyle.coal, parameter: 0)
        for i in -1...1 {
            disc(&output, at: Point(p.x + Double(i) * r * 0.2, p.y + r * (0.46 - abs(Double(i)) * 0.06)),
                 radius: max(0.9, r * 0.055), color: ink, style: SnowStyle.coal, parameter: 0)
        }
        // Carrot: base above/below the nose point, tip pointing right.
        let top = point(p.x - r * 0.04, p.y - r * 0.03), bottom = point(p.x - r * 0.04, p.y + r * 0.22)
        let tip = point(p.x + r * 0.66, p.y + r * 0.15)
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
