import AppKit
import DisplayCore
import SwiftUI

/// Read-only display inventory menu (docs/phases/01-inventory-and-spikes.md, task 1.3):
/// one section per display, mode list for viewing, refresh and diagnostics actions.
struct MenuContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @State private var diagnosticsCopied = false
    @State private var listContentHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    let displays = model.snapshot.displays
                    if displays.isEmpty {
                        Text("No displays found")
                            .foregroundStyle(.secondary)
                            .padding(12)
                    }
                    ForEach(Array(displays.enumerated()), id: \.element.id) { index, display in
                        DisplaySection(display: display)
                        if index < displays.count - 1 { Divider() }
                    }
                }
                // A MenuBarExtra(.window) window sizes itself to the content's ideal height,
                // and a ScrollView reports an ideal height of zero: with `.frame(maxHeight:)`
                // alone the list collapsed and only the action buttons were visible. Measure
                // the content and give the scroll view an explicit height capped at 600 pt
                // (4K panels expose dozens of modes).
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    listContentHeight = height
                }
            }
            .frame(height: min(max(listContentHeight, 24), 600))
            Divider()
            actions
                .padding(8)
        }
        .frame(width: 340)
    }

    private var actions: some View {
        VStack(spacing: 4) {
            HStack {
                Button {
                    model.refresh()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                Spacer()
                Button {
                    copyDiagnostics()
                } label: {
                    Label(diagnosticsCopied ? "Copied" : "Copy Diagnostics",
                          systemImage: diagnosticsCopied ? "checkmark" : "doc.on.clipboard")
                }
            }
            HStack {
                Button("Settings…") {
                    openSettings()
                    // LSUIElement app: bring the settings window in front. Full activation
                    // policy handling comes in phase 7 (docs/phases/07-settings-window.md).
                    NSApp.activate(ignoringOtherApps: true)
                }
                .keyboardShortcut(",", modifiers: .command)
                Spacer()
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q")
            }
        }
    }

    private func copyDiagnostics() {
        let json = DiagnosticsExporter.json(snapshot: model.snapshot) { model.displayName(for: $0) }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(json, forType: .string)
        diagnosticsCopied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            diagnosticsCopied = false
        }
    }
}

/// One display: name, badges, current mode, collapsible mode list.
private struct DisplaySection: View {
    @Environment(AppModel.self) private var model
    let display: DisplayState
    @State private var modesExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(model.displayName(for: display))
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            if !badges.isEmpty {
                HStack(spacing: 4) {
                    ForEach(badges) { badge in
                        Label(badge.label, systemImage: badge.symbol)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                }
            }
            if let mode = display.currentMode {
                Text(ModeText.describe(mode))
                    .font(.body.monospacedDigit())
                if mode.isHiDPI {
                    // Pixels behind the scaled resolution, e.g. «3840 × 2160 px».
                    Text("\(mode.pixelWidth) × \(mode.pixelHeight) px")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("No current mode")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            modesList
        }
        .padding(10)
    }

    // MARK: - Badges

    private struct Badge: Identifiable {
        var id: String { label }
        var label: String
        var symbol: String
    }

    private var badges: [Badge] {
        var result: [Badge] = []
        if display.isMain {
            result.append(Badge(label: NSLocalizedString("Main", comment: "badge"),
                                symbol: "star.fill"))
        }
        if display.identity.isBuiltin {
            result.append(Badge(label: NSLocalizedString("Built-in", comment: "badge"),
                                symbol: "laptopcomputer"))
        }
        if let mirrored = display.mirrorOf, let source = model.snapshot.display(mirrored) {
            result.append(Badge(
                label: String(format: NSLocalizedString("Mirrors %@", comment: "badge"),
                              model.displayName(for: source)),
                symbol: "rectangle.on.rectangle"))
        }
        if display.powerState != .on {
            result.append(Badge(label: NSLocalizedString("Disabled", comment: "badge"),
                                symbol: "power"))
        } else if !display.isActive {
            result.append(Badge(label: NSLocalizedString("Inactive", comment: "badge"),
                                symbol: "circle.slash"))
        }
        return result
    }

    // MARK: - Modes

    /// Desktop-usable modes plus the current one; HDMI/VFCMT variants that the system
    /// marks unusable for the desktop only bloat the list.
    private var listedModes: [DisplayMode] {
        display.availableModes.filter { $0.isUsableForDesktop || $0 == display.currentMode }
    }

    @ViewBuilder
    private var modesList: some View {
        let modes = listedModes
        if !modes.isEmpty {
            DisclosureGroup(isExpanded: $modesExpanded) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(sorted(modes), id: \.self) { mode in
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark")
                                .font(.caption)
                                .opacity(mode == display.currentMode ? 1 : 0)
                            Text(ModeText.describe(mode))
                                .font(.callout.monospacedDigit())
                        }
                    }
                }
                .padding(.top, 2)
            } label: {
                Text(String(format: NSLocalizedString("Modes (%lld)", comment: "section header"),
                            modes.count))
                    .font(.callout)
            }
        }
    }

    /// Bigger modes first; same size — higher refresh rate first.
    private func sorted(_ modes: [DisplayMode]) -> [DisplayMode] {
        modes.sorted {
            ($0.width * $0.height, $0.refreshRate) > ($1.width * $1.height, $1.refreshRate)
        }
    }
}

/// Mode lines, e.g. «1920 × 1080 HiDPI · 60 Hz». DisplayCore gives numbers; the app
/// forms the text (core-api.md, «Правило про строки»).
enum ModeText {
    static func describe(_ mode: DisplayMode) -> String {
        var text = "\(mode.width) × \(mode.height)"
        if mode.isHiDPI { text += " HiDPI" }
        text += " · " + describe(refreshRate: mode.refreshRate)
        return text
    }

    private static func describe(refreshRate rate: Double) -> String {
        let rounded = rate.rounded()
        return abs(rate - rounded) < 0.05 ? "\(Int(rounded)) Hz" : String(format: "%.2f Hz", rate)
    }
}

