import Darwin
import Foundation

enum OWNRuntimeProvider: String, Equatable, Hashable, Sendable {
    case codexCLI, antigravityCLI, antigravityACP, antigravityDesktop, antigravityLanguageServer
    case claudeCLI, claudeDesktop, hostedGeminiAgent, hostedDot, unknownMCPClient
}

enum OWNRuntimeProvenance: String, Equatable, Sendable {
    /// Kernel process identity and recognized executable path; not a session API.
    case localExecutable
    /// Explicit owner-registered native executable; not verified provider login.
    case registeredExecutable
    /// Actual metadata from a supported, scoped provider session adapter.
    case adapterSession
    /// Owner's profile label bound to an exact authenticated OAuth client alias.
    case ownerRegisteredConnector
    /// Authenticated request telemetry, but unknown provider/product.
    case unclassifiedConnector
}

enum OWNRuntimeState: String, Equatable, Sendable {
    case processPresent, requestObserved, active, idle, paused, blocked, done, unknown
}

enum OWNRuntimeQuota: String, Equatable, Sendable { case available, exhausted, unknown }

struct OWNRuntimeProcessKey: Hashable, Sendable {
    let pid: Int32
    let identity: ProcessIdentity
    var stableID: String {
        "pid:\(pid):\(identity.ownerUID):\(identity.startTimeSeconds):\(identity.startTimeMicroseconds)"
    }
}

/// Input by the owner/configured adapter, not a discovered arbitrary filename.
struct OWNRuntimeExecutableRegistration: Sendable {
    let canonicalPath: String
    let provider: OWNRuntimeProvider
}

/// Kernel-only observation. No command-line arguments, process environment,
/// provider credentials, transcript, or arbitrary repository data is read.
struct OWNRuntimeKernelObservation: Equatable, Sendable {
    let identity: ProcessIdentity
    let parentPID: Int32
    let executablePath: String
    let cwd: URL?
}

struct OWNRuntimeProcessObservation: Equatable, Sendable {
    let key: OWNRuntimeProcessKey
    let parentPID: Int32
    let provider: OWNRuntimeProvider
    let provenance: OWNRuntimeProvenance
    let cwd: URL?
    let observedAt: Date
}

/// Registered worktree and already available repository metadata. The registry
/// neither calls git nor walks upward from an unregistered process directory.
struct OWNRuntimeRegisteredWorkspace: Equatable, Sendable {
    let id: UUID
    let root: URL
    let branch: String?
    let metadataObservedAt: Date?

    init(id: UUID, root: URL, branch: String?, metadataObservedAt: Date?) {
        self.id = id
        self.root = root
        self.branch = branch
        self.metadataObservedAt = metadataObservedAt
    }

    init(id: UUID, snapshot: OperationsWorkspaceSnapshot, observedAt: Date) {
        self.init(id: id, root: snapshot.root, branch: snapshot.branch, metadataObservedAt: observedAt)
    }
}

struct OWNRuntimeWorkspaceReference: Equatable, Sendable {
    let id: UUID
    let root: URL
    let branch: String?
    /// Non-nil means branch metadata exists; nil branch may then mean detached.
    let metadataObservedAt: Date?
}

/// Only an owner-verified profile binding, never an MCP DCR display name.
struct OWNRuntimeHostedBinding: Equatable, Sendable {
    let profileID: UUID
    let deviceID: UUID
    let provider: OWNRuntimeProvider
    let actorAlias: String
}

/// No provider session adapter is implemented by this registry. These typed
/// observations are for explicit future/current supported adapter consumers;
/// a PID alone must never be converted to one.
struct OWNRuntimeAdapterSession: Equatable, Sendable {
    enum Source: String, Sendable { case codexCLIAdapter, agyCLIAdapter, agyACPAdapter }
    let source: Source
    let process: OWNRuntimeProcessKey
    let sessionID: String
    let parentSessionID: String?
    let observedAt: Date
    let state: OWNRuntimeState
    let quota: OWNRuntimeQuota
    /// Set only when the adapter has an explicit board-launched task binding.
    let taskID: String?
    let taskRevision: Int?
    let actorAlias: String?
}

struct OWNRuntimeTaskReference: Equatable, Sendable {
    enum Relation: String, Sendable { case assignedParticipant, claimedParticipant, completedParticipant, exactSessionBinding }
    let taskID: String
    let revision: Int
    let relation: Relation
    let activeLeaseUntil: Date?
}

