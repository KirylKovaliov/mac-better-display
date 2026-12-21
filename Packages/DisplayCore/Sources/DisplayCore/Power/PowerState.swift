/// Display power state as the app sees it (docs/reference/core-api.md, «Питание»).
public enum PowerState: String, Codable, Sendable {
    case on
    /// Disabled via `CGSConfigureDisplayEnabled`.
    case offSkyLight
    /// Fallback path: mirror of another display + brightness 0; active for the system.
    case offMirrorDim
}

/// Where the Mac gets its power.
public enum PowerSource: String, Codable, Sendable {
    case ac
    case battery
    case ups
}
