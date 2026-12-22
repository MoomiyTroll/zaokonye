import AppKit
import MetalKit
import SnowCore
import SwiftUI

/// Живой предпросмотр: ночной «рабочий стол» со стеклянными мини-окнами и настоящим снегом из Metal.
struct HeroPreview: View {
    @ObservedObject var store: SettingsStore
    let context: MetalContext?

    static let size = CGSize(width: Night.contentWidth, height: 160)
    /// Окна и Dock в координатах мира снега (начало — левый верхний угол).
    static let windows: [WindowFrame] = [
        WindowFrame(id: 1, rect: Rect(x: 16, y: 60, width: 168, height: 90)),
        WindowFrame(id: 2, rect: Rect(x: 198, y: 94, width: 114, height: 58)),
        WindowFrame(id: 3, rect: Rect(x: 110, y: 141, width: 108, height: 14))
    ]

    private var radius: CGFloat { 18 }

    var body: some View {
        ZStack(alignment: .topLeading) {
            scenery
            miniWindow(Self.windows[0].rect, title: true)
            miniWindow(Self.windows[1].rect, title: false)
            dock(Self.windows[2].rect)
            if let context {
                PreviewMetal(store: store, context: context)
                    .frame(width: Self.size.width, height: Self.size.height)
                    .allowsHitTesting(false)
            }
            statusChip.padding(12)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.04), Night.frost.opacity(0.18)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.35), radius: 14, y: 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(T("Предпросмотр снега на рабочем столе", "Preview of the desktop"))
        .accessibilityValue(chipText)
    }

    private var scenery: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0x141A4C), Color(hex: 0x252C78), Color(hex: 0x323A8E)],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Night.snow.opacity(0.35), Night.frost.opacity(0.08), .clear],
                           center: UnitPoint(x: 0.86, y: 0.16), startRadius: 0, endRadius: 70)
            Circle()
                .fill(RadialGradient(colors: [Night.snow, Night.frost], center: UnitPoint(x: 0.4, y: 0.35),
                                     startRadius: 0, endRadius: 10))
                .frame(width: 15, height: 15)
                .shadow(color: Night.snow.opacity(0.7), radius: 8)
                .position(x: Self.size.width * 0.86, y: Self.size.height * 0.16)
            Path { path in
                let w = Self.size.width, h = Self.size.height
                path.move(to: CGPoint(x: 0, y: h * 0.72))
                path.addCurve(to: CGPoint(x: w, y: h * 0.6),
                              control1: CGPoint(x: w * 0.38, y: h * 0.38), control2: CGPoint(x: w * 0.62, y: h * 0.92))
                path.addLine(to: CGPoint(x: w, y: h)); path.addLine(to: CGPoint(x: 0, y: h))
            }
            .fill(LinearGradient(colors: [Night.frost.opacity(0.16), Night.frost.opacity(0.04)],
                                 startPoint: .top, endPoint: .bottom))
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    private func miniWindow(_ rect: Rect, title: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Circle().fill(Color(hex: 0xFF8A80).opacity(0.75)).frame(width: 5, height: 5)
                Circle().fill(Color(hex: 0xFFD580).opacity(0.75)).frame(width: 5, height: 5)
                Circle().fill(Color(hex: 0x9BE3A5).opacity(0.75)).frame(width: 5, height: 5)
                if title {
                    Capsule().fill(.white.opacity(0.18)).frame(width: 42, height: 3).padding(.leading, 18)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(height: 18)
            Rectangle().fill(.white.opacity(0.10)).frame(height: 0.5)
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 3).fill(.white.opacity(0.06)).frame(width: rect.width * 0.2)
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(0..<3) { i in
                        Capsule().fill(.white.opacity(0.13 - Double(i) * 0.03))
                            .frame(width: rect.width * (0.42 - Double(i) * 0.08), height: 3)
                    }
                }
                .padding(.top, 6)
                Spacer(minLength: 0)
            }
            .padding(6)
        }
        .frame(width: rect.width, height: rect.height, alignment: .top)
        .glassSurface(shape)
        .clipShape(shape)
        .offset(x: rect.x, y: rect.y)
    }

    private func dock(_ rect: Rect) -> some View {
        HStack(spacing: 5) {
            ForEach(0..<6) { i in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(LinearGradient(colors: [Night.accentText.opacity(0.9 - Double(i) * 0.08), Night.accent.opacity(0.6)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: 9, height: 9)
            }
        }
        .frame(width: rect.width, height: rect.height)
        .glassSurface(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .offset(x: rect.x, y: rect.y)
    }

    private var chipText: String {
        if !store.enabled { return T("ВЫКЛЮЧЕНО", "OFF") }
        if store.paused { return T("ПАУЗА", "PAUSED") }
        if let reason = store.autoPausedReason { return reason.chip }
        switch store.season {
        case .winter: return store.configuration.snowfall == .blizzard ? T("МЕТЕЛЬ", "BLIZZARD") : T("ИДЁТ СНЕГ", "SNOWING")
        case .spring: return T("ЦВЕТЁТ САКУРА", "CHERRY BLOSSOM")
        case .summer: return T("ТЁПЛЫЙ ДОЖДЬ", "WARM RAIN")
        case .autumn: return T("ЛИСТОПАД", "LEAVES FALLING")
        }
    }

    private var chipColor: Color {
        if !store.enabled { return Night.tertiary }
        return store.isEffectivelyPaused ? Night.warning : Color(hex: 0x8EF0C4)
    }

    private var statusChip: some View {
        HStack(spacing: 6) {
            Circle().fill(chipColor).frame(width: 5, height: 5).shadow(color: chipColor, radius: 3)
            Text(chipText).font(.system(size: 9, weight: .semibold)).tracking(1.3).lineLimit(1)
                .foregroundStyle(Night.snow.opacity(0.9))
                .contentTransition(.opacity)
        }
        .padding(.horizontal, 9).frame(height: 22)
        .glassSurface(Capsule())
        .animation(.easeInOut(duration: 0.2), value: chipText)
    }
}

/// Metal-вью предпросмотра. Использует существующий API SnowRenderer.
private struct PreviewMetal: NSViewRepresentable {
    @ObservedObject var store: SettingsStore
    let context: MetalContext

    @MainActor final class Coordinator {
        let renderer: SnowRenderer
        init(context: MetalContext) {
            let width = Double(HeroPreview.size.width), height = Double(HeroPreview.size.height)
            let world = SnowWorld(width: width, height: height, seed: 1926)
            world.setSurfaces(SurfaceResolver.resolve(windows: HeroPreview.windows, width: width, height: height))
            world.warmStart(); world.seedSnow(depth: 5)
            renderer = SnowRenderer(context: context, world: world)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(context: context) }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: NSRect(origin: .zero, size: HeroPreview.size), device: self.context.device)
        context.coordinator.renderer.configure(view)
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        let renderer = context.coordinator.renderer
        renderer.world.configuration = store.configuration
        renderer.world.configuration.maxDepth = 7
        renderer.opacity = store.enabled ? store.preferences.opacity : 0
        view.isPaused = store.isEffectivelyPaused || !store.enabled
        view.preferredFramesPerSecond = store.economyActive ? 20 : 30
        renderer.resetClock()
        if view.isPaused { view.draw() }
    }

    static func dismantleNSView(_ view: MTKView, coordinator: Coordinator) {
        view.isPaused = true
        view.delegate = nil
    }
}
