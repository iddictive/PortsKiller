import Foundation

/// Read-only, deterministic projection connecting canonical Board tasks,
/// verified runtime records, observed MCP requests, and bounded evidence.
/// Never invents online status, never joins by display name, and performs no I/O.
enum OWNExecutionNodeKind: String, Equatable, Hashable, Sendable {
    case task
    case runtime
    case request
    case evidence
}

enum OWNExecutionStatus: String, Equatable, Hashable, Sendable {
    case todo
    case review
    case claimed
    case blocked
    case done
    case processPresent
    case requestObserved
    case active
    case idle
    case paused
    case succeeded
    case failed
    case unknown
}

enum OWNExecutionEdgeKind: String, Equatable, Hashable, Sendable {
    case assignedTo
    case claimedBy
    case boundSession
    case completedBy
    case parentRuntime
    case observedRequest
    case producedEvidence
}

enum OWNExecutionEvidenceKind: String, Equatable, Hashable, Sendable {
    case activeLease
    case handoffRecorded
    case taskCompleted
    case callOutcome
}

struct OWNExecutionNode: Equatable, Identifiable, Sendable {
    let id: String
    let kind: OWNExecutionNodeKind
    let label: String
    let status: OWNExecutionStatus
    let provider: OWNRuntimeProvider?
    let provenance: OWNRuntimeProvenance?
    let taskID: String?
    let taskRevision: Int?
    let runtimeID: String?
    let actorAlias: String?
    let sessionID: String?
    let branch: String?
    let quota: OWNRuntimeQuota?
    let toolName: String?
    let durationMS: Double?
    let observedAt: Date?
    let leaseUntil: Date?
    let evidenceKind: OWNExecutionEvidenceKind?
    let isLive: Bool
}

struct OWNExecutionEdge: Equatable, Identifiable, Sendable {
    let id: String
    let fromID: String
    let toID: String
    let kind: OWNExecutionEdgeKind
}

struct OWNExecutionGraphSnapshot: Equatable, Sendable {
    let generatedAt: Date
    let boardRevision: Int?
    let bridgeCurrent: Bool
    let truncated: Bool
    let nodes: [OWNExecutionNode]
    let edges: [OWNExecutionEdge]

    var taskCount: Int { nodes.filter { $0.kind == .task }.count }
    var runtimeCount: Int { nodes.filter { $0.kind == .runtime }.count }
    var activeRequestCount: Int { nodes.filter { $0.kind == .request && $0.isLive }.count }
    var recentRequestCount: Int { nodes.filter { $0.kind == .request && !$0.isLive }.count }
    var evidenceCount: Int { nodes.filter { $0.kind == .evidence }.count }
}

enum OWNExecutionGraph {
    /// A provider label is an owner-linked configuration, not inferred from
    /// DCR/display names, local process identity or transport success. Read
    /// only already-loaded nonsecret metadata and the current verified Board.
    @MainActor
    static func hostedBindings(
        deviceID: UUID,
        boardID: UUID,
        invitedAliases: Set<String>,
        eligibleAliases: Set<String>,
        routes: [OWNWakeRoute],
        profiles: [OWNWakeProfile],
        accounts: [OWNGmailAccount]
    ) -> [OWNRuntimeHostedBinding] {
        let allowed = invitedAliases.intersection(eligibleAliases)
        let candidates: [OWNRuntimeHostedBinding] = routes.compactMap { route in
            guard route.deviceID == deviceID, route.boardID == boardID,
                  allowed.contains(route.participantAlias),
                  route.participantAlias.utf8.count == 24,
                  route.participantAlias.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  route.policy.ownerOptIn, route.policy.isValid,
                  let digest = route.policy.automaticConsentDigest,
                  let accountID = route.gmailAccountID else { return nil }
            let matches = profiles.filter { $0.id == route.profileID && $0.provider == route.provider }
            let accountMatches = accounts.filter { $0.id == accountID }
            guard matches.count == 1, accountMatches.count == 1,
                  let profile = matches.first, let account = accountMatches.first,
                  let sender = profile.sender, let recipient = profile.recipient,
                  account.email.caseInsensitiveCompare(sender) == .orderedSame,
                  OWNWakeProfilesModel.candidate(id: profile.id, name: profile.name, provider: profile.provider,
                                                  sender: sender, recipient: recipient) == profile,
                  digest == OWNWakeCoordinator.automaticDigest(route: route, sender: sender, recipient: recipient)
            else { return nil }
            let provider: OWNRuntimeProvider
            switch route.provider {
            case .gemini, .geminiInboxMonitor: provider = .hostedGeminiAgent
            case .dot: provider = .hostedDot
            default: return nil
            }
            return .init(profileID: profile.id, deviceID: deviceID, provider: provider, actorAlias: route.participantAlias)
        }
        // The legacy route is paused after monitor migration. If multiple
        // valid active routes still compete for an alias, omit the label
        // rather than guess which provider owns it.
        return Dictionary(grouping: candidates, by: \.actorAlias).values.compactMap { matches in
            matches.count == 1 ? matches.first : nil
        }.sorted { $0.actorAlias < $1.actorAlias }
    }

