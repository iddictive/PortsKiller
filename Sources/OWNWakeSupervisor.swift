import Combine
import Foundation

/// A single owner-local queue consumer. No chat UI, arbitrary recipient or
/// autonomous permission changes. The Board remains the authority for claims.
@MainActor
final class OWNWakeSupervisor: ObservableObject {
    static let shared = OWNWakeSupervisor()
    @Published private(set) var status: [OWNWakeProvider: String] = [:]
    @Published private(set) var enabled = false
    @Published private(set) var lastCheck: Date?
    @Published private(set) var verificationNotice: String?
    static let pollInterval = 20
    static func fastPolicy(for provider: OWNWakeProvider) -> OWNWakeRoutePolicy {
        // The existing Agent monitor is a signal, while Email with Gemini
        // creates a new task. Do not turn the latter into burst automation.
        if provider == .geminiInboxMonitor {
            return .init(ownerOptIn: true, cooldownSeconds: 60, maxAttemptsPerHour: 15, burst: .init())
        }
        // Dotmail event adapter is capped at two runs/hour; one run drains its queue.
        return .init(ownerOptIn: true, cooldownSeconds: 60, maxAttemptsPerHour: provider == .dot ? 2 : 12)
    }
    private let board = OWNTaskBoardModel()
    private let registry = OWNWakeRouteRegistry.shared
    private let profiles = OWNWakeProfilesModel.shared
    private let gmail = OWNGmailAuthorizationModel.shared
    private let coordinator = OWNWakeCoordinator(transport: OWNGmailWakeTransport())
    private var ticking = false
    private var configuring = false
    private var credentialRetryAfter: [UUID: Double] = [:]

    /// Owner-local heartbeat is a bounded, closed vocabulary, independent of
    /// UI strings (which may contain task titles). No route IDs, account data,
    /// Board content or credentials are ever serialized here.
    private enum HeartbeatReason: String, Codable, Sendable {
        case notConfigured, paused, configured, serviceUnavailable, configuring, checkingBoard
        case boardUnavailable, clientDisconnected, actorBusy, routeChanged, ledgerUnavailable
        case noAvailableTasks, priorRouteIntent, staleRevision, awaitingClaim, claimTimeout
        case wakeStopped, retryCooldown, retryLimit, pacingCooldown, credentialCheck, credentialUnavailable
        case assignmentConflict, assignmentChanged, missingConsent, dispatching, submitted
        case providerRefusedQuota, providerRefusedPolicy, providerRefusedPermission, providerRefused
        case uncertain, progressObserved, routeUnavailable, eligibilityHold

        var phase: String {
            switch self {
            case .notConfigured, .paused: "disabled"
            case .serviceUnavailable, .boardUnavailable, .clientDisconnected, .routeChanged, .ledgerUnavailable,
                 .credentialUnavailable, .missingConsent, .routeUnavailable: "blocked"
            case .configuring, .checkingBoard: "checking"
            case .credentialCheck: "credentialCheck"
            case .dispatching: "dispatching"
            case .actorBusy, .progressObserved: "active"
            case .pacingCooldown, .retryCooldown: "cooldown"
            case .submitted, .awaitingClaim: "awaitingClaim"
            case .providerRefused, .providerRefusedQuota, .providerRefusedPolicy, .providerRefusedPermission: "refused"
            case .priorRouteIntent, .claimTimeout, .wakeStopped, .retryLimit, .staleRevision, .uncertain: "held"
            case .configured, .noAvailableTasks, .assignmentConflict, .assignmentChanged, .eligibilityHold: "waiting"
            }
        }
    }
    private struct ProviderHeartbeat: Encodable, Equatable {
        let provider: OWNWakeProvider
        let configured: Bool
        let enabled: Bool
        let phase: String
        let reason: HeartbeatReason
        let credentialFailure: OWNGmailCredentialDiagnostic?
    }
    private struct HeartbeatState: Encodable, Equatable {
        let enabled: Bool
        let serviceRunning: Bool
        let providers: [ProviderHeartbeat]
    }
    private struct HeartbeatDocument: Encodable {
        let version = 2
        let checkedAt: Date
        let enabled: Bool
        let serviceRunning: Bool
        let providers: [ProviderHeartbeat]
    }
    private static let heartbeatProviders: [OWNWakeProvider] = [.gemini, .geminiInboxMonitor, .dot]
    private var heartbeatReasons: [OWNWakeProvider: HeartbeatReason] = [:]
    private var credentialFailures: [OWNWakeProvider: OWNGmailCredentialDiagnostic] = [:]
    private var lastHeartbeatState: HeartbeatState?
    private var lastHeartbeatAttempt: ContinuousClock.Instant?

