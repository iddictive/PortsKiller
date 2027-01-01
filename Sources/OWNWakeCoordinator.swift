import CryptoKit
import Darwin
import Foundation

/// Must come from current owner-local Board, provider and account adapters.
/// Never construct these fields from an agent's claimed status, email content,
/// cached account metadata, or a remote tool's arguments.
struct OWNWakeVerifiedSnapshot: Sendable {
    let routeContext: OWNWakeRouteContext
    let observation: OWNAgentTaskObservation
    let target: OWNAgentWakeTarget
    let gates: OWNAgentWakeGates
    let senderAddress: String
    let recipientAddress: String
    let recipientVerified: Bool
}

struct OWNWakeProposal: Equatable, Sendable {
    let routeID: UUID
    let intent: OWNAgentWakeIntent
    let senderAddress: String
    let recipientAddress: String
    fileprivate let fingerprint: String
}

/// Not persisted or accepted from remote clients; minted only after the
/// trusted local owner UI presents and confirms the exact proposal.
struct OWNWakeOwnerApproval: Equatable, Sendable {
    fileprivate let nonce: UUID
}

enum OWNWakeCoordinatorHold: Equatable, Sendable {
    case route(OWNWakeRouteHold), watchdog(OWNAgentWatchdogHold)
    case invalidBinding, bindingChanged, staleRevision, budget, unavailable
    case ownerApprovalRequired, approvalExpired, transportUnavailable
    case credentialUnavailable, uncertain, storageUnavailable
}

enum OWNWakePreparation: Equatable, Sendable {
    case proposed(OWNWakeProposal)
    case hold(OWNWakeCoordinatorHold)
}

enum OWNWakeDispatchResult: Equatable, Sendable {
    case submitted
    case refused(OWNAgentWakeRefusal)
    case hold(OWNWakeCoordinatorHold)
}

/// This coordinator is deliberately not a timer, scheduler or remote tool.
/// Even an opted-in route needs a fresh exact owner approval before dispatch.
/// Production transport is nil by default; tests inject only a mock HTTP client.
@MainActor
final class OWNWakeCoordinator {
    private struct Scope: Codable, Equatable, Sendable {
        let deviceID: UUID
        let boardID: UUID
        let taskID: String
        let routeID: UUID
        let fingerprint: String
    }

    private struct Slot: Codable, Equatable {
        let scope: Scope
        var highestRevision: Int
        var record: OWNAgentWatchdogRecord
    }

    private struct Attempt: Codable, Equatable {
        let routeID: UUID
        let intentID: String
        let time: Double
    }

    private struct Document: Codable, Equatable {
        var version = 1
        var clockFloor: Double = 0
        var slots: [Slot] = []
        var attempts: [Attempt] = []
    }

    private enum StoreFailure: Error { case unavailable, clock, capacity }

    private struct Binding {
        let route: OWNWakeRoute
        let scope: Scope
        let wire: OWNGmailWakeBinding
        let context: OWNGmailWakeContext
    }

    private struct Grant {
        let proposal: OWNWakeProposal
        let expiresAt: ContinuousClock.Instant
        let automatic: Bool
    }

    private let registry: OWNWakeRouteRegistry
    private let folder: URL
    private let transport: OWNGmailWakeTransport?
    private var grants: [UUID: Grant] = [:]
    private var dispatchingRoutes = Set<UUID>()

    private static let storageBudget = 4 * 1024 * 1024
    private static let maximumSlots = 4_096
    private static let maximumAttempts = 10_000
    private static let maximumRevision = 9_007_199_254_740_991
    private var file: URL { folder.appendingPathComponent("wake-dispatches.json") }

    init(registry: OWNWakeRouteRegistry = .shared,
         configurationFolder: URL = PortsKillerStorage.configurationDirectory,
         transport: OWNGmailWakeTransport? = nil) {
        self.registry = registry
        self.folder = configurationFolder
        self.transport = transport
    }

