import CoreGraphics
import Testing

@testable import DisplayCore

/// Records transactions and mode applications instead of touching CoreGraphics.
@MainActor
final class FakeDisplaySystem: DisplaySystem {
    struct Applied: Equatable {
        var displayID: CGDirectDisplayID
        var mode: DisplayMode
        var option: CGConfigureOption
    }

    private(set) var applied: [Applied] = []
    var beginError: Error?
    var setModeError: Error?
    var commitError: Error?

    func onlineDisplayIDs() -> [CGDirectDisplayID] { [] }
    func state(of id: CGDirectDisplayID) -> RawDisplayState? { nil }
    func modes(of id: CGDirectDisplayID) -> [DisplayMode] { [] }

    func begin() throws -> any ConfigurationTransaction {
        if let beginError { throw beginError }
        return FakeTransaction(system: self)
    }

    fileprivate final class FakeTransaction: ConfigurationTransaction {
        // Kept alive until commit/cancel; single-use like the real transaction.
        private unowned(unsafe) var system: FakeDisplaySystem
        private var pending: (CGDirectDisplayID, DisplayMode)?

        init(system: FakeDisplaySystem) { self.system = system }

        func setMode(_ mode: DisplayMode, for id: CGDirectDisplayID) throws {
            if let setModeError = system.setModeError { throw setModeError }
            pending = (id, mode)
        }

        func setOrigin(_ origin: Point, for id: CGDirectDisplayID) throws {}
        func setMirror(of id: CGDirectDisplayID, source: CGDirectDisplayID?) throws {}
        func setEnabled(_ enabled: Bool, for id: CGDirectDisplayID) throws {}

        func commit(_ option: CGConfigureOption) throws {
            if let commitError = system.commitError { throw commitError }
            guard let (id, mode) = pending else { return }
            pending = nil
            system.applied.append(Applied(displayID: id, mode: mode, option: option))
        }

        func cancel() { pending = nil }
    }
}

struct ModeControllerTests {
    private static let mode = DisplayMode(ioModeID: 153, width: 2560, height: 1440,
                                          pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60,
                                          isUsableForDesktop: true, isNative: false, isDefault: false)

    @MainActor @Test func appliesWithGivenOption() throws {
        let system = FakeDisplaySystem()
        let controller = ModeController(system: system)
        // Manual menu path: session-only first…
        try controller.apply(Self.mode, to: 0x10, option: .forSession)
        #expect(system.applied == [.init(displayID: 0x10, mode: Self.mode, option: .forSession)])
        // …and «Keep» re-applies the same mode permanently.
        try controller.apply(Self.mode, to: 0x10, option: .permanently)
        #expect(system.applied.last?.option == .permanently)
    }

    @MainActor @Test func mapsModeNotFoundToModeError() {
        let system = FakeDisplaySystem()
        system.setModeError = DisplaySystemError.modeNotFound(displayID: 0x10, modeID: 999)
        let controller = ModeController(system: system)
        #expect(throws: ModeError.modeNotFound(displayID: 0x10, modeID: 999)) {
            try controller.apply(Self.mode, to: 0x10, option: .forSession)
        }
        #expect(system.applied.isEmpty)
    }

    @MainActor @Test func mapsCGErrors() {
        let system = FakeDisplaySystem()
        system.commitError = DisplaySystemError.cgError(.notImplemented)
        let controller = ModeController(system: system)
        #expect(throws: ModeError.configurationFailed(.notImplemented)) {
            try controller.apply(Self.mode, to: 0x10, option: .permanently)
        }
        #expect(system.applied.isEmpty)
    }

    /// The wiring the menu uses: `.forSession` now, `.permanently` on «Keep»,
    /// previous mode restored on «Revert»/timeout.
    @MainActor @Test func pendingChangeFlowAroundController() async throws {
        let previous = DisplayMode(ioModeID: 100, width: 1920, height: 1080,
                                   pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60,
                                   isUsableForDesktop: true, isNative: false, isDefault: true)
        let system = FakeDisplaySystem()
        let controller = ModeController(system: system)

        try controller.apply(Self.mode, to: 0x10, option: .forSession)
        let change = PendingChange(
            description: .mode(displayID: 0x10, mode: ModeSpec(mode: Self.mode)),
            displayToShowOn: 0x10, timeout: .seconds(30),
            commit: { [controller] in try controller.apply(Self.mode, to: 0x10, option: .permanently) },
            revert: { [controller] in try controller.apply(previous, to: 0x10, option: .forSession) }
        )
        // Still waiting: nothing permanent, nothing reverted.
        #expect(system.applied.map(\.option) == [.forSession])
        change.confirm()
        #expect(system.applied.map(\.option) == [.forSession, .permanently])

        // Second change: «Revert» restores the previous mode session-only.
        try controller.apply(previous, to: 0x10, option: .forSession)
        let change2 = PendingChange(
            description: .mode(displayID: 0x10, mode: ModeSpec(mode: previous)),
            displayToShowOn: 0x10, timeout: .seconds(30),
            commit: { [controller] in try controller.apply(previous, to: 0x10, option: .permanently) },
            revert: { [controller] in try controller.apply(Self.mode, to: 0x10, option: .forSession) }
        )
        change2.reject()
        #expect(system.applied.last == .init(displayID: 0x10, mode: Self.mode, option: .forSession))
        #expect(await change.waitForOutcome(limit: .milliseconds(10)) == .committed)
    }
}
