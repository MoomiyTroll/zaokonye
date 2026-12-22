import SnowCore
import SwiftUI

/// Снежный шар: стеклянная сфера на обсидиановой подставке, внутри ёлочка и наш снеговик.
struct SnowGlobeView: View {
    @ObservedObject var sim: SnowGlobeSim

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: sim.resting || sim.paused)) { timeline in
            SnowGlobeCanvas(sim: sim, timestamp: timeline.date.timeIntervalSinceReferenceDate, advance: true)
        }
        .frame(width: SnowGlobeLayout.size.width, height: SnowGlobeLayout.size.height)
        .accessibilityElement()
        .accessibilityLabel(T("Снежный шар", "Snow globe"))
        .accessibilityHint(T("Перетащите или встряхните, чтобы поднять снег", "Drag or shake it to stir up the snow"))
    }
}

enum SnowGlobeLayout {
    static let size = CGSize(width: 180, height: 210)
    static let center = CGPoint(x: 90, y: 86)
    static let radius: CGFloat = 74
    /// Внутренний радиус, где летает снег.
    static let inner: CGFloat = 70
    static let collarY: CGFloat = 136
    static let collarWidth: CGFloat = 108
    static let bottomY: CGFloat = 194
    static let bottomWidth: CGFloat = 150

    /// Где окно принимает мышь: сфера и подставка.
    static func contains(_ point: CGPoint) -> Bool {
        if hypot(point.x - center.x, point.y - center.y) <= radius + 2 { return true }
        return point.y >= collarY - 8 && point.y <= bottomY + 10
            && abs(point.x - center.x) <= bottomWidth / 2 + 2
    }
}

/// Один кадр шара. `advance` — продвигать симуляцию (в снимках для проверки — нет).
struct SnowGlobeCanvas: View {
    let sim: SnowGlobeSim
    let timestamp: Double
    var advance = false

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, _ in
            if advance { sim.step(to: timestamp) }
            SnowGlobePainter(sim: sim).draw(in: &context)
        }
        .frame(width: SnowGlobeLayout.size.width, height: SnowGlobeLayout.size.height)
    }
}

@MainActor
struct SnowGlobePainter {
    let sim: SnowGlobeSim
    private let c = SnowGlobeLayout.center
    private let r = SnowGlobeLayout.radius

    func draw(in context: inout GraphicsContext) {
        drawShadow(&context)
        drawSphere(&context)
        drawBase(&context)
        drawGlassOverBase(&context)
    }

    // MARK: Shadow

    private func drawShadow(_ context: inout GraphicsContext) {
        var layer = context
        layer.addFilter(.blur(radius: 6))
        let rect = CGRect(x: c.x - 80, y: SnowGlobeLayout.bottomY - 2, width: 160, height: 14)
        layer.fill(Path(ellipseIn: rect), with: .color(.black.opacity(0.5)))
    }

    // MARK: Sphere

