import SwiftUI

/// «About» tab (docs/phases/07 §7.8): version, repository, license. The
/// diagnostics export arrives with phase 8.
struct AboutTab: View {
    private static let repositoryURL = URL(string: "https://github.com/KirylKovaliov/mac-better-display")!

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0.0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Version", value: version)
                LabeledContent("macOS", value: ProcessInfo.processInfo.operatingSystemVersionString)
                Link("Repository", destination: Self.repositoryURL)
            }
            Section("License") {
                Text("MacBetterDisplay is published under the MIT license. Bundled third-party notices: THIRD_PARTY_NOTICES.md.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
