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

/// Inline clickable workspace link jumping to Operations -> Workspace for that repo.
struct WorkspaceJumpChip: View {
    let name: String
    let rootPath: String
    let onTap: () -> Void
    @TreeState private var hovered = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 3) {
                Image(systemName: "arrow.triangle.branch")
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
        .help("Open workspace \(name)")
        .accessibilityLabel("Workspace \(name)")
    }
}

/// Borderless horizontal strip showing active smart anomalies strictly when present.
struct SmartSignalsStrip: View {
    let anomalies: [ProcessAnomaly]
    var compact: Bool = false
    let onSelectAnomaly: (ProcessAnomaly) -> Void

    var body: some View {
        if !anomalies.isEmpty {
            VStack(alignment: .leading, spacing: compact ? 4 : 6) {
                ForEach(anomalies.prefix(compact ? 2 : 4)) { anomaly in
                    SmartSignalRow(anomaly: anomaly, compact: compact) {
                        onSelectAnomaly(anomaly)
                    }
                }
            }
            .padding(.bottom, compact ? 4 : 10)
        }
    }
}

private struct SmartSignalRow: View {
    let anomaly: ProcessAnomaly
    let compact: Bool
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
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: compact ? 10.5 : 11.5, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 14)
                    .accessibilityHidden(true)

                Text(verbatim: anomaly.title)
                    .font(.system(size: compact ? 11.5 : 12, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)
                    .lineLimit(1)

                if !compact {
                    Text(verbatim: anomaly.detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 4)

                if let reclaim = anomaly.reclaimableBytes, reclaim >= 50 * 1_048_576 {
                    Text(verbatim: formatCompactMemory(reclaim))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(tint)
                }

                if canJump {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(hovered ? WorkspaceStyle.ink : WorkspaceStyle.subtleInk)
                }
            }
            .padding(.horizontal, compact ? 8 : 10)
            .frame(height: compact ? 28 : 32)
            .background(
                tint.opacity(hovered && canJump ? 0.16 : 0.09),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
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

/// Expandable row in the main Activity Process Graph tree (zero opaque boxes, max 1 depth).
struct ProcessTreeRowView: View {
    static let columnSpacing: CGFloat = 10
    static let portsWidth: CGFloat = 86
    static let cpuWidth: CGFloat = 52
    static let ramWidth: CGFloat = 72
    static let actionWidth: CGFloat = 54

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
    private var displayCPU: Double { depth == 0 && isExpanded ? node.selfCPU : (isExpanded ? node.selfCPU : node.rolledCPU) }
    private var displayMemory: UInt64 { isExpanded ? node.selfMemoryBytes : node.rolledMemoryBytes }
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
        let portsToShow = orderedPorts

        HStack(spacing: Self.columnSpacing) {
            // Tree indent + hairline connector + disclosure chevron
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

                    if node.hasChildren && !isExpanded {
                        Text(verbatim: "\(node.descendantCount)")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .padding(.horizontal, 5)
                            .frame(height: 16)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                            .accessibilityLabel("\(node.descendantCount) child processes")
                    }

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
                    Text(verbatim: node.role.title)
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                    Text(verbatim: "PID \(node.pid)")
                        .font(.system(size: 11, design: .monospaced).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                    if let wsName = node.workspaceName, let wsRoot = node.workspaceRoot {
                        WorkspaceJumpChip(name: wsName, rootPath: wsRoot) {
                            onWorkspaceClick(wsRoot)
                        }
                    } else if let fw = node.framework, fw.localizedCaseInsensitiveCompare(node.name) != .orderedSame {
                        Text(verbatim: fw)
                            .font(.system(size: 11))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                    }
                    if isExpanded && node.hasChildren {
                        Text(verbatim: "total \(formatCompactMemory(node.rolledMemoryBytes))")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                }
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                if node.hasChildren { onToggleExpand() }
            }

            // Listening ports column (clickable cross-links to Ports tab)
            HStack(spacing: 4) {
                Spacer(minLength: 0)
                if let firstPort = portsToShow.first {
                    PortJumpChip(port: firstPort, isOrphan: node.isOrphanListener) {
                        onPortClick(firstPort)
                    }
                    if portsToShow.count > 1 {
                        Text(verbatim: "+\(portsToShow.count - 1)")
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

            HStack(spacing: 2) {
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
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(hovered ? WorkspaceStyle.negative : WorkspaceStyle.mutedInk)
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceButton(destructive: true, cornerRadius: 7))
                    .help(node.hasChildren ? "Preview cascade stop for \(node.name)" : "Stop \(node.name)")
                    .accessibilityLabel("Stop \(node.name)")
                } else {
                    Image(systemName: "lock")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.disabledInk)
                        .frame(width: 26, height: 26)
                        .help(node.stopUnavailableReason ?? "Read-only process")
                }

                if let wsRoot = node.workspaceRoot {
                    Button {
                        onWorkspaceClick(wsRoot)
                    } label: {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .frame(width: 24, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceButton(cornerRadius: 7))
                    .help("Open workspace \(node.workspaceName ?? wsRoot)")
                    .accessibilityLabel("Open workspace")
                } else {
                    Color.clear.frame(width: 24, height: 26)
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
                Button("Open Workspace in Operations") { onWorkspaceClick(wsRoot) }
                Button("Reveal Workspace in Finder") {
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
        .help("Uptime \(node.uptime) · Self RAM \(formatCompactMemory(node.selfMemoryBytes)) · Total \(formatCompactMemory(node.rolledMemoryBytes))")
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
        case .system: "gearshape"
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
