import Darwin
import Foundation

final class ProcessScanner {
    private let systemTokens = [
        "airplay", "airport", "controlcenter", "rapportd", "safari", "sharingd",
        "ssh", "universalcontrol", "identityservices",
        "knowledgeconstructiond", "rapport", "remoted", "screensharing"
    ]

    private let desktopAppTokens = [
        "dropbox", "figma", "firefox", "google chrome", "google drive",
        "linear helper", "spoofdpi", "syncthing", "antigravity.app",
        "cursor.app", "claude.app", "chatgpt.app", "codex.app",
        "visual studio code.app", "slack.app", "telegram.app", "discord.app"
    ]

    private let devTokens = [
        " npm ", "/npm ", "npm run dev", " pnpm ", "/pnpm ", "pnpm dev",
        " yarn ", "/yarn ", "yarn dev", " bun ", "/bun ", "bun dev",
        "vite", "next dev", "next-server", "astro", "nuxt", "tsx", "nodemon",
        "node"
    ]

    private let jsToolTokens = [
        " npm ", "/npm ", " pnpm ", "/pnpm ", " yarn ", "/yarn ", " bun ", "/bun ",
        "node", "tsx", "playwright", "vite-node"
    ]

    private let mcpServerTokens = [
        "/mcp/", "/mcp ", " mcp ", " mcp-", "/mcp-",
        "mcp-server", "modelcontextprotocol", "@modelcontextprotocol"
    ]

    private let localServiceTokens = [
        "postgres", "redis", "mysql", "mongod", "nginx", "caddy", "ollama",
        "python", "uvicorn", "gunicorn", "ruby", "rails", "php", "java",
        "codex-hooks-rs", "language_server"
    ]

    private let simulatorTokens = [
        "coresimulator", "/developer/coreSimulator/", ".simruntime/", "launchd_sim",
        "simdiskimaged", "simlaunchhost", "simulatortrampoline", "simrender",
        "simmetal", "simaudio", "qemu-system", "android emulator", "-avd "
    ].map { $0.lowercased() }

    private let activityToolTokens = [
        "node", "npm", "pnpm", "yarn", "bun", "tsx", "xcodebuild", "swift",
        "docker", "orbstack", "colima", "playwright", "codex", "ollama"
    ]

    private let activityMinimumCPU = 3.0
    private let activityMinimumMemory: UInt64 = 200 * 1_048_576
    private let packageScriptInspector = PackageScriptInspector()

