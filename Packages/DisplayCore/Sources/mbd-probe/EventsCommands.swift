import AppKit
import CoreGraphics
import DisplayCore
import Foundation

@MainActor
func eventsCommand(registry: IORegistryReader) -> Int32 {
    print("Watching display reconfiguration, lid and power events. Ctrl-C to stop.")
    _ = NSApplication.shared  // NSWorkspace observers need AppKit machinery in a CLI

    CGDisplayRegisterReconfigurationCallback({ displayID, flags, _ in
        print("\(timestamp()) display 0x\(String(displayID, radix: 16)): \(describe(flags))")
    }, nil)

    let center = NSWorkspace.shared.notificationCenter
    // The macOS 26 typed message identifiers collide across AppKit subjects in this
    // SDK; the classic NSNotification names are still what AppKit posts, so the probe
    // observes those directly.
    let names: [(String, String)] = [
        ("NSWorkspaceDidChangeScreenParametersNotification", "screen parameters changed"),
        ("NSWorkspaceWillSleepNotification", "will sleep"),
        ("NSWorkspaceDidSleepNotification", "did sleep"),
        ("NSWorkspaceDidWakeNotification", "did wake"),
        ("NSWorkspaceScreensDidSleepNotification", "screens did sleep"),
        ("NSWorkspaceScreensDidWakeNotification", "screens did wake"),
        ("NSWorkspaceWillPowerOffNotification", "will power off"),
    ]
    for (name, label) in names {
        center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { _ in
            print("\(timestamp()) workspace: \(label)")
        }
    }

    var lid = registry.clamshellClosed()
    var power = registry.powerSource()
    print("\(timestamp()) initial: lid=\(lid.map { $0 ? "closed" : "open" } ?? "unknown") power=\(power.map { String(describing: $0) } ?? "?")")

    while true {
        _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.5))
        if let nowLid = registry.clamshellClosed(), nowLid != lid {
            print("\(timestamp()) clamshell: \(nowLid ? "closed" : "open")")
            lid = nowLid
        }
        if let nowPower = registry.powerSource(), nowPower != power {
            print("\(timestamp()) power source: \(nowPower)")
            power = nowPower
        }
    }
}

@MainActor
func keysCommand() -> Int32 {
    print("Watching media-key events (NX_SYSDEFINED). Ctrl-C to stop.")
    // Ask TCC properly (also registers the terminal in the Accessibility list on
    // macOS 26+, which no longer has a manual "+" button). Without this, a global
    // monitor just stays silent.
    // The key string is used directly: the imported `kAXTrustedCheckOptionPrompt`
    // global is not Swift 6 concurrency-safe.
    let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
    if !AXIsProcessTrustedWithOptions(options) {
        print("Accessibility not granted yet — approve the dialog, enable your")
        print("terminal in System Settings → Privacy & Security → Accessibility,")
        print("then restart this command. Listening anyway; waiting for events…\n")
    }
    _ = NSApplication.shared  // starts AppKit's event machinery for a CLI process

    let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.systemDefined, .keyDown]) { event in
        printEvent(event)
    }
    guard monitor != nil else {
        return fail("cannot create the event monitor — is Accessibility granted to the terminal?")
    }
    print("No output means the terminal has no Accessibility permission yet.")
    while true {
        _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(1))
    }
}

private func printEvent(_ event: NSEvent) {
    switch event.type {
    case .systemDefined:
        let keyCode = (event.data1 >> 16) & 0xFFFF
        let pressed = (event.data1 >> 8) & 0xFF == 1
        print("\(timestamp()) systemDefined keyCode=0x\(String(keyCode, radix: 16)) "
            + "pressed=\(pressed) data1=0x\(String(event.data1, radix: 16)) data2=0x\(String(event.data2, radix: 16))")
    case .keyDown:
        print("\(timestamp()) keyDown keyCode=\(event.keyCode) "
            + "modifiers=0x\(String(event.modifierFlags.rawValue, radix: 16))")
    default:
        print("\(timestamp()) event type=\(event.type.rawValue) data1=0x\(String(event.data1, radix: 16))")
    }
}

private func describe(_ flags: CGDisplayChangeSummaryFlags) -> String {
    // Public Swift names only cover begin/setMode; the rest decode from raw bits
    // (CGDisplayConfiguration.h, kCGDisplayChangeSummaryFlags).
    let known: [(UInt, String)] = [
        (1 << 0, "begin"), (1 << 1, "moved"), (1 << 2, "setMain"), (1 << 3, "setMode"),
        (1 << 4, "added"), (1 << 5, "removed"), (1 << 8, "enabled"), (1 << 9, "disabled"),
        (1 << 10, "mirror"), (1 << 11, "unMirror"), (1 << 12, "desktopShape"),
    ]
    let raw = UInt(truncatingIfNeeded: UInt64(flags.rawValue))
    let parts = known.filter { raw & $0.0 != 0 }.map(\.1)
    return parts.isEmpty ? "raw=0x\(String(flags.rawValue, radix: 16))" : parts.joined(separator: ",")
}

private let timeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm:ss.SSS"
    return formatter
}()

func timestamp() -> String {
    timeFormatter.string(from: Date())
}
