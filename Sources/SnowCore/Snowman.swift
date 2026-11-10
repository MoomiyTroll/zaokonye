import Foundation

// The living snowman: a finished three-ball snowman turns into a small character that breathes,
// looks at the cursor, hops along drifts, climbs onto windows, falls off them, shatters on hard
// landings and rolls back together. Gated by `SnowConfiguration.livingSnowman`.

public enum SnowmanState: String, Sendable, CaseIterable {
    case idle, walking, windup, jumping, climbing, teetering, falling, held, shattered, assembling, sitting, waving, sneezing
    /// Standing on a drift (its feet follow the crest).
    public var isGrounded: Bool {
        switch self {
        case .idle, .walking, .windup, .teetering, .sitting, .waving, .sneezing: return true
        default: return false
        }
    }
    public var isAirborne: Bool { self == .jumping || self == .falling }
    /// In pieces: drawn from `SnowmanCharacter.pieces` instead of the rig.
    public var isBroken: Bool { self == .shattered || self == .assembling }
}

public enum SnowmanPieceKind: Int, Sendable, CaseIterable {
    case base, middle, head, leftArm, rightArm, scarf, carrot, hat
    public var isBall: Bool { rawValue <= 2 }
}

/// A flying or resting part of a shattered snowman. Props (arms, carrot, scarf) are centred on
/// `position` and point along `angle`; the hat's `position` is the middle of its lower rim.
public struct SnowmanPiece: Sendable {
    public var kind: SnowmanPieceKind
    public var position: Point
    public var velocity: Point
    public var angle: Double
    public var spin: Double
    /// Radius for the three balls; length (arms, carrot, scarf) or head radius (hat) for props.
    public var size: Double
    /// The drift it rests on, once it stopped bouncing.
    public internal(set) var surfaceID: UInt32?
    var start = Point()
    var startAngle = 0.0
    var startSize = 0.0
    var extent: Double {
        switch kind {
        case .base, .middle, .head: return size
        case .hat: return size * 0.2
        default: return 1.6
        }
    }
    var resting: Bool { surfaceID != nil && abs(velocity.x) < 4 }
}

public struct SnowmanClimbPlan: Sendable, Equatable {
    public enum Mode: Sendable, Equatable { case jump, climb }
    public var surfaceID: UInt32
    public var mode: Mode
    /// −1: the target window's left edge, 1: its right edge.
    public var side: Double
    /// Where the snowman stands before the jump or the climb.
    public var approachX: Double
}

/// Scripted actions for demos and checks; the snowman also chooses them on its own.
public enum SnowmanAction: Sendable {
    case idle(duration: Double)
    case walk(toX: Double)
    case walkOffEdge(direction: Double)
    /// Best jump or climb onto a higher window, when one is in reach.
    case climbOrJump
    case hop
    case wave
    case sit
    case sneeze
    case shatter(velocity: Point)
    case knockOff(velocity: Point)
}

struct SnowmanSample: Sendable {
    var point: Point
    var time: Double
}

/// World-space pose of an assembled snowman, shared by the renderer, hit testing and checks.
public struct SnowmanRig: Sendable {
    public var foot: Point
    public var base: Point
    public var middle: Point
    public var head: Point
    public var baseRadius: Double
    public var middleRadius: Double
    public var headRadius: Double
    /// (horizontal, vertical) scale of each ball: squash and stretch.
    public var baseScale: Point
    public var middleScale: Point
    public var headScale: Point
    public var leftShoulder: Point
    public var leftHand: Point
    public var rightShoulder: Point
    public var rightHand: Point
    /// Middle of the hat's lower rim.
    public var hatAnchor: Point
    /// Body lean in radians (positive leans right); the head adds `headTilt`.
    public var tilt: Double
    public var headTilt: Double
    public var top: Double { head.y - headRadius * headScale.y - headRadius * 0.5 }
    public var height: Double { foot.y - top }
}

public struct SnowmanCharacter: Sendable {
    public let id: UInt64
    public internal(set) var state: SnowmanState = .idle
    public internal(set) var stateTime = 0.0
    /// Bottom centre of the base ball, pressed slightly into the drift.
    public internal(set) var foot: Point
    public internal(set) var velocity = Point()
    public internal(set) var baseRadius: Double
    public internal(set) var middleRadius: Double
    public internal(set) var headRadius: Double
    public internal(set) var surfaceID: UInt32?
    /// Body heading −1 (left) … 1 (right), eased.
    public internal(set) var facing = 1.0
    /// Head and carrot direction −1 … 1, eased.
    public internal(set) var look = 1.0
    /// 0 … 1: chin up, eyes on a snowflake.
    public internal(set) var lookUp = 0.0
    /// Positive squashes, negative stretches.
    public internal(set) var squash = 0.0
    /// Lean in radians, positive to the right.
    public internal(set) var lean = 0.0
    /// Hop height above the foot while walking.
    public internal(set) var lift = 0.0
    /// Advances by 1 per walking hop (or per climbing grip).
    public internal(set) var walkPhase = 0.0
    public internal(set) var hatOn = true
    public internal(set) var pieces: [SnowmanPiece] = []
    public internal(set) var plan: SnowmanClimbPlan?
    let restRadii: [Double]
    var heading = 1.0
    var duration = 1.0
    var walkTarget: Double?
    var walkOffEdge = false
    /// Leaving a surface whose headroom is under `characterCeiling`: it steps off and lands on its feet.
    var escapingCeiling = false
    var squashVelocity = 0.0
    var leanVelocity = 0.0
    var leanTarget = 0.0
    var lookTarget: Double?
    var lookUpTarget = 0.0
    var glance = 1.0
    var glanceTimer = 0.0
    var ignoredSurfaceID: UInt32?
    var ignoreTimer = 0.0
    var apexY = 0.0
    var thrown = false
    var gentle = false
    var celebrate = false
    var waveCooldown = 1.5
    var climbY = 0.0
    var slip = 0.0
    var sneezed = false
    var grabOffset = Point()
    var grabStart = Point()
    var grabSurfaceID: UInt32?
    var dragged = false
    var samples: [SnowmanSample] = []

    init(id: UInt64, foot: Point, radii: [Double]) {
        self.id = id; self.foot = foot
        baseRadius = radii[0]; middleRadius = radii[1]; headRadius = radii[2]
        restRadii = radii
    }

    /// Total height from the feet to the top of the hat, at rest.
    public var height: Double { (restRadii[0] + restRadii[1] * 0.9 + restRadii[1] * 0.9 + restRadii[2] * 0.9) * 2 * 0.95 }

    /// Side of the arm that waves: towards the cursor (`look`).
    var waveSide: Double { look >= 0 ? 1 : -1 }

    /// Arm direction in radians: 0 points straight out to the side, positive raises the hand.
    func armAngle(_ side: Double) -> Double {
        let t = stateTime
        switch state {
        case .idle, .assembling, .shattered: return -0.55 + 0.06 * sin(t * 1.6 + side)
        case .sneezing: return t > 1.15 && t < 1.5 ? 0.2 : -0.5
        case .sitting: return -0.9
        case .walking: return -0.42 + side * sin(walkPhase * .pi) * 0.42
        case .waving: return side == waveSide ? 1.15 + 0.42 * sin(t * 12) : -0.6
        case .teetering, .falling, .held: return 0.75 + 0.5 * sin(t * 17 + side * 1.7)
        case .climbing: return 1.2 + 0.3 * sin(walkPhase * 2 * .pi + (side > 0 ? .pi : 0))
        case .windup: return -1.05
        case .jumping: return 0.85
        }
    }

