import CoreGraphics
import Foundation

/// The trusted list of displays: reads `DisplaySystem`, refreshes on reconfiguration
/// callbacks and publishes snapshots through `SnapshotHub`
/// (docs/phases/01-inventory-and-spikes.md, task 1.2).
@MainActor
public final class DisplayInventory {
    public private(set) var snapshot = SystemSnapshot.empty
    public let hub = SnapshotHub()

    /// CG fires reconfiguration events in bursts (two per display); one refresh per burst
    /// after this quiet period.
    static let debounceWindow: ContinuousClock.Duration = .milliseconds(300)
    /// How often to re-read the port hot-plug state while we keep a display switched
    /// off — see `pollPortLinks()`.
    static let safetyPollInterval: TimeInterval = 2

    private let system: any DisplaySystem
    private let registry: any IORegistryReading
    /// Displays we switched off ourselves join the snapshot through this registry
    /// (docs/phases/03-builtin-power.md, task 3.3); nil in tests without power state.
    private let disabledDisplays: (any DisabledDisplayRegistry)?
    private let coalescer: ReconfigurationCoalescer<ContinuousClock>
    private var refreshTask: Task<Void, Never>?
    private var safetyTimer: Timer?
    /// Port hot-plug state seen at the last refresh; the safety poll compares against it.
    private var lastPortLinks: [PortLink]?
    private var isCallbackRegistered = false
    private var hasRefreshed = false
    private var lastSetSignature: DisplaySetSignature?
    private var lastMainDisplayID: CGDirectDisplayID?

    public init(system: any DisplaySystem, registry: any IORegistryReading = IORegistryReader(),
                disabledDisplays: (any DisabledDisplayRegistry)? = nil) {
        self.system = system
        self.registry = registry
        self.disabledDisplays = disabledDisplays
        self.coalescer = ReconfigurationCoalescer(delay: Self.debounceWindow, clock: .init())
    }

    // MARK: - Lifecycle

    /// Starts watching CG reconfiguration callbacks and takes the first snapshot.
    public func start() {
        guard !isCallbackRegistered else { return }
        isCallbackRegistered = true
        CGDisplayRegisterReconfigurationCallback(Self.reconfigurationCallback,
                                                 Unmanaged.passUnretained(self).toOpaque())
        if refreshTask == nil {
            // One refresh per burst of CG callbacks; events only arrive while registered.
            refreshTask = Task { [weak self] in
                guard let self else { return }
                for await _ in await self.coalescer.bursts() {
                    if Task.isCancelled { break }
                    self.refresh()
                }
            }
        }
        if safetyTimer == nil {
            // While a display we switched off exists, a CG-silent unplug of the last
            // external must still be caught: `pollPortLinks()`.
            safetyTimer = Timer.scheduledTimer(withTimeInterval: Self.safetyPollInterval,
                                               repeats: true) { [weak self] _ in
                Task { @MainActor in self?.pollPortLinks() }
            }
        }
        refresh()
    }

    public func stop() {
        guard isCallbackRegistered else { return }
        isCallbackRegistered = false
        safetyTimer?.invalidate()
        safetyTimer = nil
        CGDisplayRemoveReconfigurationCallback(Self.reconfigurationCallback,
                                               Unmanaged.passUnretained(self).toOpaque())
        Task { await self.coalescer.cancel() }
    }

    // MARK: - Refresh

