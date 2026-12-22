import CoreGraphics
import Foundation

/// What we remember about a display we switched off ourselves
/// (docs/reference/data-model.md, «disabledDisplays»).
public struct DisabledDisplayRecord: Codable, Sendable, Equatable {
    public var identity: DisplayIdentity
    /// Last CG id we saw; the id can disappear from `CGGetOnlineDisplayList` (hardware.md)
    /// and can change across re-plugs — identity is the stable key.
    public var lastDisplayID: CGDirectDisplayID
    /// Which path switched it off; both mean "off by us" for guard, watchdog and UI.
    public var method: PowerState
    /// For `.offMirrorDim`: brightness to restore.
    public var savedBrightness: Double?
    /// Mirror the display had before we touched it (restore on enable).
    public var savedMirrorSource: DisplayIdentity?
    public var savedWasMain: Bool
    public var disabledAt: Date

    public init(identity: DisplayIdentity, lastDisplayID: CGDirectDisplayID, method: PowerState,
                savedBrightness: Double? = nil, savedMirrorSource: DisplayIdentity? = nil,
                savedWasMain: Bool = false, disabledAt: Date = .now) {
        self.identity = identity
        self.lastDisplayID = lastDisplayID
        self.method = method
        self.savedBrightness = savedBrightness
        self.savedMirrorSource = savedMirrorSource
        self.savedWasMain = savedWasMain
        self.disabledAt = disabledAt
    }
}

/// The persisted intent list of displays switched off by the app
/// (docs/phases/03-builtin-power.md, task 3.3). Survives relaunch; the inventory
/// reconciles it with reality and the watchdog reads it after wake. Protocol so
/// controllers and the watchdog stay testable without `UserDefaults`.
@MainActor
public protocol DisabledDisplayRegistry: AnyObject {
    var records: [DisabledDisplayRecord] { get }
    func record(for id: CGDirectDisplayID) -> DisabledDisplayRecord?
    func record(matching identity: DisplayIdentity) -> DisabledDisplayRecord?
    func add(_ record: DisabledDisplayRecord)
    @discardableResult func remove(identity: DisplayIdentity) -> DisabledDisplayRecord?
    func removeAll()
    func updateDisplayID(_ id: CGDirectDisplayID, for identity: DisplayIdentity)
    /// Drop records whose display the system has evidently re-enabled (after a reboot
    /// `.forSession` resets; after wake the panel may come back on its own).
    func reconcile(with snapshot: SystemSnapshot)
}

/// Persisted `UserDefaults` implementation of `DisabledDisplayRegistry`.
@MainActor
public final class DisabledDisplaysStore: DisabledDisplayRegistry {
    public private(set) var records: [DisabledDisplayRecord] = []

    private let settings: AppSettings

    public init(settings: AppSettings = AppSettings()) {
        self.settings = settings
        load()
    }

    public var isEmpty: Bool { records.isEmpty }

    public func record(for id: CGDirectDisplayID) -> DisabledDisplayRecord? {
        records.first { $0.lastDisplayID == id }
    }

    public func record(matching identity: DisplayIdentity) -> DisabledDisplayRecord? {
        records.first { $0.identity == identity }
    }

    /// Adds or replaces the record for this identity and persists.
    public func add(_ record: DisabledDisplayRecord) {
        records.removeAll { $0.identity == record.identity }
        records.append(record)
        save()
    }

    @discardableResult
    public func remove(identity: DisplayIdentity) -> DisabledDisplayRecord? {
        guard let index = records.firstIndex(where: { $0.identity == identity }) else { return nil }
        let removed = records.remove(at: index)
        save()
        return removed
    }

    public func removeAll() {
        guard !records.isEmpty else { return }
        records = []
        save()
    }

    /// Replaces remembered CG ids after a re-plug changed them (hardware.md: the two LG
    /// panels swapped ids across a re-plug; identity is the stable key).
    public func updateDisplayID(_ id: CGDirectDisplayID, for identity: DisplayIdentity) {
        guard let index = records.firstIndex(where: { $0.identity == identity }),
              records[index].lastDisplayID != id else { return }
        records[index].lastDisplayID = id
        save()
    }

    /// A display the system lights up on its own makes the record stale: `.offSkyLight`
    /// shows as active again (a reboot resets `.forSession`), `.offMirrorDim` lost the
    /// mirror we imposed (the user re-enabled it in System Settings, or wake reset it).
    public func reconcile(with snapshot: SystemSnapshot) {
        for record in records {
            guard let display = snapshot.display(record.lastDisplayID) else { continue }
            let systemTurnedItOn: Bool
            switch record.method {
            case .on: systemTurnedItOn = true
            case .offSkyLight: systemTurnedItOn = display.isActive
            case .offMirrorDim: systemTurnedItOn = display.mirrorOf == nil
            }
            if systemTurnedItOn {
                Log.power.info("disabledDisplays: 0x\(String(format: "%x", record.lastDisplayID), privacy: .public) is on again by the system, dropping the record")
                remove(identity: record.identity)
            }
        }
    }

    // MARK: - Persistence

    private func load() {
        guard let text = settings.string(forKey: AppSettings.Key.disabledDisplays), !text.isEmpty else { return }
        guard let data = text.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([DisabledDisplayRecord].self, from: data) else {
            Log.power.error("disabledDisplays: unreadable payload, clearing")
            settings.removeObject(forKey: AppSettings.Key.disabledDisplays)
            return
        }
        records = decoded
    }

    private func save() {
        if records.isEmpty {
            settings.removeObject(forKey: AppSettings.Key.disabledDisplays)
            return
        }
        guard let data = try? JSONEncoder().encode(records), let text = String(data: data, encoding: .utf8) else {
            Log.power.error("disabledDisplays: failed to encode, not persisting")
            return
        }
        settings.set(text, forKey: AppSettings.Key.disabledDisplays)
    }
}

extension DisplayState {
    /// Placeholder for a display we switched off that disappeared from the CG lists
    /// (docs/phases/03-builtin-power.md, task 3.3): keeps it visible in the menu grayed
    /// out and enable-able. Bounds and modes are unknown while it is off.
    public init(disabledRecord record: DisabledDisplayRecord) {
        self.init(id: record.lastDisplayID,
                  identity: record.identity,
                  isOnline: false,
                  isActive: false,
                  powerState: record.method,
                  isMain: false,
                  mirrorOf: nil,
                  bounds: .zero,
                  rotation: 0,
                  currentMode: nil,
                  availableModes: [])
    }
}
