import Darwin
import Foundation

enum ProcessNodeRole: String, Hashable, Sendable {
    case app
    case agent
    case languageServer
    case mcpBridge
    case devServer
    case service
    case simulator
    case helper
    case tool
    case system

    var title: String {
        switch self {
        case .app: "App"
        case .agent: "Agent"
        case .languageServer: "Language Server"
        case .mcpBridge: "MCP Bridge"
        case .devServer: "Dev Server"
        case .service: "Service"
        case .simulator: "Simulator"
        case .helper: "Helper"
        case .tool: "Tool"
        case .system: "System"
        }
    }

    var isProtectedByDefault: Bool {
        switch self {
        case .system, .app, .agent, .languageServer, .mcpBridge:
            true
        case .devServer, .service, .simulator, .helper, .tool:
            false
        }
    }
}

struct ProcessPort: Identifiable, Equatable, Hashable, Sendable {
    var id: String { "\(pid):\(port)" }
    let port: Int
    let host: String
    let pid: Int32
    let kind: ProcessKind
    let framework: String
    let name: String

    var urlString: String { "http://localhost:\(port)" }
}

enum ProcessAnomalyKind: String, Hashable, Sendable {
    case highSwapPressure
    case runawayRAM
    case growingRAM
    case orphanPortListener
    case duplicateDevServer

    var title: String {
        switch self {
        case .highSwapPressure: "High swap"
        case .runawayRAM: "High RAM"
        case .growingRAM: "RAM growing"
        case .orphanPortListener: "Orphan port"
        case .duplicateDevServer: "Duplicate server"
        }
    }
}

enum AnomalySeverity: Int, Comparable, Hashable, Sendable {
    case warning = 1
    case critical = 2

