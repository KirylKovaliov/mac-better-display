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
                    // Shared «All displays» slider (docs/phases/04, task 4.7).
                    if displays.contains(where: { model.brightnessMethod(for: $0) != .none }) {
                        AllDisplaysRow()
                        Divider()
                    }
                    if displays.isEmpty {
                        Text("No displays found")
                            .foregroundStyle(.secondary)
                            .padding(12)
                    }
                    ForEach(Array(displays.enumerated()), id: \.element.id) { index, display in
                        DisplaySection(display: display)
                        if index < displays.count - 1 { Divider() }
                    }
                    Divider()
                    ProfilesSection()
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
        .frame(width: 460)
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
                // Always visible in this custom menu window (native menus would hide it
                // behind Option; there is no menu bar here).
                Button("Emergency Reset") {
                    model.emergencyReset()
                }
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

/// Profiles list, «Save Current as Profile…» and the global auto-apply switch
/// (docs/phases/05 §5.8). The «current» marker is `ProfileVerifier`'s empty diff
/// over an exact identity match, computed by the model on every render.
private struct ProfilesSection: View {
    @Environment(AppModel.self) private var model
    @State private var showSaveSheet = false
    /// Row whose trash was clicked once — the button becomes «Delete?» and the
    /// second click removes (a mis-click must not destroy a profile).
    @State private var pendingDelete: UUID?

    var body: some View {
        @Bindable var model = model
        let profiles = model.profileStore.profiles
        let current = model.currentProfileID()
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("Profiles")
                    .font(.headline)
                Spacer()
                Toggle("Auto-apply profiles", isOn: $model.autoApplyEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.callout)
            }
            if profiles.isEmpty {
                Text("No profiles yet")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(profiles) { profile in
                    HStack(spacing: 6) {
                        Button {
                            model.applyProfile(profile)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: profile.id == current
                                      ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(profile.id == current
                                                           ? Color.accentColor : Color.secondary)
                                Text(profile.name)
                                if profile.autoApply {
                                    Text("Auto")
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(.quaternary, in: Capsule())
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        deleteControl(for: profile)
                    }
                }
            }
            Button {
                showSaveSheet = true
            } label: {
                Label("Save Current as Profile…", systemImage: "plus.circle")
            }
        }
        .padding(10)
        .sheet(isPresented: $showSaveSheet) {
            SaveProfileSheet()
        }
    }

    /// Trash with a second-click confirmation; it reverts after 5 s of silence.
    @ViewBuilder
    private func deleteControl(for profile: Profile) -> some View {
        if pendingDelete == profile.id {
            Button("Delete?") {
                model.deleteProfile(profile.id)
                pendingDelete = nil
            }
            .buttonStyle(.borderless)
            .tint(.red)
            .task(id: profile.id) {
                try? await Task.sleep(for: .seconds(5))
                if pendingDelete == profile.id { pendingDelete = nil }
            }
        } else {
            Button {
                pendingDelete = profile.id
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Delete Profile")
        }
    }
}

/// The capture dialog (docs/phases/05 §5.8): name, «include brightness»,
/// «auto-apply». The default name is app-side text; DisplayCore only knows the
/// snapshot.
private struct SaveProfileSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var includeBrightness = true
    @State private var autoApply = false
    @FocusState private var nameFocused: Bool