    struct Bounds: Equatable, Sendable {
        let maxTasks: Int
        let maxRuntimes: Int
        let maxActiveCalls: Int
        let maxRecentCalls: Int
        let maxNodes: Int
        let maxEdges: Int
        let bridgeFreshnessSeconds: TimeInterval
        let sessionFreshnessSeconds: TimeInterval
        let processFreshnessSeconds: TimeInterval
        let maxLabelBytes: Int

        init(
            maxTasks: Int,
            maxRuntimes: Int,
            maxActiveCalls: Int,
            maxRecentCalls: Int,
            maxNodes: Int,
            maxEdges: Int,
            bridgeFreshnessSeconds: TimeInterval,
            maxLabelBytes: Int,
            sessionFreshnessSeconds: TimeInterval = 120,
            processFreshnessSeconds: TimeInterval = 30
        ) {
            self.maxTasks = maxTasks
            self.maxRuntimes = maxRuntimes
            self.maxActiveCalls = maxActiveCalls
            self.maxRecentCalls = maxRecentCalls
            self.maxNodes = maxNodes
            self.maxEdges = maxEdges
            self.bridgeFreshnessSeconds = bridgeFreshnessSeconds
            self.sessionFreshnessSeconds = sessionFreshnessSeconds
            self.processFreshnessSeconds = processFreshnessSeconds
            self.maxLabelBytes = maxLabelBytes
        }

        static let standard = Bounds(
            maxTasks: 100,
            maxRuntimes: 128,
            maxActiveCalls: 64,
            maxRecentCalls: 64,
            maxNodes: 512,
            maxEdges: 1024,
            bridgeFreshnessSeconds: 30,
            maxLabelBytes: 96,
            sessionFreshnessSeconds: 120,
            processFreshnessSeconds: 30
        )
    }

