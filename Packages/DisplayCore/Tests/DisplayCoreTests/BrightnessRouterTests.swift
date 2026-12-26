import CoreGraphics
import Foundation
import Testing

@testable import DisplayCore

@MainActor
struct BrightnessRouterTests {
    /// Records what the router pushes into the snapshot.
    @MainActor
    final class Sink: CapabilitiesUpdating {
        private(set) var updates: [DisplayIdentity: DisplayCapabilities] = [:]
        func updateCapabilities(_ capabilities: DisplayCapabilities, for identity: DisplayIdentity) {
            updates[identity] = capabilities
        }
    }

    private static var suiteCounter = 0
    private func freshSettings() -> AppSettings {
        Self.suiteCounter += 1
        let suite = "BrightnessRouterTests-\(Self.suiteCounter)-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return AppSettings(defaults: defaults)
    }

    private func makeAppleExternal(_ id: CGDirectDisplayID) -> DisplayState {
        var state = makePowerDisplay(id)
        state.identity.vendorID = 0x0610 // Apple panels take DisplayServices (hardware.md)
        return state
    }

    private func scriptLG() -> FakeDDCTransport {
        FakeDDCTransport(replies: [
            DDCPacket.syntheticGetReply(vcp: VCPCode.brightness.rawValue, max: 100, current: 100),
            DDCPacket.syntheticGetReply(vcp: VCPCode.volume.rawValue, max: 100, current: 29),
            DDCPacket.syntheticGetReply(vcp: VCPCode.mute.rawValue, max: 100, current: 2),
        ])
    }

