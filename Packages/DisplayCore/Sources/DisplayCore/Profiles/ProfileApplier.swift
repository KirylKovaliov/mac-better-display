import CoreGraphics
import Foundation

/// Power toggles through the phase-3 controller (registry, guard, methods).
@MainActor
public protocol PowerSwitching: AnyObject {
    @discardableResult
    func setEnabled(_ enabled: Bool, displayID: CGDirectDisplayID,
                    in snapshot: SystemSnapshot) -> Result<Void, PowerController.Failure>
}

extension PowerController: PowerSwitching {}

/// Brightness seam — satisfied by `BrightnessRouter`.
@MainActor
public protocol ProfileBrightnessSetting: AnyObject {
    func setBrightness(_ value: Double, for display: DisplayState)
}

extension BrightnessRouter: ProfileBrightnessSetting {}

/// Volume seam — satisfied by `DDCManager`.
@MainActor
public protocol ProfileVolumeSetting: AnyObject {
    func setVolume(_ fraction: Double, for identity: DisplayIdentity)
}

extension DDCManager: ProfileVolumeSetting {}

/// Executes plans against the system (docs/phases/05 §5.5): staged apply
/// (enable → settle → configure/makeMain/disable → DDC), one CG transaction per
/// `ConfigurationBatch`, confirmation through `PendingChange`, best-effort revert
/// to the «before» state on failure, and the verify-with-retry pass that catches
/// macOS restoring its own arrangement after ours.
@MainActor
public final class ProfileApplier: ProfileApplying {
    private let system: any DisplaySystem
    private let power: any PowerSwitching
    private let snapshots: any SnapshotProviding
    private let waiter: any ReconfigurationWaiting
    private let brightness: any ProfileBrightnessSetting
    private let volume: any ProfileVolumeSetting
    private let notifier: (any ApplyNotifier)?
    private let confirmer: any ApplyConfirming
    private let settings: AppSettings

    public init(system: any DisplaySystem, power: any PowerSwitching,
                snapshots: any SnapshotProviding, waiter: any ReconfigurationWaiting,
                brightness: any ProfileBrightnessSetting, volume: any ProfileVolumeSetting,
                notifier: (any ApplyNotifier)? = nil, confirmer: any ApplyConfirming = PendingChangeConfirmer(),
                settings: AppSettings = AppSettings()) {
        self.system = system
        self.power = power
        self.snapshots = snapshots
        self.waiter = waiter
        self.brightness = brightness
        self.volume = volume
        self.notifier = notifier
        self.confirmer = confirmer
        self.settings = settings
    }

    public func apply(_ profile: Profile, reason: ApplyReason) async throws -> ApplyReport {
        var report = ApplyReport(profileID: profile.id)

        // Match against the live state.
        let before = snapshots.currentSnapshot
        var matched = try resolve(profile, in: before, requiresExact: reason.isAutoApply)
        report.missing = matched.missing
        report.extra = matched.extra

        // Stage A — enable what the profile wants on; display ids may change when
        // a switched-off display comes back, so re-match afterwards (docs/phases/05
        // §5.4: enable first, wait ≤ 3 s, re-snapshot, then plan the rest).
        let enableTargets = profile.displays.compactMap { config -> DisplayState? in
            guard config.enabled == true,
                  let id = matched.assignment[config.identity],
                  let display = before.display(id), display.powerState != .on
            else { return nil }
            return display
        }
        var working = before
        if !enableTargets.isEmpty {
            for display in enableTargets {
                if case .failure(let failure) = power.setEnabled(true, displayID: display.id, in: before) {
                    Log.profiles.error("profile \(profile.id, privacy: .public): enable 0x\(String(format: "%x", display.id), privacy: .public) failed: \(String(describing: failure), privacy: .public)")
                    throw ApplyError.configuration(stage: .enable, cgCode: nil)
                }
                report.stepsExecuted += 1
            }
            await waiter.waitUntilSettled(quiet: .milliseconds(350), timeout: .seconds(3))
            working = snapshots.currentSnapshot
            matched = try resolve(profile, in: working, requiresExact: reason.isAutoApply)
            report.missing = matched.missing
            report.extra = matched.extra
        }

        let planResult = ProfilePlanner.plan(from: working, profile: profile,
                                             assignment: matched.assignment)
        if case .failure(let error) = planResult { throw ApplyError.power(error) }
        let plan = try planResult.get()
        // The anchor the planner used for coordinates (its main or the current one).
        let anchor = planMainID(profile: profile, assignment: matched.assignment, in: working)
            .flatMap { working.display($0) } ?? working.mainDisplay
        // DDC-only or empty plan: run it without confirmation or verification.
        guard plan.contains(where: isConfigurationChange) else {
            try execute(plan, in: working, anchoredAt: anchor, option: .permanently, report: &report)
            return report
        }

        let confirm = ApplyPolicy.requiresConfirmation(reason: reason, plan: plan)
        let option: CGConfigureOption = confirm ? .forSession : .permanently
        do {
            try execute(plan, in: working, anchoredAt: anchor, option: option, report: &report)
        } catch let error as ApplyError {
            var stage: ApplyStage = .configure
            var code: Int?
            if case .configuration(let s, let c) = error { stage = s; code = c }
            revert(to: working)
            notifier?.profileApplyReverted(profile: profile, stage: stage, cgCode: code)
            throw ApplyError.reverted(stage: stage, cgCode: code)
        }

        if confirm {
            report.confirmationShown = true
            let kept = await confirmKeeping(plan: plan, before: working, profile: profile)
            report.kept = kept
            if !kept {
                revert(to: working)
                return report
            }
        }

        report.arrangementRetried = try await verifyAndRetry(profile: profile)
        return report
    }