    static func project(
        board: OWNTaskBoardDocument?,
        boardVerifiedCurrent: Bool = false,
        runtimes: [OWNAgentRuntimeRecord],
        bridgeActivity: MCPActivityDocument? = nil,
        verifiedBridgeRunning: Bool = false,
        now: Date = Date(),
        bounds: Bounds = .standard
    ) -> OWNExecutionGraphSnapshot {
        let timestamp = now.timeIntervalSince1970
        guard timestamp.isFinite, timestamp >= 0 else {
            return OWNExecutionGraphSnapshot(
                generatedAt: Date(timeIntervalSince1970: 0),
                boardRevision: nil,
                bridgeCurrent: false,
                truncated: false,
                nodes: [],
                edges: []
            )
        }

        let validBoard = boardVerifiedCurrent ? board?.validated(now: timestamp) : nil
        let validActivity = bridgeActivity?.validated(now: timestamp)
        let bridgeFresh = verifiedBridgeRunning && validActivity.map {
            timestamp - $0.updatedAt <= bounds.bridgeFreshnessSeconds && $0.updatedAt <= timestamp
        } == true

        var nodes: [OWNExecutionNode] = []
        var nodeIDs = Set<String>()
        var edges: [OWNExecutionEdge] = []
        var edgeIDs = Set<String>()
        var truncated = false

        func addNode(_ node: OWNExecutionNode) -> Bool {
            guard !nodeIDs.contains(node.id) else { return false }
            guard nodes.count < bounds.maxNodes else {
                truncated = true
                return false
            }
            nodeIDs.insert(node.id)
            nodes.append(node)
            return true
        }

        func addEdge(from: String, to: String, kind: OWNExecutionEdgeKind) {
            guard from != to, nodeIDs.contains(from), nodeIDs.contains(to) else { return }
            let id = "\(from)->\(kind.rawValue)->\(to)"
            guard !edgeIDs.contains(id) else { return }
            guard edges.count < bounds.maxEdges else {
                truncated = true
                return
            }
            edgeIDs.insert(id)
            edges.append(OWNExecutionEdge(id: id, fromID: from, toID: to, kind: kind))
        }

        // 1. Canonical task nodes (only when Board snapshot is verified current).
        var taskNodeIDByTaskID: [String: String] = [:]
        var taskByID: [String: OWNTaskBoardDocument.TaskRecord] = [:]
        if let validBoard {
            let sortedTasks = validBoard.tasks.sorted { $0.id < $1.id }
            if sortedTasks.count > bounds.maxTasks { truncated = true }
            for task in sortedTasks.prefix(bounds.maxTasks) {
                let nodeID = "task:\(task.id)"
                let status = mapTaskStatus(task, now: timestamp)
                let activeLease = task.hasActiveLease(now: timestamp)
                let leaseDate = activeLease ? task.leaseUntil.map { Date(timeIntervalSince1970: $0) } : nil
                let label = sanitizeLabel(task.title, maxBytes: bounds.maxLabelBytes)
                // A lease alone is not live execution activity.
                let taskNode = OWNExecutionNode(
                    id: nodeID,
                    kind: .task,
                    label: label.isEmpty ? "Task" : label,
                    status: status,
                    provider: nil,
                    provenance: nil,
                    taskID: task.id,
                    taskRevision: task.revision,
                    runtimeID: nil,
                    actorAlias: task.claimedBy ?? task.assignedTo ?? task.completedBy,
                    sessionID: nil,
                    branch: nil,
                    quota: nil,
                    toolName: nil,
                    durationMS: nil,
                    observedAt: Date(timeIntervalSince1970: task.updatedAt),
                    leaseUntil: leaseDate,
                    evidenceKind: nil,
                    isLive: false
                )
                if addNode(taskNode) {
                    taskNodeIDByTaskID[task.id] = nodeID
                    taskByID[task.id] = task
                }

                // Task-derived evidence nodes (redacted: no handoff note body or private paths).
                if activeLease, let leaseDate {
                    let evID = "evidence:lease:\(task.id):r\(task.revision)"
                    let evNode = OWNExecutionNode(
                        id: evID,
                        kind: .evidence,
                        label: "Active lease r\(task.revision)",
                        status: .claimed,
                        provider: nil,
                        provenance: nil,
                        taskID: task.id,
                        taskRevision: task.revision,
                        runtimeID: nil,
                        actorAlias: task.claimedBy,
                        sessionID: nil,
                        branch: nil,
                        quota: nil,
                        toolName: nil,
                        durationMS: nil,
                        observedAt: Date(timeIntervalSince1970: task.updatedAt),
                        leaseUntil: leaseDate,
                        evidenceKind: .activeLease,
                        isLive: false
                    )
                    if addNode(evNode) {
                        addEdge(from: nodeID, to: evID, kind: .producedEvidence)
                    }
                }
                if let handoff = task.handoffNote, !handoff.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let evID = "evidence:handoff:\(task.id):r\(task.revision)"
                    let evNode = OWNExecutionNode(
                        id: evID,
                        kind: .evidence,
                        label: "Handoff recorded (\(handoff.utf8.count) B)",
                        status: status,
                        provider: nil,
                        provenance: nil,
                        taskID: task.id,
                        taskRevision: task.revision,
                        runtimeID: nil,
                        actorAlias: task.completedBy ?? task.claimedBy,
                        sessionID: nil,
                        branch: nil,
                        quota: nil,
                        toolName: nil,
                        durationMS: nil,
                        observedAt: Date(timeIntervalSince1970: task.updatedAt),
                        leaseUntil: nil,
                        evidenceKind: .handoffRecorded,
                        isLive: false
                    )
                    if addNode(evNode) {
                        addEdge(from: nodeID, to: evID, kind: .producedEvidence)
                    }
                }
                if task.status == .done, let completedAt = task.completedAt {
                    let evID = "evidence:done:\(task.id):r\(task.revision)"
                    let evNode = OWNExecutionNode(
                        id: evID,
                        kind: .evidence,
                        label: "Completed r\(task.revision)",
                        status: .done,
                        provider: nil,
                        provenance: nil,
                        taskID: task.id,
                        taskRevision: task.revision,
                        runtimeID: nil,
                        actorAlias: task.completedBy,
                        sessionID: nil,
                        branch: nil,
                        quota: nil,
                        toolName: nil,
                        durationMS: nil,
                        observedAt: Date(timeIntervalSince1970: completedAt),
                        leaseUntil: nil,
                        evidenceKind: .taskCompleted,
                        isLive: false
                    )
                    if addNode(evNode) {
                        addEdge(from: nodeID, to: evID, kind: .producedEvidence)
                    }
                }
            }
        }

