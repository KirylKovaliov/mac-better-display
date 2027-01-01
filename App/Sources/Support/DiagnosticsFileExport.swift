import AppKit
import DisplayCore
import Foundation
import OSLog
import UniformTypeIdentifiers

/// Diagnostics file export (docs/phases/08-polish-and-release.md, task 8.4): the
/// report data comes from `Diagnostics` (DisplayCore), we add the log tail and
/// write the JSON through a save panel. The phase-1 `DiagnosticsExporter` stays
/// for the menu's «Copy Diagnostics» clipboard action; this one writes the file.
enum DiagnosticsFileExport {
    case saved(URL)
    case cancelled
    case failed(String)
}

/// The last hours of our own subsystem, read from the process' log store.
/// Serials were logged with `privacy: .private` and come out as `<private>` —
/// the export stays safe (CLAUDE.md «Repository»).
enum DiagnosticsLogs {
    private static let subsystem = "MacBetterDisplay"

    static func recent(hours: Double = 2) -> [String] {
        let cutoff = Date().addingTimeInterval(-hours * 3600)
        let formatter = ISO8601DateFormatter()
        var lines: [String] = []
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier),
              let entries = try? store.getEntries(at: store.position(date: cutoff)) else {
            return []
        }
        for entry in entries {
            guard let log = entry as? OSLogEntryLog, log.subsystem == subsystem else { continue }
            lines.append("\(formatter.string(from: log.date)) [\(log.category)] "
                         + "[\(String(describing: log.level))] \(log.composedMessage)")
        }
        return lines
    }
}

@MainActor
enum DiagnosticsFileExporter {
    static func export(report: Diagnostics.Report) async -> DiagnosticsFileExport {
        let data: Data
        do {
            data = try Diagnostics.serialize(report)
        } catch {
            Log.settings.error("diagnostics: serialize failed: \(String(describing: error), privacy: .public)")
            return .failed(String(describing: error))
        }

        let stamp = fileNameStamp()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "MacBetterDisplay-Diagnostics-\(stamp).json"
        let response = await withCheckedContinuation { (continuation: CheckedContinuation<NSApplication.ModalResponse, Never>) in
            panel.begin { continuation.resume(returning: $0) }
        }
        guard response == .OK, let url = panel.url else { return .cancelled }
        do {
            try data.write(to: url)
            Log.settings.info("diagnostics exported to \(url.lastPathComponent, privacy: .public)")
            return .saved(url)
        } catch {
            return .failed(String(describing: error))
        }
    }

    /// File-name-safe timestamp (`20270101-142530`, local time).
    private static func fileNameStamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: .now)
    }
}
