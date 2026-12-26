import Foundation

/// What «Save Current as Profile» copies into the profile. The name is set by the
/// app — DisplayCore does not build strings (docs/phases/01…05 rule «Правило про
/// строки»).
public struct CaptureOptions: Equatable, Sendable {
    public var includeBrightness: Bool
    public var includeVolume: Bool

    public init(includeBrightness: Bool = true, includeVolume: Bool = true) {
        self.includeBrightness = includeBrightness
        self.includeVolume = includeVolume
    }
}

/// Builds a complete profile from a snapshot (docs/phases/05 §5.2): every connected
/// display gets all fields — `enabled`, `isMain`, `origin` relative to the main one,
/// `mode`, `mirrorOf`; brightness/volume per the options flags.
public enum ProfileCapture {
    public static func make(name: String, autoApply: Bool, from snapshot: SystemSnapshot,
                            brightness: [DisplayIdentity: Double] = [:],
                            volume: [DisplayIdentity: Double] = [:],
                            options: CaptureOptions = CaptureOptions(),
                            at date: Date = .now) -> Profile {
        // Physical presence only: ghosts are not saved (the matcher's rules apply).
        let connected = DisplayMatcher.connectedDisplays(snapshot)
        let main = connected.first { $0.isMain }
        let mainOrigin = main?.bounds.origin ?? .zero

        let configs: [DisplayConfig] = connected.map { display in
            let enabled = display.powerState == .on
            var mirror: MirrorSetting?
            if enabled {
                // «A display cannot be simultaneously enabled == false and
                // mirrorOf == .of(…)» — a disabled mirror slave saves no mirror.
                if let mirrorOf = display.mirrorOf, let target = snapshot.display(mirrorOf) {
                    mirror = .of(target.identity)
                } else {
                    // Explicit case, not Optional.none: `.none` alone on an optional
                    // would resolve to nil («do not touch»), but a capture saves the
                    // explicit «do not mirror» (docs/phases/05 §5.2).
                    mirror = MirrorSetting.none
                }
            }
            return DisplayConfig(
                identity: display.identity,
                enabled: enabled,
                isMain: display.isMain,
                origin: Point(x: display.bounds.origin.x - mainOrigin.x,
                              y: display.bounds.origin.y - mainOrigin.y),
                mode: display.currentMode.map(ModeSpec.init(mode:)),
                mirrorOf: mirror,
                brightness: options.includeBrightness ? brightness[display.identity] : nil,
                volume: options.includeVolume ? volume[display.identity] : nil
            )
        }
        return Profile(name: name, autoApply: autoApply, displays: configs,
                       createdAt: date, updatedAt: date)
    }
}
