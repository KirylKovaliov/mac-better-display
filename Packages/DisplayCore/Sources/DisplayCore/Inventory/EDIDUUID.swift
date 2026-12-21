/// Parser for the IORegistry `EDID UUID` string, e.g. `1E6D0677-0000-0000-0B1E-0104B53C2278`.
///
/// The string is UUID-shaped hex (32 digits) starting at EDID byte 8: vendor (2 bytes
/// big-endian) + product (2 bytes little-endian) + serial (4 bytes, often zero) +
/// manufacture week + manufacture year (offset 1990) + EDID version bytes (ignored).
/// Used as a DDC fallback matcher and for stable identity hints (docs/reference/ddc.md,
/// «Запасной способ»).
public struct EDIDUUID: Sendable, Equatable, Hashable, Codable {
    /// EDID bytes 8–9 big-endian: `0x1E6D` = 7789 (`GSM`, LG).
    public var vendorID: UInt16
    /// EDID bytes 10–11 little-endian: bytes `07 77` → `0x7707` = 30471.
    public var productCode: UInt16
    /// EDID byte 16; nil when the monitor reports 0 ("not specified").
    public var manufactureWeek: UInt8?
    /// Calendar year from EDID byte 17 + 1990; nil when unspecified.
    public var manufactureYear: Int?

    public init(vendorID: UInt16, productCode: UInt16, manufactureWeek: UInt8?, manufactureYear: Int?) {
        self.vendorID = vendorID
        self.productCode = productCode
        self.manufactureWeek = manufactureWeek
        self.manufactureYear = manufactureYear
    }

    /// Accepts `XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX` or the plain 32 hex digits.
    public init?(parsing string: String) {
        let hex = string.filter { $0 != "-" }
        guard hex.count == 32, let bytes = Self.hexBytes(hex), bytes.count == 16 else { return nil }
        vendorID = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
        productCode = (UInt16(bytes[3]) << 8) | UInt16(bytes[2])   // little-endian
        let week = bytes[8]
        manufactureWeek = week == 0 ? nil : week
        let rawYear = bytes[9]
        manufactureYear = (rawYear == 0 || rawYear == 0xFF) ? nil : 1990 + Int(rawYear)
    }

    private static func hexBytes(_ hex: String) -> [UInt8]? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(12)
        var current: UInt8 = 0
        var seenDigit = false
        for scalar in hex.unicodeScalars {
            let digit: UInt8
            switch scalar.value {
            case 0x30...0x39: digit = UInt8(scalar.value - 0x30)        // 0-9
            case 0x41...0x46: digit = UInt8(scalar.value - 0x41) + 10   // A-F
            case 0x61...0x66: digit = UInt8(scalar.value - 0x61) + 10   // a-f
            default: return nil
            }
            current = (current << 4) | digit
            if seenDigit {
                bytes.append(current)
                current = 0
            }
            seenDigit.toggle()
        }
        return seenDigit ? nil : bytes   // seenDigit false means an even digit count was consumed
    }
}
