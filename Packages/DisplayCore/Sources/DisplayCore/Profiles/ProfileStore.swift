import Foundation
import Observation
import os

/// Reads and writes `profiles.json` (docs/reference/data-model.md, «Storage») and keeps
/// the observable state the UI renders: `profiles`, `rules`, `lastAppliedProfileID`.
///
/// Writing is atomic with a `.bak` copy before overwrite; loading falls back to `.bak`
/// when the main file is corrupt. A file with a `schemaVersion` newer than this build
/// loads read-only. Version 0 — the same file without the key — migrates trivially
/// (docs/phases/05 §5.1).
@MainActor
@Observable
public final class ProfileStore {
    public private(set) var profiles: [Profile] = []
    public private(set) var rules: [TriggerRule] = []
    /// Last profile applied in this run; not persisted (docs/reference/data-model.md
    /// root object has no such field).
    public private(set) var lastAppliedProfileID: UUID?
    /// The on-disk format is from a future version: reads work, writes are refused.
    public private(set) var isReadOnly = false

    public let fileURL: URL
    private var backupURL: URL { fileURL.appendingPathExtension("bak") }

    /// Migrations keyed by the version they migrate *from*. v0→v1 needs no code: the
    /// v0 file is the same without `schemaVersion`, which decodes as absent. The
    /// mechanism is covered by `ProfileStoreTests.migratesVersion0Fixture`.
    static let migrations: [Int: @Sendable (inout StoreFile) throws -> Void] = [
        // v0 is the same file without `schemaVersion`; decoding already accepts it.
        0: { _ in },
    ]

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    public init(fileURL: URL = ProfileStore.defaultFileURL()) {
        self.fileURL = fileURL
        load()
    }

    public static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("MacBetterDisplay", isDirectory: true)
            .appendingPathComponent("profiles.json")
    }

    // MARK: - Lookups

    public func profile(_ id: UUID) -> Profile? {
        profiles.first { $0.id == id }
    }

    public func rule(_ id: UUID) -> TriggerRule? {
        rules.first { $0.id == id }
    }

    // MARK: - Mutations

    /// Insert or replace a profile after validation. Returns false when refused
    /// (invalid profile or read-only format).
    @discardableResult
    public func save(profile: Profile) -> Bool {
        guard profile.validate().isEmpty else { return false }
        guard persistAllowed() else { return false }
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        persist()
        return true
    }

    @discardableResult
    public func deleteProfile(id: UUID) -> Bool {
        guard persistAllowed() else { return false }
        profiles.removeAll { $0.id == id }
        rules.removeAll { $0.profileID == id }
        if lastAppliedProfileID == id { lastAppliedProfileID = nil }
        persist()
        return true
    }

    @discardableResult
    public func save(rule: TriggerRule) -> Bool {
        guard persistAllowed() else { return false }
        guard profile(rule.profileID) != nil else { return false }
        if let index = rules.firstIndex(where: { $0.id == rule.id }) {
            rules[index] = rule
        } else {
            rules.append(rule)
        }
        persist()
        return true
    }

    @discardableResult
    public func deleteRule(id: UUID) -> Bool {
        guard persistAllowed() else { return false }
        rules.removeAll { $0.id == id }
        persist()
        return true
    }

    public func markApplied(id: UUID) {
        lastAppliedProfileID = id
    }

    // MARK: - Import and export

    public func exportData(for id: UUID) throws -> Data {
        guard let profile = profile(id) else { throw ProfileStoreError.profileNotFound(id) }
        return try Self.encoder.encode(profile)
    }

    /// Outcome of `importProfile`: added as is, or under a fresh UUID because the id
    /// was already present (the UI then announces a copy).
    public enum ImportOutcome: Hashable, Sendable {
        case imported(Profile)
        case importedAsCopy(Profile)
    }

    /// Add a profile from its JSON. An id collision gets a new UUID; a name collision
    /// gets `copySuffix` (the app passes the localized «(копия)» — the core builds no
    /// user-facing strings).
    @discardableResult
    public func importProfile(_ data: Data, copySuffix: String) throws -> ImportOutcome {
        guard persistAllowed() else { throw ProfileStoreError.readOnly }
        var profile = try Self.decoder.decode(Profile.self, from: data)
        let idTaken = profiles.contains { $0.id == profile.id }
        if idTaken { profile.id = UUID() }
        if profiles.contains(where: { $0.name == profile.name }) {
            profile.name += copySuffix
        }
        guard profile.validate().isEmpty else { throw ProfileStoreError.invalidProfile }
        profiles.append(profile)
        persist()
        return idTaken ? .importedAsCopy(profile) : .imported(profile)
    }

    // MARK: - Persistence

    struct StoreFile: Codable {
        var schemaVersion: Int?
        var profiles: [Profile]
        var rules: [TriggerRule]
    }

    private func persistAllowed() -> Bool {
        guard isReadOnly else { return true }
        Log.profiles.warning("profiles file is from a newer schema version; refusing to write")
        return false
    }

    @discardableResult
    private func persist() -> Bool {
        let file = StoreFile(schemaVersion: ProfileSchema.current, profiles: profiles, rules: rules)
        guard let data = try? Self.encoder.encode(file) else {
            Log.profiles.error("could not encode profiles.json")
            return false
        }
        let manager = FileManager.default
        if manager.fileExists(atPath: fileURL.path) {
            // Rotate the previous good file into .bak before overwriting.
            try? manager.removeItem(at: backupURL)
            try? manager.copyItem(at: fileURL, to: backupURL)
        }
        do {
            try manager.createDirectory(at: fileURL.deletingLastPathComponent(),
                                        withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            Log.profiles.error("could not write \(self.fileURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func load() {
        let manager = FileManager.default
        guard manager.fileExists(atPath: fileURL.path) else { return }
        if let data = manager.contents(atPath: fileURL.path), load(data) {
            return
        }
        if let data = manager.contents(atPath: backupURL.path), load(data) {
            Log.profiles.error("profiles.json is corrupt, loaded .bak instead")
            return
        }
        Log.profiles.error("profiles.json and its backup are both unreadable; starting empty")
    }

    /// Decodes one file body, applying migrations; sets `isReadOnly` for a future
    /// version. Returns false when the data cannot be read at all.
    private func load(_ data: Data) -> Bool {
        guard var file = try? Self.decoder.decode(StoreFile.self, from: data) else { return false }
        let version = file.schemaVersion ?? 0
        if version > ProfileSchema.current {
            Log.profiles.warning("profiles.json schema v\(version) is newer than v\(ProfileSchema.current); opening read-only")
            isReadOnly = true
        } else if version < ProfileSchema.current {
            for step in version..<ProfileSchema.current {
                guard let migrate = Self.migrations[step] else {
                    Log.profiles.error("no migration from schema v\(step); opening read-only")
                    isReadOnly = true
                    return true
                }
                do {
                    try migrate(&file)
                } catch {
                    Log.profiles.error("migration from schema v\(step) failed: \(error.localizedDescription, privacy: .public)")
                    return false
                }
            }
            file.schemaVersion = ProfileSchema.current
        }
        profiles = file.profiles
        rules = file.rules
        return true
    }
}

public enum ProfileStoreError: Error, Hashable, Sendable {
    case profileNotFound(UUID)
    case readOnly
    case invalidProfile
}