    private func waitFor(_ condition: @MainActor () -> Bool) async {
        for _ in 0 ..< 200 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private struct Environment {
        var hub: SnapshotHub
        var manager: DDCManager
        var router: BrightnessRouter
        var sink: Sink
        var panel: FakePanelBrightness
        var gammaControl: FakeGammaControl
        var provider: FakeTransportProvider
        var settings: AppSettings
    }

    private func makeEnvironment(syncEnabled: Bool = false) -> Environment {
        let hub = SnapshotHub()
        let settings = freshSettings()
        if syncEnabled {
            settings.set(true, forKey: AppSettings.Key.syncBrightnessWithBuiltin)
        }
        let provider = FakeTransportProvider()
        provider.add(scriptLG(), for: 2)
        let manager = DDCManager(hub: hub, provider: provider, timing: .zero)
        let panel = FakePanelBrightness()
        let gammaControl = FakeGammaControl()
        let sink = Sink()
        let router = BrightnessRouter(hub: hub, inventory: sink, ddc: manager, panel: panel,
                                      gamma: GammaDimmer(hub: hub, control: gammaControl),
                                      settings: settings)
        manager.start()
        router.start()
        return Environment(hub: hub, manager: manager, router: router, sink: sink, panel: panel,
                           gammaControl: gammaControl, provider: provider, settings: settings)
    }

    private func publish(_ hub: SnapshotHub, _ displays: [DisplayState]) {
        hub.publish(SnapshotChange(previous: .empty, current: SystemSnapshot(displays: displays),
                                   displaySetChanged: true))
    }

    @Test func methodChosenByDisplayKind() async {
        let env = makeEnvironment()
        let builtin = makePowerDisplay(1, builtin: true)
        let lg = makePowerDisplay(2)
        let apple = makeAppleExternal(3)
        let noDDC = makePowerDisplay(5)
        let dead = makePowerDisplay(4, online: false)
        publish(env.hub, [builtin, lg, apple, noDDC, dead])
        await waitFor { env.manager.support(for: lg.identity)?.brightness != nil }

        #expect(env.router.method(for: builtin) == .displayServices)
        #expect(env.router.method(for: apple) == .displayServices)
        #expect(env.router.method(for: lg) == .ddc)
        #expect(env.router.method(for: noDDC) == .gamma)   // no service → software fallback
        #expect(env.router.method(for: dead) == .none)

        // Capabilities land in the snapshot: method plus the DDC support set.
        let caps = env.sink.updates[lg.identity]
        #expect(caps?.brightnessMethod == .ddc)
        #expect(caps?.ddc?.brightness == DDCValue(current: 100, max: 100))
        #expect(env.sink.updates[builtin.identity]?.ddc == nil)
    }

    @Test func overrideBeatsAutomaticChoice() async {
        let env = makeEnvironment()
        let lg = makePowerDisplay(2)
        publish(env.hub, [lg])
        await waitFor { env.manager.support(for: lg.identity)?.brightness != nil }
        #expect(env.router.method(for: lg) == .ddc)

        env.router.setMethodOverride(.gamma, for: lg.identity)
        #expect(env.router.method(for: lg) == .gamma)
        #expect(env.sink.updates[lg.identity]?.brightnessMethod == .gamma)

        // `.none` here must be the enum case, not Optional nil — spell it out.
        env.router.setMethodOverride(BrightnessMethod.none, for: lg.identity)
        #expect(env.router.method(for: lg) == .none)

        env.router.setMethodOverride(nil, for: lg.identity)
        #expect(env.router.method(for: lg) == .ddc)
    }

    @Test func brightnessReadNormalizedWritesScaled() async {
        let env = makeEnvironment()
        let builtin = makePowerDisplay(1, builtin: true)
        let lg = makePowerDisplay(2)
        env.panel.values[1] = 0.5
        publish(env.hub, [builtin, lg])
        await waitFor { env.manager.support(for: lg.identity)?.brightness != nil }
        let transport = env.provider.transport(forID: 2)
        let writesDone = transport?.writeCalls.count ?? 0

        #expect(await env.router.brightness(of: lg) == 1.0)          // 100 of 100
        #expect(await env.router.brightness(of: builtin) == 0.5)

        env.router.setBrightness(0.4, for: lg)
        env.router.setBrightness(0.7, for: builtin)
        let scaled = DDCPacket.setFeatureRequest(vcp: VCPCode.brightness.rawValue, value: 40)
        await waitFor { transport?.writeCalls.count ?? 0 >= writesDone + 2 }
        #expect(transport?.writeCalls.contains(scaled) == true)
        #expect(env.panel.values[1] == 0.7)
    }

    @Test func levelEchoCoversAllDisplaysAndSync() async {
        let env = makeEnvironment(syncEnabled: true)
        let builtin = makePowerDisplay(1, builtin: true)
        let lg = makePowerDisplay(2)
        env.panel.values[1] = 0.5
        var echoes: [(identity: DisplayIdentity, level: Double)] = []
        env.router.onLevelChange = { identity, level in echoes.append((identity, level)) }
        publish(env.hub, [builtin, lg])
        await waitFor { env.manager.support(for: lg.identity)?.brightness != nil }

        // «All displays» must echo every display, not just the master (menu sliders).
        env.router.setBrightnessForAll(0.4)
        #expect(echoes.contains { $0.identity == builtin.identity && abs($0.level - 0.4) < 0.001 })
        #expect(echoes.contains { $0.identity == lg.identity && abs($0.level - 0.4) < 0.001 })

        // The built-in moves (system keys) → the sync tick echoes the external's new level.
        echoes = []
        env.panel.values[1] = 0.8
        env.router.syncTick()
        #expect(echoes.contains { $0.identity == builtin.identity && abs($0.level - 0.8) < 0.001 })
        #expect(echoes.contains { $0.identity == lg.identity && abs($0.level - 0.8) < 0.001 })
        env.router.stop()
    }

    @Test func syncWithBuiltinAppliesAndReanchorsOffsets() async {
        let env = makeEnvironment(syncEnabled: true)
        let builtin = makePowerDisplay(1, builtin: true)
        let lg = makePowerDisplay(2)
        env.panel.values[1] = 0.5
        publish(env.hub, [builtin, lg])
        await waitFor { env.manager.support(for: lg.identity)?.brightness != nil }
        let transport = env.provider.transport(forID: 2)

        env.router.syncTick()  // built-in 0.5, no offset yet → LG to 0.5
        let half = DDCPacket.setFeatureRequest(vcp: VCPCode.brightness.rawValue, value: 50)
        await waitFor { transport?.writeCalls.contains(half) == true }

        // User moves the LG slider to 0.8 while sync is on → offset re-anchors to 0.3.
        env.router.setBrightness(0.8, for: lg)
        await waitFor { env.router.syncOffset(for: lg.identity) > 0 }
        #expect(abs(env.router.syncOffset(for: lg.identity) - 0.3) < 0.001)

        // The built-in moves to 0.6 → the next tick takes the LG to 0.9.
        env.panel.values[1] = 0.6
        env.router.syncTick()
        let top = DDCPacket.setFeatureRequest(vcp: VCPCode.brightness.rawValue, value: 90)
        await waitFor { transport?.writeCalls.contains(top) == true }
        env.router.stop()
    }

    @Test func brightnessForAllTouchesOnlyControllableDisplays() async {
        let env = makeEnvironment()
        let builtin = makePowerDisplay(1, builtin: true)
        let lg = makePowerDisplay(2)
        let dead = makePowerDisplay(4, online: false)
        publish(env.hub, [builtin, lg, dead])
        await waitFor { env.manager.support(for: lg.identity)?.brightness != nil }
        let transport = env.provider.transport(forID: 2)

        env.router.setBrightnessForAll(0.4)
        let scaled = DDCPacket.setFeatureRequest(vcp: VCPCode.brightness.rawValue, value: 40)
        await waitFor { transport?.writeCalls.contains(scaled) == true }
        #expect(env.panel.brightness(for: 1) == 0.4)
    }

    @Test func gammaFallbackWritesTheScaledTable() async {
        let env = makeEnvironment()
        let gammaControl = env.gammaControl
        gammaControl.tables = [5: GammaTables(red: [0, 0.5, 1], green: [0, 0.5, 1], blue: [0, 0.5, 1])]
        let noDDC = makePowerDisplay(5)
        publish(env.hub, [noDDC])

        env.router.setBrightness(0.5, for: noDDC)
        #expect(gammaControl.writes.last?.tables.red == [0, 0.25, 0.5])
        #expect(await env.router.brightness(of: noDDC) == 0.5)
    }

    @Test func sleepPauseReachesTheDDCChannels() async {
        let env = makeEnvironment()
        let lg = makePowerDisplay(2)
        publish(env.hub, [lg])
        await waitFor { env.manager.support(for: lg.identity)?.brightness != nil }
        let transport = env.provider.transport(forID: 2)
        await waitFor { transport?.writeCalls.isEmpty == false }
        let writesWhileAwake = transport?.writeCalls.count ?? 0

        env.router.setScreenSleepPaused(true)
        try? await Task.sleep(for: .milliseconds(20))  // let the pause reach the channels
        env.router.setBrightness(0.2, for: lg)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(transport?.writeCalls.count == writesWhileAwake)  // bus stays quiet while asleep
    }
}
