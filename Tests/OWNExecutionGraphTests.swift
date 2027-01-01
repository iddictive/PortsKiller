import Foundation

#if canImport(PortsKiller)
@testable import PortsKiller
#endif

enum OWNExecutionGraphContractChecks {
    private enum Failure: Error { case expectation(String) }
    private static let now = Date(timeIntervalSince1970: 1_000)
    private static let device = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private static let aliasA = String(repeating: "a", count: 24)
    private static let aliasB = String(repeating: "b", count: 24)
    private static let taskID = String(repeating: "d", count: 32)
    private static let doneTaskID = String(repeating: "e", count: 32)

    private static func expect(_ condition: Bool, _ description: String) throws {
        guard condition else { throw Failure.expectation(description) }
    }

    private static func makeBoard(
        taskRevision: Int = 3,
        claimedBy: String = aliasA,
        boardRevision: Int = 5,
        review: Bool = false
    ) throws -> OWNTaskBoardDocument {
        let json = """
        {"version":2,"revision":\(boardRevision),"updated_at":999,"project_name":"OWNFixture","enabled":true,
         "client_alias":"\(aliasA)","client_aliases":["\(aliasA)","\(aliasB)"],"tasks":[
          {"id":"\(taskID)","revision":\(taskRevision),"title":"OWN-049 Live graph","detail":"Do not leak secret detail",
           "status":"\(review ? "todo" : "claimed")","created_at":900,"updated_at":998,"created_by":"owner",
           "assigned_to":"\(claimedBy)","claimed_by":\(review ? "null" : "\"\(claimedBy)\""),"lease_until":\(review ? "null" : "1500"),
           "handoff_note":"SECRET_SHOULD_NOT_APPEAR","completed_by":null,"completed_at":null,"comments":[]},
          {"id":"\(doneTaskID)","revision":4,"title":"OWN-044 Done icon","detail":"",
           "status":"done","created_at":800,"updated_at":950,"created_by":"owner",
           "assigned_to":"\(aliasB)","claimed_by":null,"lease_until":null,
           "handoff_note":"Approved","completed_by":"\(aliasB)","completed_at":950,"comments":[]}
         ]}
        """
        return try JSONDecoder().decode(OWNTaskBoardDocument.self, from: Data(json.utf8))
    }

    static func projectsTaskRuntimeRequestAndEvidence() throws {
        let board = try makeBoard()
        let bindingA = OWNRuntimeHostedBinding(
            profileID: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
            deviceID: device,
            provider: .hostedGeminiAgent,
            actorAlias: aliasA
        )
        let activity = MCPActivityDocument(
            version: 1,
            updatedAt: 999,
            serverStartedAt: 900,
            clients: [
                .init(id: aliasA, name: "Misleading Name", kind: .oauth, lastSeen: 998),
                .init(id: aliasB, name: "Misleading Name", kind: .oauth, lastSeen: 990)
            ],
            active: [.init(id: "call_live_1", clientID: aliasA, tool: "board_list", startedAt: 997)],
            recent: [.init(id: "call_done_1", clientID: aliasA, tool: "board_manage", startedAt: 980, finishedAt: 981, durationMS: 12.5, outcome: .success)]
        )
        let runtimes = OWNAgentRuntimeRegistry.project(
            deviceID: device,
            processes: [],
            hostedBindings: [bindingA],
            bridgeActivity: activity,
            verifiedBridgeRunning: true,
            board: board,
            boardVerifiedCurrent: true,
            now: now
        )
        let graph = OWNExecutionGraph.project(
            board: board,
            boardVerifiedCurrent: true,
            runtimes: runtimes,
            bridgeActivity: activity,
            verifiedBridgeRunning: true,
            now: now
        )

        try expect(graph.boardRevision == 5, "missing verified board revision")
        try expect(graph.taskCount == 2, "expected 2 task nodes")
        try expect(graph.runtimeCount == 2, "expected 2 runtime nodes")
        try expect(graph.activeRequestCount == 1, "expected 1 live active call")
        try expect(graph.recentRequestCount == 1, "expected 1 recent finished call")
        try expect(!graph.nodes.contains { $0.label.contains("SECRET_SHOULD_NOT_APPEAR") }, "handoff note body leaked into graph label")

        let claimedEdge = graph.edges.first { $0.kind == .claimedBy && $0.fromID == "task:\(taskID)" }
        try expect(claimedEdge?.toID.contains(aliasA) == true, "claimed task not linked to aliasA runtime")

        let completedEdge = graph.edges.first { $0.kind == .completedBy && $0.fromID == "task:\(doneTaskID)" }
        try expect(completedEdge?.toID.contains(aliasB) == true, "completed task not linked to aliasB runtime")

        let activeReqEdge = graph.edges.first { $0.kind == .observedRequest && $0.toID == "request:active:call_live_1" }
        try expect(activeReqEdge?.fromID.contains(aliasA) == true, "active call joined to wrong client")
    }

