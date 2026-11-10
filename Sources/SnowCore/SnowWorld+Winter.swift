import Foundation

// "Living winter": window motion, icicles, thaw, thrown snowballs, finger grooves, frost, snowman life.
extension SnowWorld {
    func surfaceIndex(_ id: UInt32) -> Int? { surfaces.firstIndex { $0.geometry.id == id } }

    static func unitHash(_ value: UInt64) -> Double {
        var x = value &* 0x9E37_79B9_7F4A_7C15
        x ^= x >> 29; x = x &* 0xBF58_476D_1CE4_E5B9; x ^= x >> 32
        return Double(x >> 11) / Double(UInt64(1) << 53)
    }

    // MARK: Window motion: drag lag and shaking

    func updateSurfaceMotion(dt: Double) {
        let follow = 1 - exp(-dt / 0.045)
        let decay = exp(-dt / 0.5)
        for s in surfaces.indices where surfaces[s].geometry.id != 0 {
            let shift = surfaces[s].pendingShift
            surfaces[s].pendingShift = Point()
            var v = surfaces[s].velocity
            v.x += (shift.x / dt - v.x) * follow
            v.y += (shift.y / dt - v.y) * follow
            if abs(v.x) < 0.5, abs(v.y) < 0.5 { v = Point() }
            surfaces[s].velocity = v
            var shake = surfaces[s].shake * decay
            var signs = surfaces[s].lastSign
            // A shake is a quick series of direction reversals at speed, horizontally or vertically.
            if abs(v.x) > 220 {
                let sign = v.x > 0 ? 1 : -1
                if signs.x != 0, sign != signs.x { shake += 1 }
                signs.x = sign
            }
            if abs(v.y) > 220 {
                let sign = v.y > 0 ? 1 : -1
                if signs.y != 0, sign != signs.y { shake += 1 }
                signs.y = sign
            }
            surfaces[s].lastSign = signs
            surfaces[s].shake = shake
            if shake >= 2 {
                surfaces[s].shake = 0
                shakeOff(s)
            } else if abs(v.x) > 90 {
                dragLag(s, dt: dt)
            }
        }
    }

    /// The drift breaks up and falls off in pieces; icicles snap, balls and snowmen topple.
    func shakeOff(_ s: Int) {
        markDisturbed()
        let g = surfaces[s].geometry
        var samples: [RemovedSnowSample] = []
        var dust: [Point] = []
        let petals = layer == .petals
        var removed = 0.0
        for i in surfaces[s].depths.indices where g.exposed[i] && surfaces[s].depths[i] > (petals ? 0.3 : 0.8) {
            let x = g.x + Double(i) * SurfaceGeometry.spacing
            let old = surfaces[s].depths[i]
            let keep = old * winterRandom.value(0.03, 0.22)
            surfaces[s].depths[i] = keep; surfaces[s].packed[i] = 0
            removed += old - keep
            samples.append(RemovedSnowSample(x: x, top: g.y - old, bottom: g.y - keep))
            if dust.count < 8, i % 9 == 0 { dust.append(Point(x, g.y - old)) }
        }
        let velocity = surfaces[s].velocity
        if petals {
            // A shaken window throws its petals into the air.
            scatterPetals(from: dust, removed: removed, cursor: Point(g.x + g.width / 2, g.y + 30), velocity: velocity)
            liftLeaves(on: g.id, velocity: velocity)
            return
        }
        if !leaves.isEmpty { liftLeaves(on: g.id, velocity: velocity) }
        chunkSystem.detach(samples, surfaceID: g.id, cursor: Point(g.x + g.width / 2, g.y), velocity: velocity, tool: .shovel)
        for p in dust { burst(at: p) }
        emit(.driftShaken(at: Point(g.x + g.width / 2, g.y)))
        surfaces[s].age = 0
        for k in icicles.indices.reversed() where icicles[k].surfaceID == g.id {
            dropIcicle(k, kick: Point(velocity.x * 0.25 + winterRandom.value(-50, 50), winterRandom.value(-40, 10)))
        }
        toppleBalls(on: g.id, velocity: velocity)
        knockSnowmen(off: g.id, velocity: velocity)
    }

    func toppleBalls(on surfaceID: UInt32, velocity: Point) {
        var affected = Set(balls.filter { $0.surfaceID == surfaceID && !$0.thrown && $0.id != draggingID }.map(\.id))
        guard !affected.isEmpty else { return }
        var grew = true
        while grew {
            grew = false
            for ball in balls where !affected.contains(ball.id) {
                if let support = ball.supportingBall, affected.contains(support), ball.id != draggingID {
                    affected.insert(ball.id); grew = true
                }
            }
        }
        for i in balls.indices where affected.contains(balls[i].id) {
            balls[i].surfaceID = nil; balls[i].supportingBall = nil
            balls[i].velocity = Point(max(-420, min(420, velocity.x * 0.3)) + winterRandom.value(-110, 110),
                                      winterRandom.value(-110, -30))
            balls[i].ignoredSurfaceID = surfaceID
            balls[i].ignoreTimer = 3
        }
    }