    func scan(manualProjects: [ManualProject], mode: ProcessViewMode = .dev) -> [DevProcess] {
        let observedBefore = Date()
        let listeners = listeningPorts() ?? []
        let processMap = processSnapshots()
        let identities = Set(listeners.map(\.pid)).reduce(into: [Int32: ProcessIdentity]()) { result, pid in
            guard let snapshot = processMap[pid] else { return }
            result[pid] = Self.verifiedIdentity(for: snapshot, observedBefore: observedBefore)
        }
        let cwdByPID = workingDirectories(for: Set(listeners.map(\.pid)))
        let childMap = processMap.values.reduce(into: [Int32: [Int32]]()) { partial, snapshot in
            partial[snapshot.parentPID, default: []].append(snapshot.pid)
        }
        var result: [DevProcess] = []
        var seenListeners = Set<String>()

        for listener in listeners {
            guard let snapshot = processMap[listener.pid] else { continue }
            guard seenListeners.insert("\(listener.pid):\(listener.port)").inserted else { continue }
            let initialCombined = "\(listener.executable) \(snapshot.executable) \(snapshot.command)"

            let cwd = cwdByPID[listener.pid]
            let combined = "\(snapshot.executable) \(snapshot.command) \(cwd ?? "")"
            let kind = classify(combined: "\(initialCombined) \(combined)", cwd: cwd)

            if mode == .dev, kind != .dev { continue }

            let compatibleProjects = manualProjects.filter { project in
                guard let cwd else { return project.port == listener.port }
                let directory = normalized(cwd)
                let root = normalized(project.cwd)
                return directory == root || directory.hasPrefix(root.hasSuffix("/") ? root : root + "/")
            }
            let matchedProject = compatibleProjects.first { $0.port == listener.port } ?? compatibleProjects.first

            let projectName = matchedProject?.name
                ?? (initialCombined.lowercased().contains("codex-hooks-rs") ? "Codex Hooks" : nil)
                ?? mcpDisplayName(from: "\(initialCombined) \(combined)")
                ?? packageName(in: cwd)
                ?? displayName(cwd: cwd, executable: snapshot.executable, listenerExecutable: listener.executable)
            let inferredRestartCommand = matchedProject == nil && kind == .dev
                ? cwd.flatMap { packageScriptInspector.restartCommand(cwd: $0, port: listener.port) }
                : nil

            result.append(
                DevProcess(
                    name: projectName,
                    pid: listener.pid,
                    parentPID: snapshot.parentPID,
                    port: listener.port,
                    host: listener.host,
                    executable: snapshot.executable,
                    command: snapshot.command,
                    cwd: cwd,
                    framework: frameworkName(from: combined, cwd: cwd, executable: snapshot.executable, listenerExecutable: listener.executable),
                    kind: kind,
                    resources: aggregateResources(rootPID: listener.pid, snapshots: processMap, children: childMap),
                    projectID: matchedProject?.id,
                    inferredRestartCommand: inferredRestartCommand,
                    identity: identities[listener.pid],
                    memberPIDs: descendantsIncludingRoot(listener.pid, children: childMap).sorted()
                )
            )
        }

        return result.sorted {
            if $0.kind.sortPriority != $1.kind.sortPriority {
                return $0.kind.sortPriority < $1.kind.sortPriority
            }
            if $0.name == $1.name { return $0.port < $1.port }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    func scanActivity(limit: Int = 18, includingIdle: Bool = false) -> [ActivityProcess] {
        let observedBefore = Date()
        let snapshots = processSnapshots()
        guard !snapshots.isEmpty, limit > 0 else { return [] }

        let children = snapshots.values.reduce(into: [Int32: [Int32]]()) { partial, snapshot in
            partial[snapshot.parentPID, default: []].append(snapshot.pid)
        }
        let simulatorPIDs = Set(snapshots.values.filter(isSimulatorProcess).map(\.pid))
        let runtimeRoots = simulatorPIDs.compactMap { snapshots[$0] }.filter(isSimulatorRuntimeRoot)
        var coveredSimulatorPIDs = Set<Int32>()
        var simulatorEntries: [ActivityProcess] = []

        for root in runtimeRoots {
            let familyPIDs = descendantsIncludingRoot(root.pid, children: children)
            coveredSimulatorPIDs.formUnion(familyPIDs)
            let isAndroid = root.command.lowercased().contains("qemu-system")
                || root.command.lowercased().contains("-avd ")
            let identity = Self.verifiedIdentity(for: root, observedBefore: observedBefore)
            simulatorEntries.append(
                ActivityProcess(
                    id: "simulator:\(root.pid)",
                    name: isAndroid ? "Android Emulator" : "iOS Simulator",
                    detail: simulatorDetail(for: root, processCount: familyPIDs.count),
                    command: root.command,
                    kind: .simulator,
                    resources: aggregateResources(rootPID: root.pid, snapshots: snapshots, children: children),
                    processCount: familyPIDs.count,
                    targetPIDs: [root.pid] + familyPIDs.filter { $0 != root.pid }.sorted(),
                    identity: identity,
                    canStop: identity?.ownerUID == UInt32(getuid())
                )
            )
        }

        let servicePIDs = simulatorPIDs.subtracting(coveredSimulatorPIDs)
        if !servicePIDs.isEmpty {
            simulatorEntries.append(
                ActivityProcess(
                    id: "simulator-services",
                    name: "CoreSimulator services",
                    detail: "\(servicePIDs.count) background processes",
                    command: "CoreSimulator support services",
                    kind: .simulator,
                    resources: aggregateResources(pids: servicePIDs, snapshots: snapshots),
                    processCount: servicePIDs.count,
                    targetPIDs: [],
                    identity: nil,
                    canStop: false
                )
            )
        }

        let currentPID = Int32(ProcessInfo.processInfo.processIdentifier)
        let processEntries = snapshots.values
            .filter { snapshot in
                snapshot.pid > 1
                    && snapshot.pid != currentPID
                    && !simulatorPIDs.contains(snapshot.pid)
                    && (includingIdle || snapshot.resources.cpuPercent >= activityMinimumCPU
                        || snapshot.resources.memoryBytes >= activityMinimumMemory)
            }
            .map { snapshot in
                let ownProcess = snapshot.ownerUID == getuid()
                let executable = includingIdle || ownProcess ? Self.localExecutable(pid: snapshot.pid) : nil
                let kind = activityKind(for: snapshot, executable: executable)
                let allowsStop = includingIdle && (kind == .developerTool || kind == .other)
                    && ownProcess && executable.map { Self.isActivityActionable(executable: $0, pid: snapshot.pid) } == true
                let identity = allowsStop ? Self.verifiedIdentity(for: snapshot, observedBefore: observedBefore) : nil
                let context = ownProcess
                    ? Self.activityContext(for: snapshot, executable: executable, snapshots: snapshots) : nil
                return ActivityProcess(
                    id: "process:\(snapshot.pid)",
                    name: activityDisplayName(for: snapshot, executable: executable),
                    detail: [context, "PID \(snapshot.pid)"].compactMap { $0 }.joined(separator: " · "),
                    command: snapshot.command,
                    kind: kind,
                    resources: snapshot.resources,
                    processCount: 1,
                    targetPIDs: [snapshot.pid],
                    identity: identity,
                    canStop: identity != nil,
                    projectContext: context,
                    executablePath: executable
                )
            }
            .sorted(by: resourceSort)

        if includingIdle {
            return (simulatorEntries + processEntries).sorted(by: resourceSort)
        }

        let reservedSimulatorCount = min(simulatorEntries.count, min(6, limit))
        let selected = Array(simulatorEntries.sorted(by: resourceSort).prefix(reservedSimulatorCount))
            + Array(processEntries.prefix(limit - reservedSimulatorCount))
        return selected.sorted(by: resourceSort)
    }

    /// Recheck the listener on the specific port before sending a signal.
    /// Return nil when macOS could not answer, not "port free."
    func liveListenerPIDs(on port: Int) -> Set<Int32>? {
        guard (1...65535).contains(port), let listeners = listeningPorts(port: port) else { return nil }
        return Set(listeners.filter { $0.port == port }.map(\.pid))
    }

    private static func localExecutable(pid: Int32) -> String? {
        guard pid > 1, pid != getpid() else { return nil }
        var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let size = UInt32(path.count)
        guard path.withUnsafeMutableBytes({ proc_pidpath(pid, $0.baseAddress, size) }) > 0 else { return nil }
        return String(decoding: path.prefix(while: { $0 != 0 }), as: UTF8.self)
    }

    static func permitsLocalAction(pid: Int32) -> Bool {
        guard let executable = localExecutable(pid: pid) else { return false }
        let sample = AgentActivityScanner.Sample(pid: pid, parent: 0, executable: executable, cpu: nil)
        return !AgentActivityScanner.isProtectedRuntime(sample)
            && !executable.hasPrefix("/System/Library/")
    }

    static func permitsActivityAction(pid: Int32) -> Bool {
        guard let executable = localExecutable(pid: pid) else { return false }
        return isActivityActionable(executable: executable, pid: pid)
    }

    private static func isActivityActionable(executable: String, pid: Int32) -> Bool {
        let sample = AgentActivityScanner.Sample(pid: pid, parent: 0, executable: executable, cpu: nil)
        let path = executable.lowercased()
        let name = URL(fileURLWithPath: path).lastPathComponent
        let protectedNames: Set<String> = [
            "bash", "csh", "dash", "fish", "ksh", "login", "sh", "ssh", "sshd", "sudo", "tcsh", "tmux", "zsh",
        ]
        return !AgentActivityScanner.isProtectedRuntime(sample)
            && !path.contains(".app/contents/") && !path.hasPrefix("/system/")
            && !path.hasPrefix("/usr/libexec/") && !path.hasPrefix("/library/apple/system/")
            && !protectedNames.contains(name)
    }

    private static func verifiedIdentity(for snapshot: ProcessSnapshot, observedBefore: Date) -> ProcessIdentity? {
        guard snapshot.ownerUID == getuid(), permitsLocalAction(pid: snapshot.pid),
              let identity = ProcessIdentityReader.read(pid: snapshot.pid), identity.ownerUID == snapshot.ownerUID else { return nil }
        let started = Double(identity.startTimeSeconds) + Double(identity.startTimeMicroseconds) / 1_000_000
        // A reused PID born after collection began cannot describe this row.
        return identity.startTimeSeconds > 0 && started <= observedBefore.timeIntervalSince1970 ? identity : nil
    }

    private func listeningPorts(port: Int? = nil) -> [ListeningPort]? {
        let query = port.map { "-iTCP:\($0)" } ?? "-iTCP"
        let result = Shell.run("/usr/sbin/lsof", ["-nP", query, "-sTCP:LISTEN", "-FpPnTc"])
        if result.status == 1 && result.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [] }
        guard result.status == 0 else { return nil }

        var currentPID: Int32?
        var currentCommand = ""
        var ports: [ListeningPort] = []
        var pendingPort: (host: String, port: Int)?

        for line in result.output.split(separator: "\n", omittingEmptySubsequences: true).map(String.init) {
            if line.hasPrefix("p") {
                currentPID = Int32(line.dropFirst())
                currentCommand = ""
                pendingPort = nil
            } else if line.hasPrefix("c") {
                currentCommand = String(line.dropFirst())
            } else if line.hasPrefix("n") {
                pendingPort = parseAddress(String(line.dropFirst()))
            } else if line == "TST=LISTEN", let pid = currentPID, let parsed = pendingPort {
                ports.append(
                    ListeningPort(pid: pid, executable: currentCommand, port: parsed.port, host: parsed.host)
                )
                pendingPort = nil
            }
        }

        return ports.isEmpty ? nil : ports
    }

    private func processSnapshots() -> [Int32: ProcessSnapshot] {
        let result = Shell.run("/bin/ps", ["-ww", "-axo", "pid=,ppid=,uid=,%cpu=,rss=,etime=,args="])
        guard result.status == 0 else { return [:] }

        var snapshots: [Int32: ProcessSnapshot] = [:]
        for line in result.output.split(separator: "\n", omittingEmptySubsequences: true).map(String.init) {
            let parts = line.split(maxSplits: 6, whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard
                parts.count == 7,
                let pid = Int32(parts[0]),
                let ppid = Int32(parts[1]),
                let ownerUID = UInt32(parts[2]),
                let cpu = Double(parts[3]),
                let rssKilobytes = UInt64(parts[4])
            else { continue }

            let command = parts[6]
            let executable = command.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? command
            snapshots[pid] = ProcessSnapshot(
                pid: pid,
                parentPID: ppid,
                ownerUID: ownerUID,
                executable: executable,
                command: command,
                resources: ResourceUsage(
                    cpuPercent: cpu,
                    memoryBytes: rssKilobytes * 1024,
                    uptime: parts[5]
                )
            )
        }
        return snapshots
    }

    private func workingDirectories(for pids: Set<Int32>) -> [Int32: String] {
        guard !pids.isEmpty else { return [:] }
        let pidList = pids.sorted().map(String.init).joined(separator: ",")
        let result = Shell.run("/usr/sbin/lsof", ["-a", "-p", pidList, "-d", "cwd", "-Fpn"])
        guard !result.output.isEmpty else { return [:] }

        var currentPID: Int32?
        var directories: [Int32: String] = [:]
        for line in result.output.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("p") {
                currentPID = Int32(line.dropFirst())
            } else if line.hasPrefix("n"), let currentPID {
                directories[currentPID] = String(line.dropFirst())
            }
        }
        return directories
    }

    private func aggregateResources(
        rootPID: Int32,
        snapshots: [Int32: ProcessSnapshot],
        children: [Int32: [Int32]]
    ) -> ResourceUsage {
        guard let root = snapshots[rootPID] else { return .empty }

        var stack = [rootPID]
        var visited = Set<Int32>()
        var cpu = 0.0
        var memory: UInt64 = 0

        while let pid = stack.popLast() {
            guard visited.insert(pid).inserted else { continue }
            if let snapshot = snapshots[pid] {
                cpu += snapshot.resources.cpuPercent
                memory += snapshot.resources.memoryBytes
            }
            stack.append(contentsOf: children[pid] ?? [])
        }

        return ResourceUsage(cpuPercent: cpu, memoryBytes: memory, uptime: root.resources.uptime)
    }

    private func aggregateResources(
        pids: Set<Int32>,
        snapshots: [Int32: ProcessSnapshot]
    ) -> ResourceUsage {
        let values = pids.compactMap { snapshots[$0]?.resources }
        guard let first = values.first else { return .empty }
        return ResourceUsage(
            cpuPercent: values.reduce(0) { $0 + $1.cpuPercent },
            memoryBytes: values.reduce(0) { $0 + $1.memoryBytes },
            uptime: first.uptime
        )
    }

    private func descendantsIncludingRoot(
        _ rootPID: Int32,
        children: [Int32: [Int32]]
    ) -> Set<Int32> {
        var stack = [rootPID]
        var result = Set<Int32>()
        while let pid = stack.popLast() {
            guard result.insert(pid).inserted else { continue }
            stack.append(contentsOf: children[pid] ?? [])
        }
        return result
    }

    private func isSimulatorProcess(_ snapshot: ProcessSnapshot) -> Bool {
        let value = snapshot.command.lowercased()
        return simulatorTokens.contains { value.contains($0) }
    }

    private func isSimulatorRuntimeRoot(_ snapshot: ProcessSnapshot) -> Bool {
        let value = snapshot.command.lowercased()
        return value.hasPrefix("launchd_sim ")
            || value.contains("qemu-system")
            || value.contains(" -avd ")
    }

    private func simulatorDetail(for snapshot: ProcessSnapshot, processCount: Int) -> String {
        let command = snapshot.command
        if let devicesRange = command.range(of: "/Devices/", options: .caseInsensitive) {
            let suffix = command[devicesRange.upperBound...]
            let deviceID = suffix.split(separator: "/").first.map(String.init) ?? ""
            if !deviceID.isEmpty {
                return "Device \(deviceID.prefix(8)) · \(processCount) processes"
            }
        }
        return "\(processCount) processes"
    }

    private func activityKind(for snapshot: ProcessSnapshot, executable: String? = nil) -> ActivityProcessKind {
        let value = (executable ?? snapshot.command).lowercased()
        if snapshot.ownerUID == 0 || value.hasPrefix("/system/") || value.contains("/usr/libexec/") {
            return .system
        }
        if value.contains(".app/contents/") { return .application }
        if activityToolTokens.contains(where: { (value + " " + snapshot.command.lowercased()).contains($0) }) { return .developerTool }
        return .other
    }

    private func activityDisplayName(for snapshot: ProcessSnapshot, executable: String? = nil) -> String {
        if let executable {
            let name = URL(fileURLWithPath: executable).lastPathComponent
            if let title = Self.activityRuntimeTitle(executable: executable, command: snapshot.command) { return title }
            if !name.isEmpty && name != "/" { return name }
        }
        if let appRange = snapshot.command.range(of: ".app/", options: [.caseInsensitive, .backwards]) {
            let appPath = snapshot.command[..<appRange.lowerBound]
            if let component = appPath.split(separator: "/").last, !component.isEmpty {
                return String(component)
            }
        }

        let executableName = URL(fileURLWithPath: snapshot.executable).lastPathComponent
        if !executableName.isEmpty && executableName != "/" { return executableName }
        return "PID \(snapshot.pid)"
    }

    static func activityRuntimeTitle(executable: String, command: String) -> String? {
        let sample = AgentActivityScanner.Sample(pid: 0, parent: 0, executable: executable, cpu: nil)
        if executable == "/Applications/Antigravity.app/Contents/Resources/bin/language_server" {
            return "Antigravity Language Server"
        }
        if let provider = sample.runtimeProvider { return provider.title }
        if let service = sample.service,
           ["Computer use", "Codex hooks", "Codex artifact runtime"].contains(service) { return service }
        guard sample.name == "node" else { return nil }
        let words = command.split(whereSeparator: \.isWhitespace)
        if command == "next-server" || command.hasPrefix("next-server (") {
            return "Next.js server"
        }
        if let script = words.dropFirst().first, script.hasSuffix("/next/dist/bin/next"),
           let mode = words.dropFirst(2).first, mode == "dev" || mode == "start" {
            return "Next.js server"
        }
        if let script = words.dropFirst().first,
           script.hasSuffix("/vite/bin/vite.js") || script.hasSuffix("/.bin/vite") || script == "vite" {
            return "Vite dev server"
        }
        return "Node.js"
    }

    private static func activityContext(for snapshot: ProcessSnapshot, executable: String?, snapshots: [Int32: ProcessSnapshot]) -> String? {
        guard let executable else { return nil }
        let sample = AgentActivityScanner.Sample(pid: snapshot.pid, parent: snapshot.parentPID, executable: executable, cpu: nil)
        guard sample.service == nil, sample.runtimeProvider != .claudeDesktop,
              sample.runtimeProvider != nil || ["node", "npm", "pnpm", "yarn", "bun", "tsx"].contains(sample.name) else { return nil }
        let project = AgentActivityScanner.workingDirectory(snapshot.pid)
            .flatMap(AgentActivityScanner.projectRoot)?.lastPathComponent
        var parentID = snapshot.parentPID
        var runtime: String?
        for _ in 0..<8 {
            guard parentID > 1, let parent = snapshots[parentID], parent.ownerUID == snapshot.ownerUID else { break }
            let reported = AgentActivityScanner.Sample(pid: parent.pid, parent: parent.parentPID, executable: parent.executable, cpu: nil)
            if reported.possiblyRuntime, let path = localExecutable(pid: parent.pid),
               let provider = reported.resolving(to: path).runtimeProvider {
                if provider != sample.runtimeProvider { runtime = provider.title }
                break
            }
            guard parent.parentPID != parentID else { break }
            parentID = parent.parentPID
        }
        let fields = [project, runtime].compactMap { $0 }
        return fields.isEmpty ? nil : fields.joined(separator: " · ")
    }

    private func resourceSort(_ lhs: ActivityProcess, _ rhs: ActivityProcess) -> Bool {
        if lhs.resources.memoryBytes != rhs.resources.memoryBytes {
            return lhs.resources.memoryBytes > rhs.resources.memoryBytes
        }
        if lhs.resources.cpuPercent != rhs.resources.cpuPercent {
            return lhs.resources.cpuPercent > rhs.resources.cpuPercent
        }
        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }

    private func isLikelyDevProcess(combined: String, cwd: String?) -> Bool {
        let value = " \(combined.lowercased()) "
        if isLikelyMCPProcess(combined: combined) {
            return true
        }
        if systemTokens.contains(where: { value.contains($0) }) || desktopAppTokens.contains(where: { value.contains($0) }) {
            return false
        }
        if isDevFrameworkProject(cwd: cwd), jsToolTokens.contains(where: { value.contains($0) }) {
            return true
        }
        if devTokens.contains(where: { value.contains($0) }) {
            if value.contains(" node ") || value.contains("/node ") {
                return value.contains("vite")
                    || value.contains("next")
                    || value.contains("server")
                    || (hasPackageJSON(cwd: cwd) && isDevFrameworkProject(cwd: cwd))
            }
            return true
        }
        return false
    }

    func classifyForTest(combined: String, cwd: String?) -> ProcessKind {
        classify(combined: combined, cwd: cwd)
    }

    private func classify(combined: String, cwd: String?) -> ProcessKind {
        let value = " \(combined.lowercased()) "
        if isLikelyDevProcess(combined: combined, cwd: cwd) { return .dev }
        if systemTokens.contains(where: { value.contains($0) }) || value.contains("/system/library/") || value.contains("/usr/libexec/") {
            return .system
        }
        if value.contains("codex-hooks-rs") { return .localService }
        if isLikelyMCPProcess(combined: combined) || jsToolTokens.contains(where: { value.contains($0) }) || hasPackageJSON(cwd: cwd) { return .jsTool }
        if localServiceTokens.contains(where: { value.contains($0) }) { return .localService }
        if desktopAppTokens.contains(where: { value.contains($0) }) || value.contains(".app/contents/") { return .desktopApp }
        return .unknown
    }

    private func frameworkName(from combined: String, cwd: String?, executable: String, listenerExecutable: String) -> String {
        let value = combined.lowercased()
        if isLikelyMCPProcess(combined: combined) { return "MCP" }
        if value.contains("next") || packageJSON(in: cwd)?.dependenciesContain("next") == true { return "Next.js" }
        if value.contains("vite") || packageJSON(in: cwd)?.dependenciesContain("vite") == true { return "Vite" }
        if value.contains("astro") || packageJSON(in: cwd)?.dependenciesContain("astro") == true { return "Astro" }
        if value.contains("nuxt") || packageJSON(in: cwd)?.dependenciesContain("nuxt") == true { return "Nuxt" }
        if value.contains("nodemon") { return "Nodemon" }
        if value.contains("tsx") { return "TSX" }
        if value.contains("bun") { return "Bun" }
        if value.contains("node") { return "Node" }
        return listenerExecutable.emptyFallback(URL(fileURLWithPath: executable).lastPathComponent)
    }

    private func isLikelyMCPProcess(combined: String) -> Bool {
        let value = " \(combined.lowercased()) "
        return mcpServerTokens.contains { value.contains($0) }
    }

    private func mcpDisplayName(from combined: String) -> String? {
        combined
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .compactMap { rawToken -> String? in
                let token = String(rawToken).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                guard token.contains("/mcp/") || token.contains("/mcp-") else { return nil }
                let name = URL(fileURLWithPath: token).deletingLastPathComponent().lastPathComponent
                return name.isEmpty ? nil : name
            }
            .first
    }

    private func packageName(in cwd: String?) -> String? {
        packageJSON(in: cwd)?["name"] as? String
    }

    private func hasPackageJSON(cwd: String?) -> Bool {
        guard let cwd else { return false }
        return FileManager.default.fileExists(atPath: URL(fileURLWithPath: cwd).appendingPathComponent("package.json").path)
    }

    private func isDevFrameworkProject(cwd: String?) -> Bool {
        guard let package = packageJSON(in: cwd) else { return false }
        return ["vite", "next", "astro", "nuxt"].contains { package.dependenciesContain($0) }
    }

    private func packageJSON(in cwd: String?) -> [String: Any]? {
        guard let cwd else { return nil }
        let url = URL(fileURLWithPath: cwd).appendingPathComponent("package.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private func parseAddress(_ value: String) -> (host: String, port: Int)? {
        let endpoint = value.components(separatedBy: "->").first ?? value
        guard let colonIndex = endpoint.lastIndex(of: ":") else { return nil }
        let portText = endpoint[endpoint.index(after: colonIndex)...]
        guard let port = Int(portText) else { return nil }
        let host = String(endpoint[..<colonIndex]).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return (host.isEmpty ? "localhost" : host, port)
    }

    private func normalized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private func displayName(cwd: String?, executable: String, listenerExecutable: String) -> String {
        if let cwd {
            let name = URL(fileURLWithPath: cwd).lastPathComponent
            if !name.isEmpty && name != "/" { return name }
        }

        if !listenerExecutable.isEmpty && listenerExecutable != "/" { return listenerExecutable }

        let executableName = URL(fileURLWithPath: executable).lastPathComponent
        if !executableName.isEmpty && executableName != "/" { return executableName }

        return listenerExecutable.emptyFallback("pid")
    }
}

private extension Dictionary where Key == String, Value == Any {
    func dependenciesContain(_ packageName: String) -> Bool {
        let groups = ["dependencies", "devDependencies", "peerDependencies"]
        return groups.contains { group in
            guard let deps = self[group] as? [String: Any] else { return false }
            return deps[packageName] != nil
        }
    }
}

private extension String {
    func emptyFallback(_ fallback: String) -> String {
        isEmpty ? fallback : self
    }
}
