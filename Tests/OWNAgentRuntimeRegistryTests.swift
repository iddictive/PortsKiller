import Foundation

#if canImport(PortsKiller)
@testable import PortsKiller
#endif

enum OWNAgentRuntimeRegistryContractChecks {
    private enum Failure: Error { case expectation(String) }
    private static let now = Date(timeIntervalSince1970: 1_000)
    private static let device = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private static let ownerUID: UInt32 = 501
    private static let aliasA = String(repeating: "a", count: 24)
    private static let aliasB = String(repeating: "b", count: 24)
    private static let aliasC = String(repeating: "c", count: 24)
    private static let taskID = String(repeating: "d", count: 32)
    private static let codexPath = "/Applications/Codex.app/Contents/Resources/codex"
    private static let agyPath = "/fixture/bin/agy"
    private static let languageServer = "/Applications/Antigravity.app/Contents/Resources/bin/language_server"

    private static func expect(_ condition: Bool, _ description: String) throws {
        guard condition else { throw Failure.expectation(description) }
    }

    private static func kernel(parent: Int32, path: String, start: UInt64 = 900,
                               owner: UInt32 = ownerUID, cwd: String? = nil) -> OWNRuntimeKernelObservation {
        .init(identity: .init(ownerUID: owner, startTimeSeconds: start, startTimeMicroseconds: 2),
              parentPID: parent, executablePath: path, cwd: cwd.map { URL(fileURLWithPath: $0) })
    }

    private static func board() throws -> OWNTaskBoardDocument {
        let json = """
        {"version":2,"revision":4,"updated_at":999,"project_name":"Fixture","enabled":true,
         "client_alias":"\(aliasA)","client_aliases":["\(aliasA)","\(aliasB)"],"tasks":[
          {"id":"\(taskID)","revision":2,"title":"Fixture task","detail":"","status":"claimed","created_at":900,
           "updated_at":999,"created_by":"owner","assigned_to":"\(aliasA)","claimed_by":"\(aliasA)","lease_until":1100,
           "handoff_note":null,"completed_by":null,"completed_at":null,"comments":[]}
         ]}
        """
        return try JSONDecoder().decode(OWNTaskBoardDocument.self, from: Data(json.utf8))
    }

    static func processAndSessionEvidence() throws {
        let samples = [
            AgentActivityScanner.Sample(pid: 10, parent: 1, executable: codexPath, cpu: nil),
            .init(pid: 20, parent: 10, executable: "agy", cpu: nil),
            .init(pid: 21, parent: 1, executable: languageServer, cpu: nil),
            .init(pid: 31, parent: 1, executable: "codex", cpu: nil),
            .init(pid: 32, parent: 1, executable: codexPath, cpu: nil),
            .init(pid: 33, parent: 1, executable: codexPath, cpu: nil),
            .init(pid: 34, parent: 1, executable: codexPath, cpu: nil)
        ]
        let fixture: [Int32: OWNRuntimeKernelObservation] = [
            10: kernel(parent: 1, path: codexPath, start: 800, cwd: "/fixture/repo/src"),
            20: kernel(parent: 10, path: agyPath, cwd: "/fixture/unknown"),
            21: kernel(parent: 1, path: languageServer),
            31: kernel(parent: 1, path: "/fixture/untrusted/codex"),
            32: kernel(parent: 1, path: codexPath, start: 1_001),
            33: kernel(parent: 1, path: codexPath, owner: 999),
            34: kernel(parent: 99, path: codexPath)
        ]
        let observed = OWNRuntimeProcessInventory.observe(samples: samples, ownerUID: ownerUID, observedBefore: now,
            registeredExecutables: [.init(canonicalPath: agyPath, provider: .antigravityCLI)],
            inspect: { fixture[$0] })
        try expect(observed.count == 3, "fake/recycled/foreign process accepted")
        try expect(observed.first(where: { $0.key.pid == 21 })?.provider == .antigravityLanguageServer,
                   "desktop language server mislabeled agy")
        guard let codex = observed.first(where: { $0.key.pid == 10 }),
              let agy = observed.first(where: { $0.key.pid == 20 }) else { throw Failure.expectation("missing fixture process") }
        let registered = OWNRuntimeRegisteredWorkspace(id: UUID(), root: URL(fileURLWithPath: "/fixture/repo"),
                                                       branch: "main", metadataObservedAt: now)
        let current = OWNRuntimeAdapterSession(source: .agyACPAdapter, process: agy.key, sessionID: "session-a",
                                              parentSessionID: nil, observedAt: now, state: .active, quota: .available,
                                              taskID: taskID, taskRevision: 2, actorAlias: aliasA)
        let wrong = OWNRuntimeAdapterSession(source: .agyACPAdapter, process: codex.key, sessionID: "wrong-session",
                                            parentSessionID: nil, observedAt: now, state: .active, quota: .available,
                                            taskID: nil, taskRevision: nil, actorAlias: nil)
        let board = try board()
        let rows = OWNAgentRuntimeRegistry.project(deviceID: device, processes: observed,
            workspaces: [registered], adapterSessions: [current, wrong], board: board, boardVerifiedCurrent: true, now: now)
        try expect(rows.count == 4, "invented session or missing process")
        let codexRow = rows.first { $0.process == codex.key }
        try expect(codexRow?.state == .processPresent && codexRow?.sessionID == nil && codexRow?.quota == .unknown,
                   "local process mislabeled active provider session")
        try expect(codexRow?.workspace?.branch == "main" && codexRow?.workspace?.id == registered.id,
                   "explicit repo metadata not mapped")
        let agyRow = rows.first { $0.process == agy.key && $0.sessionID == nil }
        try expect(agyRow?.workspace == nil && agyRow?.parentRuntimeID == codexRow?.id, "unregistered repo or parent identity")
        let sessionRow = rows.first { $0.sessionID == "session-a" }
        try expect(sessionRow?.provider == .antigravityACP && sessionRow?.state == .active && sessionRow?.quota == .available,
                   "verified ACP metadata not preserved")
        try expect(sessionRow?.tasks.first?.relation == .exactSessionBinding && sessionRow?.tasks.first?.taskID == taskID,
                   "exact task binding missing")
        try expect(agyRow?.tasks.isEmpty == true, "PID inferred task ownership")

        let stale = OWNAgentRuntimeRegistry.project(deviceID: device, processes: observed, adapterSessions: [current],
                                                    board: board, now: now.addingTimeInterval(60))
        try expect(stale.allSatisfy { $0.state == .unknown && $0.tasks.isEmpty }, "stale process or unverified board treated as live")
        let duplicate = OWNAgentRuntimeRegistry.project(deviceID: device, processes: observed + [codex], now: now)
        try expect(!duplicate.contains(where: { $0.process == codex.key }), "duplicate PID trusted")
        let otherDevice = OWNAgentRuntimeRegistry.project(deviceID: UUID(), processes: observed, now: now)
        try expect(Set(rows.map(\.id)).isDisjoint(with: otherDevice.map(\.id)), "cross-device identity collision")
    }

