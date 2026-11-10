import AppKit
import SnowCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: SettingsStore
    let context: MetalContext?
    /// Для снимков: без ScrollView (ImageRenderer его не рисует) и с заданным состоянием «Ещё».
    private let snapshot: Bool

    @State private var showMore: Bool
    @State private var contentHeight: CGFloat = 700
    @Environment(\.forceGlassFallback) private var forceGlassFallback

    /// Высота панели подстраивается под содержимое, но не выходит за экран.
    private var heightLimit: CGFloat {
        max(420, (NSScreen.main?.visibleFrame.height ?? 900) - 60)
    }

    init(store: SettingsStore, context: MetalContext?) {
        self.init(store: store, context: context, snapshot: false, showMore: false)
    }

    init(store: SettingsStore, context: MetalContext?, snapshot: Bool, showMore: Bool) {
        self.store = store
        self.context = context
        self.snapshot = snapshot
        _showMore = State(initialValue: showMore)
    }

    @ViewBuilder var body: some View {
        if snapshot {
            content
                .background(NightBackdrop())
                .tint(Night.accent)
                .environment(\.colorScheme, .dark)
        } else {
            panel
        }
    }

    private var panel: some View {
        ScrollView(.vertical) {
            content
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: ContentHeightKey.self, value: proxy.size.height)
                    }
                }
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDisabled(contentHeight <= heightLimit)
        .onPreferenceChange(ContentHeightKey.self) { height in
            if abs(height - contentHeight) > 0.5 { contentHeight = height }
        }
        .frame(width: Night.panelWidth, height: min(contentHeight, heightLimit))
        // The card's height follows «Ещё настройки» with the same spring as the content, so the
        // panel grows and shrinks smoothly instead of jumping.
        .animation(Night.morph, value: contentHeight)
        .background(NightBackdrop())
        .tint(Night.accent)
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Night.sectionSpacing) {
            header
            HeroPreview(store: store, context: context)
            snowfallSection
            toolSection
            windSection
            SwitchRow(title: "Сугробы на окнах и Dock", symbol: "square.stack.3d.up",
                      isOn: $store.preferences.accumulation)
                .padding(.horizontal, 12)
                .glassSurface(RoundedRectangle(cornerRadius: Night.controlRadius, style: .continuous))
            captureSection
            actionBar
            if showMore {
                SeasonWeatherCard(store: store)
                    .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity),
                                            removal: .opacity))
                moreSettings
                    .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity),
                                            removal: .opacity))
            }
            if let message = store.errorMessage {
                errorBanner(message).transition(.opacity)
            }
            footer
        }
        .padding(.horizontal, Night.gutter)
        .padding(.top, Night.gutter)
        .padding(.bottom, 14)
        .frame(width: Night.panelWidth, alignment: .leading)
        .animation(Night.morph, value: showMore)
        .animation(.easeInOut(duration: 0.2), value: store.errorMessage)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "snowflake")
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(Night.metal)
                .shadow(color: Night.accentText.opacity(0.7), radius: 6)
                .frame(width: 40, height: 40)
                .background {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(LinearGradient(colors: [Night.accent.opacity(0.55), Night.deep.opacity(0.4)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                .glassSurface(RoundedRectangle(cornerRadius: 12, style: .continuous), highlighted: true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Сугроб")
                    .font(.system(size: 18, weight: .semibold, design: .rounded)).tracking(-0.3)
                    .foregroundStyle(Night.metal)
                Text("Немного зимы на вашем Mac")
                    .font(.system(size: 11)).foregroundStyle(Night.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Toggle("Включить снег", isOn: $store.enabled)
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .help("Показать или скрыть снег на рабочем столе")
        }
        .frame(height: 40)
    }

    // MARK: Sections

    private var snowfallSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("СНЕГОПАД").sectionTitleStyle()
            SnowfallPicker(selection: $store.preferences.snowfall)
                .opacity(store.activeWeather == nil ? 1 : 0.55)
                .disabled(store.activeWeather != nil)
            if let report = store.activeWeather, let place = store.preferences.weatherPlace {
                HStack(spacing: 6) {
                    Image(systemName: "cloud.sun").font(.system(size: 10, weight: .medium))
                    Text("\(place.name): \(report.summary)").lineLimit(1)
                }
                .font(.system(size: 10)).foregroundStyle(Night.accentText)
                .padding(.leading, 2)
            }
        }
    }

    private var toolSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ИНСТРУМЕНТ").sectionTitleStyle()
            ToolTiles(selection: $store.preferences.tool)
            // Высота — по самой длинной подсказке при ширине панели: без пустого хвоста и без прыжков.
            ZStack(alignment: .topLeading) {
                ForEach(SnowTool.allCases, id: \.self) { tool in
                    toolHint(tool.hint).hidden()
                }
                toolHint(store.preferences.tool.hint)
                    .id(store.preferences.tool)
                    .transition(.opacity)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .animation(.easeInOut(duration: 0.18), value: store.preferences.tool)
        }
    }

    private func toolHint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11)).foregroundStyle(Night.secondary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var windSection: some View {
        HStack(alignment: .center, spacing: 16) {
            WindCompass(wind: $store.preferences.wind)
            VStack(alignment: .leading, spacing: 6) {
                Text("ВЕТЕР").sectionTitleStyle()
                Text(windTitle)
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Night.snow).lineLimit(1)
                    .contentTransition(.opacity)
                Text(windDescription)
                    .font(.system(size: 11)).foregroundStyle(Night.secondary)
                    .lineLimit(2).frame(height: 28, alignment: .topLeading)
                calmButton.padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var calmButton: some View {
        let calm = isCalm
        let button = Button {
            withAnimation(Night.morph) { store.preferences.wind = Point() }
        } label: {
            Label("Штиль", systemImage: "wind").font(.system(size: 11, weight: .medium)).lineLimit(1)
        }
        .disabled(calm)
        .help("Вернуть штиль — снег падает отвесно")
        .accessibilityLabel("Вернуть штиль")
        if #available(macOS 26, *), !forceGlassFallback {
            button.buttonStyle(.glass).controlSize(.small)
        } else {
            button.buttonStyle(PressableStyle())
                .foregroundStyle(Night.accentText)
                .padding(.horizontal, 10).frame(height: 24)
                .glassSurface(Capsule())
                .opacity(calm ? 0.5 : 1)
        }
    }

    // MARK: Actions

    private var actionBar: some View {
        HStack(spacing: 8) {
            GlassActionButton(title: store.paused ? "Дальше" : "Пауза",
                              symbol: store.paused ? "play.fill" : "pause.fill",
                              active: store.paused, help: "Приостановить снег и анимацию") {
                store.paused.toggle()
            }
            .disabled(!store.enabled)
            GlassActionButton(title: "Насыпать", symbol: "cloud.snow.fill",
                              help: "Сразу добавить снег на видимые края окон") {
                store.onSeed?()
            }
            .disabled(!store.enabled || !store.preferences.accumulation)
            GlassActionButton(title: "Убрать", symbol: "trash",
                              help: "Очистить сугробы и снежки") {
                store.onClear?()
            }
            GlassActionButton(title: nil, symbol: showMore ? "xmark" : "gearshape",
                              active: showMore, help: showMore ? "Скрыть настройки" : "Ещё настройки") {
                showMore.toggle()
            }
        }
        .glassGroup(spacing: 8)
    }

    // MARK: Photo and GIF

    private var captureSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ФОТО И ГИФКА").sectionTitleStyle()
            HStack(spacing: 8) {
                CaptureButton(title: "Снимок", symbol: "camera.fill", shortcut: "⌃⌥⌘S",
                              busy: store.capturing == .photo,
                              help: "Снимок экрана со снегом — на рабочий стол и в буфер обмена") {
                    store.onCapture?(.photo)
                }
                CaptureButton(title: store.capturing == .gif ? "Запись…" : "Гифка 5 с", symbol: "record.circle",
                              shortcut: "⌃⌥⌘G", busy: store.capturing == .gif,
                              help: "Пятисекундная гифка экрана со снегом — на рабочий стол") {
                    store.onCapture?(.gif)
                }
            }
            .glassGroup(spacing: 8)
            .disabled(store.capturing != nil)
            if !store.hotkeyConflicts.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "keyboard.badge.exclamationmark").font(.system(size: 10, weight: .medium))
                    Text("\(store.hotkeyConflicts.joined(separator: ", ")) заняты другим приложением — работают кнопки")
                        .lineLimit(1).minimumScaleFactor(0.85)
                }
                .font(.system(size: 10)).foregroundStyle(Night.warning)
                .padding(.leading, 2)
            }
            if store.screenRecordingNeeded {
                permissionCard.transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(Night.morph, value: store.screenRecordingNeeded)
    }

    private var permissionCard: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "lock.shield")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(Night.warning).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text("Нужна запись экрана").font(.system(size: 12, weight: .medium)).foregroundStyle(Night.snow).lineLimit(1)
                Text("Разрешите Сугробу в Настройках").font(.system(size: 10)).foregroundStyle(Night.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            Button { ScreenCapture.openPrivacySettings() } label: {
                Text("Открыть").font(.system(size: 11, weight: .semibold)).foregroundStyle(Night.snow)
                    .padding(.horizontal, 12).frame(height: 26)
                    .glassSurface(Capsule(), tint: Night.accent, interactive: true)
                    .contentShape(Capsule())
            }
            .buttonStyle(PressableStyle())
            .help("Настройки системы › Конфиденциальность и безопасность › Запись экрана")
        }
        .padding(.horizontal, 12).frame(height: 48)
        .glassSurface(RoundedRectangle(cornerRadius: Night.controlRadius, style: .continuous), tint: Night.warning.opacity(0.22))
    }

    private var moreSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ЕЩЁ НАСТРОЙКИ").sectionTitleStyle()
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Image(systemName: "circle.lefthalf.filled")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(Night.frost).frame(width: 18)
                    Text("Видимость снега").font(.system(size: 12)).foregroundStyle(Night.snow).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(store.preferences.opacity, format: .percent.precision(.fractionLength(0)))
                        .font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(Night.accentText)
                }
                .frame(height: 20)
                Slider(value: $store.preferences.opacity, in: 0.25...1)
                    .controlSize(.small)
                    .padding(.leading, 28)
                    .accessibilityLabel("Видимость снега")
            }
            divider
            SwitchRow(title: "На всех мониторах", symbol: "display.2", isOn: $store.preferences.allScreens)
            divider
            SwitchRow(title: "Беречь заряд батареи", symbol: "leaf", isOn: $store.preferences.energyAware)
            divider
            SwitchRow(title: "Таяние на активном окне", symbol: "drop.degreesign", isOn: $store.preferences.melting)
            divider
            SwitchRow(title: "Сосульки", symbol: "thermometer.snowflake", isOn: $store.preferences.icicles)
            divider
            SwitchRow(title: "Иней, когда Mac простаивает", symbol: "sparkles", isOn: $store.preferences.frost)
            divider
            SwitchRow(title: "Живой снеговик", symbol: "figure.wave", isOn: $store.preferences.livingSnowman)
            divider
            SwitchRow(title: "Звуки", subtitle: "Тихий хруст, звон сосулек, ветер",
                      symbol: "speaker.wave.2", isOn: $store.preferences.sounds)
            divider
            SwitchRow(title: "Снежный шар на рабочем столе", symbol: "snowflake.circle", isOn: $store.preferences.snowGlobe)
            divider
            SwitchRow(title: "Цвет снега под обои", symbol: "paintpalette", isOn: $store.preferences.wallpaperTint)
            divider
            SwitchRow(title: "Автопауза", subtitle: "Звонки, полный экран, мало заряда",
                      symbol: "pause.circle", isOn: $store.preferences.autoPause)
            divider
            SwitchRow(title: "Запускать при входе", symbol: "power",
                      isOn: Binding(get: { store.loginEnabled }, set: { store.setLoginEnabled($0) }))
        }
        .padding(12)
        .glassSurface(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var divider: some View {
        Rectangle().fill(.white.opacity(0.07)).frame(height: 0.5).padding(.leading, 28)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12)).foregroundStyle(Night.warning).frame(width: 18)
            Text(message)
                .font(.system(size: 11)).foregroundStyle(Night.snow)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Button { store.errorMessage = nil } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Night.secondary)
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Скрыть ошибку")
        }
        .padding(12)
        .glassSurface(RoundedRectangle(cornerRadius: Night.controlRadius, style: .continuous), tint: Night.warning.opacity(0.35))
    }

    // MARK: Footer

    private var footerText: String {
        if let reason = store.autoPausedReason { return reason.footer }
        return store.economyActive ? "Режим экономии энергии" : "Всё на вашем Mac"
    }

    private var footerColor: Color {
        store.autoPausedReason != nil || store.economyActive ? Night.warning : Color(hex: 0x8EF0C4)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(footerColor)
                .frame(width: 5, height: 5)
                .shadow(color: footerColor, radius: 2)
            Text(footerText)
                .font(.system(size: 10)).foregroundStyle(Night.tertiary).lineLimit(1)
            Spacer(minLength: 8)
            Button { NSApp.terminate(nil) } label: {
                Text("Выйти").font(.system(size: 10, weight: .medium)).foregroundStyle(Night.secondary)
            }
            .buttonStyle(PressableStyle())
            .keyboardShortcut("q")
            .help("Выйти из Сугроба (⌘Q)")
            Text("·").font(.system(size: 10)).foregroundStyle(Night.tertiary)
            Text(Self.version).font(.system(size: 10, design: .monospaced)).foregroundStyle(Night.tertiary)
        }
        .frame(height: 16)
    }

    // MARK: Helpers

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    private var isCalm: Bool {
        hypot(store.preferences.wind.x, store.preferences.wind.y) < 0.06
    }

    private var windTitle: String {
        isCalm ? "Штиль" : WindCompass.direction(store.preferences.wind)
    }

    private var windDescription: String {
        let strength = hypot(store.preferences.wind.x, store.preferences.wind.y)
        if strength < 0.06 { return "Снежинки падают мягко и отвесно." }
        return "\(WindCompass.force(strength)) ветер, сила \(Int((min(1, strength) * 100).rounded()))%"
    }
}

private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