    /// Pure external behavior: no credential request or mail is sent.
    /// The eligible intent is stored before returning the proposal.
    func prepare(routeID: UUID, snapshot: OWNWakeVerifiedSnapshot,
                 now: Double = Date().timeIntervalSince1970) -> OWNWakePreparation {
        let binding: Binding
        switch self.binding(routeID: routeID, snapshot: snapshot) {
        case .failure(let hold): return .hold(hold)
        case .success(let value): binding = value
        }
        guard validObservation(snapshot.observation, now: now) else { return .hold(.watchdog(.invalidObservation)) }
        do {
            return try transaction(now: now) { document in
                let index = slotIndex(scope: binding.scope, document: document)
                let stored = index.map { document.slots[$0] }
                if let previous = stored {
                    guard previous.scope == binding.scope else { return .hold(.bindingChanged) }
                    guard snapshot.observation.revision >= previous.highestRevision else { return .hold(.staleRevision) }
                }
                var record = stored?.record
                let decision = OWNAgentWatchdog.evaluate(
                    observation: snapshot.observation, target: snapshot.target,
                    gates: snapshot.gates, now: now, record: &record
                )
                switch decision {
                case .hold(let reason):
                    // Preserve prior record when the watchdog clears it while
                    // evaluating an unavailable new revision. A rollback must
                    // never recreate an earlier dispatched task revision.
                    if let index, var previous = stored {
                        if reason != .invalidObservation && reason != .foreignTask && reason != .staleRevision {
                            previous.highestRevision = max(previous.highestRevision, snapshot.observation.revision)
                            if let record { previous.record = record }
                            document.slots[index] = previous
                        }
                    }
                    // An unsubmitted intent can be presented again after app
                    // restart. The exact owner grant is always new and local.
                    if reason == .intentPending, let previous = stored,
                       previous.record.phase == .intent,
                       previous.record.intent.revision == snapshot.observation.revision,
                       previous.highestRevision == snapshot.observation.revision,
                       budgetAllows(binding.route, document: document, now: now) {
                        var independent: OWNAgentWatchdogRecord? = previous.record
                        guard OWNAgentWatchdog.beginDispatch(intentID: previous.record.intent.id,
                            observation: snapshot.observation, target: snapshot.target, gates: snapshot.gates,
                            now: now, record: &independent) else { return .hold(.watchdog(reason)) }
                        return .proposed(proposal(previous.record.intent, binding: binding))
                    }
                    return .hold(.watchdog(reason))
                case .dispatch(let intent):
                    guard let record, budgetAllows(binding.route, document: document, now: now) else {
                        if let index, var previous = stored {
                            previous.highestRevision = max(previous.highestRevision, snapshot.observation.revision)
                            document.slots[index] = previous
                        }
                        return .hold(.budget)
                    }
                    guard index != nil || document.slots.count < Self.maximumSlots else { throw StoreFailure.capacity }
                    let next = Slot(scope: binding.scope,
                                    highestRevision: snapshot.observation.revision, record: record)
                    if let index { document.slots[index] = next } else { document.slots.append(next) }
                    return .proposed(proposal(intent, binding: binding))
                }
            }
        } catch { return .hold(.storageUnavailable) }
    }

    /// Called only from the owner's explicit confirmation of the displayed
    /// sender, recipient, route, actor, task and revision. Creating a grant
    /// never dispatches. The local grant is consumed on first use, expires
    /// after a minute, and cannot survive a restart.
    func approve(_ proposal: OWNWakeProposal, ownerConfirmedExactDispatch: Bool,
                 now: Double = Date().timeIntervalSince1970) -> OWNWakeOwnerApproval? {
        guard ownerConfirmedExactDispatch else { return nil }
        return mintApproval(proposal, automatic: false, now: now)
    }

    func approveAutomatic(_ proposal: OWNWakeProposal, snapshot: OWNWakeVerifiedSnapshot,
                          now: Double = Date().timeIntervalSince1970) -> OWNWakeOwnerApproval? {
        guard case .success(let binding) = binding(routeID: proposal.routeID, snapshot: snapshot),
              matches(proposal, binding: binding, snapshot: snapshot),
              binding.route.policy.automaticConsentDigest == Self.automaticDigest(route: binding.route,
                  sender: snapshot.senderAddress, recipient: snapshot.recipientAddress) else { return nil }
        return mintApproval(proposal, automatic: true, now: now)
    }

