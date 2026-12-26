import CoreGraphics
import Foundation

/// The three transfer-table curves of one display, each 0…1 per entry.
public struct GammaTables: Sendable, Equatable {
    public var red: [Float]
    public var green: [Float]
    public var blue: [Float]

    public init(red: [Float], green: [Float], blue: [Float]) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public var count: Int { min(red.count, min(green.count, blue.count)) }
}

/// Reading and writing display transfer tables (production: CoreGraphics; tests: fakes).
public protocol GammaControlling: Sendable {
    func transferTable(for id: CGDirectDisplayID) -> GammaTables?
    func setTransferTable(_ tables: GammaTables, for id: CGDirectDisplayID) -> Bool
    /// Global restore of the system color management (app termination).
    func restoreColorSync()
}

public struct CGGammaControl: GammaControlling {
    private static let tableSize = 256

    public init() {}

    public func transferTable(for id: CGDirectDisplayID) -> GammaTables? {
        let size = Self.tableSize
        var red = [Float](repeating: 0, count: size)
        var green = [Float](repeating: 0, count: size)
        var blue = [Float](repeating: 0, count: size)
        var actual: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, UInt32(size), &red, &green, &blue, &actual) == .success,
              actual > 1 else { return nil }
        let n = Int(min(actual, UInt32(size)))
        return GammaTables(red: Array(red.prefix(n)), green: Array(green.prefix(n)),
                           blue: Array(blue.prefix(n)))
    }

    public func setTransferTable(_ tables: GammaTables, for id: CGDirectDisplayID) -> Bool {
        guard tables.count > 1 else { return false }
        let n = UInt32(tables.count)
        func clamped(_ values: [Float]) -> [Float] {
            values.map { min(max($0, 0), 1) }
        }
        let red = clamped(tables.red), green = clamped(tables.green), blue = clamped(tables.blue)
        return red.withUnsafeBufferPointer { rb in
            green.withUnsafeBufferPointer { gb in
                blue.withUnsafeBufferPointer { bb in
                    CGSetDisplayTransferByTable(id, n, rb.baseAddress!, gb.baseAddress!,
                                                bb.baseAddress!) == .success
                }
            }
        }
    }

    public func restoreColorSync() {
        CGDisplayRestoreColorSyncSettings()
    }
}

/// Pure gamma math (docs/phases/04-ddc-and-brightness.md, task 4.4).
public enum GammaMath {
    /// Never darken below this fraction of the original curve — the screen must not
    /// go fully black at slider zero.
    public static let floor = 0.15

    /// Software dimming: original table × `max(brightness, floor)`.
    public static func scaled(_ tables: GammaTables, brightness: Double) -> GammaTables {
        let factor = Float(max(min(brightness, 1), floor))
        return GammaTables(red: tables.red.map { $0 * factor },
                           green: tables.green.map { $0 * factor },
                           blue: tables.blue.map { $0 * factor })
    }
}

/// Software brightness via gamma tables — the fallback path when neither DDC nor
/// DisplayServices can control a display. The display's original table is read once
/// and kept; every level is written as `original × level`.
///
/// Subscribed at `.hardware`: configuration changes and wake reset the tables to the
/// system default, so stored levels are re-applied when the display set changes
/// (docs/reference/ddc.md, «Timings and reliability»). Never used for the built-in
/// display — it has DisplayServices, and gamma on XDR panels is harmful (phase 4
/// pitfalls). On termination the app must call `restoreAll()`; a crash leaves the
/// tables until the next reconfiguration — documented in the README.
@MainActor
public final class GammaDimmer {
    private let hub: SnapshotHub
    private let control: any GammaControlling

    private var originals: [CGDirectDisplayID: GammaTables] = [:]
    private var levels: [CGDirectDisplayID: Double] = [:]
    private var token: SubscriptionToken?

    public init(hub: SnapshotHub, control: any GammaControlling = CGGammaControl()) {
        self.hub = hub
        self.control = control
    }

    public func start() {
        guard token == nil else { return }
        token = hub.subscribe(.hardware) { [weak self] change in
            guard change.displaySetChanged else { return }
            self?.reappliedOnReconfiguration(snapshot: change.current)
        }
    }

    public func stop() {
        token?.cancel()
        token = nil
    }

    public func brightness(for id: CGDirectDisplayID) -> Double? { levels[id] }

    /// Apply a 0…1 software level; 1.0 puts the untouched original table back.
    @discardableResult
    public func setBrightness(_ fraction: Double, for id: CGDirectDisplayID) -> Bool {
        let level = min(max(fraction, 0), 1)
        guard level < 1 else { return restore(id) }
        guard let original = original(for: id) else { return false }
        guard control.setTransferTable(GammaMath.scaled(original, brightness: level), for: id) else {
            return false
        }
        levels[id] = level
        return true
    }

    /// Re-push every stored level (after wake, when the system reset the tables).
    public func reapplyAll() {
        for (id, level) in levels {
            guard let original = original(for: id) else { continue }
            _ = control.setTransferTable(GammaMath.scaled(original, brightness: level), for: id)
        }
    }

    /// App termination: give every display its factory tables back.
    public func restoreAll() {
        for id in Array(levels.keys) { _ = restore(id) }
        control.restoreColorSync()
        originals.removeAll()
    }

    @discardableResult
    private func restore(_ id: CGDirectDisplayID) -> Bool {
        levels[id] = nil
        guard let original = originals[id] else { return true }
        return control.setTransferTable(original, for: id)
    }

    private func original(for id: CGDirectDisplayID) -> GammaTables? {
        if let cached = originals[id] { return cached }
        guard let table = control.transferTable(for: id) else { return nil }
        originals[id] = table
        return table
    }

    /// A new display set may mean new or reset displays — forget ids that vanished
    /// (their tables are gone with them) and re-push the surviving levels.
    private func reappliedOnReconfiguration(snapshot: SystemSnapshot) {
        let live = Set(snapshot.displays.map(\.id))
        for id in levels.keys where !live.contains(id) {
            levels[id] = nil
            originals[id] = nil
        }
        reapplyAll()
    }
}