    static func < (lhs: AnomalySeverity, rhs: AnomalySeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

struct ProcessAnomaly: Identifiable, Equatable, Sendable {
    let id: String
    let kind: ProcessAnomalyKind
    let severity: AnomalySeverity
    let title: String
    let detail: String
    var targetPID: Int32? = nil
    var targetPort: Int? = nil
    var workspaceRoot: String? = nil
    var reclaimableBytes: UInt64? = nil
}

struct WorkspaceLinkSummary: Identifiable, Equatable, Sendable {
    var id: String { rootPath }
    let rootPath: String
    let name: String
    let ports: [Int]
    let devServerPIDs: [Int32]
    let agentPIDs: [Int32]
    let processCount: Int
    let totalMemoryBytes: UInt64
    let totalCPU: Double
}

struct CascadeTarget: Identifiable, Equatable, Sendable {
    var id: Int32 { pid }
    let pid: Int32
    let name: String
    let role: ProcessNodeRole
    let memoryBytes: UInt64
    let ports: [Int]
    let reason: String?
}

struct CascadeStopPlan: Identifiable, Equatable, Sendable {
    var id: Int32 { rootPID }
    let rootPID: Int32
    let rootName: String
    let expectedIdentity: ProcessIdentity
    let includedProcesses: [CascadeTarget]
    let skippedProtected: [CascadeTarget]
    let estimatedReclaimBytes: UInt64
    let affectedPorts: [Int]
    let displayedPIDs: [Int32]
}

struct ProcessNode: Identifiable, Equatable, Sendable {
    var id: Int32 { pid }
    let pid: Int32
    let parentPID: Int32
    let processGroupID: Int32
    let ownerUID: UInt32
    let name: String
    let role: ProcessNodeRole
    let executablePath: String?
    let appBundlePath: String?
    let cwd: String?
    let workspaceRoot: String?
    let workspaceName: String?
    let framework: String?
    let selfCPU: Double
    let selfMemoryBytes: UInt64
    let rolledCPU: Double
    let rolledMemoryBytes: UInt64
    let uptime: String
    let listeningPorts: [ProcessPort]
    let rolledPorts: [Int]
    let children: [ProcessNode]
    let descendantCount: Int
    let identity: ProcessIdentity?
    let isProtected: Bool
    let stopUnavailableReason: String?
    let anomalyFlags: [ProcessAnomalyKind]
    let growthBytes: Int64

    var canStop: Bool {
        stopUnavailableReason == nil && identity != nil && !isProtected && pid > 1 && pid != getpid()
    }

    var selfMemoryMegabytes: Double { Double(selfMemoryBytes) / 1_048_576 }
    var rolledMemoryMegabytes: Double { Double(rolledMemoryBytes) / 1_048_576 }
    var normalizedSelfCPUPercent: Double {
        let cores = Double(max(1, ProcessInfo.processInfo.activeProcessorCount))
        return min(max(selfCPU / cores, 0), 100)
    }
    var normalizedRolledCPUPercent: Double {
        let cores = Double(max(1, ProcessInfo.processInfo.activeProcessorCount))
        return min(max(rolledCPU / cores, 0), 100)
    }
    var hasChildren: Bool { !children.isEmpty }
    var isOrphanListener: Bool {
        !listeningPorts.isEmpty && parentPID == 1 && (role == .devServer || role == .tool)
    }

    func sortedChildren(by order: ProcessTreeSortOrder, ascending: Bool) -> [ProcessNode] {
        children.sorted { lhs, rhs in
            ProcessNode.compare(lhs, rhs, by: order, ascending: ascending)
        }
    }

    static func compare(_ lhs: ProcessNode, _ rhs: ProcessNode, by order: ProcessTreeSortOrder, ascending: Bool) -> Bool {
        switch order {
        case .ram:
            if lhs.rolledMemoryBytes != rhs.rolledMemoryBytes {
                return ascending ? lhs.rolledMemoryBytes < rhs.rolledMemoryBytes : lhs.rolledMemoryBytes > rhs.rolledMemoryBytes
            }
            if lhs.rolledCPU != rhs.rolledCPU {
                return lhs.rolledCPU > rhs.rolledCPU
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        case .cpu:
            if lhs.rolledCPU != rhs.rolledCPU {
                return ascending ? lhs.rolledCPU < rhs.rolledCPU : lhs.rolledCPU > rhs.rolledCPU
            }
            if lhs.rolledMemoryBytes != rhs.rolledMemoryBytes {
                return lhs.rolledMemoryBytes > rhs.rolledMemoryBytes
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        case .ports:
            let lPort = lhs.rolledPorts.first ?? Int.max
            let rPort = rhs.rolledPorts.first ?? Int.max
            if lPort != rPort {
                return ascending ? lPort < rPort : lPort > rPort
            }
            return lhs.rolledMemoryBytes > rhs.rolledMemoryBytes
        case .name:
            let cmp = lhs.name.localizedStandardCompare(rhs.name)
            if cmp != .orderedSame {
                return ascending ? cmp == .orderedAscending : cmp == .orderedDescending
            }
            return lhs.rolledMemoryBytes > rhs.rolledMemoryBytes
        }
    }
}

enum ProcessTreeSortOrder: String, CaseIterable, Identifiable, Sendable {
    case ram = "RAM"
    case cpu = "CPU"
    case ports = "Ports"
    case name = "Name"

    var id: Self { self }
}

struct ProcessGraphSnapshot: Equatable, Sendable {
    let sampledAt: Date
    let roots: [ProcessNode]
    let nodesByPID: [Int32: ProcessNode]
    let portOwners: [Int: Int32]
    let workspaces: [WorkspaceLinkSummary]
    let anomalies: [ProcessAnomaly]
    let totalTrackedProcesses: Int
    let swapUsage: SwapUsage?

    static let empty = ProcessGraphSnapshot(
        sampledAt: .distantPast,
        roots: [],
        nodesByPID: [:],
        portOwners: [:],
        workspaces: [],
        anomalies: [],
        totalTrackedProcesses: 0,
        swapUsage: nil
    )

    var allPortsCount: Int { portOwners.count }
    var anomalyCount: Int { anomalies.count }
    var hasCriticalAnomaly: Bool { anomalies.contains { $0.severity == .critical } }

    func sortedRoots(by order: ProcessTreeSortOrder, ascending: Bool) -> [ProcessNode] {
        roots.sorted { ProcessNode.compare($0, $1, by: order, ascending: ascending) }
    }

    /// Returns ancestor PIDs from outermost root down to parent of `pid` (excludes `pid`).
    func ancestorChain(of pid: Int32) -> [Int32] {
        var chain: [Int32] = []
        var visited = Set<Int32>([pid])
        var cursor = nodesByPID[pid]?.parentPID ?? 0
        while cursor > 1, visited.insert(cursor).inserted, let parent = nodesByPID[cursor] {
            chain.append(cursor)
            cursor = parent.parentPID
        }
        return chain.reversed()
    }

    /// Builds a verified cascade-stop preview separating stoppable targets from protected children.
    func cascadePlan(for pid: Int32) -> CascadeStopPlan? {
        guard let root = nodesByPID[pid], root.canStop, let identity = root.identity else { return nil }
        var included: [CascadeTarget] = []
        var skipped: [CascadeTarget] = []

        func walk(_ node: ProcessNode, isRoot: Bool) {
            if isRoot || node.canStop {
                included.append(CascadeTarget(
                    pid: node.pid,
                    name: node.name,
                    role: node.role,
                    memoryBytes: node.selfMemoryBytes,
                    ports: node.listeningPorts.map(\.port).sorted(),
                    reason: nil
                ))
            } else {
                skipped.append(CascadeTarget(
                    pid: node.pid,
                    name: node.name,
                    role: node.role,
                    memoryBytes: node.selfMemoryBytes,
                    ports: node.listeningPorts.map(\.port).sorted(),
                    reason: node.stopUnavailableReason ?? "Protected process"
                ))
            }
            for child in node.children {
                walk(child, isRoot: false)
            }
        }

        walk(root, isRoot: true)
        let reclaim = included.reduce(UInt64(0)) { partial, target in
            partial.addingReportingOverflow(target.memoryBytes).partialValue
        }
        let ports = Array(Set(included.flatMap(\.ports))).sorted()
        return CascadeStopPlan(
            rootPID: root.pid,
            rootName: root.name,
            expectedIdentity: identity,
            includedProcesses: included,
            skippedProtected: skipped,
            estimatedReclaimBytes: reclaim,
            affectedPorts: ports,
            displayedPIDs: included.map(\.pid).sorted()
        )
    }

    /// Returns verified stoppable memory-reclaim candidates (orphan listeners, duplicate servers, heavy tools).
    /// Never includes apps, editors, agent runtimes, or system processes.
    func reclaimCandidates(limit: Int = 5) -> [ProcessNode] {
        nodesByPID.values
            .filter { node in
                guard node.canStop else { return false }
                if node.anomalyFlags.contains(.orphanPortListener) { return true }
                if node.anomalyFlags.contains(.duplicateDevServer) { return true }
                if node.anomalyFlags.contains(.runawayRAM) || node.anomalyFlags.contains(.growingRAM) { return true }
                return false
            }
            .sorted { lhs, rhs in
                if lhs.rolledMemoryBytes != rhs.rolledMemoryBytes {
                    return lhs.rolledMemoryBytes > rhs.rolledMemoryBytes
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            .prefix(limit)
            .map { $0 }
    }

    /// Resolves the ProcessNode owning a running GUI `.app` by PID or enclosing `.app` bundle path.
    func node(forAppPID pid: Int32, bundlePath: String?) -> ProcessNode? {
        if let direct = nodesByPID[pid] { return direct }
        guard let bundlePath else { return nil }
        let normalized = URL(fileURLWithPath: bundlePath).standardizedFileURL.path
        return roots.first { $0.appBundlePath == normalized }
            ?? nodesByPID.values.first { $0.appBundlePath == normalized && $0.role == .app }
    }

    func flatNodes(sortedBy order: ProcessTreeSortOrder, ascending: Bool) -> [ProcessNode] {
        nodesByPID.values.sorted { lhs, rhs in
            switch order {
            case .ram:
                if lhs.selfMemoryBytes != rhs.selfMemoryBytes {
                    return ascending ? lhs.selfMemoryBytes < rhs.selfMemoryBytes : lhs.selfMemoryBytes > rhs.selfMemoryBytes
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .cpu:
                if lhs.selfCPU != rhs.selfCPU {
                    return ascending ? lhs.selfCPU < rhs.selfCPU : lhs.selfCPU > rhs.selfCPU
                }
                return lhs.selfMemoryBytes > rhs.selfMemoryBytes
            case .ports:
                let lPort = lhs.listeningPorts.first?.port ?? Int.max
                let rPort = rhs.listeningPorts.first?.port ?? Int.max
                if lPort != rPort { return ascending ? lPort < rPort : lPort > rPort }
                return lhs.selfMemoryBytes > rhs.selfMemoryBytes
            case .name:
                let cmp = lhs.name.localizedStandardCompare(rhs.name)
                if cmp != .orderedSame { return ascending ? cmp == .orderedAscending : cmp == .orderedDescending }
                return lhs.selfMemoryBytes > rhs.selfMemoryBytes
            }
        }
    }
}

struct ProcessGraphRawEntry: Sendable {
    let pid: Int32
    let parentPID: Int32
    let processGroupID: Int32
    let ownerUID: UInt32
    let cpuPercent: Double
    let memoryBytes: UInt64
    let uptime: String
    let command: String
    let executablePath: String?
    let cwd: String?
    let workspaceRoot: String?
    let identity: ProcessIdentity?
    let listeningPorts: [ProcessPort]
    let isProtectedOverride: Bool?
}

/// Pure, deterministic builder for unit/self-tests and live macOS scans.
enum ProcessGraphBuilder {
    static let runawayRAMThresholdBytes: UInt64 = 2 * 1_073_741_824
    static let criticalRAMThresholdBytes: UInt64 = 4 * 1_073_741_824
    static let growthThresholdBytes: Int64 = 250 * 1_048_576
    static let growthThresholdRatio: Double = 0.25
    static let swapWarningRatio: Double = 0.60
    static let swapCriticalRatio: Double = 0.85
    static let swapWarningAbsoluteBytes: UInt64 = 2 * 1_073_741_824
    static let swapCriticalAbsoluteBytes: UInt64 = 3_584 * 1_048_576

    struct MemoryHistoryKey: Hashable, Sendable {
        let pid: Int32
        let startSeconds: UInt64
    }

    static func build(
        entries: [ProcessGraphRawEntry],
        observerPID: Int32,
        observerUID: UInt32,
        swapUsage: SwapUsage?,
        previousMemory: [MemoryHistoryKey: UInt64] = [:],
        sampledAt: Date = Date(),
        includeAllNodes: Bool = false
    ) -> (snapshot: ProcessGraphSnapshot, nextMemory: [MemoryHistoryKey: UInt64]) {
        let byPID = Dictionary(entries.filter { $0.pid > 1 && $0.pid != observerPID }.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        var childrenByParent: [Int32: [Int32]] = [:]
        for entry in byPID.values where byPID[entry.parentPID] != nil && entry.parentPID != entry.pid {
            childrenByParent[entry.parentPID, default: []].append(entry.pid)
        }

        // Compute memory growth strictly keyed by (pid, startTimeSeconds) to avoid PID reuse bugs.
        var nextMemory: [MemoryHistoryKey: UInt64] = [:]
        var growthByPID: [Int32: Int64] = [:]
        for entry in byPID.values {
            if let start = entry.identity?.startTimeSeconds, start > 0 {
                let key = MemoryHistoryKey(pid: entry.pid, startSeconds: start)
                nextMemory[key] = entry.memoryBytes
                if let prev = previousMemory[key], entry.memoryBytes > prev {
                    let delta = Int64(entry.memoryBytes - prev)
                    let ratio = prev > 0 ? Double(delta) / Double(prev) : 0
                    if delta >= growthThresholdBytes && ratio >= growthThresholdRatio {
                        growthByPID[entry.pid] = delta
                    }
                }
            }
        }

        // First classify raw metadata (role, bundle, workspace, protection) per PID.
        struct Classified {
            let name: String
            let role: ProcessNodeRole
            let appBundlePath: String?
            let framework: String?
            let workspaceName: String?
            let isProtected: Bool
            let stopUnavailableReason: String?
        }

        var classified: [Int32: Classified] = [:]
        for entry in byPID.values {
            let info = classify(entry: entry, observerPID: observerPID, observerUID: observerUID)
            classified[entry.pid] = Classified(
                name: info.name,
                role: info.role,
                appBundlePath: info.appBundlePath,
                framework: info.framework,
                workspaceName: info.workspaceName,
                isProtected: info.isProtected,
                stopUnavailableReason: info.stopUnavailableReason
            )
        }

        // Determine which PIDs matter for the tree: keep interesting nodes + all their ancestors so real nesting stays intact.
        var included = Set<Int32>()
        if includeAllNodes {
            included = Set(byPID.keys)
        } else {
            for entry in byPID.values {
                guard let info = classified[entry.pid] else { continue }
                let interesting = !entry.listeningPorts.isEmpty
                    || entry.memoryBytes >= 140 * 1_048_576
                    || entry.cpuPercent >= 3.0
                    || info.role == .agent
                    || info.role == .languageServer
                    || info.role == .mcpBridge
                    || info.role == .devServer
                    || info.role == .simulator
                    || (info.role == .service && entry.ownerUID == observerUID)
                    || (info.role == .app && entry.ownerUID == observerUID)
                    || growthByPID[entry.pid] != nil
                if interesting {
                    var cursor: Int32 = entry.pid
                    var guardSet = Set<Int32>()
                    while cursor > 1, guardSet.insert(cursor).inserted, let current = byPID[cursor] {
                        included.insert(cursor)
                        cursor = current.parentPID
                    }
                }
            }
            // Any descendant of a stoppable included node must remain visible so cascade-stop previews
            // never hide a child or protected process that sits inside the parent's subtree.
            var stack = Array(included.filter { classified[$0]?.isProtected == false })
            var expanded = Set<Int32>(stack)
            while let pid = stack.popLast() {
                for child in childrenByParent[pid] ?? [] {
                    included.insert(child)
                    if expanded.insert(child).inserted {
                        stack.append(child)
                    }
                }
            }
        }

        // Detect workspace-level duplicate dev servers (same workspaceRoot, 2+ distinct listening dev-server PIDs or ports).
        var devListenersByWorkspace: [String: [ProcessGraphRawEntry]] = [:]
        for entry in byPID.values where !entry.listeningPorts.isEmpty {
            guard let ws = entry.workspaceRoot, let info = classified[entry.pid],
                  info.role == .devServer || entry.listeningPorts.contains(where: { $0.kind == .dev }) else { continue }
            devListenersByWorkspace[ws, default: []].append(entry)
        }
        let duplicateWorkspaces = Set(devListenersByWorkspace.compactMap { root, list -> String? in
            let uniquePorts = Set(list.flatMap { $0.listeningPorts.map(\.port) })
            let uniquePIDs = Set(list.map(\.pid))
            return uniquePIDs.count >= 2 && uniquePorts.count >= 2 ? root : nil
        })

        var anomalyFlagsByPID: [Int32: [ProcessAnomalyKind]] = [:]
        var anomalies: [ProcessAnomaly] = []

        if let swap = swapUsage, swap.isActive {
            let ratio = swap.totalBytes > 0 ? Double(swap.usedBytes) / Double(swap.totalBytes) : 0
            if ratio >= swapWarningRatio || swap.usedBytes >= swapWarningAbsoluteBytes {
                let isCritical = ratio >= swapCriticalRatio || swap.usedBytes >= swapCriticalAbsoluteBytes
                let usedText = ByteCountFormatter.string(fromByteCount: Int64(clamping: swap.usedBytes), countStyle: .memory)
                let totalText = swap.totalBytes > 0
                    ? ByteCountFormatter.string(fromByteCount: Int64(clamping: swap.totalBytes), countStyle: .memory)
                    : "dynamic"
                anomalies.append(ProcessAnomaly(
                    id: "anomaly:swap",
                    kind: .highSwapPressure,
                    severity: isCritical ? .critical : .warning,
                    title: "High swap pressure (\(usedText))",
                    detail: "\(usedText) of \(totalText) swap in use"
                ))
            }
        }

        for (ws, list) in devListenersByWorkspace where duplicateWorkspaces.contains(ws) {
            let wsName = URL(fileURLWithPath: ws).lastPathComponent
            let ports = Array(Set(list.flatMap { $0.listeningPorts.map(\.port) })).sorted()
            let portSummary = ports.map { ":\($0)" }.joined(separator: ", ")
            let primary = list.max(by: { $0.memoryBytes < $1.memoryBytes })
            for item in list {
                anomalyFlagsByPID[item.pid, default: []].append(.duplicateDevServer)
            }
            anomalies.append(ProcessAnomaly(
                id: "anomaly:dup:\(ws)",
                kind: .duplicateDevServer,
                severity: .warning,
                title: "Duplicate servers in \(wsName)",
                detail: "\(list.count) dev servers on \(portSummary)",
                targetPID: primary?.pid,
                targetPort: ports.last,
                workspaceRoot: ws,
                reclaimableBytes: list.dropFirst().reduce(0) { $0 + $1.memoryBytes }
            ))
        }

        for entry in byPID.values {
            guard let info = classified[entry.pid] else { continue }
            if !entry.listeningPorts.isEmpty, entry.parentPID == 1,
               entry.ownerUID == observerUID,
               (info.role == .devServer || info.role == .tool),
               !isManagedDaemonName(info.name) {
                anomalyFlagsByPID[entry.pid, default: []].append(.orphanPortListener)
                let ports = entry.listeningPorts.map { ":\($0.port)" }.sorted().joined(separator: ", ")
                anomalies.append(ProcessAnomaly(
                    id: "anomaly:orphan:\(entry.pid)",
                    kind: .orphanPortListener,
                    severity: .warning,
                    title: "Orphan listener \(info.name)",
                    detail: "\(ports) running detached from parent (PID \(entry.pid))",
                    targetPID: entry.pid,
                    targetPort: entry.listeningPorts.first?.port,
                    workspaceRoot: entry.workspaceRoot,
                    reclaimableBytes: entry.memoryBytes
                ))
            }

            if let delta = growthByPID[entry.pid], delta > 0 {
                anomalyFlagsByPID[entry.pid, default: []].append(.growingRAM)
                let deltaText = ByteCountFormatter.string(fromByteCount: delta, countStyle: .memory)
                anomalies.append(ProcessAnomaly(
                    id: "anomaly:grow:\(entry.pid)",
                    kind: .growingRAM,
                    severity: delta >= 512 * 1_048_576 ? .critical : .warning,
                    title: "\(info.name) RAM growing",
                    detail: "+\(deltaText) since previous scan (PID \(entry.pid))",
                    targetPID: entry.pid,
                    targetPort: entry.listeningPorts.first?.port,
                    workspaceRoot: entry.workspaceRoot,
                    reclaimableBytes: info.isProtected ? nil : entry.memoryBytes
                ))
            } else if entry.memoryBytes >= runawayRAMThresholdBytes && info.role != .system {
                anomalyFlagsByPID[entry.pid, default: []].append(.runawayRAM)
                let sizeText = ByteCountFormatter.string(fromByteCount: Int64(clamping: entry.memoryBytes), countStyle: .memory)
                anomalies.append(ProcessAnomaly(
                    id: "anomaly:ram:\(entry.pid)",
                    kind: .runawayRAM,
                    severity: entry.memoryBytes >= criticalRAMThresholdBytes ? .critical : .warning,
                    title: "\(info.name) using \(sizeText)",
                    detail: "PID \(entry.pid)\(info.workspaceName.map { " · \($0)" } ?? "")",
                    targetPID: entry.pid,
                    targetPort: entry.listeningPorts.first?.port,
                    workspaceRoot: entry.workspaceRoot,
                    reclaimableBytes: info.isProtected ? nil : entry.memoryBytes
                ))
            }
        }

        // Build nodes bottom-up with cycle protection.
        var built: [Int32: ProcessNode] = [:]
        var activeStack = Set<Int32>()

        func buildNode(_ pid: Int32) -> ProcessNode? {
            if let existing = built[pid] { return existing }
            guard let entry = byPID[pid], let info = classified[pid], activeStack.insert(pid).inserted else { return nil }
            defer { activeStack.remove(pid) }

            let childPIDs = (childrenByParent[pid] ?? []).filter { included.contains($0) }
            let childNodes = childPIDs.compactMap { buildNode($0) }
                .sorted { ProcessNode.compare($0, $1, by: .ram, ascending: false) }

            let rolledCPU = childNodes.reduce(entry.cpuPercent) { $0 + $1.rolledCPU }
            let rolledMemory = childNodes.reduce(entry.memoryBytes) { partial, child in
                partial.addingReportingOverflow(child.rolledMemoryBytes).partialValue
            }
            let descendantCount = childNodes.reduce(0) { $0 + 1 + $1.descendantCount }
            let directPorts = entry.listeningPorts.sorted { $0.port < $1.port }
            let rolledPorts = Array(Set(directPorts.map(\.port) + childNodes.flatMap(\.rolledPorts))).sorted()

            let node = ProcessNode(
                pid: entry.pid,
                parentPID: entry.parentPID,
                processGroupID: entry.processGroupID,
                ownerUID: entry.ownerUID,
                name: info.name,
                role: info.role,
                executablePath: entry.executablePath,
                appBundlePath: info.appBundlePath,
                cwd: entry.cwd,
                workspaceRoot: entry.workspaceRoot,
                workspaceName: info.workspaceName,
                framework: info.framework,
                selfCPU: entry.cpuPercent,
                selfMemoryBytes: entry.memoryBytes,
                rolledCPU: rolledCPU,
                rolledMemoryBytes: rolledMemory,
                uptime: entry.uptime,
                listeningPorts: directPorts,
                rolledPorts: rolledPorts,
                children: childNodes,
                descendantCount: descendantCount,
                identity: entry.identity,
                isProtected: info.isProtected,
                stopUnavailableReason: info.stopUnavailableReason,
                anomalyFlags: anomalyFlagsByPID[pid] ?? [],
                growthBytes: growthByPID[pid] ?? 0
            )
            built[pid] = node
            return node
        }

        let includedSorted = included.sorted()
        var rootPIDs = includedSorted.filter { pid in
            guard let entry = byPID[pid] else { return false }
            return !included.contains(entry.parentPID) || entry.parentPID == pid
        }
        // In case a synthetic input contains an isolated cycle with no external root.
        for pid in includedSorted where built[pid] == nil {
            if !rootPIDs.contains(pid), byPID[pid].map({ !included.contains($0.parentPID) }) != false {
                rootPIDs.append(pid)
            }
            _ = buildNode(pid)
        }
        var roots = rootPIDs.compactMap { built[$0] }
        let coveredRoots = Set(roots.map(\.pid))
        for pid in includedSorted where built[pid] == nil {
            if let node = buildNode(pid), !coveredRoots.contains(pid) {
                roots.append(node)
            }
        }
        roots.sort { ProcessNode.compare($0, $1, by: .ram, ascending: false) }

        // Map ports -> owning PIDs.
        var portOwners: [Int: Int32] = [:]
        for entry in byPID.values {
            for port in entry.listeningPorts {
                if portOwners[port.port] == nil {
                    portOwners[port.port] = entry.pid
                }
            }
        }

        // Cross-linked workspace summaries across all tracked processes.
        var wsPorts: [String: Set<Int>] = [:]
        var wsDevPIDs: [String: Set<Int32>] = [:]
        var wsAgentPIDs: [String: Set<Int32>] = [:]
        var wsAllPIDs: [String: Set<Int32>] = [:]
        var wsMemory: [String: UInt64] = [:]
        var wsCPU: [String: Double] = [:]

        for entry in byPID.values {
            guard let ws = entry.workspaceRoot, let info = classified[entry.pid] else { continue }
            wsAllPIDs[ws, default: []].insert(entry.pid)
            wsMemory[ws, default: 0] = (wsMemory[ws] ?? 0).addingReportingOverflow(entry.memoryBytes).partialValue
            wsCPU[ws, default: 0] += entry.cpuPercent
            for port in entry.listeningPorts {
                wsPorts[ws, default: []].insert(port.port)
                if info.role == .devServer || port.kind == .dev {
                    wsDevPIDs[ws, default: []].insert(entry.pid)
                }
            }
            if info.role == .agent {
                wsAgentPIDs[ws, default: []].insert(entry.pid)
            }
        }

        let workspaces = wsAllPIDs.map { root, pids in
            WorkspaceLinkSummary(
                rootPath: root,
                name: URL(fileURLWithPath: root).lastPathComponent,
                ports: Array(wsPorts[root] ?? []).sorted(),
                devServerPIDs: Array(wsDevPIDs[root] ?? []).sorted(),
                agentPIDs: Array(wsAgentPIDs[root] ?? []).sorted(),
                processCount: pids.count,
                totalMemoryBytes: wsMemory[root] ?? 0,
                totalCPU: wsCPU[root] ?? 0
            )
        }.sorted { lhs, rhs in
            if lhs.ports.isEmpty != rhs.ports.isEmpty { return !lhs.ports.isEmpty }
            if lhs.totalMemoryBytes != rhs.totalMemoryBytes { return lhs.totalMemoryBytes > rhs.totalMemoryBytes }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        anomalies.sort { lhs, rhs in
            if lhs.severity != rhs.severity { return lhs.severity > rhs.severity }
            let lBytes = lhs.reclaimableBytes ?? 0
            let rBytes = rhs.reclaimableBytes ?? 0
            if lBytes != rBytes { return lBytes > rBytes }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }

        let snapshot = ProcessGraphSnapshot(
            sampledAt: sampledAt,
            roots: roots,
            nodesByPID: built,
            portOwners: portOwners,
            workspaces: workspaces,
            anomalies: anomalies,
            totalTrackedProcesses: built.count,
            swapUsage: swapUsage
        )
        return (snapshot, nextMemory)
    }

    private static func isManagedDaemonName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return ["postgres", "redis", "mysql", "mongod", "nginx", "caddy", "ollama", "codex hooks", "syncthing", "spoofdpi"].contains { lower.contains($0) }
    }

    private static func classify(
        entry: ProcessGraphRawEntry,
        observerPID: Int32,
        observerUID: UInt32
    ) -> (
        name: String,
        role: ProcessNodeRole,
        appBundlePath: String?,
        framework: String?,
        workspaceName: String?,
        isProtected: Bool,
        stopUnavailableReason: String?
    ) {
        let path = entry.executablePath ?? entry.command.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        let lowerPath = path.lowercased()
        let lowerCmd = entry.command.lowercased()
        let baseName = URL(fileURLWithPath: path).lastPathComponent
        let workspaceName = entry.workspaceRoot.map { URL(fileURLWithPath: $0).lastPathComponent }
        let appBundle = enclosingBundlePath(for: path)

        let sample = AgentActivityScanner.Sample(pid: entry.pid, parent: entry.parentPID, executable: path, cpu: entry.cpuPercent)

        let role: ProcessNodeRole
        var framework: String?
        var name: String

        if entry.ownerUID == 0 || lowerPath.hasPrefix("/system/") || lowerPath.hasPrefix("/usr/libexec/") {
            if entry.ownerUID == observerUID, appBundle != nil, lowerPath.contains("/applications/") {
                role = .app
            } else {
                role = .system
            }
            name = cleanProcessTitle(baseName: baseName, appBundle: appBundle, fallbackPID: entry.pid)
        } else if lowerCmd.contains("launchd_sim") || lowerCmd.contains("qemu-system") || lowerCmd.contains(" -avd ") {
            role = .simulator
            name = lowerCmd.contains("qemu-system") || lowerCmd.contains(" -avd ") ? "Android Emulator" : "iOS Simulator"
        } else if baseName == "codex-hooks-rs" {
            role = .service
            name = "Codex Hooks"
            framework = "Codex"
        } else if baseName == "language_server" && lowerPath.contains("antigravity.app") {
            role = .languageServer
            name = "Antigravity Language Server"
            framework = "LSP"
        } else if let provider = sample.runtimeProvider {
            if provider == .claudeDesktop || provider == .antigravityDesktop {
                role = .app
                name = provider == .claudeDesktop ? "Claude" : "Antigravity"
            } else {
                role = .agent
                name = provider.title
                framework = "Agent"
            }
        } else if isMCPCommand(path: lowerPath, cmd: lowerCmd) {
            role = .mcpBridge
            name = mcpLabel(from: entry.command, fallback: baseName)
            framework = "MCP"
        } else if let devLabel = devServerLabel(executable: path, command: entry.command, ports: entry.listeningPorts) {
            role = .devServer
            name = workspaceName.map { "\($0) (\(devLabel))" } ?? devLabel
            framework = devLabel
        } else if lowerPath.contains(".app/contents/") {
            if baseName.localizedCaseInsensitiveContains("helper") || lowerPath.contains("/frameworks/") {
                role = .helper
                name = compactHelperName(baseName)
            } else {
                role = .app
                name = cleanProcessTitle(baseName: baseName, appBundle: appBundle, fallbackPID: entry.pid)
            }
        } else if isLocalService(lowerPath: lowerPath, lowerCmd: lowerCmd) {
            role = .service
            name = cleanProcessTitle(baseName: baseName, appBundle: nil, fallbackPID: entry.pid)
            framework = entry.listeningPorts.first?.framework
        } else {
            role = .tool
            name = cleanProcessTitle(baseName: baseName, appBundle: nil, fallbackPID: entry.pid)
            framework = entry.listeningPorts.first?.framework
        }

        let protectedNames: Set<String> = [
            "bash", "csh", "dash", "fish", "ksh", "login", "sh", "ssh", "sshd", "sudo", "tcsh", "tmux", "zsh"
        ]
        let isProtected: Bool
        if let override = entry.isProtectedOverride {
            isProtected = override
        } else {
            isProtected = entry.pid <= 1
                || entry.pid == observerPID
                || entry.ownerUID != observerUID
                || role.isProtectedByDefault
                || AgentActivityScanner.isProtectedRuntime(sample)
                || lowerPath.hasPrefix("/system/")
                || lowerPath.hasPrefix("/library/apple/system/")
                || protectedNames.contains(baseName.lowercased())
                || (role == .helper && appBundle != nil)
        }

        let stopReason: String?
        if entry.ownerUID != observerUID {
            stopReason = "Owned by another user."
        } else if role == .system {
            stopReason = "System processes are read-only."
        } else if role == .app || (role == .helper && appBundle != nil) {
            stopReason = "Quit the parent app cleanly from Apps."
        } else if role == .agent || role == .languageServer || role == .mcpBridge || AgentActivityScanner.isProtectedRuntime(sample) {
            stopReason = "Protected runtime or bridge process."
        } else if isProtected {
            stopReason = "Protected shell or host process."
        } else if entry.identity == nil {
            stopReason = "Could not verify process identity for a safe stop."
        } else {
            stopReason = nil
        }

        return (name, role, appBundle, framework, workspaceName, isProtected, stopReason)
    }

    private static func enclosingBundlePath(for path: String) -> String? {
        guard path.contains(".app/") || path.hasSuffix(".app") else { return nil }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let firstAppIndex = components.firstIndex(where: { $0.lowercased().hasSuffix(".app") }) else { return nil }
        let joined = components[...firstAppIndex].joined(separator: "/")
        return joined.hasPrefix("/") ? joined : "/" + joined
    }

    private static func isMCPCommand(path: String, cmd: String) -> Bool {
        let joined = " \(path) \(cmd) "
        return joined.contains("/mcp/") || joined.contains("/mcp-") || joined.contains("mcp-server") || joined.contains("@modelcontextprotocol")
    }

    private static func mcpLabel(from cmd: String, fallback: String) -> String {
        for token in cmd.split(whereSeparator: \.isWhitespace) {
            let clean = String(token).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if clean.contains("/mcp/") || clean.contains("/mcp-") {
                let candidate = URL(fileURLWithPath: clean).deletingLastPathComponent().lastPathComponent
                if !candidate.isEmpty && candidate != "dist" && candidate != "bin" {
                    return "\(candidate) MCP"
                }
            }
        }
        return fallback.isEmpty ? "MCP Bridge" : "\(fallback) MCP"
    }

    private static func devServerLabel(executable: String, command: String, ports: [ProcessPort]) -> String? {
        let lowerCmd = command.lowercased()
        let base = URL(fileURLWithPath: executable).lastPathComponent.lowercased()
        if lowerCmd.contains("next-server") || lowerCmd.contains("/next/dist/bin/next") || lowerCmd.contains("next dev") {
            return "Next.js"
        }
        if lowerCmd.contains("/vite/bin/vite") || lowerCmd.contains("/.bin/vite") || lowerCmd.hasPrefix("vite ") {
            return "Vite"
        }
        if lowerCmd.contains("astro dev") || lowerCmd.contains("/.bin/astro") {
            return "Astro"
        }
        if lowerCmd.contains("nuxt dev") || lowerCmd.contains("/.bin/nuxt") {
            return "Nuxt"
        }
        if !ports.isEmpty && (base == "node" || base == "bun" || base == "tsx" || base == "deno") {
            if let fw = ports.first(where: { $0.kind == .dev })?.framework, !fw.isEmpty {
                return fw
            }
            return ports.contains(where: { $0.kind == .dev }) ? "Dev server" : nil
        }
        return nil
    }

    private static func isLocalService(lowerPath: String, lowerCmd: String) -> Bool {
        let tokens = ["postgres", "redis", "mysql", "mongod", "nginx", "caddy", "ollama", "uvicorn", "gunicorn", "syncthing", "spoofdpi"]
        let joined = "\(lowerPath) \(lowerCmd)"
        return tokens.contains { joined.contains($0) }
    }

    private static func compactHelperName(_ baseName: String) -> String {
        if let paren = baseName.firstIndex(of: "("), let close = baseName.lastIndex(of: ")"), close > paren {
            let role = baseName[baseName.index(after: paren)..<close]
                .replacingOccurrences(of: "Aperitif ", with: "")
                .trimmingCharacters(in: .whitespaces)
            if !role.isEmpty { return role }
        }
        return baseName
    }

    private static func cleanProcessTitle(baseName: String, appBundle: String?, fallbackPID: Int32) -> String {
        if baseName.hasPrefix("com.apple.WebKit.") {
            return String(baseName.dropFirst("com.apple.".count))
        }
        if !baseName.isEmpty && baseName != "/" && baseName != "node" {
            return baseName
        }
        if let appBundle {
            return URL(fileURLWithPath: appBundle).deletingPathExtension().lastPathComponent
        }
        return baseName.isEmpty ? "PID \(fallbackPID)" : baseName
    }
}

/// Live macOS sampler feeding the single ProcessGraphSnapshot used across all tabs and the menu bar popover.
final class ProcessGraphScanner {
    func scan(
        listeners: [DevProcess],
        swapUsage: SwapUsage?,
        previousMemory: [ProcessGraphBuilder.MemoryHistoryKey: UInt64] = [:]
    ) -> (snapshot: ProcessGraphSnapshot, nextMemory: [ProcessGraphBuilder.MemoryHistoryKey: UInt64]) {
        let observedBefore = Date()
        let result = Shell.run("/bin/ps", ["-ww", "-axo", "pid=,ppid=,pgid=,uid=,%cpu=,rss=,etime=,args="])
        guard result.status == 0, !result.output.isEmpty else {
            return (.empty, previousMemory)
        }

        let portsByPID = Dictionary(grouping: listeners, by: \.pid).mapValues { rows in
            rows.map {
                ProcessPort(port: $0.port, host: $0.host, pid: $0.pid, kind: $0.kind, framework: $0.framework, name: $0.name)
            }
        }
        let listenerCWDByPID = listeners.reduce(into: [Int32: String]()) { map, row in
            if let cwd = row.cwd, map[row.pid] == nil { map[row.pid] = cwd }
        }

        let ownUID = getuid()
        var entries: [ProcessGraphRawEntry] = []
        entries.reserveCapacity(512)

        for line in result.output.split(separator: "\n", omittingEmptySubsequences: true) {
            let parts = line.split(maxSplits: 7, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 8,
                  let pid = Int32(parts[0]),
                  let ppid = Int32(parts[1]),
                  let pgid = Int32(parts[2]),
                  let uid = UInt32(parts[3]),
                  let cpu = Double(parts[4]),
                  let rssKB = UInt64(parts[5]) else { continue }

            let uptime = String(parts[6])
            let command = String(parts[7])
            let directPorts = portsByPID[pid] ?? []
            let ownProcess = uid == ownUID
            let execPath = ownProcess ? liveExecutablePath(pid: pid) : nil

            let memoryBytes: UInt64
            if ownProcess, let footprint = physicalFootprint(pid: pid), footprint > 0 {
                memoryBytes = footprint
            } else {
                memoryBytes = rssKB * 1024
            }

            let identity: ProcessIdentity?
            if ownProcess, let candidate = ProcessIdentityReader.read(pid: pid), candidate.ownerUID == uid {
                let started = Double(candidate.startTimeSeconds) + Double(candidate.startTimeMicroseconds) / 1_000_000
                identity = candidate.startTimeSeconds > 0 && started <= observedBefore.timeIntervalSince1970 ? candidate : nil
            } else {
                identity = nil
            }

            let shouldProbeCWD = ownProcess && (!directPorts.isEmpty || memoryBytes >= 140 * 1_048_576 || isRuntimeOrToolPath(execPath, command: command))
            let cwd = listenerCWDByPID[pid] ?? (shouldProbeCWD ? AgentActivityScanner.workingDirectory(pid)?.path : nil)
            let workspaceRoot = cwd.flatMap { AgentActivityScanner.projectRoot(URL(fileURLWithPath: $0, isDirectory: true))?.path }

            entries.append(ProcessGraphRawEntry(
                pid: pid,
                parentPID: ppid,
                processGroupID: pgid,
                ownerUID: uid,
                cpuPercent: cpu,
                memoryBytes: memoryBytes,
                uptime: uptime,
                command: command,
                executablePath: execPath,
                cwd: cwd,
                workspaceRoot: workspaceRoot,
                identity: identity,
                listeningPorts: directPorts,
                isProtectedOverride: nil
            ))
        }

        return ProcessGraphBuilder.build(
            entries: entries,
            observerPID: getpid(),
            observerUID: ownUID,
            swapUsage: swapUsage,
            previousMemory: previousMemory,
            sampledAt: observedBefore
        )
    }

    private func isRuntimeOrToolPath(_ path: String?, command: String) -> Bool {
        let lower = ((path ?? "") + " " + command).lowercased()
        return lower.contains("node") || lower.contains("python") || lower.contains("codex")
            || lower.contains("claude") || lower.contains("vite") || lower.contains("next")
            || lower.contains("bun") || lower.contains("tsx") || lower.contains("swift")
    }

    private func liveExecutablePath(pid: Int32) -> String? {
        guard pid > 1 else { return nil }
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let size = UInt32(buffer.count)
        let count = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, size) }
        guard count > 0 else { return nil }
        return String(decoding: buffer.prefix(while: { $0 != 0 }), as: UTF8.self)
    }

    private func physicalFootprint(pid: Int32) -> UInt64? {
        var usage = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        return status == 0 ? usage.ri_phys_footprint : nil
    }
}