    init() {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        _name = State(initialValue: String(
            format: NSLocalizedString("Profile — %@", comment: "default profile name"),
            formatter.string(from: .now)
        ))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Save Current as Profile")
                .font(.headline)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($nameFocused)
                .onSubmit(save)
            Toggle("Include brightness and volume", isOn: $includeBrightness)
            Toggle("Auto-apply this profile", isOn: $autoApply)
            Text(includedSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(14)
        .frame(width: 360)
        .onAppear { nameFocused = true }
    }

    /// What the capture will store: the physically connected displays
    /// (`ProfileCapture` saves exactly those).
    private var includedSummary: String {
        let names = DisplayMatcher.connectedDisplays(model.snapshot)
            .map { model.displayName(for: $0) }
        return String(format: NSLocalizedString("Displays: %@", comment: "save profile sheet"),
                      names.joined(separator: ", "))
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if model.saveCurrentAsProfile(name: trimmed, autoApply: autoApply,
                                      includeBrightness: includeBrightness) != nil {
            dismiss()
        }
    }
}

/// One display: name, badges, current mode, collapsible mode list.
private struct DisplaySection: View {
    @Environment(AppModel.self) private var model
    let display: DisplayState
    @State private var showAllModes = false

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
            if display.powerState == .on {
                // Brightness/volume sliders (docs/phases/04-ddc-and-brightness.md, 4.7);
                // values come from the caches, opening the menu puts nothing on the bus.
                if model.brightnessMethod(for: display) != .none {
                    BrightnessRow(display: display)
                }
                if display.capabilities.ddc?.volume != nil {
                    VolumeRow(display: display)
                }
                HStack(spacing: 8) {
                    resolutionMenu
                    refreshMenu
                    powerToggle
                }
                .fixedSize()
            } else {
                // Disabled displays stay in the menu grayed out with a way back
                // (docs/phases/03-builtin-power.md, task 3.7).
                Button("Enable") {
                    model.setPower(display, enabled: true)
                }
                .fixedSize()
            }
        }
        .padding(10)
        .opacity(display.powerState == .on ? 1 : 0.55)
    }

    // MARK: - Power

    /// Power switch for any display (docs/phases/03-builtin-power.md, 3.7): clicking
    /// turns it off; re-enabling lives on the grayed-out section below.
    private var powerToggle: some View {
        let block = model.disablingBlock(for: display)
        return Button {
            model.setPower(display, enabled: false)
        } label: {
            Label("Enabled", systemImage: "checkmark.circle.fill")
        }
        .disabled(block != nil)
        .help(helpText(for: block))
    }

    private func helpText(for block: PowerController.Unavailability?) -> String {
        switch block {
        case .some(.noMethod):
            NSLocalizedString("Power control is not available on this macOS",
                              comment: "disabled power toggle")
        case .some(.lidClosed):
            NSLocalizedString("The built-in display is already off with the lid closed",
                              comment: "disabled power toggle")
        case .some(.noOtherDisplay):
            NSLocalizedString("Connect an external display first",
                              comment: "disabled power toggle")
        case nil:
            NSLocalizedString("Turn off this display", comment: "power toggle help")
        }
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

    /// Catalog rebuilt per render: a few hundred mode entries sort in microseconds,
    /// caching would only invalidate against the snapshot anyway.
    private var catalog: ModeCatalog {
        ModeCatalog(modes: display.availableModes, current: display.currentMode)
    }

    @ViewBuilder
    private var resolutionMenu: some View {
        let groups = catalog.visibleGroups(showAll: showAllModes)
        if !groups.isEmpty {
            Menu {
                ForEach(groups) { group in
                    Button {
                        if let mode = preferredMode(in: group) {
                            model.applyMode(mode, to: display)
                        }
                    } label: {
                        Label {
                            Text(groupLabel(group))
                        } icon: {
                            if group.isCurrent {
                                Image(systemName: "checkmark.circle.fill")
                            } else if group.isNative {
                                Image(systemName: "star.fill")
                            }
                        }
                    }
                }
                Divider()
                Button(showAllModes ? "Show Fewer Modes" : "Show All Modes") {
                    showAllModes.toggle()
                }
            } label: {
                Text("Resolution")
            }
        }
    }

    @ViewBuilder
    private var refreshMenu: some View {
        if let current = display.currentMode {
            let key = ResolutionKey(width: current.width, height: current.height,
                                    isHiDPI: current.isHiDPI)
            let rates = catalog.refreshRates(for: key)
            if rates.count > 1 {
                Menu {
                    ForEach(rates, id: \.self) { rate in
                        Button {
                            apply(rate: rate, key: key)
                        } label: {
                            Label {
                                Text(rateLabel(rate, top: rates.first ?? 0))
                            } icon: {
                                Image(systemName: abs(rate - current.refreshRate) < 0.5
                                      ? "checkmark.circle.fill" : "circle")
                            }
                        }
                    }
                } label: {
                    Text("Refresh Rate")
                }
            }
        }
    }

    /// Keep the current refresh rate when the resolution offers it (±0.5 Hz),
    /// otherwise take the fastest (groups are sorted descending).
    private func preferredMode(in group: ResolutionGroup) -> DisplayMode? {
        guard let current = display.currentMode else { return group.modes.first }
        let same = group.modes.min {
            abs($0.refreshRate - current.refreshRate) < abs($1.refreshRate - current.refreshRate)
        }
        if let same, abs(same.refreshRate - current.refreshRate) <= 0.5 { return same }
        return group.modes.first
    }

    private func apply(rate: Double, key: ResolutionKey) {
        guard let group = catalog.groups.first(where: { $0.key == key }) else { return }
        guard let mode = group.modes.min(by: {
            abs($0.refreshRate - rate) < abs($1.refreshRate - rate)
        }), abs(mode.refreshRate - rate) <= 0.5 else { return }
        model.applyMode(mode, to: display)
    }

    private func groupLabel(_ group: ResolutionGroup) -> String {
        var label = "\(group.key.width) × \(group.key.height)"
        if group.key.isHiDPI { label += " · HiDPI" }
        if group.isDefault {
            label += " · " + NSLocalizedString("Recommended", comment: "resolution menu")
        }
        return label
    }

    /// The built-in ProMotion panel: the top rate gets the system's «ProMotion» hint
    /// (docs/phases/02-modes.md, task 2.4); CG exposes no adaptive pseudo-mode, so
    /// 120 stays a fixed rate with a label.
    private func rateLabel(_ rate: Double, top: Double) -> String {
        let base = ModeText.describe(refreshRate: rate)
        if display.identity.isBuiltin, rate == top, rate >= 100 {
            return String(format: NSLocalizedString("%@ (ProMotion)", comment: "refresh menu"), base)
        }
        return base
    }
}

