import Foundation
import SnowCore

final class SnowmanTests {
    private let frame = 1.0 / 60

    /// 1000×700 desktop: a low window (1), a tall one reaching the bottom of the screen (2)
    /// and a small low one (3). The ground's crest is at y = 698.
    private func world(seed: UInt64 = 42) -> SnowWorld {
        let world = SnowWorld(width: 1000, height: 700, seed: seed)
        world.setSurfaces(SurfaceResolver.resolve(windows: [
            WindowFrame(id: 1, rect: Rect(x: 60, y: 300, width: 400, height: 200)),
            WindowFrame(id: 2, rect: Rect(x: 620, y: 150, width: 200, height: 550)),
            WindowFrame(id: 3, rect: Rect(x: 870, y: 610, width: 120, height: 90))
        ], width: 1000, height: 700))
        world.seedSnow(depth: 12)
        world.setPointer(Point(-5000, -5000))
        return world
    }

    /// Steps until `done` holds (or `limit` seconds pass); returns whether it held.
    @discardableResult
    private func run(_ world: SnowWorld, _ limit: Double, until done: (() -> Bool)? = nil) -> Bool {
        var t = 0.0
        while t < limit {
            if let done, done() { return true }
            world.update(delta: frame); t += frame
        }
        return done?() ?? true
    }

    private func names(_ events: [SnowEvent]) -> [String] {
        events.map { "\($0)".components(separatedBy: "(").first ?? "" }
    }

    private func top(_ world: SnowWorld, _ id: UInt32, _ x: Double) -> Double {
        if id == 0 { return world.surfaces.first { $0.geometry.id == 0 }?.height(at: x) ?? world.height - 2 }
        return world.surfaces.first { $0.geometry.id == id }!.height(at: x)!
    }

