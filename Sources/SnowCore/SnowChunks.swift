import Foundation

public struct SnowChunkColumn: Sendable {
    public var x: Double
    public var top: Double
    public var bottom: Double
}

/// A detached strip of the original snow bank, in body-local coordinates.
public struct SnowChunk: Sendable {
    public var id: UInt64
    public var position: Point
    public var velocity: Point
    public var columns: [SnowChunkColumn]
    public var angle: Double
    public var angularVelocity: Double
    public var lifetime: Double
    public var sourceSurfaceID: UInt32
    public var generation: Int
    public var opacity: Double { min(1, max(0, lifetime) / 0.55) }
    public var width: Double { (columns.last?.x ?? 0) - (columns.first?.x ?? 0) }
    public var area: Double {
        zip(columns, columns.dropFirst()).reduce(0) { total, pair in
            let (a, b) = pair
            return total + (b.x - a.x) * ((a.bottom - a.top) + (b.bottom - b.top)) * 0.5
        }
    }
    public func transformed(_ point: Point) -> Point {
        let c = cos(angle), s = sin(angle)
        return Point(position.x + point.x * c - point.y * s, position.y + point.x * s + point.y * c)
    }
    var bottom: Double {
        columns.reduce(-Double.infinity) { value, column in
            max(value, max(transformed(Point(column.x, column.top)).y, transformed(Point(column.x, column.bottom)).y))
        }
    }
}

struct RemovedSnowSample {
    var x: Double
    var top: Double
    var bottom: Double
}

struct SnowChunkImpact {
    var position: Point
    var surfaceID: UInt32
    var area: Double
}

final class SnowChunkSystem {
    static let limit = 128
    private(set) var chunks: [SnowChunk] = []
    private var random: RandomSource
    private var nextID: UInt64 = 1

    init(seed: UInt64) { random = RandomSource(state: seed == 0 ? 1 : seed) }
    func clear() { chunks.removeAll() }

    func detach(_ samples: [RemovedSnowSample], surfaceID: UInt32, cursor: Point, velocity: Point, tool: SnowTool) {
        var start = 0
        while start < samples.count, chunks.count < Self.limit {
            let count = Int(random.value(tool == .shovel ? 4 : 2, tool == .shovel ? 12 : 8))
            var end = start + 1
            while end < min(samples.count, start + count), samples[end].x - samples[end - 1].x <= SurfaceGeometry.spacing + 0.01 {
                end += 1
            }
            let section = Array(samples[start..<end])
            start = end
            guard let first = section.first, let last = section.last else { continue }
            let volume = section.reduce(0) { $0 + max(0, $1.bottom - $1.top) * SurfaceGeometry.spacing }
            guard volume >= 8 else { continue }
            let centerX = (first.x + last.x) * 0.5
            let centerY = (section.map(\.top).min()! + section.map(\.bottom).max()!) * 0.5
            var columns = [SnowChunkColumn(x: first.x - 2 - centerX, top: first.top + 0.4 - centerY, bottom: first.bottom - centerY)]
            columns += section.map { SnowChunkColumn(x: $0.x - centerX, top: $0.top - centerY, bottom: $0.bottom - centerY) }
            columns.append(SnowChunkColumn(x: last.x + 2 - centerX, top: last.top + 0.4 - centerY, bottom: last.bottom - centerY))
            let direction = centerX >= cursor.x ? 1.0 : -1.0
            let kickX = min(240, max(-240, velocity.x * 0.22)) + direction * random.value(12, 45)
            let kickY = min(130, max(-60, velocity.y * 0.15)) + random.value(25, 70)
            chunks.append(SnowChunk(id: nextID, position: Point(centerX, centerY), velocity: Point(kickX, kickY),
                                    columns: columns, angle: random.value(-0.07, 0.07), angularVelocity: random.value(-4, 4),
                                    lifetime: 5, sourceSurfaceID: surfaceID, generation: 0))
            nextID += 1
        }
    }

    func update(delta dt: Double, surfaces: [SnowSurface], width: Double, height: Double, wind: Point) -> [SnowChunkImpact] {
        var survivors: [SnowChunk] = []
        var fragments: [SnowChunk] = []
        var impacts: [SnowChunkImpact] = []
        survivors.reserveCapacity(chunks.count)
        for var chunk in chunks {
            let beforeBottom = chunk.bottom
            chunk.lifetime -= dt
            chunk.velocity.x = (chunk.velocity.x + wind.x * 30 * dt) * exp(-0.12 * dt)
            chunk.velocity.y += 520 * dt
            chunk.position.x += chunk.velocity.x * dt
            chunk.position.y += chunk.velocity.y * dt
            chunk.angle += chunk.angularVelocity * dt
            guard chunk.lifetime > 0, chunk.position.y < height + 80,
                  chunk.position.x > -100, chunk.position.x < width + 100 else { continue }
            let afterBottom = chunk.bottom
            // A swept crossing prevents fast pieces from tunnelling through thin edges.
            let landing = surfaces.first { surface in
                guard surface.geometry.id != chunk.sourceSurfaceID,
                      let top = surface.height(at: chunk.position.x) else { return false }
                return chunk.velocity.y > 0 && beforeBottom <= top && afterBottom >= top
            }
            if let landing, let top = landing.height(at: chunk.position.x) {
                chunk.position.y -= afterBottom - top
                let remaining = Self.limit - survivors.count - fragments.count
                let canSplit = chunk.generation == 0 && chunk.columns.count >= 4 && chunk.width >= 12 &&
                    landing.geometry.id != 0 && remaining >= 2
                if canSplit { fragments += split(chunk, on: landing.geometry.id) }
                impacts.append(SnowChunkImpact(position: Point(chunk.position.x, top), surfaceID: landing.geometry.id,
                                               area: chunk.area * (canSplit ? 0.45 : 1)))
            } else { survivors.append(chunk) }
        }
        chunks = Array((survivors + fragments).prefix(Self.limit))
        return impacts
    }

    private func split(_ parent: SnowChunk, on surfaceID: UInt32) -> [SnowChunk] {
        let cut = parent.columns.count / 2
        let sections = [Array(parent.columns[...cut]), Array(parent.columns[cut...])]
        return sections.compactMap { section in
            guard let first = section.first, let last = section.last, last.x > first.x else { return nil }
            let centerX = (first.x + last.x) * 0.5
            let centerY = (section.map(\.top).min()! + section.map(\.bottom).max()!) * 0.5
            let columns = section.map { column -> SnowChunkColumn in
                let middle = (column.top + column.bottom) * 0.5
                let half = (column.bottom - column.top) * 0.275
                return SnowChunkColumn(x: column.x - centerX, top: middle - half - centerY, bottom: middle + half - centerY)
            }
            defer { nextID += 1 }
            return SnowChunk(id: nextID, position: parent.transformed(Point(centerX, centerY)),
                             velocity: Point(parent.velocity.x * 0.25 + random.value(-100, 100), random.value(-95, -30)),
                             columns: columns, angle: parent.angle, angularVelocity: parent.angularVelocity + random.value(-4, 4),
                             lifetime: min(parent.lifetime, 1.8), sourceSurfaceID: surfaceID, generation: 1)
        }
    }
}
