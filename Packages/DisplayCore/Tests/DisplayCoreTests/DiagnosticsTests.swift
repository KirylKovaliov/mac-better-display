import Foundation
import Testing

@testable import DisplayCore

/// Diagnostics export (docs/phases/08-polish-and-release.md, task 8.4). The core of
/// the contract: the serialized report must never carry display serial numbers.
struct DiagnosticsTests {
    private static let app = Diagnostics.App(
        name: "MacBetterDisplay", version: "0.1", build: "1",
        bundleID: "dev.local.MacBetterDisplay", executablePath: "/Applications/MacBetterDisplay.app",
        fromApplications: true, macOS: "27.3"
    )

    private struct SecretResolver: SymbolResolver {
        func resolve(_ name: String, in library: PrivateLibrary) -> UnsafeMutableRawPointer? {
            name.hasPrefix("IOAV") ? UnsafeMutableRawPointer(bitPattern: 1) : nil
        }
    }

    private func identity() -> DisplayIdentity {
        DisplayIdentity(vendorID: 0x1E6D, productID: 0x2CFC, serialNumber: 0xDEAD_BEEF,
                        alphanumericSerial: "LG7SERIAL99", uuid: "SECRET-UUID-42",
                        isBuiltin: false, productName: "LG HDR 4K", manufactureYear: nil,
                        manufactureWeek: nil, portHint: "dispext0")
    }

    @Test func reportCarriesNoSerials() throws {
        let state = DisplayState(id: 3, identity: identity(), isOnline: true, isActive: true,
                                 powerState: .on, isMain: true, mirrorOf: nil,
                                 bounds: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                                 rotation: 0, currentMode: nil, availableModes: [])
        let record = DisabledDisplayRecord(identity: identity(), lastDisplayID: 3,
                                           method: .offSkyLight)
        let report = Diagnostics.Report(
            capturedAt: .now, app: Self.app, settings: ["powerMethod": "auto"],
            displays: Diagnostics.entries(from: SystemSnapshot(displays: [state])),
            disabledRecords: Diagnostics.records([record]),
            symbols: Diagnostics.symbols(using: SecretResolver()),
            ddcServices: [], profiles: [], ruleCount: 0, logs: ["one", "two"]
        )

        let json = String(decoding: try Diagnostics.serialize(report), as: UTF8.self)
        #expect(!json.contains("serialNumber") && !json.contains("alphanumericSerial"))
        #expect(!json.contains("SECRET-UUID-42"))
        #expect(!json.contains("LG7SERIAL99"))
        #expect(!json.lowercased().contains("deadbeef"))
        #expect(!json.contains("3735928559"))  // 0xDEADBEEF in decimal
    }

    @Test func entriesMapTheUsefulState() {
        var state = makePowerDisplay(3, cablePresent: false, power: .offSkyLight)
        state.identity.portHint = "dispext1"
        let entries = Diagnostics.entries(from: SystemSnapshot(displays: [state]))

        #expect(entries.count == 1)
        let entry = entries[0]
        #expect(entry.displayID == "0x3")
        #expect(entry.powerState == "offSkyLight")
        #expect(entry.isLit == false)
        #expect(entry.cablePresent == false)
        #expect(entry.identity.portHint == "dispext1")
        #expect(entry.mirrorOf == nil)
    }

    @Test func symbolsReportPerResolver() {
        let statuses = Diagnostics.symbols(using: SecretResolver())
        #expect(statuses.count == PrivateSymbol.all.count)
        for status in statuses {
            #expect(status.present == status.name.hasPrefix("IOAV"))
        }
    }

    @Test func dumpSkipsSerialBearingKeys() {
        let settings = testSettings("mbd.tests.diagnostics.dump")
        settings.set(20.0, forKey: AppSettings.Key.confirmTimeoutSeconds)
        settings.set("auto", forKey: AppSettings.Key.powerMethod)
        settings.set(#"{"1e6d:2cfc:3735928559":"My LG"}"#, forKey: AppSettings.Key.displayAliases)
        settings.set("[{\"identity\":{\"serialNumber\":3735928559}}]",
                     forKey: AppSettings.Key.disabledDisplays)

        let dump = settings.diagnosticDump()
        #expect(dump[AppSettings.Key.confirmTimeoutSeconds] != nil)
        #expect(dump[AppSettings.Key.powerMethod] == "auto")
        #expect(dump[AppSettings.Key.displayAliases] == nil)
        #expect(dump[AppSettings.Key.disabledDisplays] == nil)
    }
}
