import Foundation

#if canImport(PortsKiller)
@testable import PortsKiller
#endif

enum OWNAgentWatchdogContractChecks {
    private enum Failure: Error { case expectation(String) }
    private static let cli = OWNAgentWakeTarget(actorID: "actor-a", targetID: "verified-session-a",
                                                provider: .managedCLI, capability: .managedCLIResume(ownedSessionVerified: true))
    private static let gemini = OWNAgentWakeTarget(actorID: "actor-a", targetID: "verified-gemini-account",
                                                   provider: .geminiAgent, capability: .geminiEmailNewTask(samePersonalGmailVerified: true))

    private static func gates(
        owner: Bool = true, verified: Bool = true, locked: Bool = false,
        active: Bool = false, quota: OWNAgentQuotaState = .available, policy: Bool = true
    ) -> OWNAgentWakeGates {
        .init(ownerOptIn: owner, verifiedTarget: verified, sessionLocked: locked,
              userActive: active, quota: quota, policyAllows: policy)
    }

    private static func observation(
        _ now: Double, revision: Int = 1, actor: String? = "actor-a", claimant: String? = "actor-a",
        state: OWNAgentObservedState = .stale, progress: Double? = 100,
        verified: Bool = true, observedAt: Double? = nil
    ) -> OWNAgentTaskObservation {
        .init(taskID: "task-a", revision: revision, assignedActorID: actor, claimedActorID: claimant,
              state: state, observedAt: observedAt ?? now, lastProgressAt: progress, verifiedObservation: verified)
    }

    private static func expect(_ condition: Bool, _ description: String) throws {
        guard condition else { throw Failure.expectation(description) }
    }

    private static func dispatch(
        _ decision: OWNAgentWatchdogDecision, route: OWNAgentWakeRoute, attempt: Int
    ) throws -> OWNAgentWakeIntent {
        guard case .dispatch(let intent) = decision, intent.route == route, intent.attempt == attempt else {
            throw Failure.expectation("expected wake intent")
        }
        return intent
    }

    static func stalledAndDedup() throws {
        var record: OWNAgentWatchdogRecord?
        let intent = try dispatch(OWNAgentWatchdog.evaluate(
            observation: observation(1000), target: cli, gates: gates(), now: 1000, record: &record
        ), route: .managedCLIResume, attempt: 1)
        try expect(record?.phase == .intent, "intent not persisted in reducer state")
        try expect(OWNAgentWatchdog.evaluate(observation: observation(1001), target: cli, gates: gates(), now: 1001,
                                             record: &record) == .hold(.intentPending), "duplicate pending intent")
        try expect(!OWNAgentWatchdog.recordOutcome(intentID: intent.id, outcome: .submitted, now: 1001, record: &record),
                   "submitted before beginDispatch")
        try expect(!OWNAgentWatchdog.beginDispatch(intentID: intent.id, observation: observation(1001),
                                                    target: cli, gates: gates(active: true), now: 1001,
                                                    record: &record), "began despite new user activity")
        try expect(OWNAgentWatchdog.beginDispatch(intentID: intent.id, observation: observation(1002),
                                                   target: cli, gates: gates(), now: 1002, record: &record),
                   "dispatch did not begin")
        try expect(!OWNAgentWatchdog.beginDispatch(intentID: intent.id, observation: observation(1002),
                                                    target: cli, gates: gates(), now: 1002, record: &record),
                   "began second dispatch")
        try expect(OWNAgentWatchdog.recordOutcome(intentID: intent.id, outcome: .submitted, now: 1003, record: &record),
                   "submitted not recorded")
        try expect(OWNAgentWatchdog.evaluate(observation: observation(1004), target: cli, gates: gates(), now: 1004,
                                             record: &record) == .hold(.awaitingAcknowledgement), "submission treated as ack")
        try expect(OWNAgentWatchdog.evaluate(observation: observation(1200), target: cli, gates: gates(), now: 1200,
                                             record: &record) == .hold(.acknowledgementUncertain), "uncertain submission retried")
        try expect(OWNAgentWatchdog.evaluate(observation: observation(1201, revision: 2), target: cli,
                                             gates: gates(), now: 1201, record: &record)
                   == .hold(.revisionChangedWithUnresolvedIntent), "new revision dropped unresolved submission")
        try expect(OWNAgentWatchdog.recordOutcome(intentID: intent.id, outcome: .acknowledged, now: 1202, record: &record),
                   "ack not recorded")
        try expect(OWNAgentWatchdog.evaluate(observation: observation(1203), target: cli, gates: gates(), now: 1203,
                                             record: &record) == .hold(.alreadyAcknowledged), "ack retried")
        try expect(OWNAgentWatchdog.evaluate(observation: observation(1204, progress: 1204), target: cli, gates: gates(), now: 1204,
                                             record: &record) == .hold(.progressObserved), "progress did not resolve supervision")
        try expect(record?.phase == .progressed, "progress phase")
        let saved = try JSONEncoder().encode(record)
        var restored = try JSONDecoder().decode(OWNAgentWatchdogRecord?.self, from: saved)
        try expect(OWNAgentWatchdog.evaluate(observation: observation(1900, progress: 1204), target: cli, gates: gates(), now: 1900,
                                             record: &restored) == .hold(.progressObserved), "durable dedup failed")
        _ = try dispatch(OWNAgentWatchdog.evaluate(observation: observation(1900, revision: 2, progress: 1204), target: cli,
                                                   gates: gates(), now: 1900, record: &restored),
                         route: .managedCLIResume, attempt: 1)
    }

