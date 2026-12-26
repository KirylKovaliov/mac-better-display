import CoreGraphics
import Foundation

/// Production `DisplaySystem`: reads CoreGraphics and folds CoreDisplay/IORegistry data
/// in (docs/reference/core-api.md, «Системные швы»).
@MainActor
public final class CGDisplaySystem: DisplaySystem {
    private let coreDisplay: any CoreDisplayReading
    private let registry: any IORegistryReading
    private let skyLight: SkyLightDisplayControl

    public init(coreDisplay: any CoreDisplayReading = CoreDisplayInfoReader(),
                registry: any IORegistryReading = IORegistryReader(),
                resolver: SymbolResolver = DlsymResolver()) {
        self.coreDisplay = coreDisplay
        self.registry = registry
        self.skyLight = SkyLightDisplayControl(resolver: resolver)
    }

    public var canDisableDisplays: Bool { skyLight.isAvailable }

    public func onlineDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    public func state(of id: CGDirectDisplayID) -> RawDisplayState? {
        let mirror = CGDisplayMirrorsDisplay(id)
        let location = coreDisplay.info(for: id)
        return RawDisplayState(
            id: id,
            isActive: CGDisplayIsActive(id) != 0,
            isMain: CGDisplayIsMain(id) != 0,
            isBuiltin: CGDisplayIsBuiltin(id) != 0,
            mirrorOf: mirror == kCGNullDirectDisplay ? nil : mirror,
            bounds: CGDisplayBounds(id),
            rotation: CGDisplayRotation(id),
            vendorID: CGDisplayVendorNumber(id),
            productID: CGDisplayModelNumber(id),
            serialNumber: CGDisplaySerialNumber(id),
            coreDisplay: location ?? CoreDisplayInfo(),
            framebuffer: location?.displayLocation.flatMap { registry.framebufferInfo(for: $0) },
            currentMode: CGDisplayCopyDisplayMode(id).map(Self.modeInfo),
            isAsleep: CGDisplayIsAsleep(id) != 0
        )
    }

    public func modes(of id: CGDirectDisplayID) -> [DisplayMode] {
        // Without this option macOS hides the HiDPI variants ("looks like" 1920×1080 on 4K).
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        guard let raw = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] else { return [] }
        let unique = Set(raw.map(Self.modeInfo))
        return unique.sorted {
            if $0.width != $1.width { return $0.width > $1.width }
            if $0.height != $1.height { return $0.height > $1.height }
            if $0.isHiDPI != $1.isHiDPI { return $0.isHiDPI }
            return $0.refreshRate > $1.refreshRate
        }
    }

    public func begin() throws -> any ConfigurationTransaction {
        try CGConfigurationTransaction(skyLight: skyLight)
    }

    public func setMain(_ id: CGDirectDisplayID) -> CGError {
        // `CGDisplaySetDisplayMain` took effect immediately, outside a config
        // transaction; the symbol is gone on macOS 27 — `.notImplemented` tells
        // the applier to skip promotion instead of failing the plan (private-apis.md).
        guard let setMainDisplay = skyLight.setMainDisplay else { return .notImplemented }
        return setMainDisplay(id, nil)
    }

    // MARK: - CGDisplayMode conversion

    // IOKit graphics mode flags (docs/reference/private-apis.md, «Публичные API…»).
    private static let nativeFlag: UInt32 = 0x0200_0000
    private static let defaultFlag: UInt32 = 0x0000_0004

    static func modeInfo(_ mode: CGDisplayMode) -> DisplayMode {
        let flags = mode.ioFlags
        return DisplayMode(
            ioModeID: mode.ioDisplayModeID,
            width: mode.width,
            height: mode.height,
            pixelWidth: mode.pixelWidth,
            pixelHeight: mode.pixelHeight,
            refreshRate: mode.refreshRate,
            isUsableForDesktop: mode.isUsableForDesktopGUI(),
            isNative: flags & nativeFlag != 0,
            isDefault: flags & defaultFlag != 0
        )
    }

    /// Finds the `CGDisplayMode` object for a stored `DisplayMode`: session mode id first,
    /// then size + refresh (±0.5 Hz) — after a re-plug `ioModeID` may be stale while the
    /// mode itself still exists (docs/phases/02-modes.md, task 2.2).
    static func cgMode(for displayMode: DisplayMode, of id: CGDirectDisplayID) -> CGDisplayMode? {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        guard let raw = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] else { return nil }
        if let byID = raw.first(where: { $0.ioDisplayModeID == displayMode.ioModeID }) {
            return byID
        }
        let spec = ModeSpec(mode: displayMode)
        return raw
            .filter { spec.matches(modeInfo($0)) }
            .min { abs($0.refreshRate - displayMode.refreshRate)
                < abs($1.refreshRate - displayMode.refreshRate) }
    }
}
