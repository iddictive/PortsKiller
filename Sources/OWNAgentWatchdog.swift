import Foundation

/// Pure supervision policy. It owns no scheduler, process, credentials, GUI,
/// transport or provider API. An owner-authorized dispatcher must persist the
/// returned intent before submitting it and report only verified outcomes.
enum OWNAgentObservedState: String, Codable, Equatable, Sendable {
    case queued, active, awaitingApproval, blocked, stale, cancelled, done
}

struct OWNAgentTaskObservation: Codable, Equatable, Sendable {
    let taskID: String
    let revision: Int
    let assignedActorID: String?
    let claimedActorID: String?
    let state: OWNAgentObservedState
    /// The adapter observed this task/session at this time, independently of
    /// model claims. A heartbeat is not proof of progress.
    let observedAt: Double
    /// Last actually observed progress (or time queued for a new task).
    let lastProgressAt: Double?
    let verifiedObservation: Bool
}

enum OWNAgentProvider: String, Codable, Equatable, Sendable {
    case geminiAgent, dotAgent, managedCLI, scheduledAgent, other
}

enum OWNAgentWakeCapability: Codable, Equatable, Sendable {
    /// Official Email with Gemini: create a new task only. This is NOT CLI
    /// or a method for continuing an existing Gemini desktop/cloud chat.
    case geminiEmailNewTask(samePersonalGmailVerified: Bool)
    /// Owner-selected Gmail monitor in the existing Agent. A self-addressed
    /// mailbox signal is a Board poll, not evidence of chat resumption.
    case geminiInboxMonitor(ownerSenderVerified: Bool, inboxMonitorConfigured: Bool)
    /// An owner-authenticated Dotmail event can signal a board poll, not
    /// resume a paused session or bypass a pending human approval.
    case dotMailSignal(ownerSenderVerified: Bool, inboxActive: Bool)
    /// A provider-supported resume API for the exact supervised native session.
    case managedCLIResume(ownedSessionVerified: Bool)
    /// Provider schedule already exists; the watchdog cannot trigger it on demand.
    case existingProviderSchedule
    case manual
    case unsupported
}

struct OWNAgentWakeTarget: Codable, Equatable, Sendable {
    let actorID: String
    let targetID: String
    let provider: OWNAgentProvider
    let capability: OWNAgentWakeCapability
}

enum OWNAgentQuotaState: String, Codable, Equatable, Sendable {
    case available, exhausted, unknown
}

struct OWNAgentWakeGates: Codable, Equatable, Sendable {
    let ownerOptIn: Bool
    let verifiedTarget: Bool
    let sessionLocked: Bool
    let userActive: Bool
    let quota: OWNAgentQuotaState
    let policyAllows: Bool
    // Explicit automatic email authorization permits a bounded wake signal
    // when model quota is unknown, not when a provider has refused/exhausted it.
    var permitsUnknownEmailQuota: Bool = false
    var wakeQueuedImmediately: Bool = false
}

enum OWNAgentWakeRoute: String, Codable, Equatable, Sendable {
    case geminiEmailNewTask, geminiInboxMonitor, dotMailSignal, managedCLIResume
}

struct OWNAgentWakeIntent: Codable, Equatable, Sendable {
    /// Deterministic per task/revision/attempt. Persist before dispatch.
    let id: String
    let taskID: String
    let revision: Int
    let targetID: String
    let actorID: String
    let route: OWNAgentWakeRoute
    let attempt: Int
    let createdAt: Double
}

enum OWNAgentWakePhase: String, Codable, Equatable, Sendable {
    case intent, dispatching, submitted, acknowledged, confirmedFailure, refused, progressed, cancelled
}

enum OWNAgentWakeRefusal: String, Codable, Equatable, Sendable {
    case quota, policy, permission
}

enum OWNAgentWakeOutcome: Equatable, Sendable {
    /// Transport accepted submission, not evidence that the task is active.
    case submitted
    /// Verified provider acknowledgement for an actual task/session dispatch.
    case acknowledged
    /// Verified Dotmail-triggered Board poll, not merely SMTP acceptance.
    /// It does not imply task execution or progress.
    case boardPollAcknowledged
    /// Definitively not accepted by provider (eligible for bounded retry).
    case confirmedNotAccepted
    /// Explicit provider refusal; never automatically retry this revision.
    case refused(OWNAgentWakeRefusal)
}

struct OWNAgentWatchdogRecord: Codable, Equatable, Sendable {
    let intent: OWNAgentWakeIntent
    var phase: OWNAgentWakePhase
    var updatedAt: Double
    var retryNotBefore: Double?
    var refusal: OWNAgentWakeRefusal?
}

enum OWNAgentWatchdogHold: String, Codable, Equatable, Sendable {
    case invalidObservation, foreignTask, awaitingApproval, blocked, terminal
    case ownerOptInRequired, targetUnverified, userActive, locked, quotaUnavailable, policyRefused
    case currentProgress, existingSchedule, manualRequired, unsupported, incompatibleRoute
    case revisionChangedWithUnresolvedIntent, staleRevision, targetChanged
    case intentPending, dispatching, awaitingAcknowledgement, acknowledgementUncertain, alreadyAcknowledged
    case progressObserved, retryBackoff, retryLimit, cooldown, providerRefused
}

