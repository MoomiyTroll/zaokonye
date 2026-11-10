import Foundation
import SnowCore
import simd

struct GPUVertex {
    var position: SIMD2<Float>
    var uv: SIMD2<Float>
    var color: SIMD4<Float>
    var style: SIMD2<Float>
}

enum SnowMesh {
    static func vertices(world: SnowWorld, opacity: Double) -> [GPUVertex] {
        var vertices: [GPUVertex] = []
        vertices.reserveCapacity(world.particles.count * 6 + 12000)
        let white = SIMD4<Float>(0.97, 0.985, 1, Float(opacity))
        let ice = SIMD4<Float>(0.79, 0.86, 0.93, Float(opacity))
        for surface in world.surfaces where world.configuration.accumulation {
            let s = surface.geometry
            for i in 0..<(surface.depths.count - 1) where s.exposed[i] && s.exposed[i + 1] {
                let left = s.x + Double(i) * SurfaceGeometry.spacing
                let right = min(s.x + s.width, left + SurfaceGeometry.spacing)
                guard right >= 0, left <= world.width, surface.depths[i] + surface.depths[i + 1] > 0.15 else { continue }
                let end = surface.depths.count - 1
                let leftTaper = s.id == 0 ? 1 : min(1, Double(min(i, end - i)) / 2)
                let rightTaper = s.id == 0 ? 1 : min(1, Double(min(i + 1, end - i - 1)) / 2)
                let a = point(left, s.y - surface.depths[i] * leftTaper)
                let b = point(right, s.y - surface.depths[i + 1] * rightTaper)
                let c = point(right, s.y + 0.7)
                let d = point(left, s.y + 0.7)
                triangle(&vertices, a, b, c, white, white, ice)
                triangle(&vertices, a, c, d, white, ice, ice)
            }
        }
        for chunk in world.chunks {
            let chunkWhite = SIMD4<Float>(0.97, 0.985, 1, Float(opacity * chunk.opacity))
            let chunkIce = SIMD4<Float>(0.78, 0.85, 0.92, Float(opacity * chunk.opacity))
            for (left, right) in zip(chunk.columns, chunk.columns.dropFirst()) {
                let upperLeft = chunk.transformed(Point(left.x, left.top))
                let upperRight = chunk.transformed(Point(right.x, right.top))
                let lowerLeft = chunk.transformed(Point(left.x, left.bottom))
                let lowerRight = chunk.transformed(Point(right.x, right.bottom))
                let a = point(upperLeft.x, upperLeft.y), b = point(upperRight.x, upperRight.y)
                let c = point(lowerRight.x, lowerRight.y), d = point(lowerLeft.x, lowerLeft.y)
                triangle(&vertices, a, b, c, chunkWhite, chunkWhite, chunkIce)
                triangle(&vertices, a, c, d, chunkWhite, chunkIce, chunkIce)
            }
        }
        for particle in world.particles {
            let color = SIMD4<Float>(0.96, 0.98, 1, Float(particle.opacity * opacity))
            disc(&vertices, at: particle.position, radius: particle.radius,
                 color: color, style: particle.radius > 2.4 && !particle.debris ? 3 : 0, rotation: Float(particle.phase))
        }
        for ball in world.balls {
            disc(&vertices, at: Point(ball.position.x + 0.4, ball.position.y + 1.2), radius: ball.radius + 1,
                 color: SIMD4(0.24, 0.35, 0.43, Float(0.12 * opacity)), style: 0)
            disc(&vertices, at: ball.position, radius: ball.radius, color: white, style: 1)
        }
        for head in world.snowmanHeads {
            let p = head.position, r = head.radius
            let coal = SIMD4<Float>(0.13, 0.18, 0.22, Float(opacity))
            let carrot = SIMD4<Float>(0.91, 0.43, 0.18, Float(opacity))
            let scarf = SIMD4<Float>(0.64, 0.22, 0.22, Float(opacity))
            disc(&vertices, at: Point(p.x - r * 0.29, p.y - r * 0.22), radius: max(1.1, r * 0.09), color: coal, style: 1)
            disc(&vertices, at: Point(p.x + r * 0.29, p.y - r * 0.22), radius: max(1.1, r * 0.09), color: coal, style: 1)
            triangle(&vertices, point(p.x - r * 0.04, p.y - r * 0.04), point(p.x + r * 0.69, p.y + r * 0.18),
                     point(p.x - r * 0.04, p.y + r * 0.23), carrot, carrot, carrot)
            for i in -1...1 {
                disc(&vertices, at: Point(p.x + Double(i) * r * 0.2, p.y + r * (0.48 - abs(Double(i)) * 0.05)),
                     radius: max(0.8, r * 0.055), color: coal, style: 1)
            }
            quad(&vertices, x: p.x - r * 0.75, y: p.y + r * 0.7, width: r * 1.5, height: max(3, r * 0.26), color: scarf)
            quad(&vertices, x: p.x + r * 0.25, y: p.y + r * 0.85, width: max(3, r * 0.25), height: r * 0.8, color: scarf)
        }
        return vertices
    }

    private static func point(_ x: Double, _ y: Double) -> SIMD2<Float> { SIMD2(Float(x), Float(y)) }

    private static func triangle(_ output: inout [GPUVertex], _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>,
                                 _ ca: SIMD4<Float>, _ cb: SIMD4<Float>, _ cc: SIMD4<Float>) {
        for (p, color) in [(a, ca), (b, cb), (c, cc)] {
            output.append(GPUVertex(position: p, uv: .zero, color: color, style: SIMD2(2, 0)))
        }
    }

    private static func quad(_ output: inout [GPUVertex], x: Double, y: Double, width: Double, height: Double, color: SIMD4<Float>) {
        let a = point(x, y), b = point(x + width, y), c = point(x + width, y + height), d = point(x, y + height)
        triangle(&output, a, b, c, color, color, color)
        triangle(&output, a, c, d, color, color, color)
    }

    private static func disc(_ output: inout [GPUVertex], at p: Point, radius r: Double, color: SIMD4<Float>, style: Float, rotation: Float = 0) {
        let corners: [(Double, Double)] = [(-1, -1), (1, -1), (1, 1), (-1, -1), (1, 1), (-1, 1)]
        for (x, y) in corners {
            output.append(GPUVertex(position: point(p.x + x * r, p.y + y * r), uv: SIMD2(Float(x), Float(y)),
                                    color: color, style: SIMD2(style, rotation)))
        }
    }
}
