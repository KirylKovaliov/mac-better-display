import CoreGraphics
import Testing

@testable import DisplayCore

@Suite("PendingChangeConfirmer", .serialized)
@MainActor
struct PendingChangeConfirmerTests {
    private var description: ChangeDescription { .power(displayID: 1, name: "Test") }

    @Test("the presented change is what the user answers: confirm means kept")
    func kept() async throws {
        var presentedIDs: [CGDirectDisplayID] = []
        let confirmer = PendingChangeConfirmer(present: { change in
            presentedIDs.append(change.displayToShowOn)
            // Settle after `keep` attached its waiter.
            Task { @MainActor in change.confirm() }
        })
        let kept = await confirmer.keep(description: description, displayToShowOn: 7,
                                        timeout: .seconds(2))
        #expect(kept)
        #expect(presentedIDs == [7])
    }

    @Test("«Revert» in the panel means not kept")
    func reverted() async throws {
        let confirmer = PendingChangeConfirmer(present: { change in
            Task { @MainActor in change.reject() }
        })
        let kept = await confirmer.keep(description: description, displayToShowOn: 1,
                                        timeout: .seconds(2))
        #expect(!kept)
    }

    // No «timeout reverts» case here: `PendingChange.timeoutReverts` covers the
    // expire path, and a second long-running pending change would race with the
    // suite-wide single-slot `PendingChange.current` while other suites run.
}
