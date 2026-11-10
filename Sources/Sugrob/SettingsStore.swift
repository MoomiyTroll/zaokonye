import AppKit
import Combine
import ServiceManagement
import SnowCore

struct Preferences: Codable, Equatable {
    var snowfall: Snowfall = .steady
    var tool: SnowTool = .mitten
    var wind = Point()
    var opacity = 0.88
    var accumulation = true
    var allScreens = true
    var energyAware = true
    var maxDepth = 22.0
    var melting = true
    var icicles = true
    var frost = true
    /// Pause automatically during calls, screen sharing, fullscreen apps and low battery.
    var autoPause = true
    /// The snowman walks, hops, climbs windows, falls, shatters and reassembles.
    var livingSnowman = true
    var sounds = false
    var snowGlobe = false
    /// Snow and its shadows pick up the wallpaper's colour.
    var wallpaperTint = true

    init() {}

    // Tolerant decoding: preferences saved by older versions keep their values.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Preferences.defaults
        snowfall = try c.decodeIfPresent(Snowfall.self, forKey: .snowfall) ?? d.snowfall
        tool = (try? c.decodeIfPresent(SnowTool.self, forKey: .tool)) ?? d.tool
        wind = try c.decodeIfPresent(Point.self, forKey: .wind) ?? d.wind
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? d.opacity
        accumulation = try c.decodeIfPresent(Bool.self, forKey: .accumulation) ?? d.accumulation
        allScreens = try c.decodeIfPresent(Bool.self, forKey: .allScreens) ?? d.allScreens
        energyAware = try c.decodeIfPresent(Bool.self, forKey: .energyAware) ?? d.energyAware
        maxDepth = try c.decodeIfPresent(Double.self, forKey: .maxDepth) ?? d.maxDepth
        melting = try c.decodeIfPresent(Bool.self, forKey: .melting) ?? d.melting
        icicles = try c.decodeIfPresent(Bool.self, forKey: .icicles) ?? d.icicles
        frost = try c.decodeIfPresent(Bool.self, forKey: .frost) ?? d.frost
        autoPause = try c.decodeIfPresent(Bool.self, forKey: .autoPause) ?? d.autoPause
        livingSnowman = try c.decodeIfPresent(Bool.self, forKey: .livingSnowman) ?? d.livingSnowman
        sounds = try c.decodeIfPresent(Bool.self, forKey: .sounds) ?? d.sounds
        snowGlobe = try c.decodeIfPresent(Bool.self, forKey: .snowGlobe) ?? d.snowGlobe
        wallpaperTint = try c.decodeIfPresent(Bool.self, forKey: .wallpaperTint) ?? d.wallpaperTint
    }

    static let defaults = Preferences()
}

@MainActor
final class SettingsStore: ObservableObject {
    @Published var preferences: Preferences
    @Published var enabled = true
    @Published var paused = false
    @Published var errorMessage: String?
    @Published var loginEnabled: Bool
    @Published var economyActive = false
    /// Причина автопаузы (звонок, полный экран, мало заряда). Не трогает ручную паузу `paused`.
    @Published var autoPausedReason: PauseReason?
    /// Снимок или гифка сейчас в работе.
    @Published var capturing: CaptureKind?
    /// Нет разрешения на запись экрана — панель объясняет, где его включить.
    @Published var screenRecordingNeeded = false
    var onClear: (() -> Void)?
    var onCapture: ((CaptureKind) -> Void)?
    var onSeed: (() -> Void)?
    private var saved: AnyCancellable?

    init() {
        let data = UserDefaults.standard.data(forKey: "Sugrob.Preferences.v1")
        preferences = data.flatMap { try? JSONDecoder().decode(Preferences.self, from: $0) } ?? Preferences()
        loginEnabled = SMAppService.mainApp.status == .enabled
        saved = $preferences.dropFirst().debounce(for: .milliseconds(250), scheduler: RunLoop.main).sink { value in
            if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: "Sugrob.Preferences.v1") }
        }
    }

    var configuration: SnowConfiguration {
        var result = SnowConfiguration()
        result.snowfall = preferences.snowfall
        result.wind = preferences.wind
        result.accumulation = preferences.accumulation
        result.maxDepth = preferences.maxDepth
        result.quality = economyActive ? 0.55 : 1
        result.melting = preferences.melting
        result.icicles = preferences.icicles
        result.frost = preferences.frost
        result.livingSnowman = preferences.livingSnowman
        return result
    }

    /// Снег стоит: вручную или автоматически.
    var isEffectivelyPaused: Bool { paused || autoPausedReason != nil }

    func updateEnergyState() {
        let process = ProcessInfo.processInfo
        let active = preferences.energyAware && (process.isLowPowerModeEnabled || process.thermalState == .serious || process.thermalState == .critical)
        if economyActive != active { economyActive = active }
    }

    func setLoginEnabled(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginEnabled = SMAppService.mainApp.status == .enabled
            if enabled, SMAppService.mainApp.status == .requiresApproval {
                errorMessage = "Разрешите Сугроб в Настройки системы → Основные → Объекты входа."
            }
        } catch {
            errorMessage = "Автозапуск: \(error.localizedDescription)"
            loginEnabled = SMAppService.mainApp.status == .enabled
        }
    }
}
