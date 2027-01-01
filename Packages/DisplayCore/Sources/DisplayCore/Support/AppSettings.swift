import Foundation

/// Wrapper over `UserDefaults`. Named `AppSettings` because `Settings` is taken by the
/// SwiftUI scene. Key constants live here so the app's `@AppStorage` usages cannot drift
/// apart (docs/reference/data-model.md, «Прочие настройки»).
///
/// Skeleton for now: typed accessors are added as the features that need them arrive
/// (phases 2–9).
// `@unchecked Sendable`: UserDefaults is thread-safe for the get/set operations used here.
public struct AppSettings: @unchecked Sendable {
    public enum Key {
        // Brightness and audio (phases 4, 6)
        public static let brightnessStep = "brightnessStep"
        public static let hotkeyTarget = "hotkeyTarget"
        public static let syncBrightnessWithBuiltin = "syncBrightnessWithBuiltin"
        public static let brightnessSyncOffsets = "brightnessSyncOffsets"
        public static let brightnessMethodOverride = "brightnessMethodOverride"
        public static let interceptMediaKeys = "interceptMediaKeys"
        public static let audioDeviceDisplayMap = "audioDeviceDisplayMap"
        // Confirmation and power (phases 2, 3)
        public static let confirmTimeoutSeconds = "confirmTimeoutSeconds"
        public static let powerMethod = "powerMethod"
        public static let keepBuiltinOffAfterWake = "keepBuiltinOffAfterWake"
        public static let reenableOnQuit = "reenableOnQuit"
        public static let disabledDisplays = "disabledDisplays"
        // Automation (phase 5)
        public static let autoApplyEnabled = "autoApplyEnabled"
        public static let autoApplyDelaySeconds = "autoApplyDelaySeconds"
        // UI (phases 7, 9)
        public static let displayAliases = "displayAliases"
        public static let inputSources = "inputSources"
        /// First-run onboarding seen (docs/phases/08-polish-and-release.md, task 8.2).
        public static let onboardingCompleted = "onboardingCompleted"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func bool(forKey key: String, default fallback: Bool = false) -> Bool {
        defaults.object(forKey: key) as? Bool ?? fallback
    }

    public func int(forKey key: String, default fallback: Int = 0) -> Int {
        defaults.object(forKey: key) as? Int ?? fallback
    }

    public func double(forKey key: String, default fallback: Double = 0) -> Double {
        defaults.object(forKey: key) as? Double ?? fallback
    }

    public func string(forKey key: String) -> String? {
        defaults.string(forKey: key)
    }

    public func data(forKey key: String) -> Data? {
        defaults.data(forKey: key)
    }

    public func set(_ value: Bool, forKey key: String) { defaults.set(value, forKey: key) }
    public func set(_ value: Int, forKey key: String) { defaults.set(value, forKey: key) }
    public func set(_ value: Double, forKey key: String) { defaults.set(value, forKey: key) }
    public func set(_ value: String, forKey key: String) { defaults.set(value, forKey: key) }
    public func set(_ value: Data, forKey key: String) { defaults.set(value, forKey: key) }
    public func removeObject(forKey key: String) { defaults.removeObject(forKey: key) }

    /// Scalar settings for the diagnostics export (docs/phases/08-polish-and-release.md,
    /// task 8.4). Dictionaries keyed by `DisplayIdentity.key` are skipped on purpose —
    /// that key embeds the display serial (`displayAliases`, `brightnessMethodOverride`,
    /// `brightnessSyncOffsets`, `audioDeviceDisplayMap`, `inputSources`) and so does
    /// `disabledDisplays`; the report carries sanitized records instead.
    public func diagnosticDump() -> [String: String] {
        var dump: [String: String] = [:]
        for key in [Key.brightnessStep, Key.hotkeyTarget, Key.syncBrightnessWithBuiltin,
                    Key.interceptMediaKeys, Key.confirmTimeoutSeconds, Key.powerMethod,
                    Key.keepBuiltinOffAfterWake, Key.reenableOnQuit, Key.autoApplyEnabled,
                    Key.autoApplyDelaySeconds] {
            if let value = defaults.object(forKey: key) { dump[key] = String(describing: value) }
        }
        return dump
    }
}