enum OWNAgentWatchdogDecision: Equatable, Sendable {
    case hold(OWNAgentWatchdogHold)
    case dispatch(OWNAgentWakeIntent)
}

enum OWNAgentWatchdog {
    static let staleAfter: Double = 10 * 60
    static let maximumObservationAge: Double = 120
    static let cooldown: Double = 60
    static let acknowledgementTimeout: Double = 120
    static let maximumAttempts = 3

    /// Single reducer per task, called only by a local serialized owner.
    /// A task revision change never clears an unresolved submission; reconcile
    /// that intent before authorizing another. Acknowledged/progressed work
    /// stays deduplicated for the same revision.
    static func evaluate(
        observation: OWNAgentTaskObservation,
        target: OWNAgentWakeTarget,
        gates: OWNAgentWakeGates,
        now: Double,
        record: inout OWNAgentWatchdogRecord?
    ) -> OWNAgentWatchdogDecision {
        guard validID(observation.taskID), validID(target.actorID), validID(target.targetID),
              observation.revision >= 0, validTime(now),
              validTime(observation.observedAt), observation.observedAt <= now,
              now - observation.observedAt <= maximumObservationAge,
              observation.verifiedObservation,
              observation.assignedActorID == target.actorID,
              observation.claimedActorID == nil || observation.claimedActorID == target.actorID else {
            if observation.assignedActorID != target.actorID
                || (observation.claimedActorID != nil && observation.claimedActorID != target.actorID) {
                return .hold(.foreignTask)
            }
            return .hold(.invalidObservation)
        }

        if let previous = record {
            guard previous.intent.taskID == observation.taskID else { return .hold(.foreignTask) }
            guard observation.revision >= previous.intent.revision else { return .hold(.staleRevision) }
            guard previous.intent.actorID == target.actorID, previous.intent.targetID == target.targetID else {
                return .hold(.targetChanged)
            }
        }

        // Cancellation/terminal are observed task truth, not an assumed
        // provider cancellation. Never dispatch even if an old intent remains.
        if observation.state == .done || observation.state == .cancelled {
            if var previous = record {
                previous.phase = .cancelled
                previous.updatedAt = now
                previous.retryNotBefore = nil
                record = previous
            }
            return .hold(.terminal)
        }

        if observation.state == .awaitingApproval { return .hold(.awaitingApproval) }
        if observation.state == .blocked { return .hold(.blocked) }

        guard let progress = observation.lastProgressAt, validTime(progress), progress <= observation.observedAt else {
            return .hold(.invalidObservation)
        }

        if var previous = record, progress > previous.intent.createdAt,
           [.intent, .dispatching, .submitted, .acknowledged, .confirmedFailure].contains(previous.phase) {
            // Verified progress is stronger evidence that the task advanced,
            // but does not manufacture provider acceptance of the wake.
            previous.phase = .progressed
            previous.updatedAt = now
            previous.retryNotBefore = nil
            record = previous
        }

        if let previous = record, observation.revision > previous.intent.revision {
            if previous.phase == .intent || previous.phase == .dispatching || previous.phase == .submitted {
                return .hold(.revisionChangedWithUnresolvedIntent)
            }
            if now - previous.updatedAt < cooldown { return .hold(.cooldown) }
            // A fresh board revision can be supervised again after cooldown.
            record = nil
        }

        if let previous = record {
            switch previous.phase {
            case .intent: return .hold(.intentPending)
            case .dispatching:
                return .hold(now - previous.updatedAt >= acknowledgementTimeout
                             ? .acknowledgementUncertain : .dispatching)
            case .submitted:
                return .hold(now - previous.updatedAt >= acknowledgementTimeout
                             ? .acknowledgementUncertain : .awaitingAcknowledgement)
            case .acknowledged: return .hold(.alreadyAcknowledged)
            case .refused: return .hold(.providerRefused)
            case .progressed: return .hold(.progressObserved)
            case .cancelled: return .hold(.terminal)
            case .confirmedFailure:
                if previous.intent.attempt >= maximumAttempts { return .hold(.retryLimit) }
                if now < (previous.retryNotBefore ?? .infinity) { return .hold(.retryBackoff) }
            }
        }

        guard gates.ownerOptIn else { return .hold(.ownerOptInRequired) }
        guard gates.verifiedTarget else { return .hold(.targetUnverified) }
        guard !gates.sessionLocked else { return .hold(.locked) }
        guard !gates.userActive else { return .hold(.userActive) }
        let emailTarget = target.provider == .geminiAgent || target.provider == .dotAgent
        guard gates.quota == .available || (gates.quota == .unknown && emailTarget && gates.permitsUnknownEmailQuota) else { return .hold(.quotaUnavailable) }
        guard gates.policyAllows else { return .hold(.policyRefused) }

        let route: OWNAgentWakeRoute
        switch target.capability {
        case .geminiEmailNewTask(let verified):
            guard target.provider == .geminiAgent, verified,
                  observation.state == .queued, observation.claimedActorID == nil else {
                return .hold(.incompatibleRoute)
            }
            route = .geminiEmailNewTask
        case .geminiInboxMonitor(let ownerSenderVerified, let inboxMonitorConfigured):
            guard target.provider == .geminiAgent, ownerSenderVerified, inboxMonitorConfigured,
                  observation.state == .queued, observation.claimedActorID == nil else {
                return .hold(.incompatibleRoute)
            }
            route = .geminiInboxMonitor
        case .dotMailSignal(let ownerSenderVerified, let inboxActive):
            guard target.provider == .dotAgent, ownerSenderVerified, inboxActive,
                  observation.state == .queued || observation.state == .stale,
                  observation.state != .queued || observation.claimedActorID == nil else {
                return .hold(.incompatibleRoute)
            }
            route = .dotMailSignal
        case .managedCLIResume(let owned):
            guard target.provider == .managedCLI, owned,
                  observation.state == .active || observation.state == .stale,
                  observation.claimedActorID == target.actorID else { return .hold(.incompatibleRoute) }
            route = .managedCLIResume
        case .existingProviderSchedule:
            return .hold(.existingSchedule)
        case .manual:
            return .hold(.manualRequired)
        case .unsupported:
            return .hold(.unsupported)
        }
        guard now - progress >= staleAfter || (gates.wakeQueuedImmediately && observation.state == .queued && observation.claimedActorID == nil) else { return .hold(.currentProgress) }
        if let previous = record, route != previous.intent.route { return .hold(.targetChanged) }

        let attempt = (record?.intent.attempt ?? 0) + 1
        // IDs are opaque bounded ASCII without the separator, not provider
        // tokens or chat content; the route is bound to the same target.
        let intent = OWNAgentWakeIntent(
            id: "\(observation.taskID):\(observation.revision):\(attempt)",
            taskID: observation.taskID, revision: observation.revision,
            targetID: target.targetID, actorID: target.actorID, route: route,
            attempt: attempt, createdAt: now
        )
        record = OWNAgentWatchdogRecord(intent: intent, phase: .intent, updatedAt: now,
                                        retryNotBefore: nil, refusal: nil)
        return .dispatch(intent)
    }

