import Foundation
import IOKit

/// Product data read from the framebuffer's `DisplayAttributes.ProductAttributes`
/// (docs/reference/hardware.md, «IORegistry»).
public struct FramebufferInfo: Sendable, Equatable {
    public struct ProductAttributes: Sendable, Equatable {
        public var alphanumericSerial: String?
        public var productName: String?
        public var yearOfManufacture: Int?
        public var weekOfManufacture: Int?

        public init(alphanumericSerial: String? = nil, productName: String? = nil,
                    yearOfManufacture: Int? = nil, weekOfManufacture: Int? = nil) {
            self.alphanumericSerial = alphanumericSerial
            self.productName = productName
            self.yearOfManufacture = yearOfManufacture
            self.weekOfManufacture = weekOfManufacture
        }
    }

    public var productAttributes: ProductAttributes?
    /// Top-level `EDID UUID` property of the framebuffer node (external displays only).
    public var edidUUID: String?

    public init(productAttributes: ProductAttributes? = nil, edidUUID: String? = nil) {
        self.productAttributes = productAttributes
        self.edidUUID = edidUUID
    }
}

/// Reads IORegistry: framebuffer product attributes by `IODisplayLocation` path,
/// clamshell state, power source. A protocol so `DisplayInventory` tests can fake it.
public protocol IORegistryReading: Sendable {
    /// - Parameter location: `IODisplayLocation` from CoreDisplay, e.g.
    ///   `IOService:/AppleARMPE/.../dispext0@B0000000/IOMobileFramebufferShim`.
    func framebufferInfo(for location: String) -> FramebufferInfo?
    /// `AppleClamshellState` of `IOPMrootDomain`; nil on machines without a lid.
    func clamshellClosed() -> Bool?
    func powerSource() -> PowerSource?
    /// Hot-plug state of every video port (`IOPortTransportStateDisplayPort` nodes).
    /// Empty when the platform does not expose them — `PortLinkIndex` then trusts CG.
    func portLinks() -> [PortLink]
}

extension IORegistryReading {
    /// Platforms (and test fakes) without port hot-plug data.
    public func portLinks() -> [PortLink] { [] }
}

public struct IORegistryReader: IORegistryReading {
    public init() {}

    public func framebufferInfo(for location: String) -> FramebufferInfo? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, location)
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        guard let properties = properties(of: entry) else { return nil }

        var info = FramebufferInfo()
        if let displayAttributes = properties["DisplayAttributes"] as? [String: Any],
           let product = displayAttributes["ProductAttributes"] as? [String: Any] {
            info.productAttributes = FramebufferInfo.ProductAttributes(
                alphanumericSerial: nonEmpty(product["AlphanumericSerialNumber"] as? String),
                productName: product["ProductName"] as? String,
                yearOfManufacture: (product["YearOfManufacture"] as? NSNumber)?.intValue,
                weekOfManufacture: (product["WeekOfManufacture"] as? NSNumber)?.intValue
            )
        }
        // Top-level on the framebuffer shim; DisplayHints also carries it on some nodes.
        info.edidUUID = properties["EDID UUID"] as? String
            ?? (properties["DisplayHints"] as? [String: Any])?["EDID UUID"] as? String
        return info
    }

    public func portLinks() -> [PortLink] {
        guard let matching = IOServiceMatching("IOPortTransportStateDisplayPort") else { return [] }
        var iterator = io_iterator_t()
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }

        var links: [PortLink] = []
        while true {
            // A fresh constant per iteration: `defer` closes over the variable, so a
            // reused `var` would release the *next* entry instead of the current one.
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            if let properties = properties(of: service), let link = Self.parsePortLink(properties) {
                links.append(link)
            }
        }
        return links
    }

    /// One node: `HPD_State` (2 = High = cable present) plus, when the node carries it,
    /// the EDID metadata of the display last detected on it (`ProductID`, `SerialNumber`,
    /// `ManufacturerName`). A node without metadata stays an *anonymous* link: HPD is the
    /// signal we need, the EDID only helps to attribute it (hardware.md, 2026-12-26).
    static func parsePortLink(_ properties: [String: Any]) -> PortLink? {
        guard let state = properties["HPD_State"] as? NSNumber else { return nil }
        let metadata = properties["Metadata"] as? [String: Any]
        let productID = (metadata?["ProductID"] as? NSNumber)?.uint32Value
        let serial = (metadata?["SerialNumber"] as? NSNumber)?.uint32Value
        return PortLink(vendorID: productID == nil ? nil : pnpVendorID(metadata?["ManufacturerName"] as? String),
                        productID: productID,
                        serialNumber: (serial == 0 || serial == nil) ? nil : serial,
                        isCablePresent: state.intValue == 2)
    }

    /// PNP vendor id packed from 1–3 uppercase letters the way CoreGraphics reports it
    /// ("GSM" → 0x1E6D = `CGDisplayVendorNumber` of LG); nil for anything else.
    static func pnpVendorID(_ manufacturer: String?) -> UInt32? {
        guard let manufacturer, !manufacturer.isEmpty, manufacturer.count <= 3 else { return nil }
        var value: UInt32 = 0
        for character in manufacturer.uppercased() {
            guard let letter = character.asciiValue, letter >= 0x40, letter <= 0x60 else { return nil }
            value <<= 5
            value |= UInt32(letter - 0x40)
        }
        return value
    }

    public func clamshellClosed() -> Bool? {
        rootDomainProperty("AppleClamshellState") as? Bool
    }

    public func powerSource() -> PowerSource? {
        if rootDomainProperty("UPSInstalled") as? Bool == true { return .ups }
        guard let onAC = rootDomainProperty("ExternalConnected") as? Bool else { return nil }
        return onAC ? .ac : .battery
    }

    // MARK: - IOKit helpers

    private func properties(of entry: io_registry_entry_t) -> [String: Any]? {
        var dictionary: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &dictionary, kCFAllocatorDefault, 0) == KERN_SUCCESS
        else { return nil }
        return dictionary?.takeRetainedValue() as? [String: Any]
    }

    private func rootDomainProperty(_ name: String) -> Any? {
        guard let matching = IOServiceMatching("IOPMrootDomain") else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let property = IORegistryEntryCreateCFProperty(service, name as CFString,
                                                             kCFAllocatorDefault, 0) else { return nil }
        return property.takeRetainedValue()
    }
}

private func nonEmpty(_ value: String?) -> String? {
    guard let value, !value.isEmpty else { return nil }
    return value
}
