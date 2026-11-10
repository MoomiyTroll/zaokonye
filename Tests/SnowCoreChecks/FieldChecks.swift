import Foundation
import SnowCore

/// GPU snowfall model (stateless fields), analytic accumulation and the desktop safety limits.
final class FieldTests {
    private let frame = 1.0 / 60

    func testFieldDensityScalesWithModeAndArea() {
        let small = SnowWorld(width: 1440, height: 900), large = SnowWorld(width: 2880, height: 1800)
        func total(_ world: SnowWorld, _ snowfall: Snowfall) -> Int {
            world.configuration.snowfall = snowfall
            return world.snowFields.reduce(0) { $0 + $1.count }
        }
        let light = total(small, .light), steady = total(small, .steady), blizzard = total(small, .blizzard)
        expectGreater(steady, light * 2)
        expectGreater(blizzard, steady * 3 / 2)
        expectEqual(Double(total(large, .steady)), Double(steady) * 4, accuracy: 4)
        small.configuration.quality = 0.55
        expectLess(total(small, .steady), steady * 6 / 10)
        // One far field behind the drifts, one near field in front.
        small.configuration.quality = 1
        let fields = small.snowFields
        expectEqual(fields.count, 2)
        expectLess(fields[0].depthHigh, fields[1].depthHigh + 0.0001)
    }

    func testFlakesMoveContinuouslyAndWrapWithoutJumps() {
        let world = SnowWorld(width: 800, height: 600)
        world.configuration.snowfall = .blizzard
        world.configuration.wind = Point(0.6, 0)
        guard let field = world.snowFields.first else { expectTrue(false); return }
        // Run long enough that every clock wraps at least once (fall period 512 s at rate ≥ 1.9).
        var previous = (0..<64).map { field.flake($0, state: world.field, width: 800, height: 600) }
        var maxStep = 0.0
        for _ in 0..<(300 * 60) {
            world.update(delta: frame)
            let next = (0..<64).map { field.flake($0, state: world.field, width: 800, height: 600) }
            for (a, b) in zip(previous, next) {
                var dx = abs(b.position.x - a.position.x), dy = abs(b.position.y - a.position.y)
                // Wrapping around the screen edges is the only allowed jump.
                if dx > 400 { dx = abs(dx - (800 + 2 * SnowField.margin)) }
                if dy > 300 { dy = abs(dy - (600 + 2 * SnowField.margin)) }
                maxStep = max(maxStep, hypot(dx, dy))
            }
            previous = next
        }
        expectLess(maxStep, 12)
        expectLess(world.field.fall, SnowField.fallPeriod)
        expectLess(world.field.time, SnowField.timePeriod)
        // Gusts push blizzard snow sideways.
        expectGreater(world.effectiveWind.x, world.configuration.wind.x)
    }

    func testAnalyticAccumulationRespectsCoverAndShelter() {
        let world = SnowWorld(width: 800, height: 600, seed: 9)
        // Window 1 high on the left; window 2 lower and wider, partly under window 1; window 3 in front of 2's
        // right end, covering its top edge there.
        world.setSurfaces(SurfaceResolver.resolve(windows: [
            WindowFrame(id: 3, rect: Rect(x: 600, y: 330, width: 150, height: 120)),
            WindowFrame(id: 1, rect: Rect(x: 60, y: 150, width: 300, height: 100)),
            WindowFrame(id: 2, rect: Rect(x: 40, y: 350, width: 700, height: 200))
        ], width: 800, height: 600))
        for _ in 0..<(40 * 60) { world.update(delta: frame) }
        let lower = world.surfaces.first { $0.geometry.id == 2 }!
        func depth(_ x: Double) -> Double {
            let i = lower.geometry.bin(at: x)!
            return lower.geometry.exposed[i] ? lower.depths[i] : -1
        }
        let open = depth(500), sheltered = depth(200), covered = depth(680)
        expectGreater(open, 2)
        expectLess(sheltered, open * 0.5)
        expectEqual(covered, -1)
        let coveredIndex = lower.geometry.bin(at: 680)!
        expectEqual(lower.depths[coveredIndex], 0)
        // The upper window is open sky and fills up too.
        expectGreater(world.surfaces.first { $0.geometry.id == 1 }!.depths.reduce(0, +) / 75, 2)
    }

    func testDriftsStopChangingOnceFull() {
        let world = SnowWorld(width: 800, height: 600, seed: 5)
        world.configuration.melting = false
        world.setSurfaces(SurfaceResolver.resolve(windows: [WindowFrame(id: 1, rect: Rect(x: 40, y: 200, width: 700, height: 200))],
                                                  width: 800, height: 600))
        world.seedSnow(depth: 40)
        world.configuration.accumulation = true
        world.configuration.snowfall = .light
        // Without the simulated flakes landing (none spawned in this short window) a full, settled drift is static.
        for _ in 0..<(20 * 60) { world.update(delta: frame) }
        let before = world.surfaces.map(\.depths)
        var changedFrames = 0
        for _ in 0..<60 {
            let a = world.surfaces.map(\.depths)
            world.update(delta: frame)
            if world.surfaces.map(\.depths) != a { changedFrames += 1 }
        }
        // Landing flakes still add an odd bump; batched growth and settling must not touch it every frame.
        expectLess(changedFrames, 30)
        expectEqual(before.count, world.surfaces.count)
    }

