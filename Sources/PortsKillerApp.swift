import Foundation
import AppKit
import SwiftUI

@main
enum PortsKillerMain {
    @MainActor static func main() {
        if CommandLine.arguments == [CommandLine.arguments[0], "--mcp-worker-capable"] {
            print("1")
            exit(0)
        }
        // Owner-local configuration action; no token output, no provider
        // approval bypass. The exact invited Gemini alias is mandatory.
        if (CommandLine.arguments.count == 3 || (CommandLine.arguments.count == 4 && CommandLine.arguments[3] == "--fast")), CommandLine.arguments[1] == "--enable-auto-wake" {
            let alias = CommandLine.arguments[2]
            Task { @MainActor in
                let ok = await OWNWakeSupervisor.shared.enableDefaults(geminiAlias: alias, serviceRunning: true, faster: CommandLine.arguments.count == 4)
                print(ok ? "Auto-wake routes enabled." : "Auto-wake prerequisites not verified.")
                exit(ok ? 0 : 2)
            }
            RunLoop.main.run()
            exit(1)
        }
        // Owner-local, explicit Gmail inbox monitor route migration. The
        // monitor must already be configured by its authoritative Agent.
        if CommandLine.arguments.dropFirst().first == "--enable-gemini-inbox-monitor" {
            guard CommandLine.arguments.count == 3 || (CommandLine.arguments.count == 4 && CommandLine.arguments[3] == "--fast") else {
                print("Usage: --enable-gemini-inbox-monitor <invited-alias> [--fast]")
                exit(2)
            }
            let alias = CommandLine.arguments[2]
            Task { @MainActor in
                let ok = await OWNWakeSupervisor.shared.enableGeminiInboxMonitor(geminiAlias: alias, serviceRunning: true, faster: CommandLine.arguments.count == 4)
                print(ok ? "Gemini inbox monitor route enabled." : "Gemini inbox monitor prerequisites not verified.")
                exit(ok ? 0 : 2)
            }
            RunLoop.main.run()
            exit(1)
        }
        if CommandLine.arguments == [CommandLine.arguments[0], "--run-mcp-worker"] {
            MCPWorker.runAndExit()
        }
        if CommandLine.arguments == [CommandLine.arguments[0], "--native-plan-validate"] {
            // Local contract validation only; never dispatches an operation.
            // Bound input before parsing and do not echo plan contents.
            let input = FileHandle.standardInput.readData(ofLength: OWNAutomationPlanWire.maximumPayloadBytes + 1)
            do {
                let plan = try OWNAutomationPlanWire.decode(input)
                print("{\"valid\":true,\"steps\":\(plan.steps.count)}")
                exit(0)
            } catch {
                print("{\"valid\":false}")
                exit(2)
            }
        }
        if CommandLine.arguments == [CommandLine.arguments[0], "--native-automation-fixture"] {
            OWNAutomationLab.runFixtureAndExit()
        }
        if CommandLine.arguments == [CommandLine.arguments[0], "--native-automation-lab"] {
            Task { @MainActor in await OWNAutomationLab.runAndExit() }
            RunLoop.main.run()
            exit(1)
        }
        if CommandLine.arguments.contains("--run-self-tests") {
            SelfTests.runAllAndExit()
        }

        if let idx = CommandLine.arguments.firstIndex(of: "--render-preview"),
           CommandLine.arguments.indices.contains(idx + 1) {
            let outDir = CommandLine.arguments[idx + 1]
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            app.appearance = NSAppearance(named: .darkAqua)
            Task { @MainActor in
                await SelfTests.renderVisualPreviews(to: outDir)
                exit(0)
            }
            RunLoop.main.run()
            exit(1)
        }

        if CommandLine.arguments.contains("--scan-graph") {
            let listeners = ProcessScanner().scan(manualProjects: ProjectStore().load(), mode: .all)
            let resources = SystemResourceMonitor().sample()
            let (snapshot, _) = ProcessGraphScanner().scan(listeners: listeners, swapUsage: resources.swap)
            print("roots=\(snapshot.roots.count)\ttracked=\(snapshot.totalTrackedProcesses)\tports=\(snapshot.allPortsCount)\tworkspaces=\(snapshot.workspaces.count)\tanomalies=\(snapshot.anomalyCount)")
            for anomaly in snapshot.anomalies.prefix(8) {
                print("ANOMALY\t\(anomaly.severity)\t\(anomaly.kind.rawValue)\t\(anomaly.title)\t\(anomaly.detail)")
            }
            for root in snapshot.roots.prefix(12) {
                let mem = formatCompactMemory(root.rolledMemoryBytes)
                let ports = root.rolledPorts.map { ":\($0)" }.joined(separator: ",")
                print("ROOT\tpid=\(root.pid)\trole=\(root.role.rawValue)\t\(root.name)\tram=\(mem)\tchildren=\(root.descendantCount)\tports=\(ports)")
            }
            exit(0)
        }

        if CommandLine.arguments.contains("--scan-once") || CommandLine.arguments.contains("--scan-all") {
            let projects = ProjectStore().load()
            let mode: ProcessViewMode = CommandLine.arguments.contains("--scan-all") ? .all : .dev
            let processes = ProcessScanner().scan(manualProjects: projects, mode: mode)
            for process in processes {
                let memory = String(format: "%.0fM", process.resources.memoryMegabytes)
                let cpu = String(format: "%.1f%%", process.resources.cpuPercent)
                print("\(process.kind.title)\t\(process.name)\t:\(process.port)\tpid=\(process.pid)\t\(process.framework)\tcpu=\(cpu)\tram=\(memory)\tup=\(process.resources.uptime)\t\(process.urlString)")
            }
            exit(0)
        }

        if CommandLine.arguments.contains("--scan-agents") {
            let listeners = ProcessScanner().scan(manualProjects: ProjectStore().load(), mode: .all)
            var portsByPID: [Int32: [Int]] = [:]
            for row in listeners {
                portsByPID[row.pid, default: []].append(row.port)
            }
            for (pid, ports) in portsByPID {
                portsByPID[pid] = Array(Set(ports)).sorted()
            }
            for item in AgentActivity.attachingPorts(portsByPID, to: AgentActivityScanner().scan()) {
                let pid = item.pid.map(String.init) ?? "-"
                let ports = item.listeningPorts.isEmpty ? "" : "\tports=" + item.listeningPorts.map { ":\($0)" }.joined(separator: ",")
                print("\(item.kind.title)\t\(item.title)\tpid=\(pid)\t\(item.detail)\(ports)")
            }
            exit(0)
        }

        if CommandLine.arguments.contains("--scan-activity") {
            for process in ProcessScanner().scanActivity() {
                let memory = String(format: "%.0fM", process.resources.memoryMegabytes)
                let cpu = String(format: "%.1f%%", process.resources.cpuPercent)
                let pid = process.primaryPID.map(String.init) ?? "-"
                print("\(process.kind.title)\t\(process.name)\tpid=\(pid)\tprocesses=\(process.processCount)\tcpu=\(cpu)\trss=\(memory)\tup=\(process.resources.uptime)\tstoppable=\(process.canStop ? "yes" : "no")")
            }
            exit(0)
        }

        if CommandLine.arguments.contains("--system-stats") {
            let monitor = SystemResourceMonitor()
            _ = monitor.sample()
            Thread.sleep(forTimeInterval: 0.25)
            let resources = monitor.sample()
            let cpu = resources.cpuPercent.map { String(format: "%.1f%%", $0) } ?? "-"
            let used = ByteCountFormatter.string(fromByteCount: Int64(clamping: resources.memoryUsedBytes), countStyle: .memory)
            let total = ByteCountFormatter.string(fromByteCount: Int64(clamping: resources.memoryTotalBytes), countStyle: .memory)
            let swap = resources.swap.map {
                let swapUsed = ByteCountFormatter.string(fromByteCount: Int64(clamping: $0.usedBytes), countStyle: .memory)
                let swapTotal = ByteCountFormatter.string(fromByteCount: Int64(clamping: $0.totalBytes), countStyle: .memory)
                return "\(swapUsed)/\(swapTotal)"
            } ?? "unavailable"
            print("cpu=\(cpu)\tram=\(used)/\(total)\tram_percent=\(String(format: "%.1f%%", resources.memoryPercent))\tswap=\(swap)")
            exit(0)
        }

        if CommandLine.arguments.contains("--recovery-status") {
            guard FeatureFlags.sessionRecovery else {
                print("disabled")
                exit(0)
            }
            let snapshot = SessionRecoveryService.persistedSnapshot()
            print("active=\(snapshot.activeCount)\tpending=\(snapshot.pendingCount)\tevents=\(snapshot.recentEvents.count)")
            exit(0)
        }

        let application = NSApplication.shared
        let windows = UtilityWindows(
            showAgentsAtLaunch: CommandLine.arguments.contains("--show-agents"),
            showBridgeAtLaunch: CommandLine.arguments.contains("--show-gemini-bridge")
        )
        application.delegate = windows
        withExtendedLifetime(windows) { application.run() }
    }
}

