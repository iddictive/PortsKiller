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
        let model = ConnectorProfilesModel(defaults: defaults)
        XCTAssertTrue(model.add(name: "Custom local", url: "http://localhost:12345/custom"))
        XCTAssertFalse(model.add(name: "Duplicate", url: "http://localhost:12345/custom"))
        XCTAssertFalse(model.add(name: "Unsafe", url: "https://example.com/mcp?token=not-allowed"))
        let id = try XCTUnwrap(model.profiles.first?.id)
        XCTAssertTrue(model.observations.isEmpty)
        XCTAssertTrue(model.update(id: id, name: "Renamed", url: "https://example.com/connector"))
        let restored = ConnectorProfilesModel(defaults: defaults)
        XCTAssertEqual(restored.profiles, model.profiles)
        XCTAssertTrue(restored.observations.isEmpty)
        restored.remove(id: id)
        XCTAssertTrue(ConnectorProfilesModel(defaults: defaults).profiles.isEmpty)
    }
}
