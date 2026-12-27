import AppKit
import Combine
import DisplayCore
import SwiftUI

/// Panel on the *changed* display: «Keep this mode? Revert in 15 s» with Keep/Revert
/// (docs/phases/02-modes.md, task 2.3). Displays `PendingChange` state only — all
/// timer/commit/revert logic lives in DisplayCore.
@MainActor
final class ConfirmChangePanelController {
    private var panel: NSPanel?
    private var watcher: Task<Void, Never>?

    func present(_ change: PendingChange) {
        close()
        // Prefer the display that was just reconfigured; fall back to main.
        let target = change.displayToShowOn
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
                .uint32Value == target
        } ?? NSScreen.main
        guard let screen else { return }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 150),
            styleMask: [.titled, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .modalPanel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: ConfirmChangeView(
            change: change,
            onKeep: { change.confirm() },
            onRevert: { change.reject() }
        ))

        let size = NSSize(width: 360, height: 160)
        let visible = screen.visibleFrame
        panel.setFrame(NSRect(x: visible.midX - size.width / 2,
                              y: visible.midY - size.height / 2,
                              width: size.width, height: size.height), display: true)
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel

        // The change can settle without touching the panel: timeout, a new manual
        // change superseding this one, or the display disappearing (AppModel cancels).
        watcher = Task { [weak self] in
            while change.outcome == .pending {
                try? await Task.sleep(for: .milliseconds(200))
            }
            self?.close()
        }
    }

    func close() {
        watcher?.cancel()
        watcher = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

/// Panel content: what was applied, countdown, answers. Buttons match the system
/// dialogs: Return keeps, Escape reverts.
struct ConfirmChangeView: View {
    let change: PendingChange
    var onKeep: () -> Void
    var onRevert: () -> Void

    @State private var secondsLeft: Int

    init(change: PendingChange, onKeep: @escaping () -> Void, onRevert: @escaping () -> Void) {
        self.change = change
        self.onKeep = onKeep
        self.onRevert = onRevert
        _secondsLeft = State(initialValue: ConfirmChangeView.seconds(in: change.remaining))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch change.description {
            case .mode(_, let mode):
                Text("Keep This Mode?")
                    .font(.headline)
                Text(ModeText.describe(mode: mode))
                    .font(.body.monospacedDigit())
            case .power(_, let name):
                // docs/phases/03-builtin-power.md, task 3.5: «Встроенный экран выключен.
                // Оставить? 15 с».
                Text("Keep Display Off?")
                    .font(.headline)
                Text(name)
                    .font(.body)
                    .foregroundStyle(.secondary)
            case .profile(_, let name):
                // Profile apply (docs/phases/05, §5.5): «Оставить профиль “X”?».
                Text("Keep These Settings?")
                    .font(.headline)
                Text(name)
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            Text("Reverting in \(secondsLeft) s")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            HStack {
                Button("Revert", action: onRevert)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Keep", action: onKeep)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(16)
        .frame(width: 360)
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            secondsLeft = Self.seconds(in: change.remaining)
        }
    }

    private static func seconds(in duration: Duration) -> Int {
        let components = duration.components
        let fraction = Double(components.attoseconds) / 1e18
        return Int(components.seconds) + (fraction > 0 ? 1 : 0)
    }
}