struct MenuBarIcon: View {
    let resources: SystemResourceUsage
    let metric: MenuBarMetric
    let hasWarning: Bool
    let recovery: SessionRecoverySnapshot
    var repeatingPrompts = false
    var anomalyCount = 0
    var activePortCount = 0
    var hasCriticalAnomaly = false
    var bridgeStatus: BridgeMenuStatus? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 4) {
            Image(nsImage: MenuBarStatusGlyph.image)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 15, height: 15)
                .foregroundStyle(glyphTint)

            statusContent

            if let bridgeStatus {
                Image(systemName: bridgeStatus.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(bridgeStatus.tint)
                    .accessibilityLabel(bridgeStatus.label)
            }

            if repeatingPrompts {
                Image(systemName: "repeat")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.accentBlue)
                    .accessibilityLabel("Repeating prompts")
            }
        }
        .fixedSize()
        .help(statusHelp)
        .accessibilityLabel(accessibilitySummary)
    }

    @ViewBuilder
    private var statusContent: some View {
        switch presentation.content(isRecovering: FeatureFlags.sessionRecovery && recovery.isRecovering) {
        case .recovering:
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.primary)
        case let .metric(metricLabel, _):
            if let metricLabel {
                Text(verbatim: metricLabel)
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(metricTint)
            }
        }
    }

    private var swapRatio: Double {
        guard let swap = resources.swap, swap.totalBytes > 0 else { return 0 }
        return min(max(Double(swap.usedBytes) / Double(swap.totalBytes), 0), 1)
    }

    private var isSwapCritical: Bool {
        guard let swap = resources.swap, swap.isActive else { return false }
        return swapRatio >= 0.85 || swap.usedBytes >= 3_584 * 1_048_576
    }

    private var isMemoryStressed: Bool {
        resources.memoryPercent >= 85 || isSwapCritical
    }

    private var glyphTint: Color {
        if hasCriticalAnomaly || resources.memoryPercent >= 92 || isSwapCritical {
            return WorkspaceStyle.negative
        }
        return .primary
    }

    private var metricTint: Color {
        if hasCriticalAnomaly || resources.memoryPercent >= 92 || isSwapCritical {
            return WorkspaceStyle.negative
        }
        if isMemoryStressed {
            return WorkspaceStyle.caution
        }
        return .primary
    }

    private var presentation: MenuBarStatusPresentation {
        MenuBarStatusPresentation(
            resources: resources,
            metric: metric
        )
    }

    private var accessibilitySummary: String {
        var parts = [presentation.accessibilityLabel(hasWarning: hasWarning)]
        if anomalyCount > 0 {
            parts.append("\(anomalyCount) \(anomalyCount == 1 ? "signal" : "signals")")
        }
        if repeatingPrompts {
            parts.append("repeating prompts")
        }
        if let bridgeStatus { parts.append(bridgeStatus.label) }
        return parts.joined(separator: ", ")
    }

    private var statusHelp: String {
        var lines: [String] = []
        let cpu = resources.cpuPercent.map { String(format: "CPU %.0f%%", $0) } ?? "CPU --"
        let ramUsed = ByteCountFormatter.string(fromByteCount: Int64(clamping: resources.memoryUsedBytes), countStyle: .memory)
        let ramTotal = ByteCountFormatter.string(fromByteCount: Int64(clamping: resources.memoryTotalBytes), countStyle: .memory)
        lines.append("\(cpu)  ·  RAM \(ramUsed) / \(ramTotal)")
        if let swap = resources.swap, swap.isActive {
            let swapUsed = ByteCountFormatter.string(fromByteCount: Int64(clamping: swap.usedBytes), countStyle: .memory)
            let swapTotal = ByteCountFormatter.string(fromByteCount: Int64(clamping: swap.totalBytes), countStyle: .memory)
            lines.append("Swap \(swapUsed) / \(swapTotal)")
        }
        if let battery = resources.battery {
            lines.append(battery.statusDescription)
        }
        if activePortCount > 0 {
            lines.append("\(activePortCount) active listening \(activePortCount == 1 ? "port" : "ports")")
        }
        if anomalyCount > 0 {
            lines.append("\(anomalyCount) attention \(anomalyCount == 1 ? "signal" : "signals")")
        }
        if FeatureFlags.sessionRecovery && recovery.isRecovering {
            lines.append(recovery.statusText)
        }
        if let bridgeStatus { lines.append(bridgeStatus.label) }
        return lines.joined(separator: "\n")
    }
}