    /// While a window is dragged, the loose top layer lags: it creeps to the trailing edge and spills off it.
    func dragLag(_ s: Int, dt: Double) {
        markDisturbed()
        let g = surfaces[s].geometry
        let vx = surfaces[s].velocity.x
        let rate = min(0.7, (abs(vx) - 90) / 1400) * dt * 5
        guard rate > 0 else { return }
        let direction = vx > 0 ? -1 : 1
        let n = surfaces[s].depths.count
        let old = surfaces[s].depths
        var next = old
        var spilled = 0.0
        for i in 0..<n where g.exposed[i] && old[i] > 0.05 && surfaces[s].packed[i] < 0.5 {
            let j = i + direction
            let amount = old[i] * rate
            if j < 0 || j >= n || !g.exposed[j] {
                let out = amount * 0.6
                next[i] -= out; spilled += out * SurfaceGeometry.spacing
            } else {
                let room = max(0, capacity(id: g.id, bin: j) * 1.35 - next[j])
                let moved = min(amount, room)
                next[i] -= moved; next[j] += moved
            }
        }
        surfaces[s].depths = next
        surfaces[s].spill += spilled
        guard surfaces[s].spill >= 14 else { return }
        if layer == .petals {
            let trailingX = direction < 0 ? g.x : g.x + g.width
            scatterPetals(from: [Point(trailingX, g.y - 2)], removed: surfaces[s].spill / SurfaceGeometry.spacing,
                          cursor: Point(trailingX - (direction < 0 ? -20 : 20), g.y), velocity: Point(vx * 0.4, 0))
            surfaces[s].spill = 0
            return
        }
        // Shed the spill as a small clump from the trailing corner.
        let thickness = min(9, surfaces[s].spill / 12)
        let trailingX = direction < 0 ? g.x : g.x + g.width
        let inward = direction < 0 ? 1.0 : -1.0
        let samples = (0..<3).map { k -> RemovedSnowSample in
            let x = trailingX + inward * Double(2 - k) * SurfaceGeometry.spacing
            return RemovedSnowSample(x: min(x, trailingX + 8), top: g.y - thickness - 0.5, bottom: g.y - 0.3)
        }.sorted { $0.x < $1.x }
        chunkSystem.detach(samples, surfaceID: g.id, cursor: Point(trailingX - inward * 20, g.y),
                           velocity: Point(vx * 0.6, 0), tool: .mitten)
        burst(at: Point(trailingX, g.y - thickness))
        surfaces[s].spill = 0
    }

    // MARK: Drift age and thaw

    func updateThaw(dt: Double) {
        // Called in batches (a few times a second): pressed snow relaxes by 0.55 % per half second.
        let packedDecay = pow(0.9945, dt / 0.5)
        for s in surfaces.indices where surfaces[s].geometry.id != 0 {
            var sum = 0.0, count = 0
            for i in surfaces[s].depths.indices where surfaces[s].geometry.exposed[i] {
                sum += surfaces[s].depths[i]; count += 1
                if surfaces[s].packed[i] > 0 {
                    surfaces[s].packed[i] = surfaces[s].packed[i] < 0.02 ? 0 : surfaces[s].packed[i] * packedDecay
                }
            }
            let mean = count > 0 ? sum / Double(count) : 0
            if mean > 2.5 { surfaces[s].age += dt } else if mean < 0.8 { surfaces[s].age = 0 }
        }
        guard configuration.melting, layer == .snow, let id = activeSurfaceID, id != 0, let s = surfaceIndex(id) else { return }
        // About 1 pt of depth per 40 s.
        let loss = dt / 40
        var remaining = 0.0
        for i in surfaces[s].depths.indices where surfaces[s].depths[i] > 0 {
            surfaces[s].depths[i] = max(0, surfaces[s].depths[i] - loss)
            remaining += surfaces[s].depths[i]
        }
        meltDropTimer -= dt
        if meltDropTimer <= 0 {
            meltDropTimer = winterRandom.value(2.5, 6)
            if remaining > 8 { spawnMeltDrop(s) }
        }
    }

    /// Diagnostics: releases a melt drop from the drift on `surfaceID` now.
    public func releaseMeltDrop(on surfaceID: UInt32) {
        if let s = surfaceIndex(surfaceID) { spawnMeltDrop(s) }
    }

    func spawnMeltDrop(_ s: Int) {
        guard drops.count < 40 else { return }
        let g = surfaces[s].geometry
        let n = surfaces[s].depths.count
        func endHasSnow(_ range: ClosedRange<Int>) -> Bool {
            range.contains { $0 >= 0 && $0 < n && g.exposed[$0] && surfaces[s].depths[$0] > 1 }
        }
        var ends: [Bool] = []   // false = left, true = right
        if g.exposed[0], endHasSnow(0...6) { ends.append(false) }
        if g.exposed[n - 1], endHasSnow((n - 7)...(n - 1)) { ends.append(true) }
        guard !ends.isEmpty else { return }
        let right = ends[Int(winterRandom.unit() * Double(ends.count)) % ends.count]
        let edgeX = right ? g.x + g.width : g.x
        guard edgeX > -4, edgeX < width + 4 else { return }
        let radius = winterRandom.value(2.0, 2.8)
        if winterRandom.unit() < 0.65 {
            // Runs down the window's side edge, following the rounded corner first.
            drops.append(WaterDrop(position: Point(edgeX, g.y + 2), velocity: Point(), radius: radius, lifetime: 40,
                                   surfaceID: g.id, offset: Point(right ? g.width : 0, 1.5),
                                   stuck: winterRandom.value(0.3, 0.9), hang: 0, sourceSurfaceID: g.id))
        } else {
            let x = right ? g.x + g.width - SurfaceGeometry.cornerRadius * 0.55 : g.x + SurfaceGeometry.cornerRadius * 0.55
            drops.append(WaterDrop(position: Point(x, g.y + 2), velocity: Point(), radius: radius, lifetime: 8,
                                   surfaceID: nil, offset: Point(), stuck: 0, hang: winterRandom.value(0.4, 0.9),
                                   sourceSurfaceID: g.id))
        }
    }