    public func rig() -> SnowmanRig {
        let rb = baseRadius, rm = middleRadius, rh = headRadius
        func scale(_ s: Double) -> Point { Point(1 + s * 0.5, 1 - s) }
        let sb = scale(squash), sm = scale(squash * 0.55), sh = scale(squash * 0.22)
        let pivot = Point(foot.x, foot.y - lift)
        let baseC = Point(0, -rb * sb.y)
        let midC = Point(0, baseC.y - (rb * sb.y + rm * sm.y) * 0.9)
        var headC = Point(look * rh * 0.05, midC.y - (rm * sm.y + rh * sh.y) * 0.9)
        var headTilt = 0.0
        if state == .sneezing {
            let t = stateTime
            if t < 1.15 {
                headTilt = -look * 0.24 * min(1, t / 0.5)
            } else {
                let k = min(1, (t - 1.15) / 0.35)
                headTilt = look * 0.3 * (1 - k) * (1 - k)
                headC.x += look * rh * 0.12 * (1 - k)
            }
        } else if state == .falling || state == .held {
            headTilt = 0.12 * sin(stateTime * 11)
        }
        let armLength = rm * 1.25 + 3
        func arm(_ side: Double) -> (Point, Point) {
            let shoulder = Point(midC.x + side * rm * 0.78 * sm.x, midC.y - rm * 0.14)
            let a = armAngle(side)
            return (shoulder, Point(shoulder.x + side * cos(a) * armLength, shoulder.y - sin(a) * armLength))
        }
        let left = arm(-1), right = arm(1)
        let hatLocal = Point(0, -rh * 0.42 * sh.y)
        let hat = Point(headC.x + hatLocal.x * cos(headTilt) - hatLocal.y * sin(headTilt),
                        headC.y + hatLocal.x * sin(headTilt) + hatLocal.y * cos(headTilt))
        let c = cos(lean), s = sin(lean)
        func world(_ p: Point) -> Point { Point(pivot.x + p.x * c - p.y * s, pivot.y + p.x * s + p.y * c) }
        return SnowmanRig(foot: foot, base: world(baseC), middle: world(midC), head: world(headC),
                          baseRadius: rb, middleRadius: rm, headRadius: rh,
                          baseScale: sb, middleScale: sm, headScale: sh,
                          leftShoulder: world(left.0), leftHand: world(left.1),
                          rightShoulder: world(right.0), rightHand: world(right.1),
                          hatAnchor: world(hat), tilt: lean, headTilt: headTilt)
    }
}

extension SnowWorld {
    static let snowmanGravity = 1100.0
    static let snowmanLimit = 3
    static let footSink = 1.5
    /// Falls from higher than this break the snowman.
    public static let snowmanShatterHeight = 180.0

    // MARK: Public control

    public var holdingSnowman: Bool { heldSnowmanID != nil }

    /// Places a living snowman with its feet at `foot` (snapped onto the drift below when close).
    @discardableResult
    public func spawnSnowman(at foot: Point, baseRadius: Double = 17, middleRadius: Double = 12.5,
                             headRadius: Double = 9.5) -> UInt64 {
        let id = nextBallID
        nextBallID += 1
        var c = SnowmanCharacter(id: id, foot: foot, radii: [baseRadius, middleRadius, headRadius])
        var best: (UInt32, Double)?
        for s in surfaces.indices {
            // Anywhere between just above the crest and the window edge itself counts as standing on it.
            guard let top = standTop(s, x: foot.x), foot.y >= top - 8, foot.y <= surfaces[s].geometry.y + 8 else { continue }
            if best == nil || abs(top - foot.y) < abs(best!.1 - foot.y) { best = (surfaces[s].geometry.id, top) }
        }
        if let best {
            c.surfaceID = best.0; c.foot.y = best.1 + Self.footSink
            c.duration = lifeRandom.value(1, 2.5)
        } else {
            c.state = .falling; c.apexY = foot.y; c.gentle = true
        }
        if snowmen.count >= Self.snowmanLimit { snowmen.removeFirst() }
        snowmen.append(c)
        return id
    }

    public func snowmanPerform(_ action: SnowmanAction, id: UInt64? = nil) {
        guard let i = id.flatMap({ id in snowmen.firstIndex { $0.id == id } }) ?? (snowmen.isEmpty ? nil : 0) else { return }
        var c = snowmen[i]
        switch action {
        case .idle(let duration):
            if c.state.isGrounded { enter(&c, .idle, duration: duration) }
        case .walk(let x):
            guard c.state.isGrounded else { break }
            c.walkTarget = x; c.walkOffEdge = false; c.plan = nil
            c.heading = x >= c.foot.x ? 1 : -1
            enter(&c, .walking, duration: 60)
        case .walkOffEdge(let direction):
            guard c.state.isGrounded, let s = c.surfaceID.flatMap(surfaceIndex) else { break }
            let run = walkRun(s, x: c.foot.x)
            c.walkOffEdge = true; c.plan = nil; c.heading = direction >= 0 ? 1 : -1
            c.walkTarget = direction >= 0 ? run.upperBound + c.baseRadius * 3 : run.lowerBound - c.baseRadius * 3
            enter(&c, .walking, duration: 60)
        case .climbOrJump:
            if c.state.isGrounded, let plan = climbPlan(for: c) { beginPlan(&c, plan) }
        case .hop:
            if c.state.isGrounded { hop(&c, celebrate: false) }
        case .wave:
            if c.state.isGrounded { enter(&c, .waving, duration: 1.5) }
        case .sit:
            if c.state.isGrounded { enter(&c, .sitting, duration: 5) }
        case .sneeze:
            if c.state.isGrounded { enter(&c, .sneezing, duration: 1.8) }
        case .shatter(let velocity):
            if !c.state.isBroken { shatter(&c, impact: velocity) }
        case .knockOff(let velocity):
            if c.state.isGrounded || c.state == .climbing { startFall(&c, kick: velocity) }
        }
        snowmen[i] = c
    }

    /// The jump or climb the snowman `id` would take to reach a higher window, if any.
    public func climbPlan(forSnowman id: UInt64) -> SnowmanClimbPlan? {
        snowmen.first { $0.id == id }.flatMap { climbPlan(for: $0) }
    }

    /// 0 = eyes open … 1 = closed.
    public func blink(for snowman: SnowmanCharacter) -> Double {
        switch snowman.state {
        case .falling, .held, .teetering: return 0
        case .sitting where snowman.stateTime > 1.5: return 0.55
        default: return blinkValue(id: snowman.id)
        }
    }

    /// Direction from the head to the cursor (or up at a snowflake), length 0…1.
    public func gaze(for snowman: SnowmanCharacter) -> Point {
        let head = snowman.rig().head
        var g = Point()
        if let pointer {
            let dx = pointer.x - head.x, dy = pointer.y - head.y
            let d = hypot(dx, dy)
            if d > 0.001 { let s = min(1, d / 240) / d; g = Point(dx * s, dy * s) }
        }
        let up = snowman.lookUp
        return Point(g.x * (1 - up) + snowman.look * 0.3 * up, g.y * (1 - up) - up)
    }

    @discardableResult public func grabSnowman(at p: Point, time: Double? = nil) -> Bool {
        guard configuration.livingSnowman, heldSnowmanID == nil, draggingID == nil, !carving,
              let i = snowmanIndex(at: p) else { return false }
        var c = snowmen[i]
        let t = time ?? elapsed
        c.grabOffset = Point(c.foot.x - p.x, c.foot.y - p.y)
        c.grabStart = p; c.dragged = false
        c.samples = [SnowmanSample(point: p, time: t)]
        c.grabSurfaceID = c.state.isGrounded ? c.surfaceID : nil
        c.plan = nil; c.walkTarget = nil; c.velocity = Point(); c.lift = 0
        c.surfaceID = nil; c.thrown = false; c.gentle = false; c.celebrate = false
        enter(&c, .held, duration: 0)
        heldSnowmanID = c.id
        snowmen[i] = c
        return true
    }

