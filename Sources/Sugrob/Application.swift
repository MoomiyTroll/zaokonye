import AppKit
import Combine
import SnowCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = SettingsStore()
    private var context: MetalContext?
    private var overlays: [DesktopOverlay] = []
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var trackerTimer: Timer?
    private var subscription: AnyCancellable?
    private var observers: [NSObjectProtocol] = []
    private var sleeping = false
    private var lastAllScreens = true
    private var tickCount: UInt64 = 0
    private var fastTrackingUntil: CFTimeInterval = 0
    private let contextWatcher = ContextWatcher()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        do { context = try MetalContext() } catch { store.errorMessage = error.localizedDescription }
        setupStatusItem()
        store.onClear = { [weak self] in self?.overlays.forEach { $0.clear() } }
        store.onSeed = { [weak self] in self?.overlays.forEach { $0.seed() } }
        store.updateEnergyState()
        contextWatcher.onChange = { [weak self] reason in
            guard let self, self.store.autoPausedReason != reason else { return }
            self.store.autoPausedReason = reason
        }
        rebuildOverlays()
        subscription = store.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.applySettings() }
        }
        // Adaptive tracking: a cheap 60 Hz tick decides whether to read WindowServer.
        // While a mouse button is held (window drag) or right after a change, windows are
        // read every tick, so drifts follow a dragged window without visible lag.
        // When the desktop is calm the rate falls back to 4 Hz.
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackerTick() }
        }
        trackerTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        observeEnvironment()
        let firstLaunch = !UserDefaults.standard.bool(forKey: "Sugrob.HasLaunched")
        if firstLaunch || ProcessInfo.processInfo.arguments.contains("--show-settings") || context == nil {
            UserDefaults.standard.set(true, forKey: "Sugrob.HasLaunched")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.showPopover() }
        }
        if ProcessInfo.processInfo.arguments.contains("--smoke-test") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { NSApp.terminate(nil) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        trackerTimer?.invalidate()
        contextWatcher.setActive(false)
        overlays.forEach { $0.close() }
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showPopover(); return false }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "snowflake", accessibilityDescription: "Сугроб — настройки снега")
            button.image?.isTemplate = true
            button.toolTip = "Сугроб — снег на рабочем столе"
            button.target = self; button.action = #selector(statusClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        popover.behavior = .transient
        popover.animates = true
        let hosting = NSHostingController(rootView: SettingsView(store: store, context: context))
        hosting.sizingOptions = .preferredContentSize   // popover grows with «Ещё настройки»
        popover.contentViewController = hosting
    }

    @objc private func statusClicked(_ sender: Any?) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            guard let button = statusItem?.button else { return }
            let menu = NSMenu()
            let pause = NSMenuItem(title: store.paused ? "Продолжить снег" : "Пауза", action: #selector(togglePause), keyEquivalent: "")
            pause.target = self; menu.addItem(pause)
            let clear = NSMenuItem(title: "Убрать снег", action: #selector(clearSnow), keyEquivalent: "")
            clear.target = self; menu.addItem(clear)
            menu.addItem(.separator())
            let preferences = NSMenuItem(title: "Настройки…", action: #selector(openSettings), keyEquivalent: ",")
            preferences.target = self; menu.addItem(preferences)
            menu.addItem(NSMenuItem(title: "Выйти из Сугроба", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
        } else if popover.isShown { popover.performClose(nil) } else { showPopover() }
    }

    @objc private func togglePause() { store.paused.toggle() }
    @objc private func clearSnow() { store.onClear?() }
    @objc private func openSettings() { showPopover() }

    private func showPopover() {
        guard let button = statusItem?.button else { return }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func rebuildOverlays() {
        overlays.forEach { $0.close() }; overlays = []
        guard let context else { return }
        let snapshot = WindowTracker.snapshot()
        let screens = store.preferences.allScreens ? NSScreen.screens : Array(NSScreen.screens.prefix(1))
        overlays = screens.map { DesktopOverlay(screen: $0, context: context, settings: store, snapshot: snapshot) }
        lastAllScreens = store.preferences.allScreens
        overlays.forEach { $0.applySettings(sleeping: hidden) }
    }

    /// Автопауза (звонок, полный экран, мало заряда) убирает снег целиком, как сон Mac.
    private var hidden: Bool { sleeping || store.autoPausedReason != nil }

    private func applySettings() {
        store.updateEnergyState()
        contextWatcher.setActive(store.enabled && store.preferences.autoPause)
        if lastAllScreens != store.preferences.allScreens { rebuildOverlays() }
        overlays.forEach { $0.applySettings(sleeping: hidden) }
        statusItem?.button?.appearsDisabled = !store.enabled || store.isEffectivelyPaused
    }

    private func trackerTick() {
        guard store.enabled, !hidden else { return }
        tickCount &+= 1
        let now = CACurrentMediaTime()
        let interacting = NSEvent.pressedMouseButtons != 0 || now < fastTrackingUntil
        guard interacting || tickCount % 15 == 0 else { return }
        refreshWindows(now: now)
    }

    private func refreshWindows(now: CFTimeInterval = CACurrentMediaTime()) {
        guard store.enabled, !hidden else { return }
        let snapshot = WindowTracker.snapshot()
        var changed = false
        for overlay in overlays where overlay.update(snapshot: snapshot) { changed = true }
        // Window animations (tiling, minimise, Mission Control) run without a held button.
        if changed { fastTrackingUntil = now + 0.6 }
    }

    private func observeEnvironment() {
        let notifications = NotificationCenter.default
        observers.append(notifications.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildOverlays() }
        })
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            observers.append(notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.applySettings() }
            })
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sleeping = true; self?.applySettings() }
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sleeping = false; self?.rebuildOverlays() }
            })
        }
    }
}

