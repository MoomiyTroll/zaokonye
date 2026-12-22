import Combine
import CoreGraphics
import Foundation

/// Снег внутри шара: хлопья тонут в «жидкости», ложатся на дно горкой,
/// а встряска поднимает их вихрем, сила которого зависит от того, как трясли окно.
@MainActor
final class SnowGlobeSim: ObservableObject {
    struct Flake {
        var position: CGPoint
        var velocity: CGVector
        var radius: CGFloat
        var settled: Bool
        var bin: Int
        /// Насколько сильная встряска нужна, чтобы сорвать хлопья со дна (0…1).
        var grip: CGFloat
        var phase: CGFloat
    }

    /// Внутренний радиус шара (центр — начало координат, y вниз).
    let radius: CGFloat
    private(set) var flakes: [Flake] = []
    /// 0 — покой, ~1 — хорошая встряска.
    private(set) var energy: CGFloat = 0
    private(set) var time: Double = 0
    /// Направление и сила вращения вихря.
    private var spin: CGFloat = 1
    private var bins: [CGFloat]
    private let binWidth: CGFloat = 3
    private var lastTimestamp: Double?
    private var random = SeededRandom(seed: 0x6105E)

    /// true — ничего не движется, анимацию можно остановить.
    @Published private(set) var resting = true
    /// Автопауза или снег выключен: шар замирает.
    @Published var paused = false {
        didSet { if paused != oldValue { lastTimestamp = nil } }
    }

    init(radius: CGFloat, count: Int = 170) {
        self.radius = radius
        bins = Array(repeating: 0, count: Int((radius * 2 / binWidth).rounded(.up)) + 1)
        for _ in 0..<count {
            let x = (CGFloat(random.next()) * 2 - 1) * radius * 0.72
            var flake = Flake(position: CGPoint(x: x, y: 0), velocity: .zero,
                              radius: 0.7 + CGFloat(random.next() * random.next()) * 1.35,
                              settled: false, bin: 0, grip: 0.06 + CGFloat(random.next()) * 0.32,
                              phase: CGFloat(random.next()) * .pi * 2)
            settle(&flake)
            flakes.append(flake)
        }
    }

    /// Поверхность снега на дне: горка-эллипс плюс то, что насыпалось.
    func ground(at x: CGFloat) -> CGFloat {
        moundTop(at: x) - bins[bin(for: x)]
    }

    /// Верх горки без насыпанного снега.
    func moundTop(at x: CGFloat) -> CGFloat {
        let a = radius * 1.08, b = radius * 0.34, center = radius * 0.86
        let u = min(1, abs(x) / a)
        return center - b * sqrt(1 - u * u)
    }

    // MARK: Input

    /// Окно сдвинули: `delta` — изменение скорости окна (pt/s, y вниз).
    /// Хлопья по инерции отстают от стекла, вихрь крутится в сторону рывка.
    func shake(velocityChange delta: CGVector) {
        let magnitude = hypot(delta.dx, delta.dy)
        guard magnitude > 1 else { return }
        energy = min(1.8, energy + magnitude / 2200)
        if abs(delta.dx) > abs(delta.dy) * 0.3 { spin = delta.dx > 0 ? -1 : 1 }
        let kick = min(magnitude, 2600) / magnitude * 0.12
        for i in flakes.indices {
            if flakes[i].settled, energy < flakes[i].grip { continue }
            lift(i)
            flakes[i].velocity.dx -= delta.dx * kick * (0.7 + CGFloat(random.next()) * 0.6)
            flakes[i].velocity.dy -= delta.dy * kick * (0.7 + CGFloat(random.next()) * 0.6)
        }
        wake()
    }

    /// Щелчок без перетаскивания — лёгкое покачивание.
    func gentleShake() {
        energy = min(1.8, energy + 0.42)
        spin = random.next() < 0.5 ? -1 : 1
        for i in flakes.indices where !flakes[i].settled || energy > flakes[i].grip {
            lift(i)
            flakes[i].velocity.dy -= 40 + CGFloat(random.next()) * 60
            flakes[i].velocity.dx += (CGFloat(random.next()) - 0.5) * 50
        }
        wake()
    }

    // MARK: Simulation

    /// Продвигает мир к моменту `timestamp` (секунды, монотонно).
    func step(to timestamp: Double) {
        guard !paused else { return }
        let dt = min(1.0 / 30, max(0, timestamp - (lastTimestamp ?? timestamp)))
        lastTimestamp = timestamp
        guard dt > 0 else { return }
        advance(CGFloat(dt))
    }