    private func mintApproval(_ proposal: OWNWakeProposal, automatic: Bool, now: Double) -> OWNWakeOwnerApproval? {
        guard transport != nil, Self.validTime(now) else { return nil }
        do {
            let approved = try transaction(now: now) { document in
                document.slots.contains {
                    $0.scope.routeID == proposal.routeID && $0.scope.fingerprint == proposal.fingerprint
                    && $0.record.intent == proposal.intent && $0.record.phase == .intent
                    && $0.highestRevision == proposal.intent.revision
                }
            }
            guard approved else { return nil }
        } catch { return nil }
        let current = ContinuousClock.now
        grants = grants.filter { $0.value.expiresAt > current }
        guard grants.count < 128 else { return nil }
        let nonce = UUID()
        grants[nonce] = Grant(proposal: proposal, expiresAt: current + .seconds(60), automatic: automatic)
        return .init(nonce: nonce)
    }

    /// Supply trusted owner-local functions. Credential access occurs only
    /// after an explicit grant; the fresh snapshot is fetched AFTER refresh,
    /// and again binding/route/gates are validated immediately before sending.
    /// No credential is persisted, logged, or returned.
    func dispatch(
        approval: OWNWakeOwnerApproval,
        current: @MainActor () async throws -> OWNWakeVerifiedSnapshot,
        credential: @MainActor (String) async throws -> OWNGmailAccessCredential,
        now: @MainActor () -> Double = { Date().timeIntervalSince1970 }
    ) async -> OWNWakeDispatchResult {
        guard let grant = grants.removeValue(forKey: approval.nonce) else { return .hold(.ownerApprovalRequired) }
        guard ContinuousClock.now < grant.expiresAt else { return .hold(.approvalExpired) }
        guard let transport else { return .hold(.transportUnavailable) }
        let proposed = grant.proposal
        guard dispatchingRoutes.insert(proposed.routeID).inserted else { return .hold(.unavailable) }
        defer { dispatchingRoutes.remove(proposed.routeID) }

        let initial: OWNWakeVerifiedSnapshot
        do { initial = try await current() } catch { return .hold(.unavailable) }
        let first: Binding
        switch binding(routeID: proposed.routeID, snapshot: initial) {
        case .failure(let hold): return .hold(hold)
        case .success(let value): first = value
        }
        guard matches(proposed, binding: first, snapshot: initial),
              !grant.automatic || first.route.policy.automaticConsentDigest == Self.automaticDigest(route: first.route, sender: initial.senderAddress, recipient: initial.recipientAddress),
              let accountID = first.route.gmailAccountID else { return .hold(.bindingChanged) }
        // Verify pending intent before even requesting a credential. A restarted
        // dispatching/unknown record is never re-authorized.
        do {
            let preflightTime = now()
            guard validObservation(initial.observation, now: preflightTime) else { return .hold(.watchdog(.invalidObservation)) }
            let blocked: OWNWakeCoordinatorHold? = try transaction(now: preflightTime) { document in
                guard let index = slotIndex(scope: first.scope, document: document) else { return .unavailable }
                let slot = document.slots[index]
                guard slot.scope == first.scope, slot.record.intent == proposed.intent
                else { return .bindingChanged }
                guard slot.highestRevision == proposed.intent.revision else { return .staleRevision }
                guard slot.record.phase == .intent else { return .uncertain }
                guard budgetAllows(first.route, document: document, now: preflightTime) else { return .budget }
                // Check the same independently validated gates and observation
                // before any credential refresh, without persisting dispatching.
                var testRecord: OWNAgentWatchdogRecord? = slot.record
                guard OWNAgentWatchdog.beginDispatch(intentID: proposed.intent.id, observation: initial.observation,
                    target: initial.target, gates: initial.gates, now: preflightTime,
                    record: &testRecord) else {
                    var empty: OWNAgentWatchdogRecord?
                    if case .hold(let reason) = OWNAgentWatchdog.evaluate(observation: initial.observation,
                        target: initial.target, gates: initial.gates, now: preflightTime, record: &empty) {
                        return .watchdog(reason)
                    }
                    return .unavailable
                }
                return nil
            }
            if let blocked { return .hold(blocked) }
        } catch { return .hold(.storageUnavailable) }
        guard !Task.isCancelled, ContinuousClock.now < grant.expiresAt else { return .hold(.approvalExpired) }
        let access: OWNGmailAccessCredential
        do { access = try await credential(accountID) }
        catch { return .hold(.credentialUnavailable) }
        guard !Task.isCancelled, ContinuousClock.now < grant.expiresAt else { return .hold(.approvalExpired) }

        let latest: OWNWakeVerifiedSnapshot
        do { latest = try await current() } catch { return .hold(.unavailable) }
        let final: Binding
        switch binding(routeID: proposed.routeID, snapshot: latest) {
        case .failure(let hold): return .hold(hold)
        case .success(let value): final = value
        }
        guard matches(proposed, binding: final, snapshot: latest),
              !grant.automatic || final.route.policy.automaticConsentDigest == Self.automaticDigest(route: final.route, sender: latest.senderAddress, recipient: latest.recipientAddress),
              final.scope == first.scope, access.accountID == accountID,
              access.email.caseInsensitiveCompare(final.wire.gmailAddress) == .orderedSame
        else { return .hold(.bindingChanged) }
        guard !Task.isCancelled, ContinuousClock.now < grant.expiresAt else { return .hold(.approvalExpired) }
        let dispatchTime = now()
        guard validObservation(latest.observation, now: dispatchTime) else { return .hold(.watchdog(.invalidObservation)) }

        let dispatchRecord: OWNAgentWatchdogRecord
        do {
            let result: OWNAgentWatchdogRecord? = try transaction(now: dispatchTime) { document in
                guard let index = slotIndex(scope: final.scope, document: document),
                      document.slots[index].scope == final.scope,
                      document.slots[index].highestRevision == proposed.intent.revision,
                      document.slots[index].record.intent == proposed.intent,
                      budgetAllows(final.route, document: document, now: dispatchTime),
                      !document.attempts.contains(where: { $0.routeID == final.route.id && $0.intentID == proposed.intent.id })
                else { return nil }
                var record: OWNAgentWatchdogRecord? = document.slots[index].record
                guard OWNAgentWatchdog.beginDispatch(intentID: proposed.intent.id,
                    observation: latest.observation, target: latest.target, gates: latest.gates,
                    now: dispatchTime, record: &record), let record else { return nil }
                guard document.attempts.count < Self.maximumAttempts else { throw StoreFailure.capacity }
                document.slots[index].record = record
                document.attempts.append(.init(routeID: final.route.id, intentID: proposed.intent.id, time: dispatchTime))
                return record
            }
            guard let result else { return .hold(.uncertain) }
            dispatchRecord = result
        } catch { return .hold(.storageUnavailable) }

        // From this point, even cancellation, a local adapter error or a lost
        // response means uncertain. The durable dispatching phase and attempt
        // debit must never be rolled back or silently retried.
        guard !Task.isCancelled else { return .hold(.uncertain) }
        let submission: OWNGmailWakeSubmission
        do {
            submission = try await transport.send(intent: proposed.intent, binding: final.wire,
                context: final.context, dispatchRecord: dispatchRecord, credential: access, now: dispatchTime)
        } catch { return .hold(.uncertain) }
        guard let outcome = submission.watchdogOutcome else { return .hold(.uncertain) }
        do {
            let stored = try transaction(now: now()) { document in
                guard let index = slotIndex(scope: final.scope, document: document),
                      document.slots[index].scope == final.scope,
                      document.slots[index].record == dispatchRecord else { return false }
                var record: OWNAgentWatchdogRecord? = document.slots[index].record
                guard OWNAgentWatchdog.recordOutcome(intentID: proposed.intent.id, outcome: outcome,
                    now: document.clockFloor, record: &record), let record else { return false }
                document.slots[index].record = record
                return true
            }
            guard stored else { return .hold(.uncertain) }
        } catch { return .hold(.uncertain) }
        switch submission {
        case .submitted: return .submitted // Gmail acceptance is not agent acknowledgement.
        case .refused(let refusal): return .refused(refusal)
        case .unknown: return .hold(.uncertain)
        }
    }

