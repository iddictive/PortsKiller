import AppKit
import SwiftUI

private typealias TreeState<Value> = SwiftUI.State<Value>

/// Inline clickable port chip jumping straight to the owning process in Ports.
struct PortJumpChip: View {
    let port: Int
    var isOrphan: Bool = false
    let onTap: () -> Void
    @TreeState private var hovered = false

    var body: some View {
        Button(action: onTap) {
            Text(verbatim: ":\(port)")
                .font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(isOrphan ? WorkspaceStyle.caution : WorkspaceStyle.portAccent)
                .padding(.horizontal, 5)
                .frame(height: 18)
                .background(
                    (isOrphan ? WorkspaceStyle.caution : WorkspaceStyle.portAccent)
                        .opacity(hovered ? 0.22 : 0.10),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Jump to port :\(port)")
        .accessibilityLabel("Port \(port)")
    }
}

/// Inline clickable folder/workspace link: opens Git workspace in Operations ONLY when `.git` exists,
/// otherwise reveals the local folder in Finder without dead-ending on a Git error.
struct WorkspaceJumpChip: View {
    let name: String
    let rootPath: String
    let onTap: () -> Void
    @TreeState private var hovered = false

    private var isGitRepo: Bool {
        OperationsWorkspaceSource.hasGitRepository(at: rootPath)
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 3) {
                Image(systemName: isGitRepo ? "arrow.triangle.branch" : "folder")
                    .font(.system(size: 9, weight: .medium))
                Text(verbatim: name)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(hovered ? WorkspaceStyle.ink : WorkspaceStyle.mutedInk)
            .padding(.horizontal, 5)
            .frame(height: 18)
            .background(
                Color.primary.opacity(hovered ? 0.10 : 0.0),
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(isGitRepo ? "Open Git workspace \(name)" : "Reveal \(name) in Finder")
        .accessibilityLabel(isGitRepo ? "Git workspace \(name)" : "Folder \(name)")
    }
}

/// Single quiet inline bar surfacing actionable anomalies without stacked brown alert banners.
struct SmartSignalsStrip: View {
    let anomalies: [ProcessAnomaly]
    let onSelectAnomaly: (ProcessAnomaly) -> Void

    private var prioritized: [ProcessAnomaly] {
        // Prefer actionable anomalies (orphan ports, duplicate servers, growing RAM) over repeating top-row RAM hogs.
        let actionable = anomalies.filter { $0.kind != .runawayRAM }
        return Array((actionable.isEmpty ? anomalies.prefix(1) : actionable.prefix(3)))
    }

    var body: some View {
        let items = prioritized
        if !items.isEmpty {
            HStack(spacing: 12) {
                ForEach(items) { anomaly in
                    SmartSignalInlineItem(anomaly: anomaly) {
                        onSelectAnomaly(anomaly)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(
                WorkspaceStyle.surfaceL2,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .padding(.bottom, 10)
        }
    }
}

private struct SmartSignalInlineItem: View {
    let anomaly: ProcessAnomaly
    let action: () -> Void
    @TreeState private var hovered = false

    private var tint: Color {
        anomaly.severity == .critical ? WorkspaceStyle.negative : WorkspaceStyle.caution
    }

    private var symbol: String {
        switch anomaly.kind {
        case .highSwapPressure: "memorychip"
        case .runawayRAM, .growingRAM: "arrow.up.right"
        case .orphanPortListener: "exclamationmark.triangle"
        case .duplicateDevServer: "square.on.square"
        }
    }

    var body: some View {
        let canJump = anomaly.targetPID != nil || anomaly.targetPort != nil || anomaly.workspaceRoot != nil
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tint)
                Text(verbatim: anomaly.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(hovered && canJump ? WorkspaceStyle.ink : WorkspaceStyle.inkPrimary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canJump)
        .onHover { hovered = $0 }
        .help(anomaly.detail)
    }
}

/// Safe cascade-stop preview listing every verified target PID, port, RAM estimate, and skipped protected child.
struct CascadeStopSheet: View {
    let plan: CascadeStopPlan
    let onConfirm: () -> Void
    let onCancel: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "stop.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(WorkspaceStyle.negative)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Stop \(plan.rootName)?")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)
                    Text(verbatim: summaryLine)
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
                Spacer(minLength: 0)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Will receive SIGTERM (\(plan.includedProcesses.count))")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                        ForEach(plan.includedProcesses) { item in
                            targetRow(item, skipped: false)
                        }
                    }

                    if !plan.skippedProtected.isEmpty {
                        WorkspaceSeparator()
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Protected — will stay running (\(plan.skippedProtected.count))")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(WorkspaceStyle.caution)
                            ForEach(plan.skippedProtected) { item in
                                targetRow(item, skipped: true)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 240)

            HStack {
                if !plan.affectedPorts.isEmpty {
                    Text(verbatim: "Frees " + plan.affectedPorts.map { ":\($0)" }.joined(separator: ", "))
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.portAccent)
                }
                Spacer(minLength: 8)
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Stop \(plan.includedProcesses.count) \(plan.includedProcesses.count == 1 ? "process" : "processes")", role: .destructive, action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .tint(WorkspaceStyle.negative)
            }
        }
        .padding(20)
        .frame(width: 430)
        .background(WorkspaceStyle.canvas(solid: reduceTransparency))
    }

    private var summaryLine: String {
        let count = plan.includedProcesses.count
        let mem = formatCompactMemory(plan.estimatedReclaimBytes)
        return "PID \(plan.rootPID) · \(count) verified \(count == 1 ? "process" : "processes") · ~\(mem) reclaimable"
    }

    private func targetRow(_ target: CascadeTarget, skipped: Bool) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: target.name)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(skipped ? WorkspaceStyle.mutedInk : WorkspaceStyle.ink)
                .lineLimit(1)
            Text(verbatim: "PID \(target.pid)")
                .font(.system(size: 11, design: .monospaced).monospacedDigit())
                .foregroundStyle(WorkspaceStyle.subtleInk)
            ForEach(target.ports.prefix(2), id: \.self) { port in
                Text(verbatim: ":\(port)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(skipped ? WorkspaceStyle.subtleInk : WorkspaceStyle.portAccent)
            }
            Spacer(minLength: 4)
            Text(verbatim: formatCompactMemory(target.memoryBytes))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(skipped ? WorkspaceStyle.subtleInk : WorkspaceStyle.inkPrimary)
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 8)
        .background(
            Color.primary.opacity(skipped ? 0.025 : 0.045),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
    }
}

