import AppKit
import MetalKit
import SnowCore
import SwiftUI

private let winterAccent = Color(red: 0.61, green: 0.80, blue: 0.73)

struct SettingsView: View {
    @ObservedObject var store: SettingsStore
    let context: MetalContext?

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                header
                DesktopPreview(store: store, context: context)
                    .frame(height: 144).clipShape(RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.09), lineWidth: 1))
                playback
                section("СНЕГОПАД") {
                    HStack(spacing: 4) {
                        ForEach(Snowfall.allCases, id: \.self) { weather in
                            selection(weather.title, symbol: weather == .blizzard ? "wind.snow" : "cloud.snow",
                                      selected: store.preferences.snowfall == weather) { store.preferences.snowfall = weather }
                        }
                    }
                }
                section("ИНСТРУМЕНТ") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 4) {
                            ForEach(SnowTool.allCases, id: \.self) { tool in
                                selection(tool.title, symbol: tool.symbol, selected: store.preferences.tool == tool) {
                                    store.preferences.tool = tool
                                }
                            }
                        }
                        Text(store.preferences.tool.hint).font(.system(size: 11)).foregroundStyle(.secondary)
                            .frame(height: 28, alignment: .topLeading).fixedSize(horizontal: false, vertical: false)
                    }
                }
                HStack(spacing: 20) {
                    WindDial(wind: $store.preferences.wind).frame(width: 92, height: 92)
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Ветер").font(.system(size: 13, weight: .medium))
                        Text(windDescription).font(.system(size: 11)).foregroundStyle(.secondary)
                        Button("Вернуть штиль") { store.preferences.wind = Point() }
                            .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(winterAccent)
                    }
                    Spacer(minLength: 0)
                }
                Divider().opacity(0.45)
                Toggle("Сугробы на окнах и Dock", isOn: $store.preferences.accumulation)
                    .font(.system(size: 12)).toggleStyle(.switch).controlSize(.small)
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("Видимость снега")
                                Spacer()
                                Text(store.preferences.opacity, format: .percent.precision(.fractionLength(0))).monospacedDigit().foregroundStyle(.secondary)
                            }
                            Slider(value: $store.preferences.opacity, in: 0.25...1)
                                .accessibilityLabel("Видимость снега")
                        }
                        Toggle("На всех мониторах", isOn: $store.preferences.allScreens)
                        Toggle("Беречь заряд батареи", isOn: $store.preferences.energyAware)
                        Toggle("Запускать при входе", isOn: Binding(get: { store.loginEnabled }, set: { store.setLoginEnabled($0) }))
                    }.font(.system(size: 12)).toggleStyle(.switch).controlSize(.small).padding(.top, 12)
                } label: {
                    Text("Ещё настройки").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                if let message = store.errorMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.circle")
                        Text(message).textSelection(.enabled)
                        Button { store.errorMessage = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                    }.font(.system(size: 11)).foregroundStyle(.orange).padding(10)
                        .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
                footer
            }.padding(20)
        }
        .frame(width: 380, height: min(728, (NSScreen.main?.visibleFrame.height ?? 900) - 70))
        .background(Color(red: 0.10, green: 0.12, blue: 0.13))
        .tint(winterAccent).preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(spacing: 11) {
            Image(systemName: "snowflake").font(.system(size: 25, weight: .light)).foregroundStyle(winterAccent)
                .frame(width: 38, height: 38).background(winterAccent.opacity(0.08), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 3) {
                Text("Tryflake").font(.system(size: 20, weight: .semibold, design: .rounded)).tracking(-0.5)
                Text("Немного зимы на вашем Mac").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("Включить снег", isOn: $store.enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                .help("Показать или скрыть снег на рабочем столе")
        }
    }

    private var playback: some View {
        HStack(spacing: 8) {
            Button { store.paused.toggle() } label: {
                Label(store.paused ? "Продолжить" : "Пауза", systemImage: store.paused ? "play.fill" : "pause.fill")
                    .font(.system(size: 12, weight: .medium)).frame(maxWidth: .infinity).frame(height: 32)
                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain).disabled(!store.enabled).help("Приостановить снег и анимацию")
            Button { store.onSeed?() } label: {
                Label("Насыпать", systemImage: "cloud.snow.fill")
                    .font(.system(size: 12, weight: .medium)).frame(maxWidth: .infinity).frame(height: 32)
                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain).disabled(!store.enabled || !store.preferences.accumulation)
                .help("Сразу добавить снег на видимые края окон")
        }
    }

    private var footer: some View {
        VStack(spacing: 13) {
            HStack {
                Button { store.onClear?() } label: { Label("Убрать снег", systemImage: "trash") }
                    .buttonStyle(.plain).help("Очистить сугробы и снежки")
                Spacer()
                Button("Выйти") { NSApp.terminate(nil) }.buttonStyle(.plain).keyboardShortcut("q")
            }.font(.system(size: 11)).foregroundStyle(.secondary)
            HStack(spacing: 5) {
                Circle().fill(winterAccent.opacity(0.7)).frame(width: 4, height: 4)
                Text(store.economyActive ? "Режим экономии энергии" : "Бесплатно. Без аккаунта. Всё на вашем Mac.")
                    .font(.system(size: 10)).foregroundStyle(.tertiary)
                Spacer()
                Text("1.0").font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
            }
        }
    }

    private var windDescription: String {
        let w = store.preferences.wind
        if hypot(w.x, w.y) < 0.06 { return "Штиль. Снежинки падают мягко." }
        let direction = abs(w.x) > abs(w.y) ? (w.x < 0 ? "На запад" : "На восток") : (w.y < 0 ? "На север" : "На юг")
        return "\(direction) · \(hypot(w.x, w.y) > 0.65 ? "сильный" : "лёгкий")"
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 9, weight: .semibold)).tracking(1.4).foregroundStyle(.secondary)
            content()
        }
    }

    private func selection(_ title: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 16, weight: .light)).frame(height: 19)
                Text(title).font(.system(size: 11, weight: selected ? .medium : .regular))
            }.frame(maxWidth: .infinity).frame(height: 54)
                .foregroundStyle(selected ? winterAccent : .white.opacity(0.58))
                .background(selected ? winterAccent.opacity(0.10) : .white.opacity(0.025), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(selected ? winterAccent.opacity(0.28) : .clear, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct WindDial: View {
    @Binding var wind: Point
    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size.width
            let center = size / 2
            let reach = center - 13
            let knob = CGPoint(x: center + wind.x * reach, y: center + wind.y * reach)
            ZStack {
                Circle().fill(.white.opacity(0.025))
                Circle().stroke(.white.opacity(0.09), lineWidth: 1)
                Circle().stroke(.white.opacity(0.05), style: StrokeStyle(lineWidth: 1, dash: [2, 4])).padding(15)
                Path { path in
                    path.move(to: CGPoint(x: center, y: 17)); path.addLine(to: CGPoint(x: center, y: size - 17))
                    path.move(to: CGPoint(x: 17, y: center)); path.addLine(to: CGPoint(x: size - 17, y: center))
                }.stroke(.white.opacity(0.07), lineWidth: 1)
                Path { path in path.move(to: CGPoint(x: center, y: center)); path.addLine(to: knob) }
                    .stroke(winterAccent.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                Text("С").position(x: center, y: 8)
                Text("Ю").position(x: center, y: size - 8)
                Text("З").position(x: 8, y: center)
                Text("В").position(x: size - 8, y: center)
                Circle().fill(winterAccent).frame(width: 9, height: 9).position(knob)
            }.font(.system(size: 8, weight: .medium)).foregroundStyle(.secondary)
                .contentShape(Circle()).gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    var x = (value.location.x - center) / reach
                    var y = (value.location.y - center) / reach
                    let length = max(1, hypot(x, y)); x /= length; y /= length
                    wind = Point(x, y)
                })
                .focusable().onMoveCommand { direction in
                    switch direction {
                    case .left: wind.x = max(-1, wind.x - 0.1)
                    case .right: wind.x = min(1, wind.x + 0.1)
                    case .up: wind.y = max(-1, wind.y - 0.1)
                    case .down: wind.y = min(1, wind.y + 0.1)
                    @unknown default: break
                    }
                }.onKeyPress(.space) { wind = Point(); return .handled }
                .accessibilityElement().accessibilityLabel("Направление и сила ветра")
                .accessibilityValue("Горизонтально \(Int(wind.x * 100)), вертикально \(Int(wind.y * 100))")
        }
    }
}

