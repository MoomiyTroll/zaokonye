import SnowCore
import SwiftUI

/// «Праздник и погода»: garlands, New Year mode and the real-weather city.
struct SeasonWeatherCard: View {
    @ObservedObject var store: SettingsStore
    @State private var city = ""
    @FocusState private var cityFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(T("ПРАЗДНИК И ПОГОДА", "HOLIDAYS AND WEATHER")).sectionTitleStyle()
            SwitchRow(title: T("Гирлянды на краях окон", "Lights along window edges"), subtitle: T("Тонкие, кнопки окна свободны", "Thin, clear of the window buttons"),
                      symbol: "light.beacon.min", isOn: $store.preferences.garlands)
            if store.preferences.garlands {
                HStack(spacing: 10) {
                    Image(systemName: "sun.min").font(.system(size: 11)).foregroundStyle(Night.tertiary).frame(width: 18)
                    Slider(value: $store.preferences.garlandBrightness, in: 0.15...1).controlSize(.mini)
                        .accessibilityLabel(T("Яркость гирлянд", "Lights brightness"))
                    Image(systemName: "sun.max").font(.system(size: 11)).foregroundStyle(Night.tertiary)
                }
                .frame(height: 20)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            divider
            SwitchRow(title: T("Новогодний режим", "New Year mode"), subtitle: T("20 декабря – 10 января, салют в полночь", "20 Dec – 10 Jan, fireworks at midnight"),
                      symbol: "party.popper", isOn: $store.preferences.newYear)
            HStack {
                Spacer().frame(width: 28)
                Button {
                    store.launchSalute()
                } label: {
                    Label(T("Запустить салют", "Launch fireworks"), systemImage: "sparkles")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(Night.accentText)
                }
                .buttonStyle(PressableStyle())
                .disabled(!store.enabled || store.isEffectivelyPaused)
                .help(T("Салют на 12 секунд прямо сейчас", "Twelve seconds of fireworks right now"))
                Spacer().frame(width: 16)
                Button {
                    store.onSpawnSnowman?()
                } label: {
                    Label(T("Слепить снеговика", "Build a snowman"), systemImage: "figure.wave")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(Night.accentText)
                }
                .buttonStyle(PressableStyle())
                .disabled(!store.enabled || store.isEffectivelyPaused || store.season != .winter)
                .help(T("Живой снеговик на самом широком окне", "A living snowman on the widest window"))
                Spacer()
            }
            .frame(height: 22)
            divider
            SwitchRow(title: T("Пасхалки", "Easter eggs"), subtitle: T("Jingle Bells и Let It Snow в Spotify или «Музыке»", "Jingle Bells and Let It Snow in Spotify or Music"),
                      symbol: "music.note", isOn: $store.preferences.easterEggs)
            divider
            SwitchRow(title: T("Погода за окном", "Real weather"), subtitle: T("Снег и ветер как на улице", "Snow and wind as they are outside"),
                      symbol: "cloud.sun", isOn: $store.preferences.realWeather)
            if store.preferences.realWeather { weatherDetails.transition(.opacity.combined(with: .move(edge: .top))) }
        }
        .padding(12)
        .glassSurface(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .animation(Night.morph, value: store.preferences.garlands)
        .animation(Night.morph, value: store.preferences.realWeather)
        .onAppear { city = store.preferences.weatherPlace?.name ?? "" }
    }

    private var weatherDetails: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "mappin.and.ellipse").font(.system(size: 11)).foregroundStyle(Night.frost).frame(width: 18)
                TextField(T("Город, например Тверь", "City, for example Oslo"), text: $city)
                    .textFieldStyle(.plain).font(.system(size: 12)).foregroundStyle(Night.snow)
                    .focused($cityFocused)
                    .onSubmit(search)
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(.white.opacity(cityFocused ? 0.28 : 0.1), lineWidth: 0.75))
                Button(T("Найти", "Find"), action: search)
                    .buttonStyle(PressableStyle())
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(Night.accentText)
                    .disabled(city.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text(weatherLine)
                .font(.system(size: 10)).foregroundStyle(store.weatherStatus == nil ? Night.secondary : Night.warning)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 28)
        }
    }

    private var weatherLine: String {
        if let status = store.weatherStatus { return status }
        if let report = store.weather, let place = store.preferences.weatherPlace {
            return T("\(place.name): \(report.summary). Снегопад и ветер берутся отсюда.", "\(place.name): \(report.summary). Snowfall and wind follow it.")
        }
        if store.preferences.weatherPlace == nil { return T("Введите город. В Open-Meteo уйдут только его название и координаты.", "Enter a city. Only its name and coordinates go to Open-Meteo.") }
        return T("Загружаю погоду…", "Loading weather…")
    }

    private func search() {
        let query = city.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        cityFocused = false
        store.weatherController.setCity(query)
    }

    private var divider: some View {
        Rectangle().fill(.white.opacity(0.07)).frame(height: 0.5).padding(.leading, 28)
    }
}

/// Five compact chips: Авто · Зима · Весна · Лето · Осень.
struct SeasonPicker: View {
    @Binding var selection: SeasonMode
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(SeasonMode.allCases, id: \.self) { mode in
                let selected = mode == selection
                Button {
                    withAnimation(Night.morph) { selection = mode }
                } label: {
                    Text(mode.title)
                        .font(.system(size: 11, weight: selected ? .semibold : .medium)).lineLimit(1)
                        .foregroundStyle(selected ? Night.snow : Night.secondary)
                        .frame(maxWidth: .infinity).frame(height: 26)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(LinearGradient(colors: [Night.accent, Night.accent.opacity(0.72)],
                                                         startPoint: .top, endPoint: .bottom))
                                    .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.5), .white.opacity(0.05)],
                                                                                   startPoint: .top, endPoint: .bottom), lineWidth: 1))
                                    .shadow(color: Night.accent.opacity(0.5), radius: 6, y: 2)
                                    .matchedGeometryEffect(id: "season.selection", in: namespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .glassSurface(Capsule())
    }
}
