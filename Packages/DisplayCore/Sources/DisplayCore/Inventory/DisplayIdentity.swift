/// Stable display identity for profiles and settings.
///
/// `CGDirectDisplayID` changes after reconnect; this struct survives (docs/reference/data-model.md,
/// «Идентичность дисплея»).
public struct DisplayIdentity: Codable, Hashable, Sendable {
    public var vendorID: UInt32            // CGDisplayVendorNumber
    public var productID: UInt32           // CGDisplayModelNumber
    /// `CGDisplaySerialNumber`, nil when the display reports 0.
    public var serialNumber: UInt32?
    /// IORegistry `ProductAttributes.AlphanumericSerialNumber`.
    public var alphanumericSerial: String?
    /// `CGDisplayCreateUUIDFromDisplayID` (ColorSync), a hint only.
    public var uuid: String?
    public var isBuiltin: Bool
    /// IORegistry `ProductAttributes.ProductName`, empty when unknown.
    /// The app composes the user-visible name from this (core-api.md, «Правило про строки»).
    public var productName: String
    public var manufactureYear: Int?
    public var manufactureWeek: Int?
    /// Framebuffer path (`dispext0`…), only a last-resort matcher criterion.
    public var portHint: String?

    public init(vendorID: UInt32, productID: UInt32, serialNumber: UInt32?, alphanumericSerial: String?,
                uuid: String?, isBuiltin: Bool, productName: String, manufactureYear: Int?,
                manufactureWeek: Int?, portHint: String?) {
        self.vendorID = vendorID
        self.productID = productID
        self.serialNumber = serialNumber
        self.alphanumericSerial = alphanumericSerial
        self.uuid = uuid
        self.isBuiltin = isBuiltin
        self.productName = productName
        self.manufactureYear = manufactureYear
        self.manufactureWeek = manufactureWeek
        self.portHint = portHint
    }

    /// Apple-made panels (the built-in, Studio Display, Pro Display XDR): CG reports
    /// vendor 0x610 for them, and DisplayServices controls their brightness (hardware.md).
    public var isApple: Bool { vendorID == 0x0610 }

    /// Key for dictionaries persisted in UserDefaults (aliases, overrides, hotkeys).
    /// Known limitation: two identical models without serials share a key; only
    /// `DisplayMatcher` (port) tells them apart.
    public var key: String {
        if isBuiltin { return "builtin" }
        let serial = serialNumber.map(String.init) ?? alphanumericSerial ?? "-"
        return "\(vendorID):\(productID):\(serial)"
    }

    // Manual equality/hashing: productName depends on the source and language, portHint
    // changes with the port, uuid and dates are hints — none may split identity
    // (docs/reference/data-model.md).
    public static func == (lhs: DisplayIdentity, rhs: DisplayIdentity) -> Bool {
        lhs.isBuiltin == rhs.isBuiltin && lhs.vendorID == rhs.vendorID && lhs.productID == rhs.productID
            && lhs.serialNumber == rhs.serialNumber && lhs.alphanumericSerial == rhs.alphanumericSerial
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(isBuiltin)
        hasher.combine(vendorID)
        hasher.combine(productID)
        hasher.combine(serialNumber)
        hasher.combine(alphanumericSerial)
    }
}

extension DisplayIdentity {
    /// Builds an identity from raw per-display data. The real data comes from
    /// `CGDisplaySystem`; tests pass a fake (docs/phases/01-inventory-and-spikes.md, test list).
    /// - Parameter serialNumber: `CGDisplaySerialNumber`; 0 means "absent".
    /// - Parameter coreDisplayUUID: `kCGDisplayUUID` / ColorSync UUID string.
    public static func make(vendorID: UInt32, productID: UInt32, serialNumber: UInt32?,
                            coreDisplayUUID: String?, isBuiltin: Bool,
                            framebuffer: FramebufferInfo?, portHint: String?) -> DisplayIdentity {
        let attributes = framebuffer?.productAttributes
        return DisplayIdentity(
            vendorID: vendorID,
            productID: productID,
            serialNumber: (serialNumber == 0) ? nil : serialNumber,
            alphanumericSerial: attributes?.alphanumericSerial,
            uuid: coreDisplayUUID,
            isBuiltin: isBuiltin,
            productName: attributes?.productName ?? "",
            manufactureYear: attributes?.yearOfManufacture,
            manufactureWeek: attributes?.weekOfManufacture,
            portHint: portHint
        )
    }
}