    func updateDrops(dt: Double) {
        guard !drops.isEmpty else { return }
        let r = SurfaceGeometry.cornerRadius
        var survivors: [WaterDrop] = []
        survivors.reserveCapacity(drops.count)
        for var drop in drops {
            drop.lifetime -= dt
            if let id = drop.surfaceID {
                guard let s = surfaceIndex(id) else {
                    drop.surfaceID = nil; survivors.append(drop); continue
                }
                let g = surfaces[s].geometry
                // Stick-slip: water beads, pauses, then runs.
                if drop.stuck > 0 {
                    drop.stuck -= dt
                    drop.velocity.y *= exp(-14 * dt)
                } else {
                    drop.velocity.y = min(75, drop.velocity.y + 140 * dt)
                    if winterRandom.unit() < dt * 0.9 { drop.stuck = winterRandom.value(0.15, 0.8) }
                }
                drop.offset.y += drop.velocity.y * dt
                if drop.onFace {
                    // Rain drop running down the glass with a slight wander; it dries out on the way.
                    let wobble = sin(drop.offset.y * 0.13 + drop.radius * 9) * 0.9
                    drop.position = Point(g.x + drop.offset.x + wobble, g.y + drop.offset.y)
                    if drop.lifetime > 0, g.height <= 0 || drop.offset.y < g.height - 8 { survivors.append(drop) }
                    continue
                }
                let t = drop.offset.y
                let inset = t < r ? r - sqrt(max(0, r * r - (r - t) * (r - t))) : 0
                let right = drop.offset.x > 0
                drop.position = Point(right ? g.x + g.width - inset - 0.8 : g.x + inset + 0.8, g.y + t)
                let bottom = g.height > 0 ? g.height - r * 0.4 : 140
                if t >= bottom {
                    drop.surfaceID = nil; drop.sourceSurfaceID = id
                    drop.velocity = Point(0, max(25, drop.velocity.y)); drop.lifetime = min(drop.lifetime, 6)
                }
            } else if drop.hang > 0 {
                drop.hang -= dt
            } else {
                let before = drop.position.y
                drop.velocity.y += 900 * dt
                drop.position.x += drop.velocity.x * dt
                drop.position.y += drop.velocity.y * dt
                let landed = surfaces.contains { surface in
                    guard surface.geometry.id != drop.sourceSurfaceID, let top = surface.height(at: drop.position.x) else { return false }
                    return before <= top && drop.position.y >= top
                }
                if landed || drop.position.y > height + 10 { continue }
            }
            if drop.lifetime > 0 { survivors.append(drop) }
        }
        drops = survivors
    }

    // MARK: Icicles

    /// y of the edge an icicle hangs from: the window top (under the drift) or its bottom edge.
    public func icicleRootY(_ icicle: Icicle, _ g: SurfaceGeometry) -> Double {
        icicle.onBottom ? g.y + g.height : g.y
    }

    func icicleIndex(at p: Point) -> Int? {
        for k in icicles.indices.reversed() where icicles[k].length > 2.5 {
            guard let s = surfaceIndex(icicles[k].surfaceID) else { continue }
            let g = surfaces[s].geometry
            let x = g.x + icicles[k].fraction * g.width
            let half = max(5, icicles[k].width * 0.5 + 3)
            let root = icicleRootY(icicles[k], g)
            if abs(p.x - x) <= half, p.y >= root - 3, p.y <= root + icicles[k].length + 5 { return k }
        }
        return nil
    }

    /// Breaks the icicle under `p` (click): it falls, spins and shatters on the next surface.
    @discardableResult public func breakIcicle(at p: Point) -> Bool {
        guard let k = icicleIndex(at: p) else { return false }
        emit(.icicleBroke(at: p))
        dropIcicle(k, kick: Point(winterRandom.value(-35, 35), -10))
        return true
    }

    func dropIcicle(_ k: Int, kick: Point) {
        let icicle = icicles.remove(at: k)
        guard let s = surfaceIndex(icicle.surfaceID), icicle.length > 1.5 else { return }
        let g = surfaces[s].geometry
        let root = Point(g.x + icicle.fraction * g.width, icicleRootY(icicle, g))
        let spin = winterRandom.value(1.5, 4.5) * (winterRandom.unit() < 0.5 ? -1 : 1)
        fallingIcicles.append(FallingIcicle(position: Point(root.x, root.y + icicle.length / 2), velocity: kick,
                                            angle: 0, angularVelocity: spin, length: icicle.length, width: icicle.width,
                                            seed: icicle.seed, sourceSurfaceID: icicle.surfaceID, lifetime: 6))
    }

