import SnowCore
import SwiftUI

/// Круглый компас ветра: стеклянный циферблат, риски, кольца силы и светящаяся стрелка,
/// длина которой равна силе ветра. Тянется мышью, стрелками клавиатуры; пробел — штиль.
struct WindCompass: View {
    @Binding var wind: Point
    var diameter: CGFloat = 120
    @FocusState private var focused: Bool
    @State private var dragging = false

    private var center: CGFloat { diameter / 2 }
    private var reach: CGFloat { center - 16 }
    private var strength: Double { min(1, hypot(wind.x, wind.y)) }

    var body: some View {
        let knob = CGPoint(x: center + wind.x * reach, y: center + wind.y * reach)
        ZStack {
            Color.clear.glassSurface(Circle())
            Circle()
                .inset(by: 5)
                .fill(RadialGradient(colors: [Night.dusk.opacity(0.85), Night.deep.opacity(0.95)],
                                     center: .center, startRadius: 0, endRadius: center))
            Circle().inset(by: 5)
                .strokeBorder(LinearGradient(colors: [.black.opacity(0.45), .white.opacity(0.10)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 1)
            ticks
            ForEach(1...3, id: \.self) { ring in
                Circle()
                    .stroke(Night.frost.opacity(ring == 3 ? 0.16 : 0.11),
                            style: StrokeStyle(lineWidth: 0.75, dash: [1.5, 3.5]))
                    .frame(width: reach * 2 * CGFloat(ring) / 3, height: reach * 2 * CGFloat(ring) / 3)
            }
            cardinals
            needle(to: knob)
            Circle()
                .fill(Night.frost.opacity(0.9))
                .frame(width: 4, height: 4)
            knobView.position(knob)
        }
        .frame(width: diameter, height: diameter)
        .overlay {
            Circle().strokeBorder(Night.accentText.opacity(focused ? 0.8 : 0), lineWidth: 1.5)
                .padding(-3)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                dragging = true
                focused = true
                var x = (value.location.x - center) / reach
                var y = (value.location.y - center) / reach
                let length = hypot(x, y)
                if length > 1 { x /= length; y /= length }
                if length < 0.06 { x = 0; y = 0 }
                wind = Point(x, y)
            }
            .onEnded { _ in dragging = false })
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onMoveCommand { direction in
            switch direction {
            case .left: wind.x = max(-1, wind.x - 0.1)
            case .right: wind.x = min(1, wind.x + 0.1)
            case .up: wind.y = max(-1, wind.y - 0.1)
            case .down: wind.y = min(1, wind.y + 0.1)
            @unknown default: break
            }
            clampWind()
        }
        .onKeyPress(.space) {
            withAnimation(Night.morph) { wind = Point() }
            return .handled
        }
        .help(T("Тяните, чтобы задать направление и силу. Стрелки — точная настройка, пробел — штиль.", "Drag to set direction and strength. Arrow keys fine-tune, Space means calm."))
        .accessibilityElement()
        .accessibilityLabel(T("Направление и сила ветра", "Wind direction and strength"))
        .accessibilityValue(WindCompass.describe(wind))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: wind.x = min(1, wind.x + 0.1)
            case .decrement: wind.x = max(-1, wind.x - 0.1)
            @unknown default: break
            }
            clampWind()
        }
    }

    private func clampWind() {
        let length = hypot(wind.x, wind.y)
        if length > 1 { wind = Point(wind.x / length, wind.y / length) }
        if abs(wind.x) < 0.001, abs(wind.y) < 0.001 { wind = Point() }
    }

    private var ticks: some View {
        Canvas { context, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let outer = size.width / 2 - 9
            for index in 0..<72 {
                let angle = Double(index) / 72 * 2 * .pi
                let cardinal = index % 18 == 0
                let major = index % 9 == 0
                let length: CGFloat = cardinal ? 6 : (major ? 4.5 : 2.5)
                let dx = CGFloat(sin(angle)), dy = CGFloat(-cos(angle))
                var path = Path()
                path.move(to: CGPoint(x: c.x + dx * outer, y: c.y + dy * outer))
                path.addLine(to: CGPoint(x: c.x + dx * (outer - length), y: c.y + dy * (outer - length)))
                let alpha = cardinal ? 0.75 : (major ? 0.42 : 0.2)
                context.stroke(path, with: .color(Night.frost.opacity(alpha)),
                               style: StrokeStyle(lineWidth: cardinal ? 1.4 : 0.8, lineCap: .round))
            }
        }
        .allowsHitTesting(false)
    }

    private var cardinals: some View {
        let radius = center - 22
        return ZStack {
            Text(T("С", "N")).foregroundStyle(Night.accentText).position(x: center, y: center - radius)
            Text(T("В", "E")).position(x: center + radius, y: center)
            Text(T("Ю", "S")).position(x: center, y: center + radius)
            Text(T("З", "W")).position(x: center - radius, y: center)
        }
        .font(.system(size: 9, weight: .bold, design: .rounded))
        .foregroundStyle(Night.secondary)
        .frame(width: diameter, height: diameter)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func needle(to tip: CGPoint) -> some View {
        let rawX = tip.x - center, rawY = tip.y - center
        let rawLength = hypot(rawX, rawY)
        if rawLength > 12 {
            let ux = rawX / rawLength, uy = rawY / rawLength
            let tip = CGPoint(x: tip.x - ux * 7.5, y: tip.y - uy * 7.5)
            let length = rawLength - 7.5
            let base = CGPoint(x: center, y: center)
            let headLength = min(9, length * 0.45)
            let neck = CGPoint(x: tip.x - ux * headLength, y: tip.y - uy * headLength)
            let shaft = Path { path in
                path.move(to: CGPoint(x: base.x - uy * 1.6, y: base.y + ux * 1.6))
                path.addLine(to: CGPoint(x: neck.x - uy * 1.1, y: neck.y + ux * 1.1))
                path.addLine(to: CGPoint(x: neck.x + uy * 1.1, y: neck.y - ux * 1.1))
                path.addLine(to: CGPoint(x: base.x + uy * 1.6, y: base.y - ux * 1.6))
                path.closeSubpath()
            }
            let head = Path { path in
                path.move(to: tip)
                path.addLine(to: CGPoint(x: neck.x - uy * 4.2, y: neck.y + ux * 4.2))
                path.addLine(to: CGPoint(x: neck.x + uy * 4.2, y: neck.y - ux * 4.2))
                path.closeSubpath()
            }
            let gradient = LinearGradient(colors: [Night.accent.opacity(0.55), Night.accentText, Night.snow],
                                          startPoint: UnitPoint(x: 0.5, y: 0.5),
                                          endPoint: UnitPoint(x: tip.x / diameter, y: tip.y / diameter))
            ZStack {
                shaft.fill(gradient)
                head.fill(Night.snow)
            }
            .shadow(color: Night.accent.opacity(0.95), radius: 4)
            .shadow(color: Night.accentText.opacity(0.5), radius: 9)
            .allowsHitTesting(false)
        }
    }

    private var knobView: some View {
        Circle()
            .fill(RadialGradient(colors: [Night.snow, Night.frost], center: UnitPoint(x: 0.35, y: 0.3),
                                 startRadius: 0, endRadius: 9))
            .overlay(Circle().strokeBorder(Night.accentText, lineWidth: 1.5))
            .frame(width: 13, height: 13)
            .scaleEffect(dragging ? 1.25 : 1)
            .shadow(color: Night.accent.opacity(0.9), radius: dragging ? 8 : 5)
            .animation(Night.press, value: dragging)
            .allowsHitTesting(false)
    }

    /// Человеческое описание ветра для VoiceOver.
    static func describe(_ wind: Point) -> String {
        let strength = hypot(wind.x, wind.y)
        if strength < 0.06 { return T("Штиль", "Calm") }
        return T("\(force(strength)) ветер \(direction(wind).lowercased())", "\(force(strength)) wind \(direction(wind).lowercased())")
    }

    /// Куда дует ветер: «На северо-восток».
    static func direction(_ wind: Point) -> String {
        let angle = atan2(wind.x, -wind.y) * 180 / .pi
        let names = [T("На север", "To the north"), T("На северо-восток", "To the northeast"), T("На восток", "To the east"), T("На юго-восток", "To the southeast"),
                     T("На юг", "To the south"), T("На юго-запад", "To the southwest"), T("На запад", "To the west"), T("На северо-запад", "To the northwest")]
        let index = Int(((angle + 360).truncatingRemainder(dividingBy: 360) + 22.5) / 45) % 8
        return names[index]
    }

    static func force(_ strength: Double) -> String {
        strength > 0.66 ? T("Сильный", "Strong") : (strength > 0.33 ? T("Умеренный", "Moderate") : T("Лёгкий", "Light"))
    }
}
