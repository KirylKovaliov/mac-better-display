import CoreGraphics
import Testing

@testable import DisplayCore

/// All tests that create a `PendingChange` share the global `current`, so they
/// must not run concurrently — hence one serialized suite.
@Suite(.serialized)
struct PendingChangeTests {
    /// Records which actions ran (used only from the main actor).
    private final class Actions {
        private(set) var commits = 0
        private(set) var reverts = 0

        @MainActor func commit() throws { commits += 1 }
        @MainActor func revert() throws { reverts += 1 }
    }

    private static let description = ChangeDescription
        .mode(displayID: 0x10, mode: ModeSpec(width: 1920, height: 1080,
                                              pixelWidth: 1920, pixelHeight: 1080, refreshRate: 60))

    @MainActor @Test func confirmRunsCommitOnly() async {
        let actions = Actions()
        let change = PendingChange(description: Self.description, displayToShowOn: 0x10,
                                   timeout: .milliseconds(150),
                                   commit: { try actions.commit() },
                                   revert: { try actions.revert() })
        #expect(change.outcome == .pending)
        #expect(PendingChange.current === change)
        change.confirm()
        #expect(change.outcome == .committed)
        #expect(actions.commits == 1 && actions.reverts == 0)
        #expect(PendingChange.current == nil)
        // The expired timer must not revert a confirmed change.
        try? await ContinuousClock().sleep(for: .milliseconds(200))
        #expect(actions.reverts == 0 && actions.commits == 1)
    }

    @MainActor @Test func rejectRunsRevertOnly() {
        let actions = Actions()
        let change = PendingChange(description: Self.description, displayToShowOn: 0x10,
                                   timeout: .seconds(30),
                                   commit: { try actions.commit() },
                                   revert: { try actions.revert() })
        change.reject()
        #expect(change.outcome == .reverted)
        #expect(actions.commits == 0 && actions.reverts == 1)
        // Settled changes ignore further answers.
        change.confirm()
        #expect(actions.commits == 0 && actions.reverts == 1)
    }

    @MainActor @Test func timeoutReverts() async {
        let actions = Actions()
        let change = PendingChange(description: Self.description, displayToShowOn: 0x10,
                                   timeout: .milliseconds(60),
                                   commit: { try actions.commit() },
                                   revert: { try actions.revert() })
        let outcome = await change.waitForOutcome()
        #expect(outcome == .reverted)
        #expect(actions.commits == 0 && actions.reverts == 1)
    }

    @MainActor @Test func cancelWithoutRevertRunsNothing() {
        let actions = Actions()
        let change = PendingChange(description: Self.description, displayToShowOn: 0x10,
                                   timeout: .seconds(30),
                                   commit: { try actions.commit() },
                                   revert: { try actions.revert() })
        change.cancelWithoutRevert()
        #expect(change.outcome == .cancelled)
        #expect(actions.commits == 0 && actions.reverts == 0)
        #expect(PendingChange.current == nil)
    }

    /// docs/phases/02-modes.md: a new manual change confirms the previous one.
    @MainActor @Test func newChangeConfirmsPrevious() {
        let actions = Actions()
        let first = PendingChange(description: Self.description, displayToShowOn: 0x10,
                                  timeout: .seconds(30),
                                  commit: { try actions.commit() },
                                  revert: { try actions.revert() })
        let second = PendingChange(description: Self.description, displayToShowOn: 0x20,
                                   timeout: .seconds(30),
                                   commit: { try actions.commit() },
                                   revert: { try actions.revert() })
        #expect(first.outcome == .committed)
        #expect(actions.commits == 1 && actions.reverts == 0)
        #expect(PendingChange.current === second)
        second.reject()
        #expect(actions.reverts == 1)
    }

    @MainActor @Test func remainingCountsDown() async {
        let change = PendingChange(description: Self.description, displayToShowOn: 0x10,
                                   timeout: .seconds(30),
                                   commit: {}, revert: {})
        let start = change.remaining
        #expect(start > .seconds(29))
        try? await ContinuousClock().sleep(for: .milliseconds(30))
        #expect(change.remaining < start)
        change.reject()
        #expect(change.outcome == .reverted)
    }

    @MainActor @Test func failingActionDoesNotCrashAndStaysSettled() {
        struct Boom: Error {}
        let change = PendingChange(description: Self.description, displayToShowOn: 0x10,
                                   timeout: .seconds(30),
                                   commit: { throw Boom() },
                                   revert: {})
        change.confirm()
        #expect(change.outcome == .committed)
        #expect(PendingChange.current == nil)
    }

    /// The wiring the menu uses: `.forSession` now, `.permanently` on «Keep»,
    /// previous mode restored on «Revert» (docs/phases/02-modes.md, task 2.2).
    @MainActor @Test func controllerFlowThroughPendingChange() throws {
        let target = DisplayMode(ioModeID: 153, width: 2560, height: 1440,
                                 pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60,
                                 isUsableForDesktop: true, isNative: false, isDefault: false)
        let previous = DisplayMode(ioModeID: 100, width: 1920, height: 1080,
                                   pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60,
                                   isUsableForDesktop: true, isNative: false, isDefault: true)
        let system = FakeDisplaySystem()
        let controller = ModeController(system: system)

        try controller.apply(target, to: 0x10, option: .forSession)
        let change = PendingChange(
            description: .mode(displayID: 0x10, mode: ModeSpec(mode: target)),
            displayToShowOn: 0x10, timeout: .seconds(30),
            commit: { [controller] in try controller.apply(target, to: 0x10, option: .permanently) },
            revert: { [controller] in try controller.apply(previous, to: 0x10, option: .forSession) }
        )
        // Still waiting: nothing permanent, nothing reverted.
        #expect(system.applied.map(\.option) == [.forSession])
        change.confirm()
        #expect(system.applied.map(\.option) == [.forSession, .permanently])

        // Second change answered with «Revert»: the previous mode returns session-only.
        try controller.apply(previous, to: 0x10, option: .forSession)
        let change2 = PendingChange(
            description: .mode(displayID: 0x10, mode: ModeSpec(mode: previous)),
            displayToShowOn: 0x10, timeout: .seconds(30),
            commit: { [controller] in try controller.apply(previous, to: 0x10, option: .permanently) },
            revert: { [controller] in try controller.apply(target, to: 0x10, option: .forSession) }
        )
        change2.reject()
        #expect(system.applied.last == .init(displayID: 0x10, mode: target, option: .forSession))
    }
}
