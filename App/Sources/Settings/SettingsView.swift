import SwiftUI

/// Settings window placeholder; the tabs arrive in phase 7
/// (docs/phases/07-settings-window.md).
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Text("Settings")
            .frame(width: 480, height: 320)
    }
}
