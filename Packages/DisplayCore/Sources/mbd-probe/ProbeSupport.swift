import CoreGraphics
import DisplayCore
import Foundation

// MARK: - Argument helpers

/// Accepts `0x2` or `2`.
func parseDisplayID(_ argument: String) -> CGDirectDisplayID? {
    if argument.lowercased().hasPrefix("0x") {
        return UInt32(argument.dropFirst(2), radix: 16)
    }
    return UInt32(argument)
}

/// VCP codes come as hex (`0x10`) or decimal (`16`).
func parseVCP(_ argument: String) -> UInt8? {
    guard let value = parseDisplayID(argument), value <= 0xFF else { return nil }
    return UInt8(truncatingIfNeeded: value)
}

func hexString(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
}

func fail(_ message: String) -> Int32 {
    FileHandle.standardError.write(Data("mbd-probe: \(message)\n".utf8))
    return 1
}

// MARK: - Shared objects (created in main.swift, MainActor-isolated top-level)

@MainActor func displayLabel(_ state: DisplayState) -> String {
    let name = state.identity.productName.isEmpty ? "display" : state.identity.productName
    return "\(name) (0x\(String(state.id, radix: 16)))"
}

func modeSummary(_ mode: DisplayMode) -> String {
    "\(mode.width)x\(mode.height)" +
        (mode.isHiDPI ? " HiDPI" : "") +
        " @\(String(format: "%.6g", mode.refreshRate))Hz" +
        " px\(mode.pixelWidth)x\(mode.pixelHeight)" +
        (mode.isNative ? " native" : "") +
        (mode.isDefault ? " default" : "")
}
