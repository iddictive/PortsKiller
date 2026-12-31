import Foundation
import XCTest
@testable import PortsKiller

final class GeminiBridgeRuntimeTests: XCTestCase {
    private func snapshot(
        installed: Bool = true, loaded: Bool = true, pid: Int32? = 123,
        launchIdentity: Bool = true, listener: Bool? = true, local: Int? = 401,
        localIdentity: Bool = true, publicStatus: Int? = 401, publicIdentity: Bool = true,
        discovery: Int? = 200, discoveryIdentity: Bool = true, funnel: Bool? = true
    ) -> GeminiBridgeSnapshot {
        .init(
            checkedAt: Date(), installationPresent: installed, serviceLoaded: loaded,
            pid: pid, localHTTPStatus: local, publicHTTPStatus: publicStatus,
            discoveryHTTPStatus: discovery, publicURL: nil, funnelActive: funnel,
            approvedClientCount: nil, activeTokenCount: nil, lastActivity: nil,
            listenerVerified: listener, localIdentityVerified: localIdentity,
            publicIdentityVerified: publicIdentity, discoveryVerified: discoveryIdentity,
            configurationFolder: nil, serviceIdentityVerified: launchIdentity,
            accessibilityGranted: false, screenRecordingGranted: false
        )
    }

    func testHealthyRequiresOwnedLoopbackAndBothVerifiedHTTPPaths() {
        XCTAssertEqual(snapshot().state, .healthy)
        XCTAssertEqual(snapshot(listener: false).state, .unhealthy)
        XCTAssertEqual(snapshot(localIdentity: false).state, .unhealthy)
        XCTAssertEqual(snapshot(local: 200).state, .unhealthy)
        XCTAssertEqual(snapshot(publicIdentity: false).state, .unhealthy)
        XCTAssertEqual(snapshot(publicStatus: 200).state, .unhealthy)
        XCTAssertEqual(snapshot(discoveryIdentity: false).state, .unhealthy)
        XCTAssertEqual(snapshot(discovery: 404).state, .unhealthy)
        XCTAssertEqual(snapshot(publicStatus: nil, discovery: nil, funnel: false).state, .localOnly)
        XCTAssertEqual(snapshot(publicStatus: nil, discovery: nil, funnel: nil).state, .localOnly)
        XCTAssertNil(snapshot().activeCallCount)
    }

    func testLaunchActionsNeverOfferControlForUnknownOrUnverifiedOwner() {
        XCTAssertEqual(GeminiBridgeSnapshot.empty.state, .unknown)
        XCTAssertFalse(GeminiBridgeSnapshot.empty.canStart)
        XCTAssertFalse(snapshot(installed: false).canRestart)
        XCTAssertEqual(snapshot(loaded: false, pid: nil).state, .stopped)
        XCTAssertTrue(snapshot(loaded: false, pid: nil).canStart)
        XCTAssertFalse(snapshot(loaded: false, pid: nil).canStop)
        XCTAssertEqual(snapshot(pid: nil).state, .starting)
        XCTAssertTrue(snapshot(pid: nil).canStart)
        let unverified = snapshot(pid: nil, launchIdentity: false)
        XCTAssertEqual(unverified.state, .unhealthy)
        XCTAssertFalse(unverified.canStop)
        XCTAssertFalse(unverified.canStart)
        XCTAssertFalse(unverified.canRestart)
    }

    func testConfigurationSchemaContainsOnlyPublicSettings() throws {
        let config = GeminiBridgeConfiguration(
            allowedRoots: ["/example/workspace"], commandProfile: .workspace,
            agyEnabled: true
        )
        let encoded = try JSONEncoder().encode(config)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(Set(object.keys), Set(["allowed_roots", "command_profile", "agy_enabled", "oauth_redirect_uris"]))
        XCTAssertEqual(object["allowed_roots"] as? [String], ["/example/workspace"])
        XCTAssertEqual(object["command_profile"] as? String, "workspace")
        XCTAssertEqual(object["agy_enabled"] as? Bool, true)
        XCTAssertEqual(object["oauth_redirect_uris"] as? [String], [])
        let old = Data(#"{"allowed_roots":["/example/workspace"],"command_profile":"workspace","agy_enabled":true}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(GeminiBridgeConfiguration.self, from: old), config)
        XCTAssertEqual(try JSONDecoder().decode(GeminiBridgeConfiguration.self, from: encoded), config)
    }
}
