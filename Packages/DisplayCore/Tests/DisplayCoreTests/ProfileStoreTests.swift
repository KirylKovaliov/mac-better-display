import Foundation
import Testing

@testable import DisplayCore

/// Helpers building identities like on the bench: fictional serials (docs/reference/
/// data-model.md: «In examples and test fixtures, use fictional numbers»).
private func storeIdentity(_ product: UInt32, serial: UInt32?, builtin: Bool = false) -> DisplayIdentity {
    DisplayIdentity(vendorID: builtin ? 0x610 : 0x1E6D, productID: product, serialNumber: serial,
                    alphanumericSerial: nil, uuid: nil, isBuiltin: builtin,
                    productName: builtin ? "Color LCD" : "LG HDR 4K",
                    manufactureYear: nil, manufactureWeek: nil, portHint: nil)
}

private func iso8601(_ string: String) -> Date {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    guard let date = formatter.date(from: string) else {
        preconditionFailure("bad test date \(string)")
    }
    return date
}

private func sampleProfile(id: UUID = UUID()) -> Profile {
    Profile(id: id, name: "Desk: two LGs, built-in off", autoApply: true,
            displays: [
                DisplayConfig(identity: storeIdentity(30470, serial: 123456), enabled: true,
                              isMain: true, origin: Point(x: 0, y: 0),
                              mode: ModeSpec(width: 1920, height: 1080, pixelWidth: 3840,
                                             pixelHeight: 2160, refreshRate: 60),
                              brightness: 0.7),
                DisplayConfig(identity: storeIdentity(30471, serial: 654321), enabled: true,
                              isMain: false, origin: Point(x: 1920, y: 0),
                              mode: ModeSpec(width: 1920, height: 1080, pixelWidth: 3840,
                                             pixelHeight: 2160, refreshRate: 60),
                              brightness: 0.7),
                DisplayConfig(identity: storeIdentity(41055, serial: nil, builtin: true),
                              enabled: false, isMain: false),
            ],
            createdAt: iso8601("2026-12-20T18:00:00Z"),
            updatedAt: iso8601("2026-12-20T18:00:00Z"))
}

private func tempFileURL(_ name: String) -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("ProfileStoreTests-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent(name)
}