struct OWNAgentRuntimeRecord: Equatable, Identifiable, Sendable {
    let id: String
    let deviceID: UUID
    let provider: OWNRuntimeProvider
    let provenance: OWNRuntimeProvenance
    let state: OWNRuntimeState
    let quota: OWNRuntimeQuota
    let process: OWNRuntimeProcessKey?
    let parentRuntimeID: String?
    let sessionID: String?
    let actorAlias: String?
    let profileID: UUID?
    let lastObservedAt: Date?
    /// Request count is not a provider session state. Nil means no fresh bridge proof.
    let activeMCPRequests: Int?
    let workspace: OWNRuntimeWorkspaceReference?
    let tasks: [OWNRuntimeTaskReference]
}

/// Builds the read-only native process inventory using the existing local
/// scanner's ps format, canonical executable classification and cwd helper.
/// The injectable reduction is also usable with a pre-existing ps snapshot.
enum OWNRuntimeProcessInventory {
    static func scan(registeredExecutables: [OWNRuntimeExecutableRegistration] = []) -> [OWNRuntimeProcessObservation] {
        scanVerified(registeredExecutables: registeredExecutables) ?? []
    }

    static func scanVerified(registeredExecutables: [OWNRuntimeExecutableRegistration] = []) -> [OWNRuntimeProcessObservation]? {
        let before = Date()
        let result = Shell.run("/bin/ps", ["-U", String(getuid()), "-ww", "-o", "pid=,ppid=,comm="])
        let samples = AgentActivityScanner.samples(result.output)
        guard result.status == 0, !samples.isEmpty else { return nil }
        return observe(samples: samples, ownerUID: getuid(),
                       observedBefore: before, registeredExecutables: registeredExecutables,
                       inspect: kernelObserve)
    }

    static func observe(
        samples: [AgentActivityScanner.Sample],
        ownerUID: UInt32,
        observedBefore: Date,
        registeredExecutables: [OWNRuntimeExecutableRegistration] = [],
        inspect: (Int32) -> OWNRuntimeKernelObservation?
    ) -> [OWNRuntimeProcessObservation] {
        guard samples.count <= 8_192 else { return [] }
        let registrations = Dictionary(grouping: registeredExecutables.filter {
            ($0.provider == .antigravityCLI || $0.provider == .codexCLI)
                && $0.canonicalPath.hasPrefix("/") && !$0.canonicalPath.contains("/../")
                && URL(fileURLWithPath: $0.canonicalPath).standardizedFileURL.path == $0.canonicalPath
        }, by: \.canonicalPath)
        var seen = Set<Int32>()
        var results = [OWNRuntimeProcessObservation]()
        let before = observedBefore.timeIntervalSince1970
        guard before.isFinite, before > 0 else { return [] }

        for sample in samples {
            guard sample.pid > 1, seen.insert(sample.pid).inserted,
                  sample.possiblyRuntime || sample.name == "agy" ||
                    registrations[sample.executable] != nil ||
                    registrations.keys.contains(where: { URL(fileURLWithPath: $0).lastPathComponent == sample.name }),
                  let kernel = inspect(sample.pid), kernel.identity.ownerUID == ownerUID,
                  kernel.parentPID == sample.parent,
                  AgentActivityScanner.matchesExecutable(reported: sample, canonical: kernel.executablePath),
                  kernel.identity.startTimeSeconds > 0, kernel.identity.startTimeMicroseconds < 1_000_000,
                  Double(kernel.identity.startTimeSeconds) + Double(kernel.identity.startTimeMicroseconds) / 1_000_000 <= before
            else { continue }

            let canonical = sample.resolving(to: kernel.executablePath)
            let provider: OWNRuntimeProvider
            let provenance: OWNRuntimeProvenance
            if let known = canonical.runtimeProvider {
                provenance = .localExecutable
                switch known {
                case .codex: provider = .codexCLI
                case .antigravity: provider = .antigravityLanguageServer
                case .antigravityDesktop: provider = .antigravityDesktop
                case .claudeCode: provider = .claudeCLI
                case .claudeDesktop: provider = .claudeDesktop
                }
            } else if let explicit = registrations[kernel.executablePath], explicit.count == 1, let first = explicit.first {
                provider = first.provider
                provenance = .registeredExecutable
            } else { continue }
            results.append(.init(key: .init(pid: sample.pid, identity: kernel.identity), parentPID: kernel.parentPID,
                                 provider: provider, provenance: provenance, cwd: kernel.cwd, observedAt: observedBefore))
        }
        return results
    }