    func updateIcicles(dt: Double) {
        guard configuration.icicles else {
            if !icicles.isEmpty { icicles.removeAll() }
            return
        }
        // Outside winter icicles never grow; the ones left melt away within seconds.
        guard configuration.season == .winter else { meltIcicles(dt: dt); return }
        let scale = max(0, icicleTimeScale)
        if step % 15 == 0 {
            var ages: [UInt32: Double] = [:]
            for surface in surfaces where surface.geometry.id != 0 {
                ages[surface.geometry.id] = (windowWinterAge[surface.geometry.id] ?? 0) + dt * 15
            }
            windowWinterAge = ages
        }
        var k = icicles.count - 1
        while k >= 0 {
            defer { k -= 1 }
            let icicle = icicles[k]
            guard let s = surfaceIndex(icicle.surfaceID) else { icicles.remove(at: k); continue }
            let g = surfaces[s].geometry
            let x = g.x + icicle.fraction * g.width
            var support = 0.0
            if icicle.onBottom {
                // Eaves icicles need no drift, only a visible bottom edge.
                guard bottomEdgeVisible(s, x: x) else { icicles.remove(at: k); continue }
                support = 3
            } else {
                guard let bin = g.bin(at: x), g.exposed[bin] else { icicles.remove(at: k); continue }
                let lo = max(0, bin - 1), hi = min(surfaces[s].depths.count - 1, bin + 1)
                for j in lo...hi { support += surfaces[s].depths[j] }
                support /= Double(hi - lo + 1)
            }
            if support < 0.8 {
                // The drift that held it was cleared: the icicle snaps off.
                dropIcicle(k, kick: Point(winterRandom.value(-25, 25), 0)); continue
            }
            if configuration.melting && activeSurfaceID == g.id {
                // The active window thaws a little: icicles still grow, at half speed, and drip.
                if support > 2 {
                    icicles[k].length = min(icicle.targetLength, icicle.length + icicle.growthSpeed * 0.5 * dt * scale)
                }
                icicles[k].drip += dt * winterRandom.value(0.06, 0.2)
                if icicles[k].drip >= 1 {
                    icicles[k].drip = 0
                    if drops.count < 40 {
                        drops.append(WaterDrop(position: Point(x, icicleRootY(icicles[k], g) + icicles[k].length + 1), velocity: Point(),
                                               radius: winterRandom.value(1.1, 1.6), lifetime: 6, surfaceID: nil,
                                               offset: Point(), stuck: 0, hang: 0, sourceSurfaceID: g.id))
                    }
                }
            } else {
                if support > 2 {
                    icicles[k].length = min(icicle.targetLength, icicle.length + icicle.growthSpeed * dt * scale)
                }
                // A frozen bead rests at the tip.
                let rest = 0.25 + 0.35 * icicle.seed
                icicles[k].drip += (rest - icicle.drip) * min(1, dt * 0.5)
            }
        }
        guard step % 30 == 0, icicles.count < 40 else { return }
        spawnEavesIcicles(scale: scale)
        for s in surfaces.indices where surfaces[s].geometry.id != 0 && surfaces[s].age * scale > 75 {
            let g = surfaces[s].geometry
            // No icicles over the Dock: they would hang over its icons and take their clicks.
            if icicleFreeSurfaceIDs.contains(g.id) { continue }
            guard g.width > 60 else { continue }
            let present = icicles.reduce(0) { $0 + ($1.surfaceID == g.id ? 1 : 0) }
            guard present < max(1, min(6, Int(g.width / 110))), winterRandom.unit() < min(1, 0.05 * scale) else { continue }
            let margin = SurfaceGeometry.cornerRadius * 0.75 / g.width
            for _ in 0..<4 {
                let u = winterRandom.value(margin, 1 - margin)
                let x = g.x + u * g.width
                guard x > 2, x < width - 2, let bin = g.bin(at: x), g.exposed[bin], surfaces[s].depths[bin] > 4,
                      !icicles.contains(where: { $0.surfaceID == g.id && abs($0.fraction - u) * g.width < 16 }) else { continue }
                // Mostly short, a few long ones.
                let target = 4 + 24 * pow(winterRandom.unit(), 1.6)
                icicles.append(Icicle(id: nextWinterID, surfaceID: g.id, fraction: u, length: 0.6, targetLength: target,
                                      width: 3 + target * 0.17 + winterRandom.value(0, 1.5), seed: winterRandom.unit(),
                                      drip: 0, growthSpeed: winterRandom.value(0.05, 0.11)))
                nextWinterID += 1
                break
            }
        }
    }

