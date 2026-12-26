import CoreGraphics
import Foundation

/// Where the router puts the capabilities it computes — `DisplayInventory` in the app,
/// a recording fake in tests (docs/reference/core-api.md, «Capabilities»).
@MainActor
public protocol CapabilitiesUpdating: AnyObject {
    func updateCapabilities(_ capabilities: DisplayCapabilities, for identity: DisplayIdentity)
}

extension DisplayInventory: CapabilitiesUpdating {}

/// Chooses how each display's brightness is controlled and routes the calls there
/// (docs/phases/04-ddc-and-brightness.md, task 4.5).
///
/// Method choice: user override → DisplayServices for Apple panels (the built-in is
/// never dimmed by gamma — XDR, phase 4 pitfalls) → DDC when the monitor answered the
/// brightness read → gamma as the fallback. The chosen method plus the DDC capability
/// set go into the snapshot through `CapabilitiesUpdating`.
///
/// Subscribed at `.brightness`. The capability publish comes back through the hub, so
/// `refreshCapabilities` carries a re-entry lock (the watchdog lesson, core-api.md).
@MainActor
public final class BrightnessRouter {
    private let hub: SnapshotHub
    private let inventory: any CapabilitiesUpdating
    private let ddc: DDCManager
    private let panel: any PanelBrightness
    private let gamma: GammaDimmer
    private let settings: AppSettings

    /// Echo of every applied level (user drag, «All displays», sync tick, hotkey step)
    /// so the menu sliders of *other* displays move too; the app keeps its observable
    /// copy in sync through this callback (task 4.7).
    public var onLevelChange: ((DisplayIdentity, Double) -> Void)?

    private var snapshot = SystemSnapshot.empty
    private var token: SubscriptionToken?
    private var syncTimer: Timer?
    private var lastBuiltinBrightness: Double?
    private var screensAsleep = false
    private var isRefreshingCapabilities = false

    public init(hub: SnapshotHub, inventory: any CapabilitiesUpdating, ddc: DDCManager,
                panel: any PanelBrightness = DisplayServicesBrightness(), gamma: GammaDimmer,
                settings: AppSettings = AppSettings()) {
        self.hub = hub
        self.inventory = inventory
        self.ddc = ddc
        self.panel = panel
        self.gamma = gamma
        self.settings = settings
    }