    func testMenuBarInsetCapsDriftsAndClicks() {
        let world = SnowWorld(width: 800, height: 600)
        world.topInset = 30
        world.setSurfaces([SurfaceGeometry(id: 1, x: 0, y: 40, width: 800), SurfaceGeometry(id: 0, x: 0, y: 598, width: 800)])
        world.seedSnow(depth: 20)
        for _ in 0..<(10 * 60) { world.update(delta: frame) }
        let top = world.surfaces.first { $0.geometry.id == 1 }!
        expectAtMost(top.depths.max()!, 8.0001)
        expectFalse(world.hitTest(Point(400, 20), tool: .snowball))
    }

    func testDriftComesBackWithItsWindow() {
        let world = SnowWorld(width: 800, height: 600)
        let window = SurfaceGeometry(id: 7, x: 100, y: 300, width: 400)
        world.setSurfaces([window])
        world.seedSnow(depth: 14)
        let before = world.surfaces[0].depths.reduce(0, +)
        world.setSurfaces([])                     // another Space
        for _ in 0..<60 { world.update(delta: frame) }
        world.setSurfaces([window])               // back
        expectEqual(world.surfaces[0].depths.reduce(0, +), before, accuracy: before * 0.05)
    }

    func testNoIciclesOnTheDock() {
        let world = SnowWorld(width: 800, height: 600)
        world.setSurfaces([SurfaceGeometry(id: 9, x: 100, y: 520, width: 600)])
        world.icicleFreeSurfaceIDs = [9]
        world.seedSnow(depth: 16)
        world.icicleTimeScale = 600
        for _ in 0..<600 { world.update(delta: frame) }
        expectTrue(world.icicles.isEmpty)
    }

    func testSnowmanStaysUnderTheCeiling() {
        let world = SnowWorld(width: 1000, height: 700, seed: 3)
        world.setSurfaces(SurfaceResolver.resolve(windows: [
            WindowFrame(id: 1, rect: Rect(x: 60, y: 140, width: 400, height: 200)),
            WindowFrame(id: 2, rect: Rect(x: 520, y: 450, width: 400, height: 200))
        ], width: 1000, height: 700))
        world.seedSnow(depth: 12)
        world.setPointer(Point(-5000, -5000))
        world.characterCeiling = 120
        world.spawnSnowman(at: Point(250, 140))
        var left = false
        for _ in 0..<(20 * 60) {
            world.update(delta: frame)
            if let c = world.snowmen.first, c.state.isGrounded, c.surfaceID != 1 { left = true; break }
        }
        expectTrue(left)
        // It lands on its feet instead of shattering, and never climbs back up.
        expectFalse(world.snowmen.first?.state.isBroken ?? true)
        for _ in 0..<(30 * 60) { world.update(delta: frame) }
        if let c = world.snowmen.first, c.state.isGrounded { expectTrue(c.surfaceID != 1) }
        // Carrying it up stops below the ceiling.
        if let c = world.snowmen.first, world.grabSnowman(at: c.rig().middle) {
            world.dragSnowman(to: Point(c.foot.x, 10))
            expectGreater(world.snowmen[0].foot.y - world.snowmen[0].height, 119.9)
            world.releaseSnowman()
        }
    }
}

/// A display-sized system overlay above normal windows (screenshot UI at layer 24) must not hide windows.
func testSystemOverlayDoesNotHideWindows() {
    let display = Rect(x: 0, y: 0, width: 1710, height: 1112)
    let candidates = [
        WindowCandidate(id: 1, processID: 10, rect: display, layer: 24),
        WindowCandidate(id: 2, processID: 11, rect: Rect(x: 239, y: 243, width: 920, height: 670), layer: 0),
        WindowCandidate(id: 3, processID: 12, rect: display, layer: 0)
    ]
    let selected = WindowSelection.select(candidates, ownPID: 99, displays: [display]).map(\.id)
    expectFalse(selected.contains(1))
    expectTrue(selected.contains(2))
    expectTrue(selected.contains(3))
}

/// A hard snowball breaks the snowman; a soft one only makes him hop.
func testSnowballHitsSnowman() {
    func scene() -> SnowWorld {
        let world = SnowWorld(width: 1200, height: 800, seed: 11)
        world.setSurfaces(SurfaceResolver.resolve(windows: [WindowFrame(id: 1, rect: Rect(x: 200, y: 400, width: 700, height: 300))],
                                                  width: 1200, height: 800))
        world.seedSnow(depth: 12)
        world.spawnSnowman(at: Point(600, 400))
        for _ in 0..<30 { world.update(delta: 1.0 / 60) }
        return world
    }
    let hard = scene()
    guard let foot = hard.snowmen.first?.foot else { expectTrue(false); return }
    hard.throwSnowball(from: Point(foot.x - 260, foot.y - 30), velocity: Point(2400, -120), radius: 9)
    var broke = false
    for _ in 0..<60 { hard.update(delta: 1.0 / 60); if hard.snowmen.first?.state.isBroken == true { broke = true } }
    expectTrue(broke)

    let soft = scene()
    soft.throwSnowball(from: Point(foot.x - 120, foot.y - 25), velocity: Point(420, -60), radius: 8)
    var softBroke = false
    for _ in 0..<60 { soft.update(delta: 1.0 / 60); if soft.snowmen.first?.state.isBroken == true { softBroke = true } }
    expectFalse(softBroke)
    expectEqual(soft.snowmen.count, 1)
}
