import Foundation

#if canImport(PortsKiller)
@testable import PortsKiller
#endif

enum OWNWakeCoordinatorContractChecks {
    private enum Failure: Error { case expectation(String), offline }
    private actor Mock: OWNGmailWakeHTTPClient {
        let file: URL
        let offline: Bool
        private var calls = 0
        private var durableBeforeHTTP = false

        init(file: URL, offline: Bool = false) { self.file = file; self.offline = offline }

        func send(_ request: URLRequest) async throws -> OWNGmailWakeHTTPResponse {
            calls += 1
            if let bytes = try? Data(contentsOf: file),
               let root = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
               let slots = root["slots"] as? [[String: Any]],
               let attempts = root["attempts"] as? [[String: Any]],
               slots.contains(where: { ($0["record"] as? [String: Any])?["phase"] as? String == "dispatching" }),
               !attempts.isEmpty {
                durableBeforeHTTP = true
            }
            guard !offline else { throw Failure.offline }
            return .init(statusCode: 200, body: Data(#"{"id":"fixture-message"}"#.utf8))
        }
        func state() -> (Int, Bool) { (calls, durableBeforeHTTP) }
    }

    @MainActor
    private struct Fixture {
        let folder: URL
        let registry: OWNWakeRouteRegistry
        let route: OWNWakeRoute
        let credential: OWNGmailAccessCredential
        let recipient: String
        var file: URL { folder.appendingPathComponent("wake-dispatches.json") }

        init(folder: URL, provider: OWNWakeProvider = .gemini, enabled: Bool = true,
             actorCharacter: String = "a", accountCharacter: String = "b") throws {
            self.folder = folder
            registry = OWNWakeRouteRegistry(configurationFolder: folder)
            route = .init(id: UUID(), deviceID: UUID(), boardID: UUID(),
                          participantAlias: String(repeating: actorCharacter, count: 24),
                          profileID: UUID(), provider: provider,
                          gmailAccountID: String(repeating: accountCharacter, count: 64))
            credential = .init(accountID: route.gmailAccountID!, email: "fixture-sender@gmail.com", accessToken: "dummy-access-token")
            recipient = provider == .dot ? "fixture-inbox@example.test" : "gemini@google.com"
            try expect(registry.save(route), "save route")
            if enabled { try expect(registry.setOwnerOptIn(id: route.id, enabled: true), "opt-in route") }
        }

        func snapshot(task: String = String(repeating: "c", count: 32), revision: Int = 1,
                      now: Double = 10_000, progress: Double? = nil,
                      participant: Bool = true, account: Bool = true,
                      recipientOverride: String? = nil, locked: Bool = false) -> OWNWakeVerifiedSnapshot {
            let provider: OWNAgentProvider = route.provider == .dot ? .dotAgent : .geminiAgent
            let capability: OWNAgentWakeCapability = route.provider == .dot
                ? .dotMailSignal(ownerSenderVerified: true, inboxActive: true)
                : .geminiEmailNewTask(samePersonalGmailVerified: true)
            return .init(routeContext: .init(verifiedDeviceID: route.deviceID, verifiedBoardID: route.boardID,
                    boardParticipantAliases: participant ? [route.participantAlias] : [],
                    participantAlias: route.participantAlias, verifiedProfileID: route.profileID,
                    profileProvider: route.provider, verifiedGmailAccountID: route.gmailAccountID,
                    accountVerified: account, profileVerified: true),
                observation: .init(taskID: task, revision: revision, assignedActorID: route.participantAlias,
                    claimedActorID: nil, state: .queued, observedAt: now,
                    lastProgressAt: progress ?? now - 900, verifiedObservation: true),
                target: .init(actorID: route.participantAlias, targetID: route.id.uuidString.lowercased(),
                    provider: provider, capability: capability),
                gates: .init(ownerOptIn: true, verifiedTarget: true, sessionLocked: locked,
                             userActive: false, quota: .available, policyAllows: true),
                senderAddress: credential.email, recipientAddress: recipientOverride ?? recipient,
                recipientVerified: true)
        }

        func record(_ coordinator: OWNWakeCoordinator, _ task: String = String(repeating: "c", count: 32)) throws -> OWNAgentWatchdogRecord? {
            try coordinator.persistedRecord(deviceID: route.deviceID, boardID: route.boardID, taskID: task)
        }
    }

    private static func expect(_ condition: Bool, _ description: String) throws {
        guard condition else { throw Failure.expectation(description) }
    }

    @MainActor
    private static func proposal(_ result: OWNWakePreparation) throws -> OWNWakeProposal {
        guard case .proposed(let proposal) = result else { throw Failure.expectation("expected proposal: \(result)") }
        return proposal
    }

    @MainActor
    static func run() async throws -> [String] {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("OWNWakeCoordinatorTests-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let now = 10_000.0
        var checks: [String] = []

        let disabled = try Fixture(folder: base.appendingPathComponent("disabled"), enabled: false)
        let disabledHTTP = Mock(file: disabled.file)
        let disabledCoordinator = OWNWakeCoordinator(registry: disabled.registry, configurationFolder: disabled.folder,
                                                     transport: .init(client: disabledHTTP))
        try expect(disabledCoordinator.prepare(routeID: disabled.route.id, snapshot: disabled.snapshot(), now: now) ==
                   .hold(.route(.ownerOptInRequired)), "default disabled")
        let disabledCount = await disabledHTTP.state().0
        try expect(disabledCount == 0, "no default mail")
        checks.append("default-off")

        let fixture = try Fixture(folder: base.appendingPathComponent("gemini"))
        let mock = Mock(file: fixture.file)
        let coordinator = OWNWakeCoordinator(registry: fixture.registry, configurationFolder: fixture.folder,
                                             transport: .init(client: mock))
        let prepared = try proposal(coordinator.prepare(routeID: fixture.route.id, snapshot: fixture.snapshot(), now: now))
        try expect(try fixture.record(coordinator)?.phase == .intent, "intent durable before approval")
        try expect(coordinator.approve(prepared, ownerConfirmedExactDispatch: false, now: now) == nil, "explicit approval required")
        let offlineCoordinator = OWNWakeCoordinator(registry: fixture.registry, configurationFolder: fixture.folder)
        try expect(offlineCoordinator.approve(prepared, ownerConfirmedExactDispatch: true, now: now) == nil, "no transport by default")
        let before = await mock.state().0
        try expect(before == 0, "prepare cannot submit")
        checks.append("intent-before-owner-approval")

        guard let wrong = coordinator.approve(prepared, ownerConfirmedExactDispatch: true, now: now) else {
            throw Failure.expectation("owner approval")
        }
        let wrongResult = await coordinator.dispatch(approval: wrong, current: { fixture.snapshot() },
            credential: { _ in .init(accountID: String(repeating: "d", count: 64),
                                     email: fixture.credential.email, accessToken: "dummy-access-token") }, now: { now })
        try expect(wrongResult == .hold(.bindingChanged), "wrong credential rejected")
        let wrongCount = await mock.state().0
        try expect(wrongCount == 0, "wrong credential cannot submit")
        let replay = await coordinator.dispatch(approval: wrong, current: { fixture.snapshot() },
            credential: { _ in fixture.credential }, now: { now })
        try expect(replay == .hold(.ownerApprovalRequired), "consumed grant")
        checks.append("exact-account-one-shot")

        guard let grant = coordinator.approve(prepared, ownerConfirmedExactDispatch: true, now: now) else {
            throw Failure.expectation("reapproval of unsubmitted intent")
        }
        let accepted = await coordinator.dispatch(approval: grant, current: { fixture.snapshot() },
            credential: { id in try expect(id == fixture.credential.accountID, "exact credential requested"); return fixture.credential }, now: { now })
        try expect(accepted == .submitted, "Gmail acceptance")
        let sent = await mock.state()
        try expect(sent.0 == 1 && sent.1, "dispatching and attempt durable before HTTP")
        try expect(try fixture.record(coordinator)?.phase == .submitted, "submitted not acknowledged")
        let stored = try String(contentsOf: fixture.file, encoding: .utf8)
        try expect(!stored.contains(fixture.credential.email) && !stored.contains(fixture.credential.accessToken)
                   && !stored.contains(fixture.recipient), "no credentials or addresses in ledger")
        checks.append("durable-before-http-and-no-secrets")

        let restartHTTP = Mock(file: fixture.file)
        let restarted = OWNWakeCoordinator(registry: fixture.registry, configurationFolder: fixture.folder,
                                           transport: .init(client: restartHTTP))
        try expect(restarted.prepare(routeID: fixture.route.id, snapshot: fixture.snapshot(), now: now) ==
                   .hold(.watchdog(.awaitingAcknowledgement)), "restart submitted hold")
        try expect(restarted.approve(prepared, ownerConfirmedExactDispatch: true, now: now) == nil, "restart cannot approve submitted")
        let restartCount = await restartHTTP.state().0
        try expect(restartCount == 0, "no replay")
        try expect(restarted.recordVerifiedOutcome(proposal: prepared, outcome: .acknowledged, now: now + 1), "verified Gemini ack")
        try expect(try fixture.record(restarted)?.phase == .acknowledged, "ack persisted")
        checks.append("restart-dedup-and-explicit-ack")

        let earlyTask = String(repeating: "e", count: 32)
        try expect(restarted.prepare(routeID: fixture.route.id, snapshot: fixture.snapshot(task: earlyTask, now: now + 30), now: now + 30) ==
                   .hold(.budget), "cooldown across task IDs")
        let after = try proposal(restarted.prepare(routeID: fixture.route.id,
            snapshot: fixture.snapshot(task: earlyTask, now: now + 300), now: now + 300))
        try expect(after.intent.taskID == earlyTask, "cooldown expiry")
        try expect(restarted.prepare(routeID: fixture.route.id, snapshot: fixture.snapshot(task: earlyTask, now: now + 200), now: now + 200) ==
                   .hold(.storageUnavailable), "clock rollback")
        checks.append("durable-cooldown-clock-rollback")

        let uncertain = try Fixture(folder: base.appendingPathComponent("uncertain"), provider: .dot)
        let failedHTTP = Mock(file: uncertain.file, offline: true)
        let uncertainCoordinator = OWNWakeCoordinator(registry: uncertain.registry, configurationFolder: uncertain.folder,
                                                      transport: .init(client: failedHTTP))
        let dot = try proposal(uncertainCoordinator.prepare(routeID: uncertain.route.id, snapshot: uncertain.snapshot(), now: now))
        guard let dotGrant = uncertainCoordinator.approve(dot, ownerConfirmedExactDispatch: true, now: now) else {
            throw Failure.expectation("dot approval")
        }
        let failure = await uncertainCoordinator.dispatch(approval: dotGrant, current: { uncertain.snapshot() },
            credential: { _ in uncertain.credential }, now: { now })
        try expect(failure == .hold(.uncertain), "lost response uncertain")
        try expect(try uncertain.record(uncertainCoordinator)?.phase == .dispatching, "dispatching phase retained")
        let failed = await failedHTTP.state()
        try expect(failed.0 == 1 && failed.1, "unknown attempt debited")
        let afterCrash = OWNWakeCoordinator(registry: uncertain.registry, configurationFolder: uncertain.folder,
                                            transport: .init(client: Mock(file: uncertain.file)))
        try expect(afterCrash.prepare(routeID: uncertain.route.id, snapshot: uncertain.snapshot(now: now + 200), now: now + 200) ==
                   .hold(.watchdog(.acknowledgementUncertain)), "uncertain restart")
        try expect(afterCrash.approve(dot, ownerConfirmedExactDispatch: true, now: now + 200) == nil, "no uncertain replay")
        // A new revision without observed progress still must not create a second wake.
        try expect(afterCrash.prepare(routeID: uncertain.route.id,
            snapshot: uncertain.snapshot(revision: 2, now: now + 200, progress: now - 900), now: now + 200) ==
                   .hold(.watchdog(.revisionChangedWithUnresolvedIntent)), "new revision blocked")
        try expect(!afterCrash.recordVerifiedOutcome(proposal: dot, outcome: .acknowledged, now: now + 200), "generic Dot acknowledgement invalid")
        try expect(afterCrash.recordVerifiedOutcome(proposal: dot, outcome: .boardPollAcknowledged, now: now + 200), "verified Dot Board poll")
        try expect(try uncertain.record(afterCrash)?.phase == .acknowledged, "Dot poll ack stored")
        checks.append("unknown-and-provider-specific-ack")

        let revoked = try Fixture(folder: base.appendingPathComponent("revoked"), provider: .dot)
        let revokedHTTP = Mock(file: revoked.file)
        let revokedCoordinator = OWNWakeCoordinator(registry: revoked.registry, configurationFolder: revoked.folder,
                                                     transport: .init(client: revokedHTTP))
        let changed = try proposal(revokedCoordinator.prepare(routeID: revoked.route.id, snapshot: revoked.snapshot(), now: now))
        guard let changedApproval = revokedCoordinator.approve(changed, ownerConfirmedExactDispatch: true, now: now) else {
            throw Failure.expectation("changed grant")
        }
        var snapshots = 0
        let changedResult = await revokedCoordinator.dispatch(approval: changedApproval, current: {
            snapshots += 1
            return revoked.snapshot(participant: snapshots == 1)
        }, credential: { _ in revoked.credential }, now: { now })
        try expect(changedResult == .hold(.route(.participantMissingOrRevoked)), "membership revoked after refresh")
        guard let changedAgain = revokedCoordinator.approve(changed, ownerConfirmedExactDispatch: true, now: now) else {
            throw Failure.expectation("second changed grant")
        }
        let destination = await revokedCoordinator.dispatch(approval: changedAgain,
            current: { revoked.snapshot(recipientOverride: "not-selected@example.test") },
            credential: { _ in revoked.credential }, now: { now })
        try expect(destination == .hold(.bindingChanged), "recipient change rejected")
        let revokedCount = await revokedHTTP.state().0
        try expect(revokedCount == 0, "revoked or changed route cannot send")
        checks.append("revalidated-membership-and-destination")

        let cap = try Fixture(folder: base.appendingPathComponent("cap"))
        var cappedRoute = cap.registry.routes[0]
        cappedRoute.policy.cooldownSeconds = 60
        cappedRoute.policy.maxAttemptsPerHour = 1
        try expect(cap.registry.save(cappedRoute), "set hourly cap")
        let capMock = Mock(file: cap.file)
        let capCoordinator = OWNWakeCoordinator(registry: cap.registry, configurationFolder: cap.folder, transport: .init(client: capMock))
        let capProposal = try proposal(capCoordinator.prepare(routeID: cap.route.id, snapshot: cap.snapshot(), now: now))
        guard let capGrant = capCoordinator.approve(capProposal, ownerConfirmedExactDispatch: true, now: now) else {
            throw Failure.expectation("cap grant")
        }
        try expect(await capCoordinator.dispatch(approval: capGrant, current: { cap.snapshot() },
            credential: { _ in cap.credential }, now: { now }) == .submitted, "cap first submission")
        let capRestart = OWNWakeCoordinator(registry: cap.registry, configurationFolder: cap.folder, transport: .init(client: Mock(file: cap.file)))
        try expect(capRestart.prepare(routeID: cap.route.id, snapshot: cap.snapshot(task: earlyTask, now: now + 120), now: now + 120) ==
                   .hold(.budget), "persisted hourly cap")
        _ = try proposal(capRestart.prepare(routeID: cap.route.id,
            snapshot: cap.snapshot(task: earlyTask, now: now + 3600), now: now + 3600))
        try expect(PortsKillerStorage.atomicPrivateWrite(Data("{}".utf8), to: cap.file), "corrupt synthetic ledger")
        try expect(capRestart.prepare(routeID: cap.route.id, snapshot: cap.snapshot(now: now + 3600), now: now + 3600) ==
                   .hold(.storageUnavailable), "malformed persisted ledger fail closed")
        checks.append("hour-cap-and-corruption")

        let concurrent = try Fixture(folder: base.appendingPathComponent("concurrent"))
        let httpA = Mock(file: concurrent.file), httpB = Mock(file: concurrent.file)
        let coordinatorA = OWNWakeCoordinator(registry: concurrent.registry, configurationFolder: concurrent.folder,
                                               transport: .init(client: httpA))
        let coordinatorB = OWNWakeCoordinator(registry: concurrent.registry, configurationFolder: concurrent.folder,
                                               transport: .init(client: httpB))
        let once = try proposal(coordinatorA.prepare(routeID: concurrent.route.id, snapshot: concurrent.snapshot(), now: now))
        guard let grantA = coordinatorA.approve(once, ownerConfirmedExactDispatch: true, now: now),
              let grantB = coordinatorB.approve(once, ownerConfirmedExactDispatch: true, now: now) else {
            throw Failure.expectation("concurrent grants")
        }
        async let resultA = coordinatorA.dispatch(approval: grantA, current: { concurrent.snapshot() },
            credential: { _ in concurrent.credential }, now: { now })
        async let resultB = coordinatorB.dispatch(approval: grantB, current: { concurrent.snapshot() },
            credential: { _ in concurrent.credential }, now: { now })
        let results = await [resultA, resultB]
        let requestsA = await httpA.state().0, requestsB = await httpB.state().0
        try expect(results.filter { $0 == .submitted }.count == 1 && requestsA + requestsB == 1,
                   "two coordinators cannot duplicate exact dispatch")
        checks.append("concurrent-coordinator-dedup")

        return checks
    }
}

#if canImport(XCTest)
import XCTest

final class OWNWakeCoordinatorTests: XCTestCase {
    @MainActor
    func testDurableOwnerAuthorizedWakeCoordinator() async throws {
        let checks = try await OWNWakeCoordinatorContractChecks.run()
        XCTAssertEqual(checks.count, 10)
    }
}
#endif