    private static func kernelObserve(_ pid: Int32) -> OWNRuntimeKernelObservation? {
        // Sample start and parent around the canonical path and cwd lookup,
        // refusing a recycled PID even if a replacement has the same basename.
        func parent() -> Int32? {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
                  info.pbi_pid == UInt32(exactly: pid) else { return nil }
            return Int32(exactly: info.pbi_ppid)
        }
        func path() -> String? {
            var bytes = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
            let capacity = UInt32(bytes.count)
            let n = bytes.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, capacity) }
            guard n > 0 else { return nil }
            return String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        guard let first = ProcessIdentityReader.read(pid: pid), let ppid = parent(), let executable = path() else { return nil }
        let cwd = AgentActivityScanner.workingDirectory(pid)
        guard ProcessIdentityReader.read(pid: pid) == first, parent() == ppid, path() == executable else { return nil }
        return .init(identity: first, parentPID: ppid, executablePath: executable, cwd: cwd)
    }
}

/// Reads only branch metadata for explicitly saved Dev projects that contain
/// an observed runtime. No repository-wide traversal, status scan, hooks, or remote Git.
enum OWNRuntimeWorkspaceInventory {
    static func read(projects: [ManualProject], observations: [OWNRuntimeProcessObservation]) -> [OWNRuntimeRegisteredWorkspace] {
        let directories = observations.compactMap(\.cwd).map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
        guard !directories.isEmpty else { return [] }
        let now = Date()
        var roots = Set<String>()
        return projects.prefix(64).compactMap { project in
            guard project.cwd.hasPrefix("/"),
                  OperationsWorkspaceSource.hasGitRepository(at: project.cwd) else { return nil }
            let selected = URL(fileURLWithPath: project.cwd, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
            guard directories.contains(where: { $0 == selected.path || $0.hasPrefix(selected.path + "/") }),
                  let root = try? OperationsWorkspaceSource.workingTree(at: selected),
                  root.isFileURL else { return nil }
            let canonical = root.standardizedFileURL.resolvingSymlinksInPath()
            guard canonical.path != "/", canonical.path != FileManager.default.homeDirectoryForCurrentUser.path,
                  directories.contains(where: { $0 == canonical.path || $0.hasPrefix(canonical.path + "/") }),
                  roots.insert(canonical.path).inserted else { return nil }
            guard let (data, status) = try? OperationsWorkspaceSource.git(["symbolic-ref", "--quiet", "--short", "HEAD"], at: canonical) else {
                return .init(id: project.id, root: canonical, branch: nil, metadataObservedAt: nil)
            }
            if status == 0, data.count <= 1024, data.last == 10,
               let name = String(data: data.dropLast(), encoding: .utf8),
               !name.isEmpty, !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
                return .init(id: project.id, root: canonical, branch: name, metadataObservedAt: now)
            }
            if status == 1, let (_, verify) = try? OperationsWorkspaceSource.git(["rev-parse", "--verify", "HEAD"], at: canonical), verify == 0 {
                return .init(id: project.id, root: canonical, branch: nil, metadataObservedAt: now)
            }
            return .init(id: project.id, root: canonical, branch: nil, metadataObservedAt: nil)
        }
    }
}

