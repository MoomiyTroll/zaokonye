import AppKit
import CoreAudio
import CoreMediaIO
import IOKit.ps
import SnowCore

/// Почему снег сам ушёл на паузу.
enum PauseReason: Equatable {
    case call
    case fullscreen
    case lowBattery

    /// Текст для чипа в предпросмотре (капс, коротко).
    var chip: String {
        switch self {
        case .call: return T("ПАУЗА: ИДЁТ ЗВОНОК", "PAUSED: CALL")
        case .fullscreen: return T("ПАУЗА: ПОЛНЫЙ ЭКРАН", "PAUSED: FULL SCREEN")
        case .lowBattery: return T("ПАУЗА: МАЛО ЗАРЯДА", "PAUSED: LOW BATTERY")
        }
    }

    /// Текст для подвала панели.
    var footer: String {
        switch self {
        case .call: return T("Автопауза: идёт звонок", "Auto-pause: call in progress")
        case .fullscreen: return T("Автопауза: приложение на весь экран", "Auto-pause: full-screen app")
        case .lowBattery: return T("Автопауза: заряд ниже 20%", "Auto-pause: battery below 20%")
        }
    }
}

/// Следит за обстановкой на Mac и сообщает, нужно ли убрать снег:
/// камера или микрофон заняты (звонок), приложение на весь экран, мало заряда без зарядки.
/// Проверка раз в ~2 с и сразу при смене активного приложения, пространства или экранов.
@MainActor
final class ContextWatcher {
    var onChange: ((PauseReason?) -> Void)?
    /// Called when the set of displays covered by a fullscreen app changes (partial fullscreen:
    /// only those displays lose their snow, the others keep it).
    var onFullscreenDisplaysChange: ((Set<CGDirectDisplayID>) -> Void)?
    private(set) var reason: PauseReason?
    private(set) var fullscreenDisplays: Set<CGDirectDisplayID> = []
    private var timer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    var isActive: Bool { timer != nil }

    /// Включает или выключает наблюдение. Выключенный наблюдатель сообщает «причины нет».
    func setActive(_ active: Bool) {
        if active == isActive { return }
        if active { start() } else { stop() }
    }

