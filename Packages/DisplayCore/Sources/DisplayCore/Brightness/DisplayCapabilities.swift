/// What DDC/CI features the monitor answered to (docs/reference/core-api.md).
public struct DDCSupport: Sendable, Equatable {
    public var brightness: DDCValue?
    public var contrast: DDCValue?
    public var volume: DDCValue?
    public var mute: Bool?
    /// Input source VCP `0x60` current value (phase 9).
    public var inputSource: UInt16?

    public init(brightness: DDCValue? = nil, contrast: DDCValue? = nil, volume: DDCValue? = nil,
                mute: Bool? = nil, inputSource: UInt16? = nil) {
        self.brightness = brightness
        self.contrast = contrast
        self.volume = volume
        self.mute = mute
        self.inputSource = inputSource
    }
}

/// How the app controls this display's brightness.
public enum BrightnessMethod: String, Codable, Sendable {
    case ddc
    case displayServices
    case gamma
    case none
}

/// Per-display capabilities computed by `BrightnessRouter` (phase 4) from DDC and
/// DisplayServices data and stored in the snapshot.
public struct DisplayCapabilities: Sendable, Equatable {
    public var brightnessMethod: BrightnessMethod
    /// nil — no DDC or the service could not be matched.
    public var ddc: DDCSupport?
    /// `PowerController` is available and the display is not the last one on.
    public var canDisable: Bool

    public init(brightnessMethod: BrightnessMethod = .none, ddc: DDCSupport? = nil, canDisable: Bool = false) {
        self.brightnessMethod = brightnessMethod
        self.ddc = ddc
        self.canDisable = canDisable
    }
}
