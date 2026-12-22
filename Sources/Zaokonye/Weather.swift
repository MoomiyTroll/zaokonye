import AppKit
import SnowCore

/// A city the user picked for «Погода за окном». Only this place name and its
/// coordinates ever leave the Mac — to Open-Meteo, a free service without keys.
struct WeatherPlace: Codable, Equatable, Sendable {
    var name: String
    var latitude: Double
    var longitude: Double
}

enum Precipitation: String, Codable, Sendable {
    case none, snow, rain
}

/// Current weather reduced to what the scene needs.
struct WeatherReport: Codable, Equatable, Sendable {
    var temperature: Double
    var code: Int
    var windSpeed: Double          // km/h
    var windFromDegrees: Double    // meteorological: where the wind comes from
    var fetchedAt: Date

    var precipitation: Precipitation {
        switch code {
        case 71...77, 85, 86: return .snow
        case 51...67, 80...82, 95...99: return .rain
        default: return .none
        }
    }

    /// Snowfall mode that matches the WMO weather code.
    var snowfall: Snowfall {
        switch code {
        case 75, 86: return .blizzard
        case 73, 77: return .steady
        case 71, 85: return windSpeed > 35 ? .steady : .light
        default: return windSpeed > 45 ? .steady : .light
        }
    }

    /// Wind on screen: x to the east, y down. Strength saturates at 40 km/h.
    var screenWind: Point {
        let strength = min(1, max(0, windSpeed / 40))
        guard strength > 0.04 else { return Point() }
        let toward = (windFromDegrees + 180) * .pi / 180
        // Compass: 0° = north (up on screen), 90° = east (right).
        return Point(sin(toward) * strength, -cos(toward) * strength * 0.35)
    }

    var conditionTitle: String {
        switch code {
        case 0: return T("ясно", "clear")
        case 1, 2: return T("переменная облачность", "partly cloudy")
        case 3: return T("пасмурно", "overcast")
        case 45, 48: return T("туман", "fog")
        case 51...57: return T("морось", "drizzle")
        case 61...67, 80...82: return T("дождь", "rain")
        case 71, 85: return T("небольшой снег", "light snow")
        case 73, 77: return T("снег", "snow")
        case 75, 86: return T("сильный снег", "heavy snow")
        case 95...99: return T("гроза", "thunderstorm")
        default: return T("без осадков", "dry")
        }
    }

    var summary: String {
        let degrees = Int(temperature.rounded())
        let sign = degrees > 0 ? "+" : (degrees < 0 ? "−" : "")
        let wind = windSpeed / 3.6
        return T("\(sign)\(abs(degrees))°, \(conditionTitle), ветер \(Self.compass(windFromDegrees)) \(String(format: "%.0f", wind)) м/с", "\(sign)\(abs(degrees))°, \(conditionTitle), wind \(Self.compass(windFromDegrees)) \(String(format: "%.0f", wind)) m/s")
    }

    static func compass(_ from: Double) -> String {
        let names = [T("С", "N"), T("СВ", "NE"), T("В", "E"), T("ЮВ", "SE"), T("Ю", "S"), T("ЮЗ", "SW"), T("З", "W"), T("СЗ", "NW")]
        let index = Int(((from.truncatingRemainder(dividingBy: 360) + 360 + 22.5) / 45).rounded(.down)) % 8
        return names[index]
    }
}

enum WeatherError: LocalizedError {
    case cityNotFound(String), badResponse, offline
    var errorDescription: String? {
        switch self {
        case .cityNotFound(let city): return T("Город «\(city)» не найден", "City “\(city)” not found")
        case .badResponse: return T("Сервис погоды ответил непонятно", "The weather service sent an unexpected answer")
        case .offline: return T("Нет связи с сервисом погоды", "No connection to the weather service")
        }
    }
}

