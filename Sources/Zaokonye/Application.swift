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
    private var settingsPanel: SettingsPanelController?
    private var trackerTimer: Timer?
    private var subscription: AnyCancellable?
    private var observers: [NSObjectProtocol] = []
    private var sleeping = false
    private var lastAllScreens = true
    private var tickCount: UInt64 = 0
    private var fastTrackingUntil: CFTimeInterval = 0
    private var fastTimer: Timer?
    private var mouseMonitor: Any?
    private var lastWindowChange: CFTimeInterval = 0
    private let contextWatcher = ContextWatcher()
    private let hotkeys = Hotkeys()
    private var capture: ScreenCapture?
    private var sound: SoundEngine?
    private var eventTimer: Timer?
    private var globe: SnowGlobeWindow?
    private var tintTimer: Timer?
    private var tintGeneration = 0
    private var lastTintKey = ""
    /// Sound engine failed to start; retry only when the user toggles «Звуки» again (no retry storm).
    private var soundStartFailed = false
    private var lastSoundsPref = false
    /// Fast user switching: another user's session is in front, keep everything hidden.
    private var sessionActive = true
    /// Displays and their frames the overlays were built for.
    private var screenFingerprint = ""
    /// New Year countdown in the menu bar: a 30 s check, 1 s only around midnight of 31 December.
    private var festiveTimer: Timer?
    // Easter egg: Christmas songs in Spotify / Music.
    private let nowPlaying = NowPlayingWatcher()
    private let sleigh = SleighFlyover()
    private let eggToast = Toast()
    private var eggTimer: Timer?
    private var eggBeat = 0
    private var nextSleigh: Date = .distantPast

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
        contextWatcher.onFullscreenDisplaysChange = { [weak self] _ in self?.applySettings() }
        setupCapture()
        rebuildOverlays()
        // objectWillChange fires for every published change; coalesce bursts into one apply per runloop turn.
        subscription = store.objectWillChange
            .debounce(for: .milliseconds(0), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.applySettings() }
        startTracking()
        observeEnvironment()
        startEventTimer()
        let tint = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshTint(force: true) }
        }
        tintTimer = tint
        RunLoop.main.add(tint, forMode: .common)
        scheduleFestiveCheck(every: 30)
        nowPlaying.onChange = { [weak self] egg in self?.setEasterEgg(egg) }
        store.onSpawnSnowman = { [weak self] in self?.spawnSnowman() }
        // Start everything that applySettings switches on (auto-pause, song watcher, sounds, globe)
        // right away instead of waiting for the first settings change.
        applySettings()
        let firstLaunch = !UserDefaults.standard.bool(forKey: "Zaokonye.HasLaunched")
        if firstLaunch {
            // Snow on the windows at once, not after a few minutes of snowfall.
            overlays.forEach { $0.seed() }
        }
        if firstLaunch || ProcessInfo.processInfo.arguments.contains("--show-settings") || context == nil {
            UserDefaults.standard.set(true, forKey: "Zaokonye.HasLaunched")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.showPopover() }
        }
        if ProcessInfo.processInfo.arguments.contains("--smoke-test") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { NSApp.terminate(nil) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        trackerTimer?.invalidate()
        eventTimer?.invalidate()
        tintTimer?.invalidate()
        festiveTimer?.invalidate()
        eggTimer?.invalidate()
        sleigh.land()
        hotkeys.unregister()
        sound?.stop()
        globe?.close()
        contextWatcher.setActive(false)
        overlays.forEach { $0.close() }
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showPopover(); return false }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "snowflake", accessibilityDescription: T("Заоконье — настройки", "Zaokonye settings"))
            button.image?.isTemplate = true
            button.toolTip = T("Заоконье — времена года на окнах", "Zaokonye: seasons on your windows")
            button.target = self; button.action = #selector(statusClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        settingsPanel = SettingsPanelController(store: store, context: context)
    }

    @objc private func statusClicked(_ sender: Any?) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            guard let button = statusItem?.button else { return }
            let menu = NSMenu()
            let pause = NSMenuItem(title: store.paused ? T("Продолжить", "Resume") : T("Пауза", "Pause"), action: #selector(togglePause), keyEquivalent: "")
            pause.target = self; menu.addItem(pause)
            let clear = NSMenuItem(title: T("Убрать снег", "Clear windows"), action: #selector(clearSnow), keyEquivalent: "")
            clear.target = self; menu.addItem(clear)
            let snowman = NSMenuItem(title: T("Слепить снеговика", "Build a snowman"), action: #selector(spawnSnowmanFromMenu), keyEquivalent: "")
            snowman.target = self; menu.addItem(snowman)
            menu.addItem(.separator())
            let preferences = NSMenuItem(title: T("Настройки…", "Settings…"), action: #selector(openSettings), keyEquivalent: ",")
            preferences.target = self; menu.addItem(preferences)
            menu.addItem(NSMenuItem(title: T("Выйти из Заоконья", "Quit Zaokonye"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
        } else if settingsPanel?.isShown == true { settingsPanel?.close() } else { showPopover() }
    }

    @objc private func togglePause() { store.paused.toggle() }
    @objc private func clearSnow() { store.onClear?() }
    @objc private func spawnSnowmanFromMenu() { spawnSnowman() }
    @objc private func openSettings() { showPopover() }

    private func showPopover() {
        guard let button = statusItem?.button, let window = button.window else { return }
        settingsPanel?.show(anchor: window.convertToScreen(button.convert(button.bounds, to: nil)))
    }

    private static func fingerprint(allScreens: Bool) -> String {
        let screens = allScreens ? NSScreen.screens : Array(NSScreen.screens.prefix(1))
        return screens.map { screen in
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue ?? -1
            return "\(id):\(screen.frame.integral):\(screen.backingScaleFactor)"
        }.joined(separator: "|")
    }

    /// Rebuilds overlays only if the set of displays or their geometry changed; drifts survive otherwise.
    private func rebuildOverlaysIfNeeded() {
        if Self.fingerprint(allScreens: store.preferences.allScreens) != screenFingerprint || overlays.isEmpty {
            rebuildOverlays()
        } else {
            applySettings()
        }
    }

    private func rebuildOverlays() {
        screenFingerprint = Self.fingerprint(allScreens: store.preferences.allScreens)
        overlays.forEach { $0.close() }; overlays = []
        guard let context else { return }
        let snapshot = WindowTracker.snapshot()
        let screens = store.preferences.allScreens ? NSScreen.screens : Array(NSScreen.screens.prefix(1))
        overlays = screens.map { DesktopOverlay(screen: $0, context: context, settings: store, snapshot: snapshot) }
        lastAllScreens = store.preferences.allScreens
        overlays.forEach { $0.applySettings(sleeping: hidden(for: $0)) }
        globe?.ensureOnScreen()
        refreshTint(force: true)
    }

    /// Автопауза (звонок, полный экран, мало заряда) убирает снег целиком, как сон Mac.
    private var hidden: Bool { sleeping || !sessionActive || store.autoPausedReason != nil }

    /// A display covered by a fullscreen app loses its snow; other displays keep it.
    private func hidden(for overlay: DesktopOverlay) -> Bool {
        hidden || contextWatcher.fullscreenDisplays.contains(ContextWatcher.displayID(of: overlay.screen))
    }

    private func applySettings() {
        store.updateEnergyState()
        contextWatcher.setActive(store.enabled && store.preferences.autoPause)
        if lastAllScreens != store.preferences.allScreens { rebuildOverlays() }
        overlays.forEach { $0.applySettings(sleeping: hidden(for: $0)) }
        statusItem?.button?.appearsDisabled = !store.enabled || store.isEffectivelyPaused
        applySound()
        applyGlobe()
        nowPlaying.setActive(store.enabled && store.preferences.easterEggs)
        refreshTint(force: false)
    }

    // MARK: Easter egg

    private func spawnSnowman() {
        // Main screen first, then the others.
        let ordered = overlays.sorted { a, _ in a.screen == NSScreen.main }
        for overlay in ordered where overlay.spawnSnowman() { return }
    }

    private func setEasterEgg(_ egg: EasterEgg?) {
        guard store.easterEgg != egg else { return }
        store.easterEgg = egg
        eggTimer?.invalidate(); eggTimer = nil
        guard let egg else { sleigh.land(); return }
        eggToast.show(symbol: egg.toastSymbol, title: egg.toastTitle, duration: 3.5)
        if egg == .jingleBells {
            if overlays.allSatisfy({ $0.world.snowmen.isEmpty }) { spawnSnowman() }
            nextSleigh = .distantPast
        }
        // ~2 beats a second for the dance and the bells; a sleigh every 40 s while the song plays.
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.eggTick() }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        eggTimer = timer
        eggTick()
    }

    private func eggTick() {
        guard let egg = store.easterEgg, store.enabled, !hidden, !store.paused else { return }
        eggBeat &+= 1
        guard egg == .jingleBells else { return }
        overlays.forEach { $0.dance(beat: eggBeat) }
        if !sleigh.isFlying, Date() >= nextSleigh, let screen = NSScreen.main {
            sleigh.fly(on: screen)
            nextSleigh = Date().addingTimeInterval(40)
        }
        // Sleigh bells follow the sleigh across the stereo field.
        if let progress = sleigh.progress, let sound, sound.running {
            sound.play(.tinkle, volume: 0.35, pan: Float(progress * 2 - 1))
        }
    }

    // MARK: New Year countdown

    private func scheduleFestiveCheck(every seconds: TimeInterval) {
        festiveTimer?.invalidate()
        let timer = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.festiveTick() }
        }
        timer.tolerance = seconds > 1 ? 5 : 0.05
        RunLoop.main.add(timer, forMode: .common)
        festiveTimer = timer
    }

    private func festiveTick() {
        let calendar = Calendar.current
        let c = calendar.dateComponents([.month, .day, .hour, .minute], from: Date())
        let nearMidnight = store.preferences.newYear &&
            ((c.month == 12 && c.day == 31 && c.hour == 23 && (c.minute ?? 0) >= 58) ||
             (c.month == 1 && c.day == 1 && c.hour == 0 && (c.minute ?? 0) < 3))
        let wanted: TimeInterval = nearMidnight ? 1 : 30
        if festiveTimer?.timeInterval != wanted { scheduleFestiveCheck(every: wanted) }
        let label = NewYearCountdown.label(for: store.holiday)
        let title: String
        if let label { title = " \(label)" }
        else if store.holiday == .midnightSalute { title = T(" С Новым годом!", " Happy New Year!") }
        else { title = "" }
        if let button = statusItem?.button, button.title != title {
            button.title = title
            button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
            statusItem?.length = title.isEmpty ? NSStatusItem.squareLength : NSStatusItem.variableLength
        }
    }

    // MARK: Photo and GIF

    private func setupCapture() {
        let capture = ScreenCapture(store: store)
        self.capture = capture
        Toast.anchor = { [weak self] in
            guard let button = self?.statusItem?.button, let window = button.window else { return nil }
            return window.convertToScreen(button.convert(button.bounds, to: nil))
        }
        store.onCapture = { [weak self] kind in
            guard let self else { return }
            // Панель не должна попасть в кадр: закрываем и ждём, пока она растает.
            let wasShown = self.settingsPanel?.isShown == true
            if wasShown { self.settingsPanel?.close() }
            DispatchQueue.main.asyncAfter(deadline: .now() + (wasShown ? 0.35 : 0)) { self.capture?.start(kind) }
        }
        hotkeys.onAction = { [weak self] action in
            self?.capture?.start(action == .photo ? .photo : .gif)
        }
        store.hotkeyConflicts = hotkeys.register()
    }

    // MARK: Sounds

    /// The 30 Hz event drain runs only while sounds are on and snow is shown; otherwise the world's event
    /// queue simply stays capped (SnowWorld keeps at most 64). Re-checked by the calm tracker tick.
    private func startEventTimer() {
        let wanted = store.preferences.sounds && store.enabled && !hidden
        if !wanted {
            if let eventTimer {
                eventTimer.invalidate(); self.eventTimer = nil
                overlays.forEach { _ = $0.world.drainEvents() }
            }
            return
        }
        guard eventTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.drainEvents() }
        }
        timer.tolerance = 0.005
        eventTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// События мира забираем всегда (очередь не растёт), а звучат они, только когда звуки включены.
    private func drainEvents() {
        let sound = (store.preferences.sounds && sound?.running == true) ? self.sound : nil
        let span = NSScreen.screens.reduce(into: (minX: CGFloat.infinity, maxX: -CGFloat.infinity)) {
            $0.minX = min($0.minX, $1.frame.minX); $0.maxX = max($0.maxX, $1.frame.maxX)
        }
        for overlay in overlays {
            let events = overlay.world.drainEvents()
            guard let sound, !events.isEmpty else { continue }
            for event in events {
                let x = overlay.screen.frame.minX + CGFloat(Self.position(of: event).x)
                let pan = span.maxX > span.minX ? Float((x - span.minX) / (span.maxX - span.minX) * 2 - 1) : 0
                sound.play(event, pan: pan)
            }
        }
        sound?.tick()
    }

    private static func position(of event: SnowEvent) -> Point {
        switch event {
        case let .chunkLanded(p, _), let .driftShaken(p), let .icicleBroke(p), let .icicleShattered(p),
             let .snowballSplat(p), let .snowmanJumped(p), let .snowmanShattered(p), let .snowmanAssembled(p),
             let .scraped(p, _):
            return p
        }
    }

    private func applySound() {
        let wanted = store.preferences.sounds
        if wanted != lastSoundsPref { soundStartFailed = false; lastSoundsPref = wanted }
        // A running output keeps coreaudiod from letting the Mac idle-sleep: run the engine only while
        // snow is actually visible and moving.
        let audible = wanted && store.enabled && !hidden && !store.paused
        guard audible else { sound?.stop(); return }
        if sound == nil { sound = SoundEngine() }
        if sound?.running == false, !soundStartFailed {
            do { try sound?.start() } catch {
                soundStartFailed = true
                let message = T("Звук: \(error.localizedDescription)", "Sound: \(error.localizedDescription)")
                if store.errorMessage != message { store.errorMessage = message }
            }
        }
        let wind = store.configuration.wind
        sound?.setWind(strength: hypot(wind.x, wind.y), blizzard: store.configuration.snowfall == .blizzard, audible: true)
    }

    // MARK: Snow globe

    private func applyGlobe() {
        if store.preferences.snowGlobe {
            if globe == nil {
                let globe = SnowGlobeWindow()
                self.globe = globe
                globe.show()
            }
            globe?.sim.paused = !store.enabled || hidden || store.paused
        } else if let globe {
            globe.close()
            self.globe = nil
        }
    }

    // MARK: Wallpaper tint

    /// Пересчитывает оттенок снега под обои. Без `force` — только если сменились настройка или тема.
    private func refreshTint(force: Bool) {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let key = "\(store.preferences.wallpaperTint)-\(dark)-\(overlays.count)"
        guard force || key != lastTintKey else { return }
        lastTintKey = key
        tintGeneration += 1
        let generation = tintGeneration
        guard store.preferences.wallpaperTint else {
            overlays.forEach { $0.renderer.tint = WallpaperTint.neutral }
            return
        }
        let jobs = overlays.map { (screen: $0.screen, url: NSWorkspace.shared.desktopImageURL(for: $0.screen)) }
        Task.detached(priority: .utility) {
            // Чтение и уменьшение обоев (бывают 6K HEIC) — не на главном потоке.
            let tints = jobs.map { job -> SIMD3<Float> in
                guard let url = job.url, let average = WallpaperTint.averageColor(of: url, dark: dark) else { return WallpaperTint.neutral }
                return WallpaperTint.tint(from: average, dark: dark)
            }
            await MainActor.run { [weak self] in
                guard let self, generation == self.tintGeneration else { return }
                for (index, overlay) in self.overlays.enumerated() where index < tints.count && overlay.screen == jobs[index].screen {
                    overlay.renderer.tint = tints[index]
                }
            }
        }
    }

    // MARK: Window tracking
    //
    // Calm desktop: one WindowServer read every 0.4 s (timer with tolerance, so the system can coalesce it).
    // A global mouse monitor (mouse events need no Accessibility permission) switches to fast mode on
    // mouse-down/drag in any app; fast mode reads at 60 Hz only while windows are actually moving and probes
    // at 10 Hz otherwise (drawing or selecting in another app doesn't poll WindowServer 60×/s).
    // Window animations without a button (tiling, minimise) are caught by the calm read and also go fast.

    private func startTracking() {
        let calm = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.calmTick() }
        }
        calm.tolerance = 0.15
        trackerTimer = calm
        RunLoop.main.add(calm, forMode: .common)
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated { self?.beginFastTracking(for: 0.5) }
        }
    }

    private func calmTick() {
        startEventTimer()
        guard store.enabled, !hidden else { stopFastTracking(); return }
        if fastTimer == nil { refreshWindows() }
    }

    private func beginFastTracking(for seconds: Double) {
        guard store.enabled, !hidden else { return }
        fastTrackingUntil = max(fastTrackingUntil, CACurrentMediaTime() + seconds)
        guard fastTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.fastTick() }
        }
        fastTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        refreshWindows()
    }

    private func stopFastTracking() {
        fastTimer?.invalidate(); fastTimer = nil
    }

    private func fastTick() {
        let now = CACurrentMediaTime()
        guard store.enabled, !hidden else { stopFastTracking(); return }
        let held = NSEvent.pressedMouseButtons & 1 != 0
        if held { fastTrackingUntil = max(fastTrackingUntil, now + 0.3) }
        guard now < fastTrackingUntil else { stopFastTracking(); return }
        tickCount &+= 1
        // Every tick while something moved in the last 0.25 s, otherwise a 10 Hz probe.
        guard now - lastWindowChange < 0.25 || tickCount % 6 == 0 else { return }
        refreshWindows(now: now)
    }

    private func refreshWindows(now: CFTimeInterval = CACurrentMediaTime()) {
        guard store.enabled, !hidden else { return }
        let snapshot = WindowTracker.snapshot()
        var changed = false
        for overlay in overlays where overlay.update(snapshot: snapshot) { changed = true }
        if changed {
            lastWindowChange = now
            // Window animations (tiling, minimise, Mission Control) run without a held button.
            if fastTimer == nil { beginFastTracking(for: 0.6) } else { fastTrackingUntil = max(fastTrackingUntil, now + 0.6) }
        }
    }

    private func observeEnvironment() {
        let notifications = NotificationCenter.default
        observers.append(notifications.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildOverlaysIfNeeded() }
        })
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            observers.append(notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.applySettings() }
            })
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshTint(force: true) }
        })
        // Смена светлой/тёмной темы — динамические обои меняют кадр.
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshTint(force: true) }
        })
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sleeping = true; self?.applySettings() }
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // Keep drifts and snowmen: rebuild only if the displays really changed while asleep.
                MainActor.assumeIsolated { self?.sleeping = false; self?.rebuildOverlaysIfNeeded() }
            })
        }
        observers.append(workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sessionActive = false; self?.applySettings() }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sessionActive = true; self?.rebuildOverlaysIfNeeded() }
        })
    }
}

