import CoreFoundation
import Foundation
import IOKit.ps

/// AC ⇄ battery changes (docs/phases/05 §5.6): `IOPSNotificationCreateRunLoopSource`
/// on the main run loop; the source re-reads the providing source
/// (`IORegistryReading.powerSource()`) and emits only on an actual change. The hub
/// snapshot reconciles in case a notification is missed.
@MainActor
public final class PowerSourceSource: EventSource {
    public let events: AsyncStream<SystemEvent>
    private let publisher = EventPublisher()
    private let registry: any IORegistryReading
    private var hubSubscription: SubscriptionToken?

    /// Retained while registered; released in `stop()`.
    private var runLoopSource: CFRunLoopSource?
    private var lastSource: PowerSource?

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
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        runLoopSource = nil
        publisher.finish()
    }

    // MARK: - IOPS

    private func register() {
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        // The callback runs on the main run loop, so hopping to MainActor with
        // `assumeIsolated` is sound.
        let source = IOPSNotificationCreateRunLoopSource({ refcon in
            guard let refcon else { return }
            let owner = Unmanaged<PowerSourceSource>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { owner.evaluate() }
        }, refcon).takeRetainedValue()
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        runLoopSource = source
    }

    private func evaluate() {
        guard let source = registry.powerSource() else { return }
        defer { lastSource = source }
        guard let previous = lastSource, previous != source else { return }
        publisher.send(.powerSourceChanged(source))
    }
}
