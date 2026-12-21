import CoreGraphics
import DisplayCore
import Foundation

/// JSON for the menu action «Скопировать диагностику» (docs/phases/01-inventory-and-spikes.md,
/// task 1.3). Lives in the app: DisplayCore hands out data, the app serializes it for humans.
/// Serials must never appear — the snapshot is passed through `SystemSnapshot.redacted()` first.
enum DiagnosticsExporter {
    private struct Payload: Encodable {
        var capturedAt: Date
        var lidClosed: Bool
        var powerSource: String
        var displays: [DisplayEntry]
    }

    private struct DisplayEntry: Encodable {
        var id: String
        var name: String
        var identityKey: String
        var vendorID: String
        var productID: String
        var uuid: String?
        var isBuiltin: Bool
        var isOnline: Bool
        var isActive: Bool
        var isMain: Bool
        var powerState: String
        var mirrorOf: String?
        var bounds: Bounds
        var rotation: Double
        var currentMode: DisplayMode?
        var availableModes: [DisplayMode]

        struct Bounds: Encodable {
            var x: Double
            var y: Double
            var width: Double
            var height: Double
        }
    }

    /// - Parameter name: app-side name for a display (name chain from `AppModel`).
    static func json(snapshot: SystemSnapshot, name: (DisplayState) -> String) -> String {
        let redacted = snapshot.redacted()
        let payload = Payload(
            capturedAt: redacted.capturedAt,
            lidClosed: redacted.lidClosed,
            powerSource: redacted.powerSource.rawValue,
            displays: redacted.displays.map { display in
                DisplayEntry(
                    id: hexID(display.id),
                    name: name(display),
                    identityKey: display.identity.key,
                    vendorID: hex(display.identity.vendorID),
                    productID: hex(display.identity.productID),
                    uuid: display.identity.uuid,
                    isBuiltin: display.identity.isBuiltin,
                    isOnline: display.isOnline,
                    isActive: display.isActive,
                    isMain: display.isMain,
                    powerState: display.powerState.rawValue,
                    mirrorOf: display.mirrorOf.map(hexID),
                    bounds: .init(x: display.bounds.origin.x, y: display.bounds.origin.y,
                                  width: display.bounds.width, height: display.bounds.height),
                    rotation: display.rotation,
                    currentMode: display.currentMode,
                    availableModes: display.availableModes
                )
            }
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            return String(decoding: try encoder.encode(payload), as: UTF8.self)
        } catch {
            return "{\"error\":\"diagnostics encoding failed\"}"
        }
    }

    private static func hexID(_ id: UInt32) -> String {
        "0x" + String(id, radix: 16, uppercase: true)
    }

    private static func hex(_ value: UInt32) -> String {
        "0x" + String(value, radix: 16, uppercase: true)
    }
}