    static func refusesUnverifiedBoardAndStaleBridgeLiveState() throws {
        let board = try makeBoard()
        let activity = MCPActivityDocument(
            version: 1,
            updatedAt: 900,
            serverStartedAt: 800,
            clients: [.init(id: aliasA, name: "Gemini", kind: .oauth, lastSeen: 900)],
            active: [.init(id: "stale_call", clientID: aliasA, tool: "list_dir", startedAt: 899)],
            recent: []
        )
        let graph = OWNExecutionGraph.project(
            board: board,
            boardVerifiedCurrent: false,
            runtimes: [],
            bridgeActivity: activity,
            verifiedBridgeRunning: true,
            now: now
        )
        try expect(graph.boardRevision == nil && graph.taskCount == 0, "unverified board emitted task nodes")
        try expect(graph.activeRequestCount == 0, "stale bridge activity treated as live active call")
    }

    static func boundsTruncateDeterministically() throws {
        let board = try makeBoard()
        let activity = MCPActivityDocument(
            version: 1,
            updatedAt: 999,
            serverStartedAt: 900,
            clients: [.init(id: aliasA, name: "Gemini", kind: .oauth, lastSeen: 999)],
            active: [],
            recent: [
                .init(id: "c1", clientID: aliasA, tool: "t1", startedAt: 910, finishedAt: 911, durationMS: 1, outcome: .success),
                .init(id: "c2", clientID: aliasA, tool: "t2", startedAt: 920, finishedAt: 921, durationMS: 2, outcome: .failure)
            ]
        )
        let tight = OWNExecutionGraph.Bounds(
            maxTasks: 1,
            maxRuntimes: 1,
            maxActiveCalls: 1,
            maxRecentCalls: 1,
            maxNodes: 20,
            maxEdges: 20,
            bridgeFreshnessSeconds: 30,
            maxLabelBytes: 32
        )
        let graph = OWNExecutionGraph.project(
            board: board,
            boardVerifiedCurrent: true,
            runtimes: [],
            bridgeActivity: activity,
            verifiedBridgeRunning: true,
            now: now,
            bounds: tight
        )
        try expect(graph.truncated, "expected truncated flag when bounds exceeded")
        try expect(graph.taskCount == 1, "expected maxTasks bound to cap task count")
        try expect(graph.recentRequestCount == 1, "expected maxRecentCalls bound to cap recent count")
        try expect(graph.nodes.contains { $0.id == "request:recent:c2" }, "expected newest recent call to be kept")
    }

