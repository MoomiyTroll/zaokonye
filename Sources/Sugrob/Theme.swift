import SwiftUI

/// Ночная палитра и общие метрики панели «Сугроб».
enum Night {
    static let deep = Color(hex: 0x0E1238)
    static let dusk = Color(hex: 0x1B2160)
    static let accent = Color(hex: 0x5B6CFF)
    static let accentText = Color(hex: 0x8C98FF)
    static let snow = Color(hex: 0xF4F7FF)
    static let frost = Color(hex: 0xB9C8F2)
    static let secondary = Color(hex: 0xB9C8F2).opacity(0.72)
    static let tertiary = Color(hex: 0xB9C8F2).opacity(0.46)
    static let warning = Color(hex: 0xFFB86B)

    /// Металлический градиент для глифов и заголовков.
    static let metal = LinearGradient(colors: [snow, frost, Color(hex: 0x8FA2E6)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)

    static let panelWidth: CGFloat = 360
    static let gutter: CGFloat = 16
    static let contentWidth: CGFloat = panelWidth - gutter * 2
    static let sectionSpacing: CGFloat = 16
    static let controlRadius: CGFloat = 12
    static let press = Animation.spring(response: 0.28, dampingFraction: 0.72)
    static let morph = Animation.spring(response: 0.38, dampingFraction: 0.82)
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

// MARK: - Glass

private struct ForceGlassFallbackKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// true — рисовать запасное «стекло» даже на macOS 26 (нужно для ImageRenderer-снимков).
    var forceGlassFallback: Bool {
        get { self[ForceGlassFallbackKey.self] }
        set { self[ForceGlassFallbackKey.self] = newValue }
    }
}

/// Стеклянная подложка: на macOS 26 — настоящее Liquid Glass, на 14–15 — полупрозрачный слой
/// с градиентной кромкой-бликом.
struct GlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var tint: Color? = nil
    var interactive = false
    var highlighted = false
    @Environment(\.forceGlassFallback) private var forceFallback

    func body(content: Content) -> some View {
        if #available(macOS 26, *), !forceFallback {
            content
                .glassEffect(glass, in: shape)
                .overlay(shape.strokeBorder(Night.accentText.opacity(highlighted ? 0.55 : 0), lineWidth: 1))
        } else {
            content
                .background {
                    ZStack {
                        shape.fill(Night.deep.opacity(0.35))
                        shape.fill(LinearGradient(colors: [.white.opacity(0.13), .white.opacity(0.035)],
                                                  startPoint: .top, endPoint: .bottom))
                        if let tint {
                            shape.fill(LinearGradient(colors: [tint.opacity(0.55), tint.opacity(0.28)],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing))
                        }
                    }
                    .shadow(color: .black.opacity(0.28), radius: 8, y: 4)
                }
                .overlay {
                    shape.strokeBorder(LinearGradient(colors: [.white.opacity(highlighted ? 0.55 : 0.32),
                                                               .white.opacity(0.06),
                                                               Night.frost.opacity(highlighted ? 0.35 : 0.14)],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing),
                                       lineWidth: 1)
                }
        }
    }

    @available(macOS 26, *)
    private var glass: Glass {
        var result = Glass.regular
        if let tint { result = result.tint(tint.opacity(0.75)) }
        if interactive { result = result.interactive() }
        return result
    }
}

extension View {
    func glassSurface<S: InsettableShape>(_ shape: S, tint: Color? = nil, interactive: Bool = false,
                                          highlighted: Bool = false) -> some View {
        modifier(GlassSurface(shape: shape, tint: tint, interactive: interactive, highlighted: highlighted))
    }

    /// Группирует стеклянные элементы, чтобы на macOS 26 они сливались и перетекали друг в друга.
    @ViewBuilder func glassGroup(spacing: CGFloat? = nil) -> some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { self }
        } else {
            self
        }
    }
}

// MARK: - Background

/// Ночное небо панели: глубокий индиго, редкие звёзды и мелкое зерно.
struct NightBackdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Night.deep, Night.dusk], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Night.accent.opacity(0.22), .clear], center: UnitPoint(x: 0.85, y: 0.02),
                           startRadius: 0, endRadius: 260)
            RadialGradient(colors: [Night.frost.opacity(0.08), .clear], center: UnitPoint(x: 0.1, y: 1),
                           startRadius: 0, endRadius: 300)
            Canvas(rendersAsynchronously: false) { context, size in
                var random = SeededRandom(seed: 0x5EED)
                let starCount = Int(size.width * size.height / 2600)
                for _ in 0..<starCount {
                    let x = random.next() * size.width
                    let y = random.next() * size.height
                    let radius = 0.35 + random.next() * random.next() * 0.9
                    let alpha = 0.05 + random.next() * random.next() * 0.28
                    context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: radius * 2, height: radius * 2)),
                                 with: .color(Night.snow.opacity(alpha)))
                }
                let grain = Int(size.width * size.height / 38)
                for index in 0..<grain {
                    let x = random.next() * size.width
                    let y = random.next() * size.height
                    let color: Color = index.isMultiple(of: 2) ? .white : .black
                    context.fill(Path(CGRect(x: x, y: y, width: 1, height: 1)),
                                 with: .color(color.opacity(0.025 + random.next() * 0.03)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Детерминированный генератор, чтобы звёзды и зерно не «прыгали» между перерисовками.
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }
}

// MARK: - Typography

extension View {
    /// Заголовок секции: капс, разрядка, одна строка.
    func sectionTitleStyle() -> some View {
        font(.system(size: 10, weight: .semibold)).tracking(1.3).foregroundStyle(Night.tertiary).lineLimit(1)
    }
}
