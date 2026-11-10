import Foundation

public struct Point: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(_ x: Double = 0, _ y: Double = 0) { self.x = x; self.y = y }
    public func distance(to p: Point) -> Double { hypot(x - p.x, y - p.y) }
}

public struct Rect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public func contains(_ p: Point) -> Bool {
        p.x >= x && p.x < maxX && p.y >= y && p.y < maxY
    }
}

public struct WindowFrame: Sendable {
    public var id: UInt32
    public var rect: Rect
    public init(id: UInt32, rect: Rect) { self.id = id; self.rect = rect }
}

public struct SurfaceGeometry: Equatable, Sendable {
    public var id: UInt32
    public var x: Double
    public var y: Double
    public var width: Double
    public var exposed: [Bool]
    /// Height of the window below its top edge (0 when unknown). Used for decals and drops on the window face.
    public var height: Double
    /// Front-to-back stacking index from WindowServer; the ground is `Int.max`.
    public var order: Int
    public static let spacing = 4.0
    /// macOS 26 window corner radius in points. Drifts, icicles and drops respect it.
    public static let cornerRadius = 18.0
    public init(id: UInt32, x: Double, y: Double, width: Double, exposed: [Bool]? = nil,
                height: Double = 0, order: Int = 0) {
        self.id = id; self.x = x; self.y = y; self.width = width
        self.exposed = exposed ?? Array(repeating: true, count: max(2, Int(ceil(width / Self.spacing)) + 1))
        self.height = height; self.order = order
    }
    /// Window face rectangle, when the height is known.
    public func faceContains(_ p: Point) -> Bool {
        height > 0 && p.x >= x && p.x <= x + width && p.y >= y && p.y <= y + height
    }
    public var binCount: Int { exposed.count }
    public func bin(at x: Double) -> Int? {
        guard x >= self.x, x <= self.x + width else { return nil }
        return min(binCount - 1, max(0, Int((x - self.x) / Self.spacing)))
    }
}

public enum SurfaceResolver {
    /// Windows must be ordered front to back, as returned by WindowServer.
    public static func resolve(windows: [WindowFrame], width: Double, height: Double) -> [SurfaceGeometry] {
        var surfaces: [SurfaceGeometry] = []
        var occluders: [Rect] = []
        for (order, window) in windows.enumerated() {
            let r = window.rect
            guard r.maxX > 0, r.x < width, r.maxY > 0, r.y < height else { continue }
            if r.y > 18, r.y < height - 8, r.width > 40 {
                // Keep the original x/width so snow stays attached while a window moves offscreen.
                var s = SurfaceGeometry(id: window.id, x: r.x, y: r.y, width: r.width, height: r.height, order: order)
                for i in s.exposed.indices {
                    let p = Point(r.x + Double(i) * SurfaceGeometry.spacing, r.y - 0.5)
                    s.exposed[i] = p.x >= 0 && p.x <= width && !occluders.contains { $0.contains(p) }
                }
                if s.exposed.contains(true) { surfaces.append(s) }
            }
            occluders.append(r)
        }
        var ground = SurfaceGeometry(id: 0, x: 0, y: height - 2, width: width, height: 2, order: Int.max)
        for i in ground.exposed.indices {
            let p = Point(Double(i) * SurfaceGeometry.spacing, height - 2.5)
            ground.exposed[i] = !occluders.contains { $0.contains(p) }
        }
        surfaces.append(ground)
        return surfaces.sorted { $0.y < $1.y }
    }

    /// CG uses the primary display's top-left origin; AppKit uses bottom-left origins.
    public static func localRect(cgRect: Rect, primaryTop: Double, screenLeft: Double, screenTop: Double) -> Rect {
        Rect(x: cgRect.x - screenLeft, y: screenTop - primaryTop + cgRect.y,
             width: cgRect.width, height: cgRect.height)
    }
}
