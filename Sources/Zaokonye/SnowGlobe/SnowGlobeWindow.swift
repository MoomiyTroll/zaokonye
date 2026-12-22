import AppKit
import SwiftUI

/// Окно-игрушка на рабочем столе: над значками, под обычными окнами. Таскается и трясётся.
@MainActor
final class SnowGlobeWindow {
    static let windowTitle = "Zaokonye Snow Globe"
    private static let originKey = "Zaokonye.SnowGlobe.Origin"

    let sim = SnowGlobeSim(radius: SnowGlobeLayout.inner)
    private let panel: NSPanel

    init() {
        let size = SnowGlobeLayout.size
        panel = GlobePanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        panel.title = Self.windowTitle
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false
        panel.isExcludedFromWindowsMenu = true
        let container = GlobeDragView(frame: NSRect(origin: .zero, size: size))
        let hosting = NSHostingView(rootView: SnowGlobeView(sim: sim))
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        container.onMove = { [weak self] delta in self?.sim.shake(velocityChange: delta) }
        container.onClick = { [weak self] in self?.sim.gentleShake() }
        container.onDrop = { [weak self] in self?.saveOrigin() }
        panel.contentView = container
        panel.setFrameOrigin(Self.restoredOrigin(size: size))
    }

    func show() {
        panel.orderFrontRegardless()
        // Снег в шаре сразу немного кружится — видно, что игрушка живая.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.sim.gentleShake() }
    }

    func close() {
        panel.orderOut(nil)
    }

    var isVisible: Bool { panel.isVisible }

    /// После смены мониторов шар не должен остаться за краем.
    func ensureOnScreen() {
        let frame = panel.frame
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame.insetBy(dx: 40, dy: 40)) }) {
            panel.setFrameOrigin(Self.defaultOrigin(size: frame.size))
            saveOrigin()
        }
    }

    private func saveOrigin() {
        let origin = panel.frame.origin
        UserDefaults.standard.set([origin.x, origin.y], forKey: Self.originKey)
    }

    private static func restoredOrigin(size: CGSize) -> CGPoint {
        if let saved = UserDefaults.standard.array(forKey: originKey) as? [Double], saved.count == 2 {
            let origin = CGPoint(x: saved[0], y: saved[1])
            let frame = CGRect(origin: origin, size: size)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame.insetBy(dx: 40, dy: 40)) }) { return origin }
        }
        return defaultOrigin(size: size)
    }

    /// По умолчанию — правый нижний угол главного экрана, над Dock.
    private static func defaultOrigin(size: CGSize) -> CGPoint {
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return CGPoint(x: visible.maxX - size.width - 48, y: visible.minY + 36)
    }
}

private final class GlobePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Ловит мышь только над шаром и подставкой; перетаскивание двигает окно и трясёт снег.
private final class GlobeDragView: NSView {
    var onMove: ((CGVector) -> Void)?
    var onClick: (() -> Void)?
    var onDrop: (() -> Void)?
    private var startMouse = CGPoint.zero
    private var startOrigin = CGPoint.zero
    private var lastMouse = CGPoint.zero
    private var lastTime: TimeInterval = 0
    private var lastVelocity = CGVector.zero
    private var travelled: CGFloat = 0

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return SnowGlobeLayout.contains(local) ? self : nil
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        startMouse = NSEvent.mouseLocation
        lastMouse = startMouse
        startOrigin = window?.frame.origin ?? .zero
        lastTime = event.timestamp
        lastVelocity = .zero
        travelled = 0
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window else { return }
        let mouse = NSEvent.mouseLocation
        window.setFrameOrigin(CGPoint(x: startOrigin.x + mouse.x - startMouse.x, y: startOrigin.y + mouse.y - startMouse.y))
        let dt = max(1.0 / 240, event.timestamp - lastTime)
        // Экранные координаты y вверх → в шаре y вниз.
        let velocity = CGVector(dx: (mouse.x - lastMouse.x) / dt, dy: -(mouse.y - lastMouse.y) / dt)
        travelled += hypot(mouse.x - lastMouse.x, mouse.y - lastMouse.y)
        onMove?(CGVector(dx: velocity.dx - lastVelocity.dx, dy: velocity.dy - lastVelocity.dy))
        lastVelocity = velocity
        lastMouse = mouse
        lastTime = event.timestamp
    }

    override func mouseUp(with event: NSEvent) {
        NSCursor.pop()
        if travelled < 3 {
            onClick?()
        } else {
            // Резкая остановка на ходу — последний толчок; если мышь уже стояла, толчка нет.
            if event.timestamp - lastTime < 0.08 { onMove?(CGVector(dx: -lastVelocity.dx, dy: -lastVelocity.dy)) }
            onDrop?()
        }
    }
}
