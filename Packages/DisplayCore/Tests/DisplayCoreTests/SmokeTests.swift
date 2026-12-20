import DisplayCore
import Foundation
import Testing

struct SmokeTests {
    @Test func resolverReturnsNilForMissingSymbol() {
        #expect(DlsymResolver().resolve("__mbd_no_such_symbol__", in: .ioKit) == nil)
    }

    @Test func resolverFindsKnownSymbol() {
        // IOKit is public; if even this fails to load, the dlopen plumbing is broken.
        #expect(DlsymResolver().resolve("IOServiceMatching", in: .ioKit) != nil)
    }

    @Test func appSettingsFallsBackToDefaults() {
        let suiteName = "MacBetterDisplayTests.SmokeTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("could not open a private UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.bool(forKey: AppSettings.Key.reenableOnQuit, default: true))
        #expect(settings.int(forKey: AppSettings.Key.confirmTimeoutSeconds, default: 15) == 15)
        #expect(settings.string(forKey: AppSettings.Key.powerMethod) == nil)

        settings.set(false, forKey: AppSettings.Key.reenableOnQuit)
        #expect(!settings.bool(forKey: AppSettings.Key.reenableOnQuit, default: true))
    }
}