    static func hostedAndBoardProvenance() throws {
        let bindingA = OWNRuntimeHostedBinding(profileID: UUID(), deviceID: device, provider: .hostedGeminiAgent, actorAlias: aliasA)
        let bindingB = OWNRuntimeHostedBinding(profileID: UUID(), deviceID: device, provider: .hostedDot, actorAlias: aliasB)
        let activity = MCPActivityDocument(version: 1, updatedAt: 999, serverStartedAt: 900, clients: [
            .init(id: aliasA, name: "Identical misleading name", kind: .oauth, lastSeen: 998),
            .init(id: aliasC, name: "Gemini Agent", kind: .oauth, lastSeen: 997)
        ], active: [.init(id: "req1", clientID: aliasA, tool: "board_list", startedAt: 998)], recent: [])
        let board = try board()
        let rows = OWNAgentRuntimeRegistry.project(deviceID: device, processes: [], hostedBindings: [bindingA, bindingB],
            bridgeActivity: activity, verifiedBridgeRunning: true, board: board, boardVerifiedCurrent: true, now: now)
        try expect(rows.count == 3, "incorrect connector count")
        let gemini = rows.first { $0.actorAlias == aliasA }
        let dot = rows.first { $0.actorAlias == aliasB }
        let misleading = rows.first { $0.actorAlias == aliasC }
        try expect(gemini?.provider == .hostedGeminiAgent && gemini?.provenance == .ownerRegisteredConnector
                   && gemini?.state == .requestObserved && gemini?.activeMCPRequests == 1,
                   "owner alias not joined to actual request")
        try expect(gemini?.sessionID == nil && gemini?.quota == .unknown && gemini?.process == nil,
                   "MCP request falsely produced provider session")
        try expect(gemini?.tasks.first?.relation == .claimedParticipant, "authoritative participant lease missing")
        try expect(dot?.provider == .hostedDot && dot?.state == .unknown && dot?.tasks.isEmpty == true,
                   "configured Dot falsely marked present")
        try expect(misleading?.provider == .unknownMCPClient && misleading?.provenance == .unclassifiedConnector,
                   "self-reported client name trusted")
        let offline = OWNAgentRuntimeRegistry.project(deviceID: device, processes: [], hostedBindings: [bindingA, bindingB],
            bridgeActivity: activity, verifiedBridgeRunning: false, board: board, now: now)
        try expect(offline.allSatisfy { $0.activeMCPRequests == nil && $0.state == .unknown && $0.tasks.isEmpty },
                   "offline bridge or unverified board presented as live")
        let expired = OWNAgentRuntimeRegistry.project(deviceID: device, processes: [], hostedBindings: [bindingA],
            bridgeActivity: activity, verifiedBridgeRunning: true, board: board, boardVerifiedCurrent: true,
            now: now.addingTimeInterval(101))
        try expect(expired.first(where: { $0.actorAlias == aliasA })?.tasks.first?.relation == .assignedParticipant,
                   "expired lease presented as actively claimed")
    }
}

#if canImport(XCTest) && canImport(PortsKiller)
import XCTest
final class OWNAgentRuntimeRegistryTests: XCTestCase {
    func testProcessIdentityAndExplicitSessionRepositoryEvidence() throws {
        try OWNAgentRuntimeRegistryContractChecks.processAndSessionEvidence()
    }
    func testHostedAliasAndBoardClaimsAreNotProviderSessions() throws {
        try OWNAgentRuntimeRegistryContractChecks.hostedAndBoardProvenance()
    }
}
#endif
