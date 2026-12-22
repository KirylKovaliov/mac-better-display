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
}
