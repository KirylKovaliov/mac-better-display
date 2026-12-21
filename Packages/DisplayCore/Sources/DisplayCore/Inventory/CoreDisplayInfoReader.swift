import CoreGraphics
import Foundation

/// Per-display data from `CoreDisplay_DisplayCreateInfoDictionary`
/// (docs/reference/private-apis.md, «CoreDisplay: словарь информации о дисплее»).
public struct CoreDisplayInfo: Sendable, Equatable {
    /// `IODisplayLocation`: framebuffer path in IORegistry — the primary key for
    /// matching DDC services and framebuffer attributes.
    public var displayLocation: String?
    /// `kCGDisplayUUID` (same UUID ColorSync reports).
    public var uuid: String?
    /// `kDisplayTransportType`: 0 internal, 1 and 3 seen on the dev machine (hardware.md).
    public var transportType: UInt32?

    public init(displayLocation: String? = nil, uuid: String? = nil, transportType: UInt32? = nil) {
        self.displayLocation = displayLocation
        self.uuid = uuid
        self.transportType = transportType
    }
}

public protocol CoreDisplayReading: Sendable {
    func info(for displayID: CGDirectDisplayID) -> CoreDisplayInfo?
}

/// Production reader. When the symbol is missing, identity falls back to CoreGraphics
/// only and `portHint` stays empty (docs/phases/01-inventory-and-spikes.md, task 1.1).
public struct CoreDisplayInfoReader: CoreDisplayReading {
    private typealias CreateInfoFn = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?
    private let createInfo: CreateInfoFn?

    public init(resolver: SymbolResolver = DlsymResolver()) {
        createInfo = resolver.load("CoreDisplay_DisplayCreateInfoDictionary", from: .coreDisplay,
                                   as: CreateInfoFn.self)
    }

    public var isAvailable: Bool { createInfo != nil }

    public func info(for displayID: CGDirectDisplayID) -> CoreDisplayInfo? {
        guard let createInfo,
              let dictionary = createInfo(displayID)?.takeRetainedValue() as? [String: Any] else { return nil }
        return CoreDisplayInfo(
            displayLocation: dictionary["IODisplayLocation"] as? String,
            uuid: dictionary["kCGDisplayUUID"] as? String,
            transportType: (dictionary["kDisplayTransportType"] as? NSNumber)?.uint32Value
        )
    }
}
