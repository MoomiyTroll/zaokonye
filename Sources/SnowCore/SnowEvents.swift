import Foundation

/// Things that happened in the world this frame. The app drains them for sounds
/// and other reactions; the physics never depends on whether anyone listens.
public enum SnowEvent: Sendable, Equatable {
    /// A chunk of drift landed. `size` is the chunk area in square points.
    case chunkLanded(at: Point, size: Double)
    /// A window was shaken and its drift broke off.
    case driftShaken(at: Point)
    /// An icicle was clicked or knocked loose.
    case icicleBroke(at: Point)
    /// A falling icicle hit a surface and shattered.
    case icicleShattered(at: Point)
    /// A thrown snowball hit a window face or the ground.
    case snowballSplat(at: Point)
    /// The living snowman jumped (ordinary hop or climbing jump).
    case snowmanJumped(at: Point)
    /// The snowman hit something hard and broke into pieces.
    case snowmanShattered(at: Point)
    /// The pieces rolled back together and the snowman stands again.
    case snowmanAssembled(at: Point)
    /// The shovel or mitten scraped a noticeable amount of snow.
    case scraped(at: Point, amount: Double)
}

extension SnowWorld {
    func emit(_ event: SnowEvent) {
        if pendingEvents.count < 64 { pendingEvents.append(event) }
    }

    /// Returns and forgets everything that happened since the previous call.
    public func drainEvents() -> [SnowEvent] {
        defer { pendingEvents.removeAll(keepingCapacity: true) }
        return pendingEvents
    }
}