@MainActor
@Suite("ProfileStore")
struct ProfileStoreTests {
    @Test("save then reload keeps profiles and rules equal")
    func roundTrip() throws {
        let url = tempFileURL("profiles.json")
        let store = ProfileStore(fileURL: url)
        let profile = sampleProfile()
        #expect(store.save(profile: profile))
        #expect(store.save(rule: TriggerRule(event: .lidOpened, profileID: profile.id)))
        #expect(store.save(rule: TriggerRule(event: .displaySetChanged,
                                             condition: .displaysPresent([storeIdentity(30470, serial: 123456)]),
                                             profileID: profile.id)))

        let reloaded = ProfileStore(fileURL: url)
        #expect(reloaded.profiles == [profile])
        #expect(reloaded.rules.count == 2)
        #expect(reloaded.rules.first?.event == .lidOpened)
        #expect(reloaded.isReadOnly == false)
    }

    @Test("the JSON matches the example in data-model.md")
    func jsonShape() throws {
        let url = tempFileURL("profiles.json")
        let store = ProfileStore(fileURL: url)
        var profile = sampleProfile(id: UUID(uuidString: "6E0F7A52-1F43-4F7B-9C1D-2A0E5B1C9D11")!)
        profile.displays[1].mirrorOf = .of(profile.displays[0].identity)
        #expect(store.save(profile: profile))
        #expect(store.save(rule: TriggerRule(id: UUID(uuidString: "0B6B3C1E-6A0A-4B57-8D8B-61F2C0B7E4A2")!,
                                             event: .lidOpened, profileID: profile.id)))

        let data = try #require(FileManager.default.contents(atPath: url.path))
        let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(root["schemaVersion"] as? Int == 1)
        let profiles = try #require(root["profiles"] as? [[String: Any]])
        let file = try #require(profiles.first)
        #expect(file["id"] as? String == "6E0F7A52-1F43-4F7B-9C1D-2A0E5B1C9D11")
        #expect(file["autoApply"] as? Bool == true)
        // ISO 8601 dates.
        #expect(file["createdAt"] as? String == "2026-12-20T18:00:00Z")
        let displays = try #require(file["displays"] as? [[String: Any]])
        #expect(displays.count == 3)
        let first = try #require(displays.first)
        #expect(first["enabled"] as? Bool == true)
        // Point encodes as an object, not [x, y].
        let origin = try #require(first["origin"] as? [String: Any])
        #expect(origin["x"] as? Double == 0 && origin["y"] as? Double == 0)
        let mode = try #require(first["mode"] as? [String: Any])
        #expect(mode["pixelWidth"] as? Int == 3840)
        #expect(first["brightness"] as? Double == 0.7)
        // nil fields are not written.
        #expect(displays[2]["mode"] == nil)
        // MirrorSetting explicit form.
        let second = try #require(displays[1])
        let mirror = try #require(second["mirrorOf"] as? [String: Any])
        #expect(mirror["kind"] as? String == "of")
        #expect(mirror["display"] is [String: Any])
        // Absent keys and rules.
        let rules = try #require(root["rules"] as? [[String: Any]])
        let rule = try #require(rules.first)
        #expect(rule["event"] as? String == "lidOpened")
        #expect(rule["isEnabled"] as? Bool == true)
        #expect(rule["condition"] == nil)
    }

    @Test("MirrorSetting .none encodes as {\"kind\": \"none\"}")
    func mirrorNoneShape() throws {
        let data = try JSONEncoder().encode(MirrorSetting.none)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["kind"] as? String == "none")
        #expect(object["display"] == nil)
    }

    @Test("a version 0 file without schemaVersion migrates to the current one")
    func migratesVersion0Fixture() throws {
        let url = tempFileURL("profiles.json")
        let v0 = """
        {
          "profiles": [{
            "id": "6E0F7A52-1F43-4F7B-9C1D-2A0E5B1C9D11",
            "name": "Old file", "autoApply": false,
            "createdAt": "2026-01-01T00:00:00Z", "updatedAt": "2026-01-01T00:00:00Z",
            "displays": [{ "identity": { "vendorID": 7789, "productID": 30470,
              "isBuiltin": false, "productName": "LG HDR 4K" }, "enabled": true }]
          }],
          "rules": []
        }
        """
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try v0.write(to: url, atomically: true, encoding: .utf8)

        let store = ProfileStore(fileURL: url)
        #expect(store.profiles.count == 1)
        #expect(store.profiles[0].name == "Old file")
        #expect(store.isReadOnly == false)
        // Saving rewrites it with the current version.
        #expect(store.save(profile: sampleProfile()))
        let data = try #require(FileManager.default.contents(atPath: url.path))
        let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(root["schemaVersion"] as? Int == 1)
    }

    @Test("a newer schema version loads read-only and refuses writes")
    func futureVersionIsReadOnly() throws {
        let url = tempFileURL("profiles.json")
        let future = """
        { "schemaVersion": 99, "profiles": [], "rules": [] }
        """
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try future.write(to: url, atomically: true, encoding: .utf8)

        let store = ProfileStore(fileURL: url)
        #expect(store.isReadOnly)
        #expect(store.save(profile: sampleProfile()) == false)
        // The file was not touched.
        let contents = try #require(String(data: FileManager.default.contents(atPath: url.path)!,
                                           encoding: .utf8))
        #expect(contents.contains("99"))
    }

    @Test("a corrupt file falls back to .bak")
    func corruptFileRestoresFromBackup() throws {
        let url = tempFileURL("profiles.json")
        let store = ProfileStore(fileURL: url)
        let profile = sampleProfile()
        #expect(store.save(profile: profile))  // creates the file, no .bak yet
        #expect(store.save(profile: profile.updated()))  // rotates the first copy to .bak

        try "{ not json".write(to: url, atomically: true, encoding: .utf8)

        let reloaded = ProfileStore(fileURL: url)
        #expect(reloaded.profiles == [profile])
    }

    @Test("deleting a profile also removes its rules")
    func deleteCascadesRules() throws {
        let url = tempFileURL("profiles.json")
        let store = ProfileStore(fileURL: url)
        let profile = sampleProfile()
        #expect(store.save(profile: profile))
        #expect(store.save(rule: TriggerRule(event: .wake, profileID: profile.id)))
        #expect(store.deleteProfile(id: profile.id))
        #expect(store.rules.isEmpty)
        #expect(ProfileStore(fileURL: url).profiles.isEmpty)
    }

    @Test("a rule pointing at a missing profile is refused")
    func ruleNeedsExistingProfile() throws {
        let store = ProfileStore(fileURL: tempFileURL("profiles.json"))
        #expect(store.save(rule: TriggerRule(event: .wake, profileID: UUID())) == false)
    }

    @Test("import: fresh id is added as is, taken id becomes a copy with a suffix")
    func importProfiles() throws {
        let store = ProfileStore(fileURL: tempFileURL("profiles.json"))
        let profile = sampleProfile()
        #expect(store.save(profile: profile))

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let sameID = try encoder.encode(profile)
        let outcome = try store.importProfile(sameID, copySuffix: " (copy)")
        guard case .importedAsCopy(let added) = outcome else {
            Issue.record("expected importedAsCopy"); return
        }
        #expect(added.id != profile.id)
        #expect(added.name == profile.name + " (copy)")

        var foreign = profile
        foreign.id = UUID()
        foreign.name = "Couch"
        let outcome2 = try store.importProfile(try encoder.encode(foreign), copySuffix: " (copy)")
        guard case .imported = outcome2 else {
            Issue.record("expected imported"); return
        }
        #expect(store.profiles.count == 3)
    }

    @Test("a profile with two main displays is not saved")
    func invalidProfileRefused() throws {
        let store = ProfileStore(fileURL: tempFileURL("profiles.json"))
        var profile = sampleProfile()
        profile.displays[1].isMain = true
        #expect(store.save(profile: profile) == false)
        #expect(store.profiles.isEmpty)
    }
}

private extension Profile {
    /// Same id, changed content — to force a second write and rotate the backup.
    func updated() -> Profile {
        var copy = self
        copy.updatedAt = .now
        return copy
    }
}