/// Expandable row in the main Activity Process Graph tree (calm, borderless, zero badge soup).
struct ProcessTreeRowView: View {
    static let columnSpacing: CGFloat = 10
    static let portsWidth: CGFloat = 86
    static let cpuWidth: CGFloat = 52
    static let ramWidth: CGFloat = 72
    static let actionWidth: CGFloat = 44

    let node: ProcessNode
    let depth: Int
    let isExpanded: Bool
    let isHighlighted: Bool
    let pendingAction: String?
    let onToggleExpand: () -> Void
    let onPortClick: (Int) -> Void
    let onWorkspaceClick: (String) -> Void
    let onRequestStop: (ProcessNode) -> Void

    @TreeState private var hovered = false

    private var indent: CGFloat { CGFloat(min(depth, 4)) * 20 }
    // Keep rolled-up totals stable on parent rows so RAM↓ sort order never jumps visually on expand.
    private var displayCPU: Double { node.hasChildren ? node.normalizedRolledCPUPercent : node.normalizedSelfCPUPercent }
    private var displayMemory: UInt64 { node.hasChildren ? node.rolledMemoryBytes : node.selfMemoryBytes }
    private var displayMemoryMB: Double { Double(displayMemory) / 1_048_576 }

    var body: some View {
        let icon = node.role == .system && (node.appBundlePath == nil || node.appBundlePath?.hasSuffix("loginwindow.app") == true)
            ? nil
            : ProcessIconResolver.appIcon(
                executablePath: node.executablePath,
                pid: node.pid,
                fallbackName: node.appBundlePath.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? node.name
            )
        let semantic = node.role == .system
            ? (symbol: "gearshape.2", tint: WorkspaceStyle.subtleInk)
            : ProcessIconResolver.semanticFallback(
                for: node.name + " " + (node.framework ?? ""),
                defaultSymbol: roleSymbol(node.role)
            )
        let orderedPorts = isExpanded
            ? node.listeningPorts.map(\.port)
            : (node.listeningPorts.map(\.port) + node.rolledPorts.filter { port in !node.listeningPorts.contains(where: { $0.port == port }) })

        HStack(spacing: Self.columnSpacing) {
            HStack(spacing: 4) {
                if depth > 0 {
                    Rectangle()
                        .fill(WorkspaceStyle.hairline)
                        .frame(width: 1, height: 22)
                        .padding(.leading, indent - 10)
                        .padding(.trailing, 3)
                        .accessibilityHidden(true)
                }

                if node.hasChildren {
                    Button(action: onToggleExpand) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .frame(width: 18, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isExpanded ? "Collapse \(node.name)" : "Expand \(node.name)")
                } else {
                    Color.clear.frame(width: 18, height: 22)
                }

                ProcessIconView(
                    icon: icon,
                    fallbackSymbol: semantic.symbol,
                    fallbackTint: semantic.tint,
                    size: depth == 0 ? 24 : 20
                )
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: node.name)
                        .font(.system(size: depth == 0 ? 13 : 12.5, weight: depth == 0 ? .semibold : .medium))
                        .foregroundStyle(WorkspaceStyle.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if node.anomalyFlags.contains(.orphanPortListener) {
                        Text("Orphan")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.caution)
                    } else if node.anomalyFlags.contains(.duplicateDevServer) {
                        Text("Duplicate")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.caution)
                    } else if node.growthBytes > 0 {
                        Text(verbatim: "+\(formatCompactMemory(UInt64(node.growthBytes)))")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.negative)
                    }
                }

                HStack(spacing: 8) {
                    if node.hasChildren {
                        Text(verbatim: isExpanded
                             ? "\(node.descendantCount) children · self \(formatCompactMemory(node.selfMemoryBytes))"
                             : "\(node.descendantCount) \(node.descendantCount == 1 ? "process" : "processes")")
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    } else {
                        Text(verbatim: node.role.title)
                            .font(.system(size: 11.5))
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                    if let wsName = node.workspaceName, let wsRoot = node.workspaceRoot {
                        WorkspaceJumpChip(name: wsName, rootPath: wsRoot) {
                            onWorkspaceClick(wsRoot)
                        }
                    } else if let fw = node.framework, fw.localizedCaseInsensitiveCompare(node.name) != .orderedSame {
                        Text(verbatim: fw)
                            .font(.system(size: 11.5))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                    }
                }
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                if node.hasChildren { onToggleExpand() }
            }

            HStack(spacing: 4) {
                Spacer(minLength: 0)
                if let firstPort = orderedPorts.first {
                    PortJumpChip(port: firstPort, isOrphan: node.isOrphanListener) {
                        onPortClick(firstPort)
                    }
                    if orderedPorts.count > 1 {
                        Text(verbatim: "+\(orderedPorts.count - 1)")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                } else {
                    Text("—")
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                }
            }
            .frame(width: Self.portsWidth, alignment: .trailing)

            Text(verbatim: formatCPU(displayCPU))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(WorkspaceStyle.cpuHeatColor(percent: displayCPU))
                .frame(width: Self.cpuWidth, alignment: .trailing)

            Text(verbatim: formatCompactMemory(displayMemory))
                .font(.system(size: 12.5, weight: displayMemoryMB >= 2048 ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(WorkspaceStyle.memoryHeatColor(megabytes: displayMemoryMB))
                .frame(width: Self.ramWidth, alignment: .trailing)

            Group {
                if let pendingAction {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 26, height: 26)
                        .help(pendingAction)
                } else if node.canStop {
                    Button {
                        onRequestStop(node)
                    } label: {
                        Image(systemName: "stop.circle")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(hovered ? WorkspaceStyle.negative : WorkspaceStyle.mutedInk)
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceButton(destructive: true, cornerRadius: 7))
                    .help(node.hasChildren ? "Preview cascade stop for \(node.name)" : "Stop \(node.name)")
                    .accessibilityLabel("Stop \(node.name)")
                } else {
                    Color.clear.frame(width: 26, height: 26)
                }
            }
            .frame(width: Self.actionWidth, alignment: .center)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, depth == 0 ? 7 : 5)
        .frame(minHeight: depth == 0 ? 48 : 38)
        .background(
            isHighlighted
                ? WorkspaceStyle.accentBlue.opacity(0.16)
                : (hovered ? WorkspaceStyle.rowHovered : Color.clear),
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous)
        )
        .onHover { hovered = $0 }
        .contextMenu {
            Button("Copy PID \(node.pid)") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(String(node.pid), forType: .string)
            }
            if let wsRoot = node.workspaceRoot {
                if OperationsWorkspaceSource.hasGitRepository(at: wsRoot) {
                    Button("Open Workspace in Operations") { onWorkspaceClick(wsRoot) }
                }
                Button("Reveal Folder in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: wsRoot, isDirectory: true)])
                }
            }
            if let firstPort = node.rolledPorts.first {
                Button("Show Port :\(firstPort)") { onPortClick(firstPort) }
            }
            if node.canStop {
                Divider()
                Button(node.hasChildren ? "Preview Cascade Stop…" : "Stop \(node.name)…", role: .destructive) {
                    onRequestStop(node)
                }
            }
        }
        .help("PID \(node.pid) · Uptime \(node.uptime) · Self \(formatCompactMemory(node.selfMemoryBytes)) · Total \(formatCompactMemory(node.rolledMemoryBytes))")
    }

    private func roleSymbol(_ role: ProcessNodeRole) -> String {
        switch role {
        case .app: "macwindow"
        case .agent: "sparkles"
        case .languageServer: "text.alignleft"
        case .mcpBridge: "puzzlepiece.extension"
        case .devServer: "chevron.left.forwardslash.chevron.right"
        case .service: "cylinder"
        case .simulator: "iphone"
        case .helper: "cube"
        case .tool: "terminal"
        case .system: "gearshape.2"
        }
    }
}

