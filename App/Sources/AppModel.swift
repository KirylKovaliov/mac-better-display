import CoreGraphics
import AppKit
import DisplayCore
import Observation

/// Single app state object: creates DisplayCore services, subscribes to their events
/// and exposes state to the views (docs/phases/01-inventory-and-spikes.md, task 1.3).
@MainActor
@Observable
final class AppModel {
    /// Latest inventory snapshot; updated through the hub at `.ui` priority.
    private(set) var snapshot = SystemSnapshot.empty
    /// User name aliases (Settings → Displays, docs/phases/07 §7.3), keyed by
    /// `DisplayIdentity.key`.
    private(set) var displayAliases: [String: String] = [:]
    /// Panel for the change currently awaiting Keep/Revert (phase 2).
    let confirmPanel = ConfirmChangePanelController()

    let settings = AppSettings()
    private(set) var hasDisabledDisplays = false

    /// Profiles storage (`Application Support/MacBetterDisplay/profiles.json`).
    let profileStore: ProfileStore
    /// Every profile application — menu or trigger — goes through the coordinator.
    let profileCoordinator: ApplyCoordinator

    private let inventory: DisplayInventory
    private let modeController: ModeController
    private let powerStore: DisabledDisplaysStore
    private let powerController: PowerController
    private let watchdog: PowerWatchdog
    private let ddcManager: DDCManager
    private let gammaDimmer: GammaDimmer
    private let brightnessRouter: BrightnessRouter
    private let triggerRunner: TriggerRunner
    private let displaySetSource: DisplaySetSource
    private let lidSource: LidSource
    private let powerSourceSource: PowerSourceSource
    private let appLaunchSource = AppLaunchSource()
    /// `NSWorkspace.didWakeNotification` forwarded into the trigger pipeline.
    private let wakeEvents = EventPublisher()
    private var subscription: SubscriptionToken?
    private var wakeObserver: NSObjectProtocol?
    private var sleepObservers: [NSObjectProtocol] = []

    init() {
        let system = CGDisplaySystem()
        powerStore = DisabledDisplaysStore(settings: settings)
        let inv = DisplayInventory(system: system, disabledDisplays: powerStore)
        inventory = inv
        modeController = ModeController(system: system)
        powerController = PowerController(system: system, settings: settings, registry: powerStore)
        watchdog = PowerWatchdog(hub: inv.hub, controller: powerController,
                                 registry: powerStore, settings: settings) {
            // The watchdog wants reality after an event (wake): force a fresh read.
            inv.refresh()
            return inv.snapshot
        }
        ddcManager = DDCManager(hub: inv.hub, provider: IOAVTransportProvider())
        gammaDimmer = GammaDimmer(hub: inv.hub)
        brightnessRouter = BrightnessRouter(hub: inv.hub, inventory: inv, ddc: ddcManager,
                                            gamma: gammaDimmer, settings: settings)
        profileStore = ProfileStore()
        let panel = confirmPanel
        let applier = ProfileApplier(system: system, power: powerController, snapshots: inv,
                                     waiter: HubReconfigurationWaiter(hub: inv.hub),
                                     brightness: brightnessRouter, volume: ddcManager,
                                     confirmer: PendingChangeConfirmer(present: { change in
                                         // The applier's «Keep?» panel is the same HUD
                                         // the menu mode/power paths use.
                                         panel.present(change)
                                     }),
                                     settings: settings)
        profileCoordinator = ApplyCoordinator(applier: applier)
        displaySetSource = DisplaySetSource(hub: inv.hub)
        lidSource = LidSource(hub: inv.hub)
        powerSourceSource = PowerSourceSource(hub: inv.hub)
        triggerRunner = TriggerRunner(coordinator: profileCoordinator, store: profileStore,
                                      snapshots: inv, settings: settings,
                                      sources: [displaySetSource, lidSource, powerSourceSource,
                                               appLaunchSource, wakeEvents])
    }

