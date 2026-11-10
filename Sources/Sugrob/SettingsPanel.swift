import AppKit
import SwiftUI

/// Drives the open/close animation of the settings card.
@MainActor
final class SettingsPanelState: ObservableObject {
    @Published var presented = false
}

/// The settings panel under the menu-bar snowflake: a borderless transparent window that never resizes,
/// with a glass card inside. The card springs open from the icon, grows and shrinks smoothly with
/// «Ещё настройки», and fades away on close. Clicks on the transparent part of the window pass through.
@MainActor
final class SettingsPanelController {
    private let state = SettingsPanelState()
    private let panel: SettingsWindow
    private var outsideMonitor: Any?
    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var hideWork: DispatchWorkItem?
    private(set) var isShown = false

    /// Room around the card for its shadow.
    static let margin: CGFloat = 24

    init(store: SettingsStore, context: MetalContext?) {
        panel = SettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false                       // SwiftUI draws a soft shadow that follows the card
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        let root = SettingsPanelRoot(state: state, store: store, context: context)
        let host = NSHostingView(rootView: root)
        host.wantsLayer = true
        host.layer?.backgroundColor = .clear
        panel.contentView = host
    }

    func toggle(anchor: NSRect) { isShown ? close() : show(anchor: anchor) }

    /// `anchor` is the status-bar button in screen coordinates.
    func show(anchor: NSRect) {
        hideWork?.cancel(); hideWork = nil
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: anchor.midX, y: anchor.midY)) } ?? NSScreen.main
        guard let screen else { return }
        let visible = screen.visibleFrame
        let width = Night.panelWidth + Self.margin * 2
        let height = min(visible.height - 4, SettingsPanelRoot.maxCardHeight(for: screen) + Self.margin * 2)
        var x = anchor.midX - width / 2
        x = min(max(x, visible.minX + 4), visible.maxX - width - 4)
        let top = min(anchor.minY - 2, visible.maxY) + Self.margin   // card top sits just under the icon
        panel.setFrame(NSRect(x: x, y: top - height, width: width, height: height), display: false)
        panel.alphaValue = 1
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        isShown = true
        // Let the window appear with the card collapsed, then spring it open.
        DispatchQueue.main.async { [state] in
            withAnimation(.spring(response: 0.34, dampingFraction: 0.8)) { state.presented = true }
        }
        installMonitors()
    }

    func close() {
        guard isShown else { return }
        isShown = false
        removeMonitors()
        withAnimation(.easeIn(duration: 0.16)) { state.presented = false }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isShown else { return }
            self.panel.orderOut(nil)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    var window: NSWindow { panel }

    private func installMonitors() {
        removeMonitors()
        // A click anywhere outside our windows (other apps, desktop) closes the panel.
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {   // Esc
                MainActor.assumeIsolated { self?.close() }
                return nil
            }
            return event
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    private func removeMonitors() {
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        outsideMonitor = nil; keyMonitor = nil; resignObserver = nil
    }
}

/// Key-capable borderless panel (the city field needs typing).
private final class SettingsWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The card with its open/close motion: grows from the top centre (the icon), fades, lifts slightly.
struct SettingsPanelRoot: View {
    @ObservedObject var state: SettingsPanelState
    @ObservedObject var store: SettingsStore
    let context: MetalContext?

    static func maxCardHeight(for screen: NSScreen) -> CGFloat {
        max(420, screen.visibleFrame.height - 60)
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsView(store: store, context: context)
                // Frosted, dense night backing: whatever is behind the window blurs away and the
                // glass controls read as glass, not as see-through text.
                .background {
                    ZStack {
                        Rectangle().fill(.ultraThickMaterial)
                        LinearGradient(colors: [Night.deep.opacity(0.92), Night.dusk.opacity(0.9)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.06)],
                                                     startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
                )
                .shadow(color: .black.opacity(state.presented ? 0.45 : 0), radius: 18, y: 10)
                .scaleEffect(state.presented ? 1 : 0.92, anchor: .top)
                .offset(y: state.presented ? 0 : -10)
                .opacity(state.presented ? 1 : 0)
            Spacer(minLength: 0)
        }
        .padding(SettingsPanelController.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