@main
struct SugrobMain {
    @MainActor static func main() {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--diagnostics") {
            runDiagnostics(arguments: arguments)
            return
        }
        let existing = NSRunningApplication.runningApplications(withBundleIdentifier: "local.sugrob.app")
            .first { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if let existing {
            existing.activate(options: [.activateAllWindows])
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }

    /// Average CPU time to build one frame's vertices, ms.
    @MainActor private static func meshMilliseconds(_ world: SnowWorld) -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<20 { _ = SnowMesh.vertices(world: world, opacity: 1) }
        return (CFAbsoluteTimeGetCurrent() - start) / 20 * 1000
    }

    /// `--feature-demo`: icicles (one breaking, one shattered), a snowman eyeing the cursor, a thawing
    /// active window with drops, a thrown splat, a finger groove and frost with a cursor-melted hole.
    @MainActor private static func featureDemo(_ world: SnowWorld) {
        let frame = 1.0 / 60
        world.icicleTimeScale = 400
        world.activeSurfaceID = 2
        for _ in 0..<900 { world.update(delta: frame) }
        world.icicleTimeScale = 1
        // Snowman on the right window (top edge y = 450).
        func makeBall(at x: Double, rolls: Double, onto support: Snowball?) {
            world.seedSnow(depth: 18)
            let start = Point(x, 443)
            guard world.beginDrag(at: start) else { return }
            var cursor = start
            for step in stride(from: 4.0, through: rolls, by: 4) { cursor = Point(x + step, 443); world.drag(to: cursor) }
            if let support, let ball = world.balls.last {
                let offsetY = ball.position.y - cursor.y
                world.drag(to: Point(support.position.x, support.position.y - support.radius - ball.radius - offsetY))
            }
            world.endDrag()
            for _ in 0..<4 { world.update(delta: frame) }
        }
        makeBall(at: 1080, rolls: 120, onto: nil)
        makeBall(at: 900, rolls: 56, onto: world.balls.last)
        makeBall(at: 960, rolls: 24, onto: world.balls.last)
        world.seedSnow(depth: 15)
        for _ in 0..<5 { world.update(delta: frame) }
        // Finger groove across the left window's drift (top edge y = 275).
        if world.beginCarve(at: Point(300, 266)) {
            for x in stride(from: 302.0, through: 360, by: 2) { world.carve(to: Point(x, 268 + sin(x * 0.2))) }
            world.endCarve()
        }
        world.setPointer(Point(700, 520))
        world.setPointer(Point(640, 560))
        world.forceFrost(level: 1)
        world.setPointer(Point(120, 110))   // melts a hole in the top-left frost
        world.setPointer(Point(160, 150))
        world.throwSnowball(from: Point(260, 760), velocity: Point(520, -980), radius: 11)
        for _ in 0..<200 { world.update(delta: frame) }
        for _ in 0..<4 { world.releaseMeltDrop(on: 2) }
        for _ in 0..<60 { world.update(delta: frame) }
        world.throwSnowball(from: Point(1180, 300), velocity: Point(-260, -700), radius: 10)
        // Break the longest icicle on the low window (it shatters on the ground), then one on the
        // high window (still tumbling when the frame is rendered).
        func breakLongest(onSurfaceAt y: Double) {
            let candidates = world.icicles.compactMap { icicle -> (Icicle, SurfaceGeometry)? in
                guard let g = world.surfaces.first(where: { $0.geometry.id == icicle.surfaceID })?.geometry, g.y == y else { return nil }
                return (icicle, g)
            }
            guard let (icicle, g) = candidates.max(by: { $0.0.length < $1.0.length }) else { return }
            world.breakIcicle(at: Point(g.x + icicle.fraction * g.width, g.y + 3))
        }
        for _ in 0..<6 { world.update(delta: frame) }
        breakLongest(onSurfaceAt: 815)
        for _ in 0..<14 { world.update(delta: frame) }
        breakLongest(onSurfaceAt: 275)
        for _ in 0..<18 { world.update(delta: frame) }
        world.setPointer(Point(160, 152))
    }