    /// Trusted provider acknowledgement only, not a claimed model message or
    /// Gmail acceptance. An explicit, independently verified receipt can
    /// reconcile pending transmission without initiating a new dispatch.
    func recordVerifiedOutcome(
        proposal: OWNWakeProposal, outcome: OWNAgentWakeOutcome,
        now: Double = Date().timeIntervalSince1970
    ) -> Bool {
        // This seam must be called by the local provider receipt adapter; no
        // external tools or generic email content may invoke it. Only verified
        // positive acknowledgements are admitted here; no speculative retries.
        guard outcome == .acknowledged || outcome == .boardPollAcknowledged else { return false }
        do {
            return try transaction(now: now) { document in
                guard let index = document.slots.firstIndex(where: {
                    $0.scope.routeID == proposal.routeID && $0.scope.fingerprint == proposal.fingerprint
                    && $0.record.intent == proposal.intent
                }) else { return false }
                var record: OWNAgentWatchdogRecord? = document.slots[index].record
                guard OWNAgentWatchdog.recordOutcome(intentID: proposal.intent.id, outcome: outcome,
                    now: now, record: &record), let record else { return false }
                document.slots[index].record = record
                return true
            }
        } catch { return false }
    }

    /// Nonsecret diagnostic read; corruption is unavailable, not empty/idle.
    func persistedRecord(deviceID: UUID, boardID: UUID, taskID: String) throws -> OWNAgentWatchdogRecord? {
        try locked { document in
            document.slots.first {
                $0.scope.deviceID == deviceID && $0.scope.boardID == boardID && $0.scope.taskID == taskID
            }?.record
        }
    }