    func updateIce(dt: Double) {
        if !fallingIcicles.isEmpty {
            var survivors: [FallingIcicle] = []
            for var piece in fallingIcicles {
                let before = piece.lowest
                piece.lifetime -= dt
                piece.velocity.y += 980 * dt
                piece.position.x += piece.velocity.x * dt
                piece.position.y += piece.velocity.y * dt
                piece.angle += piece.angularVelocity * dt
                guard piece.lifetime > 0, piece.position.y < height + 60 else { continue }
                let after = piece.lowest
                let end = piece.root.y > piece.tip.y ? piece.root : piece.tip
                if piece.velocity.y > 0, let landing = surfaces.first(where: { surface in
                    guard surface.geometry.id != piece.sourceSurfaceID, let top = surface.height(at: end.x) else { return false }
                    return before <= top && after >= top
                }), let top = landing.height(at: end.x) {
                    shatter(piece, at: Point(end.x, top), on: landing.geometry)
                } else {
                    survivors.append(piece)
                }
            }
            fallingIcicles = survivors
        }
        guard !shards.isEmpty else { return }
        var kept: [IceShard] = []
        kept.reserveCapacity(shards.count)
        for var shard in shards {
            shard.lifetime -= dt
            guard shard.lifetime > 0 else { continue }
            let onFloor = shard.position.x >= shard.floorLeft && shard.position.x <= shard.floorRight
            let resting = onFloor && shard.velocity.y == 0 && shard.position.y >= shard.floorY - 0.01
            if resting {
                shard.velocity.x *= exp(-5 * dt)
            } else {
                shard.velocity.y += 820 * dt
            }
            shard.position.x += shard.velocity.x * dt
            shard.position.y += shard.velocity.y * dt
            shard.angle += shard.spin * dt
            if onFloor, shard.velocity.y > 0, shard.position.y > shard.floorY {
                shard.position.y = shard.floorY
                shard.velocity.y *= -0.32; shard.velocity.x *= 0.55; shard.spin *= 0.45
                if abs(shard.velocity.y) < 28 { shard.velocity.y = 0 }
            }
            if shard.position.y < height + 20 { kept.append(shard) }
        }
        shards = kept
    }

    func shatter(_ piece: FallingIcicle, at p: Point, on landing: SurfaceGeometry) {
        let count = min(18, max(7, Int(piece.length / 1.8)))
        for _ in 0..<count where shards.count < 240 {
            let life = winterRandom.value(0.9, 1.9)
            shards.append(IceShard(position: Point(p.x + winterRandom.value(-3, 3), p.y - winterRandom.value(0.5, 2.5)),
                                   velocity: Point(winterRandom.value(-150, 150) + piece.velocity.x * 0.25,
                                                   -winterRandom.value(60, 240)),
                                   angle: winterRandom.value(0, .pi * 2), spin: winterRandom.value(-26, 26),
                                   size: winterRandom.value(0.7, 1.9) * (0.6 + piece.width / 10), lifetime: life,
                                   maxLifetime: life, seed: winterRandom.unit(), floorY: p.y - 0.8,
                                   floorLeft: landing.x, floorRight: landing.x + landing.width))
        }
        burst(at: p)
    }

    // MARK: Thrown snowballs and splats

    func releaseVelocity(at time: Double) -> Point? {
        guard let last = dragSamples.last, time - last.time < 0.09,
              let first = dragSamples.first(where: { last.time - $0.time <= 0.1 }) else { return nil }
        let span = last.time - first.time
        guard span > 0.008 else { return nil }
        return Point((last.point.x - first.point.x) / span, (last.point.y - first.point.y) / span)
    }

    func throwBall(_ b: Int, velocity: Point) {
        let speed = hypot(velocity.x, velocity.y)
        let limit = min(1, 2600 / max(speed, 1))
        balls[b].thrown = true
        balls[b].velocity = Point(velocity.x * limit, velocity.y * limit)
        balls[b].flight = 0
        balls[b].flightDuration = min(0.75, max(0.35, 0.3 + speed / 5000))
        balls[b].surfaceID = nil; balls[b].supportingBall = nil
    }

    /// Throws a new snowball (demos and checks; the UI throws by releasing a held ball with speed).
    @discardableResult public func throwSnowball(from p: Point, velocity: Point, radius: Double = 10) -> UInt64 {
        let ball = Snowball(id: nextBallID, position: p, radius: radius)
        nextBallID += 1
        balls.append(ball)
        throwBall(balls.count - 1, velocity: velocity)
        return ball.id
    }

    /// Returns true when the ball splatted and must be removed.
    func flyThrownBall(_ b: Int, dt: Double) -> Bool {
        var ball = balls[b]
        let beforeBottom = ball.position.y + ball.radius * ball.depthScale
        ball.velocity.y += 1250 * dt
        ball.velocity.x *= exp(-0.3 * dt)
        ball.position.x += ball.velocity.x * dt
        ball.position.y += ball.velocity.y * dt
        ball.flight = min(1, ball.flight + dt / ball.flightDuration)
        balls[b] = ball
        let r = ball.radius * ball.depthScale
        if hitSnowman(with: ball, radius: r) { return true }
        if ball.velocity.y > 0 {
            for surface in surfaces where surface.geometry.id != 0 {
                guard let top = surface.height(at: ball.position.x), beforeBottom <= top, ball.position.y + r >= top else { continue }
                // Lands in the drift on a window's top edge.
                if snowSettles {
                    depositChunk(SnowChunkImpact(position: Point(ball.position.x, top), surfaceID: surface.geometry.id,
                                                 area: .pi * r * r * 0.7))
                }
                for _ in 0..<5 { burst(at: Point(ball.position.x, top)) }
                return true
            }
        }
        if ball.position.y + r >= height - 2 {
            makeSplat(at: Point(ball.position.x, height - 2 - r * 0.45), radius: r * 1.8)
            return true
        }
        if ball.position.x < r || ball.position.x > width - r || ball.position.y < r || ball.flight >= 1 {
            makeSplat(at: Point(min(width - r, max(r, ball.position.x)), min(height - r, max(r, ball.position.y))),
                      radius: r * 2.0)
            return true
        }
        return false
    }

