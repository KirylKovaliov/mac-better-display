import DisplayCore
import SwiftUI

/// «About» tab (docs/phases/07 §7.8): version, repository, license, and the
/// diagnostics export of phase 8 (§8.4).
struct AboutTab: View {
    @Environment(AppModel.self) private var model
    @State private var exporting = false
    @State private var exportStatus: String?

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
            Section("Diagnostics") {
                HStack(spacing: 10) {
                    Button(exporting
                           ? NSLocalizedString("Collecting…", comment: "diagnostics export in flight")
                           : NSLocalizedString("Export Diagnostics…", comment: "about tab")) {
                        export()
                    }
                    .disabled(exporting)
                    if let exportStatus {
                        Text(exportStatus)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Text("Saves a JSON report: versions, displays without serial numbers, private API availability, DDC services and recent log lines.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func export() {
        exporting = true
        exportStatus = nil
        Task {
            defer { exporting = false }
            switch await model.exportDiagnostics() {
            case .saved(let url):
                exportStatus = String(format: NSLocalizedString("Saved: %@", comment: "diagnostics saved"),
                                      url.path)
            case .cancelled:
                break
            case .failed(let message):
                exportStatus = message
            }
        }
    }
}