    // MARK: - Matching

    private struct Matched {
        var assignment: Assignment
        var missing: [DisplayIdentity]
        var extra: [CGDirectDisplayID]
    }

    private func resolve(_ profile: Profile, in snapshot: SystemSnapshot,
                         requiresExact: Bool) throws -> Matched {
        switch DisplayMatcher.match(profile: profile, snapshot: snapshot) {
        case .exact(let map):
            return Matched(assignment: map, missing: [], extra: [])
        case .partial(let map, let missing) where !requiresExact:
            guard !map.isEmpty else { throw ApplyError.noDisplaysMatched }
            return Matched(assignment: map, missing: missing, extra: [])
        case .extraDisplays(let map, let extra) where !requiresExact:
            guard !map.isEmpty else { throw ApplyError.noDisplaysMatched }
            return Matched(assignment: map, missing: [], extra: extra)
        case .partial, .extraDisplays:
            throw ApplyError.notExactMatch
        case .ambiguous:
            throw ApplyError.ambiguousMatch
        }
    }

    /// The display the planner anchored coordinates at (docs/reference/data-model.md:
    /// coordinates count only when the profile's main is connected). Uses the
    /// resolved assignment, not raw identity equality.
    private func planMainID(profile: Profile, assignment: Assignment,
                            in snapshot: SystemSnapshot) -> CGDirectDisplayID? {
        if let identity = profile.displays.first(where: { $0.isMain == true })?.identity,
           let id = assignment[identity], snapshot.display(id) != nil {
            return id
        }
        return snapshot.mainDisplay?.id
    }

    // MARK: - Execution

    /// Steps that touch the configuration (need confirmation and verification).
    private func isConfigurationChange(_ step: PlanStep) -> Bool {
        switch step {
        case .configure(let batch): !batch.modes.isEmpty || !batch.origins.isEmpty
            || !batch.mirror.isEmpty || !batch.unmirror.isEmpty
        case .makeMain, .disable: true
        default: false
        }
    }

    private func execute(_ plan: [PlanStep], in snapshot: SystemSnapshot,
                         anchoredAt anchor: DisplayState?, option: CGConfigureOption,
                         report: inout ApplyReport) throws {
        // The plan's origins are relative to its anchor display; the CG call places
        // in the current space, anchored at the current main. When the anchor is not
        // the current main (the plan will promote it), add the anchor's current
        // origin — `makeMain` then translates the whole space back by that vector,
        // leaving the requested relative layout.
        let anchorOrigin = anchor?.bounds.origin ?? .zero
        let mainOrigin = snapshot.mainDisplay?.bounds.origin ?? .zero
        let shift = CGPoint(x: anchorOrigin.x - mainOrigin.x, y: anchorOrigin.y - mainOrigin.y)

        // DDC commands fire only after the configuration succeeded (§5.4, step 4).
        var ddc: [@MainActor () -> Void] = []

        for step in plan {
            switch step {
            case .enable(let id):
                // Stage A ran before planning; a step here means the display went
                // back off between snapshots — enable it again now.
                if case .failure = power.setEnabled(true, displayID: id, in: snapshot) {
                    throw ApplyError.configuration(stage: .enable, cgCode: nil)
                }
                report.stepsExecuted += 1

            case .configure(var batch):
                if shift != .zero {
                    for (id, point) in batch.origins {
                        batch.origins[id] = Point(x: point.x + shift.x, y: point.y + shift.y)
                    }
                }
                try apply(batch: batch, in: snapshot, option: option)
                report.stepsExecuted += 1

            case .makeMain(let id):
                // Best effort: `CGDisplaySetDisplayMain` is gone on macOS 27 and
                // macOS promotes another display itself when the main goes off;
                // a missing symbol skips promotion, a real failure still aborts.
                let error = system.setMain(id)
                if error == .notImplemented {
                    Log.profiles.info("makeMain 0x\(String(format: "%x", id), privacy: .public) skipped: no system API")
                } else if error != .success {
                    throw ApplyError.configuration(stage: .makeMain, cgCode: Int(error.rawValue))
                }
                report.stepsExecuted += 1

            case .disable(let id):
                if case .failure = power.setEnabled(false, displayID: id, in: snapshot) {
                    throw ApplyError.configuration(stage: .disable, cgCode: nil)
                }
                report.stepsExecuted += 1

            case .setBrightness(let id, let value):
                guard let display = snapshot.display(id) else { continue }
                let brightness = self.brightness
                ddc.append { brightness.setBrightness(value, for: display) }

            case .setContrast(let id, _):
                // Deliberately unused: the LG replies an ambient value (hardware.md).
                Log.profiles.info("contrast step for 0x\(String(format: "%x", id), privacy: .public) ignored")

            case .setVolume(let id, let value):
                guard let identity = snapshot.display(id)?.identity else { continue }
                let volume = self.volume
                ddc.append { volume.setVolume(value, for: identity) }
            }
        }
        for run in ddc { run() }
    }

