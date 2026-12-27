import AppKit
import SwiftUI

/// LSUIElement dance for the Settings scene (docs/phases/07 §7.1): while a settings
/// window is open the app behaves like a regular app (Dock icon, menu bar); when the
/// last one closes it goes back to `.accessory`. `MenuBarExtra` windows never reach
/// `NSWindow` in a way this coordinator could pick up, so only SwiftUI scenes track.
@MainActor
final class SettingsWindowCoordinator {
    static let shared = SettingsWindowCoordinator()

    private var tracked: [NSWindow] = []
    private var closeObservers: [NSObjectProtocol] = []

    func track(_ window: NSWindow) {
        guard !tracked.contains(where: { $0 === window }) else { return }
        tracked.append(window)
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        let observer = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.windowClosed(window) }
        }
        closeObservers.append(observer)
    }

    private func windowClosed(_ window: NSWindow) {
        tracked.removeAll { $0 === window }
        guard tracked.isEmpty else { return }
        for observer in closeObservers { NotificationCenter.default.removeObserver(observer) }
        closeObservers = []
        NSApp.setActivationPolicy(.accessory)
    }
}

/// Finds the hosting `NSWindow` and registers it with the coordinator; the window
/// does not exist while the view is being made, hence the deferred lookup.
struct SettingsWindowTracker: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            if let window = nsView.window {
                SettingsWindowCoordinator.shared.track(window)
            }
        }
    }
}
