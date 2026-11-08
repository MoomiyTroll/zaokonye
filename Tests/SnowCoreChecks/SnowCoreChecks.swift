import Foundation
import SnowCore

final class GeometryTests {
    func testDesktopDockBackdropDoesNotHideOrdinaryWindows() {
        let display = Rect(x: 0, y: 0, width: 1710, height: 1107)
        for (width, height) in [(240.0, 180.0), (640.0, 400.0), (1280.0, 720.0)] {
            // macOS reports Dock's transparent desktop host as alpha=1, layer=20.
            let candidates = [
                WindowCandidate(id: 33, processID: 1216, rect: display, layer: 20, owner: .dock),
                WindowCandidate(id: 766, processID: 1219,
                                rect: Rect(x: 180, y: 170, width: width, height: height))
            ]
            let selected = WindowSelection.select(candidates, ownPID: 99, displays: [display])
            let surfaces = SurfaceResolver.resolve(windows: selected, width: display.width, height: display.height)
            expectTrue(surfaces.contains { $0.id == 766 && $0.exposed.contains(true) })
            let world = SnowWorld(width: display.width, height: display.height)
            world.setSurfaces(surfaces); world.warmStart()
            for _ in 0..<1200 { world.update(delta: 1.0 / 60) }
            let accumulated = world.surfaces.first { $0.geometry.id == 766 }?.depths.reduce(0, +) ?? 0
            expectGreater(accumulated, 0)
        }
    }

    func testVisibleDockAndFullscreenApplicationRemainSurfaces() {
        let display = Rect(x: 0, y: 0, width: 1710, height: 1107)
        let selected = WindowSelection.select([
            WindowCandidate(id: 1, processID: 1, rect: Rect(x: 450, y: 1010, width: 810, height: 90), layer: 20, owner: .dock),
            WindowCandidate(id: 2, processID: 2, rect: display),
            WindowCandidate(id: 3, processID: 99, rect: display, layer: 25)
        ], ownPID: 99, displays: [display])
        expectEqual(selected.map(\.id), [1, 2])
        let surfaces = SurfaceResolver.resolve(windows: selected, width: display.width, height: display.height)
        expectTrue(surfaces.contains { $0.id == 1 })
    }

    func testDockBackdropOnOffsetDisplayDoesNotHideWindows() {
        let display = Rect(x: -1440, y: -600, width: 1440, height: 900)
        let selected = WindowSelection.select([
            WindowCandidate(id: 1, processID: 1, rect: display, layer: 20, owner: .dock),
            WindowCandidate(id: 2, processID: 2, rect: Rect(x: -1200, y: -400, width: 600, height: 400))
        ], ownPID: 99, displays: [display])
        expectEqual(selected.map(\.id), [2])
    }

    func testForegroundWindowClipsSnowOnBackgroundWindow() {
        let surfaces = SurfaceResolver.resolve(windows: [
            WindowFrame(id: 1, rect: Rect(x: 120, y: 60, width: 200, height: 200)),
            WindowFrame(id: 2, rect: Rect(x: 40, y: 140, width: 400, height: 240))
        ], width: 800, height: 600)
        let back = surfaces.first { $0.id == 2 }!
        expectTrue(back.exposed[back.bin(at: 80)!])
        expectFalse(back.exposed[back.bin(at: 200)!])
        expectTrue(back.exposed[back.bin(at: 400)!])
    }

    func testOffscreenAndMenuBarWindowsHaveNoSnowSurface() {
        let surfaces = SurfaceResolver.resolve(windows: [
            WindowFrame(id: 1, rect: Rect(x: -500, y: 100, width: 200, height: 200)),
            WindowFrame(id: 2, rect: Rect(x: 0, y: 0, width: 800, height: 24))
        ], width: 800, height: 600)
        expectEqual(surfaces.map(\.id), [0])
    }

    func testDisplayCoordinatesToLeftAndAbovePrimary() {
        let rect = SurfaceResolver.localRect(cgRect: Rect(x: -1200, y: -300, width: 600, height: 400),
                                            primaryTop: 900, screenLeft: -1440, screenTop: 1800)
        expectEqual(rect.x, 240)
        expectEqual(rect.y, 600)
    }

    func testGroundDoesNotShowThroughForegroundWindows() {
        let surfaces = SurfaceResolver.resolve(windows: [
            WindowFrame(id: 8, rect: Rect(x: 0, y: 100, width: 400, height: 600))
        ], width: 800, height: 600)
        let ground = surfaces.first { $0.id == 0 }!
        expectFalse(ground.exposed[20]); expectTrue(ground.exposed[150])
    }
}

