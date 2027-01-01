import CoreGraphics
import Foundation

/// Diagnostics export (docs/phases/08-polish-and-release.md, task 8.4): DisplayCore
/// builds a data-only JSON document, the app collects log lines and writes the file.
///
/// **Serial numbers never leave the machine.** Every `DisplayIdentity` goes through
/// `sanitized(_:)`, and `AppSettings.diagnosticDump()` skips the `key`-based
/// dictionaries and `disabledDisplays` — `DisplayIdentity.key` embeds the serial.
/// `DiagnosticsTests` asserts the absence of the raw values in the serialized JSON.
public enum Diagnostics {
    public static let schemaVersion = 1

    // MARK: - Identity

    /// The non-personal half of `DisplayIdentity`: vendor:product, name, port.
    public struct Identity: Codable, Sendable, Equatable {
        public var vendorID: String      // hex, "0x1E3D"
        public var productID: String
        public var isBuiltin: Bool
        public var productName: String
        public var portHint: String?

        public init(vendorID: String, productID: String, isBuiltin: Bool,
                    productName: String, portHint: String?) {
            self.vendorID = vendorID
            self.productID = productID
            self.isBuiltin = isBuiltin
            self.productName = productName
            self.portHint = portHint
        }
    }

    public static func sanitized(_ identity: DisplayIdentity) -> Identity {
        Identity(vendorID: hex(identity.vendorID), productID: hex(identity.productID),
                 isBuiltin: identity.isBuiltin, productName: identity.productName,
                 portHint: identity.portHint)
    }

    // MARK: - Sections

    public struct Mode: Codable, Sendable, Equatable {
        public var width: Int
        public var height: Int
        public var pixelWidth: Int
        public var pixelHeight: Int
        public var refreshRate: Double
        public var isHiDPI: Bool
        public var isNative: Bool

        public init(_ mode: DisplayMode) {
            width = mode.width
            height = mode.height
            pixelWidth = mode.pixelWidth
            pixelHeight = mode.pixelHeight
            refreshRate = mode.refreshRate
            isHiDPI = mode.isHiDPI
            isNative = mode.isNative
        }
    }

    public struct Display: Codable, Sendable, Equatable {
        public var displayID: String              // hex CGDirectDisplayID
        public var identity: Identity
        public var powerState: String             // `PowerState` raw value
        public var online: Bool
        public var active: Bool
        public var asleep: Bool
        public var isLit: Bool
        public var main: Bool
        public var mirrorOf: String?              // hex
        public var cablePresent: Bool?
        public var bounds: Rect
        public var rotation: Double
        public var mode: Mode?
        public var modeCount: Int
        public var brightnessMethod: String       // `BrightnessMethod` raw value
        public var ddcFeatures: [String]          // "brightness", "volume"…
        public var canDisable: Bool

        public struct Rect: Codable, Sendable, Equatable {
            public var x: Double
            public var y: Double
            public var width: Double
            public var height: Double

            public init(x: Double, y: Double, width: Double, height: Double) {
                self.x = x
                self.y = y
                self.width = width
                self.height = height
            }
        }

        public init(displayID: String, identity: Identity, powerState: String, online: Bool,
                    active: Bool, asleep: Bool, isLit: Bool, main: Bool, mirrorOf: String?,
                    cablePresent: Bool?, bounds: Rect, rotation: Double, mode: Mode?,
                    modeCount: Int, brightnessMethod: String, ddcFeatures: [String],
                    canDisable: Bool) {
            self.displayID = displayID
            self.identity = identity
            self.powerState = powerState
            self.online = online
            self.active = active
            self.asleep = asleep
            self.isLit = isLit
            self.main = main
            self.mirrorOf = mirrorOf
            self.cablePresent = cablePresent
            self.bounds = bounds
            self.rotation = rotation
            self.mode = mode
            self.modeCount = modeCount
            self.brightnessMethod = brightnessMethod
            self.ddcFeatures = ddcFeatures
            self.canDisable = canDisable
        }
    }

    public static func entries(from snapshot: SystemSnapshot) -> [Display] {
        snapshot.displays.map { state in
            var features: [String] = []
            if let ddc = state.capabilities.ddc {
                if ddc.brightness != nil { features.append("brightness") }
                if ddc.contrast != nil { features.append("contrast") }
                if ddc.volume != nil { features.append("volume") }
                if ddc.mute != nil { features.append("mute") }
                if ddc.inputSource != nil { features.append("inputSource") }
            }
            return Display(
                displayID: hex(state.id),
                identity: sanitized(state.identity),
                powerState: state.powerState.rawValue,
                online: state.isOnline,
                active: state.isActive,
                asleep: state.isAsleep,
                isLit: state.isLit,
                main: state.isMain,
                mirrorOf: state.mirrorOf.map(hex),
                cablePresent: state.cablePresent,
                bounds: .init(x: state.bounds.origin.x, y: state.bounds.origin.y,
                              width: state.bounds.width, height: state.bounds.height),
                rotation: state.rotation,
                mode: state.currentMode.map(Mode.init),
                modeCount: state.availableModes.count,
                brightnessMethod: state.capabilities.brightnessMethod.rawValue,
                ddcFeatures: features,
                canDisable: state.capabilities.canDisable
            )
        }
    }

