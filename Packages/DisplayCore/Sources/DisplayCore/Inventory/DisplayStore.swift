import CoreGraphics
import Foundation
import Observation

/// Reads the display list through the public CoreGraphics API and refreshes it when
/// displays connect, disconnect or get reconfigured.
///
/// Starter code migrated from the initial scaffold: phase 1 replaces it with
/// `DisplayInventory` over the `DisplaySystem` protocol (docs/phases/01-inventory-and-spikes.md).
@MainActor
@Observable
public final class DisplayStore {
    public private(set) var displays: [DisplayInfo] = []
    public private(set) var lastUpdated = Date()

    public init() {
        refresh()
        CGDisplayRegisterReconfigurationCallback(Self.reconfigurationCallback,
                                                 Unmanaged.passUnretained(self).toOpaque())
    }

    // The store lives for the whole app lifetime, so the callback is never removed.

    public func refresh() {
        displays = Self.onlineDisplayIDs().map(Self.makeInfo)
        lastUpdated = Date()
        Log.inventory.debug("Refreshed inventory: \(self.displays.count) display(s)")
    }

    // MARK: - Reconfiguration callback

    private static let reconfigurationCallback: CGDisplayReconfigurationCallBack = { _, flags, userInfo in
        // The first call arrives before the changes: wait for the call after them.
        guard !flags.contains(.beginConfigurationFlag), let userInfo else { return }
        let store = Unmanaged<DisplayStore>.fromOpaque(userInfo).takeUnretainedValue()
        Task { @MainActor in store.refresh() }
    }

    // MARK: - CoreGraphics

    private static func onlineDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    private static func makeInfo(_ id: CGDirectDisplayID) -> DisplayInfo {
        let mirror = CGDisplayMirrorsDisplay(id)
        let current = CGDisplayCopyDisplayMode(id).map(modeInfo)
        return DisplayInfo(
            id: id,
            isMain: CGDisplayIsMain(id) != 0,
            isBuiltin: CGDisplayIsBuiltin(id) != 0,
            isActive: CGDisplayIsActive(id) != 0,
            mirrorsDisplay: mirror == kCGNullDirectDisplay ? nil : mirror,
            bounds: CGDisplayBounds(id),
            rotation: CGDisplayRotation(id),
            vendorID: CGDisplayVendorNumber(id),
            modelID: CGDisplayModelNumber(id),
            currentMode: current,
            modes: allModes(id)
        )
    }

    private static func allModes(_ id: CGDirectDisplayID) -> [DisplayModeInfo] {
        // Without this option macOS hides the HiDPI variants ("looks like" 1920×1080 on 4K).
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        guard let raw = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] else { return [] }
        let unique = Set(raw.map(modeInfo))
        return unique.sorted {
            if $0.width != $1.width { return $0.width > $1.width }
            if $0.height != $1.height { return $0.height > $1.height }
            if $0.isHiDPI != $1.isHiDPI { return $0.isHiDPI }
            return $0.refreshRate > $1.refreshRate
        }
    }

    private static func modeInfo(_ mode: CGDisplayMode) -> DisplayModeInfo {
        DisplayModeInfo(
            id: mode.ioDisplayModeID,
            width: mode.width,
            height: mode.height,
            pixelWidth: mode.pixelWidth,
            pixelHeight: mode.pixelHeight,
            refreshRate: mode.refreshRate,
            isUsableForDesktopGUI: mode.isUsableForDesktopGUI()
        )
    }
}
