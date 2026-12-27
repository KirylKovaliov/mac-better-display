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
        .frame(minWidth: 720, minHeight: 520)
        .background(SettingsWindowTracker())
    }
}
