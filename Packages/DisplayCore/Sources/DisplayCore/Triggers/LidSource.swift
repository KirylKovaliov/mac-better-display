import CoreFoundation
import Foundation
import IOKit

/// Lid state changes (docs/phases/05 §5.6): an interest notification on
/// `IOPMrootDomain`; on every message the source re-reads `AppleClamshellState`
/// and emits only when it actually changed. The public headers do not expose a
/// clamshell-specific message constant (`kIOPMMessageClamshellStateChange` is
/// not in the SDK), and re-reading the property is what the widely used recipes
/// do — cheap, and immune to message filtering mistakes. The state is also
/// reconciled on every hub snapshot, in case a notification is missed.
@MainActor
public final class LidSource: EventSource {
    public let events: AsyncStream<SystemEvent>
    private let publisher = EventPublisher()
    private let registry: any IORegistryReading
    private var hubSubscription: SubscriptionToken?

    private var notifyPort: IONotificationPortRef?
    private var runLoopSource: CFRunLoopSource?
    private var rootService: io_service_t = 0
    private var token: io_object_t = 0
    /// nil while unknown: the first read establishes the state without an event.
    private var lastClosed: Bool?

    public init(hub: SnapshotHub? = nil, registry: any IORegistryReading = IORegistryReader()) {
        self.registry = registry
        events = publisher.events

        if let hub {
            hubSubscription = hub.subscribe(.automation) { [weak self] _ in
                self?.evaluate()
            }
        }
        register()
        evaluate()
    }

    public func stop() {
        hubSubscription?.cancel()
        hubSubscription = nil
        // The interest token is an IOKit object: releasing it removes the
        // subscription (there is no separate removal call in the SDK).
        if token != 0 {
            IOObjectRelease(token)
            token = 0
        }
        // `IONotificationPortDestroy` demands the run loop source be removed first
        // (IOKit contract; destroying with a live source can crash during teardown).
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }
        if let notifyPort {
            IONotificationPortDestroy(notifyPort)
        }
        self.notifyPort = nil
        if rootService != 0 {
            IOObjectRelease(rootService)
            rootService = 0
        }
        publisher.finish()
    }

    // MARK: - IOKit

    private func register() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault,
                                                  IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else {
            Log.triggers.error("IOPMrootDomain not found; lid triggers disabled")
            return
        }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
            IOObjectRelease(service)
            Log.triggers.error("IONotificationPortCreate failed; lid triggers disabled")
            return
        }
        // The notification port feeds the main run loop, so the C callback runs on
        // the main thread and `MainActor.assumeIsolated` in it is sound.
        let source = IONotificationPortGetRunLoopSource(port).takeUnretainedValue()
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        runLoopSource = source
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        var token: io_object_t = 0
        // Swift imports the interest callback without the C `target` argument:
        // (refcon, service, messageType, messageArgument). Any message from
        // IOPMrootDomain triggers a state re-read; `evaluate` filters.
        let kr = IOServiceAddInterestNotification(port, service, kIOGeneralInterest, {
            refcon, _, _, _ in
            guard let refcon else { return }
            let source = Unmanaged<LidSource>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { source.evaluate() }
        }, refcon, &token)
        guard kr == KERN_SUCCESS else {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
            IONotificationPortDestroy(port)
            IOObjectRelease(service)
            Log.triggers.error("IOServiceAddInterestNotification failed (\\(kr)); lid triggers disabled")
            return
        }
        rootService = service
        notifyPort = port
        self.token = token
    }

    private func evaluate() {
        guard let closed = registry.clamshellClosed() else { return }  // no lid
        defer { lastClosed = closed }
        guard let previous = lastClosed, previous != closed else { return }
        publisher.send(closed ? .lidClosed : .lidOpened)
    }
}