final class SnowPhysicsTests {
    private func world(seed: UInt64 = 42) -> SnowWorld {
        let world = SnowWorld(width: 800, height: 600, seed: seed)
        world.setSurfaces(SurfaceResolver.resolve(windows: [
            WindowFrame(id: 1, rect: Rect(x: 40, y: 200, width: 700, height: 200))
        ], width: 800, height: 600))
        return world
    }

    func testSnowAccumulatesAndStaysWithinDepthLimit() {
        let world = world(); world.warmStart()
        for _ in 0..<3600 { world.update(delta: 1.0 / 60) }
        let depths = world.surfaces.flatMap(\.depths)
        expectGreater(depths.reduce(0, +), 100)
        expectAtMost(depths.max()!, world.configuration.maxDepth)
        expectAtMost(world.particles.count, 2400)
    }

    func testSeededSimulationIsDeterministic() {
        let a = world(), b = world()
        a.warmStart(); b.warmStart()
        for _ in 0..<180 { a.update(delta: 1.0 / 60); b.update(delta: 1.0 / 60) }
        expectEqual(a.particles.map(\.position), b.particles.map(\.position))
        expectEqual(a.surfaces.map(\.depths), b.surfaces.map(\.depths))
    }

    func testWindChangesHorizontalTravel() {
        let a = world(), b = world()
        a.warmStart(); b.warmStart(); b.configuration.wind.x = 1
        a.update(delta: 1.0 / 60); b.update(delta: 1.0 / 60)
        expectEqual(b.particles[0].position.x - a.particles[0].position.x, 160.0 / 60, accuracy: 0.001)
    }

    func testDeltaIsClampedAfterSleepAndRejectsInvalidTime() {
        let world = world()
        world.update(delta: 3600)
        expectEqual(world.elapsed, 0.04, accuracy: 0.00001)
        world.update(delta: .nan); world.update(delta: -.infinity); world.update(delta: -1)
        expectEqual(world.elapsed, 0.04, accuracy: 0.00001)
    }

    func testSnowFollowsWindowMoveAndResizesWithoutReset() {
        let world = world(); world.seedSnow(depth: 12)
        let before = world.surfaces.first { $0.geometry.id == 1 }!
        world.setSurfaces([SurfaceGeometry(id: 1, x: 80, y: 280, width: 350)])
        let after = world.surfaces[0]
        expectEqual(after.geometry.y, 280)
        expectEqual(after.depths.first, before.depths.first)
        expectEqual(after.depths.last, before.depths.last)
        expectGreater(after.depths.reduce(0, +), 0)
    }

    func testCoveredBinsLoseSnow() {
        let world = world(); world.seedSnow()
        var geometry = world.surfaces.first { $0.geometry.id == 1 }!.geometry
        geometry.exposed[10] = false
        world.setSurfaces([geometry])
        expectEqual(world.surfaces[0].depths[10], 0)
    }

    func testMittenClearsSnowAndCreatesShortLivedDebris() {
        let world = world(); world.seedSnow(depth: 16)
        let before = world.surfaces.flatMap(\.depths).reduce(0, +)
        world.brush(at: Point(200, 194), tool: .mitten)
        expectLess(world.surfaces.flatMap(\.depths).reduce(0, +), before)
        expectTrue(world.particles.contains(where: \.debris))
        // Detached pieces can create a second puff when they hit a lower edge.
        for _ in 0..<450 { world.update(delta: 1.0 / 60) }
        expectFalse(world.particles.contains(where: \.debris))
    }

    func testBrushDetachesPiecesWithMomentum() {
        let world = world(); world.seedSnow(depth: 18)
        world.brush(at: Point(200, 194), tool: .mitten, velocity: Point(500, 100))
        expectGreater(world.chunks.count, 0)
        guard let first = world.chunks.first else { return }
        expectGreater(world.chunks.map(\.width).max() ?? 0, 10)
        expectTrue(world.chunks.allSatisfy { $0.area > 0 && $0.sourceSurfaceID == 1 })
        for _ in 0..<15 { world.update(delta: 1.0 / 60) }
        guard let fallen = world.chunks.first(where: { $0.id == first.id }) else {
            expectTrue(false); return
        }
        expectGreater(fallen.position.y, first.position.y + 10)
        expectGreater(fallen.position.x, first.position.x)
        expectGreater(abs(fallen.angle - first.angle), 0.00001)
        world.setSurfaces([SurfaceGeometry(id: 1, x: 90, y: 250, width: 600)])
        expectEqual(world.chunks.first(where: { $0.id == fallen.id })?.position, fallen.position)
    }

