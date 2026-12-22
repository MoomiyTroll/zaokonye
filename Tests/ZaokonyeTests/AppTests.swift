import SnowCore
import XCTest
@testable import Zaokonye

final class AppTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() {
        suite = "zaokonye.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        L10n.isRussian = L10n.resolve(.auto)
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0, _ second: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    // MARK: Settings carried over from the old name

    func testMigrationCopiesOldSettingsOnce() {
        SettingsMigration.run(defaults: defaults, old: ["Sugrob.Enabled": false, "Sugrob.SnowGlobe.Origin": [10.0, 20.0]])
        XCTAssertEqual(defaults.object(forKey: "Zaokonye.Enabled") as? Bool, false)
        XCTAssertEqual(defaults.array(forKey: "Zaokonye.SnowGlobe.Origin") as? [Double], [10, 20])
        defaults.set(true, forKey: "Zaokonye.Enabled")
        SettingsMigration.run(defaults: defaults, old: ["Sugrob.Enabled": false])
        XCTAssertTrue(defaults.bool(forKey: "Zaokonye.Enabled"), "The second launch must not overwrite newer settings")
    }

    func testMigrationWithoutOldSettingsLeavesDefaults() {
        SettingsMigration.run(defaults: defaults, old: nil)
        XCTAssertNil(defaults.object(forKey: "Zaokonye.Enabled"))
    }