    private func setStatus(_ provider: OWNWakeProvider, reason: HeartbeatReason, _ text: String) {
        status[provider] = text
        heartbeatReasons[provider] = reason
    }

    private func publishHeartbeat(serviceRunning: Bool, checkedAt: Date = Date()) {
        let providers = Self.heartbeatProviders.map { provider -> ProviderHeartbeat in
            let configured = registry.routes.contains { $0.provider == provider }
            let active = registry.routes.contains { $0.provider == provider && $0.policy.ownerOptIn && $0.policy.automaticConsentDigest != nil }
            let previous = heartbeatReasons[provider]
            let reason: HeartbeatReason
            if !configured { reason = .notConfigured }
            else if !active {
                switch previous {
                case .providerRefusedQuota, .providerRefusedPolicy, .providerRefusedPermission, .providerRefused: reason = previous ?? .paused
                default: reason = .paused
                }
            } else if !serviceRunning { reason = .serviceUnavailable }
            else if configuring { reason = .configuring }
            else { reason = previous == .serviceUnavailable ? .checkingBoard : (previous ?? .checkingBoard) }
            return .init(provider: provider, configured: configured, enabled: active, phase: reason.phase, reason: reason,
                         credentialFailure: reason == .credentialUnavailable ? credentialFailures[provider] : nil)
        }
        let state = HeartbeatState(enabled: enabled, serviceRunning: serviceRunning, providers: providers)
        let now = ContinuousClock.now
        let meaningful = lastHeartbeatState != state
        // Unchanged snapshots refresh at most once per minute. If storage is
        // unavailable, do not hammer the disk or change owner permissions.
        guard meaningful || lastHeartbeatAttempt.map({ $0.duration(to: now) >= .seconds(60) }) != false else { return }
        lastHeartbeatAttempt = now
        lastHeartbeatState = state
        let folder = PortsKillerStorage.configurationDirectory
        let file = folder.appendingPathComponent("wake-status.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let document = HeartbeatDocument(checkedAt: checkedAt, enabled: state.enabled, serviceRunning: state.serviceRunning, providers: state.providers)
        if let data = try? encoder.encode(document), data.count <= 4_096,
           PortsKillerStorage.ensurePrivateDirectory(folder) {
            _ = PortsKillerStorage.atomicPrivateWrite(data, to: file)
        }
    }

    func refreshEnabled() { enabled = registry.routes.contains { $0.policy.automaticConsentDigest != nil } }

    /// Explicit owner action. Dot uses the owner queue (the actual Dotmail
    /// automation polls this Board as local owner), not the unrelated ChatGPT
    /// OAuth registration. Gemini is bound to its exact invited participant.
    func enableDefaults(geminiAlias: String, serviceRunning: Bool, faster: Bool = false) async -> Bool {
        guard !ticking, !configuring, serviceRunning else { return false }
        configuring = true; defer { configuring = false; refreshEnabled() }
        await board.refresh(serviceRunning: true)
        guard board.isOnline, let b = board.board, b.enabled, let identity = board.identity,
              b.clientAliases.contains(geminiAlias), board.clients.contains(where: { $0.alias == geminiAlias }) else { return false }
        let monitorAlreadyConfigured = registry.routes.contains {
            $0.provider == .geminiInboxMonitor && $0.deviceID == identity.deviceID && $0.boardID == identity.boardID
                && $0.participantAlias == geminiAlias
        }
        let geminiProvider: OWNWakeProvider = monitorAlreadyConfigured ? .geminiInboxMonitor : .gemini
        var bindings: [(OWNWakeProfile, OWNGmailAccount, String)] = []
        for provider in [geminiProvider, .dot] {
            let candidates = profiles.profiles.filter { $0.provider == provider }
            guard candidates.count == 1, let profile = candidates.first,
                  let sender = profile.sender, let recipient = profile.recipient,
                  let account = gmail.accounts.first(where: { $0.email.caseInsensitiveCompare(sender) == .orderedSame }),
                  provider != .gemini || recipient == OWNWakeProvider.geminiRecipient,
                  provider != .geminiInboxMonitor || recipient.caseInsensitiveCompare(sender) == .orderedSame else { return false }
            bindings.append((profile, account, provider.isGemini ? geminiAlias : "owner"))
        }
        // A configured monitor replaces (never silently falls back to) the
        // legacy new-task route. Disable its exact actor/Board scope first.
        if monitorAlreadyConfigured && !disableLegacyGemini(identity: identity, alias: geminiAlias) { return false }
        // Save configured intent independently of current Keychain readiness.
        // Automatic dispatch still requires a freshly verified credential
        // BEFORE assigning a task or submitting any email. No background UI.
        for (profile, account, actor) in bindings {
            guard let sender = profile.sender, let recipient = profile.recipient else { return false }
            let existing = registry.routes.first { $0.deviceID == identity.deviceID && $0.boardID == identity.boardID && $0.participantAlias == actor && $0.profileID == profile.id && $0.gmailAccountID == account.id }
            var route = existing ?? OWNWakeRoute(id: UUID(), deviceID: identity.deviceID, boardID: identity.boardID,
                participantAlias: actor, profileID: profile.id, provider: profile.provider, gmailAccountID: account.id,
                policy: .init(ownerOptIn: false, cooldownSeconds: 300, maxAttemptsPerHour: 2))
            if faster {
                route.policy = Self.fastPolicy(for: route.provider)
            }
            if (existing == nil || faster) && !registry.save(route) { return false }
            let digest = OWNWakeCoordinator.automaticDigest(route: route, sender: sender, recipient: recipient)
            guard registry.setAutomaticWake(id: route.id, digest: digest) else { return false }
            setStatus(route.provider, reason: .configured, "Enabled · credential checked before dispatch")
        }
        return true
    }

    /// Owner explicitly confirms a configured monitor with the exact filter
    /// from:me to:me subject:"[OWN-AGENT-WAKE]" in their existing Gemini Agent.
    /// The old new-task route is disabled, not edited or reused. Independent
    /// profile/route IDs and consent preserve historic pending outcomes.
    func enableGeminiInboxMonitor(geminiAlias: String, serviceRunning: Bool, faster: Bool = true) async -> Bool {
        guard !ticking, !configuring, serviceRunning else { return false }
        configuring = true; defer { configuring = false; refreshEnabled() }
        await board.refresh(serviceRunning: true)
        guard board.isOnline, let b = board.board, b.enabled, let identity = board.identity,
              b.clientAliases.contains(geminiAlias), board.clients.contains(where: { $0.alias == geminiAlias }) else { return false }

        let scoped = registry.routes.filter { $0.deviceID == identity.deviceID && $0.boardID == identity.boardID && $0.participantAlias == geminiAlias }
        let oldRoutes = scoped.filter { $0.provider == .gemini }
        let monitors = scoped.filter { $0.provider == .geminiInboxMonitor }
        guard oldRoutes.count <= 1, monitors.count <= 1,
              let basis = monitors.first ?? oldRoutes.first,
              let accountID = basis.gmailAccountID, let account = gmail.accounts.first(where: { $0.id == accountID }),
              let source = profiles.profiles.first(where: { $0.id == basis.profileID && $0.provider == basis.provider }),
              let sender = source.sender, sender.caseInsensitiveCompare(account.email) == .orderedSame,
              sender.lowercased().hasSuffix("@gmail.com") else { return false }
        if let old = oldRoutes.first, old.gmailAccountID != accountID { return false }

        let candidates = profiles.profiles.filter { $0.provider == .geminiInboxMonitor && $0.sender == sender && $0.recipient == sender }
        guard candidates.count <= 1 else { return false }
        if candidates.isEmpty {
            guard profiles.save(name: "Gemini Gmail monitor", provider: .geminiInboxMonitor, sender: sender, recipient: sender) else { return false }
        }
        guard let profile = profiles.profiles.first(where: { $0.provider == .geminiInboxMonitor && $0.sender == sender && $0.recipient == sender }),
              monitors.first.map({ $0.profileID == profile.id && $0.gmailAccountID == accountID }) ?? true else { return false }
        // Configuration metadata may survive a partial failure, but no old
        // wake can be submitted after this explicit disable succeeds.
        guard disableLegacyGemini(identity: identity, alias: geminiAlias) else { return false }
        var route = monitors.first ?? OWNWakeRoute(id: UUID(), deviceID: identity.deviceID, boardID: identity.boardID,
            participantAlias: geminiAlias, profileID: profile.id, provider: .geminiInboxMonitor, gmailAccountID: accountID,
            policy: .init(ownerOptIn: false, cooldownSeconds: 300, maxAttemptsPerHour: 2))
        if faster { route.policy = Self.fastPolicy(for: .geminiInboxMonitor) }
        if (monitors.isEmpty || faster) && !registry.save(route) { return false }
        guard registry.setAutomaticWake(id: route.id, digest: OWNWakeCoordinator.automaticDigest(route: route, sender: sender, recipient: sender)) else { return false }
        setStatus(.gemini, reason: .paused, "Disabled · replaced by Gmail monitor")
        setStatus(.geminiInboxMonitor, reason: .configured, "Monitor configured · awaiting Board receipt")
        return true
    }

    private func disableLegacyGemini(identity: OWNTaskBoardIdentity, alias: String) -> Bool {
        for route in registry.routes where route.provider == .gemini && route.deviceID == identity.deviceID
            && route.boardID == identity.boardID && route.participantAlias == alias && route.policy.ownerOptIn {
            guard registry.setOwnerOptIn(id: route.id, enabled: false) else { return false }
        }
        return true
    }

    /// User explicitly chooses this action; the system may request access
    /// to an existing Keychain item after application signing changes.
    func verifyAccess() async -> Bool {
        guard !ticking, !configuring else {
            verificationNotice = "Another wake check is running. Try again when idle."
            return false
        }
        verificationNotice = nil
        configuring = true; defer { configuring = false }
        // Two routes using the same account share a single owner-initiated
        // verification, not two independent prompts or a background retry.
        let ids = Set(registry.routes.filter { $0.policy.automaticConsentDigest != nil }.compactMap(\.gmailAccountID))
        guard !ids.isEmpty else { verificationNotice = "No enabled Gmail wake account."; return false }
        for id in ids {
            var diagnostic: OWNGmailCredentialDiagnostic?
            do {
                _ = try await gmail.credential(accountID: id, allowInteraction: true, onFailure: { diagnostic = $0 })
                for route in registry.routes where route.policy.automaticConsentDigest != nil && route.gmailAccountID == id {
                    credentialFailures.removeValue(forKey: route.provider)
                }
            } catch {
                let detail = diagnostic ?? .classify(error, stage: .admission)
                verificationNotice = Self.verificationGuidance(detail.reason)
                for route in registry.routes where route.policy.automaticConsentDigest != nil && route.gmailAccountID == id {
                    credentialFailures[route.provider] = detail
                    setStatus(route.provider, reason: .credentialUnavailable, Self.credentialStatus(detail.reason))
                }
                return false
            }
        }
        credentialRetryAfter.removeAll()
        for route in registry.routes where route.policy.automaticConsentDigest != nil { setStatus(route.provider, reason: .configured, "Gmail verified · waiting for task") }
        return true
    }

    private static func credentialStatus(_ reason: OWNGmailCredentialDiagnostic.Reason) -> String {
        switch reason {
        case .keychainInteractionNotAllowed, .keychainInteractionRequired, .keychainDarkWake, .keychainAuthenticationFailed, .keychainAccessDenied:
            "Keychain access denied · Verify Gmail"
        case .keychainUserCancelled: "Keychain authorization cancelled"
        case .missingClientItem, .invalidClientItem, .notConfigured: "OAuth client unavailable · Google setup"
        case .missingRefreshItem, .invalidRefreshItem, .googleInvalidGrant: "Google authorization unavailable · reconnect"
        case .googleRateLimited: "Google rate limit · waiting"
        case .googleNetwork, .googleServiceUnavailable: "Google unavailable · waiting"
        default: "Gmail verification failed · check access"
        }
    }

    private static func verificationGuidance(_ reason: OWNGmailCredentialDiagnostic.Reason) -> String {
        switch reason {
        case .keychainInteractionNotAllowed, .keychainInteractionRequired, .keychainDarkWake, .keychainAuthenticationFailed, .keychainAccessDenied:
            "If macOS prompts, allow access for OWN. If no prompt appears or access is still denied, reconnect in Google setup."
        case .keychainUserCancelled: "Keychain request cancelled. Verify again only when ready."
        case .missingClientItem, .invalidClientItem, .notConfigured: "Check the existing Desktop OAuth client in Google setup."
        case .missingRefreshItem, .invalidRefreshItem, .googleInvalidGrant: "Reconnect the same Google account in Google setup."
        case .googleRateLimited: "Google rate-limited the request. Wait before verifying again."
        case .googleNetwork, .googleServiceUnavailable: "Google could not be reached. Try again later."
        default: "Gmail verification failed. Check Google setup; the saved routes and account are unchanged."
        }
    }

    func pause() {
        for route in registry.routes where route.policy.automaticConsentDigest != nil { _ = registry.setOwnerOptIn(id: route.id, enabled: false) }
        refreshEnabled()
        for provider in [OWNWakeProvider.gemini, .geminiInboxMonitor, .dot] { setStatus(provider, reason: .paused, "Paused") }
    }

    func tick(serviceRunning: Bool) async {
        refreshEnabled()
        // Heartbeat is independent of dispatch eligibility and runs while the
        // service is offline or routes are paused. Publish the first poll
        // before any await, so a hung refresh has a bounded, stale marker.
        if lastHeartbeatState?.serviceRunning != serviceRunning { publishHeartbeat(serviceRunning: serviceRunning) }
        defer {
            lastCheck = Date()
            refreshEnabled()
            publishHeartbeat(serviceRunning: serviceRunning, checkedAt: lastCheck ?? Date())
        }
        guard enabled, !configuring, !ticking else { return }
        guard serviceRunning else { for route in registry.routes where route.policy.automaticConsentDigest != nil { setStatus(route.provider, reason: .serviceUnavailable, "Waiting for verified Board") }; return }
        ticking = true; defer { ticking = false }
        await board.refresh(serviceRunning: true)
        for route in registry.routes where route.policy.ownerOptIn && route.policy.automaticConsentDigest != nil {
            await consume(route)
        }
    }

    private func consume(_ route: OWNWakeRoute) async {
        guard board.isOnline, board.board?.enabled == true, let current = board.board, let identity = board.identity,
              identity.deviceID == route.deviceID, identity.boardID == route.boardID else { setStatus(route.provider, reason: .boardUnavailable, "Board unavailable"); return }
        let actor = route.participantAlias
        guard actor == "owner" && route.provider == .dot || current.clientAliases.contains(actor) && board.clients.contains(where: { $0.alias == actor }) else { setStatus(route.provider, reason: .clientDisconnected, "Client disconnected"); return }
        guard let activity = board.activity else { setStatus(route.provider, reason: .eligibilityHold, "Agent activity unavailable · no wake"); return }
        guard !current.tasks.contains(where: { $0.claimedBy == actor && $0.status == .claimed && ($0.leaseUntil ?? 0) > Date().timeIntervalSince1970 }),
              !activity.active.contains(where: { $0.clientID == actor }) else { setStatus(route.provider, reason: .actorBusy, "Agent working · no wake"); return }
        guard let profile = profiles.profiles.first(where: { $0.id == route.profileID && $0.provider == route.provider }),
              let sender = profile.sender, let recipient = profile.recipient,
              let accountID = route.gmailAccountID,
              gmail.accounts.contains(where: { $0.id == accountID && $0.email.caseInsensitiveCompare(sender) == .orderedSame }),
              route.policy.automaticConsentDigest == OWNWakeCoordinator.automaticDigest(route: route, sender: sender, recipient: recipient) else { setStatus(route.provider, reason: .routeChanged, "Route changed · re-enable"); return }
        // One actor's active lease still blocks new work. Pending/uncertain
        // records never get resent or repurposed across transport changes;
        // another distinct ready task may proceed within the same wake budget.
        let now = Date().timeIntervalSince1970
        let records: [String: OWNAgentWatchdogRecord]
        do { records = try coordinator.persistedRecords(deviceID: route.deviceID, boardID: route.boardID) }
        catch { setStatus(route.provider, reason: .ledgerUnavailable, "Dispatch ledger unavailable"); return }
        let ready = Self.eligibleTasks(tasks: current.tasks, actor: actor)
        let candidate = ready.first { Self.wakeHold(for: $0, record: records[$0.id], routeID: route.id, now: now) == nil }
        guard var task = candidate else {
            if let first = ready.first, let hold = Self.wakeHoldDetails(for: first, record: records[first.id], routeID: route.id, now: now) {
                setStatus(route.provider, reason: hold.reason, "\(hold.text) · \(ready.count) queued; no duplicate")
            } else { setStatus(route.provider, reason: .noAvailableTasks, "No available tasks") }
            return
        }
        do {
            if let next = try coordinator.nextDispatchTime(route: route, now: now), next > now {
                let seconds = Int(ceil(next - now))
                setStatus(route.provider, reason: .pacingCooldown, "Next wake in \(seconds / 60)m \(seconds % 60)s · \(task.title)")
                return
            }
        } catch { setStatus(route.provider, reason: .ledgerUnavailable, "Dispatch ledger unavailable"); return }
        if now < (credentialRetryAfter[route.id] ?? 0) { return }
        // Verify once before assignment. Never strand a new task when the
        // exact Gmail account is unavailable; never export the access token.
        heartbeatReasons[route.provider] = .credentialCheck
        publishHeartbeat(serviceRunning: true)
        let credential: OWNGmailAccessCredential
        var diagnostic: OWNGmailCredentialDiagnostic?
        do {
            credential = try await gmail.credential(accountID: accountID, onFailure: { diagnostic = $0 })
            guard credential.accountID == accountID, credential.email.caseInsensitiveCompare(sender) == .orderedSame else {
                diagnostic = .init(stage: .binding, reason: .accountMismatch)
                throw OWNGmailAuthFailure.accountMismatch
            }
        } catch {
            credentialRetryAfter[route.id] = now + 120
            let detail = diagnostic ?? .classify(error, stage: .admission)
            credentialFailures[route.provider] = detail
            setStatus(route.provider, reason: .credentialUnavailable, Self.credentialStatus(detail.reason))
            return
        }
        credentialFailures.removeValue(forKey: route.provider)
        credentialRetryAfter.removeValue(forKey: route.id)
        if task.assignedTo == nil {
            let id = task.id
            guard await board.action("assign", task: task, assignee: actor), let found = board.board?.tasks.first(where: { $0.id == id && $0.assignedTo == actor && $0.status == .todo }) else { setStatus(route.provider, reason: .assignmentConflict, "Assignment conflict · retry on next tick"); return }
            task = found
        }
        let first: OWNWakeVerifiedSnapshot
        do { first = try await snapshot(route: route, taskID: task.id, sender: sender, recipient: recipient) }
        catch { setStatus(route.provider, reason: .assignmentChanged, "Assignment changed · no wake"); return }
        switch coordinator.prepare(routeID: route.id, snapshot: first) {
        case .hold(let reason): setStatus(route.provider, reason: Self.heartbeatReason(reason), Self.label(reason))
        case .proposed(let proposal):
            guard let approval = coordinator.approveAutomatic(proposal, snapshot: first) else { setStatus(route.provider, reason: .missingConsent, "Automatic consent missing"); return }
            heartbeatReasons[route.provider] = .dispatching
            publishHeartbeat(serviceRunning: true)
            let result = await coordinator.dispatch(approval: approval, current: { [self] in
                try await snapshot(route: route, taskID: task.id, sender: sender, recipient: recipient)
            }, credential: { id in
                guard id == credential.accountID else { throw SupervisorError.invalid }
                return credential
            })
            switch result {
            case .submitted: setStatus(route.provider, reason: .submitted, "Wake sent · awaiting Board claim")
            case .refused(let reason):
                // A verified quota, policy or permission refusal is not a
                // license to try another task with the same provider. Stop
                // this route until the owner explicitly re-enables it after
                // checking the provider; the durable task record is retained.
                let paused = registry.setOwnerOptIn(id: route.id, enabled: false)
                let diagnostic: HeartbeatReason
                switch reason {
                case .quota: diagnostic = .providerRefusedQuota
                case .policy: diagnostic = .providerRefusedPolicy
                case .permission: diagnostic = .providerRefusedPermission
                }
                setStatus(route.provider, reason: diagnostic, paused
                    ? "Provider refused (\(reason.rawValue)) · route paused; check and re-enable"
                    : "Provider refused (\(reason.rawValue)) · reopen OWN to verify route pause")
            case .hold(let reason): setStatus(route.provider, reason: Self.heartbeatReason(reason), Self.label(reason))
            }
        }
    }

    static func eligibleTasks(tasks: [OWNTaskBoardDocument.TaskRecord], actor: String) -> [OWNTaskBoardDocument.TaskRecord] {
        let completedIDs = Set(tasks.lazy.filter { $0.status == .done }.map(\.id))
        return tasks.filter { $0.isWakeEligible(actor: actor, completedIDs: completedIDs) }
            .sorted { left, right in
                if (left.assignedTo == actor) != (right.assignedTo == actor) { return left.assignedTo == actor }
                if left.priority.sortRank != right.priority.sortRank { return left.priority.sortRank < right.priority.sortRank }
                return left.createdAt == right.createdAt ? left.id < right.id : left.createdAt < right.createdAt
            }
    }

    static func nextTask(tasks: [OWNTaskBoardDocument.TaskRecord], actor: String) -> OWNTaskBoardDocument.TaskRecord? {
        eligibleTasks(tasks: tasks, actor: actor).first
    }

    static func wakeHold(for task: OWNTaskBoardDocument.TaskRecord, record: OWNAgentWatchdogRecord?, routeID: UUID, now: Double) -> String? {
        wakeHoldDetails(for: task, record: record, routeID: routeID, now: now)?.text
    }

    private static func wakeHoldDetails(for task: OWNTaskBoardDocument.TaskRecord, record: OWNAgentWatchdogRecord?, routeID: UUID, now: Double) -> (text: String, reason: HeartbeatReason)? {
        guard let record else { return nil }
        if record.intent.targetID != routeID.uuidString.lowercased() { return ("Earlier route has recorded intent", .priorRouteIntent) }
        guard task.revision >= record.intent.revision else { return ("Stale task revision", .staleRevision) }
        if task.revision > record.intent.revision && task.updatedAt > record.intent.createdAt { return nil }
        switch record.phase {
        case .submitted, .dispatching, .acknowledged:
            let elapsed = max(0, Int(now - record.updatedAt))
            return elapsed >= Int(OWNAgentWatchdog.acknowledgementTimeout) ? ("No claim after \(elapsed / 60)m", .claimTimeout) : ("Wake pending (\(elapsed)s)", .awaitingClaim)
        case .refused, .progressed, .cancelled: return ("Wake stopped for this revision", .wakeStopped)
        case .confirmedFailure where (record.retryNotBefore ?? .infinity) > now: return ("Retry cooldown", .retryCooldown)
        case .confirmedFailure where record.intent.attempt >= OWNAgentWatchdog.maximumAttempts: return ("Retry limit reached", .retryLimit)
        default: return nil
        }
    }

    private enum SupervisorError: Error { case invalid }
    private func snapshot(route: OWNWakeRoute, taskID: String, sender: String, recipient: String) async throws -> OWNWakeVerifiedSnapshot {
        await board.refresh(serviceRunning: true)
        guard board.isOnline, let b = board.board, b.enabled, let identity = board.identity,
              identity.deviceID == route.deviceID, identity.boardID == route.boardID,
              let task = Self.eligibleTasks(tasks: b.tasks, actor: route.participantAlias).first(where: { $0.id == taskID && $0.assignedTo == route.participantAlias }),
              let bound = registry.routes.first(where: { $0.id == route.id }), bound == route,
              let profile = profiles.profiles.first(where: { $0.id == route.profileID && $0.sender == sender && $0.recipient == recipient }),
              profile.provider == route.provider, let accountID = route.gmailAccountID,
              gmail.accounts.contains(where: { $0.id == accountID && $0.email.caseInsensitiveCompare(sender) == .orderedSame }),
              !b.tasks.contains(where: { $0.claimedBy == route.participantAlias && $0.status == .claimed && ($0.leaseUntil ?? 0) > Date().timeIntervalSince1970 }),
              let activity = board.activity,
              !activity.active.contains(where: { $0.clientID == route.participantAlias }) else { throw SupervisorError.invalid }
        let members = Set(b.clientAliases + ["owner"])
        guard members.contains(route.participantAlias),
              (route.participantAlias == "owner" && route.provider == .dot)
                || board.clients.contains(where: { $0.alias == route.participantAlias }) else { throw SupervisorError.invalid }
        let now = Date().timeIntervalSince1970
        let context = OWNWakeRouteContext(verifiedDeviceID: identity.deviceID, verifiedBoardID: identity.boardID,
            boardParticipantAliases: members, participantAlias: route.participantAlias, verifiedProfileID: profile.id,
            profileProvider: route.provider, verifiedGmailAccountID: accountID, accountVerified: true, profileVerified: true)
        let observation = OWNAgentTaskObservation(taskID: task.id, revision: task.revision, assignedActorID: task.assignedTo,
            claimedActorID: nil, state: .queued, observedAt: now, lastProgressAt: task.updatedAt, verifiedObservation: true)
        let capability: OWNAgentWakeCapability
        switch route.provider {
        case .gemini: capability = .geminiEmailNewTask(samePersonalGmailVerified: true)
        case .geminiInboxMonitor:
            guard sender.caseInsensitiveCompare(recipient) == .orderedSame else { throw SupervisorError.invalid }
            capability = .geminiInboxMonitor(ownerSenderVerified: true, inboxMonitorConfigured: true)
        case .dot: capability = .dotMailSignal(ownerSenderVerified: true, inboxActive: true)
        default: throw SupervisorError.invalid
        }
        let target = OWNAgentWakeTarget(actorID: route.participantAlias, targetID: route.id.uuidString.lowercased(), provider: route.provider.isGemini ? .geminiAgent : .dotAgent, capability: capability)
        // Email wake requires no screen access or app focus. Model quota is not
        // observed; the owner opted into bounded wake attempts only, never
        // direct model inference or expensive actions.
        let gates = OWNAgentWakeGates(ownerOptIn: bound.policy.ownerOptIn, verifiedTarget: true, sessionLocked: false, userActive: false,
            quota: .unknown, policyAllows: true, permitsUnknownEmailQuota: true, wakeQueuedImmediately: true)
        return .init(routeContext: context, observation: observation, target: target, gates: gates, senderAddress: sender, recipientAddress: recipient, recipientVerified: true)
    }

    private static func heartbeatReason(_ hold: OWNWakeCoordinatorHold) -> HeartbeatReason {
        switch hold {
        case .watchdog(.awaitingAcknowledgement), .watchdog(.alreadyAcknowledged): return .awaitingClaim
        case .watchdog(.acknowledgementUncertain), .uncertain: return .uncertain
        case .watchdog(.providerRefused): return .providerRefused
        case .budget, .watchdog(.cooldown): return .pacingCooldown
        case .watchdog(.retryBackoff): return .retryCooldown
        case .watchdog(.retryLimit): return .retryLimit
        case .credentialUnavailable: return .credentialUnavailable
        case .watchdog(.progressObserved), .watchdog(.currentProgress): return .progressObserved
        case .route, .invalidBinding, .bindingChanged, .unavailable, .transportUnavailable: return .routeUnavailable
        case .storageUnavailable: return .ledgerUnavailable
        case .ownerApprovalRequired, .approvalExpired: return .missingConsent
        case .staleRevision, .watchdog(.staleRevision): return .staleRevision
        case .watchdog(.intentPending), .watchdog(.dispatching): return .awaitingClaim
        default: return .eligibilityHold
        }
    }

    private static func label(_ hold: OWNWakeCoordinatorHold) -> String {
        switch hold {
        case .watchdog(.awaitingAcknowledgement), .watchdog(.alreadyAcknowledged): return "Wake sent · awaiting claim"
        case .watchdog(.acknowledgementUncertain), .uncertain: return "Wake outcome uncertain · no duplicate"
        case .watchdog(.providerRefused): return "Provider refused · no retry"
        case .budget, .watchdog(.cooldown), .watchdog(.retryBackoff): return "Cooldown · dispatch bounded"
        case .credentialUnavailable: return "Reconnect Google account"
        case .watchdog(.progressObserved), .watchdog(.currentProgress): return "Progress observed"
        default: return "Waiting for verified eligibility"
        }
    }
}
