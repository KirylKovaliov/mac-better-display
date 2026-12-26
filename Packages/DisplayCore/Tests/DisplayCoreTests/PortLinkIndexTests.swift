import Testing

@testable import DisplayCore

/// `DisplayIdentity` shortened for the join tests.
private func identity(vendor: UInt32 = 0x1E6D, product: UInt32, serial: UInt32? = nil,
                      builtin: Bool = false) -> DisplayIdentity {
    DisplayIdentity(vendorID: vendor, productID: product, serialNumber: serial,
                    alphanumericSerial: nil, uuid: nil, isBuiltin: builtin,
                    productName: "Test", manufactureYear: nil, manufactureWeek: nil, portHint: nil)
}

private func link(product: UInt32, serial: UInt32? = nil, present: Bool, vendor: UInt32? = 0x1E6D) -> PortLink {
    PortLink(vendorID: vendor, productID: product, serialNumber: serial, isCablePresent: present)
}

/// A node whose EDID metadata is absent or wiped: HPD is known, the display is not.
private func anonLink(present: Bool) -> PortLink {
    PortLink(isCablePresent: present)
}

struct PortLinkIndexTests {
    @Test func builtinIsAlwaysTrusted() {
        let index = PortLinkIndex([link(product: 1, present: false)])
        #expect(index.cablePresent(for: identity(product: 0x7707, builtin: true)) == nil)
    }

    @Test func noPortsMeansNoOpinion() {
        let index = PortLinkIndex([])
        #expect(index.cablePresent(for: identity(product: 1, serial: 2)) == nil)
        // Even the phantom question stays with CG when the platform exposes nothing.
        #expect(index.cablePresent(for: identity(vendor: 0, product: 0)) == nil)
    }

    @Test func exactEDIDMatchFollowsHPD() {
        let index = PortLinkIndex([link(product: 0x7707, serial: 123456, present: true),
                                   link(product: 0x7706, serial: 654321, present: false)])
        #expect(index.cablePresent(for: identity(product: 0x7707, serial: 123456)) == true)
        #expect(index.cablePresent(for: identity(product: 0x7706, serial: 654321)) == false)
    }

    @Test func unpluggedPortWithoutNodeMeansDisconnected() {
        // A pulled USB-C port removes its node (hardware.md 2026-12-25); the CG ghost
        // of its display must not pass as lit.
        let index = PortLinkIndex([link(product: 0x7707, serial: 123456, present: true)])
        #expect(index.cablePresent(for: identity(product: 0x7706, serial: 654321)) == false)
    }

    @Test func seriallessDisplayOnUniqueModelPortUsesThatPort() {
        let index = PortLinkIndex([link(product: 0x7707, present: true)])
        #expect(index.cablePresent(for: identity(product: 0x7707)) == true)
    }

    @Test func twoSameModelPortsAreAmbiguousWithoutSerial() {
        let index = PortLinkIndex([link(product: 0x7707, serial: 1, present: true),
                                   link(product: 0x7707, serial: 2, present: false)])
        #expect(index.cablePresent(for: identity(product: 0x7707)) == nil)
    }

    @Test func serialMismatchWithSingleModelLinkTrustsThatLink() {
        // EDID serial seen by CG differs from the port metadata (some displays lie
        // mid-negotiation): one candidate port still answers the question.
        let index = PortLinkIndex([link(product: 0x7707, serial: 1, present: false)])
        #expect(index.cablePresent(for: identity(product: 0x7707, serial: 2)) == false)
    }

    @Test func phantomWithoutEDIDIsDisconnected() {
        let index = PortLinkIndex([link(product: 0x7707, serial: 1, present: true)])
        #expect(index.cablePresent(for: identity(vendor: 0, product: 0)) == false)
    }

    // MARK: - Anonymous nodes (HPD without EDID metadata)

