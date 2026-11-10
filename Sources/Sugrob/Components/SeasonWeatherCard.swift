import SwiftUI

/// «Сезон и погода»: season chips, garlands, New Year mode and the real-weather city.
struct SeasonWeatherCard: View {
    @ObservedObject var store: SettingsStore
    @State private var city = ""
    @FocusState private var cityFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("СЕЗОН И ПОГОДА").sectionTitleStyle()
            SeasonPicker(selection: $store.preferences.seasonMode)
            Text(seasonLine)
                .font(.system(size: 10)).foregroundStyle(Night.secondary).lineLimit(1)
                .padding(.leading, 2)
            divider
            SwitchRow(title: "Гирлянды на краях окон", subtitle: "Тонкие, кнопки окна свободны",
                      symbol: "light.beacon.min", isOn: $store.preferences.garlands)
            if store.preferences.garlands {
                HStack(spacing: 10) {
                    Image(systemName: "sun.min").font(.system(size: 11)).foregroundStyle(Night.tertiary).frame(width: 18)
                    Slider(value: $store.preferences.garlandBrightness, in: 0.15...1).controlSize(.mini)
                        .accessibilityLabel("Яркость гирлянд")
                    Image(systemName: "sun.max").font(.system(size: 11)).foregroundStyle(Night.tertiary)
                }
                .frame(height: 20)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            divider
            SwitchRow(title: "Новогодний режим", subtitle: "20 декабря – 10 января, салют в полночь",
                      symbol: "party.popper", isOn: $store.preferences.newYear)
            HStack {
                Spacer().frame(width: 28)
                Button {
                    store.launchSalute()
                } label: {
                    Label("Запустить салют", systemImage: "sparkles")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(Night.accentText)
                }
                .buttonStyle(PressableStyle())
                .disabled(!store.enabled || store.isEffectivelyPaused)
                .help("Салют на 12 секунд прямо сейчас")
                Spacer().frame(width: 16)
                Button {
                    store.onSpawnSnowman?()
                } label: {
                    Label("Слепить снеговика", systemImage: "figure.wave")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(Night.accentText)
                }
                .buttonStyle(PressableStyle())
                .disabled(!store.enabled || store.isEffectivelyPaused || store.season != .winter)
                .help("Живой снеговик на самом широком окне")
                Spacer()
            }
            .frame(height: 22)
            divider
            SwitchRow(title: "Пасхалки", subtitle: "Jingle Bells и Let It Snow в Spotify или «Музыке»",
                      symbol: "music.note", isOn: $store.preferences.easterEggs)
            divider
            SwitchRow(title: "Погода за окном", subtitle: "Снег и ветер как на улице",
                      symbol: "cloud.sun", isOn: $store.preferences.realWeather)
            if store.preferences.realWeather { weatherDetails.transition(.opacity.combined(with: .move(edge: .top))) }
        }
        .padding(12)
        .glassSurface(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .animation(Night.morph, value: store.preferences.garlands)
        .animation(Night.morph, value: store.preferences.realWeather)
        .onAppear { city = store.preferences.weatherPlace?.name ?? "" }
    }

    private var seasonLine: String {
        let season = store.season
        let prefix = store.preferences.seasonMode == .auto ? "Сейчас \(season.title.lowercased()): " : ""
        let text = prefix + season.effectDescription.lowercased()
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private var weatherDetails: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "mappin.and.ellipse").font(.system(size: 11)).foregroundStyle(Night.frost).frame(width: 18)
                TextField("Город, например Тверь", text: $city)
                    .textFieldStyle(.plain).font(.system(size: 12)).foregroundStyle(Night.snow)
                    .focused($cityFocused)
                    .onSubmit(search)
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(.white.opacity(cityFocused ? 0.28 : 0.1), lineWidth: 0.75))
                Button("Найти", action: search)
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
            return "\(place.name): \(report.summary). Снегопад и ветер берутся отсюда."
        }
        if store.preferences.weatherPlace == nil { return "Введите город. Отправляется только он — в Open-Meteo, без ключей." }
        return "Загружаю погоду…"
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
