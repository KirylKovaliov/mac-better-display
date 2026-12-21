import CoreGraphics
import Foundation
import IOKit

/// A `DCPAVServiceProxy` found in IORegistry.
public struct DDCServiceInfo: Sendable, Equatable {
    public var servicePath: String
    /// `Location` property: "External" / "Internal".
    public var location: String?
    /// Port token parsed from the service path (`dispext0` in
    /// `…/dispext0:dcpav-service-epic:0/DCPAVServiceProxy`), nil when unparseable.
    public var portToken: String?

    public init(servicePath: String, location: String?, portToken: String?) {
        self.servicePath = servicePath
        self.location = location
        self.portToken = portToken
    }
}

/// A display–service pair produced by `DDCServiceLocator`.
public struct DDCServiceAssignment: Sendable, Equatable {
    public enum Method: Sendable, Equatable {
        /// Port token in the service path equals the framebuffer node in `IODisplayLocation`.
        case portToken
        /// Fallback: `EDID UUID` vendor/product of the framebuffer (docs/reference/ddc.md).
        case edidUUID
    }

    public var displayID: CGDirectDisplayID
    public var displayLocation: String
    public var service: DDCServiceInfo
    public var method: Method

    public init(displayID: CGDirectDisplayID, displayLocation: String, service: DDCServiceInfo, method: Method) {
        self.displayID = displayID
        self.displayLocation = displayLocation
        self.service = service
        self.method = method
    }
}

/// Finds `DCPAVServiceProxy` services and matches them with displays by
/// `IODisplayLocation` (docs/phases/01-inventory-and-spikes.md, task 1.4).
///
/// Primary key: the framebuffer port token (`dispext0`) that the service embeds in its
/// node name (`dispext0:dcpav-service-epic:0`) and that also starts the framebuffer's
/// registry node. Fallback: framebuffer `EDID UUID` vendor/product. Phase 4 adds the
/// MST/DisplayLink edge cases.
@MainActor
public enum DDCServiceLocator {
    public static func services() -> [DDCServiceInfo] {
        guard let matching = IOServiceMatching("DCPAVServiceProxy") else { return [] }
        var iterator = io_iterator_t()
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }

        var result: [DDCServiceInfo] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var pathBuffer = [CChar](repeating: 0, count: 1024)
            guard IORegistryEntryGetPath(service, kIOServicePlane, &pathBuffer) == KERN_SUCCESS else { continue }
            let path = String(decoding: pathBuffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) },
                              as: UTF8.self)
            var location: String?
            if let property = IORegistryEntryCreateCFProperty(service, "Location" as CFString,
                                                              kCFAllocatorDefault, 0)?.takeRetainedValue() {
                location = property as? String
            }
            result.append(DDCServiceInfo(servicePath: path, location: location,
                                         portToken: servicePortToken(inServicePath: path)))
        }
        return result
    }

    /// Matches every display with an `IODisplayLocation` with an available external service.
    /// Displays/services left unmatched stay out of the result — no DDC beats writing to
    /// the wrong monitor.
    public static func assignments(displayIDs: [CGDirectDisplayID],
                                   coreDisplay: any CoreDisplayReading = CoreDisplayInfoReader(),
                                   registry: any IORegistryReading = IORegistryReader())
        -> [DDCServiceAssignment] {
        let externalServices = services().filter { $0.location != "Internal" }
        var free = Set(externalServices.map(\.servicePath))

        var result: [DDCServiceAssignment] = []
        // First pass: exact port tokens — the strongest signal, assign greedily.
        var pending: [(displayID: CGDirectDisplayID, location: String)] = []
        for id in displayIDs {
            guard let location = coreDisplay.info(for: id)?.displayLocation else { continue }
            let token = displayPortToken(inFramebufferPath: location)
            if let token,
               let service = externalServices.first(where: { $0.portToken == token && free.contains($0.servicePath) }) {
                free.remove(service.servicePath)
                result.append(DDCServiceAssignment(displayID: id, displayLocation: location,
                                                   service: service, method: .portToken))
            } else {
                pending.append((id, location))
            }
        }
        // Second pass: EDID UUID fallback (docs/reference/ddc.md). The service node does
        // not expose the monitor's EDID, so a forced 1:1 pairing is the strongest signal
        // left: exactly one pending display and one free service. The framebuffer's
        // `EDID UUID` vendor id must agree with the display's CG vendor number (sanity
        // check: both derive from the same EDID). On any tie the service stays unassigned.
        if pending.count == 1, free.count == 1, let candidate = pending.first,
           let service = externalServices.first(where: { free.contains($0.servicePath) }),
           let edid = registry.framebufferInfo(for: candidate.location)?.edidUUID
                .flatMap(EDIDUUID.init(parsing:)),
           UInt32(edid.vendorID) == CGDisplayVendorNumber(candidate.displayID) {
            result.append(DDCServiceAssignment(displayID: candidate.displayID, displayLocation: candidate.location,
                                               service: service, method: .edidUUID))
        }
        return result
    }

    /// Opens a transport for the display, or nil when no service is assigned/available.
    public static func transport(for displayID: CGDirectDisplayID,
                                 loader: IOAVServiceLoader = IOAVServiceLoader(),
                                 coreDisplay: any CoreDisplayReading = CoreDisplayInfoReader(),
                                 registry: any IORegistryReading = IORegistryReader()) -> (transport: IOAVServiceTransport, service: DDCServiceInfo)? {
        guard loader.isAvailable else { return nil }
        let match = assignments(displayIDs: [displayID], coreDisplay: coreDisplay, registry: registry)
            .first { $0.displayID == displayID }
        guard let match else { return nil }
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, match.service.servicePath)
        defer { if entry != 0 { IOObjectRelease(entry) } }
        guard entry != 0, let transport = loader.transport(forService: entry) else { return nil }
        return (transport, match.service)
    }

    // MARK: - Path parsing

    /// `…/dispext0:dcpav-service-epic:0/DCPAVServiceProxy` → `dispext0`.
    static func servicePortToken(inServicePath path: String) -> String? {
        for component in path.split(separator: "/") {
            guard let colon = component.firstIndex(of: ":") else { continue }
            let kind = component[component.index(after: colon)...]
            if kind.hasPrefix("dcpav-service") { return String(component[..<colon]) }
        }
        return nil
    }

    /// `IOService:/…/dispext0@B0000000/IOMobileFramebufferShim` → `dispext0`.
    static func displayPortToken(inFramebufferPath path: String) -> String? {
        for component in path.split(separator: "/") where component.hasPrefix("disp") {
            if let at = component.firstIndex(of: "@") { return String(component[..<at]) }
            return String(component)
        }
        return nil
    }
}
