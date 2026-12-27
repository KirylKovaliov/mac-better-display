import DisplayCore
import SwiftUI

/// «Rules» tab (docs/phases/07 §7.6): event → optional condition → profile.
/// The engine consumes these from the store; here we only edit them.
struct RulesTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let rules = model.profileStore.rules
        VStack(spacing: 0) {
            if rules.isEmpty {
                ContentUnavailableView("No rules yet", systemImage: "bolt",
                                       description: Text("Auto-apply already covers the common «the desk changed» case; rules fire on lid, power and wake events."))
                    .frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach(rules) { rule in
                        RuleRow(rule: rule)
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            model.profileStore.deleteRule(id: rules[index].id)
                        }
                    }
                }
                .listStyle(.inset)
            }
            HStack {
                Button {
                    addRule()
                } label: {
                    Label("Add Rule", systemImage: "plus")
                }
                .padding()
                Spacer()
            }
        }
    }

    private func addRule() {
        let firstProfile = model.profileStore.profiles.first
        let rule = TriggerRule(event: .displaySetChanged,
                               profileID: firstProfile?.id ?? UUID())
        _ = model.profileStore.save(rule: rule)
    }
}

private struct RuleRow: View {
    @Environment(AppModel.self) private var model
    let rule: TriggerRule

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Toggle("Rule", isOn: enabledBinding)
                    .toggleStyle(.switch)
                    .labelsHidden()
                Picker("Event", selection: eventBinding) {
                    ForEach(TriggerEvent.allCases, id: \.self) { event in
                        Text(label(for: event)).tag(event)
                    }
                }
                .fixedSize()
                Text("→")
                    .foregroundStyle(.secondary)
                Picker("Profile", selection: profileBinding) {
                    ForEach(model.profileStore.profiles) { profile in
                        Text(profile.name).tag(Optional(profile.id))
                    }
                }
                .frame(minWidth: 160)
                DeleteConfirmButton { model.profileStore.deleteRule(id: rule.id) }
            }
            conditionEditor
        }
        .padding(.vertical, 4)
    }

    // MARK: - Condition

    @ViewBuilder
    private var conditionEditor: some View {
        let known = knownDisplays
        Picker("Condition", selection: conditionKindBinding) {
            Text("Always").tag(ConditionKind.always)
            Text("If displays are connected").tag(ConditionKind.present)
            Text("If displays are absent").tag(ConditionKind.absent)
        }
        .pickerStyle(.segmented)
        .fixedSize()
        if kind != .always {
            Flowing {
                ForEach(Array(known.enumerated()), id: \.element.key) { _, identity in
                    Toggle(label(for: identity),
                           isOn: selectedBinding(for: identity))
                        .toggleStyle(.button)
                }
            }
        }
    }

    private enum ConditionKind { case always, present, absent }

    private var kind: ConditionKind {
        switch rule.condition {
        case .none: .always
        case .displaysPresent: .present
        case .displaysAbsent: .absent
        }
    }

    private var selectedIdentities: [DisplayIdentity] {
        switch rule.condition {
        case .displaysPresent(let identities), .displaysAbsent(let identities): identities
        case .none: []
        }
    }

    private var knownDisplays: [DisplayIdentity] {
        var seen = Set<String>()
        var result: [DisplayIdentity] = []
        for identity in model.snapshot.displays.map(\.identity)
            + model.profileStore.profiles.flatMap { $0.displays }.map(\.identity) {
            if seen.insert(identity.key).inserted { result.append(identity) }
        }
        return result
    }

    private func label(for identity: DisplayIdentity) -> String {
        if let connected = model.snapshot.displays.first(where: { $0.identity == identity }) {
            return model.displayName(for: connected)
        }
        return identity.productName.isEmpty ? identity.key : identity.productName
    }

    // MARK: - Bindings

    private func mutate(_ body: (inout TriggerRule) -> Void) {
        var updated = rule
        body(&updated)
        _ = model.profileStore.save(rule: updated)
    }

    private var enabledBinding: Binding<Bool> {
        Binding(get: { rule.isEnabled }, set: { value in mutate { $0.isEnabled = value } })
    }

    private var eventBinding: Binding<TriggerEvent> {
        Binding(get: { rule.event }, set: { value in mutate { $0.event = value } })
    }

    private var profileBinding: Binding<UUID?> {
        Binding(
            get: { rule.profileID },
            set: { value in if let value { mutate { $0.profileID = value } } }
        )
    }

    private var conditionKindBinding: Binding<ConditionKind> {
        Binding(
            get: { kind },
            set: { value in
                mutate {
                    switch value {
                    case .always: $0.condition = nil
                    case .present: $0.condition = .displaysPresent(selectedIdentities)
                    case .absent: $0.condition = .displaysAbsent(selectedIdentities)
                    }
                }
            }
        )
    }

    private func selectedBinding(for identity: DisplayIdentity) -> Binding<Bool> {
        Binding(
            get: { selectedIdentities.contains(identity) },
            set: { on in
                var list = selectedIdentities
                if on {
                    if !list.contains(identity) { list.append(identity) }
                } else {
                    list.removeAll { $0 == identity }
                }
                mutate {
                    switch $0.condition {
                    case .displaysPresent: $0.condition = .displaysPresent(list)
                    case .displaysAbsent: $0.condition = .displaysAbsent(list)
                    case .none: break
                    }
                }
            }
        )
    }

    private func label(for event: TriggerEvent) -> String {
        switch event {
        case .displaySetChanged: NSLocalizedString("Display set changed", comment: "rule event")
        case .lidOpened: NSLocalizedString("Lid opened", comment: "rule event")
        case .lidClosed: NSLocalizedString("Lid closed", comment: "rule event")
        case .powerAC: NSLocalizedString("Plugged into power", comment: "rule event")
        case .powerBattery: NSLocalizedString("Running on battery", comment: "rule event")
        case .wake: NSLocalizedString("Wake", comment: "rule event")
        case .appLaunch: NSLocalizedString("App launched", comment: "rule event")
        }
    }
}

/// A wrapping row for the identity toggles.
private struct Flowing: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        return layout(width: width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        let result = layout(width: bounds.width, subviews: subviews)
        for (index, position) in result.positions.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + position.x,
                                              y: bounds.minY + position.y),
                                  proposal: .unspecified)
        }
    }

    private func layout(width: CGFloat, subviews: Subviews) -> (size: CGSize, positions: [CGPoint]) {
        var positions: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 {
                x = 0
                y += rowHeight + 6
                rowHeight = 0
            }
            positions.append(CGPoint(x: x, y: y))
            x += size.width + 6
            rowHeight = max(rowHeight, size.height)
            maxWidth = max(maxWidth, x)
        }
        return (CGSize(width: maxWidth, height: y + rowHeight), positions)
    }
}

/// Two-step destructive action shared with the Profiles tab.
private struct DeleteConfirmButton: View {
    var action: () -> Void
    @State private var armed = false

    var body: some View {
        Button {
            if armed {
                action()
            } else {
                armed = true
                Task {
                    try? await Task.sleep(for: .seconds(5))
                    armed = false
                }
            }
        } label: {
            Image(systemName: armed ? "exclamationmark.trash" : "trash")
                .foregroundStyle(armed ? Color.red : Color.secondary)
        }
        .buttonStyle(.borderless)
        .help(Text(armed ? NSLocalizedString("Delete?", comment: "confirm delete")
                         : NSLocalizedString("Delete Rule", comment: "delete rule")))
    }
}
