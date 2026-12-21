/// A DDC/CI VCP value: current reading and the maximum the monitor reports.
public struct DDCValue: Sendable, Hashable, Codable {
    public var current: UInt16
    public var max: UInt16

    public init(current: UInt16, max: UInt16) {
        self.current = current
        self.max = max
    }

    public var normalized: Double {
        max == 0 ? 0 : Double(current) / Double(max)
    }
}