/// Sleek native sidebar resource gauge for CPU, RAM, and Swap (clicks through to Activity).
struct SidebarResourceCard: View {
    let resources: SystemResourceUsage
    let onOpenActivity: () -> Void
    @TreeState private var hovered = false

    private var cpuFraction: Double {
        min(max((resources.cpuPercent ?? 0) / 100.0, 0), 1)
    }

    private var ramFraction: Double {
        min(max(resources.memoryPercent / 100.0, 0), 1)
    }

    private var swapFraction: Double {
        guard let swap = resources.swap, swap.totalBytes > 0 else { return 0 }
        return min(max(Double(swap.usedBytes) / Double(swap.totalBytes), 0), 1)
    }

    private var ramTint: Color {
        if resources.memoryPercent >= 90 { return WorkspaceStyle.negative }
        if resources.memoryPercent >= 78 { return WorkspaceStyle.caution }
        return WorkspaceStyle.barFill
    }

    private var swapTint: Color {
        if swapFraction >= 0.85 { return WorkspaceStyle.negative }
        if swapFraction >= 0.60 { return WorkspaceStyle.caution }
        return WorkspaceStyle.barFill
    }

    private func batteryTint(_ battery: BatteryUsage) -> Color {
        if battery.percent <= 10 { return WorkspaceStyle.negative }
        if battery.percent <= 20 { return WorkspaceStyle.caution }
        return battery.isCharging == true ? WorkspaceStyle.positive : WorkspaceStyle.barFill
    }