    /// `--shake`: shakes the left window hard and renders the drift breaking off.
    @MainActor private static func shakeDemo(_ world: SnowWorld) {
        let base = world.surfaces
        guard let index = base.firstIndex(where: { $0.geometry.id == 1 }) else { return }
        for frame in 0..<30 {
            let dx = sin(Double(frame) / 60 * 2 * .pi * 4.5) * 70
            let geometries = base.map { surface -> SurfaceGeometry in
                var g = surface.geometry
                if g.id == base[index].geometry.id { g.x += dx }
                return g
            }
            world.setSurfaces(geometries)
            world.update(delta: 1.0 / 60)
        }
        for _ in 0..<20 { world.update(delta: 1.0 / 60) }
    }

    @MainActor private static func runDiagnostics(arguments: [String]) {
        do {
            let context = try MetalContext()
            let snapshot = WindowTracker.snapshot()
            let world = SnowWorld(width: 1440, height: 900)
            world.setSurfaces(SurfaceResolver.resolve(windows: [
                WindowFrame(id: 1, rect: Rect(x: 130, y: 275, width: 650, height: 360)),
                WindowFrame(id: 2, rect: Rect(x: 865, y: 450, width: 420, height: 300)),
                WindowFrame(id: 3, rect: Rect(x: 440, y: 815, width: 560, height: 74))
            ], width: 1440, height: 900))
            world.warmStart(); world.seedSnow(depth: 15)
            let start = CFAbsoluteTimeGetCurrent()
            for _ in 0..<1200 { world.update(delta: 1.0 / 60) }
            let duration = CFAbsoluteTimeGetCurrent() - start
            if arguments.contains("--chunks") {
                world.brush(at: Point(450, 269), tool: .shovel, velocity: Point(700, 80))
                for _ in 0..<24 { world.update(delta: 1.0 / 60) }
            }
            if arguments.contains("--feature-demo") { featureDemo(world) }
            if arguments.contains("--shake") { shakeDemo(world) }
            if let index = arguments.firstIndex(of: "--render-preview"), arguments.indices.contains(index + 1) {
                try context.renderPNG(world: world, to: URL(fileURLWithPath: arguments[index + 1]))
            }
            var report: [String: Any] = ["metal": context.device.name, "screens": NSScreen.screens.count,
                "trackedWindows": snapshot.windowCount, "simulationFrames": 1200,
                "simulationSeconds": duration, "particles": world.particles.count,
                "surfaces": world.surfaces.count, "chunks": world.chunks.count, "vertexStride": MemoryLayout<GPUVertex>.stride,
                "icicles": world.icicles.count, "fallingIcicles": world.fallingIcicles.count, "shards": world.shards.count,
                "drops": world.drops.count, "splats": world.splats.count, "frostSegments": world.frostSegments.count,
                "vertices": SnowMesh.vertices(world: world, opacity: 1).count,
                "meshMilliseconds": meshMilliseconds(world)]
            if arguments.contains("--feature-demo") {
                report["icicleRoots"] = world.icicles.compactMap { icicle -> [Double]? in
                    guard let g = world.surfaces.first(where: { $0.geometry.id == icicle.surfaceID })?.geometry else { return nil }
                    return [(g.x + icicle.fraction * g.width).rounded(), g.y, icicle.length.rounded()]
                }
                report["dropPositions"] = world.drops.map { [$0.position.x.rounded(), $0.position.y.rounded()] }
            }
            if arguments.contains("--windows") {
                report["desktopSurfaces"] = NSScreen.screens.enumerated().map { index, screen -> [String: Any] in
                    let edges = WindowTracker.surfaces(for: screen, snapshot: snapshot).map { edge -> [String: Any] in
                        ["id": edge.id, "x": edge.x, "y": edge.y, "width": edge.width,
                         "exposedBins": edge.exposed.filter { $0 }.count, "totalBins": edge.binCount]
                    }
                    return ["display": index, "width": screen.frame.width, "height": screen.frame.height, "edges": edges]
                }
            }
            let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            print(String(decoding: data, as: UTF8.self))
        } catch {
            FileHandle.standardError.write(Data("Сугроб: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