private struct DesktopPreview: View {
    @ObservedObject var store: SettingsStore
    let context: MetalContext?
    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [Color(red: 0.09, green: 0.17, blue: 0.19), Color(red: 0.14, green: 0.23, blue: 0.23)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Path { path in
                path.move(to: CGPoint(x: 0, y: 130)); path.addCurve(to: CGPoint(x: 340, y: 93), control1: CGPoint(x: 150, y: 28), control2: CGPoint(x: 210, y: 170))
                path.addLine(to: CGPoint(x: 340, y: 144)); path.addLine(to: CGPoint(x: 0, y: 144))
            }.fill(.white.opacity(0.035))
            Text(store.enabled ? (store.paused ? "ЗИМА НА ПАУЗЕ" : "ВАШ РАБОЧИЙ СТОЛ") : "СНЕГ ВЫКЛЮЧЕН")
                .font(.system(size: 8, weight: .medium)).tracking(1.5).foregroundStyle(.white.opacity(0.5)).padding(13)
            miniWindow(width: 171, height: 92).position(x: 105.5, y: 102)
            miniWindow(width: 112, height: 62).position(x: 261, y: 123)
            RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.10)).frame(width: 108, height: 16).position(x: 170, y: 137)
            if let context { PreviewMetal(store: store, context: context).allowsHitTesting(false) }
        }.accessibilityElement(children: .ignore).accessibilityLabel("Предпросмотр снега на рабочем столе")
    }

    private func miniWindow(width: Double, height: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                ForEach(0..<3) { _ in Circle().fill(.white.opacity(0.22)).frame(width: 4, height: 4) }
                Spacer()
            }.padding(8).frame(height: 21).background(.white.opacity(0.025))
            Divider().opacity(0.15)
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2).fill(.white.opacity(0.035)).frame(width: 31)
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(0..<3) { i in Capsule().fill(.white.opacity(0.07)).frame(width: CGFloat(46 - i * 8), height: 3) }
                    Spacer(minLength: 0)
                }.padding(.top, 9)
                Spacer(minLength: 0)
            }.padding(6)
        }.frame(width: width, height: height).background(Color(red: 0.13, green: 0.18, blue: 0.20), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(.white.opacity(0.1), lineWidth: 0.5))
    }
}