    public func dragSnowman(to p: Point, time: Double? = nil) {
        guard let id = heldSnowmanID, let i = snowmen.firstIndex(where: { $0.id == id }) else { return }
        var c = snowmen[i]
        if !c.dragged, p.distance(to: c.grabStart) > 4 { c.dragged = true }
        if c.dragged {
            let x = min(width - c.baseRadius, max(c.baseRadius, p.x + c.grabOffset.x))
            let y = min(height - 2, max(max(c.height * 0.6, characterCeiling + c.height), p.y + c.grabOffset.y))
            if abs(x - c.foot.x) > 0.5 { c.heading = x > c.foot.x ? 1 : -1 }
            c.foot = Point(x, y)
        }
        c.samples.append(SnowmanSample(point: p, time: time ?? elapsed))
        if c.samples.count > 8 { c.samples.removeFirst(c.samples.count - 8) }
        snowmen[i] = c
    }

    public func releaseSnowman(time: Double? = nil) {
        guard let id = heldSnowmanID else { return }
        heldSnowmanID = nil
        guard let i = snowmen.firstIndex(where: { $0.id == id }) else { return }
        var c = snowmen[i]
        if !c.dragged, let surface = c.grabSurfaceID {
            // A click: a happy hop and a wave.
            c.surfaceID = surface
            hop(&c, celebrate: true)
        } else {
            var velocity = Point()
            let now = time ?? elapsed
            if let last = c.samples.last, now - last.time < 0.09,
               let first = c.samples.first(where: { last.time - $0.time <= 0.1 }), last.time - first.time > 0.008 {
                let span = last.time - first.time
                velocity = Point((last.point.x - first.point.x) / span, (last.point.y - first.point.y) / span)
            }
            let speed = hypot(velocity.x, velocity.y)
            c.state = .falling; c.stateTime = 0
            c.apexY = c.foot.y; c.ignoredSurfaceID = nil
            if speed > 260 {
                let limit = min(1, 2400 / speed)
                c.velocity = Point(velocity.x * limit, velocity.y * limit)
                c.thrown = true; c.gentle = false
            } else {
                // A gentle drop: it lands on its feet whatever the height.
                c.velocity = Point(); c.gentle = true
            }
        }
        c.samples.removeAll()
        snowmen[i] = c
    }

    // MARK: Life cycle

    func updateLivingSnowmen(dt: Double) {
        guard configuration.livingSnowman else {
            if !snowmen.isEmpty { petrifySnowmen() }
            if !pendingLife.isEmpty { pendingLife.removeAll() }
            return
        }
        awakenSnowmen(dt: dt)
        for i in snowmen.indices {
            var c = snowmen[i]
            stepSnowman(&c, dt: dt)
            snowmen[i] = c
        }
    }

    /// A finished stack comes alive after a short beat.
    func awakenSnowmen(dt: Double) {
        guard balls.count >= 3 else {
            if !pendingLife.isEmpty { pendingLife.removeAll() }
            return
        }
        var next: [UInt64: Double] = [:]
        for head in snowmanHeads {
            guard let midID = head.supportingBall, let middle = balls.first(where: { $0.id == midID }),
                  let baseID = middle.supportingBall, let base = balls.first(where: { $0.id == baseID }),
                  base.surfaceID != nil, base.supportingBall == nil, !base.thrown,
                  draggingID != head.id, draggingID != midID, draggingID != baseID else { continue }
            let age = (pendingLife[head.id] ?? 0) + dt
            if age >= 0.6, snowmen.count < Self.snowmanLimit {
                awaken(base: base, middle: middle, head: head)
            } else {
                next[head.id] = age
            }
        }
        pendingLife = next
    }

    func awaken(base: Snowball, middle: Snowball, head: Snowball) {
        let ids: Set<UInt64> = [base.id, middle.id, head.id]
        balls.removeAll { ids.contains($0.id) }
        var c = SnowmanCharacter(id: head.id, foot: Point(base.position.x, base.position.y + base.radius),
                                 radii: [base.radius, middle.radius, head.radius])
        c.surfaceID = base.surfaceID
        c.heading = head.facing >= 0 ? 1 : -1; c.facing = head.facing; c.look = head.facing
        hop(&c, celebrate: true)
        c.velocity.y = -210
        snowmen.append(c)
        emit(.snowmanAssembled(at: head.position))
        sparkle(around: head.position, floor: c.foot.y, count: 12)
    }

    /// Living snowmen turn back into ordinary balls when the feature is switched off.
    func petrifySnowmen() {
        for c in snowmen {
            if c.state.isBroken {
                for piece in c.pieces where piece.kind.isBall {
                    var ball = Snowball(id: nextBallID, position: piece.position, radius: piece.size)
                    ball.velocity = Point(0, 1)
                    nextBallID += 1
                    balls.append(ball)
                }
                continue
            }
            let grounded = c.state.isGrounded
            var base = Snowball(id: nextBallID, position: Point(c.foot.x, c.foot.y - c.baseRadius),
                                radius: c.baseRadius, surfaceID: grounded ? c.surfaceID : nil)
            nextBallID += 1
            if !grounded { base.velocity = Point(0, 1) }
            var middle = Snowball(id: nextBallID, position: Point(base.position.x, base.position.y - c.baseRadius - c.middleRadius + 1),
                                  radius: c.middleRadius)
            nextBallID += 1
            middle.supportingBall = base.id
            var head = Snowball(id: c.id, position: Point(base.position.x, middle.position.y - c.middleRadius - c.headRadius + 1),
                                radius: c.headRadius)
            head.supportingBall = middle.id
            head.facing = c.look
            balls.append(contentsOf: [base, middle, head])
        }
        snowmen.removeAll()
        heldSnowmanID = nil
    }

    func stepSnowman(_ c: inout SnowmanCharacter, dt: Double) {
        c.stateTime += dt
        c.waveCooldown -= dt
        c.leanTarget = 0; c.lookTarget = nil; c.lookUpTarget = 0
        switch c.state {
        case .idle, .sitting, .waving, .sneezing: stepIdle(&c, dt: dt)
        case .walking: stepWalk(&c, dt: dt)
        case .teetering: stepTeeter(&c)
        case .windup: stepWindup(&c)
        case .climbing: stepClimb(&c, dt: dt)
        case .jumping, .falling: stepAir(&c, dt: dt)
        case .held: stepHeld(&c)
        case .shattered: stepShattered(&c, dt: dt)
        case .assembling: stepAssembling(&c, dt: dt)
        }
        animate(&c, dt: dt)
    }

    func enter(_ c: inout SnowmanCharacter, _ state: SnowmanState, duration: Double) {
        c.state = state; c.stateTime = 0; c.duration = duration; c.sneezed = false
    }

    func animate(_ c: inout SnowmanCharacter, dt: Double) {
        let squashTarget: Double
        switch c.state {
        case .sitting: squashTarget = 0.2 * min(1, c.stateTime / 0.3)
        case .windup: squashTarget = 0.3 * min(1, c.stateTime / 0.35)
        case .jumping, .falling: squashTarget = -min(0.16, hypot(c.velocity.x, c.velocity.y) / 4500)
        case .held: squashTarget = -0.07
        case .idle, .waving, .sneezing: squashTarget = 0.022 * sin(elapsed * 2.1 + Double(c.id % 7))
        default: squashTarget = 0
        }
        c.squashVelocity += (-170 * (c.squash - squashTarget) - 11 * c.squashVelocity) * dt
        c.squash = max(-0.3, min(0.42, c.squash + c.squashVelocity * dt))
        // Leans into the wind while standing or climbing.
        let wind = c.state.isGrounded || c.state == .climbing ? max(-0.22, min(0.22, -configuration.wind.x * 0.2)) : 0
        c.leanVelocity += (-60 * (c.lean - (c.leanTarget + wind)) - 7 * c.leanVelocity) * dt
        c.lean = max(-0.6, min(0.6, c.lean + c.leanVelocity * dt))
        c.facing += (c.heading - c.facing) * min(1, dt * 9)
        c.look += ((c.lookTarget ?? c.heading) - c.look) * min(1, dt * 6)
        c.lookUp += (c.lookUpTarget - c.lookUp) * min(1, dt * 5)
        if c.state != .walking && c.state != .climbing { c.lift -= c.lift * min(1, dt * 18) }
    }

