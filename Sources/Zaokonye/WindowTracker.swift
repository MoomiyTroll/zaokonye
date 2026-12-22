import AppKit
import SnowCore

struct DesktopSnapshot {
    var windows: [WindowFrame]
    /// The active window: the frontmost application's first window, else the first ordinary
    /// application window in front-to-back order. Its drift thaws.
    var activeWindowID: UInt32? = nil
    /// Windows of the Dock process (no icicles there).
    var dockWindowIDs: Set<UInt32> = []
    var windowCount: Int { windows.count }
}

@MainActor
enum WindowTracker {
    /// Process → what it is. Asking LaunchServices about every window owner on each read cost more than the
    /// read itself. Entries live while the process has windows on screen, so a reused PID is looked up again.
    private static var ownerKinds: [Int32: WindowOwnerKind] = [:]

    static func snapshot() -> DesktopSnapshot {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return DesktopSnapshot(windows: [])
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundleID = Bundle.main.bundleIdentifier ?? "io.github.moomiytroll.zaokonye"
        var seen: Set<Int32> = []
        let candidates = list.compactMap { info -> WindowCandidate? in
            guard let id = info[kCGWindowNumber as String] as? UInt32,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            seen.insert(pid)
            let kind: WindowOwnerKind
            if let cached = ownerKinds[pid] {
                kind = cached
            } else {
                // Owner names may be redacted without Screen Recording access.
                // Process identity remains sufficient to identify the Dock host.
                let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
                if bundleID == ownBundleID {
                    // Diagnostics may run beside the GUI app; its transparent
                    // overlays must not become obstacles in the diagnostic snapshot.
                    kind = .ignoredSystem
                } else if bundleID == "com.apple.dock" || owner == "Dock" {
                    kind = .dock
                } else if ["Window Server", "Wallpaper"].contains(owner) || bundleID == "com.apple.wallpaper.agent" {
                    kind = .ignoredSystem
                } else {
                    kind = .application
                }
                ownerKinds[pid] = kind
            }
            return WindowCandidate(id: id, processID: pid,
                                   rect: Rect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height),
                                   layer: layer, alpha: info[kCGWindowAlpha as String] as? Double ?? 1, owner: kind)
        }
        if ownerKinds.count > seen.count { ownerKinds = ownerKinds.filter { seen.contains($0.key) } }
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let displays = NSScreen.screens.map { screen in
            Rect(x: screen.frame.minX, y: primaryTop - screen.frame.maxY,
                 width: screen.frame.width, height: screen.frame.height)
        }
        let windows = WindowSelection.select(candidates, ownPID: ownPID, displays: displays)
        let selected = Set(windows.map(\.id))
        let ordinary = candidates.filter { $0.owner == .application && $0.layer == 0 && selected.contains($0.id) }
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let active = ordinary.first { $0.processID == frontPID } ?? ordinary.first
        let docks = Set(candidates.filter { $0.owner == .dock }.map(\.id))
        return DesktopSnapshot(windows: windows, activeWindowID: active?.id, dockWindowIDs: docks)
    }

    static func surfaces(for screen: NSScreen, snapshot: DesktopSnapshot) -> [SurfaceGeometry] {
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
        let windows = snapshot.windows.map {
            WindowFrame(id: $0.id, rect: SurfaceResolver.localRect(cgRect: $0.rect, primaryTop: primaryTop,
                        screenLeft: screen.frame.minX, screenTop: screen.frame.maxY))
        }
        return SurfaceResolver.resolve(windows: windows, width: screen.frame.width, height: screen.frame.height)
    }
}