    func testPreferencesFromOlderVersionKeepValuesAndGainDefaults() throws {
        let old = Data(#"{"snowfall":"blizzard","sounds":true,"seasonMode":"spring"}"#.utf8)
        let value = try JSONDecoder().decode(Preferences.self, from: old)
        XCTAssertEqual(value.snowfall, .blizzard)
        XCTAssertEqual(value.seasonMode, .spring)
        XCTAssertTrue(value.sounds)
        XCTAssertEqual(value.language, .auto)
    }

    // MARK: Privacy defaults

    func testNetworkSoundAndExtrasAreOffByDefault() {
        let value = Preferences()
        XCTAssertFalse(value.realWeather)
        XCTAssertNil(value.weatherPlace)
        XCTAssertFalse(value.sounds)
        XCTAssertFalse(value.snowGlobe)
    }

    // MARK: Languages

    func testLanguageFollowsTheMac() {
        XCTAssertTrue(L10n.resolve(.auto, preferred: ["ru-RU", "en-US"]))
        XCTAssertFalse(L10n.resolve(.auto, preferred: ["en-GB", "ru-RU"]))
        XCTAssertTrue(L10n.resolve(.auto, preferred: ["de-DE", "ru-RU"]))
        XCTAssertFalse(L10n.resolve(.auto, preferred: ["de-DE"]))
        XCTAssertTrue(L10n.resolve(.russian, preferred: ["en-US"]))
        XCTAssertFalse(L10n.resolve(.english, preferred: ["ru-RU"]))
    }

    func testEnglishHasNoCyrillic() {
        L10n.isRussian = false
        var texts = SnowTool.allCases.flatMap { [$0.title, $0.hint] }
        texts += Snowfall.allCases.flatMap { [$0.title, $0.help] }
        texts += Season.allCases.flatMap { [$0.title, $0.effectDescription] }
        texts += SeasonMode.allCases.map(\.title)
        texts += [PauseReason.call, .fullscreen, .lowBattery].flatMap { [$0.chip, $0.footer] }
        for code in 0...99 {
            texts.append(WeatherReport(temperature: -4, code: code, windSpeed: 12, windFromDegrees: Double(code) * 9, fetchedAt: Date()).summary)
        }
        for text in texts {
            XCTAssertNil(text.range(of: "[А-Яа-яЁё]", options: .regularExpression), text)
        }
    }

    // MARK: Seasons and New Year

    func testSeasonsFollowTheCalendar() {
        let expected: [Season] = [.winter, .winter, .winter, .spring, .spring, .summer, .summer, .summer, .autumn, .autumn, .winter, .winter]
        for month in 1...12 { XCTAssertEqual(SeasonMode.auto.resolve(on: date(2027, month, 15)), expected[month - 1]) }
        XCTAssertEqual(SeasonMode.summer.resolve(on: date(2027, 1, 1)), .summer)
    }

    func testNewYearMoments() {
        XCTAssertEqual(Holiday.at(date(2026, 12, 19)), .none)
        XCTAssertEqual(Holiday.at(date(2026, 12, 23)), .newYearSeason)
        XCTAssertEqual(Holiday.at(date(2026, 12, 31, 23, 59, 50)), .countdown(secondsLeft: 10))
        XCTAssertEqual(Holiday.at(date(2027, 1, 1, 0, 0, 0)), .midnightSalute)
        XCTAssertEqual(Holiday.at(date(2027, 1, 1, 0, 1, 30)), .newYearSeason)
        XCTAssertEqual(Holiday.at(date(2027, 1, 11)), .none)
    }

    @MainActor func testConfigurationCarriesTheChosenSeason() {
        let store = SettingsStore()
        store.preferences.seasonMode = .autumn
        XCTAssertEqual(store.configuration.season, .autumn, "Applying settings must not flash winter between seasons")
        store.preferences.seasonMode = .winter
        XCTAssertEqual(store.configuration.season, .winter)
    }

    // MARK: Weather

    func testWeatherMapsToSnowfallAndWind() {
        let report = WeatherReport(temperature: -5, code: 75, windSpeed: 40, windFromDegrees: 270, fetchedAt: Date())
        XCTAssertEqual(report.snowfall, .blizzard)
        XCTAssertEqual(report.precipitation, .snow)
        XCTAssertGreaterThan(report.screenWind.x, 0.9, "West wind blows to the right")
    }

    /// Off by default, so an ordinary test run never touches the network: ZAOKONYE_NETWORK=1 swift test
    func testOpenMeteoAnswers() async throws {
        guard ProcessInfo.processInfo.environment["ZAOKONYE_NETWORK"] != nil else { throw XCTSkip("Network test") }
        L10n.isRussian = true
        let place = try await WeatherClient().findPlace("Тверь")
        XCTAssertEqual(place.name, "Тверь")
        let report = try await WeatherClient().current(at: place)
        XCTAssertTrue((-60...50).contains(report.temperature))
        XCTAssertFalse(report.summary.isEmpty)
    }

    func testStaleWeatherIsIgnored() async {
        await MainActor.run {
            let store = SettingsStore()
            store.preferences.realWeather = true
            store.weather = WeatherReport(temperature: 0, code: 75, windSpeed: 0, windFromDegrees: 0,
                                          fetchedAt: Date(timeIntervalSinceNow: -4 * 3600))
            XCTAssertNil(store.activeWeather)
        }
    }

    // MARK: Fullscreen

    @MainActor func testFullscreenWindowIsRecognisedBelowTheNotch() {
        let screen = CGRect(x: 0, y: 0, width: 1710, height: 1112)
        let belowNotch = CGRect(x: 0, y: 39, width: 1710, height: 1073)
        XCTAssertTrue(ContextWatcher.covers(screen, screen: screen, notch: 0, backdrop: false))
        XCTAssertTrue(ContextWatcher.covers(belowNotch, screen: screen, notch: 38, backdrop: true))
        XCTAssertFalse(ContextWatcher.covers(belowNotch, screen: screen, notch: 38, backdrop: false), "A stretched window keeps its snow")
        XCTAssertFalse(ContextWatcher.covers(CGRect(x: 0, y: 39, width: 855, height: 1073), screen: screen, notch: 38, backdrop: true))
        XCTAssertFalse(ContextWatcher.covers(CGRect(x: 0, y: 39, width: 1710, height: 32), screen: screen, notch: 38, backdrop: true))
    }

    // MARK: Garlands

    func testGarlandsKeepWindowButtonsFree() {
        let surfaces = SurfaceResolver.resolve(windows: [WindowFrame(id: 1, rect: Rect(x: 100, y: 200, width: 600, height: 300))],
                                               width: 1440, height: 900)
        let strands = GarlandLayout.strands(for: surfaces, activeID: 1, festive: true, options: .mac)
        XCTAssertFalse(strands.isEmpty)
        for bulb in strands.flatMap(\.bulbs) { XCTAssertGreaterThanOrEqual(bulb.position.x, 100 + 84 - 1) }
    }
}
