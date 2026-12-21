import CoreGraphics
import DisplayCore
import Foundation

/// Pause between a DDC write and the read that follows it (ddc.md: 40–50 ms;
/// phase-1 spike tunes it down). `DDCChannel` replaces fixed pauses in phase 4.
private let ddcPauseMicroseconds: UInt32 = 50_000

@MainActor
func ddcCommand(system: CGDisplaySystem, registry: IORegistryReader, arguments: [String]) -> Int32 {
    switch arguments.first {
    case "services":
        return ddcServices(system: system, registry: registry)
    case "get":
        return ddcGet(system: system, registry: registry, arguments: Array(arguments.dropFirst()))
    case "set":
        return ddcSet(system: system, registry: registry, arguments: Array(arguments.dropFirst()))
    default:
        return fail("usage: mbd-probe ddc services|get|set …")
    }
}

@MainActor
private func ddcServices(system: CGDisplaySystem, registry: IORegistryReader) -> Int32 {
    let services = DDCServiceLocator.services()
    let assignments = DDCServiceLocator.assignments(displayIDs: system.onlineDisplayIDs(),
                                                    registry: registry)
    if services.isEmpty {
        print("no DCPAVServiceProxy services found")
        return 1
    }
    for service in services {
        let match = assignments.first { $0.service.servicePath == service.servicePath }
        let display = match.map { "display 0x" + String($0.displayID, radix: 16) + " via \($0.method)" }
            ?? "unmatched"
        print("[\(service.location ?? "?")] port=\(service.portToken ?? "-") \(display)")
        print("    \(service.servicePath)")
    }
    print("\(services.count) service(s), \(assignments.count) matched")
    return 0
}

@MainActor
private func openTransport(system: CGDisplaySystem, registry: IORegistryReader,
                           id: CGDirectDisplayID) -> IOAVServiceTransport? {
    guard let (transport, service) = DDCServiceLocator.transport(for: id, registry: registry) else {
        let message = "mbd-probe: no DDC service for display 0x" + String(id, radix: 16)
            + " (try `ddc services`)\n"
        FileHandle.standardError.write(Data(message.utf8))
        return nil
    }
    FileHandle.standardError.write(Data(("service: \(service.servicePath)\n").utf8))
    return transport
}

@MainActor
private func ddcGet(system: CGDisplaySystem, registry: IORegistryReader, arguments: [String]) -> Int32 {
    guard arguments.count == 2,
          let id = parseDisplayID(arguments[0]),
          let vcp = parseVCP(arguments[1]) else {
        return fail("usage: mbd-probe ddc get <id> <vcp>")
    }
    guard let transport = openTransport(system: system, registry: registry, id: id) else { return 1 }
    do {
        try transport.write(DDCPacket.getFeatureRequest(vcp: vcp))
        usleep(ddcPauseMicroseconds)
        let raw = try transport.read(count: 11)
        print("reply: \(hexString(raw))")
        switch DDCPacket.parseGetReply(raw, expectedVCP: vcp) {
        case .success(let reply):
            print(String(format: "VCP 0x%02X: current=%d max=%d type=%@",
                         reply.vcp, reply.current, reply.max, reply.isMomentary ? "momentary" : "settable"))
        case .failure(let error):
            print("parse error: \(error)")
            return 3
        }
        return 0
    } catch {
        return fail("ddc read failed: \(error)")
    }
}

@MainActor
private func ddcSet(system: CGDisplaySystem, registry: IORegistryReader, arguments: [String]) -> Int32 {
    guard arguments.count == 3,
          let id = parseDisplayID(arguments[0]),
          let vcp = parseVCP(arguments[1]),
          let valueText = parseDisplayID(arguments[2]) else {
        return fail("usage: mbd-probe ddc set <id> <vcp> <value>")
    }
    guard let transport = openTransport(system: system, registry: registry, id: id) else { return 1 }
    let value = UInt16(truncatingIfNeeded: valueText)
    do {
        let request = DDCPacket.setFeatureRequest(vcp: vcp, value: value)
        print("write: \(hexString(request))")
        try transport.write(request)
        usleep(ddcPauseMicroseconds)
    } catch {
        return fail("ddc write failed: \(error)")
    }
    // Read back so the spike sees whether the monitor accepted the value.
    do {
        try transport.write(DDCPacket.getFeatureRequest(vcp: vcp))
        usleep(ddcPauseMicroseconds)
        let raw = try transport.read(count: 11)
        print("readback: \(hexString(raw))")
        if case .success(let reply) = DDCPacket.parseGetReply(raw, expectedVCP: vcp) {
            print(String(format: "VCP 0x%02X now %d/%d", vcp, reply.current, reply.max))
        }
        return 0
    } catch {
        return fail("write sent, read-back failed: \(error)")
    }
}
