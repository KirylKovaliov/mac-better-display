import CoreGraphics
import Foundation

/// «Turn everything back on» switch (docs/phases/03-builtin-power.md, task 3.5):
/// enables every display from the registry (restoring brightness and mirror through the
/// controllers) and resets displays stuck on an unusable mode to their default mode.
/// Entry points: menu item, hotkey (phase 6), launching while holding Option.
@MainActor
public enum EmergencyReset {
    public static func execute(controller: PowerController,
                               modes: ModeController? = nil,
                               snapshot: SystemSnapshot) {
        Log.power.info("emergency reset invoked")
        controller.reenableAll(in: snapshot)
        guard let modes else { return }
        // A display whose current mode is gone (or flagged unusable) may not draw at all;
        // the system default is the safe landing spot.
        for display in snapshot.displays where display.powerState == .on {
            let unusable = display.currentMode == nil
                || display.currentMode?.isUsableForDesktop == false
            guard unusable, let fallback = display.availableModes.first(where: \.isDefault)
                    ?? display.availableModes.first else { continue }
            do {
                try modes.apply(fallback, to: display.id, option: .forSession)
            } catch {
                Log.power.error("emergency reset: mode restore failed on 0x\(String(format: "%x", display.id), privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
    }
}
