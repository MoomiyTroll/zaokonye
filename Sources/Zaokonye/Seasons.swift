import Foundation
import simd
import SnowCore

/// What falls from the sky and what lies on the windows.
enum Season: String, Codable, CaseIterable, Sendable {
    case winter, spring, summer, autumn

    var title: String {
        switch self {
        case .winter: return T("Зима", "Winter")
        case .spring: return T("Весна", "Spring")
        case .summer: return T("Лето", "Summer")
        case .autumn: return T("Осень", "Autumn")
        }
    }

    var symbol: String {
        switch self {
        case .winter: return "snowflake"
        case .spring: return "camera.macro"
        case .summer: return "sun.max"
        case .autumn: return "leaf"
        }
    }

    /// What the scene shows: snow and drifts, sakura petals, warm rain and fireflies, maple leaves.
    var effectDescription: String {
        switch self {
        case .winter: return T("Снег, сугробы и сосульки", "Snow, drifts and icicles")
        case .spring: return T("Лепестки сакуры ложатся на окна", "Cherry petals settle on windows")
        case .summer: return T("Тёплый дождь, ночью светлячки", "Warm rain, fireflies at night")
        case .autumn: return T("Кленовые листья шуршат под курсором", "Maple leaves rustle under the cursor")
        }
    }

    /// «Авто» for a snow app: winter is long (November–March), autumn is September–October.
    static func of(_ date: Date, calendar: Calendar = .current) -> Season {
        switch calendar.component(.month, from: date) {
        case 11, 12, 1, 2, 3: return .winter
        case 4, 5: return .spring
        case 6, 7, 8: return .summer
        default: return .autumn
        }
    }
}

/// The user's choice: follow the calendar or keep one season all year.
enum SeasonMode: String, Codable, CaseIterable, Sendable {
    case auto, winter, spring, summer, autumn

    var title: String {
        switch self {
        case .auto: return T("Авто", "Auto")
        case .winter: return T("Зима", "Winter")
        case .spring: return T("Весна", "Spring")
        case .summer: return T("Лето", "Summer")
        case .autumn: return T("Осень", "Autumn")
        }
    }

    func resolve(on date: Date, calendar: Calendar = .current) -> Season {
        switch self {
        case .auto: return Season.of(date, calendar: calendar)
        case .winter: return .winter
        case .spring: return .spring
        case .summer: return .summer
        case .autumn: return .autumn
        }
    }
}

/// New Year moments the scene reacts to: garlands glow brighter in the holiday window,
/// the last minute of 31 December counts down, and midnight starts a short salute.
enum Holiday: Equatable, Sendable {
    case none
    /// 20 December – 10 January.
    case newYearSeason
    /// 31 December, the last `secondsLeft` seconds before midnight (≤ 60).
    case countdown(secondsLeft: Int)
    /// The first 90 seconds of 1 January.
    case midnightSalute

    static func at(_ date: Date, calendar: Calendar = .current) -> Holiday {
        let c = calendar.dateComponents([.month, .day, .hour, .minute, .second], from: date)
        guard let month = c.month, let day = c.day else { return .none }
        if month == 12, day == 31, c.hour == 23, c.minute == 59, let second = c.second {
            return .countdown(secondsLeft: 60 - second)
        }
        if month == 1, day == 1, c.hour == 0, let minute = c.minute, let second = c.second, minute * 60 + second < 90 {
            return .midnightSalute
        }
        if (month == 12 && day >= 20) || (month == 1 && day <= 10) { return .newYearSeason }
        return .none
    }

    var isFestive: Bool { self != .none }
}

extension Season {
    /// The simulation's season (SnowCore).
    var snowSeason: SnowSeason {
        switch self {
        case .winter: return .winter
        case .spring: return .spring
        case .summer: return .summer
        case .autumn: return .autumn
        }
    }
}