    func testPiecesBreakOnLowerWindowAndExpire() {
        let world = world()
        world.setSurfaces([
            SurfaceGeometry(id: 1, x: 40, y: 200, width: 700),
            SurfaceGeometry(id: 2, x: 40, y: 360, width: 700),
            SurfaceGeometry(id: 0, x: 0, y: 598, width: 800)
        ])
        world.seedSnow(depth: 18)
        world.brush(at: Point(200, 194), tool: .shovel)
        var brokeOnLowerWindow = false
        for _ in 0..<450 {
            world.update(delta: 1.0 / 60)
            if world.chunks.contains(where: { $0.generation == 1 && $0.sourceSurfaceID == 2 }) { brokeOnLowerWindow = true }
        }
        expectTrue(brokeOnLowerWindow)
        expectTrue(world.chunks.isEmpty)
        expectFalse(world.particles.contains(where: \.debris))
    }

    func testShovelDislodgesWiderStripThanMitten() {
        let mitten = world(), shovel = world()
        mitten.seedSnow(depth: 18); shovel.seedSnow(depth: 18)
        let before = mitten.surfaces.flatMap(\.depths).reduce(0, +)
        mitten.brush(at: Point(350, 194), tool: .mitten)
        shovel.brush(at: Point(350, 194), tool: .shovel)
        let mittenRemoved = before - mitten.surfaces.flatMap(\.depths).reduce(0, +)
        let shovelRemoved = before - shovel.surfaces.flatMap(\.depths).reduce(0, +)
        expectGreater(shovelRemoved, mittenRemoved * 1.5)
        expectGreater(shovel.chunks.map(\.width).max() ?? 0, 16)
    }

    func testPieceBudgetAndClear() {
        let world = world()
        for _ in 0..<160 {
            world.seedSnow(depth: 18)
            world.brush(at: Point(350, 194), tool: .shovel)
        }
        expectGreater(world.chunks.count, 0)
        expectAtMost(world.chunks.count, 128)
        world.clear()
        expectTrue(world.chunks.isEmpty)
        expectFalse(world.particles.contains(where: \.debris))
    }

    func testNoAccumulationStillLetsSnowfallRun() {
        let world = world(); world.configuration.accumulation = false; world.warmStart()
        for _ in 0..<600 { world.update(delta: 1.0 / 60) }
        expectEqual(world.surfaces.flatMap(\.depths).reduce(0, +), 0)
        expectGreater(world.particles.count, 0)
    }

    func testRollingGrowsBallAndKeepsItOnSurface() {
        let world = world(); world.seedSnow(depth: 18)
        expectTrue(world.beginDrag(at: Point(100, 193)))
        for x in stride(from: 105.0, through: 300, by: 5) { world.drag(to: Point(x, 193)) }
        expectGreater(world.balls[0].radius, 9)
        world.endDrag()
        for _ in 0..<60 { world.update(delta: 1.0 / 60) }
        expectEqual(world.balls[0].surfaceID, 1)
        expectLess(world.balls[0].position.y, 200)
    }

    func testThreeHandPlacedBallsBecomeSnowman() {
        let world = world()
        func makeBall(at x: Double, support: Snowball?) {
            world.seedSnow(depth: 18)
            let start = Point(x, 193)
            expectTrue(world.beginDrag(at: start))
            let ball = world.balls.last!
            if let support {
                let offsetY = ball.position.y - start.y
                world.drag(to: Point(support.position.x, support.position.y - support.radius - ball.radius - offsetY))
            }
            world.endDrag()
            for _ in 0..<4 { world.update(delta: 1.0 / 60) }
        }
        makeBall(at: 350, support: nil)
        makeBall(at: 100, support: world.balls[0])
        makeBall(at: 150, support: world.balls[1])
        expectEqual(world.balls.count, 3)
        expectEqual(world.snowmanHeads.count, 1)
        expectEqual(world.snowmanHeads[0].id, world.balls[2].id)
    }

    func testClearRemovesPilesBallsAndCapture() {
        let world = world(); world.seedSnow()
        expectTrue(world.beginDrag(at: Point(150, 197)))
        world.clear()
        expectTrue(world.balls.isEmpty)
        expectNil(world.draggingID)
        expectEqual(world.surfaces.flatMap(\.depths).reduce(0, +), 0)
        expectFalse(world.hitTest(Point(150, 197)))
    }
}
