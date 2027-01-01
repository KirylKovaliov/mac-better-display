import AppKit

/// Application delegate: owns the single `AppModel` so that the delegate and the
/// SwiftUI scenes share one object.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private let welcome = WelcomeWindowController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Launch while holding Option: emergency reset before anything else touches
        // the displays (docs/phases/03-builtin-power.md, task 3.5).
        if NSEvent.modifierFlags.contains(.option) {
            model.emergencyReset()
        }
        model.start()
        welcome.showIfNeeded(model: model)
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.shutdown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