        // Compute validated fresh bridge active calls once so connector liveness
        // and request nodes share the exact same current telemetry source.
        let freshActiveCalls = (bridgeFresh ? validActivity?.active : nil)?
            .filter { $0.startedAt <= timestamp }
            .sorted { ($0.startedAt, $0.id) > ($1.startedAt, $1.id) } ?? []
        let activeCallClientIDs = Set(freshActiveCalls.map(\.clientID))

        // 2. Verified runtime nodes with graph-boundary freshness & bridge revalidation.
        let sortedRuntimes = runtimes.sorted { $0.id < $1.id }
        if sortedRuntimes.count > bounds.maxRuntimes { truncated = true }
        var runtimeNodeIDByID: [String: String] = [:]
        // Count all connector/participant runtimes per alias before truncation so
        // ambiguous scope across multiple connectors/devices never appears unique.
        var connectorCountByAlias: [String: Int] = [:]
        var seenRuntimeIDsForCount = Set<String>()
        for runtime in sortedRuntimes {
            guard !runtime.id.isEmpty, seenRuntimeIDsForCount.insert(runtime.id).inserted else { continue }
            if let alias = runtime.actorAlias,
               runtime.sessionID == nil,
               (runtime.provenance == .ownerRegisteredConnector || runtime.provenance == .unclassifiedConnector) {
                connectorCountByAlias[alias, default: 0] += 1
            }
        }
        // Only connector/participant nodes (never adapter sessions) may receive MCP request links.
        var connectorNodeIDsByAlias: [String: [String]] = [:]

