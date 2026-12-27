import Foundation

/// Version of the on-disk format (docs/reference/data-model.md, «Storage»). Version 0
/// is the same file without the `schemaVersion` key; a file newer than this build
/// loads read-only.
public enum ProfileSchema {
    public static let current = 1
}

/// One display in a profile (docs/reference/data-model.md, «Profile»). `nil` fields
/// mean «leave unchanged» — «Partial profile semantics» is the source of truth for
/// the planner.
public struct DisplayConfig: Codable, Hashable, Sendable {
    public var identity: DisplayIdentity
    /// false — turn off; nil — leave unchanged.
    public var enabled: Bool?
    /// true — make main; nil/false — leave unchanged.
    public var isMain: Bool?
    /// Position relative to the main display (main = 0,0), points.
    public var origin: Point?
    public var mode: ModeSpec?
    public var mirrorOf: MirrorSetting?
    /// 0…1; nil — leave unchanged.
    public var brightness: Double?
    public var contrast: Double?
    public var volume: Double?

    public init(identity: DisplayIdentity, enabled: Bool? = nil, isMain: Bool? = nil,
                origin: Point? = nil, mode: ModeSpec? = nil, mirrorOf: MirrorSetting? = nil,
                brightness: Double? = nil, contrast: Double? = nil, volume: Double? = nil) {
        self.identity = identity
        self.enabled = enabled
        self.isMain = isMain
        self.origin = origin
        self.mode = mode
        self.mirrorOf = mirrorOf
        self.brightness = brightness
        self.contrast = contrast
        self.volume = volume
    }
}

/// Mirroring per display (docs/reference/data-model.md): encoded manually into an
/// explicit form, not the synthesized enum-with-payload shape:
/// `{ "kind": "none" }` / `{ "kind": "of", "display": {…} }`.
public enum MirrorSetting: Hashable, Sendable {
    /// Remove the mirroring.
    case none
    /// Mirror the specified display.
    case of(DisplayIdentity)
}

extension MirrorSetting: Codable {
    private enum Kind: String, Codable {
        case none
        case of
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case display
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .none:
            self = .none
        case .of:
            self = .of(try container.decode(DisplayIdentity.self, forKey: .display))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .none:
            try container.encode(Kind.none, forKey: .kind)
        case .of(let identity):
            try container.encode(Kind.of, forKey: .kind)
            try container.encode(identity, forKey: .display)
        }
    }
}

// MARK: - Profile

/// A saved display state (docs/reference/data-model.md, «Profile»).
public struct Profile: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// Apply automatically when the display set matches (built-in rule, §«Rules»).
    public var autoApply: Bool
    public var displays: [DisplayConfig]
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), name: String, autoApply: Bool = false,
                displays: [DisplayConfig], createdAt: Date = .now, updatedAt: Date = .now) {
        self.id = id
        self.name = name
        self.autoApply = autoApply
        self.displays = displays
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public func display(_ identity: DisplayIdentity) -> DisplayConfig? {
        displays.first { $0.identity == identity }
    }

    /// The config claiming `isMain == true`, if any.
    public var mainDisplay: DisplayConfig? {
        displays.first { $0.isMain == true }
    }

    // MARK: Validation (docs/reference/data-model.md, «Partial profile semantics»)

    /// Problems that make a profile unsavable. The «at least one enabled display»
    /// rule belongs to `PowerGuard` at apply time, not here. The app assembles the
    /// user-facing text from these values.
    public enum ValidationProblem: Hashable, Sendable {
        case moreThanOneMain
        case disabledDisplayMirrors(DisplayIdentity)
    }

    public func validate() -> [ValidationProblem] {
        var problems: [ValidationProblem] = []
        if displays.filter({ $0.isMain == true }).count > 1 {
            problems.append(.moreThanOneMain)
        }
        for config in displays where config.enabled == false {
            if case .of = config.mirrorOf {
                problems.append(.disabledDisplayMirrors(config.identity))
            }
        }
        return problems
    }
}

// MARK: - Trigger rules

/// What a rule reacts to (docs/reference/data-model.md, «Rules (triggers)»).
public enum TriggerEvent: String, Codable, Sendable, CaseIterable {
    case displaySetChanged
    case lidOpened
    case lidClosed
    case powerAC
    case powerBattery
    case wake
    case appLaunch
}

/// Optional extra filter on a rule, e.g. «only for this display set». Encoded
/// manually: `{ "kind": "displaysPresent", "displays": [ {…identity…} ] }`.
public enum TriggerCondition: Hashable, Sendable {
    /// All listed displays are connected.
    case displaysPresent([DisplayIdentity])
    /// None of the listed displays is connected.
    case displaysAbsent([DisplayIdentity])
}

extension TriggerCondition: Codable {
    private enum Kind: String, Codable {
        case displaysPresent
        case displaysAbsent
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case displays
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let displays = try container.decode([DisplayIdentity].self, forKey: .displays)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .displaysPresent: self = .displaysPresent(displays)
        case .displaysAbsent: self = .displaysAbsent(displays)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .displaysPresent(let displays):
            try container.encode(Kind.displaysPresent, forKey: .kind)
            try container.encode(displays, forKey: .displays)
        case .displaysAbsent(let displays):
            try container.encode(Kind.displaysAbsent, forKey: .kind)
            try container.encode(displays, forKey: .displays)
        }
    }

    /// Whether the condition holds for the snapshot's connected display identities.
    public func isSatisfied(by snapshot: SystemSnapshot) -> Bool {
        let present = Set(snapshot.displays.map(\.identity))
        switch self {
        case .displaysPresent(let identities):
            return identities.allSatisfy { present.contains($0) }
        case .displaysAbsent(let identities):
            return !identities.contains { present.contains($0) }
        }
    }
}

/// One trigger row (docs/reference/data-model.md, «Rules (triggers)»).
public struct TriggerRule: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var isEnabled: Bool
    public var event: TriggerEvent
    /// Optional: fires only when it also holds for the snapshot.
    public var condition: TriggerCondition?
    public var profileID: UUID

    public init(id: UUID = UUID(), isEnabled: Bool = true, event: TriggerEvent,
                condition: TriggerCondition? = nil, profileID: UUID) {
        self.id = id
        self.isEnabled = isEnabled
        self.event = event
        self.condition = condition
        self.profileID = profileID
    }
}
