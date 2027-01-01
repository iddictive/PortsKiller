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
            recipient = provider == .dot ? "fixture-inbox@example.test" : (provider == .geminiInboxMonitor ? credential.email : "gemini@google.com")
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
                : (route.provider == .geminiInboxMonitor ? .geminiInboxMonitor(ownerSenderVerified: true, inboxMonitorConfigured: true) : .geminiEmailNewTask(samePersonalGmailVerified: true))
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

    /// Mock network and temporary storage only. Verify deterministic cadence,
    /// self-mail scope, explicit monitor receipts, and legacy digest migration.
    @MainActor
    static func monitorAndBurst() async throws -> [String] {
        let start = 3_599.0
        let id = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let policy = OWNWakeRoutePolicy(ownerOptIn: true, cooldownSeconds: 60, maxAttemptsPerHour: 15, burst: .init())
        try expect(policy.isValid && policy.allowsDispatch(now: start, attemptTimes: [], routeID: id), "burst first eligible")
        var times = [start]
        for _ in 0..<2 {
            let last = times.last!
            let next = policy.nextEligibleDispatchTime(now: last, attemptTimes: times, routeID: id)!
            try expect((20...30).contains(Int(next - last)), "burst spacing")
            try expect(policy.nextEligibleDispatchTime(now: last + 1, attemptTimes: times, routeID: id) == next, "stable cross-hour seed")
            try expect(!policy.allowsDispatch(now: next - 0.01, attemptTimes: times, routeID: id) && policy.allowsDispatch(now: next, attemptTimes: times, routeID: id), "same admission and countdown")
            times.append(next)
        }
        let rest = policy.nextEligibleDispatchTime(now: times.last!, attemptTimes: times, routeID: id)!
        try expect((120...180).contains(Int(rest - times.last!)), "third wake cooling")
        times.append(rest)
        let nextBurstGap = policy.nextEligibleDispatchTime(now: rest, attemptTimes: times, routeID: id)!
        try expect((20...30).contains(Int(nextBurstGap - rest)), "new burst after rest")
        let cap = (0..<15).map { 10_000.0 + Double($0) * 100 }
        try expect(policy.nextEligibleDispatchTime(now: cap.last!, attemptTimes: cap, routeID: id) == cap.first! + 3_600, "rolling cap 15")
        try expect(!policy.allowsDispatch(now: start, attemptTimes: [.nan], routeID: id), "invalid clock fail closed")
        var bad = policy; bad.burst?.maximumRestSeconds = 181
        try expect(!bad.isValid, "bound jitter")

        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("OWNMonitorTests-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try Fixture(folder: folder, provider: .geminiInboxMonitor)
        let mock = Mock(file: fixture.file)
        let coordinator = OWNWakeCoordinator(registry: fixture.registry, configurationFolder: fixture.folder, transport: .init(client: mock))
        try expect(coordinator.prepare(routeID: fixture.route.id, snapshot: fixture.snapshot(recipientOverride: "gemini@google.com"), now: 10_000) == .hold(.invalidBinding), "monitor refuses new-chat route")
        let pending = try proposal(coordinator.prepare(routeID: fixture.route.id, snapshot: fixture.snapshot(), now: 10_000))
        try expect(pending.intent.route == .geminiInboxMonitor && pending.recipientAddress == fixture.credential.email, "monitor exact account destination")
        guard let grant = coordinator.approve(pending, ownerConfirmedExactDispatch: true, now: 10_000) else { throw Failure.expectation("monitor grant") }
        let result = await coordinator.dispatch(approval: grant, current: { fixture.snapshot() }, credential: { _ in fixture.credential }, now: { 10_000 })
        try expect(result == .submitted && (try fixture.record(coordinator)?.phase) == .submitted, "submitted not active")
        try expect(!coordinator.recordVerifiedOutcome(proposal: pending, outcome: .acknowledged, now: 10_001), "monitor ack must be Board poll")
        try expect(coordinator.recordVerifiedOutcome(proposal: pending, outcome: .boardPollAcknowledged, now: 10_001), "verified poll ack")
        let count = await mock.state().0
        try expect(count == 1, "one mock submission")

        var changed = fixture.registry.routes[0]
        let old = OWNWakeCoordinator.automaticDigest(route: changed, sender: fixture.credential.email, recipient: fixture.recipient)
        changed.policy = policy
        let burstDigest = OWNWakeCoordinator.automaticDigest(route: changed, sender: fixture.credential.email, recipient: fixture.recipient)
        try expect(old != burstDigest && fixture.registry.save(changed), "changed pacing needs new consent")
        try expect(fixture.registry.routes[0].policy.automaticConsentDigest == nil, "no inherited automatic grant")
        try expect(fixture.registry.setAutomaticWake(id: changed.id, digest: burstDigest), "explicit burst grant")
        let reopened = OWNWakeRouteRegistry(configurationFolder: fixture.folder)
        try expect(reopened.routes[0].policy.burst == policy.burst && reopened.routes[0].policy.automaticConsentDigest == burstDigest, "persisted burst and digest")
        let oldRecord = try coordinator.persistedRecords(deviceID: changed.deviceID, boardID: changed.boardID)[pending.intent.taskID]
        try expect(oldRecord?.intent.route == .geminiInboxMonitor, "distinct monitor route persisted")
        let invalidDestination = OWNWakeProfilesModel.candidate(id: UUID(), name: "fixture", provider: .geminiInboxMonitor, sender: "fixture@gmail.com", recipient: "gemini@google.com")
        try expect(invalidDestination == nil, "monitor profile strict self-mail")
        let legacyFolder = folder.appendingPathComponent("legacy")
        let legacy = try Fixture(folder: legacyFolder)
        let legacyMock = Mock(file: legacy.file)
        let legacyCoordinator = OWNWakeCoordinator(registry: legacy.registry, configurationFolder: legacyFolder, transport: .init(client: legacyMock))
        let oldPending = try proposal(legacyCoordinator.prepare(routeID: legacy.route.id, snapshot: legacy.snapshot(), now: 10_000))
        guard let oldGrant = legacyCoordinator.approve(oldPending, ownerConfirmedExactDispatch: true, now: 10_000) else { throw Failure.expectation("legacy pending grant") }
        let oldResult = await legacyCoordinator.dispatch(approval: oldGrant, current: { legacy.snapshot() }, credential: { _ in legacy.credential }, now: { 10_000 })
        try expect(oldResult == .submitted, "old route has pending receipt")
        try expect(legacy.registry.setOwnerOptIn(id: legacy.route.id, enabled: false), "disable old route")
        var monitor = OWNWakeRoute(id: UUID(), deviceID: legacy.route.deviceID, boardID: legacy.route.boardID,
            participantAlias: legacy.route.participantAlias, profileID: UUID(), provider: .geminiInboxMonitor,
            gmailAccountID: legacy.route.gmailAccountID, policy: policy)
        try expect(legacy.registry.save(monitor), "separate migrated route")
        try expect(legacy.registry.setAutomaticWake(id: monitor.id, digest: OWNWakeCoordinator.automaticDigest(route: monitor, sender: legacy.credential.email, recipient: legacy.credential.email)), "independent monitor consent")
        monitor = legacy.registry.routes.first { $0.id == monitor.id }!
        func snapshot(_ task: String, at time: Double) -> OWNWakeVerifiedSnapshot {
            .init(routeContext: .init(verifiedDeviceID: monitor.deviceID, verifiedBoardID: monitor.boardID,
                    boardParticipantAliases: [monitor.participantAlias], participantAlias: monitor.participantAlias,
                    verifiedProfileID: monitor.profileID, profileProvider: .geminiInboxMonitor,
                    verifiedGmailAccountID: monitor.gmailAccountID, accountVerified: true, profileVerified: true),
                observation: .init(taskID: task, revision: 1, assignedActorID: monitor.participantAlias,
                    claimedActorID: nil, state: .queued, observedAt: time, lastProgressAt: time - 900, verifiedObservation: true),
                target: .init(actorID: monitor.participantAlias, targetID: monitor.id.uuidString.lowercased(),
                    provider: .geminiAgent, capability: .geminiInboxMonitor(ownerSenderVerified: true, inboxMonitorConfigured: true)),
                gates: .init(ownerOptIn: true, verifiedTarget: true, sessionLocked: false, userActive: false, quota: .available, policyAllows: true),
                senderAddress: legacy.credential.email, recipientAddress: legacy.credential.email, recipientVerified: true)
        }
        try expect(legacyCoordinator.prepare(routeID: monitor.id, snapshot: snapshot(oldPending.intent.taskID, at: 10_001), now: 10_001) == .hold(.bindingChanged), "unresolved old task may never be repurposed")
        try expect(try legacyCoordinator.nextDispatchTime(route: monitor, now: 10_001) != nil, "recent old route spend remains in actor cooldown")
        let distinctTask = String(repeating: "f", count: 32)
        let next = try proposal(legacyCoordinator.prepare(routeID: monitor.id, snapshot: snapshot(distinctTask, at: 10_040), now: 10_040))
        try expect(next.intent.taskID == distinctTask && next.intent.route == .geminiInboxMonitor, "other ready task can proceed")
        let oldEvidence = try legacyCoordinator.persistedRecords(deviceID: monitor.deviceID, boardID: monitor.boardID)[oldPending.intent.taskID]
        try expect(oldEvidence?.phase == .submitted && oldEvidence?.intent.targetID == legacy.route.id.uuidString.lowercased(), "old receipt remained intact")
        return ["deterministic-burst", "rolling-cap", "strict-monitor-scope", "real-receipt-semantics", "explicit-pacing-consent", "migration-pending-dedup"]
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
    @MainActor
    func testMonitorAndBurst() async throws {
        let checks = try await OWNWakeCoordinatorContractChecks.monitorAndBurst()
        XCTAssertEqual(checks.count, 6)
    }
}
#endif
