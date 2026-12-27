import os

/// os.Logger categories for the whole app. Subsystem matches the app name so that
/// `log show --predicate 'subsystem == "MacBetterDisplay"'` finds everything.
public enum Log {
    private static func logger(for category: String) -> Logger {
        Logger(subsystem: "MacBetterDisplay", category: category)
    }

    public static let inventory = logger(for: "inventory")
    public static let modes = logger(for: "modes")
    public static let pending = logger(for: "pending")
    public static let power = logger(for: "power")
    public static let ddc = logger(for: "ddc")
    public static let brightness = logger(for: "brightness")
    public static let profiles = logger(for: "profiles")
    public static let triggers = logger(for: "triggers")
    public static let settings = logger(for: "settings")
    public static let hotkeys = logger(for: "hotkeys")
    public static let privateAPI = logger(for: "privateAPI")
}
