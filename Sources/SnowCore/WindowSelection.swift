import Foundation

public enum WindowOwnerKind: Sendable {
    case application, dock, ignoredSystem
}

/// WindowServer metadata, without window titles or screen contents.
public struct WindowCandidate: Sendable {
    public var id: UInt32
    public var processID: Int32
    public var rect: Rect
    public var layer: Int
    public var alpha: Double
    public var owner: WindowOwnerKind

    public init(id: UInt32, processID: Int32, rect: Rect, layer: Int = 0,
                alpha: Double = 1, owner: WindowOwnerKind = .application) {
        self.id = id; self.processID = processID; self.rect = rect
        self.layer = layer; self.alpha = alpha; self.owner = owner
    }
}

public enum WindowSelection {
    /// Preserve WindowServer's front-to-back order when selecting physical surfaces.
    public static func select(_ candidates: [WindowCandidate], ownPID: Int32, displays: [Rect]) -> [WindowFrame] {
        candidates.compactMap { candidate in
            guard candidate.processID != ownPID, (0...30).contains(candidate.layer),
                  candidate.rect.width > 40, candidate.rect.height > 32, candidate.alpha > 0.01,
                  candidate.owner != .ignoredSystem else { return nil }
            // Dock also owns a transparent, display-sized host at layer 20. Its
            // reported alpha is 1, so treating its bounds as opaque hides every
            // ordinary window below it. Keep actual, smaller Dock panels.
            if candidate.owner == .dock, displays.contains(where: { display in
                let tolerance = 2.0
                return candidate.rect.x <= display.x + tolerance &&
                    candidate.rect.y <= display.y + tolerance &&
                    candidate.rect.maxX >= display.maxX - tolerance &&
                    candidate.rect.maxY >= display.maxY - tolerance
            }) { return nil }
            return WindowFrame(id: candidate.id, rect: candidate.rect)
        }
    }
}