    static func backoffAndRefusal() throws {
        var record: OWNAgentWatchdogRecord?
        for (attempt, now) in [(1, 1000.0), (2, 1060.0), (3, 1180.0)] {
            let intent = try dispatch(OWNAgentWatchdog.evaluate(observation: observation(now), target: cli,
                                                               gates: gates(), now: now, record: &record),
                                      route: .managedCLIResume, attempt: attempt)
            try expect(OWNAgentWatchdog.beginDispatch(intentID: intent.id, observation: observation(now),
                                                       target: cli, gates: gates(), now: now, record: &record), "begin failed")
            try expect(OWNAgentWatchdog.recordOutcome(intentID: intent.id, outcome: .confirmedNotAccepted, now: now,
                                                      record: &record), "confirmed failure not recorded")
            let held = OWNAgentWatchdog.evaluate(observation: observation(now + 1), target: cli,
                                                gates: gates(), now: now + 1, record: &record)
            try expect(held == .hold(attempt == 3 ? .retryLimit : .retryBackoff), "missing retry window")
        }
        try expect(OWNAgentWatchdog.evaluate(observation: observation(2000), target: cli, gates: gates(), now: 2000,
                                             record: &record) == .hold(.retryLimit), "retried after limit")

        var refused: OWNAgentWatchdogRecord?
        let intent = try dispatch(OWNAgentWatchdog.evaluate(observation: observation(1000), target: cli,
                                                            gates: gates(), now: 1000, record: &refused),
                                   route: .managedCLIResume, attempt: 1)
        try expect(OWNAgentWatchdog.beginDispatch(intentID: intent.id, observation: observation(1000),
                                                   target: cli, gates: gates(), now: 1000, record: &refused), "begin failed")
        try expect(OWNAgentWatchdog.recordOutcome(intentID: intent.id, outcome: .refused(.quota), now: 1000,
                                                  record: &refused), "refusal not recorded")
        try expect(OWNAgentWatchdog.evaluate(observation: observation(2000), target: cli, gates: gates(), now: 2000,
                                             record: &refused) == .hold(.providerRefused), "retried explicit quota refusal")
    }