extension SnowWorld {
    /// Season from the settings and local night (fireflies). Called with the settings and a few times a minute.
    func applySeason(_ season: Season, date: Date = Date()) {
        let night = SeasonParticleStyle.isNight(date)
        if configuration.season != season.snowSeason { configuration.season = season.snowSeason }
        if configuration.night != night { configuration.night = night }
    }

    /// Diagnostics: `--season spring|summer|autumn|winter`, `--night`.
    func applySeasonArguments(_ arguments: [String]) {
        if let index = arguments.firstIndex(of: "--season"), arguments.indices.contains(index + 1),
           let season = SnowSeason(rawValue: arguments[index + 1]) { configuration.season = season }
        if arguments.contains("--night") { configuration.night = true }
    }
}

/// How each season's falling particles look and move. The renderer maps `kind` to a sprite shape;
/// all numbers are relative to winter snow (1 = same as snow).
struct SeasonParticleStyle: Equatable, Sendable {
    enum Kind: String, Sendable { case snowflake, petal, raindrop, leaf, firefly }

    var kind: Kind
    /// Base colours (linear RGB); each particle picks one.
    var colors: [SIMD3<Float>]
    var sizeScale: Double
    var fallSpeedScale: Double
    /// Side-to-side drift amplitude relative to snow.
    var swayScale: Double
    /// Radians per second of tumbling; 0 = none.
    var spin: Double
    /// Density relative to the snowfall mode's snow count.
    var densityScale: Double
    /// Whether particles settle on window edges (petals and leaves pile thinly; rain runs down instead).
    var settles: Bool
    /// Fireflies glow and wander instead of falling.
    var glows: Bool

    static func forSeason(_ season: Season, night: Bool) -> [SeasonParticleStyle] {
        switch season {
        case .winter:
            return [SeasonParticleStyle(kind: .snowflake, colors: [SIMD3(0.97, 0.98, 1)], sizeScale: 1, fallSpeedScale: 1,
                                        swayScale: 1, spin: 0, densityScale: 1, settles: true, glows: false)]
        case .spring:
            return [SeasonParticleStyle(kind: .petal,
                                        colors: [SIMD3(1.0, 0.80, 0.86), SIMD3(0.99, 0.70, 0.80), SIMD3(1.0, 0.90, 0.93)],
                                        sizeScale: 2.2, fallSpeedScale: 0.55, swayScale: 2.4, spin: 2.2,
                                        densityScale: 0.22, settles: true, glows: false)]
        case .summer:
            var styles = [SeasonParticleStyle(kind: .raindrop, colors: [SIMD3(0.72, 0.82, 0.95)], sizeScale: 1.1,
                                              fallSpeedScale: 6.5, swayScale: 0.1, spin: 0, densityScale: 0.5,
                                              settles: false, glows: false)]
            if night {
                styles.append(SeasonParticleStyle(kind: .firefly, colors: [SIMD3(0.85, 1.0, 0.45), SIMD3(1.0, 0.9, 0.4)],
                                                  sizeScale: 1.4, fallSpeedScale: 0.05, swayScale: 3, spin: 0,
                                                  densityScale: 0.03, settles: false, glows: true))
            }
            return styles
        case .autumn:
            return [SeasonParticleStyle(kind: .leaf,
                                        colors: [SIMD3(0.93, 0.45, 0.14), SIMD3(0.85, 0.22, 0.12), SIMD3(0.95, 0.70, 0.20),
                                                 SIMD3(0.62, 0.30, 0.12)],
                                        sizeScale: 3.4, fallSpeedScale: 0.6, swayScale: 3.0, spin: 1.6,
                                        densityScale: 0.12, settles: true, glows: false)]
        }
    }

    /// Night = 20:00–06:00 local time (fireflies, dimmer garlands are brighter relative to the scene).
    static func isNight(_ date: Date, calendar: Calendar = .current) -> Bool {
        let hour = calendar.component(.hour, from: date)
        return hour >= 20 || hour < 6
    }
}