    // MARK: Standing

    /// Top of the drift a snowman can stand on. The ground always carries it, even under windows.
    func standTop(_ s: Int, x: Double) -> Double? {
        if let top = surfaces[s].height(at: x) { return top }
        let g = surfaces[s].geometry
        return g.id == 0 && x >= 0 && x <= width ? g.y : nil
    }

    func standTop(surfaceID: UInt32, x: Double) -> Double? {
        if let s = surfaceIndex(surfaceID) { return standTop(s, x: x) }
        return surfaceID == 0 && x >= 0 && x <= width ? height - 2 : nil
    }

    /// Keeps a standing snowman on its drift; starts a fall when the ground vanished under it.
    func keepGrounded(_ c: inout SnowmanCharacter) -> Bool {
        guard let id = c.surfaceID, let top = standTop(surfaceID: id, x: c.foot.x) else {
            startFall(&c, kick: Point(c.heading * 30, -40)); return false
        }
        c.foot.y = top + Self.footSink
        if let s = surfaceIndex(id) {
            // The body sways with the window it rides on.
            c.leanTarget += max(-0.3, min(0.3, -surfaces[s].velocity.x * 0.0006))
        }
        return true
    }

    /// Walkable span around `x`: the contiguous exposed drift, kept off the rounded window corners.
    func walkRun(_ s: Int, x: Double) -> ClosedRange<Double> {
        let g = surfaces[s].geometry
        if g.id == 0 { return 0...width }
        guard let bin = g.bin(at: x) else { return x...x }
        var lo = bin, hi = bin
        while lo > 0, g.exposed[lo - 1] { lo -= 1 }
        while hi < g.binCount - 1, g.exposed[hi + 1] { hi += 1 }
        var left = g.x + Double(lo) * SurfaceGeometry.spacing
        var right = min(g.x + g.width, g.x + Double(hi) * SurfaceGeometry.spacing)
        if lo == 0 { left += SurfaceGeometry.cornerRadius * 0.4 }
        if hi == g.binCount - 1 { right -= SurfaceGeometry.cornerRadius * 0.4 }
        left = max(0, left); right = min(width, right)
        return left...max(left, right)
    }

    func stepIdle(_ c: inout SnowmanCharacter, dt: Double) {
        guard keepGrounded(&c) else { return }
        c.velocity = Point()
        let chest = c.rig().middle
        let near = pointer.map { $0.distance(to: chest) } ?? .infinity
        if let pointer, near < 520 {
            if abs(pointer.x - c.foot.x) > 6 { c.lookTarget = pointer.x < c.foot.x ? -1 : 1 } else { c.lookTarget = c.look }
        } else {
            // Nobody around: it looks about now and then.
            c.glanceTimer -= dt
            if c.glanceTimer <= 0 {
                c.glanceTimer = lifeRandom.value(1.2, 3.2)
                c.glance = [-1.0, -0.35, 0.35, 1.0][Int(lifeRandom.unit() * 4) % 4]
            }
            c.lookTarget = c.glance
        }
        switch c.state {
        case .waving:
            if c.stateTime >= c.duration { enter(&c, .idle, duration: lifeRandom.value(1, 2.5)) }
            return
        case .sitting:
            c.leanTarget = -c.heading * 0.05
            if c.stateTime >= c.duration {
                c.squashVelocity -= 2.2
                enter(&c, .idle, duration: lifeRandom.value(0.8, 1.6))
            }
            return
        case .sneezing:
            let t = c.stateTime
            c.lookTarget = c.heading
            c.lookUpTarget = t < 1.15 ? 1 : 0
            if t >= 1.15, !c.sneezed {
                c.sneezed = true
                c.squashVelocity -= 3.2
                let rig = c.rig()
                let tip = Point(rig.head.x + c.look * rig.headRadius * 0.9, rig.head.y)
                for _ in 0..<4 { burst(at: tip) }
            }
            if t >= c.duration { enter(&c, .idle, duration: lifeRandom.value(1, 2)) }
            return
        default: break
        }
        if c.state == .idle, c.stateTime > 0.4, underCeiling(c) { escapeCeiling(&c); return }
        if wantsToWave(c, distance: near) {
            c.waveCooldown = 7
            enter(&c, .waving, duration: 1.5)
            return
        }
        if c.stateTime >= c.duration { chooseNextAction(&c) }
    }

    func wantsToWave(_ c: SnowmanCharacter, distance: Double) -> Bool {
        c.waveCooldown <= 0 && distance < max(110, c.height * 1.5) && pointerTravel > 40
    }

    /// True when the hat would poke above `characterCeiling` while standing on its current surface.
    func underCeiling(_ c: SnowmanCharacter) -> Bool {
        characterCeiling > 0 && c.surfaceID != 0 && c.foot.y - c.height < characterCeiling
    }

    /// Walks to the nearer end of its drift and steps off, landing on its feet below.
    func escapeCeiling(_ c: inout SnowmanCharacter) {
        guard let s = c.surfaceID.flatMap(surfaceIndex) else { enter(&c, .idle, duration: 1); return }
        let run = walkRun(s, x: c.foot.x)
        let margin = c.baseRadius * 0.6
        let direction = c.foot.x - run.lowerBound < run.upperBound - c.foot.x ? -1.0 : 1.0
        c.plan = nil; c.heading = direction
        c.walkOffEdge = true; c.escapingCeiling = true
        c.walkTarget = direction < 0 ? run.lowerBound - margin * 4 : run.upperBound + margin * 4
        enter(&c, .walking, duration: 60)
    }

    func chooseNextAction(_ c: inout SnowmanCharacter) {
        if underCeiling(c) { escapeCeiling(&c); return }
        let roll = lifeRandom.unit()
        if roll < 0.36, let plan = climbPlan(for: c) { beginPlan(&c, plan); return }
        if roll < 0.74 { beginWander(&c); return }
        if roll < 0.84 { enter(&c, .sitting, duration: lifeRandom.value(3, 6)); return }
        if roll < 0.92 { enter(&c, .sneezing, duration: 1.8); return }
        enter(&c, .idle, duration: lifeRandom.value(1.5, 3.5))
    }

    func beginWander(_ c: inout SnowmanCharacter) {
        guard let s = c.surfaceID.flatMap(surfaceIndex) else { enter(&c, .idle, duration: 2); return }
        let run = walkRun(s, x: c.foot.x)
        let margin = c.baseRadius * 0.6
        var direction = lifeRandom.unit() < 0.5 ? -1.0 : 1.0
        let roomLeft = c.foot.x - run.lowerBound - margin, roomRight = run.upperBound - c.foot.x - margin
        if (direction < 0 ? roomLeft : roomRight) < 24 { direction = -direction }
        let room = direction < 0 ? roomLeft : roomRight
        c.plan = nil; c.heading = direction; c.escapingCeiling = false
        if surfaces[s].geometry.id != 0, room < 200, lifeRandom.unit() < 0.3 {
            // Curiosity wins: it walks to the very end, wobbles there and may fall off.
            c.walkOffEdge = true
            c.walkTarget = direction < 0 ? run.lowerBound - margin * 4 : run.upperBound + margin * 4
        } else {
            let distance = min(max(0, room), lifeRandom.value(40, 200))
            guard distance > 8 else { enter(&c, .idle, duration: lifeRandom.value(1, 2.5)); return }
            c.walkOffEdge = false
            c.walkTarget = c.foot.x + direction * distance
        }
        enter(&c, .walking, duration: 60)
    }

