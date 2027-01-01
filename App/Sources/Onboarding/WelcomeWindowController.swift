import AppKit
import DisplayCore
import SwiftUI

/// First-run window (docs/phases/08-polish-and-release.md, task 8.2): what the app
/// can do, which permissions it needs (none — phase 6 was skipped), and an offer to
/// save the current state as the first profile. A plain `NSWindow` so an accessory
/// app can show it without fighting the SwiftUI scene machinery.
@MainActor
final class WelcomeWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let settings = AppSettings()

    func showIfNeeded(model: AppModel) {
        guard !settings.bool(forKey: AppSettings.Key.onboardingCompleted, default: false) else {
            return
        }
        show(model: model)
    }

    private func show(model: AppModel) {
        let view = WelcomeView(onDone: { [weak self] in self?.finish() })
            .environment(model)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 430),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.center()
        window.delegate = self
        window.contentView = NSHostingView(rootView: view)
        self.window = window
        // Same activation dance as the settings window: Dock icon while it is open.
        SettingsWindowCoordinator.shared.track(window)
        window.makeKeyAndOrderFront(nil)
    }

    private func finish() {
        settings.set(true, forKey: AppSettings.Key.onboardingCompleted)
        // `windowWillClose` also calls this — closing an already closed window is not.
        if window?.isVisible == true { window?.close() }
    }

    nonisolated func windowWillClose(_ notification: Notification) {
        Task { @MainActor in self.finish() }
    }
}

/// The welcome content; kept simple — the manual is the settings window.
private struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    let onDone: () -> Void
    @State private var profileSaved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 72, height: 72)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to MacBetterDisplay")
                        .font(.title2.bold())
                    Text("The app lives in the menu bar — the icon opens everything.")
                        .foregroundStyle(.secondary)
                }
            }

            feature("square.stack.3d.up", "Profiles — save displays, modes and brightness, apply in one click.")
            feature("bolt", "Auto-apply — profiles switch themselves when you plug displays in.")
            feature("sun.max", "Brightness and volume — DDC/CI for externals, system control for the built-in.")
            feature("display.slash", "Built-in display off — with a watchdog so you never sit in the dark.")

            Text("No permissions are required: everything works through standard system APIs.")
                .font(.callout)
                .foregroundStyle(.secondary)

            Spacer()

            HStack(spacing: 10) {
                Button(profileSaved
                       ? NSLocalizedString("Saved", comment: "welcome save")
                       : NSLocalizedString("Save Current State as Profile", comment: "welcome")) {
                    saveProfile()
                }
                .disabled(profileSaved)
                Spacer()
                Button("Get Started") { onDone() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(28)
        .frame(width: 560, height: 430)
    }

    private func feature(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(.tint)
                .frame(width: 20)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func saveProfile() {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        let name = String(format: NSLocalizedString("Profile — %@", comment: "default profile name"),
                          formatter.string(from: .now))
        if model.saveCurrentAsProfile(name: name, autoApply: false) != nil {
            profileSaved = true
        }
    }
}