    /// Called from the app delegate once the app finished launching.
    func start() {
        guard subscription == nil else { return }
        // Watchdog subscribes first so `.safety` runs before `.ui` on every change.
        watchdog.start()
        ddcManager.start()
        gammaDimmer.start()
        brightnessRouter.onLevelChange = { [weak self] identity, level in
            // Echo applied levels into the observable dictionary so every slider moves.
            guard let self, self.brightnessLevels[identity] != level else { return }
            self.brightnessLevels[identity] = level
        }
        brightnessRouter.start()
        subscription = inventory.hub.subscribe(.ui) { [weak self] change in
            guard let self else { return }
            self.snapshot = change.current
            self.hasDisabledDisplays = change.current.displays.contains { $0.powerState != .on }
            // Display disappeared while awaiting confirmation: nothing to revert on
            // (docs/phases/02-modes.md, task 2.3).
            if let pending = PendingChange.current,
               change.current.display(pending.displayToShowOn) == nil {
                pending.cancelWithoutRevert()
            }
        }
        inventory.start()
        // Triggers last: the store and the first snapshot are ready, the launch
        // event can then consult both (docs/phases/05 §5.6).
        triggerRunner.start()
        appLaunchSource.launched()
        // A reboot resets the system-side off, so a record whose display came back is
        // stale (task 3.6); dropping it and refreshing re-stamps the panel as lit
        // before the UI settles on the wrong picture.
        if powerStore.purgeRelitAfterLaunch(with: inventory.snapshot) > 0 {
            inventory.refresh()
        }
        displayAliases = Self.decodeAliases(settings)
        observeWake()
        observeScreenSleep()
    }

    /// Quit hook (`applicationWillTerminate`, docs/phases/03-builtin-power.md, task 3.6):
    /// without the watchdog running, a disabled built-in could leave the user in the
    /// dark after the externals are unplugged — re-enable on quit unless disabled.
    func shutdown() {
        triggerRunner.stop()
        displaySetSource.stop()
        lidSource.stop()
        powerSourceSource.stop()
        appLaunchSource.stop()
        wakeEvents.finish()
        watchdog.stop()
        brightnessRouter.stop()
        brightnessRouter.onLevelChange = nil
        ddcManager.stop()
        // Quitting must give the factory gamma back (docs/phases/04, acceptance).
        gammaDimmer.restoreAll()
        gammaDimmer.stop()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        for observer in sleepObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        sleepObservers = []
        guard settings.bool(forKey: AppSettings.Key.reenableOnQuit, default: true) else { return }
        powerController.reenableAll(in: snapshot)
    }

    /// Launch with Option held, menu item (docs/phases/03-builtin-power.md, task 3.5).
    func emergencyReset() {
        inventory.refresh()
        EmergencyReset.execute(controller: powerController, modes: modeController,
                               snapshot: inventory.snapshot)
    }

    // MARK: - Power (phase 3)

    /// UI pre-check: `nil` when the built-in toggle is active.
    func disablingBlock(for display: DisplayState) -> PowerController.Unavailability? {
        powerController.disablingUnavailable(for: display, in: snapshot)
    }

    func setPower(_ display: DisplayState, enabled: Bool) {
        if enabled {
            _ = powerController.setEnabled(true, displayID: display.id, in: snapshot)
            return
        }
        // Panel target: the display that stays lit — the current main external, then any
        // lit external (the built-in itself may vanish from `NSScreen.screens`).
        let external = snapshot.displays.first { $0.isMain && !$0.identity.isBuiltin && $0.isActive }
            ?? snapshot.displays.first { !$0.identity.isBuiltin && $0.powerState == .on && $0.isActive }
        guard case .success = powerController.setEnabled(false, displayID: display.id, in: snapshot)
        else { return }
        let change = PendingChange(
            description: .power(displayID: display.id, name: displayName(for: display)),
            displayToShowOn: external?.id ?? display.id,
            timeout: .seconds(15),
            commit: {},
            revert: { [weak self] in
                guard let self else { return }
                _ = self.powerController.setEnabled(true, displayID: display.id, in: self.snapshot)
            }
        )
        confirmPanel.present(change)
    }

    /// Manual refresh from the menu («Обновить»); event-driven refresh keeps running anyway.
    func refresh() {
        inventory.refresh()
    }

