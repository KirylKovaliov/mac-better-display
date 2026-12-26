import CoreGraphics
import Foundation

/// Inspect display transfer tables — software dimming scales them, so comparing the
/// averages of two identical monitors shows a leftover dim (docs/phases/04).
@MainActor
func gammaCommand(arguments: [String]) -> Int32 {
    switch arguments.first {
    case "get":
        guard arguments.count == 2, let id = parseDisplayID(arguments[1]) else {
            return fail("usage: mbd-probe gamma get <id>")
        }
        let size = 256
        var red = [Float](repeating: 0, count: size)
        var green = [Float](repeating: 0, count: size)
        var blue = [Float](repeating: 0, count: size)
        var actual: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, UInt32(size), &red, &green, &blue, &actual) == .success,
              actual > 1 else {
            return fail("CGGetDisplayTransferByTable failed for 0x\(String(id, radix: 16))")
        }
        let n = Int(actual)
        func mean(_ values: [Float]) -> Float { values.prefix(n).reduce(0, +) / Float(n) }
        print(String(format: "0x%x table n=%d mean R=%.3f G=%.3f B=%.3f mid R=%.3f G=%.3f B=%.3f",
                     id, n, mean(red), mean(green), mean(blue),
                     red[n / 2], green[n / 2], blue[n / 2]))
        return 0
    case "reset":
        // Global: gives every display its factory tables back (GammaDimmer.restoreAll
        // calls the same on quit).
        CGDisplayRestoreColorSyncSettings()
        print("color sync settings restored")
        return 0
    default:
        return fail("usage: mbd-probe gamma get <id> | reset")
    }
}
