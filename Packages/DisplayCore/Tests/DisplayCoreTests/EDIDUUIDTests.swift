import Testing

@testable import DisplayCore

/// Fixtures use the `EDID UUID` shapes recorded in docs/reference/ddc.md
/// (`1E6D0677-…` for the two LG HDR 4K units on the dev machine, serial zero).
struct EDIDUUIDTests {
    @Test(arguments: [
        // vendor 0x1E6D, product bytes `06 77` → 0x7706, week 0x0B, year 0x1E+1990.
        ("1E6D0677-0000-0000-0B1E-0104B53C2278", UInt16(0x1E6D), UInt16(0x7706), UInt8(11), 2020),
        ("1E6D0777-0000-0000-0B1E-0104B53C2278", 0x1E6D, 0x7707, 11, 2020),
    ])
    func parsesDashedString(_ string: String, _ vendor: UInt16, _ product: UInt16,
                            _ week: UInt8, _ year: Int) throws {
        let uuid = try #require(EDIDUUID(parsing: string))
        #expect(uuid.vendorID == vendor)
        #expect(uuid.productCode == product)
        #expect(uuid.manufactureWeek == week)
        #expect(uuid.manufactureYear == year)
    }

    @Test func acceptsPlainHexWithoutDashes() throws {
        let dashed = try #require(EDIDUUID(parsing: "1E6D0677-0000-0000-0B1E-0104B53C2278"))
        let plain = try #require(EDIDUUID(parsing: "1e6d0677000000000b1e0104b53c2278"))
        #expect(plain == dashed)
    }

    @Test func zeroWeekAndSentinelYearMeanUnspecified() throws {
        let uuid = try #require(EDIDUUID(parsing: "1E6D0677-0000-0000-00FF-0104B53C2278"))
        #expect(uuid.manufactureWeek == nil)
        #expect(uuid.manufactureYear == nil)
    }

    @Test("Rejects malformed strings", arguments: [
        "",
        "1E6D067-0000-0000-0B1E-0104B53C227",      // 31 digits
        "1E6D0677-0000-0000-0B1E-0104B53C2278A",   // 33 digits
        "1E6D067Z-0000-0000-0B1E-0104B53C2278",    // non-hex
    ])
    func rejectsMalformed(_ string: String) {
        #expect(EDIDUUID(parsing: string) == nil)
    }
}
