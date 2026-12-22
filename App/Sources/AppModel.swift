import CoreGraphics
import AppKit
import DisplayCore
import Observation

/// Single app state object: creates DisplayCore services, subscribes to their events
/// and exposes state to the views (docs/phases/01-inventory-and-spikes.md, task 1.3).
@MainActor
@Observable
final class AppModel {
    /// Latest inventory snapshot; updated through the hub at `.ui` priority.
    private(set) var snapshot = SystemSnapshot.empty
    /// Panel for the change currently awaiting Keep/Revert (phase 2).
    let confirmPanel = ConfirmChangePanelController()

    private let inventory: DisplayInventory
    private let modeController: ModeController
    private var subscription: SubscriptionToken?

    init() {
        let system = CGDisplaySystem()
        inventory = DisplayInventory(system: system)
        modeController = ModeController(system: system)
    }

    /// Called from the app delegate once the app finished launching.
    func start() {
        guard subscription == nil else { return }
        subscription = inventory.hub.subscribe(.ui) { [weak self] change in
            guard let self else { return }
            self.snapshot = change.current
            // Display disappeared while awaiting confirmation: nothing to revert on
            // (docs/phases/02-modes.md, task 2.3).
            if let pending = PendingChange.current,
               change.current.display(pending.displayToShowOn) == nil {
                pending.cancelWithoutRevert()
            }
        }
        inventory.start()
    }

    /// Manual refresh from the menu («Обновить»); event-driven refresh keeps running anyway.
    func refresh() {
        inventory.refresh()
    }

    /// Manual mode switch from the menu (docs/phases/02-modes.md, 2.2/2.3): apply
    /// `.forSession` so an unconfirmed change is forgotten, then wait for Keep/Revert.
    func applyMode(_ mode: DisplayMode, to display: DisplayState) {
        guard let previous = display.currentMode, previous != mode else { return }
        do {
            try modeController.apply(mode, to: display.id, option: .forSession)
        } catch {
            Log.modes.error("Menu mode apply rejected: \(String(describing: error), privacy: .public)")
            return
        }
        let change = PendingChange(
            description: .mode(displayID: display.id, mode: ModeSpec(mode: mode)),
            displayToShowOn: display.id,
            timeout: .seconds(15),
            commit: { [modeController] in
                try modeController.apply(mode, to: display.id, option: .permanently)
            },
            revert: { [modeController] in
                try modeController.apply(previous, to: display.id, option: .forSession)
            }
        )
        confirmPanel.present(change)
    }

    /// Display name chain (task 1.3): system localized name → EDID product name →
    /// generic "Display <id>". The built-in panel has no framebuffer ProductName, and
    /// inactive (mirrored) displays are absent from `NSScreen.screens`, hence the chain.
    func displayName(for display: DisplayState) -> String {
        if let screen = NSScreen.screens.first(where: { screenDisplayID($0) == display.id }) {
            let name = screen.localizedName
            if !name.isEmpty { return name }
        }
        let productName = display.identity.productName
        if !productName.isEmpty { return productName }
        // The built-in panel has no EDID ProductName; a generic id would look broken.
        if display.identity.isBuiltin {
            return NSLocalizedString("Built-in Display", comment: "fallback display name")
        }
        return String(format: NSLocalizedString("Display %@", comment: "fallback display name"),
                      "0x" + String(display.id, radix: 16, uppercase: true))
    }

    /// `CGDirectDisplayID` behind an `NSScreen` (the `NSScreenNumber` device key).
    private func screenDisplayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