    private var sphere: Path { Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)) }

    private func drawSphere(_ context: inout GraphicsContext) {
        // Внутренность: ночное небо, преломлённое стеклом.
        var inside = context
        inside.clip(to: sphere)
        inside.fill(sphere, with: .radialGradient(
            Gradient(colors: [Color(hex: 0x3A47B0), Color(hex: 0x1C2470), Color(hex: 0x0A0E33)]),
            center: CGPoint(x: c.x - 10, y: c.y - 24), startRadius: 4, endRadius: r * 1.15))
        // Луна-отсвет.
        inside.fill(Path(ellipseIn: CGRect(x: c.x + 14, y: c.y - 52, width: 40, height: 40)),
                    with: .radialGradient(Gradient(colors: [Night.snow.opacity(0.32), .clear]),
                                          center: CGPoint(x: c.x + 34, y: c.y - 32), startRadius: 0, endRadius: 22))
        inside.fill(Path(ellipseIn: CGRect(x: c.x + 29, y: c.y - 37, width: 10, height: 10)),
                    with: .linearGradient(Gradient(colors: [Night.snow, Night.frost]),
                                          startPoint: CGPoint(x: c.x + 29, y: c.y - 37), endPoint: CGPoint(x: c.x + 39, y: c.y - 27)))
        drawStars(&inside)
        drawMound(&inside)
        drawFir(&inside, at: CGPoint(x: c.x - 27, y: c.y + sim.moundTop(at: -27) + 3), height: 50)
        drawFir(&inside, at: CGPoint(x: c.x - 48, y: c.y + sim.moundTop(at: -48) + 4), height: 30)
        drawSnowman(&inside, at: CGPoint(x: c.x + 22, y: c.y + sim.moundTop(at: 22) + 3))
        drawFlakes(&inside)
        drawGlass(&inside)
        // Внешняя кромка: тонкая тёмная линия держит форму на светлых обоях.
        context.stroke(sphere, with: .color(Color(hex: 0x0A0E33).opacity(0.55)), lineWidth: 1)
        context.stroke(Path(ellipseIn: CGRect(x: c.x - r + 1, y: c.y - r + 1, width: r * 2 - 2, height: r * 2 - 2)),
                       with: .linearGradient(Gradient(stops: [
                           .init(color: .white.opacity(0.75), location: 0),
                           .init(color: .white.opacity(0.12), location: 0.35),
                           .init(color: Night.frost.opacity(0.05), location: 0.6),
                           .init(color: Night.accentText.opacity(0.55), location: 1)
                       ]), startPoint: CGPoint(x: c.x - r, y: c.y - r), endPoint: CGPoint(x: c.x + r, y: c.y + r)),
                       lineWidth: 1.2)
    }

    private func drawStars(_ context: inout GraphicsContext) {
        var random = SeededRandom(seed: 0x57A25)
        for _ in 0..<22 {
            let angle = random.next() * .pi * 2, distance = sqrt(random.next()) * Double(r) * 0.9
            let x = c.x + CGFloat(cos(angle) * distance), y = c.y + CGFloat(sin(angle) * distance) - 18
            let size = 0.6 + random.next() * 1.1
            let twinkle = 0.5 + 0.5 * sin(sim.time * (1 + random.next() * 2) + random.next() * 6)
            context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: size, height: size)),
                         with: .color(Night.snow.opacity(0.12 + 0.3 * twinkle * random.next())))
        }
    }

    private func drawMound(_ context: inout GraphicsContext) {
        var path = Path()
        path.move(to: CGPoint(x: c.x - r, y: c.y + r))
        for x in stride(from: -r, through: r, by: 2) {
            path.addLine(to: CGPoint(x: c.x + x, y: c.y + sim.ground(at: x)))
        }
        path.addLine(to: CGPoint(x: c.x + r, y: c.y + r))
        path.closeSubpath()
        let top = c.y + sim.moundTop(at: 0) - 6
        context.fill(path, with: .linearGradient(Gradient(colors: [Color(hex: 0xFFFFFF), Color(hex: 0xC9D4F6), Color(hex: 0x7E8CD6)]),
                                                 startPoint: CGPoint(x: c.x - 20, y: top), endPoint: CGPoint(x: c.x + 10, y: c.y + r)))
        // Голубая тень у кромки сугроба.
        context.stroke(path, with: .color(Night.frost.opacity(0.35)), lineWidth: 0.6)
    }

    private func drawFir(_ context: inout GraphicsContext, at base: CGPoint, height: CGFloat) {
        let trunk = CGRect(x: base.x - height * 0.05, y: base.y - height * 0.16, width: height * 0.1, height: height * 0.18)
        context.fill(Path(trunk), with: .color(Color(hex: 0x3B2A22)))
        let tiers = 3
        for tier in 0..<tiers {
            let t = CGFloat(tier)
            let bottom = base.y - height * (0.12 + t * 0.24)
            let width = height * (0.72 - t * 0.17)
            let tierHeight = height * (0.42 - t * 0.05)
            var body = Path()
            body.move(to: CGPoint(x: base.x, y: bottom - tierHeight))
            body.addQuadCurve(to: CGPoint(x: base.x + width / 2, y: bottom),
                              control: CGPoint(x: base.x + width * 0.18, y: bottom - tierHeight * 0.35))
            body.addQuadCurve(to: CGPoint(x: base.x - width / 2, y: bottom), control: CGPoint(x: base.x, y: bottom + 3))
            body.addQuadCurve(to: CGPoint(x: base.x, y: bottom - tierHeight),
                              control: CGPoint(x: base.x - width * 0.18, y: bottom - tierHeight * 0.35))
            context.fill(body, with: .linearGradient(Gradient(colors: [Color(hex: 0x2F7A62), Color(hex: 0x123A33)]),
                                                     startPoint: CGPoint(x: base.x - width / 2, y: bottom - tierHeight),
                                                     endPoint: CGPoint(x: base.x + width / 2, y: bottom)))
            // Снег на лапах.
            var cap = Path()
            cap.move(to: CGPoint(x: base.x - width * 0.46, y: bottom - 0.5))
            cap.addQuadCurve(to: CGPoint(x: base.x + width * 0.46, y: bottom - 0.5),
                             control: CGPoint(x: base.x, y: bottom - tierHeight * 0.55))
            cap.addQuadCurve(to: CGPoint(x: base.x - width * 0.46, y: bottom - 0.5),
                             control: CGPoint(x: base.x, y: bottom - tierHeight * 0.25))
            context.fill(cap, with: .color(Night.snow.opacity(0.92)))
        }
        let tip = CGRect(x: base.x - 2.5, y: base.y - height * 0.92 - 4, width: 5, height: 5)
        context.fill(Path(ellipseIn: tip), with: .color(Color(hex: 0xFFD27A)))
        var glow = context
        glow.addFilter(.blur(radius: 3))
        glow.fill(Path(ellipseIn: tip.insetBy(dx: -2, dy: -2)), with: .color(Color(hex: 0xFFD27A).opacity(0.5)))
    }

    private func drawSnowman(_ context: inout GraphicsContext, at base: CGPoint) {
        let balls: [(CGFloat, CGFloat)] = [(12, 0), (8.6, 0), (6.2, 0)]
        var y = base.y
        var centers: [CGPoint] = []
        for (radius, _) in balls {
            y -= radius
            centers.append(CGPoint(x: base.x, y: y))
            y -= radius * 0.72
        }
        // Мягкая тень на снегу.
        context.fill(Path(ellipseIn: CGRect(x: base.x - 13, y: base.y - 3, width: 28, height: 6)),
                     with: .color(Color(hex: 0x5866B8).opacity(0.35)))
        for (index, center) in centers.enumerated() {
            let radius = balls[index].0
            let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: rect), with: .radialGradient(
                Gradient(colors: [.white, Color(hex: 0xDCE4FB), Color(hex: 0x8F9CDB)]),
                center: CGPoint(x: center.x - radius * 0.35, y: center.y - radius * 0.4), startRadius: 0, endRadius: radius * 1.4))
        }
        let head = centers[2], middle = centers[1]
        // Глаза и нос-морковка.
        for dx in [-2.2, 2.2] as [CGFloat] {
            context.fill(Path(ellipseIn: CGRect(x: head.x + dx - 0.9, y: head.y - 2, width: 1.8, height: 1.8)),
                         with: .color(Color(hex: 0x14172E)))
        }
        var nose = Path()
        nose.move(to: CGPoint(x: head.x, y: head.y - 0.2))
        nose.addLine(to: CGPoint(x: head.x + 6.5, y: head.y + 1))
        nose.addLine(to: CGPoint(x: head.x, y: head.y + 1.8))
        nose.closeSubpath()
        context.fill(nose, with: .color(Color(hex: 0xFF8A3D)))
        // Шарф цвета приложения.
        var scarf = Path()
        scarf.addRoundedRect(in: CGRect(x: middle.x - 7, y: head.y + 4.4, width: 14, height: 3.2), cornerSize: CGSize(width: 1.6, height: 1.6))
        scarf.addRoundedRect(in: CGRect(x: middle.x + 2.5, y: head.y + 5.5, width: 3.2, height: 8), cornerSize: CGSize(width: 1.4, height: 1.4))
        context.fill(scarf, with: .linearGradient(Gradient(colors: [Night.accentText, Night.accent]),
                                                  startPoint: CGPoint(x: middle.x - 7, y: head.y + 4), endPoint: CGPoint(x: middle.x + 7, y: head.y + 12)))
        // Пуговицы и руки-веточки.
        for dy in [-2.5, 2.5] as [CGFloat] {
            context.fill(Path(ellipseIn: CGRect(x: middle.x - 0.8, y: middle.y + dy - 0.8, width: 1.6, height: 1.6)),
                         with: .color(Color(hex: 0x14172E).opacity(0.8)))
        }
        var arms = Path()
        arms.move(to: CGPoint(x: middle.x - 7.5, y: middle.y - 1)); arms.addLine(to: CGPoint(x: middle.x - 15, y: middle.y - 6))
        arms.move(to: CGPoint(x: middle.x - 13, y: middle.y - 5)); arms.addLine(to: CGPoint(x: middle.x - 14, y: middle.y - 8.5))
        arms.move(to: CGPoint(x: middle.x + 7.5, y: middle.y - 1)); arms.addLine(to: CGPoint(x: middle.x + 14.5, y: middle.y - 7.5))
        context.stroke(arms, with: .color(Color(hex: 0x4A3328)), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
    }

    private func drawFlakes(_ context: inout GraphicsContext) {
        for flake in sim.flakes {
            let p = CGPoint(x: c.x + flake.position.x, y: c.y + flake.position.y)
            // Лежащие хлопья уже стали частью сугроба — лишь лёгкая фактура, без «бусин».
            let radius = flake.settled ? flake.radius * 0.7 : flake.radius
            let size = radius * 2
            let alpha = flake.settled ? 0.55 : 0.9
            context.fill(Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: size, height: size)),
                         with: .color(Color.white.opacity(alpha)))
        }
    }

    // MARK: Glass

    private func drawGlass(_ context: inout GraphicsContext) {
        // Френель: к краю стекло светлеет и голубеет.
        context.fill(sphere, with: .radialGradient(
            Gradient(stops: [.init(color: .clear, location: 0), .init(color: .clear, location: 0.68),
                             .init(color: Night.frost.opacity(0.16), location: 0.88),
                             .init(color: Night.snow.opacity(0.42), location: 1)]),
            center: c, startRadius: 0, endRadius: r))
        // Нижнее внутреннее отражение — свет проходит сквозь шар и собирается у дна.
        context.fill(Path(ellipseIn: CGRect(x: c.x - r * 0.62, y: c.y + r * 0.6, width: r * 1.24, height: r * 0.3)),
                     with: .radialGradient(Gradient(colors: [Night.accentText.opacity(0.28), .clear]),
                                           center: CGPoint(x: c.x, y: c.y + r * 0.75), startRadius: 0, endRadius: r * 0.6))
        // Отражение окружения: изогнутое «окно» справа.
        var reflection = context
        reflection.addFilter(.blur(radius: 1.2))
        for (offset, width) in [(0.0, 7.0), (11.0, 3.5)] as [(CGFloat, CGFloat)] {
            var bar = Path()
            let x0 = c.x + r * 0.5 + offset * 0.5
            bar.move(to: CGPoint(x: x0, y: c.y - r * 0.55 + offset))
            bar.addQuadCurve(to: CGPoint(x: x0, y: c.y + r * 0.35 - offset * 0.3),
                             control: CGPoint(x: x0 + r * 0.32, y: c.y - r * 0.1))
            bar.addQuadCurve(to: CGPoint(x: x0, y: c.y - r * 0.55 + offset),
                             control: CGPoint(x: x0 + r * 0.32 - width, y: c.y - r * 0.1))
            reflection.fill(bar, with: .color(.white.opacity(offset == 0 ? 0.17 : 0.1)))
        }
        // Большой блик слева вверху.
        var highlight = context
        highlight.addFilter(.blur(radius: 3))
        var arc = Path()
        arc.addArc(center: c, radius: r - 9, startAngle: .degrees(196), endAngle: .degrees(258), clockwise: false)
        highlight.stroke(arc, with: .color(.white.opacity(0.55)), style: StrokeStyle(lineWidth: 8, lineCap: .round))
        var glare = Path(ellipseIn: CGRect(x: -16, y: -9, width: 32, height: 18))
        glare = glare.applying(CGAffineTransform(rotationAngle: -.pi / 4))
            .applying(CGAffineTransform(translationX: c.x - r * 0.42, y: c.y - r * 0.46))
        highlight.fill(glare, with: .color(.white.opacity(0.28)))
        // Острый блик-искра.
        context.fill(Path(ellipseIn: CGRect(x: c.x - r * 0.52 - 3, y: c.y - r * 0.52 - 2, width: 6, height: 4)),
                     with: .color(.white.opacity(0.95)))
    }

    // MARK: Base

    private func drawBase(_ context: inout GraphicsContext) {
        let top = SnowGlobeLayout.collarY, bottom = SnowGlobeLayout.bottomY
        let topHalf = SnowGlobeLayout.collarWidth / 2, bottomHalf = SnowGlobeLayout.bottomWidth / 2
        var body = Path()
        body.move(to: CGPoint(x: c.x - topHalf, y: top))
        body.addQuadCurve(to: CGPoint(x: c.x + topHalf, y: top), control: CGPoint(x: c.x, y: top + 16))
        body.addCurve(to: CGPoint(x: c.x + bottomHalf, y: bottom - 4),
                      control1: CGPoint(x: c.x + topHalf + 4, y: top + 18), control2: CGPoint(x: c.x + bottomHalf, y: bottom - 22))
        body.addQuadCurve(to: CGPoint(x: c.x - bottomHalf, y: bottom - 4), control: CGPoint(x: c.x, y: bottom + 10))
        body.addCurve(to: CGPoint(x: c.x - topHalf, y: top),
                      control1: CGPoint(x: c.x - bottomHalf, y: bottom - 22), control2: CGPoint(x: c.x - topHalf - 4, y: top + 18))
        body.closeSubpath()
        // Обсидиан: глубокий индиго-чёрный с холодным отливом.
        context.fill(body, with: .linearGradient(
            Gradient(stops: [.init(color: Color(hex: 0x262B4F), location: 0), .init(color: Color(hex: 0x0D0F22), location: 0.45),
                             .init(color: Color(hex: 0x05060F), location: 1)]),
            startPoint: CGPoint(x: c.x, y: top), endPoint: CGPoint(x: c.x, y: bottom)))
        var shine = context
        shine.clip(to: body)
        // Боковые блики полированного камня.
        shine.fill(Path(CGRect(x: c.x - bottomHalf, y: top, width: bottomHalf * 2, height: bottom - top)),
                   with: .linearGradient(Gradient(stops: [
                       .init(color: .white.opacity(0.0), location: 0), .init(color: .white.opacity(0.16), location: 0.12),
                       .init(color: .white.opacity(0.02), location: 0.3), .init(color: .clear, location: 0.6),
                       .init(color: Night.accentText.opacity(0.14), location: 0.88), .init(color: .clear, location: 1)]),
                                         startPoint: CGPoint(x: c.x - bottomHalf, y: 0), endPoint: CGPoint(x: c.x + bottomHalf, y: 0)))
        // Тонкое зерно камня.
        var random = SeededRandom(seed: 0x0B51D)
        for _ in 0..<160 {
            let x = c.x - bottomHalf + CGFloat(random.next()) * bottomHalf * 2
            let y = top + CGFloat(random.next()) * (bottom - top)
            shine.fill(Path(CGRect(x: x, y: y, width: 0.7, height: 0.7)),
                       with: .color((random.next() < 0.5 ? Color.white : Color.black).opacity(0.05 + random.next() * 0.06)))
        }
        // Табличка с гравировкой.
        let plate = CGRect(x: c.x - 26, y: top + 21, width: 52, height: 13)
        shine.fill(Path(roundedRect: plate, cornerRadius: 3), with: .linearGradient(
            Gradient(colors: [Color(hex: 0xE9EEFF).opacity(0.22), Color(hex: 0x8C98FF).opacity(0.1)]),
            startPoint: CGPoint(x: plate.minX, y: plate.minY), endPoint: CGPoint(x: plate.maxX, y: plate.maxY)))
        shine.stroke(Path(roundedRect: plate, cornerRadius: 3), with: .color(.white.opacity(0.18)), lineWidth: 0.5)
        shine.draw(Text(T("ЗАОКОНЬЕ", "ZAOKONYE")).font(.system(size: 6.5, weight: .semibold)).tracking(1.6).foregroundStyle(Night.frost.opacity(0.85)),
                   at: CGPoint(x: plate.midX + 0.8, y: plate.midY), anchor: .center)
        // Кромка снизу.
        context.stroke(body, with: .color(.black.opacity(0.4)), lineWidth: 0.6)
        // Металлическое кольцо, в которое вставлена сфера.
        var ring = Path()
        ring.move(to: CGPoint(x: c.x - topHalf, y: top))
        ring.addQuadCurve(to: CGPoint(x: c.x + topHalf, y: top), control: CGPoint(x: c.x, y: top + 16))
        context.stroke(ring, with: .linearGradient(Gradient(colors: [Color(hex: 0x6E7AB8), Night.snow, Color(hex: 0xB9C8F2), Color(hex: 0x4B5591)]),
                                                   startPoint: CGPoint(x: c.x - topHalf, y: top), endPoint: CGPoint(x: c.x + topHalf, y: top)),
                       style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
        var ringShadow = Path()
        ringShadow.move(to: CGPoint(x: c.x - topHalf + 3, y: top + 3))
        ringShadow.addQuadCurve(to: CGPoint(x: c.x + topHalf - 3, y: top + 3), control: CGPoint(x: c.x, y: top + 18))
        context.stroke(ringShadow, with: .color(.black.opacity(0.35)), lineWidth: 1.4)
    }

    /// Отсвет шара на камне под кольцом.
    private func drawGlassOverBase(_ context: inout GraphicsContext) {
        var glow = context
        glow.addFilter(.blur(radius: 4))
        glow.fill(Path(ellipseIn: CGRect(x: c.x - 30, y: SnowGlobeLayout.collarY + 4, width: 60, height: 8)),
                  with: .color(Night.accentText.opacity(0.22)))
    }
}
