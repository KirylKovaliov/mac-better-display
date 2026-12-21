import Foundation

/// DDC/CI packet building and reply parsing (docs/reference/ddc.md, «Пакеты»).
/// Pure functions; the real LG replies become test fixtures after the phase-1 spike.
public enum DDCPacket {
    /// I2C address of the monitor's DDC/CI slave.
    public static let monitorChipAddress: UInt8 = 0x37
    /// First byte on the wire: the host (source) address.
    public static let hostSourceAddress: UInt8 = 0x51
    /// Destination address mixed into the request checksum.
    public static let monitorSourceAddress: UInt8 = 0x6E
    /// Reply checksums mix the monitor's source address `0x50` (ddc.md reply table).
    public static let replyChecksumSourceAddress: UInt8 = 0x50

    /// `checksum = 0x6E ^ 0x51 ^ payload[0] ^ … ^ payload[n-1]`.
    public static func requestChecksum(of payload: [UInt8], offset: UInt8 = hostSourceAddress) -> UInt8 {
        payload.reduce(offset ^ monitorSourceAddress) { $0 ^ $1 }
    }

    /// Set VCP Feature: `[0x84, 0x03, vcp, high, low, checksum]` — 6 bytes.
    public static func setFeatureRequest(vcp: UInt8, value: UInt16, offset: UInt8 = hostSourceAddress) -> [UInt8] {
        let payload: [UInt8] = [0x84, 0x03, vcp, UInt8(value >> 8), UInt8(value & 0xFF)]
        return payload + [requestChecksum(of: payload, offset: offset)]
    }

    /// Get VCP Feature: `[0x82, 0x01, vcp, checksum]` — 4 bytes.
    public static func getFeatureRequest(vcp: UInt8, offset: UInt8 = hostSourceAddress) -> [UInt8] {
        let payload: [UInt8] = [0x82, 0x01, vcp]
        return payload + [requestChecksum(of: payload, offset: offset)]
    }

    // MARK: - Reply

    public struct GetReply: Sendable, Equatable {
        public var vcp: UInt8
        /// Byte 5: 0 — set parameter (read/write), 1 — momentary (write-only button).
        public var isMomentary: Bool
        public var max: UInt16
        public var current: UInt16

        public init(vcp: UInt8, isMomentary: Bool, max: UInt16, current: UInt16) {
            self.vcp = vcp
            self.isMomentary = isMomentary
            self.max = max
            self.current = current
        }
    }

    /// Parses the 11-byte Get VCP Feature reply described in `ddc.md`:
    /// `6E 88 02 result vcp type maxHi maxLo curHi curLo checksum`.
    public static func parseGetReply(_ reply: [UInt8], expectedVCP: UInt8) -> Result<GetReply, DDCError> {
        guard reply.count >= 11 else {
            return .failure(.shortReply(expected: 11, got: reply.count))
        }
        guard reply[0] == monitorSourceAddress, reply[1] & 0x80 != 0, reply[2] == 0x02 else {
            return .failure(.malformedReply)
        }
        switch reply[3] {
        case 0x00: break                    // OK
        case 0x01: return .failure(.unsupportedFeature(expectedVCP))
        default: return .failure(.malformedReply)
        }
        guard reply[4] == expectedVCP else {
            return .failure(.wrongVCP(expected: expectedVCP, got: reply[4]))
        }
        let checksum = reply[0...9].reduce(replyChecksumSourceAddress) { $0 ^ $1 }
        guard reply[10] == checksum else { return .failure(.malformedReply) }
        return .success(GetReply(
            vcp: reply[4],
            isMomentary: reply[5] == 1,
            max: (UInt16(reply[6]) << 8) | UInt16(reply[7]),
            current: (UInt16(reply[8]) << 8) | UInt16(reply[9])
        ))
    }

    /// A syntactically valid reply for `vcp` carrying `current`/`max`; test helper so
    /// fakes and fixtures never hand-roll bytes.
    public static func syntheticGetReply(vcp: UInt8, max: UInt16, current: UInt16) -> [UInt8] {
        var reply: [UInt8] = [monitorSourceAddress, 0x88, 0x02, 0x00, vcp, 0x00,
                              UInt8(max >> 8), UInt8(max & 0xFF),
                              UInt8(current >> 8), UInt8(current & 0xFF)]
        reply.append(reply[0...9].reduce(replyChecksumSourceAddress) { $0 ^ $1 })
        return reply
    }
}