    static func dotMailSignal() throws {
        let now = 1000.0
        let dot = OWNAgentWakeTarget(actorID: "actor-a", targetID: "dot-inbox-fixture",
                                     provider: .dotAgent,
                                     capability: .dotMailSignal(ownerSenderVerified: true, inboxActive: true))
        let unverifiedOwner = OWNAgentWakeTarget(actorID: "actor-a", targetID: "dot-inbox-fixture",
                                                 provider: .dotAgent,
                                                 capability: .dotMailSignal(ownerSenderVerified: false, inboxActive: true))
        let inactiveInbox = OWNAgentWakeTarget(actorID: "actor-a", targetID: "dot-inbox-fixture",
                                               provider: .dotAgent,
                                               capability: .dotMailSignal(ownerSenderVerified: true, inboxActive: false))
        let foreignProvider = OWNAgentWakeTarget(actorID: "actor-a", targetID: "dot-inbox-fixture",
                                                  provider: .geminiAgent,
                                                  capability: .dotMailSignal(ownerSenderVerified: true, inboxActive: true))
        var record: OWNAgentWatchdogRecord?
        for denied in [unverifiedOwner, inactiveInbox, foreignProvider] {
            try expect(OWNAgentWatchdog.evaluate(observation: observation(now), target: denied,
                gates: gates(), now: now, record: &record) == .hold(.incompatibleRoute),
                "unverified Dotmail channel must not dispatch")
        }
        try expect(OWNAgentWatchdog.evaluate(observation: observation(now, state: .awaitingApproval),
                                             target: dot, gates: gates(), now: now, record: &record)
                   == .hold(.awaitingApproval), "Dotmail must not bypass approval")
        try expect(OWNAgentWatchdog.evaluate(observation: observation(now, actor: "foreign"),
                                             target: dot, gates: gates(), now: now, record: &record)
                   == .hold(.foreignTask), "Dotmail foreign task")
        let wake = try dispatch(OWNAgentWatchdog.evaluate(observation: observation(now), target: dot,
                                                           gates: gates(), now: now, record: &record),
                                route: .dotMailSignal, attempt: 1)
        try expect(!OWNAgentWatchdog.beginDispatch(intentID: wake.id, observation: observation(now),
                                                    target: inactiveInbox, gates: gates(), now: now, record: &record),
                   "inbox revocation before dispatch must prevent delivery")
        try expect(!OWNAgentWatchdog.beginDispatch(intentID: wake.id, observation: observation(now, revision: 2),
                                                    target: dot, gates: gates(), now: now, record: &record),
                   "changed task revision must prevent stale signal")
        try expect(OWNAgentWatchdog.beginDispatch(intentID: wake.id, observation: observation(now),
                                                   target: dot, gates: gates(), now: now, record: &record), "Dotmail begin")
        try expect(OWNAgentWatchdog.recordOutcome(intentID: wake.id, outcome: .submitted, now: now + 1, record: &record),
                   "transport submission")
        try expect(!OWNAgentWatchdog.recordOutcome(intentID: wake.id, outcome: .acknowledged, now: now + 2, record: &record),
                   "generic provider ack is not a Board poll acknowledgement")
        try expect(OWNAgentWatchdog.evaluate(observation: observation(now + 150), target: dot,
                                             gates: gates(), now: now + 150, record: &record)
                   == .hold(.acknowledgementUncertain), "unconfirmed Dotmail submission must not retry")
        try expect(OWNAgentWatchdog.recordOutcome(intentID: wake.id, outcome: .boardPollAcknowledged,
                                                  now: now + 151, record: &record), "verified Board poll acknowledgement")
        try expect(record?.phase == .acknowledged, "Board poll acknowledgement is not task progress")
        var queuedRecord: OWNAgentWatchdogRecord?
        _ = try dispatch(OWNAgentWatchdog.evaluate(observation: observation(now, claimant: nil, state: .queued),
                                                   target: dot, gates: gates(), now: now, record: &queuedRecord),
                         route: .dotMailSignal, attempt: 1)
        try expect(OWNAgentWatchdog.evaluate(observation: observation(now, state: .active), target: dot,
                                             gates: gates(), now: now, record: &record) == .hold(.alreadyAcknowledged),
                   "acknowledged revision must stay deduplicated")
    }

