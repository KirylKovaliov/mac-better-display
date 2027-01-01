import DisplayCore
import SwiftUI

/// The settings window root (docs/phases/07 §7.1): tabs, minimum size, and the
/// activation tracking that turns the LSUIElement app into a regular one while a
/// window is open. `@AppStorage` keys come from `AppSettings.Key`, so the core and
/// the UI cannot drift apart.
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralTab()
                .tabItem { Label("General", systemImage: "gearshape") }
            DisplaysTab()
                .tabItem { Label("Displays", systemImage: "display") }
            ArrangementTab()
                .tabItem { Label("Arrangement", systemImage: "rectangle.on.rectangle") }
            ProfilesTab()
                .tabItem { Label("Profiles", systemImage: "square.stack.3d.up") }
            RulesTab()
                .tabItem { Label("Rules", systemImage: "bolt") }
            AboutTab()
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        // Constant ideal size for every tab: the Settings scene resizes the window to
        // the selected tab's content, and while that resize animates the toolbar tab
        // bar's hit areas lag behind their drawing — clicks land on a different tab
        // (user report 2027-01-01: «Rules» click lands on «General»). With one ideal
        // size shared by all tabs the window never resizes on switch, and the bar
        // stays exact. The window remains user-resizable (max is .infinity).
        .frame(minWidth: 720, idealWidth: 720, maxWidth: .infinity,
               minHeight: 520, idealHeight: 520, maxHeight: .infinity)
        .background(SettingsWindowTracker())
    }
}
