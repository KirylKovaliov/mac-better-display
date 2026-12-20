import AppKit
import SwiftUI

/// Menu bar window content: title and app actions. The display list appears in phase 1.
struct MenuContent: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading) {
            Text("MacBetterDisplay")
                .font(.headline)
            Divider()
            Button("Settings…") {
                openSettings()
                // LSUIElement app: bring the settings window in front. Full activation
                // policy handling comes in phase 7 (docs/phases/07-settings-window.md).
                NSApp.activate(ignoringOtherApps: true)
            }
            .keyboardShortcut(",", modifiers: .command)
            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .padding(8)
        .frame(width: 250)
    }
}