    func makeSplat(at p: Point, radius: Double) {
        var target: Int?
        for i in surfaces.indices where surfaces[i].geometry.id != 0 && surfaces[i].geometry.faceContains(p) {
            if target == nil || surfaces[i].geometry.order < surfaces[target!].geometry.order { target = i }
        }
        guard let index = target ?? surfaceIndex(0) else { return }
        let g = surfaces[index].geometry
        if splats.count >= 24 { splats.removeFirst() }
        splats.append(SnowSplat(id: nextWinterID, surfaceID: g.id, offset: Point(p.x - g.x, p.y - g.y), radius: radius,
                                age: 0, seed: winterRandom.unit(), angle: winterRandom.value(-0.5, 0.5), slid: 0, slideSpeed: 0))
        nextWinterID += 1
        emit(.snowballSplat(at: p))
        for _ in 0..<6 { burst(at: Point(p.x + winterRandom.value(-radius, radius) * 0.5, p.y + winterRandom.value(-radius, radius) * 0.4)) }
    }

    func updateSplats(dt: Double) {
        guard !splats.isEmpty else { return }
        var k = splats.count - 1
        while k >= 0 {
            defer { k -= 1 }
            splats[k].age += dt
            guard let s = surfaceIndex(splats[k].surfaceID), splats[k].age < 9.5 else { splats.remove(at: k); continue }
            let g = surfaces[s].geometry
            if splats[k].age > 3.2 {
                // Wet snow lets go of the glass and slides down, slowly at first.
                splats[k].slideSpeed = min(34, splats[k].slideSpeed + 7 * dt)
                var step = splats[k].slideSpeed * dt
                if g.id == 0 { step = min(step, max(0, -splats[k].offset.y - splats[k].radius * 0.45)) }
                splats[k].offset.y += step; splats[k].slid += step
            }
            if g.id != 0, g.height > 0, splats[k].offset.y - splats[k].radius * 0.3 > g.height { splats.remove(at: k) }
        }
    }

    // MARK: Finger grooves

    func driftUnder(_ p: Point) -> Bool {
        guard layer == .snow else { return false }
        return surfaces.contains { surface in
            guard let i = surface.geometry.bin(at: p.x), surface.geometry.exposed[i], surface.depths[i] > 1 else { return false }
            return p.y > surface.geometry.y - surface.depths[i] - 8 && p.y < surface.geometry.y + 3
        }
    }

    @discardableResult public func beginCarve(at p: Point) -> Bool {
        guard driftUnder(p) else { return false }
        carving = true; lastCarve = p
        stampGroove(at: p, direction: 0)
        return true
    }

    public func carve(to p: Point) {
        markDisturbed()
        guard carving else { return }
        let distance = p.distance(to: lastCarve)
        guard distance > 0.25 else { return }
        let steps = max(1, Int(ceil(distance / 2)))
        let direction = abs(p.x - lastCarve.x) > abs(p.y - lastCarve.y) * 0.5 ? (p.x > lastCarve.x ? 1.0 : -1.0) : 0
        for k in 1...steps {
            let t = Double(k) / Double(steps)
            stampGroove(at: Point(lastCarve.x + (p.x - lastCarve.x) * t, lastCarve.y + (p.y - lastCarve.y) * t),
                        direction: direction)
        }
        lastCarve = p
    }

    public func endCarve() { carving = false }

    /// Presses a round fingertip (radius 5 pt) into the drift. Displaced snow forms packed walls.
    func stampGroove(at p: Point, direction: Double) {
        let r = 5.0
        for s in surfaces.indices {
            let g = surfaces[s].geometry
            guard p.y < g.y + 2, p.y > g.y - configuration.maxDepth - 14,
                  p.x > g.x - r, p.x < g.x + g.width + r else { continue }
            let n = surfaces[s].depths.count
            let center = Int(((p.x - g.x) / SurfaceGeometry.spacing).rounded())
            var removed = 0.0
            for i in max(0, center - 2)...min(n - 1, max(0, center + 2)) where g.exposed[i] {
                let dx = g.x + Double(i) * SurfaceGeometry.spacing - p.x
                guard abs(dx) < r else { continue }
                let bottom = p.y + sqrt(r * r - dx * dx) * 0.8
                let target = max(0, g.y - bottom)
                if surfaces[s].depths[i] > target {
                    removed += surfaces[s].depths[i] - target
                    surfaces[s].depths[i] = target
                }
                surfaces[s].packed[i] = 1
            }
            guard removed > 0 else { continue }
            let left = Int(floor((p.x - r - g.x) / SurfaceGeometry.spacing))
            let right = Int(ceil((p.x + r - g.x) / SurfaceGeometry.spacing))
            // Pressing down builds walls on both sides; dragging pushes a berm ahead. The rest is compacted.
            let shares: [(Int, Double)] = direction == 0 ? [(left, 0.32), (right, 0.32)]
                : [(direction > 0 ? right : left, 0.5)]
            for (index, share) in shares where index >= 0 && index < n && g.exposed[index] {
                let limit = capacity(id: g.id, bin: index) + 5
                surfaces[s].depths[index] = min(limit, surfaces[s].depths[index] + removed * share)
                surfaces[s].packed[index] = 1
            }
            if removed > 2, winterRandom.unit() < 0.35 { burst(at: Point(p.x, p.y)) }
        }
    }