    func advance(_ dt: CGFloat) {
        time += Double(dt)
        let gravity: CGFloat = 46
        let drag = 1 - exp(-dt * 2.4)
        let swirl = energy * 150
        var moving = 0
        for i in flakes.indices {
            if flakes[i].settled {
                if energy > flakes[i].grip + 0.25 { lift(i); flakes[i].velocity.dy = -30 * energy } else { continue }
            }
            moving += 1
            var f = flakes[i]
            let distance = max(8, hypot(f.position.x, f.position.y))
            // Вихрь: касательная скорость + подъём вдоль стенок, как в настоящем шаре.
            let tangent = CGVector(dx: -f.position.y / distance * spin, dy: f.position.x / distance * spin)
            let wall = min(1, distance / radius)
            var fluid = CGVector(dx: tangent.dx * swirl * wall, dy: tangent.dy * swirl * wall - energy * 26 * wall)
            // Лёгкое покачивание хлопьев.
            fluid.dx += sin(CGFloat(time) * 1.7 + f.phase) * 6
            f.velocity.dx += (fluid.dx - f.velocity.dx) * drag
            f.velocity.dy += (fluid.dy - f.velocity.dy) * drag + gravity * f.radius.squareRoot() * dt * 0.8
            f.position.x += f.velocity.dx * dt
            f.position.y += f.velocity.dy * dt
            // Стекло.
            let limit = radius - f.radius - 1
            let d = hypot(f.position.x, f.position.y)
            if d > limit {
                let nx = f.position.x / d, ny = f.position.y / d
                f.position = CGPoint(x: nx * limit, y: ny * limit)
                let along = f.velocity.dx * nx + f.velocity.dy * ny
                if along > 0 { f.velocity.dx -= along * nx * 1.4; f.velocity.dy -= along * ny * 1.4 }
                // По нижней половине стекла хлопья соскальзывают к центру, а не липнут к стенке.
                if ny > 0 { f.velocity.dx -= nx * 30 * dt * 60 * 0.05 }
            }
            // Дно.
            let glassBottom = sqrt(max(0, limit * limit - f.position.x * f.position.x)) - 0.5
            let floor = min(ground(at: f.position.x) - f.radius * 0.6, glassBottom)
            if f.position.y >= floor {
                if energy < 0.12 || f.velocity.dy < 18 {
                    flakes[i] = f
                    settle(&flakes[i])
                    continue
                }
                f.position.y = floor
                f.velocity.dy = -abs(f.velocity.dy) * 0.3
            }
            flakes[i] = f
        }
        energy *= exp(-dt / 1.5)
        if energy < 0.004 { energy = 0 }
        let rest = moving == 0 && energy == 0
        if rest != resting {
            // Не публикуем во время отрисовки — это просто флажок для TimelineView.
            DispatchQueue.main.async { [weak self] in self?.resting = rest }
        }
    }

    private func wake() {
        lastTimestamp = nil
        if resting { resting = false }
    }

    private func bin(for x: CGFloat) -> Int {
        min(bins.count - 1, max(0, Int(((x + radius) / binWidth).rounded(.down))))
    }

    private func settle(_ flake: inout Flake) {
        // У стенки хлопья скатываются в горку, а не копятся столбиком.
        if abs(flake.position.x) > radius * 0.72 {
            flake.position.x = (flake.position.x > 0 ? 1 : -1) * radius * (0.5 + CGFloat(random.next()) * 0.22)
        }
        let index = bin(for: flake.position.x)
        flake.bin = index
        let limit = radius - flake.radius - 1
        let glassBottom = sqrt(max(0, limit * limit - flake.position.x * flake.position.x))
        flake.position.y = min(moundTop(at: flake.position.x) - bins[index] - flake.radius * 0.35, glassBottom)
        flake.velocity = .zero
        flake.settled = true
        // Насыпь растёт и чуть осыпается в соседние ячейки — получается ровная горка.
        let add = flake.radius * 0.38
        bins[index] = min(9, bins[index] + add * 0.6)
        if index > 0 { bins[index - 1] = min(9, bins[index - 1] + add * 0.2) }
        if index + 1 < bins.count { bins[index + 1] = min(9, bins[index + 1] + add * 0.2) }
    }

    private func lift(_ i: Int) {
        guard flakes[i].settled else { return }
        flakes[i].settled = false
        let index = flakes[i].bin
        let add = flakes[i].radius * 0.38
        bins[index] = max(0, bins[index] - add * 0.6)
        if index > 0 { bins[index - 1] = max(0, bins[index - 1] - add * 0.2) }
        if index + 1 < bins.count { bins[index + 1] = max(0, bins[index + 1] - add * 0.2) }
    }
}