enum OWNAgentRuntimeRegistry {
    static func project(
        deviceID: UUID, processes: [OWNRuntimeProcessObservation],
        workspaces: [OWNRuntimeRegisteredWorkspace] = [],
        adapterSessions: [OWNRuntimeAdapterSession] = [],
        hostedBindings: [OWNRuntimeHostedBinding] = [],
        bridgeActivity: MCPActivityDocument? = nil,
        verifiedBridgeRunning: Bool = false,
        board: OWNTaskBoardDocument? = nil,
        boardVerifiedCurrent: Bool = false,
        now: Date = Date()
    ) -> [OWNAgentRuntimeRecord] {
        let timestamp = now.timeIntervalSince1970
        guard timestamp.isFinite, timestamp >= 0 else { return [] }
        let board = boardVerifiedCurrent ? board?.validated(now: timestamp) : nil
        let prefix = deviceID.uuidString.lowercased() + ":"
        let processGroups = Dictionary(grouping: processes, by: { $0.key.pid })
        // A PID cannot identify multiple current runtime instances.
        let validProcesses = processGroups.values.filter { $0.count == 1 }.compactMap(\.first)
            .filter { $0.observedAt.timeIntervalSince1970.isFinite && $0.observedAt <= now }
        let parentByPID = Dictionary(uniqueKeysWithValues: validProcesses.map { ($0.key.pid, $0) })
        let sessionGroups = Dictionary(grouping: adapterSessions, by: \.process)
        let seenSessionIDs = Dictionary(grouping: adapterSessions, by: { "\($0.source.rawValue):\($0.sessionID)" })
        let verifiedSessions: [String: OWNRuntimeAdapterSession] = Dictionary(uniqueKeysWithValues: seenSessionIDs.compactMap { key, candidates in
            guard candidates.count == 1, let session = candidates.first,
                  let process = parentByPID[session.process.pid], process.key == session.process,
                  validSession(session, process: process, now: now) else { return nil }
            return (key, session)
        })
        func safeSessionParent(_ session: OWNRuntimeAdapterSession) -> String? {
            let id = "\(session.source.rawValue):\(session.sessionID)"
            guard let parent = session.parentSessionID.map({ "\(session.source.rawValue):\($0)" }),
                  verifiedSessions[parent] != nil else { return nil }
            var cursor: String? = parent
            var visited = Set([id])
            while let key = cursor {
                guard visited.insert(key).inserted, let current = verifiedSessions[key] else { return nil }
                cursor = current.parentSessionID.map { "\(current.source.rawValue):\($0)" }
            }
            return prefix + "session:" + parent
        }
        var records = [OWNAgentRuntimeRecord]()

        for process in validProcesses {
            let baseID = prefix + process.key.stableID
            let processFresh = now.timeIntervalSince(process.observedAt) <= 30
            let parent = parentByPID[process.parentPID].flatMap { parent -> String? in
                let p = parent.key.identity
                let c = process.key.identity
                guard parent.key != process.key, parent.key.identity.ownerUID == c.ownerUID,
                      (p.startTimeSeconds, p.startTimeMicroseconds) <= (c.startTimeSeconds, c.startTimeMicroseconds) else { return nil }
                return prefix + parent.key.stableID
            }
            let workspace = workspaceMatch(process.cwd, workspaces: workspaces, now: now)
            // A runtime row always states only process presence, even when one
            // or more actual adapter sessions are separately observed.
            records.append(.init(id: baseID, deviceID: deviceID, provider: process.provider, provenance: process.provenance,
                                 state: processFresh ? .processPresent : .unknown, quota: .unknown, process: process.key, parentRuntimeID: parent,
                                 sessionID: nil, actorAlias: nil, profileID: nil, lastObservedAt: process.observedAt, activeMCPRequests: nil,
                                 workspace: workspace, tasks: []))

            let current = (sessionGroups[process.key] ?? []).filter { session in
                let key = "\(session.source.rawValue):\(session.sessionID)"
                return verifiedSessions[key] == session
            }
            for session in current {
                let id = prefix + "session:\(session.source.rawValue):\(session.sessionID)"
                let provider: OWNRuntimeProvider = session.source == .agyACPAdapter ? .antigravityACP : process.provider
                let fresh = processFresh && now.timeIntervalSince(session.observedAt) <= 120
                let sessionParent = safeSessionParent(session)
                let task = sessionTask(session, board: board, now: timestamp)
                records.append(.init(id: id, deviceID: deviceID, provider: provider, provenance: .adapterSession,
                                     state: fresh ? session.state : .unknown, quota: fresh ? session.quota : .unknown,
                                     process: process.key, parentRuntimeID: sessionParent ?? baseID,
                                     sessionID: session.sessionID, actorAlias: session.actorAlias, profileID: nil,
                                     lastObservedAt: session.observedAt, activeMCPRequests: nil,
                                     workspace: workspace, tasks: task.map { [$0] } ?? []))
            }
        }

        // The bridge proves MCP request observations, not a persistent product
        // session, provider identity, or provider quota. Only the owner profile
        // tells us which configured agent alias this row represents.
        let activity = bridgeActivity?.validated(now: timestamp)
        let bridgeFresh = verifiedBridgeRunning && activity.map { timestamp - $0.updatedAt <= 30 && $0.updatedAt <= timestamp } == true
        let active = bridgeFresh ? Dictionary(grouping: (activity?.active ?? []).filter { $0.startedAt <= timestamp }, by: \.clientID) : [:]
        let clients = Dictionary(uniqueKeysWithValues: (activity?.clients ?? []).filter {
            $0.kind == .oauth && validAlias($0.id)
        }.map { ($0.id, $0) })
        let bindings = Dictionary(grouping: hostedBindings.filter {
            $0.deviceID == deviceID && validAlias($0.actorAlias)
                && ($0.provider == .hostedGeminiAgent || $0.provider == .hostedDot)
        }, by: \.actorAlias)
        let profileCounts = Dictionary(grouping: hostedBindings, by: \.profileID)
        let aliases = Set(clients.keys).union(bindings.keys)
        for alias in aliases.sorted() {
            let bound = bindings[alias].flatMap { matches -> OWNRuntimeHostedBinding? in
                guard matches.count == 1, let only = matches.first, profileCounts[only.profileID]?.count == 1 else { return nil }
                return only
            }
            let seen = clients[alias].flatMap { $0.lastSeen <= timestamp ? Date(timeIntervalSince1970: $0.lastSeen) : nil }
            let links = participantTasks(alias, board: board, now: timestamp)
            records.append(.init(id: prefix + "oauth:\(alias)", deviceID: deviceID, provider: bound?.provider ?? .unknownMCPClient,
                                 provenance: bound == nil ? .unclassifiedConnector : .ownerRegisteredConnector,
                                 state: seen == nil || !bridgeFresh ? .unknown : .requestObserved,
                                 quota: .unknown, process: nil, parentRuntimeID: nil, sessionID: nil,
                                 actorAlias: alias, profileID: bound?.profileID, lastObservedAt: seen,
                                 activeMCPRequests: bridgeFresh ? active[alias, default: []].count : nil,
                                 workspace: nil, tasks: links))
        }
        return records.sorted { $0.id < $1.id }
    }