    private func start() {
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            observe(workspace, name)
        }
        observe(.default, NSApplication.didChangeScreenParametersNotification)
        evaluate()
    }

    private func stop() {
        timer?.invalidate(); timer = nil
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        publishFullscreen([])
        publish(nil)
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.evaluate()
                // Активное приложение меняется не мгновенно — перепроверяем чуть позже.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self?.evaluate() }
            }
        }
        observers.append((center, token))
    }

    func evaluate() {
        guard isActive else { return }
        let next: PauseReason?
        let fullscreen = frontmostFullscreenDisplays()
        let allCovered = !fullscreen.isEmpty && fullscreen.count >= NSScreen.screens.count
        publishFullscreen(allCovered ? [] : fullscreen)
        if Self.cameraInUse() || microphoneInUse() {
            next = .call
        } else if allCovered {
            next = .fullscreen
        } else if Self.batteryLow() {
            next = .lowBattery
        } else {
            next = nil
        }
        publish(next)
    }

    private func publishFullscreen(_ displays: Set<CGDirectDisplayID>) {
        guard displays != fullscreenDisplays else { return }
        fullscreenDisplays = displays
        onFullscreenDisplaysChange?(displays)
    }

    private func publish(_ next: PauseReason?) {
        guard next != reason else { return }
        reason = next
        onChange?(next)
    }

    // MARK: Camera (CoreMediaIO)

    private static func cameraInUse() -> Bool {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &devices) == noErr else { return false }
        address.mSelector = CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere)
        for device in devices.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size) {
            var running: UInt32 = 0
            var runningUsed: UInt32 = 0
            let status = CMIOObjectGetPropertyData(device, &address, 0, nil,
                                                   UInt32(MemoryLayout<UInt32>.size), &runningUsed, &running)
            if status == noErr, running != 0 { return true }
        }
        return false
    }

    // MARK: Microphone (CoreAudio)

    /// Микрофон пишет какой-то другой процесс. Приложение само звук не использует, но свой PID всё равно исключаем.
    private func microphoneInUse() -> Bool {
        if let processes = Self.audioObjects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList) {
            for process in processes {
                guard Self.uint32(process, kAudioProcessPropertyIsRunningInput) == 1 else { continue }
                var pid: pid_t = 0
                var size = UInt32(MemoryLayout<pid_t>.size)
                var address = Self.address(kAudioProcessPropertyPID)
                if AudioObjectGetPropertyData(process, &address, 0, nil, &size, &pid) == noErr, pid == ownPID { continue }
                return true
            }
            return false
        }
        // Запасной путь: занято ли хоть одно устройство ввода (без разбора по процессам).
        guard let devices = Self.audioObjects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices) else { return false }
        for device in devices where Self.hasInputStreams(device) {
            if Self.uint32(device, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1 { return true }
        }
        return false
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func audioObjects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID]? {
        var address = address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr else { return nil }
        if size == 0 { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &objects) == noErr else { return nil }
        return Array(objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func hasInputStreams(_ device: AudioObjectID) -> Bool {
        var address = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    // MARK: Fullscreen (CGWindowList, только рамки — разрешение на запись экрана не нужно)

    /// Displays fully covered by a window of the frontmost app.
    private func frontmostFullscreenDisplays() -> Set<CGDirectDisplayID> {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ownPID,
              let primary = NSScreen.screens.first else { return [] }
        // Рамки CGWindow — от левого верхнего угла главного экрана, у NSScreen — от левого нижнего.
        let screens = NSScreen.screens.map { screen -> (id: CGDirectDisplayID, rect: CGRect, notch: CGFloat) in
            let frame = screen.frame
            return (Self.displayID(of: screen),
                    CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height),
                    screen.safeAreaInsets.top)
        }
        let dockPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
        // Desktop elements are needed too: the Dock puts a backdrop behind a fullscreen window.
        let options: CGWindowListOption = [.optionOnScreenOnly]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        var bounds: [CGRect] = [], backdrops: [CGRect] = []
        for info in list {
            guard let pid = (info[kCGWindowOwnerPID as String] as? Int).map(pid_t.init), let layer = info[kCGWindowLayer as String] as? Int,
                  (pid == app.processIdentifier && layer == 0) || (pid == dockPID && layer == Self.backdropLayer),
                  let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dictionary as CFDictionary) else { continue }
            if layer == 0 { bounds.append(rect) } else { backdrops.append(rect) }
        }
        let covered = Set(screens.filter { screen in
            let backdrop = backdrops.contains { Self.matches($0, screen.rect) }
            return bounds.contains { Self.covers($0, screen: screen.rect, notch: screen.notch, backdrop: backdrop) }
        }.map(\.id))
        return covered
    }

    /// The Dock's backdrop behind a fullscreen window lies just above the wallpaper.
    private static let backdropLayer = Int(CGWindowLevelForKey(.desktopWindow)) + 1

    /// A fullscreen window takes the whole display or, on a Mac with a notch, everything below the notch.
    /// A window merely stretched between the menu bar and a hidden Dock looks the same, but has no backdrop.
    static func covers(_ window: CGRect, screen: CGRect, notch: CGFloat, backdrop: Bool) -> Bool {
        if matches(window, screen) { return true }
        guard notch > 0, backdrop else { return false }
        let top = window.minY - screen.minY
        return top > 0 && top <= notch + 2 && abs(window.minX - screen.minX) <= 1 &&
            abs(window.width - screen.width) <= 1 && abs(window.maxY - screen.maxY) <= 1
    }

    static func displayID(of screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    private static func matches(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 &&
            abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }

    // MARK: Battery (IOKit power sources)

    /// Встроенная батарея ниже 20% и Mac работает от неё (не заряжается).
    private static func batteryLow() -> Bool {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  description[kIOPSIsPresentKey] as? Bool ?? true,
                  description[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue,
                  !(description[kIOPSIsChargingKey] as? Bool ?? false),
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            if Double(current) / Double(maximum) < 0.2 { return true }
        }
        return false
    }
}
