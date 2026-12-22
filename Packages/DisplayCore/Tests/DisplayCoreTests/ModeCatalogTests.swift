import Foundation
import Testing

@testable import DisplayCore

/// Fixtures are `mbd-probe modes <id> --json` captures of the dev machine
/// (builtin 1080p120 panel, two LG HDR 4K on USB-C and HDMI).
struct ModeCatalogTests {
    // MARK: - Fixture helpers

    static func loadFixture(_ name: String) throws -> [DisplayMode] {
        let url = try #require(
            Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/modes"),
            "fixture \(name) not bundled"
        )
        return try JSONDecoder().decode([DisplayMode].self, from: Data(contentsOf: url))
    }

    static func catalog(_ name: String) throws -> ModeCatalog {
        let modes = try loadFixture(name)
        return ModeCatalog(modes: modes, current: modes.first { $0.isDefault })
    }

    // MARK: - Fixtures

    @Test(arguments: [
        ("builtin", 23),
        ("lg-usbc", 40),
        ("lg-hdmi", 34),
    ])
    func fixtureShapes(_ name: String, expectedGroups: Int) throws {
        let catalog = try Self.catalog(name)
        #expect(catalog.groups.count == expectedGroups)
        #expect(catalog.showsHiDPIOnlyByDefault)

        // Group order: width desc, then height desc, HiDPI first for equal sizes.
        for (a, b) in zip(catalog.groups, catalog.groups.dropFirst()) {
            let lhs = (a.key.width, a.key.height, a.key.isHiDPI ? 1 : 0)
            let rhs = (b.key.width, b.key.height, b.key.isHiDPI ? 1 : 0)
            #expect(lhs >= rhs, "groups out of order: \(a.key) before \(b.key)")
        }

        // Modes inside a group: refresh descending, no duplicates.
        var seen = Set<String>()
        for group in catalog.groups {
            #expect(!group.modes.isEmpty)
            for (a, b) in zip(group.modes, group.modes.dropFirst()) {
                #expect(a.refreshRate >= b.refreshRate)
            }
            for mode in group.modes {
                #expect(mode.isUsableForDesktop)
                // Same catalog key (looks + pixels + rate to 0.01) must appear once;
                // 59.94 and 60 are distinct entries (docs say round to 0.01).
                let key = String(format: "%dx%d|%dx%d@%.2f", mode.width, mode.height,
                                 mode.pixelWidth, mode.pixelHeight, mode.refreshRate)
                #expect(seen.insert(key).inserted, "duplicate mode \(key) in \(name)")
            }
        }
    }

    @Test func currentAndNativeMarks() throws {
        let modes = try Self.loadFixture("lg-hdmi")
        let current = try #require(modes.first { $0.isDefault })  // 1920×1080 HiDPI @60
        let catalog = ModeCatalog(modes: modes, current: current)

        let currentKey = ResolutionKey(width: 1920, height: 1080, isHiDPI: true)
        let currentGroup = try #require(catalog.groups.first { $0.key == currentKey })
        #expect(currentGroup.isCurrent)
        #expect(catalog.groups.filter { $0.isCurrent }.count == 1)

        // 4K panel: HiDPI 1920 × 1080 must be offered (the acceptance case).
        #expect(catalog.groups.contains { $0.key == currentKey && $0.modes.contains { m in
            m.pixelWidth == 3840 && m.pixelHeight == 2160
        } })

        // Native 3840 × 2160 group is marked, and exactly the native modes carry the flag.
        let nativeGroup = try #require(
            catalog.groups.first { $0.key == ResolutionKey(width: 3840, height: 2160, isHiDPI: false) }
        )
        #expect(nativeGroup.isNative)
        #expect(nativeGroup.modes.contains { $0.isNative })
    }

    @Test func refreshRatesDescendingAndUnique() throws {
        let catalog = try Self.catalog("lg-hdmi")
        let key = ResolutionKey(width: 1920, height: 1080, isHiDPI: true)
        #expect(catalog.refreshRates(for: key) == [60, 50, 30, 25, 24])
        #expect(catalog.refreshRates(for: ResolutionKey(width: 999, height: 999, isHiDPI: false)).isEmpty)
    }

    @Test func hiDPIOnlyHidesPlainVariants() throws {
        let catalog = try Self.catalog("lg-hdmi")
        let all = catalog.groups
        let visible = catalog.visibleGroups(showAll: false)
        #expect(visible.count < all.count)
        // Native, default/current and every HiDPI group stay visible.
        #expect(visible.contains { $0.isNative })
        #expect(visible.contains { $0.isCurrent })
        #expect(visible.allSatisfy { $0.key.isHiDPI || $0.isNative || $0.isDefault || $0.isCurrent })
        // A plain non-native group (if the fixture has one) is hidden.
        let hiddenPlain = all.first { !$0.key.isHiDPI && !$0.isNative && !$0.isDefault && !$0.isCurrent }
        if let hiddenPlain {
            #expect(!visible.contains { $0.key == hiddenPlain.key })
        }
        #expect(catalog.visibleGroups(showAll: true).count == all.count)
    }

    @Test func nonRetinaShowsEverything() {
        let modes = [
            DisplayMode(ioModeID: 1, width: 1920, height: 1080, pixelWidth: 1920, pixelHeight: 1080,
                        refreshRate: 60, isUsableForDesktop: true, isNative: true, isDefault: true),
            DisplayMode(ioModeID: 2, width: 1280, height: 720, pixelWidth: 1280, pixelHeight: 720,
                        refreshRate: 60, isUsableForDesktop: true, isNative: false, isDefault: false),
        ]
        let catalog = ModeCatalog(modes: modes, current: modes.first)
        #expect(!catalog.showsHiDPIOnlyByDefault)
        #expect(catalog.visibleGroups(showAll: false).count == 2)
    }

    @Test func dropsUnusableModesButKeepsCurrent() {
        let unusable = DisplayMode(ioModeID: 1, width: 800, height: 600, pixelWidth: 800, pixelHeight: 600,
                                   refreshRate: 60, isUsableForDesktop: false,
                                   isNative: false, isDefault: false)
        let good = DisplayMode(ioModeID: 2, width: 1920, height: 1080, pixelWidth: 1920, pixelHeight: 1080,
                               refreshRate: 60, isUsableForDesktop: true, isNative: true, isDefault: true)
        #expect(ModeCatalog(modes: [unusable, good], current: good).groups.count == 1)
        // A current mode the system somehow reports as unusable must stay selectable-marked.
        #expect(ModeCatalog(modes: [unusable, good], current: unusable).groups.count == 2)
    }

    @Test func duplicatesMergeAndFlagsUnion() throws {
        // Same looks/pixels/rate, different ioModeID — a `kCGDisplayShowDuplicate…` extra.
        let a = DisplayMode(ioModeID: 10, width: 3840, height: 2160, pixelWidth: 3840, pixelHeight: 2160,
                            refreshRate: 60, isUsableForDesktop: true, isNative: false, isDefault: false)
        let b = DisplayMode(ioModeID: 11, width: 3840, height: 2160, pixelWidth: 3840, pixelHeight: 2160,
                            refreshRate: 60.0001, isUsableForDesktop: true, isNative: true, isDefault: false)
        let catalog = ModeCatalog(modes: [a, b], current: nil)
        #expect(catalog.groups.count == 1)
        let group = try #require(catalog.groups.first)
        #expect(group.modes.count == 1)
        #expect(group.isNative)
    }

    @Test func zeroRateGroupsLast() {
        let zero = DisplayMode(ioModeID: 1, width: 1024, height: 768, pixelWidth: 1024, pixelHeight: 768,
                               refreshRate: 0, isUsableForDesktop: true, isNative: false, isDefault: false)
        let sixty = DisplayMode(ioModeID: 2, width: 1024, height: 768, pixelWidth: 1024, pixelHeight: 768,
                                refreshRate: 60, isUsableForDesktop: true, isNative: false, isDefault: false)
        let catalog = ModeCatalog(modes: [zero, sixty], current: nil)
        #expect(catalog.refreshRates(for: ResolutionKey(width: 1024, height: 768, isHiDPI: false)) == [60, 0])
    }

    // MARK: - bestMatch (profile lookup, phase 5)

    @Test func bestMatchExact() throws {
        let catalog = try Self.catalog("lg-hdmi")
        let mode = try #require(catalog.groups.first { $0.key.isHiDPI }?.modes.first)
        let match = try #require(catalog.bestMatch(for: ModeSpec(mode: mode)))
        #expect(match.width == mode.width && match.height == mode.height)
        #expect(match.pixelWidth == mode.pixelWidth && match.pixelHeight == mode.pixelHeight)
        #expect(abs(match.refreshRate - mode.refreshRate) <= 0.5)
    }

    @Test func bestMatchTolerates5994Versus60() throws {
        let modes = try Self.loadFixture("builtin")
        let catalog = ModeCatalog(modes: modes, current: nil)
        // The panel has both 60 and 59.94 in 1080p HiDPI: a spec saved as 59.94…
        let spec = ModeSpec(width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 59.94)
        let match = try #require(catalog.bestMatch(for: spec))
        // …must resolve to a ~60 Hz mode, picking the nearest (59.94) rate.
        #expect(abs(match.refreshRate - 59.94) < 0.01)
        // And a spec recorded as 60 still matches (±0.5 Hz, data-model.md).
        let spec60 = ModeSpec(width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60)
        #expect(catalog.bestMatch(for: spec60)?.refreshRate == 60)
    }

    @Test func bestMatchMissingModeReturnsNil() throws {
        let catalog = try Self.catalog("lg-hdmi")
        let spec = ModeSpec(width: 4120, height: 2170, pixelWidth: 4120, pixelHeight: 2170, refreshRate: 75)
        #expect(catalog.bestMatch(for: spec) == nil)
    }
}