private struct PreviewMetal: NSViewRepresentable {
    @ObservedObject var store: SettingsStore
    let context: MetalContext
    @MainActor final class Coordinator {
        let renderer: SnowRenderer
        init(context: MetalContext) {
            let world = SnowWorld(width: 340, height: 144, seed: 1926)
            world.setSurfaces(SurfaceResolver.resolve(windows: [
                WindowFrame(id: 1, rect: Rect(x: 20, y: 56, width: 171, height: 92)),
                WindowFrame(id: 2, rect: Rect(x: 205, y: 92, width: 112, height: 62)),
                WindowFrame(id: 3, rect: Rect(x: 116, y: 129, width: 108, height: 16))
            ], width: 340, height: 144))
            world.warmStart(); world.seedSnow(depth: 5)
            renderer = SnowRenderer(context: context, world: world)
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(context: context) }
    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: NSRect(x: 0, y: 0, width: 340, height: 144), device: self.context.device)
        context.coordinator.renderer.configure(view)
        return view
    }
    func updateNSView(_ view: MTKView, context: Context) {
        let renderer = context.coordinator.renderer
        renderer.world.configuration = store.configuration
        renderer.world.configuration.maxDepth = 7
        renderer.opacity = store.enabled ? store.preferences.opacity : 0
        view.isPaused = store.paused || !store.enabled
        view.preferredFramesPerSecond = store.economyActive ? 20 : 30
        renderer.resetClock()
        if view.isPaused { view.draw() }
    }
    static func dismantleNSView(_ view: MTKView, coordinator: Coordinator) { view.isPaused = true; view.delegate = nil }
}
