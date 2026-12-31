import Foundation
import XCTest
@testable import PortsKiller

final class ConnectorProfilesTests: XCTestCase {
    func testEndpointValidationAcceptsHTTPSAndOnlyLoopbackHTTP() {
        let allowed = [
            "https://example.com/mcp",
            "https://example.com/custom/transport",
            "https://internal-host:9000/api",
            "http://127.0.0.1:8787/mcp",
            "http://localhost:9000/mcp",
            "http://[::1]:9000/mcp"
        ]
        let rejected = [
            "http://example.com/mcp", "http://10.0.0.1/mcp",
            "http://127.0.0.1.evil.example/mcp",
            "https://user:password@example.com/mcp", "https://example.com/mcp?token=secret",
            "https://example.com/mcp#fragment", "https://example.com/mcp/%0a",
            "https://example.com/mcp/%zz", "https://example.com:0/mcp",
            "https://example.com:/mcp", "file:///tmp/mcp", "https://*/mcp"
        ]
        for value in allowed {
            XCTAssertNotNil(ConnectorProfile.validatedURL(value), value)
        }
        for value in rejected {
            XCTAssertNil(ConnectorProfile.validatedURL(value), value)
        }
    }

    func testCallbackValidationIsNarrowerThanMCPURLValidation() {
        let allowed = [
            "https://example.com/oauth/callback",
            "http://127.0.0.1:49152/oauth/callback",
            "http://localhost:9000/callback",
            "http://[::1]:9000/callback"
        ]
        let rejected = [
            "https://example.com", "http://localhost/callback",
            "https://example.com//callback", "https://example.com/callback?state=bad",
            "https://example.com/callback#fragment", "https://*.example.com/callback",
            "https://example.com/x/../callback", "https://example.com/%2E%2E/callback",
            "https://example.com/x%2fcallback", "https://example.com/x%5Ccallback"
        ]
        for value in allowed {
            XCTAssertEqual(ConnectorProfile.validatedCallback(value), value, value)
        }
        for value in rejected {
            XCTAssertNil(ConnectorProfile.validatedCallback(value), value)
        }
    }

    @MainActor
    func testLocalPersistenceDoesNotStoreObservationsOrCredentials() throws {
        let suite = "ConnectorProfilesTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("ConnectorProfiles-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = ConnectorProfilesModel(defaults: defaults, configurationFolder: folder)
        XCTAssertTrue(model.add(name: "Custom local", url: "http://localhost:12345/custom"))
        XCTAssertFalse(model.add(name: "Duplicate", url: "http://localhost:12345/custom"))
        XCTAssertFalse(model.add(name: "Unsafe", url: "https://example.com/mcp?token=not-allowed"))
        let id = try XCTUnwrap(model.profiles.first?.id)
        XCTAssertTrue(model.observations.isEmpty)
        XCTAssertTrue(model.update(id: id, name: "Renamed", url: "https://example.com/connector"))
        let restored = ConnectorProfilesModel(defaults: defaults, configurationFolder: folder)
        XCTAssertEqual(restored.profiles, model.profiles)
        XCTAssertTrue(restored.observations.isEmpty)
        restored.remove(id: id)
        XCTAssertTrue(ConnectorProfilesModel(defaults: defaults, configurationFolder: folder).profiles.isEmpty)
        let attributes = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("connectors.json").path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertTrue(PortsKillerStorage.isPrivateDirectory(folder))
    }

    @MainActor
    func testLegacyListMigratesOnlyAfterPrivateFileReadback() throws {
        let suite = "ConnectorMigrationTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("ConnectorProfiles-\(UUID())", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let legacy = [ConnectorProfile(id: UUID(), name: "Legacy", url: try XCTUnwrap(URL(string: "https://example.com/mcp")))]
        let data = try JSONEncoder().encode(legacy)
        defaults.set(data, forKey: "connectors.userProfiles.v1")
        defaults.set("unchanged", forKey: "unrelated.preference")
        let migrated = ConnectorProfilesModel(defaults: defaults, configurationFolder: folder)
        XCTAssertEqual(migrated.profiles, legacy)
        XCTAssertNil(defaults.object(forKey: "connectors.userProfiles.v1"))
        XCTAssertEqual(defaults.string(forKey: "unrelated.preference"), "unchanged")
        XCTAssertEqual(ConnectorProfilesModel(defaults: defaults, configurationFolder: folder).profiles, legacy)
    }

    @MainActor
    func testInsecureStorageKeepsLegacyPreferencesAndRefusesWrite() throws {
        let suite = "ConnectorMigrationFailure-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("ConnectorProfiles-\(UUID())", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o755])
        let legacy = [ConnectorProfile(id: UUID(), name: "Legacy", url: try XCTUnwrap(URL(string: "https://example.com/mcp")))]
        let data = try JSONEncoder().encode(legacy)
        defaults.set(data, forKey: "connectors.userProfiles.v1")
        let model = ConnectorProfilesModel(defaults: defaults, configurationFolder: folder)
        XCTAssertEqual(model.profiles, legacy)
        XCTAssertEqual(defaults.data(forKey: "connectors.userProfiles.v1"), data)
        XCTAssertFalse(model.add(name: "Other", url: "https://example.com/other"))
        XCTAssertFalse(PortsKillerStorage.pathExists(folder.appendingPathComponent("connectors.json")))
    }
}
