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