    public func start() {
        guard token == nil else { return }
        token = hub.subscribe(.brightness) { [weak self] change in
            self?.snapshotChanged(change)
        }
        ddc.onSupportChanged = { [weak self] identity in
            self?.refreshCapabilities(for: identity)
        }
        refreshCapabilities(for: nil)
        if syncTimer == nil {
            // Sync with the built-in polls once per second (task 4.5); the tick is a
            // no-op while the setting is off.
            syncTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.syncTick() }
            }
        }
    }

    public func stop() {
        token?.cancel()
        token = nil
        syncTimer?.invalidate()
        syncTimer = nil
        ddc.onSupportChanged = nil
    }

    // MARK: - Method choice

    public func method(for display: DisplayState) -> BrightnessMethod {
        if let override = methodOverride(for: display.identity) { return override }
        // Ghosts, phantoms and displays we switched off have nothing to control.
        guard display.isOnline, display.cablePresent != false else { return .none }
        if display.identity.isBuiltin {
            // Never gamma for the built-in: it is XDR (phase 4 pitfalls).
            return panel.isAvailable && panel.canChangeBrightness(for: display.id) ? .displayServices : .none
        }
        if display.identity.isApple, panel.isAvailable, panel.canChangeBrightness(for: display.id) {
            return .displayServices
        }
        if ddc.support(for: display.identity)?.brightness != nil { return .ddc }
        return .gamma
    }

    public func methodOverride(for identity: DisplayIdentity) -> BrightnessMethod? {
        guard let map = Self.decode([String: String].self, from: settings.data(forKey: AppSettings.Key.brightnessMethodOverride)),
              let raw = map[identity.key] else { return nil }
        return BrightnessMethod(rawValue: raw)
    }

    /// nil clears the override and returns to automatic choice.
    public func setMethodOverride(_ method: BrightnessMethod?, for identity: DisplayIdentity) {
        var map = Self.decode([String: String].self, from: settings.data(forKey: AppSettings.Key.brightnessMethodOverride)) ?? [:]
        if let method {
            map[identity.key] = method.rawValue
        } else {
            map[identity.key] = nil
        }
        if let data = try? JSONEncoder().encode(map) {
            settings.set(data, forKey: AppSettings.Key.brightnessMethodOverride)
        }
        refreshCapabilities(for: identity)
    }

    // MARK: - Brightness

    /// The current level 0…1. DDC reads come from the channel cache — the menu must not
    /// put anything on the bus (task 4.7).
    public func brightness(of display: DisplayState) async -> Double? {
        switch method(for: display) {
        case .none:
            return nil
        case .displayServices:
            return panel.brightness(for: display.id).map(Double.init)
        case .ddc:
            guard let channel = ddc.channel(for: display.identity) else { return nil }
            var value = await channel.cached(VCPCode.brightness.rawValue)
            if value == nil { value = try? await channel.read(VCPCode.brightness.rawValue) }
            guard let value, value.max > 0 else { return nil }
            return Double(value.current) / Double(value.max)
        case .gamma:
            return gamma.brightness(for: display.id) ?? 1
        }
    }

    public func setBrightness(_ value: Double, for display: DisplayState) {
        let level = min(max(value, 0), 1)
        switch method(for: display) {
        case .none:
            return
        case .displayServices:
            panel.setBrightness(Float(level), for: display.id)
        case .ddc:
            ddc.setBrightness(level, for: display.identity)
            rememberSyncOffset(level, for: display.identity)
        case .gamma:
            gamma.setBrightness(level, for: display.id)
        }
        onLevelChange?(display.identity, level)
    }

    /// The shared «All displays» menu slider (task 4.7).
    public func setBrightnessForAll(_ value: Double) {
        let level = min(max(value, 0), 1)
        for display in snapshot.displays where method(for: display) != .none {
            setBrightness(level, for: display)
        }
    }

    /// Relative change for the hotkeys (phase 6); reads the current level from the
    /// same sources as `brightness(of:)`.
    public func step(_ delta: Double, for display: DisplayState) {
        Task { @MainActor [weak self] in
            guard let self, let current = await brightness(of: display) else { return }
            setBrightness(current + delta, for: display)
        }
    }

    // MARK: - Sleep / wake

    /// The app calls this from its NSWorkspace sleep/wake handlers (DisplayCore has no
    /// AppKit): pauses every DDC channel while the screens sleep and, on resume,
    /// re-pushes the gamma levels the system reset during sleep.
    public func setScreenSleepPaused(_ paused: Bool) {
        guard paused != screensAsleep else { return }
        screensAsleep = paused
        ddc.setScreenSleepPaused(paused)
        if paused {
            lastBuiltinBrightness = nil
        } else {
            gamma.reapplyAll()
            syncTick()
        }
    }

    // MARK: - Sync with the built-in

    /// One pass of `syncBrightnessWithBuiltin`: when the built-in level moved, every
    /// controllable lit external goes to `clamp(built-in + its offset)` (task 4.5).
    /// Public for the tests; in the app the 1 s timer above calls it.
    public func syncTick() {
        guard !screensAsleep,
              let builtin = snapshot.displays.first(where: { $0.identity.isBuiltin }),
              let value = panel.brightness(for: builtin.id) else { return }
        let level = Double(value)
        // The built-in slider follows the system brightness keys even with sync off.
        onLevelChange?(builtin.identity, level)
        guard settings.bool(forKey: AppSettings.Key.syncBrightnessWithBuiltin) else { return }
        defer { lastBuiltinBrightness = level }
        if let last = lastBuiltinBrightness, abs(level - last) <= 0.005 { return }
        let offsets = syncOffsets()
        for display in snapshot.displays where !display.identity.isBuiltin && display.isLit {
            guard method(for: display) != .none else { continue }
            setBrightness(level + (offsets[display.identity.key] ?? 0), for: display)
        }
    }

    /// Moving an external's slider while sync is on re-anchors that display's offset.
    private func rememberSyncOffset(_ level: Double, for identity: DisplayIdentity) {
        guard settings.bool(forKey: AppSettings.Key.syncBrightnessWithBuiltin),
              !identity.isBuiltin,
              let builtin = builtinLevel() else { return }
        var offsets = syncOffsets()
        offsets[identity.key] = min(max(level - builtin, -1), 1)
        if let data = try? JSONEncoder().encode(offsets) {
            settings.set(data, forKey: AppSettings.Key.brightnessSyncOffsets)
        }
    }

    public func syncOffset(for identity: DisplayIdentity) -> Double {
        syncOffsets()[identity.key] ?? 0
    }

    private func syncOffsets() -> [String: Double] {
        Self.decode([String: Double].self, from: settings.data(forKey: AppSettings.Key.brightnessSyncOffsets)) ?? [:]
    }

    private func builtinLevel() -> Double? {
        guard let builtin = snapshot.displays.first(where: { $0.identity.isBuiltin }),
              let value = panel.brightness(for: builtin.id) else { return nil }
        return Double(value)
    }

    // MARK: - Capabilities

    private func snapshotChanged(_ change: SnapshotChange) {
        snapshot = change.current
        refreshCapabilities(for: nil)
    }

    /// Recomputes the capabilities of one (or all) displays and writes them into the
    /// snapshot. The publish re-enters this handler — the lock stops the recursion;
    /// every value is computed from `ddc`/`panel`/settings, so skipping the nested
    /// pass loses nothing.
    private func refreshCapabilities(for identity: DisplayIdentity?) {
        guard !isRefreshingCapabilities else { return }
        isRefreshingCapabilities = true
        defer { isRefreshingCapabilities = false }
        let targets = identity.map { [$0] } ?? snapshot.displays.map(\.identity)
        for key in targets {
            // Re-read the snapshot every iteration: our own publish replaces it.
            guard let display = snapshot.displays.first(where: { $0.identity == key }) else { continue }
            var capabilities = DisplayCapabilities(brightnessMethod: method(for: display),
                                                   ddc: ddc.support(for: key))
            capabilities.canDisable = display.capabilities.canDisable
            inventory.updateCapabilities(capabilities, for: key)
        }
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data?) -> T? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
