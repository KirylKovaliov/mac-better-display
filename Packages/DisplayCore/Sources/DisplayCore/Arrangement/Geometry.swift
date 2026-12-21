import Foundation

/// CG-coordinate point in points. Not `CGPoint`: its `Codable` encodes `[x, y]`
/// instead of an object (docs/reference/core-api.md, «Геометрия»).
public struct Point: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Size in points. Not `CGSize`: same reason as `Point`.
public struct Size: Codable, Hashable, Sendable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}