    private static func validSession(_ session: OWNRuntimeAdapterSession, process: OWNRuntimeProcessObservation, now: Date) -> Bool {
        guard validOpaque(session.sessionID),
              session.parentSessionID.map({ validOpaque($0) && $0 != session.sessionID }) ?? true,
              session.actorAlias.map(validAlias) ?? true,
              session.observedAt.timeIntervalSince1970.isFinite, session.observedAt <= now,
              session.observedAt.timeIntervalSince1970 >= Double(process.key.identity.startTimeSeconds),
              [.active, .idle, .paused, .blocked, .done, .unknown].contains(session.state) else { return false }
        switch session.source {
        case .codexCLIAdapter: return process.provider == .codexCLI
        case .agyCLIAdapter, .agyACPAdapter: return process.provider == .antigravityCLI
        }
    }

    private static func workspaceMatch(_ cwd: URL?, workspaces: [OWNRuntimeRegisteredWorkspace], now: Date) -> OWNRuntimeWorkspaceReference? {
        guard let cwd, cwd.isFileURL else { return nil }
        let path = cwd.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let matches = workspaces.filter { workspace in
            guard workspace.root.isFileURL else { return false }
            let root = workspace.root.standardizedFileURL
            guard root.path != "/", root.path == root.resolvingSymlinksInPath().path else { return false }
            let components = root.pathComponents
            return path.starts(with: components)
        }.sorted { $0.root.pathComponents.count > $1.root.pathComponents.count }
        guard let selected = matches.first,
              matches.dropFirst().first?.root.pathComponents.count != selected.root.pathComponents.count else { return nil }
        let observed = selected.metadataObservedAt.flatMap { $0 <= now && $0.timeIntervalSince1970.isFinite ? $0 : nil }
        let branch = observed == nil ? nil : selected.branch.flatMap { validBranch($0) ? $0 : nil }
        return .init(id: selected.id, root: selected.root.standardizedFileURL, branch: branch, metadataObservedAt: observed)
    }

    private static func participantTasks(_ alias: String, board: OWNTaskBoardDocument?, now: Double) -> [OWNRuntimeTaskReference] {
        (board?.tasks ?? []).compactMap { task in
            if task.status == .done, task.completedBy == alias {
                return .init(taskID: task.id, revision: task.revision, relation: .completedParticipant, activeLeaseUntil: nil)
            }
            if task.claimedBy == alias, task.hasActiveLease(now: now), let lease = task.leaseUntil {
                return .init(taskID: task.id, revision: task.revision, relation: .claimedParticipant, activeLeaseUntil: Date(timeIntervalSince1970: lease))
            }
            if task.status != .done, task.assignedTo == alias {
                return .init(taskID: task.id, revision: task.revision, relation: .assignedParticipant, activeLeaseUntil: nil)
            }
            return nil
        }.sorted { $0.taskID < $1.taskID }
    }

    private static func sessionTask(_ session: OWNRuntimeAdapterSession, board: OWNTaskBoardDocument?, now: Double) -> OWNRuntimeTaskReference? {
        guard let id = session.taskID, let revision = session.taskRevision, let alias = session.actorAlias,
              let task = board?.tasks.first(where: { $0.id == id && $0.revision == revision }),
              task.claimedBy == alias, task.hasActiveLease(now: now), let lease = task.leaseUntil else { return nil }
        return .init(taskID: id, revision: revision, relation: .exactSessionBinding, activeLeaseUntil: Date(timeIntervalSince1970: lease))
    }

    private static func validAlias(_ value: String) -> Bool {
        value.utf8.count == 24 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func validOpaque(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private static func validBranch(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 256 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 47, 95].contains($0)
        }
    }
}
