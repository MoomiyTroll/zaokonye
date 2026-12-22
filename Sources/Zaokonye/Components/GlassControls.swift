import SnowCore
import SwiftUI

/// Нажатие с пружиной и мягкая подсветка при наведении.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PressableBody(configuration: configuration)
    }

    private struct PressableBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .brightness(hovering && isEnabled ? 0.06 : 0)
                .scaleEffect(configuration.isPressed ? 0.95 : 1)
                .opacity(isEnabled ? 1 : 0.42)
                .animation(Night.press, value: configuration.isPressed)
                .animation(.easeOut(duration: 0.16), value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

// MARK: - Action bar

struct GlassActionButton: View {
    let title: String?
    let symbol: String
    var active = false
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                if let title {
                    Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize()
                }
            }
            .foregroundStyle(active ? Night.snow : Night.snow.opacity(0.88))
            .frame(maxWidth: title == nil ? nil : .infinity)
            .frame(width: title == nil ? 40 : nil, height: 40)
            .contentShape(RoundedRectangle(cornerRadius: Night.controlRadius, style: .continuous))
            .glassSurface(RoundedRectangle(cornerRadius: Night.controlRadius, style: .continuous),
                          tint: active ? Night.accent : nil, interactive: true, highlighted: active)
        }
        .buttonStyle(PressableStyle())
        .help(help)
        .accessibilityLabel(title ?? help)
    }
}

// MARK: - Snowfall

struct SnowfallPicker: View {
    @Binding var selection: Snowfall
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Snowfall.allCases, id: \.self) { weather in
                let selected = weather == selection
                Button {
                    withAnimation(Night.morph) { selection = weather }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: weather.symbol).font(.system(size: 12, weight: .medium))
                        Text(weather.title).font(.system(size: 12, weight: selected ? .semibold : .medium)).lineLimit(1)
                    }
                    .foregroundStyle(selected ? Night.snow : Night.secondary)
                    .frame(maxWidth: .infinity).frame(height: 30)
                    .background {
                        if selected {
                            Capsule()
                                .fill(LinearGradient(colors: [Night.accent, Night.accent.opacity(0.72)],
                                                     startPoint: .top, endPoint: .bottom))
                                .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.5), .white.opacity(0.05)],
                                                                               startPoint: .top, endPoint: .bottom), lineWidth: 1))
                                .shadow(color: Night.accent.opacity(0.55), radius: 8, y: 2)
                                .matchedGeometryEffect(id: "snowfall.selection", in: namespace)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(weather.help)
            }
        }
        .padding(3)
        .glassSurface(Capsule())
    }
}

extension Snowfall {
    var symbol: String {
        switch self {
        case .light: return "snowflake"
        case .steady: return "cloud.snow"
        case .blizzard: return "wind.snow"
        }
    }

    var help: String {
        switch self {
        case .light: return T("Редкие крупные снежинки", "A few large flakes")
        case .steady: return T("Спокойный ровный снегопад", "Calm, even snowfall")
        case .blizzard: return T("Густой снег с порывами", "Thick snow with gusts")
        }
    }
}

// MARK: - Tools

struct ToolTiles: View {
    @Binding var selection: SnowTool
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 8) {
            ForEach(SnowTool.allCases, id: \.self) { tool in
                let selected = tool == selection
                Button {
                    withAnimation(Night.morph) { selection = tool }
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: tool.symbol)
                            .font(.system(size: 17, weight: .regular))
                            .foregroundStyle(selected ? AnyShapeStyle(Night.metal) : AnyShapeStyle(Night.secondary))
                            .frame(height: 20)
                        Text(tool.title)
                            .font(.system(size: 11, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? Night.snow : Night.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity).frame(height: 58)
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .glassSurface(RoundedRectangle(cornerRadius: 14, style: .continuous), interactive: true)
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(LinearGradient(colors: [Night.accentText, Night.accent.opacity(0.6)],
                                                             startPoint: .top, endPoint: .bottom), lineWidth: 1.5)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Night.accent.opacity(0.18)))
                                .shadow(color: Night.accent.opacity(0.6), radius: 7)
                                .allowsHitTesting(false)
                                .matchedGeometryEffect(id: "tool.selection", in: namespace)
                        }
                    }
                }
                .buttonStyle(PressableStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(tool.hint)
            }
        }
    }
}

// MARK: - Capture

/// Кнопка снимка/гифки: значок, подпись и сочетание клавиш справа.
struct CaptureButton: View {
    let title: String
    let symbol: String
    let shortcut: String
    var busy = false
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(busy ? AnyShapeStyle(Color(hex: 0xFF6B7A)) : AnyShapeStyle(Night.metal))
                    .symbolEffect(.pulse, isActive: busy)
                    .frame(width: 16)
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Night.snow.opacity(0.92))
                    .lineLimit(1).fixedSize()
                    .contentTransition(.opacity)
                Spacer(minLength: 4)
                Text(shortcut)
                    .font(.system(size: 10, weight: .medium, design: .rounded)).monospacedDigit()
                    .foregroundStyle(Night.tertiary)
                    .padding(.horizontal, 5).frame(height: 18)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.white.opacity(0.07)))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
                    .fixedSize()
            }
            .padding(.leading, 12).padding(.trailing, 8)
            .frame(maxWidth: .infinity).frame(height: 40)
            .contentShape(RoundedRectangle(cornerRadius: Night.controlRadius, style: .continuous))
            .glassSurface(RoundedRectangle(cornerRadius: Night.controlRadius, style: .continuous),
                          tint: busy ? Night.accent : nil, interactive: true, highlighted: busy)
        }
        .buttonStyle(PressableStyle())
        .help(help)
        .accessibilityLabel(title)
        .accessibilityHint(T("Сочетание клавиш \(shortcut)", "Shortcut \(shortcut)"))
    }
}

// MARK: - Rows

/// Строка с иконкой, подписью в одну строку и переключателем справа.
struct SwitchRow: View {
    let title: String
    var subtitle: String? = nil
    let symbol: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Night.frost)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12)).foregroundStyle(Night.snow).lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(.system(size: 10)).foregroundStyle(Night.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.mini)
        }
        .frame(height: subtitle == nil ? 28 : 34)
        .accessibilityElement(children: .combine)
    }
}
