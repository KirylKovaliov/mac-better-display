import Testing

@testable import DisplayCore

struct DDCPacketTests {
    @Test func setFeatureRequestBytes() {
        // VCP 0x10 = brightness, value 50. Checksum: 0x6E ^ 0x51 ^ payload.
        #expect(DDCPacket.setFeatureRequest(vcp: 0x10, value: 0x0032)
            == [0x84, 0x03, 0x10, 0x00, 0x32, 0x9A])
    }

    @Test func getFeatureRequestBytes() {
        #expect(DDCPacket.getFeatureRequest(vcp: 0x10) == [0x82, 0x01, 0x10, 0xAC])
    }

    @Test func checksumUsesSourceAndDestinationAddresses() {
        let payload: [UInt8] = [0x82, 0x01, 0x10]
        let expected: UInt8 = 0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x10
        #expect(DDCPacket.requestChecksum(of: payload) == expected)
    }

    // MARK: - Reply parsing

    private func reply(_ bytes: [UInt8]) -> [UInt8] {
        var mutable = bytes
        mutable.append(bytes.reduce(DDCPacket.replyChecksumSourceAddress) { $0 ^ $1 })
        return mutable
    }

    /// `Result` itself is not `Equatable`; compare the extracted case instead.
    private func failure(_ result: Result<DDCPacket.GetReply, DDCError>) -> DDCError? {
        if case .failure(let error) = result { return error }
        return nil
    }

    @Test func parsesSyntheticReply() throws {
        let reply = DDCPacket.syntheticGetReply(vcp: 0x10, max: 100, current: 42)
        let parsed = try DDCPacket.parseGetReply(reply, expectedVCP: 0x10).get()
        #expect(parsed == DDCPacket.GetReply(vcp: 0x10, isMomentary: false, max: 100, current: 42))
    }

    @Test func parsesMomentaryType() throws {
        // 6E 88 02 00 62 01 00 01 00 00 — volume, momentary (type byte 1).
        let parsed = try DDCPacket.parseGetReply(reply([0x6E, 0x88, 0x02, 0x00, 0x62, 0x01,
                                                                  0x00, 0x01, 0x00, 0x00]),
                                                          expectedVCP: 0x62).get()
        #expect(parsed.isMomentary)
        #expect(parsed.max == 1)
        #expect(parsed.current == 0)
    }

    @Test func parsesRealLookingMaxMinValues() throws {
        // LG brightness reply shape: max 0x0064 (100), current 0x002D (45).
        let parsed = try DDCPacket.parseGetReply(reply([0x6E, 0x88, 0x02, 0x00, 0x10, 0x00,
                                                                  0x00, 0x64, 0x00, 0x2D]),
                                                           expectedVCP: 0x10).get()
        #expect(parsed.max == 100)
        #expect(parsed.current == 45)
    }

    @Test func rejectsUnsupportedFeature() {
        // Result byte 0x01: "VCP code not supported".
        let result = DDCPacket.parseGetReply([0x6E, 0x88, 0x02, 0x01, 0xD6, 0x00, 0x00, 0x00,
                                              0x00, 0x00, 0x00], expectedVCP: 0xD6)
        #expect(failure(result) == .unsupportedFeature(0xD6))
    }

    @Test func rejectsWrongVCP() {
        let reply = DDCPacket.syntheticGetReply(vcp: 0x12, max: 100, current: 50)
        #expect(failure(DDCPacket.parseGetReply(reply, expectedVCP: 0x10))
            == .wrongVCP(expected: 0x10, got: 0x12))
    }

    @Test func rejectsShortReply() {
        #expect(failure(DDCPacket.parseGetReply([0x6E, 0x88, 0x02], expectedVCP: 0x10))
            == .shortReply(expected: 11, got: 3))
    }

    @Test("Rejects structurally broken replies")
    func rejectsMalformedReplies() {
        let good = DDCPacket.syntheticGetReply(vcp: 0x10, max: 100, current: 50)
        var wrongSource = good
        wrongSource[0] = 0x6F
        #expect(failure(DDCPacket.parseGetReply(wrongSource, expectedVCP: 0x10)) == .malformedReply)

        var missingFlag = good
        missingFlag[1] = 0x08              // reply flag (0x80 bit) gone
        #expect(failure(DDCPacket.parseGetReply(missingFlag, expectedVCP: 0x10)) == .malformedReply)

        var badLength = good
        badLength[2] = 0x03                // MCCS version/length byte surprise
        #expect(failure(DDCPacket.parseGetReply(badLength, expectedVCP: 0x10)) == .malformedReply)

        var badChecksum = good
        badChecksum[10] ^= 0xFF
        #expect(failure(DDCPacket.parseGetReply(badChecksum, expectedVCP: 0x10)) == .malformedReply)
    }
}
