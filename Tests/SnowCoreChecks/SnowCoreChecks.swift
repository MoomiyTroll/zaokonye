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

final class WinterTests {
    private let frame = 1.0 / 60

    private func world(seed: UInt64 = 42) -> SnowWorld {
        let world = SnowWorld(width: 800, height: 600, seed: seed)
        world.setSurfaces(SurfaceResolver.resolve(windows: [
            WindowFrame(id: 1, rect: Rect(x: 40, y: 200, width: 700, height: 200))
        ], width: 800, height: 600))
        world.configuration.snowfall = .light
        return world
    }

    private func total(_ world: SnowWorld, _ id: UInt32 = 1) -> Double {
        world.surfaces.first { $0.geometry.id == id }?.depths.reduce(0, +) ?? 0
    }

    private func move(_ world: SnowWorld, id: UInt32 = 1, to x: Double) {
        world.setSurfaces(world.surfaces.map { surface in
            var g = surface.geometry
            if g.id == id { g.x = x }
            return g
        })
    }

    func testShakingThrowsDriftOffAndTopplesBalls() {
        let world = world(); world.seedSnow(depth: 16)
        expectTrue(world.beginDrag(at: Point(300, 193)))
        world.endDrag()
        for _ in 0..<5 { world.update(delta: frame) }
        expectEqual(world.balls.first?.surfaceID, 1)
        let before = total(world)
        for k in 0..<30 {
            move(world, to: 40 + sin(Double(k) / 60 * 2 * .pi * 4.5) * 70)
            world.update(delta: frame)
        }
        expectLess(total(world), before * 0.4)
        expectGreater(world.chunks.count, 3)
        for _ in 0..<90 { world.update(delta: frame) }
        // The ball fell off in front of the window instead of riding it.
        expectGreater(world.balls.first?.position.y ?? 0, 210)
    }

    func testSteadyDragShiftsSnowToTrailingEdgeAndSpills() {
        func centroid(_ world: SnowWorld) -> Double {
            let s = world.surfaces.first { $0.geometry.id == 1 }!
            let mass = s.depths.reduce(0, +)
            return s.depths.enumerated().reduce(0) { $0 + Double($1.offset) * $1.element } / max(mass, 0.001)
        }
        let slow = world(), fast = world()
        slow.seedSnow(depth: 16); fast.seedSnow(depth: 16)
        slow.configuration.accumulation = false; fast.configuration.accumulation = false
        let c0 = centroid(fast), v0 = total(fast)
        var x = 40.0
        for _ in 0..<60 {
            // 900 pt/s to the right; the slow window creeps at 30 pt/s.
            x += 15
            move(fast, to: x); fast.update(delta: frame)
            move(slow, to: 40 + Double(slow.elapsed) * 30); slow.update(delta: frame)
        }
        expectLess(centroid(fast), c0 - 1)            // snow lags towards the left (trailing) edge
        expectLess(total(fast), v0)                   // some spilled off the trailing end
        expectGreater(fast.chunks.count + fast.particles.filter(\.debris).count, 0)
        expectEqual(slow.chunks.count, 0)
        expectEqual(total(slow), v0, accuracy: v0 * 0.02)
    }

