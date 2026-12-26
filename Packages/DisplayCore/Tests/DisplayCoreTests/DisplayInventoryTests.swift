import Testing

@testable import DisplayCore

/// IORegistry fake serving a controllable port hot-plug state.
final class FakePortRegistry: IORegistryReading, @unchecked Sendable {
    var links: [PortLink]
    init(links: [PortLink] = []) { self.links = links }

    func framebufferInfo(for location: String) -> FramebufferInfo? { nil }
    func clamshellClosed() -> Bool? { false }
    func powerSource() -> PowerSource? { .ac }
    func portLinks() -> [PortLink] { links }
}

@MainActor
struct DisplayInventoryTests {
    /// A registry holding one built-in panel we switched off — the state in which the
    /// safety poll must be on guard.
    private func makeGuardedStore() -> FakeRegistry {
        let store = FakeRegistry()
        store.add(makePowerRecord(
            makePowerDisplay(1, builtin: true, active: false, online: false, power: .offSkyLight)))
        return store
    }

    @Test func pollRefreshesOnlyWhenPortStateMoves() {
        let registry = FakePortRegistry(links: [PortLink(productID: 0x7707, isCablePresent: true)])
        let inventory = DisplayInventory(system: FakeDisplaySystem(), registry: registry,
                                         disabledDisplays: makeGuardedStore())
        var publishes = 0
        let token = inventory.hub.subscribe(.ui) { _ in publishes += 1 }

        inventory.refresh() // learns the port state, one publish
        let baseline = publishes

        registry.links = [PortLink(productID: 0x7707, isCablePresent: false)]
        inventory.pollPortLinks() // HPD moved without a CG event → refresh
        #expect(publishes == baseline + 1)

        inventory.pollPortLinks() // nothing moved → the cached snapshot stays
        #expect(publishes == baseline + 1)
        token.cancel()
    }

    @Test func pollStaysQuietWithoutOurDisabledDisplays() {
        // No dark-room risk (nothing of ours is off): the poll must not rebuild the
        // snapshot even while ports flap.
        let registry = FakePortRegistry(links: [PortLink(productID: 0x7707, isCablePresent: true)])
        let inventory = DisplayInventory(system: FakeDisplaySystem(), registry: registry,
                                         disabledDisplays: FakeRegistry())
        var publishes = 0
        let token = inventory.hub.subscribe(.ui) { _ in publishes += 1 }

        inventory.refresh()
        let baseline = publishes
        registry.links = [PortLink(productID: 0x7707, isCablePresent: false)]
        inventory.pollPortLinks()
        #expect(publishes == baseline)
        token.cancel()
    }
}
