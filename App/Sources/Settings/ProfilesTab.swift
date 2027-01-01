import DisplayCore
import SwiftUI

/// «Profiles» tab (docs/phases/07 §7.5): list on the left, editor on the right.
/// Every control writes the whole profile back through `ProfileStore.save`, so
/// validation and the atomic write happen in one place; «do not change» is `nil`.
struct ProfilesTab: View {
    @Environment(AppModel.self) private var model
    @State private var selectedID: UUID?

    var body: some View {
        // Plain HStack master-detail instead of `NavigationSplitView` — same reason
        // as in `DisplaysTab`: nested split views break the Settings window's tab bar.
        HStack(spacing: 0) {
            List(selection: $selectedID) {
                ForEach(model.profileStore.profiles) { profile in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.name)
                        HStack(spacing: 4) {
                            if profile.autoApply {
                                Text("Auto")
                                    .font(.caption2)
                                    .padding(.horizontal, 5)
                                    .background(.quaternary, in: Capsule())
                            }
                            Text("\(profile.displays.count) displays")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tag(profile.id)
                }
            }
            .listStyle(.sidebar)
            .frame(width: 210)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 6) {
                    Button {
                        addFromCurrent()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .help(Text("Add from Current State"))
                    Button {
                        duplicateSelected()
                    } label: {
                        Image(systemName: "square.on.square")
                    }
                    .disabled(selectedProfile == nil)
                    .help(Text("Duplicate"))
                    Spacer()
                }
                .padding([.horizontal, .bottom], 8)
            }

            Divider()

            Group {
                if let profile = selectedProfile {
                    ProfileDetail(profile: profile)
                        .id(profile.id)
                } else {
                    ContentUnavailableView("Select a profile", systemImage: "square.stack.3d.up")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var selectedProfile: Profile? {
        guard let selectedID else { return nil }
        return model.profileStore.profile(selectedID)
    }

    private func addFromCurrent() {
        let name = String(format: NSLocalizedString("Profile — %@", comment: "default profile name"),
                          Self.dateFormatter.string(from: .now))
        if let profile = model.saveCurrentAsProfile(name: name, autoApply: false) {
            selectedID = profile.id
        }
    }

    private func duplicateSelected() {
        guard let source = selectedProfile else { return }
        var copy = Profile(id: UUID(),
                           name: source.name + NSLocalizedString(" (copy)", comment: "duplicate"),
                           autoApply: source.autoApply,
                           displays: source.displays)
        copy.createdAt = .now
        copy.updatedAt = .now
        if model.profileStore.save(profile: copy) { selectedID = copy.id }
    }

    static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}

private struct ProfileDetail: View {
    @Environment(AppModel.self) private var model
    let profile: Profile

    var body: some View {
        let binding = ProfileBinding(profile: profile, store: model.profileStore)
        Form {
            Section {
                TextField("Name", text: binding.name)
                Toggle("Auto-apply this profile", isOn: binding.autoApply)
                LabeledContent("Match") {
                    Text(matchSummary)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    Button("Apply Now") { model.applyProfile(profile) }
                    Button("Update from Current State") { updateFromCurrent() }
                    Spacer()
                    DeleteConfirmButton { model.deleteProfile(profile.id) }
                }
            }
            Section("Displays") {
                ForEach(Array(profile.displays.enumerated()), id: \.element.identity.key) { index, config in
                    DisplayConfigRow(config: config, binding: binding.display(at: index))
                }
                Menu("Add Display") {
                    ForEach(model.snapshot.displays.filter { $0.cablePresent != false }) { display in
                        Button(model.displayName(for: display)) {
                            addRow(display)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func updateFromCurrent() {
        model.updateProfileFromCurrent(profile)
        // The store replaced the profile with the same id — the view re-renders.
    }

    private func addRow(_ display: DisplayState) {
        var updated = profile
        updated.displays.append(DisplayConfig(identity: display.identity,
                                              enabled: display.powerState == .on))
        _ = model.profileStore.save(profile: updated)
    }

    /// Auto-apply eligibility reads the matcher against the live snapshot.
    private var matchSummary: String {
        switch DisplayMatcher.match(profile: profile, snapshot: model.snapshot) {
        case .exact: return NSLocalizedString("exact match with the current displays",
                                              comment: "profile match")
        case .partial: return NSLocalizedString("missing displays", comment: "profile match")
        case .ambiguous: return NSLocalizedString("ambiguous — the same model is connected twice",
                                                  comment: "profile match")
        case .extraDisplays: return NSLocalizedString("extra displays connected",
                                                      comment: "profile match")
        }
    }
}

/// Editing writes the mutated profile through the store on every change; the
/// store re-validates, stamps `updatedAt` and persists atomically.
private struct ProfileBinding {
    var profile: Profile
    var store: ProfileStore

    private func mutate(_ body: (inout Profile) -> Void) {
        var updated = profile
        body(&updated)
        MainActor.assumeIsolated { _ = store.save(profile: updated) }
    }

    var name: Binding<String> {
        Binding(get: { profile.name }, set: { value in mutate { $0.name = value } })
    }

    var autoApply: Binding<Bool> {
        Binding(get: { profile.autoApply }, set: { value in mutate { $0.autoApply = value } })
    }

    func display(at index: Int) -> DisplayConfigBinding {
        DisplayConfigBinding(
            get: { profile.displays[index] },
            set: { value in
                mutate {
                    guard index < $0.displays.count else { return }
                    $0.displays[index] = value
                }
            },
            remove: {
                mutate {
                    guard index < $0.displays.count else { return }
                    $0.displays.remove(at: index)
                }
            }
        )
    }
}

/// Tri-state editors: `nil` stays «do not change» (docs/reference/data-model.md).
private struct DisplayConfigRow: View {
    let config: DisplayConfig
    var binding: DisplayConfigBinding
    @Environment(AppModel.self) private var model

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                tristate("Power", isOn: binding.enabled)
                tristate("Main", isOn: binding.isMain)
                modeEditor
                mirrorEditor
                levelEditor("Brightness", value: binding.brightness)
                levelEditor("Volume", value: binding.volume)
                originEditor
                Button("Remove Display", role: .destructive) { binding.remove() }
            }
            .padding(.vertical, 4)
        } label: {
            HStack(spacing: 6) {
                Text(resolvedName)
                if let note = rowNote {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var connected: DisplayState? {
        model.snapshot.displays.first { $0.identity == config.identity }
    }

    private var resolvedName: String {
        if let connected { return model.displayName(for: connected) }
        return config.identity.productName.isEmpty
            ? String(format: NSLocalizedString("Display %@", comment: "fallback display name"),
                     config.identity.key)
            : config.identity.productName
    }

    private var rowNote: String? {
        guard connected == nil else { return nil }
        return NSLocalizedString("not connected", comment: "profile row")
    }

    /// On / Off / don't change.
    @ViewBuilder
    private func tristate(_ title: String, isOn: Binding<Bool?>) -> some View {
        LabeledContent(title) {
            Picker(title, selection: isOn) {
                Text("Don’t change").tag(Bool?.none)
                Text("On").tag(Bool?.some(true))
                Text("Off").tag(Bool?.some(false))
            }
            .fixedSize()
        }
    }

    @ViewBuilder
    private var modeEditor: some View {
        LabeledContent("Mode") {
            if let connected {
                Picker("Mode", selection: binding.mode) {
                    Text("Don’t change").tag(ModeSpec?.none)
                    ForEach(catalogModes(for: connected), id: \.self) { spec in
                        Text(ModeText.describe(mode: spec)).tag(ModeSpec?.some(spec))
                    }
                }
                .fixedSize()
            } else if let mode = config.mode {
                Button(ModeText.describe(mode: mode) + " — "
                       + NSLocalizedString("clear", comment: "mode editor")) {
                    binding.mode.wrappedValue = nil
                }
            } else {
                Text("Don’t change")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var mirrorEditor: some View {
        LabeledContent("Mirror") {
            Picker("Mirror", selection: binding.mirrorOf) {
                Text("Don’t change").tag(MirrorSetting?.none)
                Text("Off").tag(MirrorSetting?.some(MirrorSetting.none))
                ForEach(model.snapshot.displays.filter {
                    $0.identity != config.identity && $0.cablePresent != false
                }) { other in
                    Text(model.displayName(for: other))
                        .tag(MirrorSetting?.some(.of(other.identity)))
                }
            }
            .fixedSize()
        }
    }

    @ViewBuilder
    private func levelEditor(_ title: String, value: Binding<Double?>) -> some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                Toggle(title, isOn: Binding(
                    get: { value.wrappedValue != nil },
                    set: { on in value.wrappedValue = on ? (value.wrappedValue ?? 1) : nil }
                ))
                .toggleStyle(.switch)
                Slider(value: Binding(
                    get: { value.wrappedValue ?? 1 },
                    set: { value.wrappedValue = $0 }
                ), in: 0 ... 1)
                .frame(width: 160)
                .disabled(value.wrappedValue == nil)
                Text("\(Int(((value.wrappedValue ?? 0) * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
            }
        }
    }

    @ViewBuilder
    private var originEditor: some View {
        LabeledContent("Position") {
            HStack(spacing: 8) {
                Toggle("Position", isOn: Binding(
                    get: { config.origin != nil },
                    set: { on in binding.origin.wrappedValue = on ? (config.origin ?? Point(x: 0, y: 0)) : nil }
                ))
                .toggleStyle(.switch)
                TextField("x", value: Binding(
                    get: { Int(config.origin?.x ?? 0) },
                    set: { binding.origin.wrappedValue = Point(x: Double($0),
                                                               y: config.origin?.y ?? 0) }
                ), format: .number)
                .frame(width: 70)
                .disabled(config.origin == nil)
                TextField("y", value: Binding(
                    get: { Int(config.origin?.y ?? 0) },
                    set: { binding.origin.wrappedValue = Point(x: config.origin?.x ?? 0,
                                                               y: Double($0)) }
                ), format: .number)
                .frame(width: 70)
                .disabled(config.origin == nil)
            }
        }
    }

    /// The picker offers each resolution once (fastest rate) plus the exact current
    /// set — a mode list with every rate is what the menu is for.
    private func catalogModes(for display: DisplayState) -> [ModeSpec] {
        let catalog = ModeCatalog(modes: display.availableModes, current: display.currentMode)
        var seen = Set<ResolutionKey>()
        var specs: [ModeSpec] = []
        for group in catalog.groups where seen.insert(group.key).inserted {
            if let mode = group.modes.first { specs.append(ModeSpec(mode: mode)) }
        }
        return specs
    }
}

/// A per-row mutation channel: read the current config, write a modified copy
/// back through the store.
private struct DisplayConfigBinding {
    // The closures run on the main actor (UI bindings); the store hop inside the
    // `set` closure asserts it.
    var get: () -> DisplayConfig
    var set: (DisplayConfig) -> Void
    var remove: () -> Void = {}

    private func mutate(_ body: (inout DisplayConfig) -> Void) {
        var config = get()
        body(&config)
        set(config)
    }

    var enabled: Binding<Bool?> {
        Binding(get: { get().enabled }, set: { value in mutate { $0.enabled = value } })
    }

    var isMain: Binding<Bool?> {
        Binding(get: { get().isMain }, set: { value in mutate { $0.isMain = value } })
    }

    var mode: Binding<ModeSpec?> {
        Binding(get: { get().mode }, set: { value in mutate { $0.mode = value } })
    }

    var mirrorOf: Binding<MirrorSetting?> {
        Binding(get: { get().mirrorOf }, set: { value in mutate { $0.mirrorOf = value } })
    }

    var brightness: Binding<Double?> {
        Binding(get: { get().brightness }, set: { value in mutate { $0.brightness = value } })
    }

    var volume: Binding<Double?> {
        Binding(get: { get().volume }, set: { value in mutate { $0.volume = value } })
    }

    var origin: Binding<Point?> {
        Binding(get: { get().origin }, set: { value in mutate { $0.origin = value } })
    }
}

/// Two-step destructive action, the same pattern as the menu list.
private struct DeleteConfirmButton: View {
    var action: () -> Void
    @State private var armed = false

    var body: some View {
        Button(armed
               ? NSLocalizedString("Delete?", comment: "confirm delete")
               : NSLocalizedString("Delete Profile", comment: "delete button")) {
            if armed {
                action()
            } else {
                armed = true
                Task {
                    try? await Task.sleep(for: .seconds(5))
                    armed = false
                }
            }
        }
        .tint(armed ? .red : nil)
    }
}