    // Regression 1: old runtime ref r3 claimed A vs current Board r4 claimed B must NOT emit stale claimedBy/boundSession edges.
    static func rejectsStaleRevisionAndActorClaimEdges() throws {
        let board = try makeBoard(taskRevision: 4, claimedBy: aliasB, boardRevision: 5)
        let staleRefRuntime = OWNAgentRuntimeRecord(
            id: "\(device.uuidString.lowercased()):oauth:\(aliasA)",
            deviceID: device,
            provider: .hostedGeminiAgent,
            provenance: .ownerRegisteredConnector,
            state: .requestObserved,
            quota: .unknown,
            process: nil,
            parentRuntimeID: nil,
            sessionID: nil,
            actorAlias: aliasA,
            profileID: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
            lastObservedAt: Date(timeIntervalSince1970: 999),
            activeMCPRequests: 0,
            workspace: nil,
            tasks: [
                .init(taskID: taskID, revision: 3, relation: .claimedParticipant, activeLeaseUntil: Date(timeIntervalSince1970: 1500)),
                .init(taskID: taskID, revision: 4, relation: .exactSessionBinding, activeLeaseUntil: Date(timeIntervalSince1970: 1500))
            ]
        )
        let graph = OWNExecutionGraph.project(
            board: board,
            boardVerifiedCurrent: true,
            runtimes: [staleRefRuntime],
            bridgeActivity: nil,
            verifiedBridgeRunning: false,
            now: now
        )
        try expect(!graph.edges.contains { $0.kind == .claimedBy }, "stale r3 claimedBy edge must not be emitted")
        try expect(!graph.edges.contains { $0.kind == .boundSession }, "connector without adapter session must not emit boundSession edge")
    }

    // Regression 2: one MCP call for aliasA with 1 connector + 2 same-alias sessions must emit only 1 edge (to the connector).
    static func doesNotFanOutMCPRequestAcrossSameAliasSessions() throws {
        let connectorID = "\(device.uuidString.lowercased()):oauth:\(aliasA)"
        let connector = OWNAgentRuntimeRecord(
            id: connectorID,
            deviceID: device,
            provider: .hostedGeminiAgent,
            provenance: .ownerRegisteredConnector,
            state: .requestObserved,
            quota: .unknown,
            process: nil,
            parentRuntimeID: nil,
            sessionID: nil,
            actorAlias: aliasA,
            profileID: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
            lastObservedAt: Date(timeIntervalSince1970: 999),
            activeMCPRequests: 1,
            workspace: nil,
            tasks: []
        )
        let session1 = OWNAgentRuntimeRecord(
            id: "\(device.uuidString.lowercased()):session:codex:s1",
            deviceID: device,
            provider: .codexCLI,
            provenance: .adapterSession,
            state: .active,
            quota: .available,
            process: nil,
            parentRuntimeID: nil,
            sessionID: "s1",
            actorAlias: aliasA,
            profileID: nil,
            lastObservedAt: Date(timeIntervalSince1970: 999),
            activeMCPRequests: nil,
            workspace: nil,
            tasks: []
        )
        let session2 = OWNAgentRuntimeRecord(
            id: "\(device.uuidString.lowercased()):session:codex:s2",
            deviceID: device,
            provider: .codexCLI,
            provenance: .adapterSession,
            state: .idle,
            quota: .available,
            process: nil,
            parentRuntimeID: nil,
            sessionID: "s2",
            actorAlias: aliasA,
            profileID: nil,
            lastObservedAt: Date(timeIntervalSince1970: 999),
            activeMCPRequests: nil,
            workspace: nil,
            tasks: []
        )
        let activity = MCPActivityDocument(
            version: 1,
            updatedAt: 999,
            serverStartedAt: 900,
            clients: [.init(id: aliasA, name: "Gemini", kind: .oauth, lastSeen: 999)],
            active: [.init(id: "single_call", clientID: aliasA, tool: "board_list", startedAt: 998)],
            recent: []
        )
        let graph = OWNExecutionGraph.project(
            board: nil,
            boardVerifiedCurrent: false,
            runtimes: [connector, session1, session2],
            bridgeActivity: activity,
            verifiedBridgeRunning: true,
            now: now
        )
        let requestEdges = graph.edges.filter { $0.kind == .observedRequest && $0.toID == "request:active:single_call" }
        try expect(requestEdges.count == 1, "expected exactly 1 observedRequest edge, got \(requestEdges.count)")
        try expect(requestEdges.first?.fromID == "runtime:\(connectorID)", "MCP call must link only to connector, not sessions")
    }

