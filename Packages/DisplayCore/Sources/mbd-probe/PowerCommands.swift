import CoreGraphics
import DisplayCore
import Foundation

@MainActor
func powerCommand(system: CGDisplaySystem, arguments: [String]) -> Int32 {
    switch arguments.first {
    case "off":
        return powerOff(system: system, arguments: Array(arguments.dropFirst()))
    case "on":
        return powerOn(system: system, arguments: Array(arguments.dropFirst()))
    default:
        return fail("usage: mbd-probe power off <id> --revert-after <sec> | power on <id>")
    }
}

/// Mirror changes for the phase 3 spikes: `mirror off <id>` removes mirroring
/// (`kCGNullDirectDisplay`), `mirror <id> <source>` makes `id` mirror `source`.
/// Never leaves a screen dark — System Settings can always restore the layout.
@MainActor
func mirrorCommand(system: CGDisplaySystem, arguments: [String]) -> Int32 {
    let (targetText, sourceText): (String, String?)
    if arguments.first == "off", arguments.count == 2 {
        (targetText, sourceText) = (arguments[1], nil)
    } else if arguments.count == 2 {
        (targetText, sourceText) = (arguments[0], arguments[1])
    } else {
        return fail("usage: mbd-probe mirror off <id> | mirror <id> <source>")
    }
    guard let target = parseDisplayID(targetText) else {
        return fail("bad display id")
    }
    var source: CGDirectDisplayID?
    if let sourceText {
        guard let parsed = parseDisplayID(sourceText), parsed != target else {
            return fail("bad or self-referential source id")
        }
        source = parsed
    }
    do {
        let transaction = try system.begin()
        try transaction.setMirror(of: target, source: source)
        try transaction.commit(.forSession)
        if let source {
            print("display 0x\(String(target, radix: 16)) now mirrors 0x\(String(source, radix: 16))")
        } else {
            print("display 0x\(String(target, radix: 16)) mirroring removed")
        }
        return 0
    } catch {
        return fail("mirror change failed: \(error)")
    }
}

@MainActor
private func powerOn(system: CGDisplaySystem, arguments: [String]) -> Int32 {
    guard arguments.count == 1, let id = parseDisplayID(arguments[0]) else {
        return fail("usage: mbd-probe power on <id>")
    }
    do {
        let transaction = try system.begin()
        try transaction.setEnabled(true, for: id)
        try transaction.commit(.forSession)
        print("display 0x\(String(id, radix: 16)) enabled")
        return 0
    } catch {
        return fail("enable failed: \(error)")
    }
}

/// Holds the revert closure and SIGINT/SIGTERM sources while a display is disabled.
/// Event handlers run on the main queue, so everything stays main-actor confined.
@MainActor
private final class Reverter {
    static let shared = Reverter()

    private var onRevert: (() -> Void)?
    private var sources: [DispatchSourceSignal] = []

    func install(onRevert handler: @escaping () -> Void) {
        onRevert = handler
        guard sources.isEmpty else { return }
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        for sig in [SIGINT, SIGTERM] {
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated {
                    print("signal \(sig), reverting…")
                    Reverter.shared.revert()
                    exit(130)
                }
            }
            source.resume()
            sources.append(source)
        }
    }

    func revert() {
        onRevert?()
    }
}

@MainActor
private func powerOff(system: CGDisplaySystem, arguments: [String]) -> Int32 {
    guard let afterIndex = arguments.firstIndex(of: "--revert-after"),
          arguments.count == afterIndex + 2,
          let id = parseDisplayID(arguments[0]),
          let interval = TimeInterval(arguments[afterIndex + 1]), interval > 0 else {
        return fail("""
            usage: mbd-probe power off <id> --revert-after <sec>
            --revert-after is mandatory: this tool never leaves a display off unattended.
            """)
    }

    // PowerGuard: refuse anything that could leave zero lit displays (docs/PLAN.md).
    let inventory = DisplayInventory(system: system, registry: IORegistryReader())
    inventory.refresh()
    let snapshot = inventory.snapshot
    guard let target = snapshot.display(id) else {
        return fail("display 0x\(String(id, radix: 16)) is not online")
    }
    var final: [CGDirectDisplayID: PowerState] = [:]
    for display in snapshot.displays {
        final[display.id] = display.id == id ? .offSkyLight : .on
    }
    if case .failure(let error) = PowerGuard.validate(final: final, snapshot: snapshot) {
        return fail("refusing to power off: \(error) (is this the last active display?)")
    }

    print("WARNING: about to disable \(displayLabel(target)) for \(Int(interval)) s.")
    print("""
      If the screen does not come back:
        - wait for the revert timer (this process re-enables the display);
        - or open and close the lid;
        - or unplug/replug the display cable;
        - or log out (the .forSession configuration resets).
      """)

    let enable: () -> Void = {
        do {
            let transaction = try system.begin()
            try transaction.setEnabled(true, for: id)
            try transaction.commit(.forSession)
            print("display 0x\(String(id, radix: 16)) re-enabled")
        } catch {
            FileHandle.standardError.write(Data("mbd-probe: re-enable failed: \(error)\n".utf8))
        }
    }

    do {
        let transaction = try system.begin()
        try transaction.setEnabled(false, for: id)
        try transaction.commit(.forSession)
    } catch {
        return fail("disable failed: \(error)")
    }
    print("display disabled, Ctrl-C reverts early; reverting in \(Int(interval)) s…")

    Reverter.shared.install(onRevert: enable)
    RunLoop.main.run(until: Date().addingTimeInterval(interval))
    enable()
    return 0
}