    func testCompletedSnowmanComesAliveAndCanBeSwitchedOff() {
        let world = world()
        func makeBall(at x: Double, support: Snowball?) {
            world.seedSnow(depth: 18)
            let start = Point(x, 293)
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
        makeBall(at: 120, support: world.balls[0])
        makeBall(at: 180, support: world.balls[1])
        expectEqual(world.snowmanHeads.count, 1)
        expectTrue(world.snowmen.isEmpty)
        _ = world.drainEvents()
        run(world, 1.0)
        expectEqual(world.snowmen.count, 1)
        expectTrue(world.balls.isEmpty)
        expectTrue(world.snowmanHeads.isEmpty)
        let events = names(world.drainEvents())
        expectTrue(events.contains("snowmanAssembled"))
        expectTrue(events.contains("snowmanJumped"))
        run(world, 2) { world.snowmen[0].state.isGrounded && world.snowmen[0].state != .waving }
        let c = world.snowmen[0]
        expectEqual(c.surfaceID, 1)
        expectEqual(c.foot.y, top(world, 1, c.foot.x) + 1.5, accuracy: 0.6)
        let rig = c.rig()
        expectLess(rig.head.y, rig.middle.y); expectLess(rig.middle.y, rig.base.y)
        expectFalse(world.hitTest(rig.middle, tool: .mitten))
        expectTrue(world.hitTest(rig.middle, tool: .mitten, alternate: true))
        expectTrue(world.hitTest(rig.middle, tool: .finger))

        // Switched off: it turns back into a static three-ball snowman.
        world.configuration.livingSnowman = false
        world.update(delta: frame)
        expectTrue(world.snowmen.isEmpty)
        expectEqual(world.balls.count, 3)
        expectEqual(world.snowmanHeads.count, 1)
        run(world, 2)
        expectTrue(world.snowmen.isEmpty)
        // A completed stack never comes alive while the feature is off.
        expectEqual(world.snowmanHeads.count, 1)
    }

    func testClimbTargetSelection() {
        let world = world()
        // Between the tall window and the low one: a jump onto the low one is the cheapest way up.
        let a = world.spawnSnowman(at: Point(850, 698))
        let jump = world.climbPlan(forSnowman: a)
        expectEqual(jump?.mode, .jump)
        expectEqual(jump?.surfaceID, 3)
        expectEqual(jump?.side, -1)
        // Left of the tall window: far too high to jump, but its side edge reaches the ground.
        let b = world.spawnSnowman(at: Point(560, 698))
        let climb = world.climbPlan(forSnowman: b)
        expectEqual(climb?.mode, .climb)
        expectEqual(climb?.surfaceID, 2)
        expectEqual(climb?.side, -1)
        expectLess(climb!.approachX, 620)
        // On the low window: the tall window is out of reach of its drift and too high to jump.
        let c = world.spawnSnowman(at: Point(300, 300))
        expectEqual(world.snowmen.first { $0.id == c }?.surfaceID, 1)
        expectNil(world.climbPlan(forSnowman: c))
    }

    func testJumpLandsOnHigherWindow() {
        let world = world()
        world.spawnSnowman(at: Point(850, 698))
        world.snowmanPerform(.climbOrJump)
        expectTrue(run(world, 4) { world.snowmen[0].state == .windup })
        expectTrue(run(world, 2) { world.snowmen[0].state == .jumping })
        expectTrue(names(world.drainEvents()).contains("snowmanJumped"))
        expectTrue(run(world, 3) { world.snowmen[0].surfaceID == 3 })
        let c = world.snowmen[0]
        expectTrue(c.state.isGrounded)
        // (Landing presses footprints, so the crest may have dropped a little since.)
        expectEqual(c.foot.y, top(world, 3, c.foot.x) + 1.5, accuracy: 1.6)
        expectFalse(names(world.drainEvents()).contains("snowmanShattered"))
    }

    func testClimbsWindowSideOntoTop() {
        let world = world()
        world.spawnSnowman(at: Point(560, 698))
        world.snowmanPerform(.climbOrJump)
        expectTrue(run(world, 4) { world.snowmen[0].state == .climbing })
        run(world, 3)
        var c = world.snowmen[0]
        expectEqual(c.state, .climbing)
        // Hugs the outside of the left edge while going up.
        expectLess(c.foot.x, 620); expectGreater(c.foot.x, 600)
        expectLess(c.foot.y, 650)
        expectTrue(run(world, 40) { world.snowmen[0].surfaceID == 2 })
        c = world.snowmen[0]
        expectTrue(c.state.isGrounded)
        expectGreater(c.foot.x, 620); expectLess(c.foot.y, 155)
        expectFalse(names(world.drainEvents()).contains("snowmanShattered"))
    }

    func testHighFallShattersAndReassembles() {
        let world = world()
        world.spawnSnowman(at: Point(400, 300))
        world.snowmanPerform(.walkOffEdge(direction: 1))
        expectTrue(run(world, 6) { world.snowmen[0].state == .teetering })
        expectTrue(run(world, 3) { world.snowmen[0].state == .falling })
        expectTrue(run(world, 3) { world.snowmen[0].state == .shattered })
        var c = world.snowmen[0]
        expectEqual(c.pieces.count, SnowmanPieceKind.allCases.count)
        expectFalse(c.hatOn)
        expectTrue(names(world.drainEvents()).contains("snowmanShattered"))
        expectFalse(world.hitTest(c.pieces[0].position, tool: .mitten))
        // The pieces fly apart, then settle.
        run(world, 0.4)
        c = world.snowmen[0]
        let spread = c.pieces.map(\.position.x).max()! - c.pieces.map(\.position.x).min()!
        expectGreater(spread, 40)
        expectTrue(run(world, 6) { world.snowmen[0].state == .assembling })
        expectTrue(run(world, 3) { world.snowmen[0].state == .idle })
        c = world.snowmen[0]
        expectTrue(c.pieces.isEmpty)
        expectTrue(c.hatOn)
        expectEqual(c.surfaceID, 0)
        expectEqual(c.foot.y, top(world, 0, c.foot.x) + 1.5, accuracy: 1)
        expectEqual(c.baseRadius, 17, accuracy: 0.001)
        expectTrue(names(world.drainEvents()).contains("snowmanAssembled"))
    }

    func testShortFallLandsOnFeet() {
        let world = world()
        world.spawnSnowman(at: Point(940, 610))
        expectEqual(world.snowmen[0].surfaceID, 3)
        world.snowmanPerform(.walkOffEdge(direction: -1))
        expectTrue(run(world, 6) { world.snowmen[0].state == .falling })
        expectTrue(run(world, 3) { world.snowmen[0].state.isGrounded })
        expectEqual(world.snowmen[0].surfaceID, 0)
        expectFalse(names(world.drainEvents()).contains("snowmanShattered"))
    }

    func testSoftDropLandsAndHardThrowShatters() {
        let world = world()
        world.spawnSnowman(at: Point(250, 300))
        var t = 0.0
        var grip = world.snowmen[0].rig().middle
        expectTrue(world.grabSnowman(at: grip, time: t))
        expectTrue(world.holdingSnowman)
        expectTrue(world.hitTest(Point(5, 5), tool: .mitten))   // the mouse stays captured while carrying it
        // Carried slowly 240 pt up, held still, let go: lands on its feet despite the height.
        for k in 1...60 { t += frame; world.dragSnowman(to: Point(grip.x, grip.y - Double(k) * 4), time: t) }
        world.update(delta: frame)
        world.releaseSnowman(time: t + 0.5)
        expectFalse(world.holdingSnowman)
        expectEqual(world.snowmen[0].state, .falling)
        expectTrue(run(world, 3) { world.snowmen[0].state.isGrounded })
        expectEqual(world.snowmen[0].surfaceID, 1)
        expectFalse(names(world.drainEvents()).contains("snowmanShattered"))
        // Lifted, then flung down hard into the drift: it smashes.
        run(world, 1.5) { world.snowmen[0].state == .idle }
        world.snowmanPerform(.idle(duration: 30))
        grip = world.snowmen[0].rig().middle
        expectTrue(world.grabSnowman(at: grip, time: t))
        for k in 1...30 { t += frame; world.dragSnowman(to: Point(grip.x, grip.y - Double(k) * 6), time: t) }
        for k in 1...4 { t += frame; world.dragSnowman(to: Point(grip.x, grip.y - 180 + Double(k) * 40), time: t) }
        world.releaseSnowman(time: t)
        expectTrue(run(world, 1) { world.snowmen[0].state == .shattered })
        expectTrue(names(world.drainEvents()).contains("snowmanShattered"))
    }

    func testThrowIntoWindowSideShatters() {
        let world = world()
        world.spawnSnowman(at: Point(380, 698))
        var t = 0.0
        let grip = world.snowmen[0].rig().middle
        expectTrue(world.grabSnowman(at: grip, time: t))
        for k in 1...5 { t += frame; world.dragSnowman(to: Point(grip.x + Double(k) * 30, grip.y - Double(k) * 4), time: t) }
        world.releaseSnowman(time: t)
        expectTrue(run(world, 1) { world.snowmen[0].state == .shattered })
        // It broke against the tall window's left side, not past it.
        expectLess(world.snowmen[0].pieces.first { $0.kind == .base }!.position.x, 640)
    }

    func testClickMakesHappyHop() {
        let world = world()
        world.spawnSnowman(at: Point(250, 300))
        world.snowmanPerform(.idle(duration: 30))
        let grip = world.snowmen[0].rig().middle
        expectTrue(world.grabSnowman(at: grip, time: 1))
        world.dragSnowman(to: Point(grip.x + 1, grip.y), time: 1.05)
        world.releaseSnowman(time: 1.1)
        expectEqual(world.snowmen[0].state, .jumping)
        expectTrue(names(world.drainEvents()).contains("snowmanJumped"))
        expectTrue(run(world, 1.5) { world.snowmen[0].state == .waving })
        expectEqual(world.snowmen[0].surfaceID, 1)
        expectEqual(world.snowmen[0].foot.x, 250, accuracy: 0.5)
    }

    func testShakeKnocksSnowmanOff() {
        let world = world()
        world.spawnSnowman(at: Point(250, 300))
        world.snowmanPerform(.idle(duration: 30))
        let base = world.surfaces.map(\.geometry)
        var knocked = false
        for k in 0..<30 {
            world.setSurfaces(base.map { g in
                var g = g
                if g.id == 1 { g.x += sin(Double(k) / 60 * 2 * .pi * 4.5) * 70 }
                return g
            })
            world.update(delta: frame)
            if world.snowmen[0].state == .falling { knocked = true }
        }
        expectTrue(knocked)
        expectTrue(run(world, 3) { world.snowmen[0].surfaceID == 0 || world.snowmen[0].state == .shattered })
    }

    func testRidesMovingWindow() {
        let world = world()
        world.spawnSnowman(at: Point(250, 300))
        world.snowmanPerform(.idle(duration: 30))
        let before = world.snowmen[0].foot
        world.setSurfaces(world.surfaces.map { g in
            var g = g.geometry
            if g.id == 1 { g.x += 30; g.y += 12 }
            return g
        })
        world.update(delta: frame)
        expectEqual(world.snowmen[0].foot.x, before.x + 30, accuracy: 0.01)
        expectEqual(world.snowmen[0].foot.y, before.y + 12, accuracy: 0.7)
        expectEqual(world.snowmen[0].surfaceID, 1)
    }

    func testAutonomousLifeStaysOnSurfaces() {
        let world = world()
        world.spawnSnowman(at: Point(250, 300))
        var visited = Set<String>()
        var sane = true
        var groundedOK = true
        var pressed = false
        for k in 0..<(150 * 60) {
            if k % 240 == 0 { world.setPointer(Point(Double((k * 37) % 1000), Double((k * 53) % 700))) }
            world.update(delta: frame)
            let c = world.snowmen[0]
            visited.insert(c.state.rawValue)
            if !c.foot.x.isFinite || !c.foot.y.isFinite || c.foot.x < 0 || c.foot.x > 1000 || c.foot.y > 702 { sane = false }
            // Feet follow the crest (footprints pressed this frame are picked up on the next one).
            if c.state.isGrounded, let id = c.surfaceID {
                if abs(c.foot.y - (top(world, id, c.foot.x) + 1.5)) > 2.5 { groundedOK = false }
            }
            for piece in c.pieces where !piece.position.x.isFinite || !piece.position.y.isFinite { sane = false }
            if k % 60 == 0, world.surfaces.contains(where: { $0.packed.contains { $0 > 0.3 } }) { pressed = true }
        }
        expectTrue(sane)
        expectTrue(groundedOK)
        expectTrue(visited.contains("walking"))
        expectTrue(visited.contains("idle"))
        expectGreater(visited.count, 4)
        // Footprints: pressed snow where it walked.
        expectTrue(pressed)
    }

    func testBrushEmitsScrapeEvents() {
        let world = world()
        _ = world.drainEvents()
        world.brush(at: Point(200, 296), tool: .shovel, velocity: Point(400, 0))
        let scrapes = world.drainEvents().compactMap { event -> Double? in
            if case let .scraped(_, amount) = event { return amount }
            return nil
        }
        expectEqual(scrapes.count, 1)
        expectGreater(scrapes.first ?? 0, 1.5); expectAtMost(scrapes.first ?? 99, 40)
        // Empty air scrapes nothing.
        world.brush(at: Point(200, 100), tool: .mitten)
        expectTrue(world.drainEvents().isEmpty)
    }
}
