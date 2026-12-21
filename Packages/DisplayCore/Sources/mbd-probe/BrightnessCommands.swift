import CoreGraphics
import DisplayCore
import Foundation

@MainActor
func brightnessCommand(arguments: [String]) -> Int32 {
    let services = DisplayServicesBrightness()
    guard services.isAvailable else {
        return fail("DisplayServices symbols unavailable")
    }
    switch arguments.first {
    case "get":
        guard arguments.count == 2, let id = parseDisplayID(arguments[1]) else {
            return fail("usage: mbd-probe brightness get <id>")
        }
        print("canChangeBrightness: \(services.canChangeBrightness(for: id))")
        guard let value = services.brightness(for: id) else {
            return fail("GetBrightness failed for 0x\(String(id, radix: 16))")
        }
        print(String(format: "brightness: %.3f", value))
        return 0
    case "set":
        guard arguments.count == 3, let id = parseDisplayID(arguments[1]),
              let value = Float(arguments[2]) else {
            return fail("usage: mbd-probe brightness set <id> <0…1>")
        }
        guard services.setBrightness(value, for: id) else {
            return fail("SetBrightness failed for 0x\(String(id, radix: 16))")
        }
        let actual = services.brightness(for: id)
        print(String(format: "brightness set, read-back: %@",
                     actual.map { String(format: "%.3f", $0) } ?? "unavailable"))
        return 0
    default:
        return fail("usage: mbd-probe brightness get|set …")
    }
}
