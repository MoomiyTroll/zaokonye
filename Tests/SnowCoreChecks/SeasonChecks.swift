import Foundation
import SnowCore

/// Seasons: what settles, how a switch clears it, leaves and fireflies stay bounded, winter-only features.
final class SeasonTests {
    private let frame = 1.0 / 30

    private func world(width: Double = 1440, height: Double = 900, windows: [WindowFrame]? = nil) -> SnowWorld {
        let world = SnowWorld(width: width, height: height)
        world.setSurfaces(SurfaceResolver.resolve(windows: windows ?? [
            WindowFrame(id: 1, rect: Rect(x: 100, y: 300, width: 600, height: 300)),
            WindowFrame(id: 2, rect: Rect(x: 800, y: 450, width: 400, height: 300))
        ], width: width, height: height))
        return world
    }
    private func run(_ world: SnowWorld, _ seconds: Double) {
        for _ in 0..<Int(seconds / frame) { world.update(delta: frame) }
    }
    private func maxDepth(_ world: SnowWorld) -> Double {
        world.surfaces.flatMap(\.depths).max() ?? 0
    }

    func testSeasonSwitchClearsIncompatibleLayers() {
        // Winter drifts melt away within a few seconds of summer.
        let w = world()
        w.seedSnow(depth: 15)
        run(w, 1)
        expectGreater(maxDepth(w), 8)
        w.configuration.season = .summer
        run(w, 1)
        expectGreater(maxDepth(w), 0.01)          // smoothly, not at once
        run(w, 6)
        expectEqual(maxDepth(w), 0)
        // Spring: a thin petal layer, never a drift.
        w.configuration.season = .spring
        w.configuration.snowfall = .blizzard
        run(w, 1)
        expectTrue(w.layer == .petals)
        run(w, 240)
        expectGreater(maxDepth(w), 1)
        expectAtMost(maxDepth(w), SnowWorld.petalLayerDepth + 0.001)
        // Back to winter: the petals blow away (as flying petals), then snow builds up again.
        w.configuration.season = .winter
        run(w, 0.5)
        expectTrue(w.particles.contains { $0.kind == .petal })
        run(w, 6)
        expectTrue(w.layer == .snow)
        run(w, 30)
        expectGreater(maxDepth(w), 1)
    }

    func testSummerAccumulatesNothing() {
        let w = world()
        w.configuration.season = .summer
        w.configuration.snowfall = .blizzard
        w.warmStart(); w.seedSnow(depth: 15)
        run(w, 90)
        expectEqual(maxDepth(w), 0)
        expectTrue(w.leaves.isEmpty)
        expectTrue(w.icicles.isEmpty)
        expectTrue(w.particles.allSatisfy { $0.kind != .snow || $0.debris })
        // Rain splashes on window tops and drops run down the glass.
        expectTrue(w.particles.contains { $0.kind == .raindrop })
        expectEqual(w.snowFields.first?.kind, .raindrop)
    }

    func testLeavesStayBoundedAndRustleAway() {
        let w = world(width: 2560, height: 1440, windows: [WindowFrame(id: 1, rect: Rect(x: 50, y: 400, width: 2400, height: 400))])
        w.configuration.season = .autumn
        w.configuration.snowfall = .blizzard
        w.seedSnow(depth: 15)
        expectGreater(w.leaves.count, 20)
        run(w, 300)
        for id in Set(w.leaves.map(\.surfaceID)) {
            expectAtMost(w.leaves.filter { $0.surfaceID == id }.count, SnowWorld.leafLimit)
        }
        expectEqual(maxDepth(w), 0)
        // The cursor sweeping along the edge lifts the leaves it passes.
        guard let leaf = w.leaves.first(where: { $0.surfaceID == 1 }), let p = w.leafPosition(leaf) else {
            expectTrue(false); return
        }
        func near() -> Int {
            w.leaves.filter { $0.surfaceID == 1 && (w.leafPosition($0).map { abs($0.x - p.x) < 40 } ?? false) }.count
        }
        let before = near()
        w.setPointer(Point(p.x - 60, p.y))
        for k in 1...30 { w.setPointer(Point(p.x - 60 + Double(k) * 4, p.y)); w.update(delta: frame / 4) }
        expectGreater(before, 0)
        expectLess(near(), before)
        expectTrue(w.particles.contains { $0.kind == .leaf })
        // Winter blows the rest away.
        w.configuration.season = .winter
        run(w, 8)
        expectTrue(w.leaves.isEmpty)
    }

    func testFirefliesBoundedAndOnlyOnSummerNights() {
        let w = world(width: 3840, height: 2160)
        w.configuration.season = .summer
        run(w, 10)
        expectTrue(w.fireflies.isEmpty)
        w.configuration.night = true
        run(w, 30)
        expectGreater(w.fireflies.count, 3)
        expectAtMost(w.fireflies.count, SnowWorld.fireflyLimit)
        expectTrue(w.fireflies.allSatisfy { $0.position.x >= 0 && $0.position.x <= w.width && $0.position.y >= 0 && $0.position.y <= w.height })
        // They keep away from the cursor.
        let target = w.fireflies[0].position
        w.setPointer(target)
        run(w, 3)
        expectGreater(w.fireflies.map { $0.position.distance(to: target) }.min() ?? 0, 40)
        w.configuration.night = false
        run(w, 8)
        expectTrue(w.fireflies.isEmpty)
    }

    func testWinterOnlyFeaturesStopOutsideWinter() {
        let w = world()
        w.icicleTimeScale = 60
        w.seedSnow(depth: 15)
        run(w, 20)
        expectGreater(w.icicles.count, 0)
        w.forceFrost(level: 0.6)
        _ = w.throwSnowball(from: Point(300, 100), velocity: Point(0, 0))
        w.configuration.season = .spring
        run(w, 8)
        expectTrue(w.icicles.isEmpty)
        expectEqual(w.frostLevel, 0)
        expectTrue(w.balls.isEmpty && w.snowmen.isEmpty)
        run(w, 60)
        expectTrue(w.icicles.isEmpty)
        // Petals can't be rolled into snowballs and don't capture clicks.
        guard let g = w.surfaces.first(where: { $0.geometry.id == 1 })?.geometry else { expectTrue(false); return }
        let p = Point(g.x + 200, g.y - 1)
        expectFalse(w.hitTest(p, tool: .snowball))
        expectFalse(w.beginDrag(at: p))
    }
}