    /// Single locked read for the queue's deduplication and route migration.
    /// Old route records remain authoritative and never get repurposed.
    func persistedRecords(deviceID: UUID, boardID: UUID) throws -> [String: OWNAgentWatchdogRecord] {
        try locked { document in
            Dictionary(uniqueKeysWithValues: document.slots.filter {
                $0.scope.deviceID == deviceID && $0.scope.boardID == boardID
            }.map { ($0.scope.taskID, $0.record) })
        }
    }

    /// Earliest time for the same verified actor/device/Board budget, including
    /// recent submissions on a replaced route. No migration resets its cap.
    func nextDispatchTime(route: OWNWakeRoute, now: Double) throws -> Double? {
        try locked { document in
            guard now >= document.clockFloor, let next = route.dispatchPolicy.nextEligibleDispatchTime(
                now: now, attemptTimes: budgetAttemptTimes(route, document: document), routeID: route.id
            ) else { throw StoreFailure.clock }
            return next > now ? next : nil
        }
    }

    private enum BindingResult {
        case success(Binding)
        case failure(OWNWakeCoordinatorHold)
    }

    private func binding(routeID: UUID, snapshot: OWNWakeVerifiedSnapshot) -> BindingResult {
        let route: OWNWakeRoute
        switch registry.resolve(routeID: routeID, context: snapshot.routeContext) {
        case .hold(let reason): return .failure(.route(reason))
        case .resolved(let resolved): route = resolved
        }
        guard route.id == routeID, let accountID = route.gmailAccountID,
              snapshot.recipientVerified,
              snapshot.target.actorID == route.participantAlias,
              snapshot.target.targetID == routeID.uuidString.lowercased(),
              snapshot.gates.ownerOptIn, snapshot.gates.verifiedTarget,
              snapshot.observation.assignedActorID == route.participantAlias,
              Self.validHex(snapshot.observation.taskID, count: 32),
              let sender = OWNWakeProfilesModel.validatedEmail(snapshot.senderAddress),
              let recipient = OWNWakeProfilesModel.validatedEmail(snapshot.recipientAddress),
              sender == snapshot.senderAddress, recipient == snapshot.recipientAddress
        else { return .failure(.invalidBinding) }

        let wakeRoute: OWNAgentWakeRoute
        switch (route.provider, snapshot.target.provider, snapshot.target.capability) {
        case (.gemini, .geminiAgent, .geminiEmailNewTask(samePersonalGmailVerified: true)):
            guard recipient == OWNGmailWakeTransport.officialGeminiRecipient,
                  ["gmail.com", "googlemail.com"].contains(sender.split(separator: "@").last?.lowercased() ?? "")
            else { return .failure(.invalidBinding) }
            wakeRoute = .geminiEmailNewTask
        case (.geminiInboxMonitor, .geminiAgent, .geminiInboxMonitor(ownerSenderVerified: true, inboxMonitorConfigured: true)):
            guard sender.caseInsensitiveCompare(recipient) == .orderedSame,
                  ["gmail.com", "googlemail.com"].contains(sender.split(separator: "@").last?.lowercased() ?? "")
            else { return .failure(.invalidBinding) }
            wakeRoute = .geminiInboxMonitor
        case (.dot, .dotAgent, .dotMailSignal(ownerSenderVerified: true, inboxActive: true)):
            guard recipient.lowercased() != sender.lowercased(),
                  recipient.lowercased() != OWNGmailWakeTransport.officialGeminiRecipient
            else { return .failure(.invalidBinding) }
            wakeRoute = .dotMailSignal
        default: return .failure(.invalidBinding)
        }
        let routeString = routeID.uuidString.lowercased()
        let device = route.deviceID.uuidString.lowercased(), board = route.boardID.uuidString.lowercased()
        // The persisted fingerprint binds approved scope and destination
        // without persisting actual addresses or OAuth credentials.
        let fingerprint = SHA256.hash(data: Data([
            routeString, device, board, route.profileID.uuidString.lowercased(),
            route.participantAlias, accountID, wakeRoute.rawValue, sender.lowercased(), recipient.lowercased()
        ].joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
        let scope = Scope(deviceID: route.deviceID, boardID: route.boardID, taskID: snapshot.observation.taskID,
                          routeID: routeID, fingerprint: fingerprint)
        let wire = OWNGmailWakeBinding(hostID: device, projectID: board, routeID: routeString,
            targetID: routeString, actorID: route.participantAlias, route: wakeRoute,
            gmailAccountID: accountID, gmailAddress: sender, recipientAddress: recipient,
            ownerOptIn: route.policy.ownerOptIn, ownerSenderVerified: true,
            recipientVerified: true, targetVerified: true)
        return .success(.init(route: route, scope: scope, wire: wire,
            context: .init(hostID: device, projectID: board, routeID: routeString,
                           targetID: routeString, actorID: route.participantAlias)))
    }

    static func automaticDigest(route: OWNWakeRoute, sender: String, recipient: String) -> String {
        var fields = [route.id.uuidString.lowercased(), route.deviceID.uuidString.lowercased(),
            route.boardID.uuidString.lowercased(), route.participantAlias, route.profileID.uuidString.lowercased(),
            route.provider.rawValue, route.gmailAccountID ?? "", sender.lowercased(), recipient.lowercased(),
            String(route.policy.cooldownSeconds), String(route.policy.maxAttemptsPerHour)]
        if let burst = route.policy.burst { fields += burst.consentFields }
        if route.provider == .geminiInboxMonitor { fields.append(OWNWakeProvider.geminiMonitorSubject) }
        return SHA256.hash(data: Data(fields.joined(separator: "\n").utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    private func proposal(_ intent: OWNAgentWakeIntent, binding: Binding) -> OWNWakeProposal {
        .init(routeID: binding.route.id, intent: intent,
              senderAddress: binding.wire.gmailAddress, recipientAddress: binding.wire.recipientAddress,
              fingerprint: binding.scope.fingerprint)
    }

    private func matches(_ proposal: OWNWakeProposal, binding: Binding, snapshot: OWNWakeVerifiedSnapshot) -> Bool {
        proposal.routeID == binding.route.id && proposal.fingerprint == binding.scope.fingerprint
            && proposal.senderAddress == binding.wire.gmailAddress
            && proposal.recipientAddress == binding.wire.recipientAddress
            && proposal.intent.taskID == snapshot.observation.taskID
            && proposal.intent.revision == snapshot.observation.revision
            && proposal.intent.actorID == snapshot.target.actorID
            && proposal.intent.targetID == snapshot.target.targetID
            && proposal.intent.route == binding.wire.route
    }

    private func validObservation(_ observation: OWNAgentTaskObservation, now: Double) -> Bool {
        Self.validTime(now) && Self.validTime(observation.observedAt)
            && observation.observedAt <= now && now - observation.observedAt <= OWNAgentWatchdog.maximumObservationAge
            && observation.verifiedObservation && (0...Self.maximumRevision).contains(observation.revision)
            && Self.validHex(observation.taskID, count: 32)
    }

    private func slotIndex(scope: Scope, document: Document) -> Int? {
        document.slots.firstIndex {
            $0.scope.deviceID == scope.deviceID && $0.scope.boardID == scope.boardID
                && $0.scope.taskID == scope.taskID
        }
    }

    private func budgetAttemptTimes(_ route: OWNWakeRoute, document: Document) -> [Double] {
        let actorRouteIDs = Set(document.slots.filter {
            $0.scope.deviceID == route.deviceID && $0.scope.boardID == route.boardID
                && $0.record.intent.actorID == route.participantAlias
        }.map(\.scope.routeID)).union([route.id])
        return document.attempts.filter { actorRouteIDs.contains($0.routeID) }.map(\.time)
    }

    private func budgetAllows(_ route: OWNWakeRoute, document: Document, now: Double) -> Bool {
        route.dispatchPolicy.allowsDispatch(now: now, attemptTimes: budgetAttemptTimes(route, document: document), routeID: route.id)
    }

    // MARK: Owner-private durable transaction

    private func transaction<T>(now: Double, _ change: (inout Document) throws -> T) throws -> T {
        try locked { loaded in
            guard Self.validTime(now), now >= loaded.clockFloor else { throw StoreFailure.clock }
            var next = loaded
            next.clockFloor = now
            // The hour cap and cooldown (at most an hour) require no older
            // timestamps. Revision high-water and latest records are retained.
            next.attempts.removeAll { now - $0.time >= 3_600 }
            let result = try change(&next)
            // Don't materialise an empty ledger merely for an unavailable route.
            if next.slots != loaded.slots || next.attempts != loaded.attempts {
                try save(next)
            }
            return result
        }
    }

    /// A private lock serializes all owner coordinator instances. Reads and
    /// durable writes are performed under the same non-blocking file lock.
    private func locked<T>(_ operation: (Document) throws -> T) throws -> T {
        guard PortsKillerStorage.ensurePrivateDirectory(folder) else { throw StoreFailure.unavailable }
        let directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard directory >= 0 else { throw StoreFailure.unavailable }
        defer { close(directory) }
        var info = stat()
        guard fstat(directory, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o777 == 0o700
        else { throw StoreFailure.unavailable }
        let fd = openat(directory, ".wake-dispatch.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw StoreFailure.unavailable }
        defer { close(fd) }
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o777 == 0o600, info.st_nlink == 1,
              flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw StoreFailure.unavailable }
        defer { flock(fd, LOCK_UN) }
        let loaded: Document
        if PortsKillerStorage.pathExists(file) {
            guard let data = PortsKillerStorage.readPrivateFile(file, maxBytes: Self.storageBudget, requirePrivateParent: true),
                  let document = Self.decode(data) else { throw StoreFailure.unavailable }
            loaded = document
        } else { loaded = Document() }
        return try operation(loaded)
    }

    private func save(_ document: Document) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(document), data.count <= Self.storageBudget,
              Self.decode(data) == document,
              PortsKillerStorage.atomicPrivateWrite(data, to: file),
              PortsKillerStorage.readPrivateFile(file, maxBytes: Self.storageBudget, requirePrivateParent: true) == data
        else { throw StoreFailure.unavailable }
    }

    private static func validHex(_ value: String, count: Int) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func validTime(_ value: Double) -> Bool { value.isFinite && value >= 0 && value <= 253_402_300_799 }

    private static func validIntentID(_ value: String) -> Bool {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, validHex(String(parts[0]), count: 32),
              let revision = Int(parts[1]), (0...maximumRevision).contains(revision),
              let attempt = Int(parts[2]), (1...OWNAgentWatchdog.maximumAttempts).contains(attempt)
        else { return false }
        return value == "\(parts[0]):\(revision):\(attempt)"
    }

    private static func decode(_ data: Data) -> Document? {
        guard data.count <= storageBudget,
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(raw.keys) == ["version", "clockFloor", "slots", "attempts"],
              let rawSlots = raw["slots"] as? [[String: Any]],
              let rawAttempts = raw["attempts"] as? [[String: Any]],
              rawAttempts.allSatisfy({ Set($0.keys) == ["routeID", "intentID", "time"] }),
              rawSlots.allSatisfy({ slot in
                  guard Set(slot.keys) == ["scope", "highestRevision", "record"],
                        let scope = slot["scope"] as? [String: Any],
                        Set(scope.keys) == ["deviceID", "boardID", "taskID", "routeID", "fingerprint"],
                        let record = slot["record"] as? [String: Any],
                        Set(record.keys).isSubset(of: ["intent", "phase", "updatedAt", "retryNotBefore", "refusal"]),
                        let intent = record["intent"] as? [String: Any],
                        Set(intent.keys) == ["id", "taskID", "revision", "targetID", "actorID", "route", "attempt", "createdAt"]
                  else { return false }
                  return true
              }),
              let document = try? JSONDecoder().decode(Document.self, from: data),
              document.version == 1, validTime(document.clockFloor),
              document.slots.count <= maximumSlots, document.attempts.count <= maximumAttempts
        else { return nil }
        var slotKeys = Set<String>()
        for slot in document.slots {
            let scope = slot.scope, record = slot.record, intent = record.intent
            guard slotKeys.insert(scope.deviceID.uuidString + ":" + scope.boardID.uuidString + ":" + scope.taskID).inserted,
                  validHex(scope.taskID, count: 32), validHex(scope.fingerprint, count: 64),
                  (0...maximumRevision).contains(slot.highestRevision),
                  intent.revision >= 0, intent.revision <= slot.highestRevision,
                  intent.taskID == scope.taskID, intent.targetID == scope.routeID.uuidString.lowercased(),
                  (validHex(intent.actorID, count: 24) || (intent.route == .dotMailSignal && intent.actorID == "owner")), intent.route != .managedCLIResume,
                  validIntentID(intent.id), intent.id == "\(intent.taskID):\(intent.revision):\(intent.attempt)",
                  (1...OWNAgentWatchdog.maximumAttempts).contains(intent.attempt),
                  validTime(intent.createdAt), validTime(record.updatedAt),
                  intent.createdAt <= record.updatedAt, record.updatedAt <= document.clockFloor,
                  record.retryNotBefore.map({ validTime($0) && $0 >= record.updatedAt }) ?? (record.phase != .confirmedFailure),
                  record.phase == .confirmedFailure || record.retryNotBefore == nil,
                  record.phase != .refused || record.refusal != nil
            else { return nil }
        }
        var seen = Set<String>()
        for attempt in document.attempts {
            guard seen.insert(attempt.routeID.uuidString + ":" + attempt.intentID).inserted,
                  validIntentID(attempt.intentID), validTime(attempt.time), attempt.time <= document.clockFloor
            else { return nil }
        }
        return document
    }
}
