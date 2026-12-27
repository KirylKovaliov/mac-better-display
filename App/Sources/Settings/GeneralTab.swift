import DisplayCore
import ServiceManagement
import SwiftUI

/// «General» tab (docs/phases/07 §7.2): startup behaviour, brightness sync,
/// confirmation timing and the auto-apply pause. Defaults here must match the
/// core's fallbacks (`PowerWatchdog`, `ProfileApplier`, `TriggerRunner`).
struct GeneralTab: View {
    @AppStorage(AppSettings.Key.syncBrightnessWithBuiltin) private var syncWithBuiltin = false
    @AppStorage(AppSettings.Key.reenableOnQuit) private var reenableOnQuit = true
    @AppStorage(AppSettings.Key.keepBuiltinOffAfterWake) private var keepOffAfterWake = true
    @AppStorage(AppSettings.Key.confirmTimeoutSeconds) private var confirmTimeout = 20.0
    @AppStorage(AppSettings.Key.autoApplyEnabled) private var autoApplyEnabled = true
    @AppStorage(AppSettings.Key.autoApplyDelaySeconds) private var autoApplyDelay = 1.5
    @State private var loginItemEnabled = SMAppService.mainApp.status == .enabled
    @State private var loginItemErrorText: String?

    var body: some View {
        Form {
            Section("Startup") {
                Toggle("Launch at login", isOn: Binding(
                    get: { loginItemEnabled },
                    set: { setLoginItem($0) }
                ))
                if let loginItemErrorText {
                    Text(loginItemErrorText)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
                Toggle("Re-enable displays on quit", isOn: $reenableOnQuit)
                Toggle("Keep built-in displays off after wake", isOn: $keepOffAfterWake)
                Text("Otherwise displays that a profile or the menu switched off are switched back on when the Mac wakes.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("Brightness") {
                Toggle("Sync external displays with the built-in", isOn: $syncWithBuiltin)
                Text("External displays follow the built-in brightness, keeping each display's offset.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("Confirmation") {
                LabeledContent {
                    Stepper(value: $confirmTimeout, in: 5 ... 120, step: 5) {
                        Text("\(Int(confirmTimeout)) s")
                            .monospacedDigit()
                    }
                } label: {
                    Text("Keep/Revert timeout")
                }
                Text("How long a manual change waits for “Keep” before it reverts.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("Profiles") {
                Toggle("Auto-apply profiles", isOn: $autoApplyEnabled)
                LabeledContent {
                    HStack(spacing: 8) {
                        Slider(value: $autoApplyDelay, in: 0 ... 5, step: 0.5)
                            .frame(width: 200)
                        Text(String(format: "%.1f s", autoApplyDelay))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                } label: {
                    Text("Apply after a pause of")
                }
                Text("The quiet period after the displays stop changing, so macOS finishes its own reconfiguration first.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func setLoginItem(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginItemEnabled = enabled
            loginItemErrorText = nil
        } catch {
            Log.settings.error("Login item change failed: \(String(describing: error), privacy: .public)")
            loginItemErrorText = String(
                format: NSLocalizedString("Could not change the login item: %@",
                                          comment: "launch-at-login error"),
                error.localizedDescription
            )
        }
    }
}
