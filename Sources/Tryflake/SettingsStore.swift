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
}

@MainActor
final class SettingsStore: ObservableObject {
    @Published var preferences: Preferences
    @Published var enabled = true
    @Published var paused = false
    @Published var errorMessage: String?
    @Published var loginEnabled: Bool
    @Published var economyActive = false
    var onClear: (() -> Void)?
    var onSeed: (() -> Void)?
    private var saved: AnyCancellable?

    init() {
        let data = UserDefaults.standard.data(forKey: "Tryflake.Preferences.v1")
        preferences = data.flatMap { try? JSONDecoder().decode(Preferences.self, from: $0) } ?? Preferences()
        loginEnabled = SMAppService.mainApp.status == .enabled
        saved = $preferences.dropFirst().debounce(for: .milliseconds(250), scheduler: RunLoop.main).sink { value in
            if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: "Tryflake.Preferences.v1") }
        }
    }

    var configuration: SnowConfiguration {
        var result = SnowConfiguration()
        result.snowfall = preferences.snowfall
        result.wind = preferences.wind
        result.accumulation = preferences.accumulation
        result.maxDepth = preferences.maxDepth
        result.quality = economyActive ? 0.55 : 1
        return result
    }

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
                errorMessage = "Разрешите Tryflake в Настройки системы → Основные → Объекты входа."
            }
        } catch {
            errorMessage = "Автозапуск: \(error.localizedDescription)"
            loginEnabled = SMAppService.mainApp.status == .enabled
        }
    }
}
