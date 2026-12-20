import SwiftUI

@main
struct MacBetterDisplayApp: App {
    // The delegate owns the single AppModel so that the delegate and all scenes
    // see the same object (docs/phases/00-setup.md, task 0.5).
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra("MacBetterDisplay", systemImage: "display.2") {
            MenuContent()
                .environment(appDelegate.model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(appDelegate.model)
        }
    }
}
