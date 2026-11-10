import Foundation

/// What falls from the sky and what lies on the windows.
enum Season: String, Codable, CaseIterable, Sendable {
    case winter, spring, summer, autumn

    var title: String {
        switch self {
        case .winter: return "Зима"
        case .spring: return "Весна"
        case .summer: return "Лето"
        case .autumn: return "Осень"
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
        case .winter: return "Снег, сугробы и сосульки"
        case .spring: return "Лепестки сакуры ложатся на окна"
        case .summer: return "Тёплый дождь, ночью светлячки"
        case .autumn: return "Кленовые листья шуршат под курсором"
        }
    }

    /// Meteorological seasons for the northern hemisphere.
    static func of(_ date: Date, calendar: Calendar = .current) -> Season {
        switch calendar.component(.month, from: date) {
        case 12, 1, 2: return .winter
        case 3, 4, 5: return .spring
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
        case .auto: return "Авто"
        case .winter: return "Зима"
        case .spring: return "Весна"
        case .summer: return "Лето"
        case .autumn: return "Осень"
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
