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
    /// Ordered trace of every transaction call: `origin:2:0,0`, `mirror:1<-nil`,
    /// `enabled:1:false`, `commit`, `cancel` — power tests assert the sequence.
    private(set) var journal: [String] = []
    var beginError: Error?
    var setModeError: Error?
    var commitError: Error?
    /// Runs after a successful commit (tests echo the change back into their fake
    /// snapshot so the applier's post-apply verification sees the new state).
    var onCommit: (@MainActor () -> Void)?

    func onlineDisplayIDs() -> [CGDirectDisplayID] { [] }
    func state(of id: CGDirectDisplayID) -> RawDisplayState? { nil }
    func modes(of id: CGDirectDisplayID) -> [DisplayMode] { [] }

    func begin() throws -> any ConfigurationTransaction {
        if let beginError { throw beginError }
        return FakeTransaction(system: self)
    }

    var setMainError: CGError?
    private(set) var mainRequests: [CGDirectDisplayID] = []
    func setMain(_ id: CGDirectDisplayID) -> CGError {
        mainRequests.append(id)
        return setMainError ?? .success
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

        func setOrigin(_ origin: Point, for id: CGDirectDisplayID) throws {
            system.journal.append("origin:\(id):\(Int(origin.x)),\(Int(origin.y))")
        }

        func setMirror(of id: CGDirectDisplayID, source: CGDirectDisplayID?) throws {
            system.journal.append("mirror:\(id)<-\(source.map { String(describing: $0) } ?? "nil")")
        }

        func setEnabled(_ enabled: Bool, for id: CGDirectDisplayID) throws {
            system.journal.append("enabled:\(id):\(enabled)")
        }

        func commit(_ option: CGConfigureOption) throws {
            if let commitError = system.commitError { throw commitError }
            system.journal.append("commit")
            guard let (id, mode) = pending else { return }
            pending = nil
            system.applied.append(Applied(displayID: id, mode: mode, option: option))
            system.onCommit?()
        }

        func cancel() { pending = nil; system.journal.append("cancel") }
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
}