    func stepWalk(_ c: inout SnowmanCharacter, dt: Double) {
        guard keepGrounded(&c) else { return }
        guard let s = c.surfaceID.flatMap(surfaceIndex), let target = c.walkTarget else {
            enter(&c, .idle, duration: 1); return
        }
        let direction = target >= c.foot.x ? 1.0 : -1.0
        c.heading = direction
        let speed = 30 + c.baseRadius * 0.8
        let before = c.walkPhase
        c.walkPhase += dt / 0.36
        c.lift = sin(.pi * c.walkPhase.truncatingRemainder(dividingBy: 1)) * (3 + c.baseRadius * 0.16)
        if floor(c.walkPhase) > floor(before) {
            // Landing of a small hop: squash, a footprint, now and then a puff.
            c.squashVelocity += 1.6
            let step = Int(floor(c.walkPhase))
            pressFootprint(s, x: c.foot.x + (step % 2 == 0 ? -1 : 1) * c.baseRadius * 0.35, strength: 1.1)
            if step % 2 == 0 { burst(at: Point(c.foot.x - direction * c.baseRadius * 0.5, c.foot.y - 1)) }
        }
        let chest = c.rig().middle
        if wantsToWave(c, distance: pointer.map { $0.distance(to: chest) } ?? .infinity) {
            c.waveCooldown = 7
            enter(&c, .waving, duration: 1.5); return
        }
        let g = surfaces[s].geometry
        let nextX = c.foot.x + min(abs(target - c.foot.x), speed * dt) * direction
        let toe = nextX + direction * c.baseRadius * 0.45
        let corner = g.id == 0 ? 0 : SurfaceGeometry.cornerRadius * 0.4
        let offEnd = standTop(s, x: toe) == nil || toe < max(c.baseRadius * 0.6, g.x + corner) ||
            toe > min(width - c.baseRadius * 0.6, g.x + g.width - corner)
        if offEnd {
            if c.walkOffEdge && g.id != 0 {
                enter(&c, .teetering, duration: 1.1)
            } else if let plan = c.plan, plan.mode == .jump || abs(plan.approachX - c.foot.x) < c.baseRadius {
                executePlan(&c, plan)
            } else {
                c.plan = nil
                enter(&c, .idle, duration: lifeRandom.value(0.8, 2))
            }
            return
        }
        c.foot.x = nextX
        if abs(target - c.foot.x) < 0.5 {
            if let plan = c.plan { executePlan(&c, plan) } else { enter(&c, .idle, duration: lifeRandom.value(1.2, 3.5)) }
        }
    }

    func stepTeeter(_ c: inout SnowmanCharacter) {
        guard keepGrounded(&c) else { return }
        c.lookTarget = c.heading
        c.leanTarget = c.heading * 0.2 * (0.55 + 0.45 * sin(c.stateTime * 13))
        guard c.stateTime >= c.duration else { return }
        if c.walkOffEdge {
            c.walkOffEdge = false
            let escaping = c.escapingCeiling
            c.escapingCeiling = false
            startFall(&c, kick: Point(c.heading * 70, -80))
            if escaping { c.gentle = true }
        } else {
            c.heading = -c.heading
            c.walkTarget = c.foot.x + c.heading * 50
            enter(&c, .walking, duration: 60)
        }
    }

    func pressFootprint(_ s: Int, x: Double, strength: Double) {
        markDisturbed()
        let g = surfaces[s].geometry
        guard configuration.accumulation, let i = g.bin(at: x), g.exposed[i] else { return }
        for j in max(0, i - 1)...min(g.binCount - 1, i + 1) where g.exposed[j] && surfaces[s].depths[j] > 1.5 {
            let weight = j == i ? 1.0 : 0.45
            surfaces[s].depths[j] -= min(surfaces[s].depths[j] * 0.25, strength * weight)
            surfaces[s].packed[j] = max(surfaces[s].packed[j], 0.65)
        }
    }

    // MARK: Jumping and climbing

    func climbPlan(for c: SnowmanCharacter) -> SnowmanClimbPlan? {
        guard let id = c.surfaceID, let s = surfaceIndex(id) ?? (id == 0 ? -1 : nil) else { return nil }
        let run = s >= 0 ? walkRun(s, x: c.foot.x) : 0...width
        let r = c.baseRadius
        let jumpReach = min(150, max(60, c.height * 1.6))
        var best: (plan: SnowmanClimbPlan, cost: Double)?
        for t in surfaces.indices where t != s {
            let g = surfaces[t].geometry
            guard g.id != 0, g.id != id else { continue }
            let rise = c.foot.y - g.y
            guard rise > 14, g.y - c.height >= characterCeiling else { continue }
            for side in [-1.0, 1.0] {
                let edge = side < 0 ? g.x : g.x + g.width
                let landing = edge - side * (r + 14)
                guard landing > r, landing < width - r, standTop(t, x: landing) != nil else { continue }
                let mode: SnowmanClimbPlan.Mode
                var approach: Double
                if rise <= jumpReach {
                    mode = .jump
                    approach = edge + side * (r + 16 + rise * 0.15)
                    if !run.contains(approach) {
                        let clamped = min(run.upperBound - r * 0.5, max(run.lowerBound + r * 0.5, approach))
                        // Jumping from the end of its own drift is fine while the gap stays small.
                        guard abs(clamped - approach) < 50, (clamped - edge) * side > -1 else { continue }
                        approach = clamped
                    }
                } else if g.height > 0, g.y + g.height >= c.foot.y - c.height * 0.9 {
                    // The side edge comes down to within arm's reach: it can grab it and climb.
                    mode = .climb
                    approach = edge + side * r * 0.85
                    guard approach >= run.lowerBound - 1, approach <= run.upperBound + 1 else { continue }
                } else { continue }
                guard approach > r * 0.6, approach < width - r * 0.6 else { continue }
                let distance = abs(approach - c.foot.x)
                guard distance < 520 else { continue }
                let cost = distance + rise * 0.2
                if best == nil || cost < best!.cost {
                    best = (SnowmanClimbPlan(surfaceID: g.id, mode: mode, side: side, approachX: approach), cost)
                }
            }
        }
        return best?.plan
    }

    func beginPlan(_ c: inout SnowmanCharacter, _ plan: SnowmanClimbPlan) {
        c.plan = plan; c.walkOffEdge = false
        if abs(plan.approachX - c.foot.x) < 1.5 { executePlan(&c, plan); return }
        c.walkTarget = plan.approachX
        c.heading = plan.approachX >= c.foot.x ? 1 : -1
        enter(&c, .walking, duration: 60)
    }

    func executePlan(_ c: inout SnowmanCharacter, _ plan: SnowmanClimbPlan) {
        guard let t = surfaceIndex(plan.surfaceID) else { c.plan = nil; enter(&c, .idle, duration: 1); return }
        let g = surfaces[t].geometry
        c.heading = -plan.side
        switch plan.mode {
        case .jump:
            enter(&c, .windup, duration: 0.42)
        case .climb:
            c.climbY = c.foot.y - g.y
            c.surfaceID = nil; c.walkPhase = 0; c.slip = 0
            enter(&c, .climbing, duration: 30)
        }
    }

