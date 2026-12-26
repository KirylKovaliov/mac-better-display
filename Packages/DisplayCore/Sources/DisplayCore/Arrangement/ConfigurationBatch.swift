import CoreGraphics

/// One «mirror this display onto that one» pair inside a batch.
public struct MirrorPair: Sendable, Equatable, Hashable {
    public var display: CGDirectDisplayID
    public var source: CGDirectDisplayID

    public init(display: CGDirectDisplayID, source: CGDirectDisplayID) {
        self.display = display
        self.source = source
    }
}

/// One CG transaction's worth of configuration (docs/reference/core-api.md, «Applying
/// configuration»): mirrors first (remove, then assign), then modes, then coordinates.
public struct ConfigurationBatch: Sendable, Equatable {
    public var unmirror: [CGDirectDisplayID]
    public var mirror: [MirrorPair]
    public var modes: [CGDirectDisplayID: ModeSpec]
    public var origins: [CGDirectDisplayID: Point]

    public init(unmirror: [CGDirectDisplayID] = [],
                mirror: [MirrorPair] = [],
                modes: [CGDirectDisplayID: ModeSpec] = [:],
                origins: [CGDirectDisplayID: Point] = [:]) {
        self.unmirror = unmirror
        self.mirror = mirror
        self.modes = modes
        self.origins = origins
    }

    public var isEmpty: Bool {
        unmirror.isEmpty && mirror.isEmpty && modes.isEmpty && origins.isEmpty
    }

    /// Adds everything from `other` that is not present yet (used to commit the
    /// session-scoped configuration permanently after «Keep»).
    public mutating func merge(_ other: ConfigurationBatch) {
        unmirror.append(contentsOf: other.unmirror.filter { !unmirror.contains($0) })
        mirror.append(contentsOf: other.mirror.filter { !mirror.contains($0) })
        for (id, spec) in other.modes where modes[id] == nil { modes[id] = spec }
        for (id, origin) in other.origins where origins[id] == nil { origins[id] = origin }
    }
}