/// Open-Meteo client: geocoding + current conditions. 60 s timeout, no keys, no cookies.
struct WeatherClient: Sendable {
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 90
        configuration.httpAdditionalHeaders = ["User-Agent": "Zaokonye/1.0 (macOS)"]
        return URLSession(configuration: configuration)
    }()

    func findPlace(_ query: String) async throws -> WeatherPlace {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 80 else { throw WeatherError.cityNotFound(trimmed) }
        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        components.queryItems = [URLQueryItem(name: "name", value: trimmed), URLQueryItem(name: "count", value: "1"),
                                 URLQueryItem(name: "language", value: T("ru", "en")), URLQueryItem(name: "format", value: "json")]
        struct Response: Decodable {
            struct Result: Decodable { let name: String; let latitude: Double; let longitude: Double; let country: String? }
            let results: [Result]?
        }
        let response: Response = try await get(components.url!)
        guard let first = response.results?.first, first.latitude.isFinite, first.longitude.isFinite else {
            throw WeatherError.cityNotFound(trimmed)
        }
        return WeatherPlace(name: first.name, latitude: first.latitude, longitude: first.longitude)
    }

    func current(at place: WeatherPlace) async throws -> WeatherReport {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.3f", place.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.3f", place.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code,wind_speed_10m,wind_direction_10m"),
            URLQueryItem(name: "wind_speed_unit", value: "kmh")
        ]
        struct Response: Decodable {
            struct Current: Decodable {
                let temperature_2m: Double?
                let weather_code: Int?
                let wind_speed_10m: Double?
                let wind_direction_10m: Double?
            }
            let current: Current?
        }
        let response: Response = try await get(components.url!)
        guard let c = response.current, let code = c.weather_code else { throw WeatherError.badResponse }
        return WeatherReport(temperature: c.temperature_2m ?? 0, code: code,
                             windSpeed: max(0, c.wind_speed_10m ?? 0), windFromDegrees: c.wind_direction_10m ?? 0,
                             fetchedAt: Date())
    }

    private func get<T: Decodable>(_ url: URL) async throws -> T {
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(from: url) } catch { throw WeatherError.offline }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), data.count < 512_000 else {
            throw WeatherError.badResponse
        }
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw WeatherError.badResponse }
    }
}

/// Keeps the weather fresh while «Погода за окном» is on: every 30 minutes, on wake, and when the city changes.
@MainActor
final class WeatherController {
    private weak var store: SettingsStore?
    private let client = WeatherClient()
    private var timer: Timer?
    private var task: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    /// Retry steps after a failed refresh: 30 s, 2 min, 5 min, then the regular 30-minute cycle.
    private static let retryDelays: [Double] = [30, 120, 300]
    private var retryIndex = 0
    private var retryWork: DispatchWorkItem?

    init(store: SettingsStore) {
        self.store = store
    }

    /// Call whenever preferences change; cheap when nothing relevant changed.
    func sync() {
        guard let store else { return }
        let wanted = store.preferences.realWeather && store.preferences.weatherPlace != nil
        if wanted, timer == nil {
            let timer = Timer(timeInterval: 30 * 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            timer.tolerance = 120
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                                             object: nil, queue: .main) { [weak self] _ in
                // The network needs a few seconds after wake.
                MainActor.assumeIsolated { self?.schedule(after: 5) }
            }
            refresh()
        } else if !wanted, timer != nil {
            timer?.invalidate(); timer = nil
            task?.cancel(); task = nil
            retryWork?.cancel(); retryWork = nil; retryIndex = 0
            if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
            wakeObserver = nil
            store.weather = nil
        }
    }

    /// Looks the city up, stores it and fetches the weather right away.
    func setCity(_ query: String) {
        guard let store else { return }
        task?.cancel()
        store.weatherStatus = T("Ищу «\(query.trimmingCharacters(in: .whitespaces))»…", "Looking for “\(query.trimmingCharacters(in: .whitespaces))”…")
        task = Task { [client, weak self] in
            do {
                let place = try await client.findPlace(query)
                let report = try await client.current(at: place)
                guard !Task.isCancelled, let store = self?.store else { return }
                store.preferences.weatherPlace = place
                store.weather = report
                store.weatherStatus = nil
                self?.sync()
            } catch {
                guard !Task.isCancelled else { return }
                self?.store?.weatherStatus = error.localizedDescription
            }
        }
    }

    private func schedule(after seconds: Double) {
        retryWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func refresh() {
        guard let store, store.preferences.realWeather, let place = store.preferences.weatherPlace else { return }
        task?.cancel()
        task = Task { [client, weak self] in
            do {
                let report = try await client.current(at: place)
                guard !Task.isCancelled else { return }
                self?.store?.weather = report
                self?.store?.weatherStatus = nil
                self?.retryIndex = 0
            } catch {
                guard !Task.isCancelled, let self else { return }
                // Keep the last good report (it expires after 3 h); say why and retry with backoff.
                let stale = self.store?.weather.map { Date().timeIntervalSince($0.fetchedAt) > 3 * 3600 } ?? false
                self.store?.weatherStatus = error.localizedDescription + (stale ? T(" — данные устарели", ", the data is out of date") : "")
                if self.retryIndex < Self.retryDelays.count {
                    self.schedule(after: Self.retryDelays[self.retryIndex])
                    self.retryIndex += 1
                }
            }
        }
    }
}