    // MARK: Frost

    /// `seconds`: since any input event; `sinceKeyOrClick`: since a key press, click or scroll.
    public func setInputIdle(seconds: Double, sinceKeyOrClick: Double) {
        inputIdle = max(0, seconds); strongInputAge = max(0, sinceKeyOrClick)
    }

    /// Cursor position for snowman eyes and frost melting.
    public func setPointer(_ p: Point?) {
        if let p, let old = pointer {
            let moved = p.distance(to: old)
            if moved > 0.5 {
                pointerTravel += min(moved, 200)
                meltFrost(around: p)
                if !leaves.isEmpty { rustleLeaves(around: p, moved: Point(p.x - old.x, p.y - old.y)) }
            }
        }
        pointer = p
    }

    /// Diagnostics: sets frost growth directly.
    public func forceFrost(level: Double) {
        frostLevel = min(1, max(0, level))
        prepareFrost()
    }

    func prepareFrost() {
        guard frostSegments.isEmpty else { return }
        frostSegments = FrostPattern.generate(width: width, height: height, seed: frostSeed)
        frostColumns = Int(ceil(width / Self.frostCell)) + 1
        frostMelt = Array(repeating: 0, count: frostColumns * (Int(ceil(height / Self.frostCell)) + 1))
    }

    func updateFrost(dt: Double) {
        guard configuration.frost else {
            frostLevel = 0
            return
        }
        // Frost is winter-only: outside winter it thaws away over a couple of seconds.
        guard configuration.season == .winter else {
            if frostLevel > 0 { frostLevel = max(0, frostLevel - dt / 2) }
            return
        }
        pointerTravel *= exp(-dt / 1.5)
        if strongInputAge < 0.75 || pointerTravel > 1400 {
            frostLevel = max(0, frostLevel - dt / 3)
        } else if inputIdle >= frostDelay {
            frostLevel = min(1, frostLevel + dt / max(1, frostGrowthDuration))
            if !frostMelt.isEmpty {
                let thaw = Float(dt / 25)
                for i in frostMelt.indices where frostMelt[i] > 0 { frostMelt[i] = max(0, frostMelt[i] - thaw) }
            }
        }
        if frostLevel > 0 { prepareFrost() } else if !frostMelt.isEmpty, frostMelt.contains(where: { $0 > 0 }) {
            frostMelt = Array(repeating: 0, count: frostMelt.count)
        }
    }

    func meltFrost(around p: Point) {
        guard frostLevel > 0, !frostMelt.isEmpty else { return }
        let radius = 64.0, cell = Self.frostCell
        let rows = frostMelt.count / frostColumns
        let c0 = max(0, Int((p.x - radius) / cell)), c1 = min(frostColumns - 1, Int((p.x + radius) / cell) + 1)
        let r0 = max(0, Int((p.y - radius) / cell)), r1 = min(rows - 1, Int((p.y + radius) / cell) + 1)
        guard c0 <= c1, r0 <= r1 else { return }
        for row in r0...r1 {
            for column in c0...c1 {
                let d = hypot(Double(column) * cell - p.x, Double(row) * cell - p.y) / radius
                guard d < 1 else { continue }
                let value = Float(1 - smoothstep(0.5, 1, d))
                let index = row * frostColumns + column
                if value > frostMelt[index] { frostMelt[index] = value }
            }
        }
    }

    /// Cursor-melt grid (20 pt cells); changes when the cursor melts frost or the holes freeze over.
    public var frostMeltField: [Float] { frostMelt }

    /// 0 = frosted, 1 = melted clear by the cursor. Bilinear over a 20 pt grid.
    public func frostClearance(at p: Point) -> Double {
        guard !frostMelt.isEmpty else { return 0 }
        let rows = frostMelt.count / frostColumns
        let fx = min(Double(frostColumns - 1), max(0, p.x / Self.frostCell))
        let fy = min(Double(rows - 1), max(0, p.y / Self.frostCell))
        let x0 = min(frostColumns - 2, Int(fx)), y0 = min(rows - 2, Int(fy))
        guard x0 >= 0, y0 >= 0 else { return Double(frostMelt[0]) }
        let tx = fx - Double(x0), ty = fy - Double(y0)
        let a = Double(frostMelt[y0 * frostColumns + x0]), b = Double(frostMelt[y0 * frostColumns + x0 + 1])
        let c = Double(frostMelt[(y0 + 1) * frostColumns + x0]), d = Double(frostMelt[(y0 + 1) * frostColumns + x0 + 1])
        return (a * (1 - tx) + b * tx) * (1 - ty) + (c * (1 - tx) + d * tx) * ty
    }

    // MARK: Snowman life

    func updateSnowmen(dt: Double) {
        updateLivingSnowmen(dt: dt)
        guard let pointer, balls.count >= 3 else { return }
        for head in snowmanHeads {
            guard let i = balls.firstIndex(where: { $0.id == head.id }) else { continue }
            let dx = pointer.x - head.position.x
            let target = dx < -head.radius * 0.4 ? -1.0 : (dx > head.radius * 0.4 ? 1.0 : balls[i].facing)
            balls[i].facing += (target - balls[i].facing) * min(1, dt * 5)
        }
    }

    /// 0 = eyes open … 1 = closed. Each snowman blinks every few seconds for ~120 ms, sometimes twice.
    public func blink(for ball: Snowball) -> Double { blinkValue(id: ball.id) }

