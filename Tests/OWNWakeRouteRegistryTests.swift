import Foundation
import XCTest
@testable import PortsKiller

final class OWNWakeRouteRegistryTests: XCTestCase {
    private let accountA = String(repeating: "a", count: 64)
    private let accountB = String(repeating: "b", count: 64)
    private let actorA = String(repeating: "1", count: 24)
    private let actorB = String(repeating: "2", count: 24)

    private func temporaryFolder() -> URL {
        FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("OWNWakeRouteTests-\(UUID())", isDirectory: true)
    }

    private func context(_ route: OWNWakeRoute, device: UUID? = nil, board: UUID? = nil,
                         alias: String? = nil, profile: UUID? = nil, account: String? = nil,
                         membership: Set<String>? = nil, verified: Bool = true) -> OWNWakeRouteContext {
        .init(verifiedDeviceID: device ?? route.deviceID, verifiedBoardID: board ?? route.boardID,
              boardParticipantAliases: membership ?? [route.participantAlias],
              participantAlias: alias ?? route.participantAlias,
              verifiedProfileID: profile ?? route.profileID, profileProvider: route.provider,
              verifiedGmailAccountID: account ?? route.gmailAccountID,
              accountVerified: verified, profileVerified: true)
    }

    @MainActor
    func testTwoDevicesAndAccountsNeverFallbackAndConsentDoesNotSurviveRebinding() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let registry = OWNWakeRouteRegistry(configurationFolder: folder)
        var first = OWNWakeRoute(id: UUID(), deviceID: UUID(), boardID: UUID(),
                                participantAlias: actorA, profileID: UUID(),
                                provider: .gemini, gmailAccountID: accountA)
        let second = OWNWakeRoute(id: UUID(), deviceID: UUID(), boardID: UUID(),
                                 participantAlias: actorB, profileID: UUID(),
                                 provider: .dot, gmailAccountID: accountB)
        first.policy.ownerOptIn = true
        XCTAssertTrue(registry.save(first))
        XCTAssertTrue(registry.save(second))
        XCTAssertEqual(registry.resolve(context: context(first)), .hold(.ownerOptInRequired))
        XCTAssertTrue(registry.setOwnerOptIn(id: first.id, enabled: true))
        XCTAssertTrue(registry.setOwnerOptIn(id: second.id, enabled: true))
        let restored = OWNWakeRouteRegistry(configurationFolder: folder)
        XCTAssertEqual(restored.resolve(context: context(first)), .resolved(restored.routes[0]))
        XCTAssertEqual(restored.resolve(context: context(second)), .resolved(restored.routes[1]))
        XCTAssertEqual(restored.resolve(routeID: first.id, context: context(second)), .hold(.routeMismatch))
        XCTAssertEqual(restored.resolve(routeID: UUID(), context: context(first)), .hold(.routeMissing))
        XCTAssertEqual(restored.resolve(context: context(first, device: second.deviceID)), .hold(.routeMissing))
        XCTAssertEqual(restored.resolve(context: context(first, board: second.boardID)), .hold(.routeMissing))
        XCTAssertEqual(restored.resolve(context: context(first, account: accountB)), .hold(.routeMissing))
        XCTAssertEqual(restored.resolve(context: context(first, profile: second.profileID)), .hold(.routeMissing))
        XCTAssertEqual(restored.resolve(context: context(first, verified: false)), .hold(.accountUnverified))
        XCTAssertEqual(restored.resolve(context: context(first, membership: [])), .hold(.participantMissingOrRevoked))

        let duplicate = OWNWakeRoute(id: UUID(), deviceID: first.deviceID,
            boardID: first.boardID, participantAlias: first.participantAlias,
            profileID: first.profileID, provider: first.provider, gmailAccountID: first.gmailAccountID)
        XCTAssertFalse(restored.save(duplicate))
        first.gmailAccountID = accountB
        XCTAssertTrue(restored.save(first))
        XCTAssertEqual(restored.resolve(context: context(first)), .hold(.ownerOptInRequired))
        XCTAssertTrue(restored.remove(id: second.id))
        XCTAssertEqual(restored.resolve(context: context(second)), .hold(.routeMissing))
    }

    @MainActor
    func testExternalChangeAndDuplicateCorruptionFailClosed() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let registry = OWNWakeRouteRegistry(configurationFolder: folder)
        let route = OWNWakeRoute(id: UUID(), deviceID: UUID(), boardID: UUID(),
                                 participantAlias: actorA, profileID: UUID(),
                                 provider: .gemini, gmailAccountID: accountA)
        XCTAssertTrue(registry.save(route))
        XCTAssertTrue(registry.setOwnerOptIn(id: route.id, enabled: true))
        let file = folder.appendingPathComponent("wake-routes.json")
        let old = try Data(contentsOf: file)
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: old) as? [String: Any])
        let routes = try XCTUnwrap(raw["routes"] as? [[String: Any]])
        var copy = routes[0]
        copy["id"] = UUID().uuidString
        raw["routes"] = routes + [copy]
        let corrupt = try JSONSerialization.data(withJSONObject: raw)
        XCTAssertTrue(PortsKillerStorage.atomicPrivateWrite(corrupt, to: file))
        XCTAssertEqual(registry.resolve(context: context(route)), .hold(.registryUnavailable))
        XCTAssertFalse(registry.isWritable)
        let reopened = OWNWakeRouteRegistry(configurationFolder: folder)
        XCTAssertFalse(reopened.isWritable)
        XCTAssertFalse(reopened.save(route))
        XCTAssertEqual(try Data(contentsOf: file), corrupt)
    }

    @MainActor
    func testPolicyBoundsAndNoEmailAccountForPlaceholderProvider() throws {
        var policy = OWNWakeRoutePolicy()
        XCTAssertFalse(policy.allowsDispatch(now: 5_000, attemptTimes: []))
        policy.ownerOptIn = true
        XCTAssertTrue(policy.allowsDispatch(now: 5_000, attemptTimes: []))
        XCTAssertFalse(policy.allowsDispatch(now: 5_000, attemptTimes: [4_999]))
        XCTAssertTrue(policy.allowsDispatch(now: 5_000, attemptTimes: [4_700]))
        XCTAssertFalse(policy.allowsDispatch(now: 5_000, attemptTimes: [2_000, 3_000, 4_000]))
        XCTAssertTrue(policy.allowsDispatch(now: 5_000, attemptTimes: [1_400, 3_000, 4_000]))
        XCTAssertFalse(policy.allowsDispatch(now: 5_000, attemptTimes: [.nan]))
        XCTAssertFalse(policy.allowsDispatch(now: 5_000, attemptTimes: [6_000]))
        policy.cooldownSeconds = 1
        XCTAssertFalse(policy.isValid)

        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let registry = OWNWakeRouteRegistry(configurationFolder: folder)
        var route = OWNWakeRoute(id: UUID(), deviceID: UUID(), boardID: UUID(),
                                participantAlias: actorA, profileID: UUID(),
                                provider: .managedCLI, gmailAccountID: accountA)
        XCTAssertFalse(registry.save(route))
        route.gmailAccountID = nil
        XCTAssertTrue(registry.save(route))
        XCTAssertFalse(registry.setOwnerOptIn(id: route.id, enabled: true))
        XCTAssertEqual(registry.resolve(context: context(route)), .hold(.unsupportedProvider))
    }
}