    /// Revalidate immediately before dispatch, then durably store the returned
    /// dispatching record before invoking the external adapter. A crash after
    /// this boundary is uncertain, not an invitation to submit again.
    @discardableResult
    static func beginDispatch(
        intentID: String,
        observation: OWNAgentTaskObservation,
        target: OWNAgentWakeTarget,
        gates: OWNAgentWakeGates,
        now: Double,
        record: inout OWNAgentWatchdogRecord?
    ) -> Bool {
        guard var current = record, current.intent.id == intentID,
              current.phase == .intent, now >= current.updatedAt,
              observation.lastProgressAt.map({ $0 <= current.intent.createdAt }) == true,
              observation.taskID == current.intent.taskID,
              observation.revision == current.intent.revision,
              target.targetID == current.intent.targetID,
              target.actorID == current.intent.actorID else { return false }
        var independent: OWNAgentWatchdogRecord?
        guard case .dispatch(let validated) = evaluate(
            observation: observation, target: target, gates: gates, now: now, record: &independent
        ), validated.route == current.intent.route else { return false }
        current.phase = .dispatching
        current.updatedAt = now
        record = current
        return true
    }

    /// No implicit retries or optimistic acknowledgment. An unknown outcome
    /// must remain submitted/intent-pending until explicitly reconciled. The
    /// dispatcher must support exactly-once delivery of outcomes for an intent.
    @discardableResult
    static func recordOutcome(
        intentID: String,
        outcome: OWNAgentWakeOutcome,
        now: Double,
        record: inout OWNAgentWatchdogRecord?
    ) -> Bool {
        guard var current = record, current.intent.id == intentID,
              validTime(now), now >= current.updatedAt,
              current.phase == .dispatching || current.phase == .submitted else { return false }
        switch outcome {
        case .submitted:
            guard current.phase == .dispatching else { return false }
            current.phase = .submitted
        case .acknowledged:
            guard current.intent.route != .dotMailSignal && current.intent.route != .geminiInboxMonitor else { return false }
            current.phase = .acknowledged
        case .boardPollAcknowledged:
            guard current.intent.route == .dotMailSignal || current.intent.route == .geminiInboxMonitor else { return false }
            current.phase = .acknowledged
        case .confirmedNotAccepted:
            current.phase = .confirmedFailure
            current.retryNotBefore = now + cooldown * pow(2, Double(current.intent.attempt - 1))
        case .refused(let reason):
            current.phase = .refused
            current.refusal = reason
        }
        current.updatedAt = now
        record = current
        return true
    }

    private static func validID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }
    private static func validTime(_ time: Double) -> Bool { time.isFinite && time >= 0 }
}
