import DisplayCore
import SwiftUI

/// Minimal settings form (the full tabs arrive in phase 7,
/// docs/phases/07-settings-window.md). `@AppStorage` keys come from
/// `AppSettings.Key`, so the core and the UI cannot drift apart.
struct SettingsView: View {
    @AppStorage(AppSettings.Key.syncBrightnessWithBuiltin) private var syncWithBuiltin = false
    @AppStorage(AppSettings.Key.reenableOnQuit) private var reenableOnQuit = true

    var body: some View {
        Form {
            Section("Brightness") {
                Toggle("Sync external displays with the built-in", isOn: $syncWithBuiltin)
                Text("External displays follow the built-in brightness, keeping each display's offset.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("Power") {
                Toggle("Re-enable displays on quit", isOn: $reenableOnQuit)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
    }
}