    private func apply(batch: ConfigurationBatch, in snapshot: SystemSnapshot,
                       option: CGConfigureOption) throws {
        let transaction = try system.begin()
        do {
            try transaction.apply(batch, modes: { id, spec in
                guard let display = snapshot.display(id) else { return nil }
                return ModeCatalog(modes: display.availableModes, current: display.currentMode)
                    .bestMatch(for: spec)
            })
            try transaction.commit(option)
        } catch {
            transaction.cancel()
            let code: Int?
            switch error {
            case DisplaySystemError.cgError(let cg): code = Int(cg.rawValue)
            case DisplaySystemError.modeNotFound(_, let modeID): code = Int(modeID)
            default: code = nil
            }
            Log.profiles.error("configure transaction failed: \(String(describing: error), privacy: .public)")
            throw ApplyError.configuration(stage: .configure, cgCode: code)
        }
    }

    // MARK: - Confirmation

    /// Shows the «Keep?» panel for manual applies of plans that change modes or
    /// switch displays off (docs/reference/core-api.md). Configuration already
    /// happened with `.forSession`; «Keep» commits it permanently, «Revert» or a
    /// timeout restores the «before» state.
    private func confirmKeeping(plan: [PlanStep], before: SystemSnapshot,
                                profile: Profile) async -> Bool {
        guard let description = confirmationDescription(for: plan, profile: profile) else {
            return true
        }
        let timeout = Duration.seconds(
            settings.double(forKey: AppSettings.Key.confirmTimeoutSeconds, default: 20))
        let kept = await confirmer.keep(description: description,
                                        displayToShowOn: description.displayID,
                                        timeout: timeout)
        if kept {
            // «Keep»: re-push the session-scoped configuration permanently.
            var batch = ConfigurationBatch()
            for step in plan {
                if case .configure(let configured) = step { batch.merge(configured) }
            }
            if !batch.isEmpty {
                do {
                    try apply(batch: batch, in: before, option: .permanently)
                } catch {
                    // Logged by `apply`; the change stays session-scoped.
                }
            }
        }
        return kept
    }

    private func confirmationDescription(for plan: [PlanStep],
                                         profile: Profile) -> ChangeDescription? {
        // The panel names the profile; the first mode/disable target only picks
        // the display the panel appears on.
        for step in plan {
            if case .configure(let batch) = step,
               let (id, _) = batch.modes.sorted(by: { $0.key < $1.key }).first {
                return .profile(displayID: id, name: profile.name)
            }
        }
        for step in plan {
            if case .disable(let id) = step {
                return .profile(displayID: id, name: profile.name)
            }
        }
        return nil
    }

    // MARK: - Revert

