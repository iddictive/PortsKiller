import Foundation
import XCTest
@testable import PortsKiller

final class GeminiBridgeRuntimeTests: XCTestCase {
    private func snapshot(
        installed: Bool = true, loaded: Bool = true, pid: Int32? = 123,
        launchIdentity: Bool = true, listener: Bool? = true, local: Int? = 401,
        localIdentity: Bool = true, publicStatus: Int? = 401, publicIdentity: Bool = true,
        discovery: Int? = 200, discoveryIdentity: Bool = true, funnel: Bool? = true,
        canonical: Bool = true, jobPID: Int32? = nil
    ) -> GeminiBridgeSnapshot {
        .init(
            checkedAt: Date(), installationPresent: installed, serviceLoaded: loaded,
            launchPID: jobPID ?? pid, pid: pid, localHTTPStatus: local, publicHTTPStatus: publicStatus,
            discoveryHTTPStatus: discovery, publicURL: nil, funnelActive: funnel,
            approvedClientCount: nil, activeTokenCount: nil, lastActivity: nil,
            listenerVerified: listener, localIdentityVerified: localIdentity,
            publicIdentityVerified: publicIdentity, discoveryVerified: discoveryIdentity,
            configurationFolder: nil, stateFolder: nil, isCanonicalInstallation: canonical, serviceIdentityVerified: launchIdentity,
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
        let legacy = snapshot(canonical: false)
        XCTAssertEqual(legacy.state, .healthy)
        XCTAssertFalse(legacy.canStart)
        XCTAssertFalse(legacy.canStop)
        XCTAssertFalse(legacy.canRestart)
        let supervisorStarting = snapshot(pid: nil, jobPID: 123)
        XCTAssertEqual(supervisorStarting.state, .starting)
        XCTAssertEqual(supervisorStarting.launchPID, 123)
        XCTAssertNil(supervisorStarting.pid)
        XCTAssertFalse(supervisorStarting.canStart)
        XCTAssertTrue(supervisorStarting.canRestart)
        let childHealthy = snapshot(pid: 456, jobPID: 123)
        XCTAssertEqual(childHealthy.state, .healthy)
        XCTAssertEqual(childHealthy.launchPID, 123)
        XCTAssertEqual(childHealthy.pid, 456)
    }

    func testWorkerExecutableRejectsUnrelatedSignedSystemProgram() {
        XCTAssertFalse(GeminiBridgeRuntime.verifiedWorkerExecutable("/usr/bin/true"))
        XCTAssertFalse(GeminiBridgeRuntime.verifiedWorkerExecutable("/tmp/PortsKiller"))
    }

    func testConfigurationSchemaContainsOnlyPublicSettings() throws {
        let config = GeminiBridgeConfiguration(
            allowedRoots: ["/example/workspace"], commandProfile: .workspace,
            agyEnabled: true
        )
        let encoded = try JSONEncoder().encode(config)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(Set(object.keys), Set(["allowed_roots", "command_profile", "agy_enabled", "oauth_redirect_uris", "capabilities"]))
        XCTAssertEqual(object["allowed_roots"] as? [String], ["/example/workspace"])
        XCTAssertEqual(object["command_profile"] as? String, "workspace")
        XCTAssertEqual(object["agy_enabled"] as? Bool, true)
        XCTAssertEqual(object["oauth_redirect_uris"] as? [String], [])
        XCTAssertEqual(object["capabilities"] as? [String: Bool], ["file_read": true, "file_write": true, "trash": true, "commands": true, "browser": true])
        let old = Data(#"{"allowed_roots":["/example/workspace"],"command_profile":"workspace","agy_enabled":true}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(GeminiBridgeConfiguration.self, from: old), config)
        XCTAssertEqual(try JSONDecoder().decode(GeminiBridgeConfiguration.self, from: encoded), config)
    }

    func testTurboCapabilitiesAndLimitsRoundTrip() throws {
        var capabilities = GeminiBridgeCapabilities.allEnabled
        capabilities.fileWrite = false
        capabilities.trash = false
        let config = GeminiBridgeConfiguration(allowedRoots: ["/example/workspace"], commandProfile: .turbo,
                                                agyEnabled: false, capabilities: capabilities,
                                                maxCommandTimeout: 600, maxOutputBytes: 1_000_000,
                                                maxFileReadBytes: 10_000_000)
        let data = try JSONEncoder().encode(config)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["command_profile"] as? String, "turbo")
        XCTAssertEqual(object["max_command_timeout"] as? Int, 600)
        XCTAssertEqual(object["max_output_bytes"] as? Int, 1_000_000)
        XCTAssertEqual(object["max_file_read_bytes"] as? Int, 10_000_000)
        XCTAssertEqual((object["capabilities"] as? [String: Bool])?["file_write"], false)
        XCTAssertEqual((object["capabilities"] as? [String: Bool])?["trash"], false)
        XCTAssertEqual(try JSONDecoder().decode(GeminiBridgeConfiguration.self, from: data), config)
    }
}
