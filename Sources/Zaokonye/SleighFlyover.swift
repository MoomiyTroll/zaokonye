import AppKit
import SwiftUI

/// Easter egg: Santa's sleigh with four reindeer glides across the upper part of the screen once,
/// a moon-lit silhouette with a golden rim and a trail of sparkles. Clicks pass through; the window
/// closes itself after the flight (~9 s).
@MainActor
final class SleighFlyover {
    private var panel: NSPanel?
    private var closeWork: DispatchWorkItem?
    /// Normalised horizontal position 0…1 of the sleigh, for stereo sleigh bells.
    private(set) var startDate: Date?
    static let duration = 9.0

    var isFlying: Bool { panel != nil }

    /// x of the sleigh across the screen right now, 0…1 (nil when not flying).
    var progress: Double? {
        guard let startDate else { return nil }
        return min(1, max(0, Date().timeIntervalSince(startDate) / Self.duration))
    }

    func fly(on screen: NSScreen) {
        guard panel == nil else { return }
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) - 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        let start = Date()
        startDate = start
        let leftToRight = Bool.random()
        let host = NSHostingView(rootView: SleighFlightView(start: start, duration: Self.duration, leftToRight: leftToRight,
                                                            arcHeight: Double.random(in: 0.14...0.26)))
        host.frame = NSRect(origin: .zero, size: screen.frame.size)
        panel.contentView = host
        panel.setFrame(screen.frame, display: true)
        panel.orderFrontRegardless()
        self.panel = panel
        let work = DispatchWorkItem { [weak self] in self?.land() }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration + 0.3, execute: work)
    }

    func land() {
        closeWork?.cancel(); closeWork = nil
        panel?.orderOut(nil); panel?.close(); panel = nil
        startDate = nil
    }
}