/// Brightness/volume slider rows (docs/phases/04-ddc-and-brightness.md, task 4.7).
/// Values live in `AppModel` dictionaries: loaded from the caches on appear and kept
/// fresh by the router's level echo, so «All displays» and sync move every slider.
/// The write path goes through `BrightnessRouter`/`DDCChannel`, which coalesces drag
/// events on the DDC bus.
private struct SliderRow: View {
    var systemImage: String
    var title: String?
    @Binding var level: Double
    var trailing: AnyView? = nil

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .frame(width: 18)
            if let title {
                Text(title)
                    .font(.callout.weight(.medium))
            }
            Slider(value: $level, in: 0 ... 1)
                .frame(maxWidth: 210)
            Text("\(Int((level * 100).rounded()))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
            trailing
        }
    }
}

private struct AllDisplaysRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let master = model.brightnessMasterDisplay
        SliderRow(systemImage: "sun.max",
                  title: NSLocalizedString("All displays", comment: "shared brightness slider"),
                  level: Binding(
                      get: { master.flatMap { model.brightnessLevel(of: $0) } ?? 1 },
                      set: { model.setBrightnessForAll($0) }
                  ))
            .padding(10)
            .task(id: master?.id) {
                if let master { await model.reloadBrightness(for: master) }
            }
    }
}

private struct BrightnessRow: View {
    @Environment(AppModel.self) private var model
    let display: DisplayState

    var body: some View {
        SliderRow(systemImage: "sun.max",
                  title: nil,
                  level: Binding(
                      get: { model.brightnessLevel(of: display) ?? 1 },
                      set: { model.setBrightness($0, for: display) }
                  ),
                  trailing: AnyView(
                      Text(methodLabel)
                          .font(.caption2)
                          .padding(.horizontal, 6)
                          .padding(.vertical, 2)
                          .background(.quaternary, in: Capsule())
                  ))
            .task(id: display.id) {
                await model.reloadBrightness(for: display)
            }
    }

    /// How this display is actually controlled (DDC / system / software).
    private var methodLabel: String {
        switch model.brightnessMethod(for: display) {
        case .ddc: NSLocalizedString("DDC", comment: "brightness method badge")
        case .displayServices: NSLocalizedString("System", comment: "brightness method badge")
        case .gamma: NSLocalizedString("Software", comment: "brightness method badge")
        case .none: ""
        }
    }
}

private struct VolumeRow: View {
    @Environment(AppModel.self) private var model
    let display: DisplayState

    private var muted: Bool { display.capabilities.ddc?.mute == true }

    var body: some View {
        SliderRow(systemImage: muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                  title: nil,
                  level: Binding(
                      get: { model.volumeLevel(of: display) ?? 1 },
                      set: { model.setVolume($0, for: display) }
                  ),
                  trailing: AnyView(
                      Button {
                          model.setMute(!muted, for: display)
                      } label: {
                          Image(systemName: muted ? "speaker.slash" : "speaker.wave.2")
                      }
                      .help(muted ? NSLocalizedString("Unmute", comment: "volume row")
                                  : NSLocalizedString("Mute", comment: "volume row"))
                  ))
            .task(id: display.id) {
                await model.reloadVolume(for: display)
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

    /// Stored-mode line for the confirmation panel.
    static func describe(mode: ModeSpec) -> String {
        var text = "\(mode.width) × \(mode.height)"
        if mode.pixelWidth > mode.width { text += " HiDPI" }
        text += " · " + describe(refreshRate: mode.refreshRate)
        return text
    }

    static func describe(refreshRate rate: Double) -> String {
        // Built-in panels sometimes report rate 0 (docs/phases/02-modes.md) — em dash.
        guard rate > 0 else { return "—" }
        let rounded = rate.rounded()
        return abs(rate - rounded) < 0.05 ? "\(Int(rounded)) Hz" : String(format: "%.2f Hz", rate)
    }
}

