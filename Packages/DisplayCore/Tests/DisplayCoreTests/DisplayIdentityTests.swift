import Testing

@testable import DisplayCore

struct DisplayIdentityTests {
    private func framebuffer(productName: String?, serial: String? = nil) -> FramebufferInfo {
        FramebufferInfo(productAttributes: .init(alphanumericSerial: serial,
                                                 productName: productName,
                                                 yearOfManufacture: 2020,
                                                 weekOfManufacture: 11))
    }

    @Test func makeMapsRawDataAndTreatsZeroSerialAsAbsent() {
        let identity = DisplayIdentity.make(vendorID: 0x1E6D, productID: 0x7707, serialNumber: 0,
                                            coreDisplayUUID: "A87BD1C5", isBuiltin: false,
                                            framebuffer: framebuffer(productName: "LG HDR 4K",
                                                                     serial: "FAKESERIAL0001"),
                                            portHint: "IOService:/…/dispext0@B0000000/IOMobileFramebufferShim")
        #expect(identity.serialNumber == nil)
        #expect(identity.alphanumericSerial == "FAKESERIAL0001")
        #expect(identity.productName == "LG HDR 4K")
        #expect(identity.manufactureYear == 2020)
        #expect(identity.uuid == "A87BD1C5")
    }

    @Test func makeWithoutFramebufferLeavesNameEmpty() {
        let identity = DisplayIdentity.make(vendorID: 1, productID: 2, serialNumber: 5,
                                            coreDisplayUUID: nil, isBuiltin: false,
                                            framebuffer: nil, portHint: nil)
        #expect(identity.productName.isEmpty)
        #expect(identity.serialNumber == 5)
    }

    @Test func keysSeparateModelsAndBuiltins() {
        let first = DisplayIdentity.make(vendorID: 0x1E6D, productID: 0x7707, serialNumber: 111111,
                                         coreDisplayUUID: nil, isBuiltin: false, framebuffer: nil, portHint: nil)
        let second = DisplayIdentity.make(vendorID: 0x1E6D, productID: 0x7706, serialNumber: 222222,
                                          coreDisplayUUID: nil, isBuiltin: false, framebuffer: nil, portHint: nil)
        #expect(first.key == "7789:30471:111111")
        #expect(first.key != second.key)

        let builtin = DisplayIdentity.make(vendorID: 0x610, productID: 0xA05F, serialNumber: 0,
                                           coreDisplayUUID: nil, isBuiltin: true, framebuffer: nil, portHint: nil)
        #expect(builtin.key == "builtin")
    }

    @Test func keyFallsBackToAlphanumericSerialThenDash() {
        let alphanumeric = DisplayIdentity.make(vendorID: 1, productID: 2, serialNumber: 0,
                                                coreDisplayUUID: nil, isBuiltin: false,
                                                framebuffer: framebuffer(productName: nil, serial: "ABCDEFG"),
                                                portHint: nil)
        #expect(alphanumeric.key == "1:2:ABCDEFG")

        let none = DisplayIdentity.make(vendorID: 1, productID: 2, serialNumber: 0,
                                        coreDisplayUUID: nil, isBuiltin: false, framebuffer: nil, portHint: nil)
        #expect(none.key == "1:2:-")
    }

    @Test func equalityIgnoresVolatileFields() {
        let base = DisplayIdentity.make(vendorID: 0x1E6D, productID: 0x7707, serialNumber: 111111,
                                        coreDisplayUUID: "uuid-old", isBuiltin: false,
                                        framebuffer: framebuffer(productName: "LG HDR 4K"),
                                        portHint: "…/dispext0@B0000000/…")
        var reconnected = base
        reconnected.uuid = "uuid-new"          // ColorSync UUID may change after replug
        reconnected.productName = "LG HDR 4K "  // localized/source difference
        reconnected.portHint = "…/dispext1@90000000/…"
        #expect(reconnected == base)

        var differentModel = base
        differentModel.productID += 1
        #expect(differentModel != base)
    }

    @Test func hashIsStableAcrossVolatileFields() {
        var a = DisplayIdentity.make(vendorID: 1, productID: 2, serialNumber: 7, coreDisplayUUID: "u1",
                                     isBuiltin: false, framebuffer: nil, portHint: "p1")
        let b = DisplayIdentity.make(vendorID: 1, productID: 2, serialNumber: 7, coreDisplayUUID: "u2",
                                     isBuiltin: false, framebuffer: nil, portHint: "p2")
        #expect(Set([a, b]).count == 1)
        a.serialNumber = 8
        #expect(Set([a, b]).count == 2)
    }
}