    // Regression 3: runtime observed at t=1000 projected at t=1200 with bridge offline must NOT be isLive.
    static func revalidatesFreshnessAndNonActivityAtGraphBoundary() throws {
        let board = try makeBoard()
        let connectorID = "\(device.uuidString.lowercased()):oauth:\(aliasA)"
        let oldConnector = OWNAgentRuntimeRecord(
            id: connectorID,
            deviceID: device,
            provider: .hostedGeminiAgent,
            provenance: .ownerRegisteredConnector,
            state: .requestObserved,
            quota: .available,
            process: nil,
            parentRuntimeID: nil,
            sessionID: nil,
            actorAlias: aliasA,
            profileID: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
            lastObservedAt: Date(timeIntervalSince1970: 1_000),
            activeMCPRequests: 2,
            workspace: nil,
            tasks: []
        )
        let processID = "\(device.uuidString.lowercased()):pid:123"
        let processOnly = OWNAgentRuntimeRecord(
            id: processID,
            deviceID: device,
            provider: .codexCLI,
            provenance: .localExecutable,
            state: .processPresent,
            quota: .unknown,
            process: nil,
            parentRuntimeID: nil,
            sessionID: nil,
            actorAlias: nil,
            profileID: nil,
            lastObservedAt: Date(timeIntervalSince1970: 1_200),
            activeMCPRequests: nil,
            workspace: nil,
            tasks: []
        )
        let graph = OWNExecutionGraph.project(
            board: board,
            boardVerifiedCurrent: true,
            runtimes: [oldConnector, processOnly],
            bridgeActivity: nil,
            verifiedBridgeRunning: false,
            now: Date(timeIntervalSince1970: 1_200)
        )
        let connectorNode = graph.nodes.first { $0.id == "runtime:\(connectorID)" }
        try expect(connectorNode?.isLive == false, "stale connector with offline bridge must not be live")
        try expect(connectorNode?.status == .unknown, "stale connector must downgrade to unknown")

        let processNode = graph.nodes.first { $0.id == "runtime:\(processID)" }
        try expect(processNode?.isLive == false, "process presence alone must not be live activity")

        let taskNode = graph.nodes.first { $0.id == "task:\(taskID)" }
        try expect(taskNode?.isLive == false, "lease alone must not mark task node live")
    }

