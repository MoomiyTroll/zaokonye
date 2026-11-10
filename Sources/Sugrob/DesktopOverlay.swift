import AppKit
import IOKit.ps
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
    private var lastGeometryChange: CFTimeInterval = 0
    private var buttonReleasedSince: CFTimeInterval?
    private var occluded = false
    private var visible = false
    private var occlusionObserver: NSObjectProtocol?
    private var onBattery = false
    private var lastPowerCheck: CFTimeInterval = 0

    init(screen: NSScreen, context: MetalContext, settings: SettingsStore, snapshot: DesktopSnapshot) {
        self.screen = screen; self.settings = settings
        world = SnowWorld(width: screen.frame.width, height: screen.frame.height,
                          seed: UInt64(screen.frame.width + abs(screen.frame.minX) + 1) * 7919)
        world.configuration = settings.configuration; world.applySeason(settings.season)
        world.topInset = max(0, screen.frame.maxY - screen.visibleFrame.maxY)
        world.icicleFreeSurfaceIDs = snapshot.dockWindowIDs
        geometry = WindowTracker.surfaces(for: screen, snapshot: snapshot)
        world.setSurfaces(geometry); world.warmStart()
        let window = OverlayPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        self.window = window
        window.title = "Sugrob Snow Overlay"
        window.isOpaque = false; window.backgroundColor = .clear
        window.hasShadow = false; window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false; window.isFloatingPanel = true
        // Just under the menu bar (24): snow never covers the menus or takes their clicks.
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) - 1)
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
        renderer.adaptivePacing = true
        renderer.interacting = { [weak self] in self?.isInteracting ?? false }
        // Garlands on window edges and the New Year salute (GarlandPass.swift).
        let festive: () -> FestiveConfig = { [weak settings] in settings?.festiveConfig ?? FestiveConfig() }
        renderer.frame.passes.append(GarlandPass(config: festive))
        renderer.frame.passes.append(SalutePass(config: festive))
        // Screens asleep, screen saver, another fullscreen space: nothing visible, nothing drawn.
        occlusionObserver = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                                   object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.occlusionChanged() }
        }
        applySettings(sleeping: false)
    }

    private func occlusionChanged() {
        let hiddenNow = !window.occlusionState.contains(.visible)
        guard hiddenNow != occluded else { return }
        occluded = hiddenNow
        updatePaused()
    }

    private func updatePaused() {
        let paused = !visible || settings.paused || occluded
        if view.isPaused != paused {
            view.isPaused = paused
            renderer.resetClock()
        }
    }

    /// Display-rate frames while the user is dragging windows, holding the mouse on snow, etc.
    private var isInteracting: Bool {
        let now = CACurrentMediaTime()
        return now - lastGeometryChange < 0.6 || (NSEvent.pressedMouseButtons & 1 != 0 && !window.ignoresMouseEvents)
    }

    func applySettings(sleeping: Bool) {
        world.configuration = settings.configuration; world.applySeason(settings.season)
        renderer.opacity = settings.preferences.opacity
        refreshPacing(now: CACurrentMediaTime())
        renderer.resetClock()
        let visible = settings.enabled && !sleeping
        self.visible = visible
        updatePaused()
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
        if world.icicleFreeSurfaceIDs != snapshot.dockWindowIDs { world.icicleFreeSurfaceIDs = snapshot.dockWindowIDs }
        let next = WindowTracker.surfaces(for: screen, snapshot: snapshot)
        guard next != geometry else { return false }
        geometry = next; world.setSurfaces(next)
        lastGeometryChange = CACurrentMediaTime()
        if view.isPaused, settings.enabled { view.draw() }
        return true
    }

    func clear() { world.clear(); if view.isPaused { view.draw() } }
    func seed() {
        world.seedSnow()
        // «Насыпать» also skips the wait for icicles: grow them at 300× for 3 s (≈ 15 minutes of winter).
        if world.configuration.icicles {
            world.icicleTimeScale = 300
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.world.icicleTimeScale = 1 }
        }
        if view.isPaused { view.draw() }
    }

    /// Puts a living snowman on the widest visible window top (or the bottom of the screen).
    /// Returns false when this screen has nowhere to stand.
    @discardableResult
    func spawnSnowman() -> Bool {
        guard world.snowmen.count < 3 else { return false }
        let candidates = world.surfaces.filter { surface in
            surface.geometry.width > 120 && surface.geometry.y > world.topInset + 60 &&
                !world.icicleFreeSurfaceIDs.contains(surface.geometry.id)
        }
        let pick = candidates.filter { $0.geometry.id != 0 }.max { $0.geometry.width < $1.geometry.width }
            ?? candidates.first { $0.geometry.id == 0 }
        guard let surface = pick else { return false }
        let g = surface.geometry
        let x = g.x + g.width * Double.random(in: 0.3...0.7)
        world.spawnSnowman(at: Point(x, surface.height(at: x) ?? g.y))
        if view.isPaused { view.draw() }
        return true
    }

    /// Easter egg: every snowman hops or waves to the beat.
    func dance(beat: Int) {
        for snowman in world.snowmen {
            world.snowmanPerform(beat % 4 == 3 ? .wave : .hop, id: snowman.id)
        }
    }
    func close() {
        view.isPaused = true; renderer.beforeFrame = nil; window.orderOut(nil); window.close()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
    }

    /// Calm snowfall at 30 fps (20 in energy saving), the display rate (60 on battery) while something moves.
    private func refreshPacing(now: CFTimeInterval) {
        if now - lastPowerCheck > 30 || lastPowerCheck == 0 {
            lastPowerCheck = now
            onBattery = Self.runningOnBattery()
        }
        renderer.calmFramesPerSecond = settings.economyActive ? 20 : 30
        let display = max(60, min(120, screen.maximumFramesPerSecond))
        renderer.fastFramesPerSecond = onBattery || settings.economyActive ? 60 : display
    }

    private static func runningOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (type as String) == kIOPMBatteryPowerKey
    }

    private func prepareFrame() {
        guard !settings.paused else { return }
        let pointer = NSEvent.mouseLocation
        let pressed = NSEvent.pressedMouseButtons & 1 != 0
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
            refreshPacing(now: now)
            world.applySeason(settings.season)   // «Авто» follows the calendar; fireflies follow the night
        }
        // A mouse-up lost to Mission Control or a gesture would leave the overlay holding the mouse.
        if world.draggingID != nil || world.carving || world.holdingSnowman, !pressed {
            if let since = buttonReleasedSince {
                if now - since > 0.3 { view.cancelInteraction(); buttonReleasedSince = nil }
            } else { buttonReleasedSince = now }
        } else { buttonReleasedSince = nil }
        // Capture the mouse only where it would touch snow: drifts, balls, icicles and the snowman with the
        // snowball and finger tools (icicles and the snowman also with ⌥ held). Everywhere else clicks pass
        // through to the windows below.
        let capture = world.hitTest(local, tool: settings.preferences.tool,
                                    alternate: NSEvent.modifierFlags.contains(.option))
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
