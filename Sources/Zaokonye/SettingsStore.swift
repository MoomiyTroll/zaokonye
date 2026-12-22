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
    /// «Авто» follows the calendar; otherwise one season all year.
    var seasonMode: SeasonMode = .auto
    /// Thin light strings along window top edges: dim, never on the active window.
    var garlands = true
    var garlandBrightness = 0.8
    /// 20 Dec – 10 Jan: brighter garlands, countdown on 31 Dec, salute at midnight.
    var newYear = true
    /// Snowfall and wind follow the real weather in `weatherPlace` (Open-Meteo, opt-in).
    var realWeather = false
    var weatherPlace: WeatherPlace?
    /// Jingle Bells / Let It Snow in Spotify or Music wake the easter egg.
    var easterEggs = true
    var language: AppLanguage = .auto

    init() {}

    // Tolerant decoding: preferences saved by older versions keep their values.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Preferences.defaults
        snowfall = (try? c.decodeIfPresent(Snowfall.self, forKey: .snowfall)) ?? d.snowfall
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
        seasonMode = (try? c.decodeIfPresent(SeasonMode.self, forKey: .seasonMode)) ?? d.seasonMode
        garlands = try c.decodeIfPresent(Bool.self, forKey: .garlands) ?? d.garlands
        garlandBrightness = min(1, max(0.15, try c.decodeIfPresent(Double.self, forKey: .garlandBrightness) ?? d.garlandBrightness))
        newYear = try c.decodeIfPresent(Bool.self, forKey: .newYear) ?? d.newYear
        realWeather = try c.decodeIfPresent(Bool.self, forKey: .realWeather) ?? d.realWeather
        weatherPlace = try? c.decodeIfPresent(WeatherPlace.self, forKey: .weatherPlace)
        easterEggs = try c.decodeIfPresent(Bool.self, forKey: .easterEggs) ?? d.easterEggs
        language = (try? c.decodeIfPresent(AppLanguage.self, forKey: .language)) ?? d.language
    }

    static let defaults = Preferences()
}

@MainActor
final class SettingsStore: ObservableObject {
    @Published var preferences: Preferences {
        didSet { L10n.isRussian = L10n.resolve(preferences.language) }
    }
    /// Survive restarts (launch at login): a user who switched snow off keeps it off.
    @Published var enabled = UserDefaults.standard.object(forKey: "Zaokonye.Enabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: "Zaokonye.Enabled") }
    }
    @Published var paused = UserDefaults.standard.bool(forKey: "Zaokonye.Paused") {
        didSet { UserDefaults.standard.set(paused, forKey: "Zaokonye.Paused") }
    }
    /// Global shortcuts that could not be registered (taken by another app).
    @Published var hotkeyConflicts: [String] = []
    /// A Christmas song is playing right now (never saved).
    @Published var easterEgg: EasterEgg?
    var onSpawnSnowman: (() -> Void)?
    @Published var errorMessage: String?
    @Published var loginEnabled: Bool
    @Published var economyActive = false
    /// Причина автопаузы (звонок, полный экран, мало заряда). Не трогает ручную паузу `paused`.
    @Published var autoPausedReason: PauseReason?
    /// Снимок или гифка сейчас в работе.
    @Published var capturing: CaptureKind?
    /// Нет разрешения на запись экрана — панель объясняет, где его включить.
    @Published var screenRecordingNeeded = false
    /// Latest real weather while «Погода за окном» is on.
    @Published var weather: WeatherReport?
    /// Search progress or why the weather is stale; nil when all is well.
    @Published var weatherStatus: String?
    private(set) lazy var weatherController = WeatherController(store: self)
    var onClear: (() -> Void)?
    var onCapture: ((CaptureKind) -> Void)?
    var onSeed: (() -> Void)?
    private var saved: AnyCancellable?
    private var weatherSync: AnyCancellable?

