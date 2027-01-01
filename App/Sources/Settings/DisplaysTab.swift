import DisplayCore
import SwiftUI

/// «Displays» tab (docs/phases/07 §7.3): per-display alias, brightness control
/// override, DDC test, and the read-only inventory details.
struct DisplaysTab: View {
    @Environment(AppModel.self) private var model
    @State private var selectedKey: String?

    var body: some View {
        let displays = model.snapshot.displays
        // Plain HStack master-detail, not `NavigationSplitView`: the Settings scene
        // already hosts content in its own split view, and a nested one makes the
        // window's toolbar geometry unstable — clicks on the tab bar land on the
        // wrong tab once the sidebar appears (user report 2027-01-01).
        HStack(spacing: 0) {
            List(selection: $selectedKey) {
                ForEach(displays, id: \.identity.key) { display in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.displayName(for: display))
                        if display.powerState != .on {
                            Text("Disabled")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tag(display.identity.key)
                }
            }
            .listStyle(.sidebar)
            .frame(width: 210)

            Divider()

            Group {
                if let display = displays.first(where: { $0.identity.key == selectedKey })
                    ?? displays.first {
                    DisplayDetail(display: display)
                        .id(display.identity.key)  // per-display probe state
                } else {
                    ContentUnavailableView("No displays found", systemImage: "display")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct DisplayDetail: View {
    @Environment(AppModel.self) private var model
    let display: DisplayState
    @State private var probeText: String?
    @State private var probing = false

    var body: some View {
        Form {
            Section("Name") {
                TextField("Alias", text: aliasBinding,
                          prompt: Text(model.displayName(for: display)))
                Text("Shown in the menu and the window instead of the system name.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("Brightness") {
                Picker("Control", selection: methodBinding) {
                    Text("Automatic").tag(Optional<BrightnessMethod>.none)
                    Text("DDC").tag(Optional<BrightnessMethod>.some(.ddc))
                    Text("System").tag(Optional<BrightnessMethod>.some(.displayServices))
                    Text("Software").tag(Optional<BrightnessMethod>.some(.gamma))
                }
                .disabled(display.powerState != .on)
                Text(String(format: NSLocalizedString("Currently: %@", comment: "brightness method"),
                            methodLabel))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Button(probing
                           ? NSLocalizedString("Testing…", comment: "DDC test in flight")
                           : NSLocalizedString("Test DDC", comment: "displays tab")) {
                        test()
                    }
                    .disabled(probing || display.powerState != .on)
                    if let probeText {
                        Text(probeText)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }
            if display.identity.isBuiltin {
                Section("Power") {
                    Picker("Switch off using", selection: powerBinding) {
                        Text("Automatic").tag(PowerMethod.auto)
                        Text("System").tag(PowerMethod.skyLight)
                        Text("Mirror and dim").tag(PowerMethod.mirrorDim)
                    }
                    Text("Applies to switching any display off.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Details") {
                LabeledContent("Vendor:Product", value: Self.hex(display.identity))
                LabeledContent("Resolution", value: display.currentMode.map(ModeText.describe) ?? "—")
                if let port = display.identity.portHint, !port.isEmpty {
                    LabeledContent("Port", value: port)
                }
                LabeledContent("DDC", value: ddcSummary)
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private static func hex(_ identity: DisplayIdentity) -> String {
        String(format: "0x%04X:0x%04X", identity.vendorID, identity.productID)
    }

    private var ddcSummary: String {
        guard let ddc = display.capabilities.ddc else {
            return NSLocalizedString("not available", comment: "capabilities line")
        }
        var parts: [String] = []
        if ddc.brightness != nil { parts.append(NSLocalizedString("brightness", comment: "capabilities line")) }
        if ddc.volume != nil { parts.append(NSLocalizedString("volume", comment: "capabilities line")) }
        if ddc.mute != nil { parts.append(NSLocalizedString("mute", comment: "capabilities line")) }
        return parts.isEmpty
            ? NSLocalizedString("connected, no known controls", comment: "capabilities line")
            : parts.joined(separator: ", ")
    }

    private var aliasBinding: Binding<String> {
        Binding(
            get: { model.displayAliases[display.identity.key] ?? "" },
            set: { model.setAlias($0, for: display.identity) }
        )
    }

    /// `nil` selection means «automatic» and clears the override.
    private var methodBinding: Binding<BrightnessMethod?> {
        Binding(
            get: { model.brightnessMethodOverride(for: display.identity) },
            set: { model.setBrightnessMethodOverride($0, for: display.identity) }
        )
    }

    private var methodLabel: String {
        switch model.brightnessMethod(for: display) {
        case .ddc: NSLocalizedString("DDC", comment: "brightness method badge")
        case .displayServices: NSLocalizedString("System", comment: "brightness method badge")
        case .gamma: NSLocalizedString("Software", comment: "brightness method badge")
        case .none: NSLocalizedString("none", comment: "brightness method")
        }
    }

    private var powerBinding: Binding<PowerMethod> {
        Binding(get: { model.powerMethod }, set: { model.powerMethod = $0 })
    }

    private func test() {
        probing = true
        probeText = nil
        Task {
            let result = await model.probeDDC(for: display)
            probing = false
            switch result {
            case .ok(let value):
                probeText = String(format: NSLocalizedString("Brightness: %1$d of %2$d",
                                                             comment: "DDC test result"),
                                   Int(value.current), Int(value.max))
            case .noChannel:
                probeText = NSLocalizedString("No DDC channel for this display",
                                              comment: "DDC test result")
            case .failed(let error):
                probeText = String(format: NSLocalizedString("Failed: %@", comment: "DDC test result"),
                                   error)
            }
        }
    }
}