    /// Wake reconciliation (docs/phases/03-builtin-power.md, task 3.4).
    private func observeWake() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.wakeEvents.send(.systemDidWake)  // into the trigger pipeline too
                self.watchdog.systemDidWake()
            }
        }
    }

    /// Screen sleep: DDC goes silent — writing I2C to a sleeping monitor can wake or
    /// hang it (docs/reference/ddc.md); wake resumes no earlier than 2 s later.
    private func observeScreenSleep() {
        let center = NSWorkspace.shared.notificationCenter
        sleepObservers.append(center.addObserver(forName: NSWorkspace.screensDidSleepNotification,
                                                 object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.brightnessRouter.setScreenSleepPaused(true) }
        })
        sleepObservers.append(center.addObserver(forName: NSWorkspace.screensDidWakeNotification,
                                                 object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))  // the bus needs quiet time after wake
                self?.brightnessRouter.setScreenSleepPaused(false)
            }
        })
    }

    // MARK: - Brightness (phase 4)

    /// Live slider values keyed by display identity: updated on every applied change
    /// (this display's slider, «All displays», sync, hotkeys) so all rows agree.
    private(set) var brightnessLevels: [DisplayIdentity: Double] = [:]
    private(set) var volumeLevels: [DisplayIdentity: Double] = [:]

    func brightnessMethod(for display: DisplayState) -> BrightnessMethod {
        brightnessRouter.method(for: display)
    }

    /// Current level of a display for its slider; loads from the caches once per appear.
    func brightnessLevel(of display: DisplayState) -> Double? {
        brightnessLevels[display.identity]
    }

    func reloadBrightness(for display: DisplayState) async {
        guard let value = await brightnessRouter.brightness(of: display) else { return }
        if brightnessLevels[display.identity] != value { brightnessLevels[display.identity] = value }
    }

    func setBrightness(_ level: Double, for display: DisplayState) {
        brightnessRouter.setBrightness(level, for: display)
    }

    func setBrightnessForAll(_ level: Double) {
        brightnessRouter.setBrightnessForAll(level)
    }

    /// The display whose level the shared «All displays» slider shows first.
    var brightnessMasterDisplay: DisplayState? {
        snapshot.displays.first { $0.identity.isBuiltin && brightnessRouter.method(for: $0) != .none }
            ?? snapshot.displays.first { brightnessRouter.method(for: $0) != .none }
    }

    func volumeLevel(of display: DisplayState) -> Double? {
        volumeLevels[display.identity]
    }

    func reloadVolume(for display: DisplayState) async {
        guard let value = await ddcManager.cachedFraction(.volume, for: display.identity) else { return }
        if volumeLevels[display.identity] != value { volumeLevels[display.identity] = value }
    }

    func setVolume(_ level: Double, for display: DisplayState) {
        ddcManager.setVolume(level, for: display.identity)
        volumeLevels[display.identity] = level  // optimistic echo; the menu shows the set value
    }

    func setMute(_ muted: Bool, for display: DisplayState) {
        ddcManager.setMute(muted, for: display.identity)
    }

    /// Manual mode switch from the menu (docs/phases/02-modes.md, 2.2/2.3): apply
    /// `.forSession` so an unconfirmed change is forgotten, then wait for Keep/Revert.
    func applyMode(_ mode: DisplayMode, to display: DisplayState) {
        guard let previous = display.currentMode, previous != mode else { return }
        do {
            try modeController.apply(mode, to: display.id, option: .forSession)
        } catch {
            Log.modes.error("Menu mode apply rejected: \(String(describing: error), privacy: .public)")
            return
        }
        let change = PendingChange(
            description: .mode(displayID: display.id, mode: ModeSpec(mode: mode)),
            displayToShowOn: display.id,
            timeout: .seconds(15),
            commit: { [modeController] in
                try modeController.apply(mode, to: display.id, option: .permanently)
            },
            revert: { [modeController] in
                try modeController.apply(previous, to: display.id, option: .forSession)
            }
        )
        confirmPanel.present(change)
    }

    /// Display name chain (task 1.3): user alias → system localized name → EDID
    /// product name → generic "Display <id>". The built-in panel has no framebuffer
    /// ProductName, and inactive (mirrored) displays are absent from `NSScreen.screens`,
    /// hence the chain.
    func displayName(for display: DisplayState) -> String {
        if let alias = displayAliases[display.identity.key], !alias.isEmpty { return alias }
        if let screen = NSScreen.screens.first(where: { screenDisplayID($0) == display.id }) {
            let name = screen.localizedName
            if !name.isEmpty { return name }
        }
        let productName = display.identity.productName
        if !productName.isEmpty { return productName }
        // The built-in panel has no EDID ProductName; a generic id would look broken.
        if display.identity.isBuiltin {
            return NSLocalizedString("Built-in Display", comment: "fallback display name")
        }
        return String(format: NSLocalizedString("Display %@", comment: "fallback display name"),
                      "0x" + String(display.id, radix: 16, uppercase: true))
    }

    // MARK: - Settings (phase 7)

    /// User alias for a display (`nil` when unset); empty strings clear it.
    func setAlias(_ alias: String?, for identity: DisplayIdentity) {
        var map = displayAliases
        let trimmed = alias?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            map[identity.key] = nil
        } else {
            map[identity.key] = trimmed
        }
        displayAliases = map
        persistAliases(map)
    }

    private func persistAliases(_ map: [String: String]) {
        if let data = try? JSONEncoder().encode(map) {
            settings.set(data, forKey: AppSettings.Key.displayAliases)
        }
    }

    static func decodeAliases(_ settings: AppSettings) -> [String: String] {
        guard let data = settings.data(forKey: AppSettings.Key.displayAliases) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    /// Global «switch off via» method (docs/phases/03): `auto` prefers SkyLight.
    var powerMethod: PowerMethod {
        get { settings.string(forKey: AppSettings.Key.powerMethod)
            .flatMap(PowerMethod.init(rawValue:)) ?? .auto }
        set { settings.set(newValue.rawValue, forKey: AppSettings.Key.powerMethod) }
    }

    func brightnessMethodOverride(for identity: DisplayIdentity) -> BrightnessMethod? {
        brightnessRouter.methodOverride(for: identity)
    }

    func setBrightnessMethodOverride(_ method: BrightnessMethod?, for identity: DisplayIdentity) {
        brightnessRouter.setMethodOverride(method, for: identity)
    }

    /// Result of the «Test DDC» button (docs/phases/07 §7.3): one VCP brightness read.
    enum DDCProbe: Sendable {
        case ok(DDCValue)
        case noChannel
        case failed(String)
    }

    func probeDDC(for display: DisplayState) async -> DDCProbe {
        guard let channel = ddcManager.channel(for: display.identity) else { return .noChannel }
        do {
            return .ok(try await channel.read(VCPCode.brightness.rawValue))
        } catch {
            Log.ddc.debug("probe failed: \(String(describing: error), privacy: .public)")
            return .failed(String(describing: error))
        }
    }

    /// Applies the arrangement canvas (docs/phases/07 §7.4) as a temporary profile
    /// of power/main/origin only — modes, mirrors and DDC are left untouched.
    func applyArrangement(name: String, frames: [CGDirectDisplayID: CGRect],
                          main: CGDirectDisplayID) async throws {
        guard let profile = arrangementProfile(name: name, frames: frames, main: main) else { return }
        _ = try await profileCoordinator.apply(profile, reason: .settings)
    }

    /// Saves the canvas as a stored profile without applying it.
    @discardableResult
    func saveArrangement(name: String, autoApply: Bool, frames: [CGDirectDisplayID: CGRect],
                         main: CGDirectDisplayID) -> Bool {
        guard var profile = arrangementProfile(name: name, frames: frames, main: main) else {
            return false
        }
        profile.autoApply = autoApply
        return profileStore.save(profile: profile)
    }

    private func arrangementProfile(name: String, frames: [CGDirectDisplayID: CGRect],
                                    main: CGDirectDisplayID) -> Profile? {
        guard let mainFrame = frames[main] else { return nil }
        var rows: [DisplayConfig] = []
        for display in snapshot.displays
        where display.mirrorOf == nil && display.cablePresent != false
            && frames[display.id] != nil {
            let frame = frames[display.id]!
            let origin = Point(x: Double(frame.minX - mainFrame.minX),
                               y: Double(frame.minY - mainFrame.minY))
            rows.append(DisplayConfig(identity: display.identity,
                                      enabled: display.powerState == .on,
                                      isMain: display.id == main, origin: origin))
        }
        guard !rows.isEmpty else { return nil }
        return Profile(name: name, autoApply: false, displays: rows)
    }

    // MARK: - Profiles (phase 5)

    /// Global «Auto-apply profiles» switch: pauses both auto-apply and rules
    /// (docs/phases/05 §5.8).
    var autoApplyEnabled: Bool {
        get { settings.bool(forKey: AppSettings.Key.autoApplyEnabled, default: true) }
        set { settings.set(newValue, forKey: AppSettings.Key.autoApplyEnabled) }
    }

    /// The profile that is the current state right now (menu «current» marker,
    /// docs/phases/05 §5.8): exact identity match *and* an empty
    /// `ProfileVerifier` diff. The last manually applied profile wins ties.
    func currentProfileID() -> UUID? {
        var exact: [UUID] = []
        for profile in profileStore.profiles {
            guard case .exact(let assignment) = DisplayMatcher.match(profile: profile,
                                                                      snapshot: snapshot)
            else { continue }
            guard ProfileVerifier.diff(profile: profile, assignment: assignment,
                                       snapshot: snapshot).isEmpty
            else { continue }
            exact.append(profile.id)
        }
        if let last = profileCoordinator.lastAppliedProfileID, exact.contains(last) {
            return last
        }
        return exact.first
    }

    /// Menu click on a profile (docs/phases/05 §5.8): the coordinator adds the
    /// Keep/Revert confirmation for manual applies itself.
    func applyProfile(_ profile: Profile) {
        Task {
            do {
                _ = try await profileCoordinator.apply(profile, reason: .manualMenu)
            } catch {
                Log.profiles.error("Menu apply failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// «Save Current as Profile…»: brightness/volume come from the live slider
    /// caches; displays are taken from the snapshot by `ProfileCapture`.
    @discardableResult
    func saveCurrentAsProfile(name: String, autoApply: Bool,
                              includeBrightness: Bool = true) -> Profile? {
        let profile = ProfileCapture.make(name: name, autoApply: autoApply, from: snapshot,
                                          brightness: brightnessLevels, volume: volumeLevels,
                                          options: CaptureOptions(
                                              includeBrightness: includeBrightness,
                                              includeVolume: includeBrightness))
        return profileStore.save(profile: profile) ? profile : nil
    }

    /// «Update from Current State» (docs/phases/07 §7.5): re-captures keeping the
    /// profile's id, name and flags, so the store replaces it in place.
    @discardableResult
    func updateProfileFromCurrent(_ profile: Profile) -> Bool {
        var fresh = ProfileCapture.make(name: profile.name, autoApply: profile.autoApply,
                                        from: snapshot,
                                        brightness: brightnessLevels, volume: volumeLevels)
        fresh.id = profile.id
        fresh.createdAt = profile.createdAt
        return profileStore.save(profile: fresh)
    }

    @discardableResult
    func deleteProfile(_ id: UUID) -> Bool {
        profileStore.deleteProfile(id: id)
    }

    // MARK: - Diagnostics (phase 8)

    /// Assembles the report (serials scrubbed by `Diagnostics`), shows the save panel
    /// and writes the file. Log reading runs off-main: OSLogStore iteration is slow.
    func exportDiagnostics() async -> DiagnosticsFileExport {
        let logs = await Task.detached(priority: .utility) { DiagnosticsLogs.recent() }.value
        let info = Bundle.main.infoDictionary
        let report = Diagnostics.Report(
            capturedAt: .now,
            app: Diagnostics.App(
                name: info?["CFBundleName"] as? String ?? "MacBetterDisplay",
                version: info?["CFBundleShortVersionString"] as? String ?? "0",
                build: info?["CFBundleVersion"] as? String ?? "0",
                bundleID: Bundle.main.bundleIdentifier ?? "?",
                executablePath: CommandLine.arguments.first ?? "?",
                fromApplications: Bundle.main.bundlePath.hasPrefix("/Applications/"),
                macOS: ProcessInfo.processInfo.operatingSystemVersionString
            ),
            settings: settings.diagnosticDump(),
            displays: Diagnostics.entries(from: snapshot),
            disabledRecords: Diagnostics.records(powerStore.records),
            symbols: Diagnostics.symbols(using: DlsymResolver()),
            ddcServices: DDCServiceLocator.services().map {
                Diagnostics.Service(path: $0.servicePath, portToken: $0.portToken)
            },
            profiles: Diagnostics.profiles(profileStore.profiles),
            ruleCount: profileStore.rules.count,
            logs: logs
        )
        return await DiagnosticsFileExporter.export(report: report)
    }

    /// `CGDirectDisplayID` behind an `NSScreen` (the `NSScreenNumber` device key).
    private func screenDisplayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
