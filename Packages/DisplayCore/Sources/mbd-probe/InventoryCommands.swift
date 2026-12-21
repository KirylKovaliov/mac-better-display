import CoreGraphics
import DisplayCore
import Foundation

@MainActor
func displaysCommand(system: CGDisplaySystem, registry: IORegistryReader) -> Int32 {
    let ids = system.onlineDisplayIDs()
    if ids.isEmpty {
        print("no online displays")
        return 1
    }
    let assignments = DDCServiceLocator.assignments(displayIDs: ids, registry: registry)

    print("\(pad("ID", 7))\(pad("NAME", 22))\(pad("VENDOR:PRODUCT", 16))\(pad("FLAGS", 22))MODE")
    for id in ids {
        guard let raw = system.state(of: id) else { continue }
        let identity = DisplayIdentity.make(vendorID: raw.vendorID,
                                            productID: raw.productID,
                                            serialNumber: raw.serialNumber,
                                            coreDisplayUUID: raw.coreDisplay.uuid,
                                            isBuiltin: raw.isBuiltin,
                                            framebuffer: raw.framebuffer,
                                            portHint: raw.coreDisplay.displayLocation)
        var flags: [String] = []
        if raw.isBuiltin { flags.append("builtin") }
        if raw.isMain { flags.append("main") }
        if raw.isActive == false { flags.append("inactive") }
        if let source = raw.mirrorOf { flags.append("mirrors 0x" + String(source, radix: 16)) }
        let modeText = raw.currentMode.map(modeSummary) ?? "-"

        print("\(pad("0x" + String(id, radix: 16), 7))"
            + "\(pad(identity.productName.isEmpty ? "-" : identity.productName, 22))"
            + "\(pad(String(format: "%X:%X", raw.vendorID, raw.productID), 16))"
            + "\(pad(flags.isEmpty ? "-" : flags.joined(separator: ","), 22))"
            + modeText)
        print("       bounds \(Int(raw.bounds.origin.x)),\(Int(raw.bounds.origin.y)) "
            + "\(Int(raw.bounds.width))x\(Int(raw.bounds.height)) rotation \(raw.rotation)")
        print("       identity \(identity.key)")
        if let uuid = identity.uuid { print("       uuid     \(uuid)") }
        print("       location \(raw.coreDisplay.displayLocation ?? "-")")
        if let assignment = assignments.first(where: { $0.displayID == id }) {
            print("       ddc      \(assignment.service.portToken ?? "?") (\(assignment.method))")
        } else {
            print("       ddc      none")
        }
    }
    return 0
}

@MainActor
func modesCommand(system: CGDisplaySystem, arguments: [String]) -> Int32 {
    let json = arguments.contains("--json")
    let idArgument = arguments.first { $0 != "--json" }
    guard let idText = idArgument, let id = parseDisplayID(idText) else {
        return fail("usage: mbd-probe modes <id> [--json]")
    }
    let modes = system.modes(of: id)
    if modes.isEmpty {
        return fail("no modes for display 0x\(String(id, radix: 16)) (unknown id?)")
    }
    if json {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try! encoder.encode(modes)
        print(String(decoding: data, as: UTF8.self))
        return 0
    }
    print("display 0x\(String(id, radix: 16)): \(modes.count) mode(s)")
    for mode in modes {
        print("  \(String(format: "%9d", mode.ioModeID))  \(modeSummary(mode))"
            + (mode.isUsableForDesktop ? "" : " unusable"))
    }
    return 0
}

func pad(_ text: String, _ width: Int) -> String {
    text.count >= width ? text + " " : text + String(repeating: " ", count: width - text.count)
}
