import CoreGraphics
import Foundation
import Testing

@testable import DisplayCore

private func tIdentity(_ product: UInt32, serial: UInt32, builtin: Bool = false) -> DisplayIdentity {
    DisplayIdentity(vendorID: builtin ? 0x610 : 0x1E6D, productID: product, serialNumber: serial,
                    alphanumericSerial: nil, uuid: nil, isBuiltin: builtin,
                    productName: builtin ? "Color LCD" : "LG HDR 4K",
                    manufactureYear: nil, manufactureWeek: nil, portHint: nil)
}

private func tState(_ id: CGDirectDisplayID, _ identity: DisplayIdentity,
                    main: Bool = false) -> DisplayState {
    DisplayState(id: id, identity: identity, isOnline: true, isActive: true,
                 powerState: .on, isMain: main, mirrorOf: nil,
                 bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080), rotation: 0,
                 currentMode: nil, availableModes: [])
}

/// A fixed clock so cooldowns are exact.
private let tNow = Date(timeIntervalSince1970: 2_000_000_000)

@Suite("TriggerEngine")
struct TriggerEngineTests {
    private let left = tIdentity(30470, serial: 111)
    private let right = tIdentity(30471, serial: 222)
    private let unknown = tIdentity(30472, serial: 333)

    /// Two LGs, nothing else — a profile over both matches `.exact`.
    private var desk: SystemSnapshot {
        SystemSnapshot(displays: [tState(0x2, left, main: true), tState(0x4, right)])
    }

    private func profile(_ name: String, autoApply: Bool, identities: [DisplayIdentity],
                         id: UUID = UUID(), updatedAt: Date = tNow) -> Profile {
        Profile(id: id, name: name, autoApply: autoApply,
                displays: identities.map { DisplayConfig(identity: $0, enabled: true) },
                createdAt: updatedAt, updatedAt: updatedAt)
    }

    private func rule(_ event: TriggerEvent, profileID: UUID, enabled: Bool = true,
                      condition: TriggerCondition? = nil, id: UUID = UUID()) -> TriggerRule {
        TriggerRule(id: id, isEnabled: enabled, event: event, condition: condition,
                    profileID: profileID)
    }

    // MARK: - Explicit rules

    @Test("a rule for the event wins and carries its id in the reason")
    func explicitRule() {
        let p = profile("Dock", autoApply: false, identities: [left, right])
        let r = rule(.displaySetChanged, profileID: p.id)
        let decision = TriggerEngine.decide(.init(event: .displaysReconfigured, now: tNow,
                                                  snapshot: desk, profiles: [p], rules: [r],
                                                  autoApplyEnabled: false,
                                                  lastAppliedProfileID: nil))
        #expect(decision == .apply(profileID: p.id, reason: .rule(r.id), cooldownKey: r.id))
    }

    @Test("disabled rules, unsatisfied conditions and missing profiles do not fire")
    func ruleFiltering() {
        let p = profile("Dock", autoApply: false, identities: [left, right])
        let cases: [TriggerRule] = [
            rule(.displaySetChanged, profileID: p.id, enabled: false),
            rule(.displaySetChanged, profileID: p.id,
                 condition: .displaysPresent([unknown])),
            rule(.displaySetChanged, profileID: UUID()),   // profile deleted
            rule(.lidClosed, profileID: p.id),             // other event
        ]
        for r in cases {
            let decision = TriggerEngine.decide(.init(event: .displaysReconfigured, now: tNow,
                                                      snapshot: desk, profiles: [p], rules: [r],
                                                      autoApplyEnabled: false,
                                                      lastAppliedProfileID: nil))
            if case .apply = decision { Issue.record("rule \(r.id) must not fire") }
        }
    }

    @Test("a satisfied condition fires; the first matching rule wins")
    func conditionsAndOrder() {
        let p1 = profile("A", autoApply: false, identities: [left, right])
        let p2 = profile("B", autoApply: false, identities: [left, right])
        let r1 = rule(.displaySetChanged, profileID: p1.id,
                      condition: .displaysPresent([unknown]))
        let r2 = rule(.displaySetChanged, profileID: p2.id)
        let decision = TriggerEngine.decide(.init(event: .displaysReconfigured, now: tNow,
                                                  snapshot: desk, profiles: [p1, p2],
                                                  rules: [r1, r2], autoApplyEnabled: false,
                                                  lastAppliedProfileID: nil))
        #expect(decision == .apply(profileID: p2.id, reason: .rule(r2.id), cooldownKey: r2.id))
    }

    // MARK: - Cooldown