/// Compact status with distinct shapes as well as color.
enum BridgeMenuStatus {
    case ready, checking, localOnly, stopped, unavailable

    var label: String {
        switch self {
        case .ready: "Mac access: online"
        case .checking: "Mac access: checking"
        case .localOnly: "Mac access: local only"
        case .stopped: "Mac access: stopped"
        case .unavailable: "Mac access: unavailable"
        }
    }

    var symbol: String {
        switch self {
        case .ready: "link"
        case .checking: "ellipsis"
        case .localOnly: "exclamationmark.circle"
        case .stopped: "pause.circle"
        case .unavailable: "exclamationmark.triangle"
        }
    }

    var tint: Color {
        switch self {
        case .ready: WorkspaceStyle.positive
        case .checking, .stopped: .secondary
        case .localOnly: WorkspaceStyle.caution
        case .unavailable: WorkspaceStyle.negative
        }
    }
}

@MainActor
extension GeminiBridgeModel {
    var menuStatus: BridgeMenuStatus? {
        switch snapshot.state {
        case .notInstalled: return nil
        case .unknown: return snapshot.installationPresent ? .checking : nil
        case .starting: return .checking
        case .healthy: return .ready
        case .localOnly: return .localOnly
        case .stopped: return .stopped
        case .unhealthy: return .unavailable
        }
    }
}
