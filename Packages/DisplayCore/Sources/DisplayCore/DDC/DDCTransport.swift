/// Raw I2C operations to the monitor's DDC/CI channel
/// (docs/reference/ddc.md, «Устройство DDCChannel»).
///
/// The source address is a parameter: `0x51` normally, `0x50` for the LG vendor
/// input-switch feature (phase 9).
public protocol DDCTransport: Sendable {
    func write(_ bytes: [UInt8], chipAddress: UInt8, offset: UInt8) throws
    func read(count: Int, chipAddress: UInt8, offset: UInt8) throws -> [UInt8]
}

public extension DDCTransport {
    func write(_ bytes: [UInt8]) throws {
        try write(bytes, chipAddress: DDCPacket.monitorChipAddress, offset: DDCPacket.hostSourceAddress)
    }

    func read(count: Int) throws -> [UInt8] {
        try read(count: count, chipAddress: DDCPacket.monitorChipAddress, offset: DDCPacket.hostSourceAddress)
    }
}
