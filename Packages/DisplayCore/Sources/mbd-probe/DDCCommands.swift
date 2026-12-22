import CoreGraphics
import DisplayCore
import Foundation

/// Timing/retry policy mirroring the known-good MonitorControl arm64 path (phase-1 spike,
/// see docs/reference/ddc.md): request written twice, 50 ms before the reply read, whole
/// attempt repeated up to 5 times on checksum failure. `DDCChannel` owns this in phase 4.
private let ddcWritePauseMicroseconds: UInt32 = 10_000
private let ddcReadPauseMicroseconds: UInt32 = 50_000
private let ddcRetryPauseMicroseconds: UInt32 = 20_000
private let ddcWriteCycles = 2
private let ddcAttempts = 5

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

/// Sends a GetFeatureRequest (twice, then reads the reply), retrying up to
/// [ddcAttempts] times, like MonitorControl's arm64 path. Returns the raw last reply.
@MainActor
private func getFeature(_ transport: IOAVServiceTransport, vcp: UInt8) -> [UInt8] {
    var lastRaw: [UInt8] = []
    for attempt in 1...ddcAttempts {
        do {
            let request = DDCPacket.getFeatureRequest(vcp: vcp)
            for _ in 0..<ddcWriteCycles {
                try transport.write(request)
                usleep(ddcWritePauseMicroseconds)
            }
            usleep(ddcReadPauseMicroseconds)
            lastRaw = try transport.read(count: 11)
            if case .success = DDCPacket.parseGetReply(lastRaw, expectedVCP: vcp) {
                if attempt > 1 { print("(succeeded on attempt \(attempt))") }
                return lastRaw
            }
        } catch {
            FileHandle.standardError.write(Data("attempt \(attempt) failed: \(error)\n".utf8))
        }
        usleep(ddcRetryPauseMicroseconds)
    }
    print("(all \(ddcAttempts) attempts failed)")
    return lastRaw
}

@MainActor
private func ddcGet(system: CGDisplaySystem, registry: IORegistryReader, arguments: [String]) -> Int32 {
    guard arguments.count == 2,
          let id = parseDisplayID(arguments[0]),
          let vcp = parseVCP(arguments[1]) else {
        return fail("usage: mbd-probe ddc get <id> <vcp>")
    }
    guard let transport = openTransport(system: system, registry: registry, id: id) else { return 1 }
    let raw = getFeature(transport, vcp: vcp)
    print("reply: \(hexString(raw))")
    switch DDCPacket.parseGetReply(raw, expectedVCP: vcp) {
    case .success(let reply):
        print(String(format: "VCP 0x%02X: current=%d max=%d type=%@",
                     reply.vcp, reply.current, reply.max, reply.isMomentary ? "momentary" : "settable"))
        return 0
    case .failure(let error):
        print("parse error: \(error)")
        return 3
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
        for _ in 0..<ddcWriteCycles {
            try transport.write(request)
            usleep(ddcWritePauseMicroseconds)
        }
    } catch {
        return fail("ddc write failed: \(error)")
    }
    // Read back so the spike sees whether the monitor accepted the value.
    let raw = getFeature(transport, vcp: vcp)
    print("readback: \(hexString(raw))")
    if case .success(let reply) = DDCPacket.parseGetReply(raw, expectedVCP: vcp) {
        print(String(format: "VCP 0x%02X now %d/%d", vcp, reply.current, reply.max))
    }
    return 0
}
