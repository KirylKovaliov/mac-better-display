import SwiftUI

/// Placeholder panes while tasks 7.4–7.6 land one commit at a time.
private struct UnderConstruction: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "hammer")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("This tab is under construction")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ArrangementTab: View {
    var body: some View { UnderConstruction() }
}

struct ProfilesTab: View {
    var body: some View { UnderConstruction() }
}

struct RulesTab: View {
    var body: some View { UnderConstruction() }
}