    @Test("the same rule within the cooldown is skipped; after it — fires again")
    func cooldown() {
        let p = profile("Dock", autoApply: false, identities: [left, right])
        let r = rule(.displaySetChanged, profileID: p.id)
        func decide(_ firedAgo: TimeInterval?) -> TriggerDecision {
            var last: [UUID: Date] = [:]
            if let firedAgo { last[r.id] = tNow.addingTimeInterval(-firedAgo) }
            return TriggerEngine.decide(.init(event: .displaysReconfigured, now: tNow,
                                              snapshot: desk, profiles: [p], rules: [r],
                                              autoApplyEnabled: false, lastAppliedProfileID: nil,
                                              lastFiredAt: last, ruleCooldown: 5))
        }
        #expect(decide(4.9) == .skip(.coolingDown))
        #expect(decide(5.1) == .apply(profileID: p.id, reason: .rule(r.id), cooldownKey: r.id))
        #expect(decide(nil) == .apply(profileID: p.id, reason: .rule(r.id), cooldownKey: r.id))
    }

    // MARK: - auto-apply fallback

    @Test("displaySetChanged without a rule falls back to the exact autoApply profile")
    func autoApplyFallback() {
        let p = profile("Desk", autoApply: true, identities: [left, right])
        let decision = TriggerEngine.decide(.init(event: .displaysReconfigured, now: tNow,
                                                  snapshot: desk, profiles: [p], rules: [],
                                                  autoApplyEnabled: true,
                                                  lastAppliedProfileID: nil))
        #expect(decision == .apply(profileID: p.id, reason: .autoApply,
                                   cooldownKey: TriggerEngine.autoApplyCooldownKey))
    }

    @Test("several exact autoApply profiles: the last applied wins, then the newest")
    func autoApplyTieBreak() {
        let old = profile("Old", autoApply: true, identities: [left, right],
                          updatedAt: tNow.addingTimeInterval(-100))
        let fresh = profile("Fresh", autoApply: true, identities: [left, right],
                            updatedAt: tNow.addingTimeInterval(-1))
        func decide(lastApplied: UUID?) -> UUID? {
            let decision = TriggerEngine.decide(.init(event: .displaysReconfigured, now: tNow,
                                                      snapshot: desk, profiles: [old, fresh],
                                                      rules: [], autoApplyEnabled: true,
                                                      lastAppliedProfileID: lastApplied))
            if case .apply(let id, _, _) = decision { return id }
            return nil
        }
        #expect(decide(lastApplied: old.id) == old.id)
        #expect(decide(lastApplied: nil) == fresh.id)
    }

    @Test("auto-apply needs the global switch, an exact match and a listenable event")
    func autoApplyGuards() {
        let p = profile("Desk", autoApply: true, identities: [left])   // `right` is extra
        func decide(_ event: SystemEvent, enabled: Bool = true) -> TriggerDecision.Skip? {
            let decision = TriggerEngine.decide(.init(event: event, now: tNow, snapshot: desk,
                                                      profiles: [p], rules: [],
                                                      autoApplyEnabled: enabled,
                                                      lastAppliedProfileID: nil))
            if case .skip(let why) = decision { return why }
            return nil
        }
        #expect(decide(.displaysReconfigured, enabled: false) == .autoApplyDisabled)
        #expect(decide(.displaysReconfigured) == .noExactAutoApply)
        #expect(decide(.lidClosed) == .noRule)          // no fallback for the lid
        #expect(decide(.screensDidWake) == .notATriggerEvent)
        #expect(decide(.powerSourceChanged(.ups)) == .notATriggerEvent)
    }

    @Test("appLaunch uses the fallback with the .launch reason")
    func launch() {
        let p = profile("Desk", autoApply: true, identities: [left, right])
        let decision = TriggerEngine.decide(.init(event: .appLaunched, now: tNow, snapshot: desk,
                                                  profiles: [p], rules: [], autoApplyEnabled: true,
                                                  lastAppliedProfileID: nil))
        #expect(decision == .apply(profileID: p.id, reason: .launch,
                                   cooldownKey: TriggerEngine.autoApplyCooldownKey))
    }

    @Test("power events map to rule events; AC fires powerAC")
    func powerEvents() {
        let p = profile("Battery", autoApply: false, identities: [left, right])
        let r = rule(.powerBattery, profileID: p.id)
        let battery = TriggerEngine.decide(.init(event: .powerSourceChanged(.battery), now: tNow,
                                                 snapshot: desk, profiles: [p], rules: [r],
                                                 autoApplyEnabled: true, lastAppliedProfileID: nil))
        #expect(battery == .apply(profileID: p.id, reason: .rule(r.id), cooldownKey: r.id))
        let ac = TriggerEngine.decide(.init(event: .powerSourceChanged(.ac), now: tNow,
                                            snapshot: desk, profiles: [p], rules: [r],
                                            autoApplyEnabled: true, lastAppliedProfileID: nil))
        #expect(ac == .skip(.noRule))
    }
}
