/// DDC/CI transport and protocol errors (DisplayCore never shows these as text;
/// the app maps cases to messages).
public enum DDCError: Error, Equatable {
    case transportUnavailable
    case noService(displayID: UInt32)
    case ioError(code: Int32)
    case shortReply(expected: Int, got: Int)
    /// Any structural surprise: source byte, reply code, checksum.
    case malformedReply
    case wrongVCP(expected: UInt8, got: UInt8)
    /// The monitor answered "VCP code not supported" for this feature.
    case unsupportedFeature(UInt8)
    /// The channel is paused (screens asleep) and refuses to touch the bus.
    case paused
}