private struct SleighFlightView: View {
    let start: Date
    let duration: Double
    let leftToRight: Bool
    /// Height of the flight path as a fraction of the screen height.
    let arcHeight: Double

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let t = timeline.date.timeIntervalSince(start)
                draw(in: &context, size: size, t: t)
            }
        }
        .allowsHitTesting(false)
    }

    private func position(at t: Double, size: CGSize) -> CGPoint {
        let u = min(1.2, max(-0.2, t / duration))
        let span = size.width + 760
        let x = leftToRight ? -380 + span * u : size.width + 380 - span * u
        // A gentle climb, then a long glide, with a soft bob.
        let y = size.height * (arcHeight + 0.06 * sin(u * .pi * 1.3)) + 6 * sin(t * 3.1)
        return CGPoint(x: x, y: y)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, t: Double) {
        let head = position(at: t, size: size)
        let ahead = position(at: t + 0.05, size: size)
        let angle = atan2(ahead.y - head.y, ahead.x - head.x) * 0.6
        let direction: CGFloat = leftToRight ? 1 : -1
        // Fade in and out at the screen edges.
        let fade = min(1, min(t / 0.6, (duration - t) / 0.8))
        guard fade > 0 else { return }
        context.opacity = fade

        drawTrail(in: &context, size: size, t: t)

        var group = context
        group.translateBy(x: head.x, y: head.y)
        group.rotate(by: .radians(angle))
        group.scaleBy(x: direction, y: 1)

        let silhouette = Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.92)
        let rim = Color(red: 1.0, green: 0.83, blue: 0.48)
        var glow = group
        glow.addFilter(.shadow(color: rim.opacity(0.75), radius: 6))

        // Reindeer: two pairs in front of the sleigh, galloping out of phase.
        for (index, offset) in [CGFloat(150), 150, 95, 95].enumerated() {
            let lane: CGFloat = index % 2 == 0 ? -4 : 6
            let phase = t * 9 + Double(index) * 1.4
            let deer = reindeer(phase: phase).applying(CGAffineTransform(translationX: offset, y: lane - 14 + CGFloat(sin(phase) * 2)))
            glow.fill(deer, with: .color(silhouette))
            glow.stroke(deer, with: .color(rim.opacity(index % 2 == 0 ? 0.85 : 0.55)), lineWidth: 1)
        }
        // Rudolph's nose on the lead deer.
        let nose = CGRect(x: 150 + 30, y: -4 - 14 - 13 + sin(t * 9) * 2, width: 4.5, height: 4.5)
        var noseGlow = group
        noseGlow.addFilter(.shadow(color: .red, radius: 6))
        noseGlow.fill(Path(ellipseIn: nose), with: .color(Color(red: 1, green: 0.25, blue: 0.2)))

        // Harness.
        var reins = Path()
        reins.move(to: CGPoint(x: 18, y: -12)); reins.addQuadCurve(to: CGPoint(x: 92, y: -14), control: CGPoint(x: 55, y: -4))
        reins.move(to: CGPoint(x: 112, y: -16)); reins.addLine(to: CGPoint(x: 150, y: -16))
        group.stroke(reins, with: .color(rim.opacity(0.7)), lineWidth: 0.8)

        // Sleigh with Santa and his sack.
        let sleigh = sleighPath()
        glow.fill(sleigh, with: .color(silhouette))
        glow.stroke(sleigh, with: .color(rim), lineWidth: 1.2)
        let santa = santaPath()
        glow.fill(santa, with: .color(silhouette))
        glow.stroke(santa, with: .color(rim.opacity(0.8)), lineWidth: 1)
        // Pompom glints.
        group.fill(Path(ellipseIn: CGRect(x: -25, y: -48, width: 5, height: 5)), with: .color(.white.opacity(0.9)))
    }

    private func drawTrail(in context: inout GraphicsContext, size: CGSize, t: Double) {
        var sparkle = context
        sparkle.blendMode = .plusLighter
        for k in 0..<46 {
            let age = Double(k) * 0.045
            guard t - age > 0 else { continue }
            let p = position(at: t - age, size: size)
            let seed = Double((k * 7919) % 97) / 97
            let drift = CGPoint(x: (seed - 0.5) * 30 * age * 4, y: age * 40 + seed * 10)
            let x = p.x + drift.x + (leftToRight ? -30 : 30), y = p.y + 8 + drift.y
            let alpha = max(0, 1 - age / 2.1) * (0.6 + 0.4 * sin(t * 14 + Double(k)))
            let r = 1.2 + 1.6 * seed * (1 - age / 2.1)
            let gold = Color(red: 1, green: 0.85 + 0.15 * seed, blue: 0.55 + 0.4 * seed)
            sparkle.fill(Path(ellipseIn: CGRect(x: x - r * 3, y: y - r * 3, width: r * 6, height: r * 6)),
                         with: .color(gold.opacity(alpha * 0.18)))
            sparkle.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                         with: .color(gold.opacity(alpha)))
        }
    }

    /// Facing +x, origin at the hooves' line. Legs swing with `phase`.
    private func reindeer(phase: Double) -> Path {
        var p = Path()
        p.addEllipse(in: CGRect(x: -2, y: -10, width: 30, height: 12))              // body
        var neck = Path()
        neck.move(to: CGPoint(x: 22, y: -8)); neck.addLine(to: CGPoint(x: 30, y: -18))
        neck.addLine(to: CGPoint(x: 34, y: -16)); neck.addLine(to: CGPoint(x: 27, y: -5)); neck.closeSubpath()
        p.addPath(neck)
        p.addEllipse(in: CGRect(x: 27, y: -22, width: 9, height: 6))                 // head
        // Antlers.
        var antlers = Path()
        antlers.move(to: CGPoint(x: 29, y: -21)); antlers.addLine(to: CGPoint(x: 25, y: -30))
        antlers.addLine(to: CGPoint(x: 21, y: -33)); antlers.move(to: CGPoint(x: 25, y: -30)); antlers.addLine(to: CGPoint(x: 28, y: -35))
        antlers.move(to: CGPoint(x: 31, y: -21)); antlers.addLine(to: CGPoint(x: 31, y: -31)); antlers.addLine(to: CGPoint(x: 35, y: -34))
        p.addPath(antlers.strokedPath(StrokeStyle(lineWidth: 1.4, lineCap: .round)))
        // Galloping legs.
        let swing = CGFloat(sin(phase)) * 6
        for (x, sign) in [(CGFloat(3), 1.0), (8, -1), (20, -1), (25, 1)] {
            var leg = Path()
            leg.move(to: CGPoint(x: x, y: -1))
            leg.addLine(to: CGPoint(x: x + swing * CGFloat(sign), y: 9))
            p.addPath(leg.strokedPath(StrokeStyle(lineWidth: 2, lineCap: .round)))
        }
        // Tail.
        p.addEllipse(in: CGRect(x: -5, y: -10, width: 5, height: 4))
        return p
    }

    private func sleighPath() -> Path {
        var p = Path()
        // Body: high curled back, low front.
        p.move(to: CGPoint(x: -58, y: -36))
        p.addQuadCurve(to: CGPoint(x: -46, y: -6), control: CGPoint(x: -64, y: -14))
        p.addLine(to: CGPoint(x: 6, y: -6))
        p.addQuadCurve(to: CGPoint(x: 16, y: -22), control: CGPoint(x: 18, y: -8))
        p.addQuadCurve(to: CGPoint(x: 6, y: -18), control: CGPoint(x: 10, y: -24))
        p.addLine(to: CGPoint(x: -40, y: -18))
        p.addQuadCurve(to: CGPoint(x: -50, y: -38), control: CGPoint(x: -48, y: -30))
        p.closeSubpath()
        // Runner with a curl at the front.
        var runner = Path()
        runner.move(to: CGPoint(x: -54, y: 2)); runner.addLine(to: CGPoint(x: 14, y: 2))
        runner.addQuadCurve(to: CGPoint(x: 22, y: -8), control: CGPoint(x: 26, y: 2))
        runner.addQuadCurve(to: CGPoint(x: 17, y: -9), control: CGPoint(x: 20, y: -12))
        runner.move(to: CGPoint(x: -40, y: -6)); runner.addLine(to: CGPoint(x: -40, y: 2))
        runner.move(to: CGPoint(x: 0, y: -6)); runner.addLine(to: CGPoint(x: 0, y: 2))
        p.addPath(runner.strokedPath(StrokeStyle(lineWidth: 2, lineCap: .round)))
        return p
    }

    private func santaPath() -> Path {
        var p = Path()
        p.addEllipse(in: CGRect(x: -34, y: -34, width: 22, height: 20))            // body
        p.addEllipse(in: CGRect(x: -29, y: -44, width: 12, height: 12))            // head
        var hat = Path()
        hat.move(to: CGPoint(x: -30, y: -40)); hat.addQuadCurve(to: CGPoint(x: -22, y: -47), control: CGPoint(x: -24, y: -50))
        hat.addLine(to: CGPoint(x: -17, y: -39)); hat.closeSubpath()
        p.addPath(hat)
        p.addEllipse(in: CGRect(x: -52, y: -46, width: 20, height: 22))            // sack
        // Arm with reins.
        var arm = Path()
        arm.move(to: CGPoint(x: -16, y: -28)); arm.addLine(to: CGPoint(x: -4, y: -22))
        p.addPath(arm.strokedPath(StrokeStyle(lineWidth: 3, lineCap: .round)))
        return p
    }
}

extension SleighFlyover {
    /// Still frame of the flight at `t` seconds (diagnostics only).
    static func snapshot(size: CGSize, t: Double, leftToRight: Bool = true) -> CGImage? {
        let view = SleighFlightView(start: Date().addingTimeInterval(-t), duration: duration, leftToRight: leftToRight, arcHeight: 0.2)
            .frame(width: size.width, height: size.height)
            .background(Color(red: 0.05, green: 0.07, blue: 0.12))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return renderer.cgImage
    }
}