        for runtime in sortedRuntimes.prefix(bounds.maxRuntimes) {
            guard !runtime.id.isEmpty, runtimeNodeIDByID[runtime.id] == nil else { continue }
            let nodeID = "runtime:\(runtime.id)"
            let hasUniqueConnectorScope = runtime.sessionID == nil
                && runtime.actorAlias.map { connectorCountByAlias[$0] == 1 } == true
            let hasFreshBridgeActiveRequest = hasUniqueConnectorScope
                && runtime.actorAlias.map { activeCallClientIDs.contains($0) } == true
            let (status, isLive, effectiveQuota) = evaluateRuntime(
                runtime,
                bridgeFresh: bridgeFresh,
                hasFreshBridgeActiveRequest: hasFreshBridgeActiveRequest,
                hasUniqueConnectorScope: hasUniqueConnectorScope,
                now: timestamp,
                bounds: bounds
            )
            let label = runtimeLabel(runtime, maxBytes: bounds.maxLabelBytes)
            let runtimeNode = OWNExecutionNode(
                id: nodeID,
                kind: .runtime,
                label: label,
                status: status,
                provider: runtime.provider,
                provenance: runtime.provenance,
                taskID: nil,
                taskRevision: nil,
                runtimeID: runtime.id,
                actorAlias: runtime.actorAlias,
                sessionID: runtime.sessionID,
                branch: runtime.workspace?.branch,
                quota: effectiveQuota,
                toolName: nil,
                durationMS: nil,
                observedAt: runtime.lastObservedAt,
                leaseUntil: nil,
                evidenceKind: nil,
                isLive: isLive
            )
            if addNode(runtimeNode) {
                runtimeNodeIDByID[runtime.id] = nodeID
                if let alias = runtime.actorAlias,
                   runtime.sessionID == nil,
                   (runtime.provenance == .ownerRegisteredConnector || runtime.provenance == .unclassifiedConnector) {
                    connectorNodeIDsByAlias[alias, default: []].append(nodeID)
                }
            }
        }

        // Runtime parent links. Registry already rejects invalid ancestry,
        // but this projection independently avoids cycles and dangling nodes.
        let includedRuntimes = sortedRuntimes.prefix(bounds.maxRuntimes)
        var parentsByID: [String: String] = [:]
        for runtime in includedRuntimes where runtimeNodeIDByID[runtime.id] != nil {
            if let parent = runtime.parentRuntimeID { parentsByID[runtime.id] = parent }
        }
        for runtime in includedRuntimes {
            guard let childNodeID = runtimeNodeIDByID[runtime.id],
                  let parentID = parentsByID[runtime.id],
                  let parentNodeID = runtimeNodeIDByID[parentID] else { continue }
            var visited = Set([runtime.id])
            var next: String? = parentID
            var cyclic = false
            while let ancestor = next {
                if !visited.insert(ancestor).inserted { cyclic = true; break }
                next = parentsByID[ancestor]
            }
            if !cyclic { addEdge(from: parentNodeID, to: childNodeID, kind: .parentRuntime) }
        }

        // Task → runtime edges: require exact current Board revision, actor, status, lease, and provenance.
        if validBoard != nil {
            for runtime in sortedRuntimes.prefix(bounds.maxRuntimes) {
                guard let runtimeNodeID = runtimeNodeIDByID[runtime.id],
                      let actor = runtime.actorAlias else { continue }
                for ref in runtime.tasks {
                    guard let taskNodeID = taskNodeIDByTaskID[ref.taskID],
                          let task = taskByID[ref.taskID],
                          ref.revision == task.revision else { continue }

                    let edgeKind: OWNExecutionEdgeKind
                    switch ref.relation {
                    case .assignedParticipant:
                        guard task.status != .done, task.assignedTo == actor else { continue }
                        edgeKind = .assignedTo
                    case .claimedParticipant:
                        guard task.status == .claimed,
                              task.claimedBy == actor,
                              task.hasActiveLease(now: timestamp),
                              ref.activeLeaseUntil.map({ $0.timeIntervalSince1970 > timestamp }) ?? true else { continue }
                        edgeKind = .claimedBy
                    case .exactSessionBinding:
                        guard runtime.provenance == .adapterSession,
                              runtime.sessionID != nil,
                              task.status == .claimed,
                              task.claimedBy == actor,
                              task.hasActiveLease(now: timestamp),
                              ref.activeLeaseUntil.map({ $0.timeIntervalSince1970 > timestamp }) ?? true else { continue }
                        edgeKind = .boundSession
                    case .completedParticipant:
                        guard task.status == .done, task.completedBy == actor else { continue }
                        edgeKind = .completedBy
                    }
                    addEdge(from: taskNodeID, to: runtimeNodeID, kind: edgeKind)
                }
            }
        }

