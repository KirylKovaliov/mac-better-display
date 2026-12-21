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

    private let system: any DisplaySystem
    private let registry: any IORegistryReading
    private let coalescer: ReconfigurationCoalescer<ContinuousClock>
    private var refreshTask: Task<Void, Never>?
    private var isCallbackRegistered = false
    private var hasRefreshed = false
    private var lastSetSignature: DisplaySetSignature?
    private var lastMainDisplayID: CGDirectDisplayID?

    public init(system: any DisplaySystem, registry: any IORegistryReading = IORegistryReader()) {
        self.system = system
        self.registry = registry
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
        refresh()
    }

    public func stop() {
        guard isCallbackRegistered else { return }
        isCallbackRegistered = false
        CGDisplayRemoveReconfigurationCallback(Self.reconfigurationCallback,
                                               Unmanaged.passUnretained(self).toOpaque())
        Task { await self.coalescer.cancel() }
    }

    // MARK: - Refresh

    public func refresh() {
        let displays = system.onlineDisplayIDs().compactMap(makeState)
        let next = SystemSnapshot(displays: displays,
                                  lidClosed: registry.clamshellClosed() ?? false,
                                  powerSource: registry.powerSource() ?? .ac,
                                  capturedAt: .now)

        // Displays we disabled ourselves join the snapshot with .offSkyLight in phase 3
        // (`DisabledDisplaysStore`); at this stage every display is .on.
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
        hub.publish(SnapshotChange(previous: previous, current: next, displaySetChanged: setChanged))
        Log.inventory.debug("Refreshed inventory: \(next.displays.count, privacy: .public) display(s)")
    }

    private func makeState(id: CGDirectDisplayID) -> DisplayState? {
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
                            isMain: raw.isMain,
                            mirrorOf: raw.mirrorOf,
                            bounds: raw.bounds,
                            rotation: raw.rotation,
                            currentMode: raw.currentMode,
                            availableModes: system.modes(of: id))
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
