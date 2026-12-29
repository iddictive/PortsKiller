import Darwin
import Foundation

/// A projection of existing scanner observations, never an execution target.
/// Command lines (which may contain credentials) are intentionally not included.
struct OperationsRuntimeSnapshot: Equatable, Sendable {
    let listeners: [OperationsRuntimeListener]
    let agents: [OperationsRuntimeAgent]
}

struct OperationsRuntimeListener: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let framework: String
    let port: Int
    let pid: Int32
    let parentPID: Int32
    let identity: ProcessIdentity?
    let stopUnavailableReason: String?

    var canStop: Bool { stopUnavailableReason == nil }
}

struct OperationsRuntimeAgent: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let provider: AgentActivity.Provider?
    let pid: Int32
}

enum OperationsRuntimeSource {
    /// Match by verified local directory, never display name or command text.
    /// Caller supplies existing observations; this performs no process scan.
    static func snapshot(
        root: URL, listeners: [DevProcess], agents: [AgentActivity]
    ) -> OperationsRuntimeSnapshot {
        guard root.isFileURL else { return .init(listeners: [], agents: []) }
        let root = root.standardizedFileURL.resolvingSymlinksInPath()
        func belongs(_ directory: String?) -> Bool {
            guard let directory, directory.hasPrefix("/") else { return false }
            var folder = URL(fileURLWithPath: directory, isDirectory: true)
                .standardizedFileURL.resolvingSymlinksInPath()
            let parts = folder.pathComponents
            let rootParts = root.pathComponents
            guard parts.starts(with: rootParts) else { return false }
            // Don't claim a submodule, nested worktree or nested repository.
            while folder.path != root.path {
                if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) { return false }
                folder = folder.deletingLastPathComponent()
            }
            return true
        }

        // Use all observed agent members, including tools without matching cwd:
        // an agent's root may be outside the project of its child listener.
        var protected = Set<Int32>()
        for agent in agents {
            if let pid = agent.pid { protected.insert(pid) }
            protected.formUnion(agent.memberPIDs)
        }
        var seen = Set<String>()
        let rows = listeners.compactMap { process -> OperationsRuntimeListener? in
            guard belongs(process.cwd), (1...65_535).contains(process.port),
                  process.pid > 1, seen.insert(process.id).inserted else { return nil }
            let ownedByAgent = protected.contains(process.pid) || protected.contains(process.parentPID)
                || !protected.isDisjoint(with: process.memberPIDs)
            let reason = ownedByAgent ? "This listener belongs to an agent process." : process.stopUnavailableReason
            return OperationsRuntimeListener(
                id: process.id, name: process.name, framework: process.framework,
                port: process.port, pid: process.pid, parentPID: process.parentPID,
                identity: process.identity, stopUnavailableReason: reason
            )
        }.sorted { ($0.port, $0.pid) < ($1.port, $1.pid) }

        var seenAgents = Set<String>()
        let scopedAgents = agents.compactMap { agent -> OperationsRuntimeAgent? in
            guard agent.kind == .work, belongs(agent.projectFolder), let pid = agent.pid, pid > 1,
                  agent.identity?.ownerUID == getuid(), seenAgents.insert(agent.id).inserted else { return nil }
            return .init(id: agent.id, name: agent.title, provider: agent.provider, pid: pid)
        }.sorted { ($0.name, $0.pid) < ($1.name, $1.pid) }
        return .init(listeners: rows, agents: scopedAgents)
    }
}