    func testIciclesGrowUnderOldDriftsAndBreak() {
        let world = world(); world.seedSnow(depth: 16)
        world.icicleTimeScale = 600
        for _ in 0..<600 { world.update(delta: frame) }
        let top = world.icicles.filter { !$0.onBottom }
        expectGreater(top.count, 0)
        expectAtMost(top.count, 6)
        expectTrue(top.allSatisfy { $0.length <= 28.01 && $0.targetLength >= 4 && $0.surfaceID == 1 })
        // Eaves icicles hang from the bottom edge of the same window.
        expectTrue(world.icicles.filter(\.onBottom).allSatisfy { $0.surfaceID == 1 && $0.length <= 31.01 })
        guard let icicle = top.max(by: { $0.length < $1.length }) else { return }
        let x = 40 + icicle.fraction * 700
        let onIcicle = Point(x, 200 + min(4, icicle.length / 2))
        // The mitten passes clicks through icicles unless ⌥ is held; the snowball tool takes them.
        expectFalse(world.hitTest(onIcicle, tool: .mitten))
        expectTrue(world.hitTest(onIcicle, tool: .mitten, alternate: true))
        expectTrue(world.hitTest(onIcicle, tool: .snowball))
        expectFalse(world.hitTest(Point(x + 30, 260), tool: .mitten, alternate: true))
        let count = world.icicles.count
        expectTrue(world.breakIcicle(at: onIcicle))
        expectEqual(world.icicles.count, count - 1)
        expectEqual(world.fallingIcicles.count, 1)
        var shattered = false
        for _ in 0..<240 {
            world.update(delta: frame)
            if !world.shards.isEmpty { shattered = true }
        }
        expectTrue(shattered)
        expectTrue(world.fallingIcicles.isEmpty)
        // Clearing the drift drops the rest; switching icicles off removes new growth entirely.
        world.brush(at: Point(x, 194), tool: .shovel)
        world.icicleTimeScale = 1
        world.configuration.icicles = false
        world.update(delta: frame)
        expectTrue(world.icicles.isEmpty)
    }

    func testActiveWindowThawsAndDrips() {
        let world = SnowWorld(width: 800, height: 600, seed: 3)
        world.setSurfaces(SurfaceResolver.resolve(windows: [
            WindowFrame(id: 1, rect: Rect(x: 40, y: 100, width: 300, height: 200)),
            WindowFrame(id: 2, rect: Rect(x: 420, y: 100, width: 300, height: 200))
        ], width: 800, height: 600))
        world.configuration.accumulation = false
        world.seedSnow(depth: 12)
        let a0 = total(world, 1), b0 = total(world, 2)
        let bins = Double(world.surfaces.first { $0.geometry.id == 1 }!.depths.count)
        world.activeSurfaceID = 1
        var sawDrop = false
        for _ in 0..<(40 * 60) {
            world.update(delta: frame)
            if !world.drops.isEmpty { sawDrop = true }
        }
        // Window 2 is the control: same settling, no thaw.
        let thawed = (a0 - total(world, 1)) - (b0 - total(world, 2))
        expectEqual(thawed / bins, 1, accuracy: 0.15)
        expectTrue(sawDrop)
        world.configuration.melting = false
        let a1 = total(world, 1), b1 = total(world, 2)
        for _ in 0..<600 { world.update(delta: frame) }
        expectEqual(a1 - total(world, 1), b1 - total(world, 2), accuracy: 0.5)
    }

    func testFlickThrowsBallThatSplatsOnWindowFace() {
        let world = SnowWorld(width: 800, height: 600, seed: 9)
        world.setSurfaces(SurfaceResolver.resolve(windows: [
            WindowFrame(id: 1, rect: Rect(x: 40, y: 200, width: 700, height: 350))
        ], width: 800, height: 600))
        world.seedSnow(depth: 16)
        expectTrue(world.beginDrag(at: Point(200, 193), time: 10))
        // Lift it onto the window face, then flick right and slightly up at ~850 pt/s.
        world.drag(to: Point(200, 260), time: 10.2)
        for k in 1...5 { world.drag(to: Point(200 + Double(k) * 8, 260 - Double(k) * 3), time: 10.2 + Double(k) * 0.01) }
        world.endDrag(time: 10.255)
        expectTrue(world.balls.first?.thrown ?? false)
        for _ in 0..<60 { world.update(delta: frame) }
        expectTrue(world.balls.isEmpty)
        expectEqual(world.splats.count, 1)
        guard let splat = world.splats.first else { return }
        expectEqual(splat.surfaceID, 1)
        // The decal rides with its window.
        move(world, to: 140)
        world.update(delta: frame)
        expectEqual(world.splats[0].offset.x, splat.offset.x)
        for _ in 0..<(11 * 60) { world.update(delta: frame) }
        expectTrue(world.splats.isEmpty)
        // A slow release only drops the ball.
        world.seedSnow(depth: 16)
        expectTrue(world.beginDrag(at: Point(400, 193), time: 30))
        world.drag(to: Point(400, 140), time: 30.5)
        world.drag(to: Point(402, 140), time: 30.6)
        world.endDrag(time: 30.62)
        expectFalse(world.balls.last?.thrown ?? true)
    }