    static func guardrailsAndRoutes() throws {
        let now = 1000.0
        var record: OWNAgentWatchdogRecord?
        let testGates: [(OWNAgentWakeGates, OWNAgentWatchdogHold)] = [
            (gates(owner: false), .ownerOptInRequired), (gates(verified: false), .targetUnverified),
            (gates(locked: true), .locked), (gates(active: true), .userActive),
            (gates(quota: .unknown), .quotaUnavailable), (gates(quota: .exhausted), .quotaUnavailable),
            (gates(policy: false), .policyRefused)
        ]
        for (gate, reason) in testGates {
            try expect(OWNAgentWatchdog.evaluate(observation: observation(now), target: cli, gates: gate,
                                                 now: now, record: &record) == .hold(reason), "missing gate")
        }
        let cases: [(OWNAgentTaskObservation, OWNAgentWatchdogHold)] = [
            (observation(now, actor: "other"), .foreignTask), (observation(now, claimant: "other"), .foreignTask),
            (observation(now, state: .awaitingApproval), .awaitingApproval),
            (observation(now, state: .blocked), .blocked),
            (observation(now, state: .done), .terminal),
            (observation(now, state: .cancelled), .terminal),
            (observation(now, progress: 999), .currentProgress),
            (observation(now, progress: nil), .invalidObservation),
            (observation(now, verified: false), .invalidObservation),
            (observation(now, observedAt: 500), .invalidObservation)
        ]
        for (input, reason) in cases {
            try expect(OWNAgentWatchdog.evaluate(observation: input, target: cli, gates: gates(), now: now,
                                                 record: &record) == .hold(reason), "missing state guard")
        }
        try expect(record == nil, "guarded states produced intent")
        try expect(OWNAgentWatchdog.evaluate(observation: observation(now), target: gemini, gates: gates(),
                                             now: now, record: &record) == .hold(.incompatibleRoute), "email resumed existing Gemini")
        let queued = observation(now, claimant: nil, state: .queued)
        let wrongAccount = OWNAgentWakeTarget(actorID: "actor-a", targetID: "verified-gemini-account", provider: .geminiAgent,
                                              capability: .geminiEmailNewTask(samePersonalGmailVerified: false))
        try expect(OWNAgentWatchdog.evaluate(observation: queued, target: wrongAccount, gates: gates(), now: now,
                                             record: &record) == .hold(.incompatibleRoute), "unverified personal Gmail")
        for (capability, hold) in [(OWNAgentWakeCapability.existingProviderSchedule, OWNAgentWatchdogHold.existingSchedule),
                                  (.manual, .manualRequired), (.unsupported, .unsupported)] {
            let target = OWNAgentWakeTarget(actorID: "actor-a", targetID: "target", provider: .scheduledAgent,
                                            capability: capability)
            try expect(OWNAgentWatchdog.evaluate(observation: queued, target: target, gates: gates(), now: now,
                                                 record: &record) == .hold(hold), "fabricated provider wake")
        }
        let email = try dispatch(OWNAgentWatchdog.evaluate(observation: queued, target: gemini, gates: gates(), now: now,
                                                           record: &record), route: .geminiEmailNewTask, attempt: 1)
        let cancelled = observation(now + 1, claimant: nil, state: .cancelled)
        try expect(OWNAgentWatchdog.evaluate(observation: cancelled, target: gemini, gates: gates(), now: now + 1,
                                             record: &record) == .hold(.terminal), "cancelled state")
        try expect(!OWNAgentWatchdog.beginDispatch(intentID: email.id, observation: queued, target: gemini,
                                                    gates: gates(), now: now + 1, record: &record), "cancelled intent dispatched")
    }
}

#if canImport(XCTest) && canImport(PortsKiller)
import XCTest
final class OWNAgentWatchdogTests: XCTestCase {
    func testStallDedupAcknowledgementProgressAndPersistence() throws {
        try OWNAgentWatchdogContractChecks.stalledAndDedup()
    }
    func testBoundedConfirmedFailureRetryAndProviderRefusal() throws {
        try OWNAgentWatchdogContractChecks.backoffAndRefusal()
    }
    func testVerifiedOwnerDotmailOnlySignalsBoardPoll() throws {
        try OWNAgentWatchdogContractChecks.dotMailSignal()
    }
    func testOwnerAndStateGuardsAndProviderSpecificRoutes() throws {
        try OWNAgentWatchdogContractChecks.guardrailsAndRoutes()
    }
}
#endif