    // Regression 4: cached t=1000 activeMCPRequests=1 vs newer bridge t=1001 active=[] must not be isLive.
    static func derivesConnectorLivenessFromValidatedBridgeNotCachedSummary() throws {
        let connectorID = "\(device.uuidString.lowercased()):oauth:\(aliasA)"
        let profile = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let cached = OWNAgentRuntimeRecord(
            id: connectorID, deviceID: device, provider: .hostedGeminiAgent,
            provenance: .ownerRegisteredConnector, state: .requestObserved, quota: .unknown,
            process: nil, parentRuntimeID: nil, sessionID: nil, actorAlias: aliasA,
            profileID: profile, lastObservedAt: Date(timeIntervalSince1970: 1_000),
            activeMCPRequests: 1, workspace: nil, tasks: []
        )
        let doneBridge = MCPActivityDocument(
            version: 1, updatedAt: 1_001, serverStartedAt: 900,
            clients: [.init(id: aliasA, name: "Gemini", kind: .oauth, lastSeen: 1_001)],
            active: [],
            recent: [.init(id: "c1", clientID: aliasA, tool: "board_list", startedAt: 999, finishedAt: 1_001, durationMS: 20, outcome: .success)]
        )
        let resolved = OWNExecutionGraph.project(
            board: nil, boardVerifiedCurrent: false, runtimes: [cached],
            bridgeActivity: doneBridge, verifiedBridgeRunning: true,
            now: Date(timeIntervalSince1970: 1_001)
        )
        try expect(resolved.activeRequestCount == 0, "expected 0 active requests")
        let node = resolved.nodes.first { $0.id == "runtime:\(connectorID)" }
        try expect(node?.isLive == false, "cached activeMCPRequests must not keep connector live")
        try expect(node?.status == .idle, "stale requestObserved must downgrade to idle")

        let otherDev = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        let other = OWNAgentRuntimeRecord(
            id: "\(otherDev.uuidString.lowercased()):oauth:\(aliasA)", deviceID: otherDev,
            provider: .hostedGeminiAgent, provenance: .ownerRegisteredConnector,
            state: .requestObserved, quota: .unknown, process: nil, parentRuntimeID: nil,
            sessionID: nil, actorAlias: aliasA, profileID: profile,
            lastObservedAt: Date(timeIntervalSince1970: 1_001),
            activeMCPRequests: 1, workspace: nil, tasks: []
        )
        let activeBridge = MCPActivityDocument(
            version: 1, updatedAt: 1_001, serverStartedAt: 900,
            clients: [.init(id: aliasA, name: "Gemini", kind: .oauth, lastSeen: 1_001)],
            active: [.init(id: "amb", clientID: aliasA, tool: "board_list", startedAt: 1_000)],
            recent: [.init(id: "amb_done", clientID: aliasA, tool: "read_file", startedAt: 990, finishedAt: 991, durationMS: 2, outcome: .success)]
        )
        let ambig = OWNExecutionGraph.project(
            board: nil, boardVerifiedCurrent: false, runtimes: [cached, other],
            bridgeActivity: activeBridge, verifiedBridgeRunning: true,
            now: Date(timeIntervalSince1970: 1_001)
        )
        try expect(ambig.nodes.filter { $0.kind == .runtime && $0.isLive }.isEmpty, "ambiguous multi-device alias must not be live")
        try expect(ambig.edges.filter { $0.kind == .observedRequest }.isEmpty, "ambiguous alias must not receive request links")
        let tight = OWNExecutionGraph.Bounds(maxTasks: 1, maxRuntimes: 1, maxActiveCalls: 2,
            maxRecentCalls: 2, maxNodes: 20, maxEdges: 20, bridgeFreshnessSeconds: 30, maxLabelBytes: 96)
        let truncated = OWNExecutionGraph.project(board: nil, boardVerifiedCurrent: false, runtimes: [cached, other],
            bridgeActivity: activeBridge, verifiedBridgeRunning: true, now: Date(timeIntervalSince1970: 1_001), bounds: tight)
        try expect(truncated.truncated && truncated.runtimeCount == 1, "test must truncate the competing connector")
        try expect(truncated.activeRequestCount == 1 && truncated.recentRequestCount == 1, "observed calls must remain visible without attributed edge")
        try expect(truncated.edges.filter { $0.kind == .observedRequest }.isEmpty, "truncation must not manufacture a unique request attribution")
    }

    static func projectsReviewAndRejectsRuntimeParentCycles() throws {
        let board = try makeBoard(review: true)
        let metadata = OWNRuntimeHostedBinding(profileID: UUID(), deviceID: device, provider: .hostedGeminiAgent, actorAlias: aliasA)
        let runtimes = OWNAgentRuntimeRegistry.project(deviceID: device, processes: [], hostedBindings: [metadata],
            board: board, boardVerifiedCurrent: true, now: now)
        let projected = OWNExecutionGraph.project(board: board, boardVerifiedCurrent: true, runtimes: runtimes, now: now)
        try expect(projected.nodes.first { $0.id == "task:\(taskID)" }?.status == .review, "handoff task shown as Available instead of Review")
        try expect(projected.edges.contains { $0.fromID == "task:\(taskID)" && $0.kind == .assignedTo }, "current assigned participant must have read-only assignment edge")
        try expect(!projected.nodes.contains { $0.kind == .runtime && $0.isLive }, "assignment cannot prove runtime activity")
        try expect(projected.nodes.contains { $0.kind == .evidence && $0.taskID == taskID && $0.evidenceKind == .handoffRecorded }, "review evidence missing")
        func runtime(_ id: String, parent: String) -> OWNAgentRuntimeRecord {
            .init(id: id, deviceID: device, provider: .codexCLI, provenance: .adapterSession, state: .active, quota: .available,
                process: nil, parentRuntimeID: parent, sessionID: id, actorAlias: nil, profileID: nil,
                lastObservedAt: now, activeMCPRequests: nil, workspace: nil, tasks: [])
        }
        let graph = OWNExecutionGraph.project(board: nil, runtimes: [runtime("a", parent: "b"), runtime("b", parent: "a")], now: now)
        try expect(graph.runtimeCount == 2 && graph.edges.filter { $0.kind == .parentRuntime }.isEmpty, "cycle must not materialize parent links")
    }