    func stepWindup(_ c: inout SnowmanCharacter) {
        guard keepGrounded(&c) else { return }
        c.leanTarget = -c.heading * 0.12
        guard c.stateTime >= c.duration else { return }
        guard let plan = c.plan, let t = surfaceIndex(plan.surfaceID) else {
            c.plan = nil; enter(&c, .idle, duration: 1); return
        }
        let g = surfaces[t].geometry
        let edge = plan.side < 0 ? g.x : g.x + g.width
        var landing = edge - plan.side * (c.baseRadius + 14)
        if standTop(t, x: landing) == nil { landing = edge - plan.side * (c.baseRadius + 40) }
        guard let top = standTop(t, x: landing) else { c.plan = nil; enter(&c, .idle, duration: 1); return }
        let gravity = Self.snowmanGravity
        let dx = landing - c.foot.x
        let apex = min(c.foot.y, top) - (22 + abs(dx) * 0.12)
        let up = -sqrt(2 * gravity * max(1, c.foot.y - apex))
        let flight = -up / gravity + sqrt(2 * max(1, top - apex) / gravity)
        c.velocity = Point(dx / flight, up)
        c.apexY = c.foot.y; c.gentle = true; c.thrown = false; c.ignoredSurfaceID = nil
        c.surfaceID = nil
        c.heading = dx >= 0 ? 1 : -1
        c.squashVelocity -= 4
        enter(&c, .jumping, duration: 0)
        emit(.snowmanJumped(at: c.foot))
        burst(at: c.foot)
    }

    func stepClimb(_ c: inout SnowmanCharacter, dt: Double) {
        guard let plan = c.plan, let t = surfaceIndex(plan.surfaceID), c.stateTime < c.duration else {
            startFall(&c, kick: Point(c.heading * -40, 0)); return
        }
        let g = surfaces[t].geometry
        let edge = plan.side < 0 ? g.x : g.x + g.width
        c.heading = -plan.side
        c.lookTarget = -plan.side
        c.leanTarget = -plan.side * 0.13
        if c.slip > 0 {
            // Lost its grip for a moment: slides down a little, then grabs on again.
            c.slip -= dt
            c.climbY += 38 * dt
        } else {
            c.climbY -= (24 + c.baseRadius * 0.5) * dt
            c.walkPhase += dt * 2.2
            c.lift = abs(sin(c.walkPhase * .pi)) * 1.5
            if lifeRandom.unit() < dt * 0.3 {
                c.slip = 0.2; c.squashVelocity -= 1.2
                burst(at: Point(edge, g.y + c.climbY - c.height * 0.8))
            }
        }
        c.foot = Point(edge + plan.side * c.baseRadius * 0.85, g.y + c.climbY)
        if c.foot.y > height - 2 { c.foot.y = height - 2; c.climbY = c.foot.y - g.y }
        if c.climbY <= c.baseRadius * 0.3 {
            // Pops over the top edge onto the drift.
            c.velocity = Point(-plan.side * (70 + c.baseRadius * 2.5), -270)
            c.apexY = c.foot.y; c.gentle = true; c.thrown = false; c.ignoredSurfaceID = nil
            c.plan = nil; c.lift = 0
            c.squashVelocity -= 3
            enter(&c, .jumping, duration: 0)
            emit(.snowmanJumped(at: c.foot))
            burst(at: Point(edge, g.y))
        }
    }

    func hop(_ c: inout SnowmanCharacter, celebrate: Bool) {
        c.velocity = Point(0, -250)
        c.apexY = c.foot.y; c.gentle = true; c.thrown = false; c.celebrate = celebrate
        c.ignoredSurfaceID = nil; c.surfaceID = nil; c.plan = nil
        c.squashVelocity -= 3
        enter(&c, .jumping, duration: 0)
        emit(.snowmanJumped(at: c.foot))
    }

    // MARK: Falling, flying, landing

    func startFall(_ c: inout SnowmanCharacter, kick: Point) {
        c.velocity = kick
        c.apexY = c.foot.y
        c.ignoredSurfaceID = c.surfaceID ?? c.plan?.surfaceID
        c.ignoreTimer = 1.2
        c.surfaceID = nil; c.plan = nil; c.walkTarget = nil; c.walkOffEdge = false
        c.gentle = false; c.thrown = false; c.lift = 0
        enter(&c, .falling, duration: 0)
    }

    func knockSnowmen(off surfaceID: UInt32, velocity: Point) {
        for i in snowmen.indices {
            var c = snowmen[i]
            let onIt = (c.state.isGrounded && c.surfaceID == surfaceID) || (c.state == .climbing && c.plan?.surfaceID == surfaceID)
            guard onIt, surfaceID != 0 else { continue }
            startFall(&c, kick: Point(max(-420, min(420, velocity.x * 0.3)) + lifeRandom.value(-90, 90),
                                      -lifeRandom.value(140, 240)))
            snowmen[i] = c
        }
    }

    func stepHeld(_ c: inout SnowmanCharacter) {
        c.lift = 0
        if c.samples.count >= 2 {
            let a = c.samples[c.samples.count - 2], b = c.samples[c.samples.count - 1]
            let span = max(0.004, b.time - a.time)
            c.leanTarget = max(-0.45, min(0.45, -(b.point.x - a.point.x) / span * 0.0005))
        }
        c.lookTarget = c.heading
    }

    func stepAir(_ c: inout SnowmanCharacter, dt: Double) {
        let previous = c.foot
        c.velocity.y += Self.snowmanGravity * dt
        c.velocity.x *= exp(-0.4 * dt)
        c.foot.x += c.velocity.x * dt
        c.foot.y += c.velocity.y * dt
        c.apexY = min(c.apexY, c.foot.y)
        c.lift = 0
        if abs(c.velocity.x) > 25 { c.heading = c.velocity.x > 0 ? 1 : -1 }
        c.lookTarget = c.heading
        c.leanTarget = c.state == .falling ? sin(c.stateTime * 15) * 0.2 : max(-0.25, min(0.25, c.velocity.x * 0.0005))
        if let ignored = c.ignoredSurfaceID {
            c.ignoreTimer -= dt
            let edge = surfaceIndex(ignored).map { surfaces[$0].geometry.y }
            if c.ignoreTimer <= 0 || edge == nil || c.foot.y > edge! + 4 { c.ignoredSurfaceID = nil }
        }
        let r = c.baseRadius
        let speed = hypot(c.velocity.x, c.velocity.y)
        // Screen edges.
        if c.foot.x < r || c.foot.x > width - r {
            c.foot.x = min(width - r, max(r, c.foot.x))
            if c.thrown, abs(c.velocity.x) > 650 { shatter(&c, impact: Point(-c.velocity.x * 0.3, c.velocity.y)); return }
            c.velocity.x *= -0.35
        }
        if c.foot.y - c.height < 0, c.velocity.y < 0 {
            if c.thrown, -c.velocity.y > 650 { shatter(&c, impact: Point(c.velocity.x, -c.velocity.y * 0.3)); return }
            c.velocity.y *= -0.3
        }
        // A hard throw against a window's side edge smashes it.
        if c.thrown {
            let middle = c.foot.y - c.height * 0.45
            for surface in surfaces where surface.geometry.id != 0 && surface.geometry.height > 0 {
                let g = surface.geometry
                guard middle > g.y, middle < g.y + g.height else { continue }
                let left = g.x - r * 0.6, right = g.x + g.width + r * 0.6
                let hitLeft = previous.x <= left && c.foot.x > left
                let hitRight = previous.x >= right && c.foot.x < right
                guard hitLeft || hitRight else { continue }
                if abs(c.velocity.x) > 600 {
                    c.foot.x = hitLeft ? left : right
                    shatter(&c, impact: Point(-c.velocity.x * 0.35, c.velocity.y)); return
                }
                c.foot.x = hitLeft ? left : right
                c.velocity.x *= -0.3
            }
        }
        guard c.velocity.y > 0 else { return }
        for s in surfaces.indices where surfaces[s].geometry.id != c.ignoredSurfaceID {
            guard let top = standTop(s, x: c.foot.x), previous.y <= top + 1.5, c.foot.y >= top else { continue }
            land(&c, surfaceID: surfaces[s].geometry.id, top: top, speed: speed); return
        }
        if c.foot.y >= height - 2 { land(&c, surfaceID: 0, top: height - 2, speed: speed) }
    }