        // 3. Observed MCP request nodes: link ONLY to a unique connector/participant runtime.
        // Never infer an exact adapter session without a session ID in MCP telemetry.
        if let validActivity {
            if bridgeFresh {
                if freshActiveCalls.count > bounds.maxActiveCalls { truncated = true }
                for call in freshActiveCalls.prefix(bounds.maxActiveCalls) {
                    let reqID = "request:active:\(call.id)"
                    let elapsedMS = max(0, (timestamp - call.startedAt) * 1000)
                    let reqNode = OWNExecutionNode(
                        id: reqID,
                        kind: .request,
                        label: sanitizeLabel(call.tool, maxBytes: bounds.maxLabelBytes),
                        status: .requestObserved,
                        provider: nil,
                        provenance: nil,
                        taskID: nil,
                        taskRevision: nil,
                        runtimeID: nil,
                        actorAlias: call.clientID,
                        sessionID: nil,
                        branch: nil,
                        quota: nil,
                        toolName: call.tool,
                        durationMS: elapsedMS,
                        observedAt: Date(timeIntervalSince1970: call.startedAt),
                        leaseUntil: nil,
                        evidenceKind: nil,
                        isLive: true
                    )
                    if addNode(reqNode),
                       connectorCountByAlias[call.clientID] == 1,
                       let matchingConnectors = connectorNodeIDsByAlias[call.clientID],
                       matchingConnectors.count == 1,
                       let connectorNodeID = matchingConnectors.first {
                        addEdge(from: connectorNodeID, to: reqID, kind: .observedRequest)
                    }
                }
            }

            let recentCalls = validActivity.recent
                .filter { $0.finishedAt <= timestamp }
                .sorted { ($0.finishedAt, $0.id) > ($1.finishedAt, $1.id) }
            if recentCalls.count > bounds.maxRecentCalls { truncated = true }
            for call in recentCalls.prefix(bounds.maxRecentCalls) {
                let reqID = "request:recent:\(call.id)"
                let status: OWNExecutionStatus
                switch call.outcome {
                case .success: status = .succeeded
                case .failure: status = .failed
                case .unknown: status = .unknown
                }
                let reqNode = OWNExecutionNode(
                    id: reqID,
                    kind: .request,
                    label: sanitizeLabel(call.tool, maxBytes: bounds.maxLabelBytes),
                    status: status,
                    provider: nil,
                    provenance: nil,
                    taskID: nil,
                    taskRevision: nil,
                    runtimeID: nil,
                    actorAlias: call.clientID,
                    sessionID: nil,
                    branch: nil,
                    quota: nil,
                    toolName: call.tool,
                    durationMS: call.durationMS,
                    observedAt: Date(timeIntervalSince1970: call.finishedAt),
                    leaseUntil: nil,
                    evidenceKind: nil,
                    isLive: false
                )
                if addNode(reqNode) {
                    if connectorCountByAlias[call.clientID] == 1,
                       let matchingConnectors = connectorNodeIDsByAlias[call.clientID],
                       matchingConnectors.count == 1,
                       let connectorNodeID = matchingConnectors.first {
                        addEdge(from: connectorNodeID, to: reqID, kind: .observedRequest)
                    }
                    let evID = "evidence:call:\(call.id)"
                    let evNode = OWNExecutionNode(
                        id: evID,
                        kind: .evidence,
                        label: "Call outcome",
                        status: status,
                        provider: nil,
                        provenance: nil,
                        taskID: nil,
                        taskRevision: nil,
                        runtimeID: nil,
                        actorAlias: call.clientID,
                        sessionID: nil,
                        branch: nil,
                        quota: nil,
                        toolName: call.tool,
                        durationMS: call.durationMS,
                        observedAt: Date(timeIntervalSince1970: call.finishedAt),
                        leaseUntil: nil,
                        evidenceKind: .callOutcome,
                        isLive: false
                    )
                    if addNode(evNode) {
                        addEdge(from: reqID, to: evID, kind: .producedEvidence)
                    }
                }
            }
        }

        nodes.sort { $0.id < $1.id }
        edges.sort { $0.id < $1.id }

