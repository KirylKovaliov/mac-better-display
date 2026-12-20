import AppKit
import CoreGraphics
import Observation

/// Читает список дисплеев через публичный CoreGraphics API и обновляет его
/// при подключении, отключении или смене конфигурации.
@MainActor
@Observable
final class DisplayStore {
    private(set) var displays: [DisplayInfo] = []
    private(set) var lastUpdated = Date()

    init() {
        refresh()
        CGDisplayRegisterReconfigurationCallback(Self.reconfigurationCallback,
                                                 Unmanaged.passUnretained(self).toOpaque())
    }

    // Хранилище живёт всё время работы приложения, поэтому callback не снимаем.

    func refresh() {
        displays = Self.onlineDisplayIDs().map(Self.makeInfo)
        lastUpdated = Date()
    }

    // MARK: - Reconfiguration callback

    private static let reconfigurationCallback: CGDisplayReconfigurationCallBack = { _, flags, userInfo in
        // Первый вызов приходит до изменений: ждём вызова после них.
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
            name: displayName(id),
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
        // Без этой опции macOS скрывает HiDPI-варианты («выглядит как» 1920×1080 на 4K).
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

    private static func displayName(_ id: CGDirectDisplayID) -> String {
        // NSScreen знает имена только активных (не зеркалируемых) экранов.
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        if let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[key] as? NSNumber)?.uint32Value == id
        }) {
            return screen.localizedName
        }
        if CGDisplayIsBuiltin(id) != 0 { return "Встроенный дисплей" }
        return String(format: "Дисплей %04X:%04X", CGDisplayVendorNumber(id), CGDisplayModelNumber(id))
    }
}
