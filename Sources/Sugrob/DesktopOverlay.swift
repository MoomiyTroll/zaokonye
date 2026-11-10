import AppKit
import MetalKit
import SnowCore

private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class SnowInteractionView: MTKView {
    var world: SnowWorld?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if world?.beginDrag(at: Point(p.x, p.y)) == true { NSCursor.closedHand.push() }
    }
    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        world?.drag(to: Point(p.x, p.y))
    }
    override func mouseUp(with event: NSEvent) {
        if world?.draggingID != nil { NSCursor.pop() }
        world?.endDrag()
    }
}

@MainActor
final class DesktopOverlay {
    let screen: NSScreen
    let world: SnowWorld
    let view: SnowInteractionView
    let renderer: SnowRenderer
    private let window: NSPanel
    private let settings: SettingsStore
    private var lastPointer = Point(-1000, -1000)
    private var lastPointerTime: CFTimeInterval = 0
    private var geometry: [SurfaceGeometry] = []

    init(screen: NSScreen, context: MetalContext, settings: SettingsStore, snapshot: DesktopSnapshot) {
        self.screen = screen; self.settings = settings
        world = SnowWorld(width: screen.frame.width, height: screen.frame.height,
                          seed: UInt64(screen.frame.width + abs(screen.frame.minX) + 1) * 7919)
        world.configuration = settings.configuration
        geometry = WindowTracker.surfaces(for: screen, snapshot: snapshot)
        world.setSurfaces(geometry); world.warmStart()
        let window = OverlayPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        self.window = window
        window.title = "Sugrob Snow Overlay"
        window.isOpaque = false; window.backgroundColor = .clear
        window.hasShadow = false; window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false; window.isFloatingPanel = true
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary, .canJoinAllApplications]
        window.isReleasedWhenClosed = false; window.tabbingMode = .disallowed
        window.isExcludedFromWindowsMenu = true
        view = SnowInteractionView(frame: NSRect(origin: .zero, size: screen.frame.size), device: context.device)
        view.world = world
        renderer = SnowRenderer(context: context, world: world)
        renderer.configure(view)
        window.contentView = view
        window.setFrame(screen.frame, display: true)
        renderer.beforeFrame = { [weak self] in self?.prepareFrame() }
        applySettings(sleeping: false)
    }

    func applySettings(sleeping: Bool) {
        world.configuration = settings.configuration
        renderer.opacity = settings.preferences.opacity
        view.preferredFramesPerSecond = settings.economyActive ? 30 : 60
        renderer.resetClock()
        let visible = settings.enabled && !sleeping
        view.isPaused = !visible || settings.paused
        if visible {
            window.orderFrontRegardless()
            if view.isPaused { view.draw() }
        } else {
            window.orderOut(nil)
        }
        if settings.preferences.tool != .snowball || !visible || settings.paused {
            if world.draggingID != nil { world.endDrag(); NSCursor.pop() }
            window.ignoresMouseEvents = true
        }
    }

    /// Returns true when any surface on this screen moved, appeared or disappeared.
    @discardableResult
    func update(snapshot: DesktopSnapshot) -> Bool {
        let next = WindowTracker.surfaces(for: screen, snapshot: snapshot)
        guard next != geometry else { return false }
        geometry = next; world.setSurfaces(next)
        if view.isPaused, settings.enabled { view.draw() }
        return true
    }

    func clear() { world.clear(); if view.isPaused { view.draw() } }
    func seed() { world.seedSnow(); if view.isPaused { view.draw() } }
    func close() { view.isPaused = true; renderer.beforeFrame = nil; window.orderOut(nil); window.close() }

    private func prepareFrame() {
        guard !settings.paused else { return }
        let pointer = NSEvent.mouseLocation
        let local = Point(pointer.x - screen.frame.minX, screen.frame.maxY - pointer.y)
        let movement = local.distance(to: lastPointer)
        let now = CACurrentMediaTime()
        let dt = min(0.1, max(1.0 / 240, now - lastPointerTime))
        if movement > 0.75, movement < 240 {
            let velocity = Point((local.x - lastPointer.x) / dt, (local.y - lastPointer.y) / dt)
            world.brush(at: local, tool: settings.preferences.tool, velocity: velocity)
        }
        lastPointerTime = now
        lastPointer = local
        window.ignoresMouseEvents = settings.preferences.tool != .snowball || !world.hitTest(local)
    }
}