    func blinkValue(id: UInt64) -> Double {
        let h = Self.unitHash(id)
        let period = 3.2 + 2.6 * h
        let t = (elapsed + h * 17).truncatingRemainder(dividingBy: period)
        let duration = 0.12
        if t < duration { return sin(.pi * t / duration) }
        if h > 0.55, t > 0.24, t < 0.24 + duration { return sin(.pi * (t - 0.24) / duration) }
        return 0
    }

    /// Direction from the ball to the cursor, length 0…1 (saturates ~240 pt away).
    public func gaze(for ball: Snowball) -> Point {
        guard let pointer else { return Point() }
        let dx = pointer.x - ball.position.x, dy = pointer.y - ball.position.y
        let d = hypot(dx, dy)
        guard d > 0.001 else { return Point() }
        let s = min(1, d / 240) / d
        return Point(dx * s, dy * s)
    }

    // MARK: Eaves icicles (bottom edges)

    /// The bottom edge at `x` is on screen and not covered by a window in front.
    func bottomEdgeVisible(_ s: Int, x: Double) -> Bool {
        let g = surfaces[s].geometry
        let y = g.y + g.height + 0.5
        guard g.id != 0, x > g.x + 6, x < g.x + g.width - 6, x > 2, x < width - 2,
              y > topInset + 4, y < height - 6 else { return false }
        for other in surfaces where other.geometry.id != 0 && other.geometry.order < g.order {
            let o = other.geometry
            if x >= o.x, x <= o.x + o.width, y >= o.y, y <= o.y + o.height { return false }
        }
        return true
    }

    /// Icicles along the bottom edges of windows: they need no drift, just a long enough winter.
    /// Few per window (≤ 5), mostly short, a couple long; Dock and the screen floor get none.
    func spawnEavesIcicles(scale: Double) {
        guard configuration.season == .winter else { return }
        for s in surfaces.indices where surfaces[s].geometry.id != 0 {
            let g = surfaces[s].geometry
            guard g.width > 80, !icicleFreeSurfaceIDs.contains(g.id), eavesAge(g.id) * scale > 45 else { continue }
            let present = icicles.reduce(0) { $0 + ($1.surfaceID == g.id && $1.onBottom ? 1 : 0) }
            guard present < max(1, min(5, Int(g.width / 140))), winterRandom.unit() < min(1, 0.06 * scale) else { continue }
            let margin = max(SurfaceGeometry.cornerRadius + 6, 20) / g.width
            for _ in 0..<4 {
                let u = winterRandom.value(margin, 1 - margin)
                let x = g.x + u * g.width
                guard bottomEdgeVisible(s, x: x),
                      !icicles.contains(where: { $0.surfaceID == g.id && $0.onBottom && abs($0.fraction - u) * g.width < 18 }) else { continue }
                let target = 5 + 26 * pow(winterRandom.unit(), 1.5)
                icicles.append(Icicle(id: nextWinterID, surfaceID: g.id, fraction: u, length: 0.6, targetLength: target,
                                      width: 3 + target * 0.17 + winterRandom.value(0, 1.5), seed: winterRandom.unit(),
                                      drip: 0, growthSpeed: winterRandom.value(0.05, 0.11), onBottom: true))
                nextWinterID += 1
                break
            }
        }
    }

    /// Seconds this window has been on screen in winter (kept per id, survives drift clearing).
    func eavesAge(_ id: UInt32) -> Double {
        windowWinterAge[id] ?? 0
    }

    // MARK: Snowballs at the snowman

    /// A thrown snowball that reaches a living snowman: a splat on him, then a reaction by speed —
    /// a soft hit makes him flinch and hop, a hard one knocks him off his window, a very hard one
    /// (or a headshot at speed) breaks him apart; he reassembles as usual.
    func hitSnowman(with ball: Snowball, radius r: Double) -> Bool {
        for c in snowmen where !c.state.isBroken && heldSnowmanID != c.id {
            let height = 2 * (c.baseRadius + c.middleRadius + c.headRadius) * 0.92
            let top = c.foot.y - height
            let y = min(c.foot.y, max(top, ball.position.y))
            // Distance to the body's axis, with the body getting narrower towards the head.
            let t = (c.foot.y - y) / max(1, height)
            let bodyRadius = c.baseRadius * (1 - t) + c.headRadius * t
            guard abs(ball.position.x - c.foot.x) < bodyRadius + r * 0.8,
                  ball.position.y > top - r, ball.position.y < c.foot.y + r else { continue }
            let speed = hypot(ball.velocity.x, ball.velocity.y)
            let headshot = t > 0.72
            let hit = Point(ball.position.x, ball.position.y)
            for _ in 0..<6 { burst(at: hit) }
            emit(.snowballSplat(at: hit))
            let push = Point(ball.velocity.x * 0.35, min(-60, ball.velocity.y * 0.2))
            if speed > 1500 || (headshot && speed > 1000) {
                snowmanPerform(.shatter(velocity: push), id: c.id)
            } else if speed > 800, c.surfaceID != nil, c.surfaceID != 0 {
                snowmanPerform(.knockOff(velocity: push), id: c.id)
            } else {
                snowmanPerform(.hop, id: c.id)
            }
            return true
        }
        return false
    }
}