    /// Best-effort restore of the «before» state (docs/phases/05 §5.5): switch back
    /// on what was on, promote the old main first so coordinates live in the old
    /// space, then modes, origins and mirrors. Failure is only logged.
    private func revert(to before: SystemSnapshot) {
        Log.profiles.info("reverting to the pre-apply state")
        let now = snapshots.currentSnapshot

        for display in before.displays where display.powerState == .on {
            if let current = now.display(display.id), current.powerState != .on {
                if case .failure = power.setEnabled(true, displayID: display.id, in: now) {
                    Log.profiles.error("revert: enable 0x\(String(format: "%x", display.id), privacy: .public) failed")
                }
            }
        }

        // Promote the old main before placing anything: origins live in the
        // main-anchored space and both snapshots are anchored at their own main.
        if let beforeMain = before.mainDisplay, beforeMain.id != now.mainDisplay?.id,
           now.display(beforeMain.id) != nil {
            let error = system.setMain(beforeMain.id)
            if error != .success {
                Log.profiles.error("revert: setMain 0x\(String(format: "%x", beforeMain.id), privacy: .public) failed (\(error.rawValue, privacy: .public))")
            }
        }

        var batch = ConfigurationBatch()
        for display in before.displays {
            guard now.display(display.id) != nil else { continue }
            if let mode = display.currentMode {
                let spec = ModeSpec(mode: mode)
                let current = now.display(display.id)?.currentMode
                if current == nil || !spec.matches(current!) {
                    batch.modes[display.id] = spec
                }
            }
        }
        // Mirrors and coordinates only for displays both snapshots still see. Both
        // snapshots are anchored at their own main, and the promotion above put
        // the current space back into the «before» space — origins are comparable.
        for display in before.displays {
            guard let current = now.display(display.id) else { continue }
            switch (display.mirrorOf, current.mirrorOf) {
            case (nil, .some):
                batch.unmirror.append(display.id)
            case let (.some(source), nil):
                if now.display(source) != nil {
                    batch.mirror.append(MirrorPair(display: display.id, source: source))
                }
            case let (.some(source), .some(actual)) where source != actual:
                batch.unmirror.append(display.id)
                if now.display(source) != nil {
                    batch.mirror.append(MirrorPair(display: display.id, source: source))
                }
            default:
                break
            }
            if display.mirrorOf == nil, current.mirrorOf == nil,
               display.bounds.origin != (before.mainDisplay?.bounds.origin ?? .zero) {
                let actual = current.bounds.origin
                if abs(display.bounds.origin.x - actual.x) >= 1
                    || abs(display.bounds.origin.y - actual.y) >= 1 {
                    batch.origins[display.id] = Point(x: display.bounds.origin.x,
                                                      y: display.bounds.origin.y)
                }
            }
        }
        guard !batch.isEmpty, let transaction = try? system.begin() else { return }
        do {
            try transaction.apply(batch, modes: { id, spec in
                guard let display = now.display(id) else { return nil }
                return ModeCatalog(modes: display.availableModes, current: display.currentMode)
                    .bestMatch(for: spec)
            })
            try transaction.commit(.permanently)
        } catch {
            transaction.cancel()
            Log.profiles.error("revert transaction failed: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - Verify

    /// macOS keeps its own arrangement per monitor set and may push it back after
    /// our commit (docs/phases/05 §5.5); detect it through `ProfileVerifier` and
    /// re-run the configuration part of the plan once.
    private func verifyAndRetry(profile: Profile) async throws -> Bool {
        await waiter.waitUntilSettled(quiet: .milliseconds(300), timeout: .seconds(2))
        let snapshot = snapshots.currentSnapshot
        guard let matched = try? resolve(profile, in: snapshot, requiresExact: false) else {
            return false
        }
        let deviations = ProfileVerifier.diff(profile: profile, assignment: matched.assignment,
                                              snapshot: snapshot)
        let structural = deviations.filter { deviation in
            switch deviation {
            case .origin, .mode, .main, .mirror: return true
            case .power: return false
            }
        }
        guard !structural.isEmpty else { return false }
        Log.profiles.info("profile \(profile.id, privacy: .public): \(structural.count, privacy: .public) structural deviations after apply, retrying once")
        let plan = ProfilePlanner.plan(from: snapshot, profile: profile,
                                       assignment: matched.assignment)
        guard let plan = try? plan.get() else { return false }
        var configureOnly: [PlanStep] = []
        for step in plan {
            switch step {
            case .configure, .makeMain: configureOnly.append(step)
            default: break
            }
        }
        guard !configureOnly.isEmpty else { return false }
        let anchor = planMainID(profile: profile, assignment: matched.assignment, in: snapshot)
            .flatMap { snapshot.display($0) } ?? snapshot.mainDisplay
        var report = ApplyReport(profileID: profile.id)
        do {
            try execute(configureOnly, in: snapshot, anchoredAt: anchor,
                        option: .permanently, report: &report)
        } catch let error as ApplyError {
            var stage: ApplyStage = .configure
            var code: Int?
            if case .configuration(let s, let c) = error { stage = s; code = c }
            notifier?.profileApplyFailed(profile: profile, stage: stage, cgCode: code)
            throw ApplyError.reverted(stage: stage, cgCode: code)
        }
        return true
    }
}
