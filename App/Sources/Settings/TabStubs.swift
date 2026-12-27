import SwiftUI

/// Placeholder panes until task 7.5/7.6 land.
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

struct ProfilesTab: View {
    var body: some View { UnderConstruction() }
}

struct RulesTab: View {
    var body: some View { UnderConstruction() }
}