@main
struct ZaokonyeMain {
    @MainActor static func main() {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--diagnostics") {
            runDiagnostics(arguments: arguments)
            return
        }
        let existing = NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.moomiytroll.zaokonye")
            .first { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if let existing {
            existing.activate(options: [.activateAllWindows])
            return
        }
        SettingsMigration.run()
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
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

    /// `--snowman-demo <phase>`: a living snowman caught in one phase of its life, on its own desktop:
    /// a low window (1), a tall window reaching the bottom of the screen (2) and a small low one (3).
    /// Phases: idle, walk, jump, climb, teeter, fall, shattered, reassemble, sit, wave.
    @MainActor private static func snowmanDemo(_ world: SnowWorld, phase: String) -> [String: Any] {
        let frame = 1.0 / 60
        func run(_ seconds: Double) { for _ in 0..<Int(seconds * 60) { world.update(delta: frame) } }
        func runUntil(_ limit: Double, _ done: () -> Bool) { var t = 0.0; while t < limit, !done() { world.update(delta: frame); t += frame } }
        var snowman: SnowmanCharacter? { world.snowmen.first }
        world.setPointer(Point(-2000, -2000))
        switch phase {
        case "climb":
            world.spawnSnowman(at: Point(800, 898))
            world.snowmanPerform(.climbOrJump)
            runUntil(8) { snowman?.state == .climbing }
            run(4.2)
        case "jump":
            world.spawnSnowman(at: Point(1180, 898))
            world.snowmanPerform(.climbOrJump)
            runUntil(8) { snowman?.state == .jumping }
            run(0.16)
        case "walk":
            world.spawnSnowman(at: Point(300, 470))
            world.snowmanPerform(.walk(toX: 560))
            run(1.15)
        case "teeter", "fall":
            world.spawnSnowman(at: Point(560, 470))
            world.snowmanPerform(.walkOffEdge(direction: 1))
            runUntil(8) { snowman?.state == .teetering }
            run(phase == "teeter" ? 0.5 : 1.1 + 0.3)
        case "shattered", "reassemble":
            world.spawnSnowman(at: Point(560, 470))
            world.snowmanPerform(.knockOff(velocity: Point(160, -200)))
            runUntil(8) { snowman?.state == .shattered }
            run(phase == "shattered" ? 0.3 : 0)
            if phase == "reassemble" {
                runUntil(8) { snowman?.state == .assembling }
                run(0.62)
            }
        case "sit":
            world.spawnSnowman(at: Point(400, 470))
            world.snowmanPerform(.sit); run(1.2)
        case "wave":
            world.spawnSnowman(at: Point(400, 470))
            world.setPointer(Point(470, 400))
            world.snowmanPerform(.wave); run(0.55)
        default:
            world.spawnSnowman(at: Point(400, 470))
            world.setPointer(Point(530, 380))
            world.snowmanPerform(.idle(duration: 60)); run(1.4)
        }
        guard let c = snowman else { return ["snowman": "missing"] }
        return ["snowmanState": c.state.rawValue, "snowmanFoot": [c.foot.x.rounded(), c.foot.y.rounded()],
                "snowmanSurface": c.surfaceID.map { Int($0) } ?? -1, "snowmanPieces": c.pieces.count,
                "snowmanEvents": world.drainEvents().map { "\($0)".components(separatedBy: "(").first ?? "" }]
    }

    @MainActor private static func runDiagnostics(arguments: [String]) {
        do {
            let context = try MetalContext()
            if let i = arguments.firstIndex(of: "--festive"), arguments.indices.contains(i + 1) {
                try FestiveDiagnostics.render(arguments: arguments, context: context, to: URL(fileURLWithPath: arguments[i + 1]))
                return
            }
            if let i = arguments.firstIndex(of: "--demo"), arguments.indices.contains(i + 1) {
                L10n.isRussian = !arguments.contains("--english")
                try DemoScenes.run(arguments: arguments, context: context, folder: URL(fileURLWithPath: arguments[i + 1]))
                return
            }
            if arguments.contains("--bench") {
                let data = try JSONSerialization.data(withJSONObject: Benchmark.run(arguments: arguments, context: context),
                                                      options: [.prettyPrinted, .sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                return
            }
            let snapshot = WindowTracker.snapshot()
            let world = SnowWorld(width: 1440, height: 900)
            let snowmanPhase = arguments.firstIndex(of: "--snowman-demo").flatMap {
                arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : "idle"
            }
            world.setSurfaces(SurfaceResolver.resolve(windows: snowmanPhase != nil ? [
                WindowFrame(id: 1, rect: Rect(x: 140, y: 470, width: 520, height: 300)),
                WindowFrame(id: 2, rect: Rect(x: 860, y: 300, width: 320, height: 600)),
                WindowFrame(id: 3, rect: Rect(x: 1250, y: 790, width: 170, height: 110))
            ] : [
                WindowFrame(id: 1, rect: Rect(x: 130, y: 275, width: 650, height: 360)),
                WindowFrame(id: 2, rect: Rect(x: 865, y: 450, width: 420, height: 300)),
                WindowFrame(id: 3, rect: Rect(x: 440, y: 815, width: 560, height: 74))
            ], width: 1440, height: 900))
            // `--snowfall light|steady|blizzard`, `--wind x,y`: the snowfall for previews.
            if let index = arguments.firstIndex(of: "--snowfall"), arguments.indices.contains(index + 1),
               let snowfall = Snowfall(rawValue: arguments[index + 1]) { world.configuration.snowfall = snowfall }
            if let index = arguments.firstIndex(of: "--wind"), arguments.indices.contains(index + 1) {
                let parts = arguments[index + 1].split(separator: ",").compactMap { Double($0) }
                if parts.count == 2 { world.configuration.wind = Point(parts[0], parts[1]) }
            }
            // `--season spring|summer|autumn|winter`, `--night` (fireflies in summer).
            world.applySeasonArguments(arguments)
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
            var snowmanReport: [String: Any] = [:]
            if let snowmanPhase { snowmanReport = snowmanDemo(world, phase: snowmanPhase) }
            // `--tint warm|cool|r,g,b`: wallpaper tint for the shader.
            var tint = SIMD3<Float>(1, 1, 1)
            if let index = arguments.firstIndex(of: "--tint"), arguments.indices.contains(index + 1) {
                switch arguments[index + 1] {
                case "warm": tint = SIMD3(1.0, 0.86, 0.7)
                case "cool": tint = SIMD3(0.78, 0.88, 1.0)
                default:
                    let parts = arguments[index + 1].split(separator: ",").compactMap { Float($0) }
                    if parts.count == 3 { tint = SIMD3(parts[0], parts[1], parts[2]) }
                }
            }
            if let index = arguments.firstIndex(of: "--render-preview"), arguments.indices.contains(index + 1) {
                let scale = arguments.firstIndex(of: "--scale").flatMap { arguments.indices.contains($0 + 1) ? Int(arguments[$0 + 1]) : nil } ?? 1
                // Snowman demos show their window panes so climbing and falling read in the picture.
                let panes = snowmanPhase == nil && !arguments.contains("--panes") ? [] : world.surfaces.filter { $0.geometry.id != 0 }.map {
                    Rect(x: $0.geometry.x, y: $0.geometry.y, width: $0.geometry.width, height: $0.geometry.height)
                }
                try context.renderPNG(world: world, to: URL(fileURLWithPath: arguments[index + 1]),
                                      tint: SnowRenderer.sanitized(tint), scale: scale, backdrop: panes)
            }
            var report: [String: Any] = ["metal": context.device.name, "screens": NSScreen.screens.count,
                "trackedWindows": snapshot.windowCount, "simulationFrames": 1200,
                "simulationSeconds": duration, "particles": world.particles.count,
                "surfaces": world.surfaces.count, "chunks": world.chunks.count, "vertexStride": MemoryLayout<GPUVertex>.stride,
                "flakesInAir": world.flakesInAir,
                "icicles": world.icicles.count, "fallingIcicles": world.fallingIcicles.count, "shards": world.shards.count,
                "drops": world.drops.count, "splats": world.splats.count, "frostSegments": world.frostSegments.count,
                "snowmen": world.snowmen.count]
            report.merge(Benchmark.frameStats(world: world, context: context)) { _, new in new }
            report.merge(snowmanReport) { _, new in new }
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
            FileHandle.standardError.write(Data("Zaokonye: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