        return OWNExecutionGraphSnapshot(
            generatedAt: now,
            boardRevision: validBoard?.revision,
            bridgeCurrent: bridgeFresh,
            truncated: truncated,
            nodes: nodes,
            edges: edges
        )
    }

    private static func evaluateRuntime(
        _ runtime: OWNAgentRuntimeRecord,
        bridgeFresh: Bool,
        hasFreshBridgeActiveRequest: Bool,
        hasUniqueConnectorScope: Bool,
        now: Double,
        bounds: Bounds
    ) -> (OWNExecutionStatus, Bool, OWNRuntimeQuota) {
        guard let observedDate = runtime.lastObservedAt else {
            return (.unknown, false, .unknown)
        }
        let observed = observedDate.timeIntervalSince1970
        guard observed.isFinite, observed <= now else {
            return (.unknown, false, .unknown)
        }
        let age = now - observed

        switch runtime.provenance {
        case .adapterSession:
            guard age <= bounds.sessionFreshnessSeconds else {
                return (.unknown, false, .unknown)
            }
            let mapped = mapRuntimeStatus(runtime.state)
            let live = mapped == .active
            return (mapped, live, runtime.quota)

        case .ownerRegisteredConnector, .unclassifiedConnector:
            guard bridgeFresh, age <= bounds.bridgeFreshnessSeconds else {
                return (.unknown, false, .unknown)
            }
            // Derive connector liveness strictly from current validated bridge active
            // requests matching a unique alias scope, never from cached runtime summaries.
            guard hasUniqueConnectorScope else { return (.unknown, false, .unknown) }
            let live = hasFreshBridgeActiveRequest
            // `idle` means only no current request observed in fresh bridge
            // telemetry. This is not provider session state or provider quota.
            return (live ? .requestObserved : .idle, live, .unknown)

        case .localExecutable, .registeredExecutable:
            guard age <= bounds.processFreshnessSeconds else {
                return (.unknown, false, .unknown)
            }
            // Process presence is not execution activity.
            return (runtime.state == .processPresent ? .processPresent : .unknown, false, .unknown)
        }
    }

    private static func mapTaskStatus(_ task: OWNTaskBoardDocument.TaskRecord, now: Double) -> OWNExecutionStatus {
        switch task.status {
        case .todo: return task.awaitsReview ? .review : .todo
        case .claimed: return task.hasActiveLease(now: now) ? .claimed : .unknown
        case .blocked: return .blocked
        case .done: return .done
        }
    }

    private static func mapRuntimeStatus(_ state: OWNRuntimeState) -> OWNExecutionStatus {
        switch state {
        case .processPresent: return .processPresent
        case .requestObserved: return .requestObserved
        case .active: return .active
        case .idle: return .idle
        case .paused: return .paused
        case .blocked: return .blocked
        case .done: return .done
        case .unknown: return .unknown
        }
    }

    private static func runtimeLabel(_ runtime: OWNAgentRuntimeRecord, maxBytes: Int) -> String {
        let base: String
        if let session = runtime.sessionID {
            base = "\(runtime.provider.rawValue) (\(session))"
        } else if let alias = runtime.actorAlias {
            base = "\(runtime.provider.rawValue) (\(String(alias.prefix(8))))"
        } else if let process = runtime.process {
            base = "\(runtime.provider.rawValue) (pid \(process.pid))"
        } else {
            base = runtime.provider.rawValue
        }
        return sanitizeLabel(base, maxBytes: maxBytes)
    }

    private static func sanitizeLabel(_ raw: String, maxBytes: Int) -> String {
        let filteredScalars = raw.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
        }
        let cleaned = String(String.UnicodeScalarView(filteredScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.utf8.count > maxBytes else { return cleaned }
        let suffix = "…"
        let budget = max(0, maxBytes - suffix.utf8.count)
        var out = ""
        for ch in cleaned {
            let s = String(ch)
            if out.utf8.count + s.utf8.count > budget { break }
            out.append(ch)
        }
        return out + suffix
    }
}
