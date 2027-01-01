import CoreGraphics
import Foundation
import Testing

@testable import DisplayCore

// MARK: - Fixtures shared by the phase 3 power tests

func makePowerDisplay(_ id: CGDirectDisplayID,
                      builtin: Bool = false,
                      active: Bool = true,
                      online: Bool = true,
                      asleep: Bool = false,
                      cablePresent: Bool? = nil,
                      power: PowerState = .on,
                      main: Bool = false,
                      mirrorOf: CGDirectDisplayID? = nil,
                      bounds: CGRect = .zero) -> DisplayState {
    DisplayState(id: id,
                 identity: DisplayIdentity(vendorID: builtin ? 0x610 : 0x1E6D, productID: id,
                                           serialNumber: id * 100, alphanumericSerial: nil, uuid: nil,
                                           isBuiltin: builtin, productName: "Test", manufactureYear: nil,
                                           manufactureWeek: nil, portHint: nil),
                 isOnline: online, isActive: active, isAsleep: asleep, powerState: power,
                 isMain: main,
                 mirrorOf: mirrorOf, bounds: bounds, rotation: 0,
                 currentMode: nil, availableModes: [],
                 cablePresent: cablePresent)
}

/// WindowServer's headless fallback: online, active, main — but no EDID at all
/// (the "display" CG invents when nothing is connected, hardware.md 2026-12-25).
func makePhantomDisplay(_ id: CGDirectDisplayID) -> DisplayState {
    DisplayState(id: id,
                 identity: DisplayIdentity(vendorID: 0, productID: 0, serialNumber: nil,
                                           alphanumericSerial: nil, uuid: nil, isBuiltin: false,
                                           productName: "", manufactureYear: nil, manufactureWeek: nil,
                                           portHint: nil),
                 isOnline: true, isActive: true, isAsleep: false, powerState: .on,
                 isMain: true, mirrorOf: nil, bounds: .zero, rotation: 0,
                 currentMode: nil, availableModes: [], cablePresent: false)
}

func makePowerRecord(_ display: DisplayState, method: PowerState = .offSkyLight,
                     savedBrightness: Double? = nil) -> DisabledDisplayRecord {
    DisabledDisplayRecord(identity: display.identity, lastDisplayID: display.id,
                          method: method, savedBrightness: savedBrightness)
}

func testSettings(_ suite: String) -> AppSettings {
    AppSettings(defaults: UserDefaults(suiteName: suite)!)
}

// MARK: - Result helpers (`Result<Void, _>` is not Equatable)

func isSuccess<T, E: Error>(_ result: Result<T, E>) -> Bool {
    if case .success = result { return true }
    return false
}

func isFailure<T, E: Error & Equatable>(_ result: Result<T, E>, _ error: E) -> Bool {
    if case .failure(let actual) = result { return actual == error }
    return false
}

// MARK: - Fakes

/// Records `setEnabled` calls; optionally reports itself unavailable or throws.
@MainActor
final class FakePowerController: PowerControlling {
    struct Call: Equatable {
        var enabled: Bool
        var displayID: CGDirectDisplayID
        var savedBrightness: Double?
    }

    var isAvailable: Bool
    var method: PowerMethod
    var error: Error?
    /// Display ids whose next N calls throw, then succeed again (transient CG errors).
    var failuresLeft: [CGDirectDisplayID: Int] = [:]
    private(set) var calls: [Call] = []

    init(isAvailable: Bool = true, method: PowerMethod = .skyLight) {
        self.isAvailable = isAvailable
        self.method = method
    }

    func setEnabled(_ enabled: Bool, display: DisplayState, in snapshot: SystemSnapshot,
                    saved: DisabledDisplayRecord?) throws {
        if let error { throw error }
        if let left = failuresLeft[display.id], left > 0 {
            failuresLeft[display.id] = left - 1
            throw DisplaySystemError.cgError(.cannotComplete)
        }
        calls.append(Call(enabled: enabled, displayID: display.id,
                          savedBrightness: saved?.savedBrightness))
    }

    func decorate(_ record: inout DisabledDisplayRecord, for display: DisplayState) {
        record.savedBrightness = 0.42
    }
}

@MainActor
final class FakeRegistry: DisabledDisplayRegistry {
    var records: [DisabledDisplayRecord] = []

    func record(for id: CGDirectDisplayID) -> DisabledDisplayRecord? {
        records.first { $0.lastDisplayID == id }
    }

    func record(matching identity: DisplayIdentity) -> DisabledDisplayRecord? {
        records.first { $0.identity == identity }
    }

    func add(_ record: DisabledDisplayRecord) {
        records.removeAll { $0.identity == record.identity }
        records.append(record)
    }

    @discardableResult
    func remove(identity: DisplayIdentity) -> DisabledDisplayRecord? {
        guard let index = records.firstIndex(where: { $0.identity == identity }) else { return nil }
        return records.remove(at: index)
    }

    func removeAll() { records = [] }
    func updateDisplayID(_ id: CGDirectDisplayID, for identity: DisplayIdentity) {}
    func reconcile(with snapshot: SystemSnapshot) {}
}

final class FakePanelBrightness: PanelBrightness, @unchecked Sendable {
    struct Call: Equatable {
        var id: CGDirectDisplayID
        var value: Float
    }

    var isAvailable = true
    var failSet = false
    var canChange = true
    var values: [CGDirectDisplayID: Float] = [:]
    private(set) var setCalls: [Call] = []

    func brightness(for id: CGDirectDisplayID) -> Float? { values[id] }
    func canChangeBrightness(for id: CGDirectDisplayID) -> Bool { canChange }

    @discardableResult
    func setBrightness(_ value: Float, for id: CGDirectDisplayID) -> Bool {
        if failSet { return false }
        setCalls.append(Call(id: id, value: value))
        values[id] = value
        return true
    }
}