    public func refresh() {
        // Hot-plug state once per refresh: the only witness CG cannot fool during
        // cable storms (hardware.md, 2026-12-25).
        let links = registry.portLinks()
        lastPortLinks = links
        let ports = PortLinkIndex(links)
        var displays = system.onlineDisplayIDs().compactMap { makeState(id: $0, ports: ports) }
        let lidClosed = registry.clamshellClosed() ?? false
        let powerSource = registry.powerSource() ?? .ac

        // Displays we disabled ourselves (docs/phases/03-builtin-power.md, task 3.3):
        // drop records the system invalidated, re-stamp the survivors and synthesize
        // entries for the ones CG stopped listing — otherwise the menu and the watchdog
        // could not see what to switch back on.
        if let disabledDisplays {
            let raw = SystemSnapshot(displays: displays, lidClosed: lidClosed,
                                     powerSource: powerSource, capturedAt: .now)
            disabledDisplays.reconcile(with: raw)
            for record in disabledDisplays.records {
                if let index = displays.firstIndex(where: { $0.identity == record.identity }) {
                    disabledDisplays.updateDisplayID(displays[index].id, for: record.identity)
                    displays[index].powerState = record.method
                } else {
                    displays.append(DisplayState(disabledRecord: record))
                }
            }
        }

        let next = SystemSnapshot(displays: displays, lidClosed: lidClosed,
                                  powerSource: powerSource, capturedAt: .now)

        let signature = DisplaySetSignature(snapshot: next)
        if let lastSetSignature, lastSetSignature != signature {
            Log.inventory.info("Display set changed: \(lastSetSignature.description, privacy: .private) -> \(signature.description, privacy: .private)")
        }
        let setChanged = lastSetSignature.map { $0 != signature } ?? true
        lastSetSignature = signature

        let mainID = next.mainDisplay?.id
        if let lastMainDisplayID, lastMainDisplayID != mainID {
            Log.inventory.info("Main display changed from 0x\(String(lastMainDisplayID, radix: 16), privacy: .public) to \(mainID.map { "0x" + String($0, radix: 16) } ?? "none", privacy: .private)")
        }
        lastMainDisplayID = mainID

        let previous = hasRefreshed ? snapshot : nil
        hasRefreshed = true
        snapshot = next
        // Diagnostics for the "unplug storm" (phase 3 acceptance, 2026-12-25): what CG
        // really reports at every publish, including displays we stamped `.off*`.
        if !displays.isEmpty {
            let summary = displays.map { state in
                "0x\(String(state.id, radix: 16))[\(state.identity.isBuiltin ? "builtin" : "ext")"
                    + "\(state.isOnline ? "O" : "-")\(state.isActive ? "A" : "-")\(state.isMain ? "M" : "-")"
                    + "\(state.isAsleep ? "S" : "-")"
                    + "\(state.cablePresent == true ? "C" : state.cablePresent == false ? "x" : "-")"
                    + ":\(String(describing: state.powerState))]"
            }.joined(separator: " ")
            Log.inventory.info("Snapshot: \(summary, privacy: .public)")
        }
        hub.publish(SnapshotChange(previous: previous, current: next, displaySetChanged: setChanged))
        Log.inventory.debug("Refreshed inventory: \(next.displays.count, privacy: .public) display(s)")
    }

    /// Merge brightness/DDC capabilities into the current snapshot without changing the
    /// display set (docs/reference/core-api.md, «Capabilities»): republishes through the
    /// hub with `displaySetChanged == false`. No-op when nothing changed — that also
    /// bounds the re-entry (this publish comes back through the hub to the router).
    public func updateCapabilities(_ capabilities: DisplayCapabilities, for identity: DisplayIdentity) {
        guard let index = snapshot.displays.firstIndex(where: { $0.identity == identity }),
              snapshot.displays[index].capabilities != capabilities else { return }
        let previous = snapshot
        var next = snapshot
        next.displays[index].capabilities = capabilities
        snapshot = next
        hub.publish(SnapshotChange(previous: previous, current: next, displaySetChanged: false))
    }

    /// While we keep any display switched off, re-read the ports even without a CG
    /// event: during cable storms CG may not post anything while the physical unplug
    /// already happened, and the watchdog decides on the snapshot (acceptance 2,
    /// 2026-12-26 — rescue must not depend on CG noticing). A changed HPD state forces
    /// a full refresh; unchanged ports keep the cached snapshot.
    /// Internal for tests; the 2-second timer in `start()` is the caller in production.
    func pollPortLinks() {
        // No disabled display of ours → no dark-room risk to guard, stay quiet.
        guard disabledDisplays?.records.isEmpty == false else { return }
        let links = registry.portLinks()
        guard links != lastPortLinks else { return }
        Log.inventory.info("port hot-plug state changed, refreshing inventory")
        refresh()
    }

    private func makeState(id: CGDirectDisplayID, ports: PortLinkIndex) -> DisplayState? {
        guard let raw = system.state(of: id) else { return nil }
        let identity = DisplayIdentity.make(vendorID: raw.vendorID,
                                            productID: raw.productID,
                                            serialNumber: raw.serialNumber,
                                            coreDisplayUUID: raw.coreDisplay.uuid,
                                            isBuiltin: raw.isBuiltin,
                                            framebuffer: raw.framebuffer,
                                            portHint: raw.coreDisplay.displayLocation)
        return DisplayState(id: id,
                            identity: identity,
                            isOnline: true,
                            isActive: raw.isActive,
                            isAsleep: raw.isAsleep,
                            isMain: raw.isMain,
                            mirrorOf: raw.mirrorOf,
                            bounds: raw.bounds,
                            rotation: raw.rotation,
                            currentMode: raw.currentMode,
                            availableModes: system.modes(of: id),
                            cablePresent: ports.cablePresent(for: identity))
    }

    // MARK: - Reconfiguration callback

    /// The C callback cannot capture context: `self` arrives through `Unmanaged`;
    /// the inventory lives for the whole app lifetime while the callback is registered.
    private static let reconfigurationCallback: CGDisplayReconfigurationCallBack = { _, flags, userInfo in
        // The first call arrives before the changes; wait for the call after them.
        guard !flags.contains(.beginConfigurationFlag), let userInfo else { return }
        let inventory = Unmanaged<DisplayInventory>.fromOpaque(userInfo).takeUnretainedValue()
        Task { @MainActor in inventory.eventArrived() }
    }

    private func eventArrived() {
        Task { await self.coalescer.event() }
    }
}
