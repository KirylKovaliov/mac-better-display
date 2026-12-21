import AppKit

/// Application delegate: owns the single `AppModel` so that the delegate and the
/// SwiftUI scenes share one object. `applicationDidFinishLaunching` (launched with
/// Option held — emergency reset) and `applicationWillTerminate` (re-enable displays
/// we disabled, restore gamma) are wired up here in phases 3–4.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