    public struct Record: Codable, Sendable, Equatable {
        public var identity: Identity
        public var lastDisplayID: String          // hex
        public var method: String                 // `PowerState` raw value
        public var savedWasMain: Bool
        public var disabledAt: Date

        public init(identity: Identity, lastDisplayID: String, method: String,
                    savedWasMain: Bool, disabledAt: Date) {
            self.identity = identity
            self.lastDisplayID = lastDisplayID
            self.method = method
            self.savedWasMain = savedWasMain
            self.disabledAt = disabledAt
        }
    }

    public static func records(_ records: [DisabledDisplayRecord]) -> [Record] {
        records.map {
            Record(identity: sanitized($0.identity), lastDisplayID: hex($0.lastDisplayID),
                   method: $0.method.rawValue, savedWasMain: $0.savedWasMain,
                   disabledAt: $0.disabledAt)
        }
    }

    public struct SymbolStatus: Codable, Sendable, Equatable {
        public var library: String
        public var name: String
        public var present: Bool

        public init(library: String, name: String, present: Bool) {
            self.library = library
            self.name = name
            self.present = present
        }
    }

    public static func symbols(using resolver: any SymbolResolver) -> [SymbolStatus] {
        PrivateSymbol.all.map {
            SymbolStatus(library: String(describing: $0.library), name: $0.name,
                         present: resolver.resolve($0.name, in: $0.library) != nil)
        }
    }

    public struct Service: Codable, Sendable, Equatable {
        public var path: String
        public var portToken: String?

        public init(path: String, portToken: String?) {
            self.path = path
            self.portToken = portToken
        }
    }

    public struct ProfileSummary: Codable, Sendable, Equatable {
        public var name: String
        public var autoApply: Bool
        public var displayCount: Int

        public init(name: String, autoApply: Bool, displayCount: Int) {
            self.name = name
            self.autoApply = autoApply
            self.displayCount = displayCount
        }
    }

    public static func profiles(_ profiles: [Profile]) -> [ProfileSummary] {
        profiles.map {
            ProfileSummary(name: $0.name, autoApply: $0.autoApply, displayCount: $0.displays.count)
        }
    }

    public struct App: Codable, Sendable, Equatable {
        public var name: String
        public var version: String
        public var build: String
        public var bundleID: String
        public var executablePath: String
        /// Running from `/Applications/` — the only location where launch at login works (8.1).
        public var fromApplications: Bool
        public var macOS: String

        public init(name: String, version: String, build: String, bundleID: String,
                    executablePath: String, fromApplications: Bool, macOS: String) {
            self.name = name
            self.version = version
            self.build = build
            self.bundleID = bundleID
            self.executablePath = executablePath
            self.fromApplications = fromApplications
            self.macOS = macOS
        }
    }

    // MARK: - Report

    public struct Report: Codable, Sendable {
        public var schemaVersion: Int
        public var capturedAt: Date
        public var app: App
        public var settings: [String: String]
        public var displays: [Display]
        public var disabledRecords: [Record]
        public var symbols: [SymbolStatus]
        public var ddcServices: [Service]
        public var profiles: [ProfileSummary]
        public var ruleCount: Int
        public var logs: [String]

        public init(capturedAt: Date, app: App, settings: [String: String],
                    displays: [Display], disabledRecords: [Record], symbols: [SymbolStatus],
                    ddcServices: [Service], profiles: [ProfileSummary], ruleCount: Int,
                    logs: [String]) {
            schemaVersion = Diagnostics.schemaVersion
            self.capturedAt = capturedAt
            self.app = app
            self.settings = settings
            self.displays = displays
            self.disabledRecords = disabledRecords
            self.symbols = symbols
            self.ddcServices = ddcServices
            self.profiles = profiles
            self.ruleCount = ruleCount
            self.logs = logs
        }
    }

    public static func serialize(_ report: Report) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(report)
    }

    // MARK: - Helpers

    static func hex(_ value: UInt32) -> String { "0x" + String(value, radix: 16) }
}