    func land(_ c: inout SnowmanCharacter, surfaceID: UInt32, top: Double, speed: Double) {
        let drop = top - c.apexY
        let impact = c.velocity.y
        c.foot.y = top + Self.footSink
        if !c.gentle && (drop > Self.snowmanShatterHeight || (c.thrown && speed > 720)) {
            shatter(&c, impact: Point(c.velocity.x, -abs(impact) * 0.3), on: surfaceID)
            return
        }
        c.surfaceID = surfaceID
        c.squashVelocity += min(5.5, impact / 130)
        let puffs = min(6, 1 + Int(impact / 160))
        for k in 0..<puffs { burst(at: Point(c.foot.x + Double(k - puffs / 2) * c.baseRadius * 0.4, c.foot.y - 1)) }
        if let s = surfaceIndex(surfaceID) {
            pressFootprint(s, x: c.foot.x - c.baseRadius * 0.35, strength: 1.4)
            pressFootprint(s, x: c.foot.x + c.baseRadius * 0.35, strength: 1.4)
        }
        let celebrate = c.celebrate
        c.velocity = Point(); c.thrown = false; c.gentle = false; c.celebrate = false; c.plan = nil
        c.ignoredSurfaceID = nil
        if celebrate {
            c.waveCooldown = 6
            enter(&c, .waving, duration: 1.4)
        } else {
            // A long drop leaves it dazed for a moment.
            enter(&c, .idle, duration: drop > 90 ? 1.8 : lifeRandom.value(0.8, 2))
        }
    }

    // MARK: Shattering and reassembly

    func shatter(_ c: inout SnowmanCharacter, impact: Point, on surfaceID: UInt32? = nil) {
        let rig = c.rig()
        emit(.snowmanShattered(at: rig.middle))
        if heldSnowmanID == c.id { heldSnowmanID = nil }
        func piece(_ kind: SnowmanPieceKind, _ p: Point, size: Double, velocity: Point, angle: Double, spin: Double) -> SnowmanPiece {
            SnowmanPiece(kind: kind, position: p, velocity: velocity, angle: angle, spin: spin, size: size)
        }
        let push = Point(max(-500, min(500, impact.x * 0.35)), 0)
        let armL = Point((rig.leftShoulder.x + rig.leftHand.x) / 2, (rig.leftShoulder.y + rig.leftHand.y) / 2)
        let armR = Point((rig.rightShoulder.x + rig.rightHand.x) / 2, (rig.rightShoulder.y + rig.rightHand.y) / 2)
        let armLength = rig.leftShoulder.distance(to: rig.leftHand)
        let carrotLength = c.headRadius * 0.75
        let carrot = Point(rig.head.x + c.look * (c.headRadius * 0.15 + carrotLength * 0.5), rig.head.y + c.headRadius * 0.06)
        c.pieces = [
            piece(.base, rig.base, size: c.baseRadius * 0.9,
                  velocity: Point(push.x + lifeRandom.value(-70, 70), -lifeRandom.value(60, 150)), angle: 0, spin: 0),
            piece(.middle, rig.middle, size: c.middleRadius * 0.9,
                  velocity: Point(push.x + lifeRandom.value(-170, 170), -lifeRandom.value(140, 260)), angle: 0, spin: 0),
            piece(.head, rig.head, size: c.headRadius * 0.92,
                  velocity: Point(push.x + lifeRandom.value(-220, 220), -lifeRandom.value(200, 340)), angle: 0, spin: lifeRandom.value(-6, 6)),
            piece(.leftArm, armL, size: armLength,
                  velocity: Point(push.x - lifeRandom.value(120, 260), -lifeRandom.value(160, 320)),
                  angle: atan2(rig.leftHand.y - rig.leftShoulder.y, rig.leftHand.x - rig.leftShoulder.x), spin: lifeRandom.value(-16, 16)),
            piece(.rightArm, armR, size: armLength,
                  velocity: Point(push.x + lifeRandom.value(120, 260), -lifeRandom.value(160, 320)),
                  angle: atan2(rig.rightHand.y - rig.rightShoulder.y, rig.rightHand.x - rig.rightShoulder.x), spin: lifeRandom.value(-16, 16)),
            piece(.scarf, Point(rig.head.x, rig.head.y + c.headRadius * 0.75), size: c.middleRadius * 1.5,
                  velocity: Point(push.x + lifeRandom.value(-90, 90), -lifeRandom.value(120, 220)), angle: 0, spin: lifeRandom.value(-5, 5)),
            piece(.carrot, carrot, size: carrotLength,
                  velocity: Point(push.x + c.look * lifeRandom.value(90, 220), -lifeRandom.value(220, 360)),
                  angle: c.look >= 0 ? 0 : .pi, spin: lifeRandom.value(-18, 18)),
            piece(.hat, rig.hatAnchor, size: c.headRadius,
                  velocity: Point(push.x * 0.5 + lifeRandom.value(-130, 130), -lifeRandom.value(330, 470)),
                  angle: rig.tilt + rig.headTilt, spin: lifeRandom.value(-10, 10))
        ]
        if let surfaceID {
            // Balls that broke on a drift start on it.
            for k in 0..<3 { c.pieces[k].position.y = min(c.pieces[k].position.y, c.foot.y - c.pieces[k].size) }
            if let s = surfaceIndex(surfaceID) {
                for dx in stride(from: -c.baseRadius, through: c.baseRadius, by: c.baseRadius * 0.5) {
                    pressFootprint(s, x: c.foot.x + dx, strength: 1.6)
                }
            }
        }
        for _ in 0..<10 {
            burst(at: Point(rig.foot.x + lifeRandom.value(-c.baseRadius, c.baseRadius),
                            rig.foot.y - lifeRandom.value(0, c.height * 0.6)))
        }
        c.hatOn = false; c.velocity = Point(); c.surfaceID = nil; c.plan = nil; c.walkTarget = nil
        c.thrown = false; c.gentle = false; c.celebrate = false; c.lift = 0; c.squash = 0; c.squashVelocity = 0
        enter(&c, .shattered, duration: lifeRandom.value(2.3, 2.9))
    }

    func stepShattered(_ c: inout SnowmanCharacter, dt: Double) {
        for k in c.pieces.indices { stepPiece(&c.pieces[k], dt: dt) }
        let settled = c.pieces.allSatisfy(\.resting)
        if c.stateTime >= c.duration && (settled || c.stateTime > c.duration + 1.6) { beginAssembly(&c) }
    }

    func stepPiece(_ p: inout SnowmanPiece, dt: Double) {
        let e = p.extent
        if let id = p.surfaceID {
            if let top = standTop(surfaceID: id, x: p.position.x) {
                p.velocity.x *= exp(-3.5 * dt)
                if abs(p.velocity.x) < 3 { p.velocity.x = 0 }
                p.position.x = min(width - e, max(e, p.position.x + p.velocity.x * dt))
                p.position.y = top - e + (p.kind.isBall ? Self.footSink : 0)
                p.spin = p.kind.isBall ? p.velocity.x / max(1, p.size) : p.spin * exp(-10 * dt)
                p.angle += p.spin * dt
                return
            }
            p.surfaceID = nil
        }
        let before = p.position.y + e
        p.velocity.y += Self.snowmanGravity * dt
        p.position.x += p.velocity.x * dt
        p.position.y += p.velocity.y * dt
        p.angle += p.spin * dt
        if p.position.x < e || p.position.x > width - e {
            p.position.x = min(width - e, max(e, p.position.x)); p.velocity.x *= -0.4
        }
        guard p.velocity.y > 0 else { return }
        var landed: (UInt32, Double)?
        for s in surfaces.indices {
            guard let top = standTop(s, x: p.position.x), before <= top + 1.5, p.position.y + e >= top else { continue }
            landed = (surfaces[s].geometry.id, top); break
        }
        if landed == nil, p.position.y + e >= height - 2 { landed = (0, height - 2) }
        guard let (id, top) = landed else { return }
        p.position.y = top - e
        if p.velocity.y > 150 {
            p.velocity.y *= -0.32; p.velocity.x *= 0.72; p.spin *= 0.6
            if p.kind.isBall {
                // Each bounce knocks a little snow off.
                p.size *= 0.95
                burst(at: Point(p.position.x, top))
            }
        } else {
            p.velocity.y = 0
            p.surfaceID = id
        }
    }

