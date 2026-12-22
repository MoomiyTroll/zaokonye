import AppKit
import SnowCore
import SwiftUI

/// Небольшая стеклянная всплывашка под строкой меню: «снимок готов», «пишу гифку».
@MainActor
final class Toast {
    /// Где стоит иконка приложения в строке меню (координаты экрана). nil — правый верхний угол экрана.
    static var anchor: () -> NSRect? = { nil }

    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private let model = ToastModel()

    func show(symbol: String, title: String, detail: String? = nil, actionTitle: String? = nil,
              action: (() -> Void)? = nil, duration: Double = 2.4) {
        model.symbol = symbol; model.title = title; model.detail = detail
        model.actionTitle = actionTitle; model.progress = nil
        model.action = action.map { action in { [weak self] in action(); self?.hide() } }
        present()
        scheduleHide(after: duration)
    }

    /// Всплывашка с полоской прогресса, висит до `hide()`.
    func showProgress(symbol: String, title: String, seconds: Double) {
        model.symbol = symbol; model.title = title; model.detail = nil
        model.actionTitle = nil; model.action = nil
        model.progress = ToastModel.Progress(start: Date(), seconds: seconds)
        present()
        hideWork?.cancel()
    }

    func hide() {
        hideWork?.cancel(); hideWork = nil
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            panel.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated { if panel.alphaValue == 0 { panel.orderOut(nil) } }
        })
    }

    private func scheduleHide(after seconds: Double) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Пока курсор на всплывашке — не прятать, чтобы успеть нажать «Показать».
                if self.model.hovering { self.scheduleHide(after: 0.8) } else { self.hide() }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func present() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let size = panel.contentView?.fittingSize ?? NSSize(width: 300, height: 56)
        let anchor = Self.anchor()
        var screen: NSScreen = NSScreen.main ?? NSScreen.screens[0]
        if let anchor, let match = NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) { screen = match }
        let visible = screen.visibleFrame
        let centerX: CGFloat = anchor?.midX ?? (visible.maxX - size.width / 2 - 12)
        var x: CGFloat = centerX - size.width / 2
        x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        let y = visible.maxY - size.height - 8
        let fresh = !panel.isVisible || panel.alphaValue < 1
        panel.setFrame(NSRect(x: x, y: y + (fresh ? 6 : 0), width: size.width, height: size.height), display: true)
        if fresh { panel.alphaValue = 0 }
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        }
    }

    private func makePanel() -> NSPanel {
        let panel = ToastPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 56),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Zaokonye Toast"
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false
        let hosting = NSHostingView(rootView: ToastView(model: model))
        hosting.sizingOptions = [.intrinsicContentSize]
        panel.contentView = hosting
        return panel
    }
}

private final class ToastPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class ToastModel: ObservableObject {
    struct Progress { let start: Date; let seconds: Double }
    @Published var symbol = "camera.fill"
    @Published var title = ""
    @Published var detail: String?
    @Published var actionTitle: String?
    @Published var progress: Progress?
    var action: (() -> Void)?
    var hovering = false
}

struct ToastView: View {
    @ObservedObject var model: ToastModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: model.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(model.progress == nil ? AnyShapeStyle(Night.metal) : AnyShapeStyle(Color(hex: 0xFF6B7A)))
                .symbolEffect(.pulse, isActive: model.progress != nil)
                .frame(width: 32, height: 32)
                .background(Circle().fill(Night.accent.opacity(0.28)))
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Night.snow).lineLimit(1)
                if let progress = model.progress {
                    TimelineView(.animation) { timeline in
                        let done = min(1, timeline.date.timeIntervalSince(progress.start) / progress.seconds)
                        HStack(spacing: 8) {
                            Capsule().fill(.white.opacity(0.12))
                                .overlay(alignment: .leading) {
                                    GeometryReader { proxy in
                                        Capsule().fill(LinearGradient(colors: [Night.accentText, Night.snow],
                                                                      startPoint: .leading, endPoint: .trailing))
                                            .frame(width: max(4, proxy.size.width * done))
                                    }
                                }
                                .frame(width: 120, height: 4)
                            Text(T("\(max(0, Int((progress.seconds * (1 - done)).rounded(.up)))) с", "\(max(0, Int((progress.seconds * (1 - done)).rounded(.up)))) s"))
                                .font(.system(size: 10.5, weight: .medium)).monospacedDigit().foregroundStyle(Night.secondary)
                        }
                        .frame(height: 14)
                    }
                } else if let detail = model.detail {
                    Text(detail).font(.system(size: 10.5)).foregroundStyle(Night.secondary).lineLimit(1)
                }
            }
            .fixedSize()
            if let actionTitle = model.actionTitle, let action = model.action {
                Button(action: action) {
                    Text(actionTitle).font(.system(size: 11, weight: .semibold)).foregroundStyle(Night.snow)
                        .padding(.horizontal, 12).frame(height: 26)
                        .glassSurface(Capsule(), tint: Night.accent, interactive: true)
                        .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle())
            }
        }
        .padding(.leading, 10).padding(.trailing, model.actionTitle == nil ? 16 : 10)
        .frame(height: 52)
        .glassSurface(Capsule())
        .background(Capsule().fill(Night.deep.opacity(0.55)))
        .padding(10)   // место под тень
        .environment(\.colorScheme, .dark)
        .onHover { model.hovering = $0 }
        .animation(Night.morph, value: model.title)
    }
}