    @MainActor
    static func bindsOnlyCurrentInvitedAndEligibleOwnerApprovedProviderMetadata() throws {
        let boardID = UUID(uuidString: "44444444-4444-4444-8444-444444444444")!
        let profile = OWNWakeProfile(id: UUID(), name: "Fixture monitor", provider: .geminiInboxMonitor,
            sender: "fixture@gmail.com", recipient: "fixture@gmail.com")
        let account = OWNGmailAccount(id: String(repeating: "8", count: 64), email: "fixture@gmail.com")
        var route = OWNWakeRoute(id: UUID(), deviceID: device, boardID: boardID, participantAlias: aliasA,
            profileID: profile.id, provider: .geminiInboxMonitor, gmailAccountID: account.id,
            policy: .init(ownerOptIn: true))
        route.policy.automaticConsentDigest = OWNWakeCoordinator.automaticDigest(route: route, sender: account.email, recipient: account.email)
        func bindings(_ routes: [OWNWakeRoute], eligible: Set<String> = [aliasA], invited: Set<String> = [aliasA]) -> [OWNRuntimeHostedBinding] {
            OWNExecutionGraph.hostedBindings(deviceID: device, boardID: boardID, invitedAliases: invited, eligibleAliases: eligible,
                 routes: routes, profiles: [profile], accounts: [account])
        }
        let valid = bindings([route]); try expect(valid.count == 1 && valid.first?.provider == .hostedGeminiAgent && valid.first?.actorAlias == aliasA, "verified route failed to label exact connector")
        try expect(bindings([route], eligible: []).isEmpty && bindings([route], invited: []).isEmpty, "uninvited or ineligible alias must not inherit provider name")
        var changed = route; changed.boardID = UUID(); try expect(bindings([changed]).isEmpty, "other Board route must not bind")
        changed = route; changed.policy.ownerOptIn = false; try expect(bindings([changed]).isEmpty, "paused route must not bind")
        changed = route; changed.policy.automaticConsentDigest = String(repeating: "0", count: 64); try expect(bindings([changed]).isEmpty, "wrong consent digest must not bind")
        changed = route; changed.participantAlias = "owner"; try expect(bindings([changed], eligible: ["owner"], invited: ["owner"]).isEmpty, "owner pseudo-alias must not be a connector")
        let competing = OWNWakeRoute(id: UUID(), deviceID: device, boardID: boardID, participantAlias: aliasA, profileID: profile.id,
            provider: .geminiInboxMonitor, gmailAccountID: account.id, policy: .init(ownerOptIn: true))
        var duplicate = competing; duplicate.policy.automaticConsentDigest = OWNWakeCoordinator.automaticDigest(route: duplicate, sender: account.email, recipient: account.email)
        try expect(bindings([route, duplicate]).isEmpty, "competing active route metadata must not manufacture unique provider binding")
    }

    @MainActor
    static func run() throws -> [String] {
        try projectsTaskRuntimeRequestAndEvidence()
        try refusesUnverifiedBoardAndStaleBridgeLiveState()
        try boundsTruncateDeterministically()
        try rejectsStaleRevisionAndActorClaimEdges()
        try doesNotFanOutMCPRequestAcrossSameAliasSessions()
        try revalidatesFreshnessAndNonActivityAtGraphBoundary()
        try derivesConnectorLivenessFromValidatedBridgeNotCachedSummary()
        try projectsReviewAndRejectsRuntimeParentCycles()
        try bindsOnlyCurrentInvitedAndEligibleOwnerApprovedProviderMetadata()
        return ["canonical-relationships", "unverified-stale", "bounded-graph", "stale-claim", "session-ambiguity",
                "freshness", "connector-truncation", "review-assignment-cycle", "configured-provider-binding"]
    }
}

#if canImport(XCTest)
import XCTest
final class OWNExecutionGraphTests: XCTestCase {
    @MainActor
    func testExecutionEvidenceContracts() throws {
        XCTAssertEqual(try OWNExecutionGraphContractChecks.run().count, 9)
    }
}
#endif