    private var accessibilitySummary: String {
        var parts = [
            "System resources: CPU \(resources.cpuPercent.map { String(format: "%.0f percent", $0) } ?? "unavailable")",
            "RAM \(compactRAMLabel)"
        ]
        if let swap = resources.swap, swap.isActive { parts.append("Swap \(formatCompactMemory(swap.usedBytes))") }
        if let battery = resources.battery { parts.append(battery.statusDescription) }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        Button(action: onOpenActivity) {
            VStack(alignment: .leading, spacing: 8) {
                meterRow(
                    label: "CPU",
                    value: resources.cpuPercent.map { String(format: "%.0f%%", $0) } ?? "--",
                    fraction: cpuFraction,
                    tint: WorkspaceStyle.cpuHeatColor(percent: resources.cpuPercent ?? 0) == WorkspaceStyle.inkPrimary
                        ? WorkspaceStyle.barFill
                        : WorkspaceStyle.cpuHeatColor(percent: resources.cpuPercent ?? 0)
                )
                meterRow(
                    label: "RAM",
                    value: compactRAMLabel,
                    fraction: ramFraction,
                    tint: ramTint
                )
                if let swap = resources.swap, swap.isActive {
                    meterRow(
                        label: "Swap",
                        value: formatCompactMemory(swap.usedBytes),
                        fraction: swapFraction,
                        tint: swapTint
                    )
                }
                if let battery = resources.battery {
                    meterRow(
                        label: "Battery",
                        value: battery.compactValue,
                        fraction: Double(battery.percent) / 100,
                        tint: batteryTint(battery)
                    )
                    .help(battery.statusDescription)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9)
            .padding(.vertical, 10)
            .background(
                hovered ? WorkspaceStyle.hovered : WorkspaceStyle.surfaceL2,
                in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Open Resource Activity (⌘4)" + (resources.battery.map { "\n" + $0.statusDescription } ?? ""))
        .accessibilityLabel(accessibilitySummary)
    }

    private var compactRAMLabel: String {
        let usedGB = Double(resources.memoryUsedBytes) / 1_073_741_824
        let totalGB = Double(resources.memoryTotalBytes) / 1_073_741_824
        return String(format: "%.1f / %.0f GB", usedGB, totalGB)
    }

    private func meterRow(label: String, value: String, fraction: Double, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                Spacer(minLength: 4)
                Text(verbatim: value)
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .lineLimit(1)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(WorkspaceStyle.track)
                    Capsule(style: .continuous)
                        .fill(tint)
                        .frame(width: max(0, proxy.size.width * fraction))
                }
            }
            .frame(height: 3.5)
            .accessibilityHidden(true)
        }
    }
}

func formatCompactMemory(_ bytes: UInt64) -> String {
    let mb = Double(bytes) / 1_048_576
    if mb >= 1024 {
        return String(format: "%.1f GB", mb / 1024)
    }
    if mb >= 1 {
        return String(format: "%.0f MB", mb)
    }
    return "0 MB"
}

func formatCPU(_ percent: Double) -> String {
    percent < 10 ? String(format: "%.1f%%", percent) : String(format: "%.0f%%", percent)
}