    @Test func anonymousDeadNodeStillCountsAsObservablePort() {
        // The storm case: HDMI node survives an unplug with HPD=1 (metadata stale or
        // gone). Ports are observable, so CG must not vouch for ghosts or phantoms.
        let index = PortLinkIndex([anonLink(present: false)])
        #expect(index.cablePresent(for: identity(vendor: 0, product: 0)) == false) // phantom
        #expect(index.cablePresent(for: identity(product: 0x7706, serial: 654321)) == false)
    }

    @Test func anonymousLiveCableIsSomebodysCable() {
        // A node with HPD=2 but no EDID metadata yet (plug in progress) is somebody's
        // display — nothing may be called disconnected while it stands.
        let index = PortLinkIndex([anonLink(present: true)])
        #expect(index.cablePresent(for: identity(vendor: 0, product: 0)) == nil) // maybe the phantom is real
        #expect(index.cablePresent(for: identity(product: 0x7706, serial: 654321)) == nil)
    }

    @Test func matchedPortBeatsAnonymousLiveCable() {
        // My display's own port answers with HPD=1; some other port negotiating must
        // not soften that to «unknown».
        let index = PortLinkIndex([link(product: 0x7707, serial: 1, present: false),
                                   anonLink(present: true)])
        #expect(index.cablePresent(for: identity(product: 0x7707, serial: 1)) == false)
        #expect(index.cablePresent(for: identity(product: 0x7708, serial: 2)) == nil)
    }

    @Test func vendorMustNotConflict() {
        // A same product id under a different vendor is another display; with the
        // vendor known and not matching, no port answers for it.
        let index = PortLinkIndex([link(product: 0x7707, serial: 1, present: true, vendor: 0x610)])
        #expect(index.cablePresent(for: identity(product: 0x7707, serial: 1)) == false)
        #expect(index.cablePresent(for: identity(product: 0x7707)) == false)
    }

    // MARK: - Node parsing

    @Test func pnpVendorID() {
        #expect(IORegistryReader.pnpVendorID("GSM") == 0x1E6D) // LG
        #expect(IORegistryReader.pnpVendorID("APL") == 0x60C)
        #expect(IORegistryReader.pnpVendorID("gsm") == 0x1E6D)
        #expect(IORegistryReader.pnpVendorID(nil) == nil)
        #expect(IORegistryReader.pnpVendorID("") == nil)
        #expect(IORegistryReader.pnpVendorID("L G") == nil)
        #expect(IORegistryReader.pnpVendorID("ABCD") == nil)
    }

    @Test func parsePortLink() throws {
        let properties: [String: Any] = [
            "HPD_State": 2,
            "Metadata": ["ProductID": 30471, "SerialNumber": 123456, "ManufacturerName": "GSM"],
        ]
        let parsed = try #require(IORegistryReader.parsePortLink(properties))
        #expect(parsed.vendorID == 0x1E6D)
        #expect(parsed.productID == 30471)
        #expect(parsed.serialNumber == 123456)
        #expect(parsed.isCablePresent)

        let low: [String: Any] = ["HPD_State": 1, "Metadata": ["ProductID": 1, "SerialNumber": 0]]
        let parsedLow = try #require(IORegistryReader.parsePortLink(low))
        #expect(!parsedLow.isCablePresent)
        #expect(parsedLow.serialNumber == nil) // EDID serial 0 means absent
        #expect(parsedLow.vendorID == nil)

        #expect(IORegistryReader.parsePortLink(["Metadata": ["ProductID": 1]]) == nil)
        // HPD without metadata is still a port — an anonymous one (hardware.md 2026-12-26).
        let anon = try #require(IORegistryReader.parsePortLink(["HPD_State": 2]))
        #expect(anon.productID == nil)
        #expect(anon.vendorID == nil)
        #expect(anon.isCablePresent)
        #expect(IORegistryReader.parsePortLink(["HPD_State": 1])?.isCablePresent == false)
    }
}