    init() {
        let data = UserDefaults.standard.data(forKey: "Zaokonye.Preferences.v1")
        preferences = data.flatMap { try? JSONDecoder().decode(Preferences.self, from: $0) } ?? Preferences()
        loginEnabled = SMAppService.mainApp.status == .enabled
        L10n.isRussian = L10n.resolve(preferences.language)
        saved = $preferences.dropFirst().debounce(for: .milliseconds(250), scheduler: RunLoop.main).sink { value in
            if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: "Zaokonye.Preferences.v1") }
        }
        weatherSync = $preferences
            .map { WeatherSwitch(on: $0.realWeather, place: $0.weatherPlace) }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.weatherController.sync() }
    }

    private struct WeatherSwitch: Equatable { var on: Bool; var place: WeatherPlace? }

    private var festiveCache: (time: TimeInterval, value: FestiveConfig)?
    /// «Салют» pressed: a short show starts on every screen within this window.
    private var saluteRequestedUntil: TimeInterval = 0

    /// Starts a 12-second salute right now, any day of the year.
    func launchSalute() {
        saluteRequestedUntil = Date().timeIntervalSinceReferenceDate + 1.5
        festiveCache = nil
    }

    /// Garland/salute settings for the render passes; the calendar part is recomputed at most once a second.
    var festiveConfig: FestiveConfig {
        let now = Date().timeIntervalSinceReferenceDate
        if let cache = festiveCache, now - cache.time < 1, easterEgg == nil {
            var value = cache.value
            value.garlands = preferences.garlands
            value.brightness = preferences.garlandBrightness
            return value
        }
        let holiday = self.holiday
        let requested = now < saluteRequestedUntil
        let egg = easterEgg != nil
        let value = FestiveConfig(garlands: preferences.garlands || egg,
                                  brightness: egg ? max(0.95, preferences.garlandBrightness) : preferences.garlandBrightness,
                                  festive: holiday.isFestive || egg, salute: holiday == .midnightSalute || requested,
                                  saluteDuration: holiday == .midnightSalute ? 90 : 12)
        festiveCache = (now, value)
        return value
    }

    /// The season the scene shows right now.
    var season: Season { easterEgg != nil ? .winter : preferences.seasonMode.resolve(on: Date()) }

    /// New Year moment, if the New Year mode is on.
    var holiday: Holiday { preferences.newYear ? Holiday.at(Date()) : .none }

    /// Real weather in use (only while the toggle is on and a report arrived).
    /// Reports older than 3 hours are ignored: a week offline must not keep a three-day-old blizzard.
    var activeWeather: WeatherReport? {
        guard preferences.realWeather, let weather, Date().timeIntervalSince(weather.fetchedAt) < 3 * 3600 else { return nil }
        return weather
    }

    var configuration: SnowConfiguration {
        var result = SnowConfiguration()
        result.snowfall = activeWeather?.snowfall ?? preferences.snowfall
        result.wind = activeWeather?.screenWind ?? preferences.wind
        // «Let It Snow»: heavy, soft, windless snowfall for as long as the song plays.
        if easterEgg == .letItSnow { result.snowfall = .blizzard; result.wind = Point(result.wind.x * 0.15, 0) }
        result.accumulation = preferences.accumulation
        result.maxDepth = preferences.maxDepth
        result.quality = economyActive ? 0.55 : 1
        result.melting = preferences.melting
        result.icicles = preferences.icicles
        result.frost = preferences.frost
        result.livingSnowman = preferences.livingSnowman
        result.season = season.snowSeason
        result.night = SeasonParticleStyle.isNight(Date())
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
            L10n.isRussian = L10n.resolve(preferences.language)
        loginEnabled = SMAppService.mainApp.status == .enabled
            if enabled, SMAppService.mainApp.status == .requiresApproval {
                errorMessage = T("Разрешите Заоконье в Настройки системы → Основные → Объекты входа.", "Allow Zaokonye in System Settings → General → Login Items.")
            }
        } catch {
            errorMessage = T("Автозапуск: \(error.localizedDescription)", "Open at login: \(error.localizedDescription)")
            L10n.isRussian = L10n.resolve(preferences.language)
        loginEnabled = SMAppService.mainApp.status == .enabled
        }
    }
}
