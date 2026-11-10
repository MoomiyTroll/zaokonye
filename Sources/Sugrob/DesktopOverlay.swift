import AppKit
import MetalKit
import SnowCore

private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class SnowInteractionView: MTKView {
    var world: SnowWorld?
    var tool: () -> SnowTool = { .mitten }
    private var pushedCursor = false
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        guard let world else { return }
        let p = location(event)
        // The living snowman can be picked up (or clicked) with any tool.
        if world.grabSnowman(at: p, time: event.timestamp) { pushCursor(.closedHand); return }
        // Icicles break under a click with any tool.
        if world.breakIcicle(at: p) { return }
        switch tool() {
        case .snowball:
            if world.beginDrag(at: p, time: event.timestamp) { pushCursor(.closedHand) }
        case .finger:
            if world.beginCarve(at: p) { pushCursor(.pointingHand) }
        case .mitten, .shovel:
            break
        }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let world else { return }
        let p = location(event)
        if world.holdingSnowman {
            world.dragSnowman(to: p, time: event.timestamp)
        } else if world.carving { world.carve(to: p) } else { world.drag(to: p, time: event.timestamp) }
    }
    override func mouseUp(with event: NSEvent) {
        if pushedCursor { NSCursor.pop(); pushedCursor = false }
        if world?.holdingSnowman == true {
            world?.releaseSnowman(time: event.timestamp)
        } else if world?.carving == true { world?.endCarve() } else { world?.endDrag(time: event.timestamp) }
    }
    /// Ends a drag or groove left open when the tool changes or the overlay hides.
    func cancelInteraction() {
        if pushedCursor { NSCursor.pop(); pushedCursor = false }
        world?.endCarve()
        if world?.draggingID != nil { world?.endDrag() }
        if world?.holdingSnowman == true { world?.releaseSnowman() }
    }
    private func location(_ event: NSEvent) -> Point {
        let p = convert(event.locationInWindow, from: nil)
        return Point(p.x, p.y)
    }
    private func pushCursor(_ cursor: NSCursor) {
        if pushedCursor { NSCursor.pop() }
        cursor.push(); pushedCursor = true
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
    private var lastIdleCheck: CFTimeInterval = 0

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
        view.tool = { [weak settings] in settings?.preferences.tool ?? .mitten }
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
        let tool = settings.preferences.tool
        if !visible || settings.paused {
            view.cancelInteraction()
            window.ignoresMouseEvents = true
        } else if (tool != .snowball && world.draggingID != nil) || (tool != .finger && world.carving) {
            view.cancelInteraction()
        }
    }

    /// Returns true when any surface on this screen moved, appeared or disappeared.
    @discardableResult
    func update(snapshot: DesktopSnapshot) -> Bool {
        world.activeSurfaceID = snapshot.activeWindowID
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
        // While the snowman is carried the mitten and shovel don't scrape the drifts under it.
        if movement > 0.75, movement < 240, !world.holdingSnowman {
            let velocity = Point((local.x - lastPointer.x) / dt, (local.y - lastPointer.y) / dt)
            world.brush(at: local, tool: settings.preferences.tool, velocity: velocity)
        }
        lastPointerTime = now
        lastPointer = local
        world.setPointer(local)
        if now - lastIdleCheck > 0.25 {
            lastIdleCheck = now
            world.setInputIdle(seconds: Self.secondsSinceInput(), sinceKeyOrClick: Self.secondsSinceKeyOrClick())
        }
        // Capture the mouse only where it would touch snow: icicles with any tool, drifts and balls with
        // the snowball and finger tools. Everywhere else clicks pass through to the windows below.
        let capture = world.hitTest(local, tool: settings.preferences.tool)
        if window.ignoresMouseEvents == capture { window.ignoresMouseEvents = !capture }
    }

    private static func secondsSinceInput() -> Double {
        // kCGAnyInputEventType: imported C enums accept any raw value.
        guard let any = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }

    private static func secondsSinceKeyOrClick() -> Double {
        let types: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        return types.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
    }
}