    static func assemblyDelay(_ kind: SnowmanPieceKind) -> Double {
        switch kind {
        case .base: return 0
        case .middle: return 0.14
        case .head: return 0.28
        case .leftArm: return 0.42
        case .rightArm: return 0.48
        case .scarf: return 0.55
        case .carrot: return 0.64
        case .hat: return 0.78
        }
    }
    static let assemblyPieceDuration = 0.5
    static var assemblyDuration: Double { assemblyDelay(.hat) + assemblyPieceDuration + 0.1 }

    func beginAssembly(_ c: inout SnowmanCharacter) {
        let base = c.pieces.first { $0.kind == .base }
        let r = c.restRadii[0]
        let x = min(width - r - 2, max(r + 2, base?.position.x ?? c.foot.x))
        // The spot under the base ball: its own drift, else the first drift below it, else the ground.
        var support: (UInt32, Double)?
        if let id = base?.surfaceID, let top = standTop(surfaceID: id, x: x) { support = (id, top) }
        if support == nil, let y = base?.position.y {
            for s in surfaces.indices {
                if let top = standTop(s, x: x), top >= y - 2 { support = (surfaces[s].geometry.id, top); break }
            }
        }
        let (id, top) = support ?? (0, height - 2)
        c.foot = Point(x, top + Self.footSink)
        c.surfaceID = id
        c.lean = 0; c.leanVelocity = 0; c.squash = 0; c.squashVelocity = 0; c.lift = 0
        for k in c.pieces.indices {
            c.pieces[k].start = c.pieces[k].position
            c.pieces[k].startAngle = remainder(c.pieces[k].angle, 2 * .pi)
            c.pieces[k].startSize = c.pieces[k].size
            c.pieces[k].velocity = Point()
        }
        enter(&c, .assembling, duration: Self.assemblyDuration)
    }

    /// Where each piece belongs on the rig, and its angle there.
    static func pieceTarget(_ kind: SnowmanPieceKind, rig: SnowmanRig, look: Double) -> (Point, Double, Double) {
        switch kind {
        case .base: return (rig.base, 0, rig.baseRadius)
        case .middle: return (rig.middle, 0, rig.middleRadius)
        case .head: return (rig.head, 0, rig.headRadius)
        case .leftArm:
            return (Point((rig.leftShoulder.x + rig.leftHand.x) / 2, (rig.leftShoulder.y + rig.leftHand.y) / 2),
                    atan2(rig.leftHand.y - rig.leftShoulder.y, rig.leftHand.x - rig.leftShoulder.x),
                    rig.leftShoulder.distance(to: rig.leftHand))
        case .rightArm:
            return (Point((rig.rightShoulder.x + rig.rightHand.x) / 2, (rig.rightShoulder.y + rig.rightHand.y) / 2),
                    atan2(rig.rightHand.y - rig.rightShoulder.y, rig.rightHand.x - rig.rightShoulder.x),
                    rig.rightShoulder.distance(to: rig.rightHand))
        case .scarf: return (Point(rig.head.x, rig.head.y + rig.headRadius * 0.75), 0, rig.middleRadius * 1.5)
        case .carrot:
            let length = rig.headRadius * 0.75
            return (Point(rig.head.x + look * (rig.headRadius * 0.15 + length * 0.5), rig.head.y + rig.headRadius * 0.06),
                    look >= 0 ? 0 : .pi, length)
        case .hat: return (rig.hatAnchor, rig.tilt + rig.headTilt, rig.headRadius)
        }
    }

    func stepAssembling(_ c: inout SnowmanCharacter, dt: Double) {
        if let id = c.surfaceID, let top = standTop(surfaceID: id, x: c.foot.x) { c.foot.y = top + Self.footSink }
        c.heading = c.look >= 0 ? 1 : -1
        let rig = c.rig()
        for k in c.pieces.indices {
            let piece = c.pieces[k]
            let delay = Self.assemblyDelay(piece.kind)
            let t = min(1, max(0, (c.stateTime - delay) / Self.assemblyPieceDuration))
            let previous = (c.stateTime - dt - delay) / Self.assemblyPieceDuration
            // Ease out with a small overshoot: pieces snap in like magnets.
            let u = t - 1
            let e = 1 + 2.4 * u * u * u + 1.4 * u * u
            let (target, angle, size) = Self.pieceTarget(piece.kind, rig: rig, look: c.look)
            let arc = sin(.pi * t) * (16 + piece.start.distance(to: target) * 0.25)
            c.pieces[k].position = Point(piece.start.x + (target.x - piece.start.x) * e,
                                         piece.start.y + (target.y - piece.start.y) * e - arc)
            var targetAngle = angle
            if !piece.kind.isBall { targetAngle = piece.startAngle + remainder(angle - piece.startAngle, 2 * .pi) }
            c.pieces[k].angle = piece.startAngle + (targetAngle - piece.startAngle) * min(1, e)
            c.pieces[k].size = piece.startSize + (size - piece.startSize) * t
            if previous < 1, t >= 1, piece.kind.isBall { burst(at: Point(target.x, target.y + size * 0.8)) }
        }
        guard c.stateTime >= c.duration else { return }
        c.pieces.removeAll()
        c.hatOn = true
        c.baseRadius = c.restRadii[0]; c.middleRadius = c.restRadii[1]; c.headRadius = c.restRadii[2]
        c.squashVelocity += 2.8
        emit(.snowmanAssembled(at: rig.head))
        sparkle(around: rig.head, floor: c.foot.y, count: 8)
        enter(&c, .idle, duration: lifeRandom.value(1.2, 2.2))
    }

    func sparkle(around p: Point, floor: Double, count: Int) {
        for _ in 0..<count where shards.count < 240 {
            let life = lifeRandom.value(0.5, 1.0)
            shards.append(IceShard(position: Point(p.x + lifeRandom.value(-10, 10), p.y + lifeRandom.value(-8, 8)),
                                   velocity: Point(lifeRandom.value(-130, 130), -lifeRandom.value(90, 260)),
                                   angle: lifeRandom.value(0, .pi * 2), spin: lifeRandom.value(-20, 20),
                                   size: lifeRandom.value(0.45, 0.9), lifetime: life, maxLifetime: life,
                                   seed: lifeRandom.unit(), floorY: floor - 0.8, floorLeft: p.x - 400, floorRight: p.x + 400))
        }
        for _ in 0..<3 { burst(at: p) }
    }

    // MARK: Hit testing

    func snowmanIndex(at p: Point) -> Int? {
        for i in snowmen.indices.reversed() where !snowmen[i].state.isBroken {
            let rig = snowmen[i].rig()
            if rig.base.distance(to: p) < rig.baseRadius + 5 || rig.middle.distance(to: p) < rig.middleRadius + 5 ||
                rig.head.distance(to: p) < rig.headRadius + 5 ||
                Point(rig.hatAnchor.x, rig.hatAnchor.y - rig.headRadius * 0.45).distance(to: p) < rig.headRadius * 0.8 {
                return i
            }
        }
        return nil
    }
}