    func testFingerCarvesLastingGrooveOnlyWhilePressed() {
        let world = world(); world.seedSnow(depth: 16)
        world.configuration.accumulation = false
        let before = world.surfaces[0].depths
        world.brush(at: Point(300, 190), tool: .finger, velocity: Point(400, 0))
        expectEqual(world.surfaces[0].depths, before)
        expectTrue(world.hitTest(Point(300, 192), tool: .finger))
        expectFalse(world.hitTest(Point(300, 192), tool: .mitten))
        expectTrue(world.beginCarve(at: Point(300, 196)))
        world.carve(to: Point(300, 197))
        world.endCarve()
        let s = world.surfaces[0]
        let center = s.geometry.bin(at: 300)!
        expectLess(s.depths[center], 2)
        expectGreater(s.depths[center + 2], before[center + 2])   // wall
        for _ in 0..<300 { world.update(delta: frame) }
        expectLess(world.surfaces[0].depths[center], 3)          // still a groove after 5 s
        expectFalse(world.beginCarve(at: Point(300, 100)))
    }

    func testFrostCreepsWhenIdleMeltsAndRecedes() {
        let world = world()
        world.update(delta: frame)
        expectEqual(world.frostLevel, 0)
        world.setInputIdle(seconds: 200, sinceKeyOrClick: 200)
        for _ in 0..<(30 * 60) { world.update(delta: frame) }
        expectEqual(world.frostLevel, 0.5, accuracy: 0.02)
        expectGreater(world.frostSegments.count, 200)
        let reachX = 800 * FrostPattern.reach, reachY = 600 * FrostPattern.reach
        expectTrue(world.frostSegments.allSatisfy { s in
            let dx = min(s.b.x, 800 - s.b.x), dy = min(s.b.y, 600 - s.b.y)
            return pow(dx / reachX, 2) + pow(dy / reachY, 2) <= 1.0001
        })
        world.setPointer(Point(60, 60)); world.setPointer(Point(70, 64))
        expectGreater(world.frostClearance(at: Point(70, 64)), 0.9)
        expectLess(world.frostClearance(at: Point(300, 300)), 0.01)
        world.setInputIdle(seconds: 0.1, sinceKeyOrClick: 0.1)
        for _ in 0..<60 { world.update(delta: frame) }
        expectGreater(world.frostLevel, 0)                        // recedes over ~3 s from full
        for _ in 0..<60 { world.update(delta: frame) }
        expectEqual(world.frostLevel, 0)
        world.setInputIdle(seconds: 500, sinceKeyOrClick: 500)
        world.configuration.frost = false
        for _ in 0..<120 { world.update(delta: frame) }
        expectEqual(world.frostLevel, 0)
    }

    func testSnowmanBlinksAndFacesCursor() {
        let world = world()
        // The static (non-living) snowman: blinks in place and turns its head after the cursor.
        world.configuration.livingSnowman = false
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
            for _ in 0..<4 { world.update(delta: frame) }
        }
        makeBall(at: 350, support: nil)
        makeBall(at: 100, support: world.balls[0])
        makeBall(at: 150, support: world.balls[1])
        guard let head = world.snowmanHeads.first else { expectTrue(false); return }
        var closed = 0, samples = 0
        for _ in 0..<(12 * 60) {
            world.update(delta: frame)
            samples += 1
            if world.blink(for: world.snowmanHeads[0]) > 0.5 { closed += 1 }
        }
        expectGreater(closed, 0)
        expectLess(Double(closed) / Double(samples), 0.08)
        world.setPointer(Point(head.position.x - 200, head.position.y))
        for _ in 0..<60 { world.update(delta: frame) }
        expectLess(world.snowmanHeads[0].facing, -0.9)
        expectLess(world.gaze(for: world.snowmanHeads[0]).x, -0.5)
        world.setPointer(Point(head.position.x + 200, head.position.y))
        for _ in 0..<60 { world.update(delta: frame) }
        expectGreater(world.snowmanHeads[0].facing, 0.9)
    }
}
