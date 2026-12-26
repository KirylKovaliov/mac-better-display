import Foundation

/// One video port's hot-plug state, read from its `IOPortTransportStateDisplayPort`
/// node in IORegistry (hardware.md, «Verified in phase 3»): `HPD_State == 2` is the
/// electrical presence of the cable — the only signal that does not lie during CG
/// cable storms, when CoreGraphics keeps unplugged displays online+active and even
/// invents a headless phantom display.
public struct PortLink: Sendable, Equatable {
    /// PNP-packed vendor from the node's EDID metadata (`ManufacturerName`), nil when
    /// the node does not say.
    public var vendorID: UInt32?
    /// EDID `ProductID` of the display last detected on the port; nil for an *anonymous*
    /// node — the EDID metadata can lag behind HPD (recreated on plug, wiped or stale
    /// after unplug), while the node and its HPD state are the point of this read.
    public var productID: UInt32?
    /// EDID serial of that display, nil when the node has none or it reads 0.
    public var serialNumber: UInt32?
    /// `HPD_State == 2` (High): the cable is electrically present right now.
    public var isCablePresent: Bool

    public init(vendorID: UInt32? = nil, productID: UInt32? = nil, serialNumber: UInt32? = nil,
                isCablePresent: Bool) {
        self.vendorID = vendorID
        self.productID = productID
        self.serialNumber = serialNumber
        self.isCablePresent = isCablePresent
    }
}

/// Maps display identities to port links and answers «is the cable of this display
/// present?» as `DisplayState.cablePresent`. Pure logic; the IOKit read lives behind
/// `IORegistryReading.portLinks()`.
///
/// Rules (hardware.md 2026-12-25, the two storms):
/// - built-in panels have no HPD node and cannot be unplugged → nil (trust CG);
/// - exact EDID match (vendor, product, serial) → the port's HPD state;
/// - same model on exactly one port → that port's state (serialless displays);
/// - ports observable but no node carries this EDID → disconnected: an unplugged
///   USB-C port removes its node entirely, its display then lingers in CG as a ghost;
/// - no port nodes at all (platform without the class) → nil, feature off — CG flags
///   are the only evidence;
/// - an "external display" without any EDID is WindowServer's headless fallback
///   (created when nothing is connected, shows nothing) → disconnected.
public struct PortLinkIndex: Sendable, Equatable {
    public let links: [PortLink]

    public init(_ links: [PortLink]) {
        self.links = links
    }

    public func cablePresent(for identity: DisplayIdentity) -> Bool? {
        if identity.isBuiltin { return nil }
        guard !links.isEmpty else { return nil }
        // An anonymous node (no EDID metadata yet) with a live cable could be this very
        // display — the EDID read lags HPD by a moment on plug; guessing «absent» then
        // would be worse than trusting CG until the metadata arrives.
        let anonymousLiveCable = links.contains { $0.productID == nil && $0.isCablePresent }
        let hasEDID = identity.vendorID != 0 || identity.productID != 0 || identity.serialNumber != nil
        if !hasEDID { return anonymousLiveCable ? nil : false } // headless phantom, not a panel
        if let serial = identity.serialNumber,
           let exact = links.first(where: { link in
               link.productID != nil && link.productID == identity.productID
                   && link.serialNumber == serial && vendorMatches(link, identity)
           }) {
            return exact.isCablePresent
        }
        let sameModel = links.filter { link in
            link.productID != nil && link.productID == identity.productID && vendorMatches(link, identity)
        }
        if sameModel.count == 1 { return sameModel[0].isCablePresent }
        if sameModel.count > 1 { return nil }
        // No node carries this EDID: the unplugged display's USB-C node is gone and the
        // HDMI one reads HPD=1 — disconnected. An anonymous live cable is the exception.
        return anonymousLiveCable ? nil : false
    }

    private func vendorMatches(_ link: PortLink, _ identity: DisplayIdentity) -> Bool {
        link.vendorID == nil || link.vendorID == identity.vendorID
    }
}
