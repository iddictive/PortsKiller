import AppKit
import Combine
import SwiftUI

private typealias QuickAppsState<Value> = SwiftUI.State<Value>

@MainActor
final class QuickAppsFocus: ObservableObject {
    @Published private(set) var request = 0

    func focusSearch() { request &+= 1 }
}

/// The status item's transient launcher for regular apps and observed local processes.
@MainActor
struct QuickAppsView: View {
    @ObservedObject var model: AppModel
    let onOpenWorkspace: () -> Void
    let onOpenPrompts: () -> Void
    let onClose: () -> Void
    let onSizeChange: (CGSize) -> Void
    let maximumBodyHeight: CGFloat
    @ObservedObject var focusRequest: QuickAppsFocus

    @QuickAppsState private var apps: [Entry]
    @AppStorage("QuickApps.mode") private var mode: Mode = .apps
    @QuickAppsState private var appQuery = ""
    @QuickAppsState private var processQuery = ""
    @QuickAppsState private var processKind: ActivityProcessKind?
    @QuickAppsState private var processSort: QuickSort = .ram
    @QuickAppsState private var expandedPIDs: Set<Int32> = []
    @QuickAppsState private var confirmStop: ActivityProcess?
    @QuickAppsState private var confirmCascadePlan: CascadeStopPlan?
    @QuickAppsState private var pending: Set<Entry.ID> = []
    @QuickAppsState private var warnings: [Entry.ID: String] = [:]
    @QuickAppsState private var hoveredProcessID: String?
    @QuickAppsState private var hoveredNodePID: Int32?
    @QuickAppsState private var hoveredAppID: Entry.ID?
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private enum QuickSort: String, CaseIterable, Identifiable {
        case ram = "RAM"
        case cpu = "CPU"
        case ports = "Ports"
        case name = "Name"
        var id: Self { self }

        var treeOrder: ProcessTreeSortOrder {
            switch self {
            case .ram: .ram
            case .cpu: .cpu
            case .ports: .ports
            case .name: .name
            }
        }
    }

    private enum Mode: String, CaseIterable, Identifiable {
        case apps = "Apps"
        case processes = "Processes"

        var id: Self { self }
    }

    private static let processKinds: [ActivityProcessKind] = [.simulator, .developerTool, .application, .other, .system]

    private struct Entry: Identifiable {
        struct ID: Hashable {
            let pid: pid_t
            let start: Date?
        }

        let id: ID
        let name: String
        let bundleURL: URL
        let application: NSRunningApplication
    }

    private static let protectedBundleIdentifiers: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.loginwindow",
        "com.apple.systemuiserver", "com.apple.controlcenter", "com.apple.windowmanager",
        "com.apple.notificationcenterui", "com.apple.spotlight", "com.apple.securityagent"
    ]
    private static let coreServicesPath = "/System/Library/CoreServices/"
    private static let rowHeight: CGFloat = 48
    private static let childRowHeight: CGFloat = 38
    private static let confirmationHeight: CGFloat = 64
    static let width: CGFloat = 388
    static let maxBodyHeight: CGFloat = 340
    static let maxChromeHeight: CGFloat = 210

    init(model: AppModel, focusRequest: QuickAppsFocus, maximumBodyHeight: CGFloat,
         onSizeChange: @escaping (CGSize) -> Void, onOpenWorkspace: @escaping () -> Void,
         onOpenPrompts: @escaping () -> Void = {}, onClose: @escaping () -> Void) {
        self.model = model
        self.focusRequest = focusRequest
        self.maximumBodyHeight = maximumBodyHeight
        self.onSizeChange = onSizeChange
        self.onOpenWorkspace = onOpenWorkspace
        self.onOpenPrompts = onOpenPrompts
        self.onClose = onClose
        _apps = QuickAppsState(initialValue: Self.snapshot())
    }

    private var appTerms: [Substring] { appQuery.split(whereSeparator: \.isWhitespace) }
    private var processTerms: [Substring] { processQuery.split(whereSeparator: \.isWhitespace) }

    private var matchedApps: [Entry] {
        apps.filter { app in
            appTerms.allSatisfy { term in
                app.name.localizedStandardContains(String(term))
                    || (app.application.bundleIdentifier ?? "").localizedStandardContains(String(term))
            }
        }
    }

    private var matchedProcesses: [ActivityProcess] {
        let filtered = model.quickActivityProcesses.filter { row in
            guard processKind == nil || processKind == row.kind else { return false }
            return processTerms.allSatisfy { term in
                let text = String(term)
                if let pid = Int32(term) { return row.targetPIDs.contains(pid) }
                return [row.name, row.kind.title, row.detail].contains { $0.localizedStandardContains(text) }
            }
        }
        return filtered.sorted { lhs, rhs in
            switch processSort {
            case .ram, .ports:
                if lhs.resources.memoryBytes != rhs.resources.memoryBytes {
                    return lhs.resources.memoryBytes > rhs.resources.memoryBytes
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .cpu:
                if lhs.resources.cpuPercent != rhs.resources.cpuPercent {
                    return lhs.resources.cpuPercent > rhs.resources.cpuPercent
                }
                return lhs.resources.memoryBytes > rhs.resources.memoryBytes
            case .name:
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            categoryPicker
            telemetryStrip
            HStack(spacing: 6) {
                search
                if mode == .processes {
                    processSortPicker
                    processTypePicker
                }
            }

            if mode == .apps {
                appsList
            } else {
                processesList
            }

            HStack(spacing: 6) {
                Button(action: onOpenWorkspace) {
                    HStack {
                        Text("Open PortsKiller")
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .frame(minHeight: 32)
                    .padding(.horizontal, 10)
                }
                .buttonStyle(WorkspaceButton(restingFill: true))
                .accessibilityIdentifier("quick-apps.workspace")

                if let reclaimNode = model.graphSnapshot.reclaimCandidates(limit: 1).first {
                    Button {
                        if let plan = model.graphSnapshot.cascadePlan(for: reclaimNode.pid) {
                            confirmCascadePlan = plan
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("Reclaim")
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.caution)
                        .padding(.horizontal, 9)
                        .frame(height: 32)
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true))
                    .help("Review \(reclaimNode.name) (\(formatCompactMemory(reclaimNode.rolledMemoryBytes)))")
                }

                Button(action: onOpenPrompts) {
                    Image(systemName: "repeat")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .frame(width: 34, height: 32)
                }
                .buttonStyle(WorkspaceButton(restingFill: true))
                .help("Repeat Prompts")
                .accessibilityLabel("Repeat Prompts")
                .accessibilityIdentifier("quick-apps.repeat-prompts")
            }
            .padding(.top, 2)
        }
        .padding(14)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self) { proxy in
            CGSize(width: ceil(proxy.size.width), height: ceil(proxy.size.height))
        } action: { size in
            onSizeChange(size)
        }
        .foregroundStyle(WorkspaceStyle.ink)
        .background {
            if reduceTransparency || contrast == .increased {
                WorkspaceStyle.surfaceL0
            } else {
                ZStack {
                    Rectangle().fill(.thinMaterial)
                    WorkspaceStyle.surfacePopover
                }
            }
        }
        .onAppear {
            reload()
            if mode == .processes { model.refreshQuickActivity() }
            // With Reduce Motion, AppKit may have finished before SwiftUI mounted.
            if focusRequest.request != 0 { searchFocused = true }
        }
        .onChange(of: focusRequest.request) { _ in searchFocused = true }
        .onChange(of: mode) { current in
            confirmStop = nil
            confirmCascadePlan = nil
            if current == .processes { model.refreshQuickActivity() }
        }
        .onChange(of: processQuery) { _ in
            confirmStop = nil
            confirmCascadePlan = nil
        }
        .onChange(of: processKind) { _ in
            confirmStop = nil
            confirmCascadePlan = nil
        }
        .task(id: mode) {
            guard mode == .processes else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                guard !Task.isCancelled else { return }
                model.refreshQuickActivity()
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            reload()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            reload()
        }
    }

    private var telemetryStrip: some View {
        let cpuText = model.systemResources.cpuPercent.map { String(format: "%.0f%%", $0) } ?? "--"
        let ramText = String(format: "%.0f%%", model.systemResources.memoryPercent)
        let swapUsed = model.systemResources.swap.flatMap { $0.isActive ? $0.usedBytes : nil }
        let portCount = model.graphSnapshot.allPortsCount
        return HStack(spacing: 12) {
            telemetryItem("CPU", cpuText, tint: WorkspaceStyle.cpuHeatColor(percent: model.systemResources.cpuPercent ?? 0))
            telemetryItem("RAM", ramText, tint: model.systemResources.memoryPercent >= 85 ? WorkspaceStyle.negative : (model.systemResources.memoryPercent >= 70 ? WorkspaceStyle.caution : WorkspaceStyle.inkPrimary))
            if let swapUsed {
                let ratio = model.systemResources.swap.map { $0.totalBytes > 0 ? Double($0.usedBytes) / Double($0.totalBytes) : 0 } ?? 0
                telemetryItem("Swap", formatCompactMemory(swapUsed), tint: ratio >= 0.85 ? WorkspaceStyle.negative : WorkspaceStyle.caution)
            }
            Spacer(minLength: 4)
            if portCount > 0 {
                Button {
                    model.navigate(to: .ports)
                    onOpenWorkspace()
                } label: {
                    Text(verbatim: "\(portCount) \(portCount == 1 ? "port" : "ports")")
                        .font(.system(size: 11, weight: .medium, design: .monospaced).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.portAccent)
                }
                .buttonStyle(.plain)
                .help("Open Listening Ports")
            }
        }
        .padding(.horizontal, 4)
    }

    private func telemetryItem(_ label: String, _ value: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(WorkspaceStyle.subtleInk)
            Text(verbatim: value)
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(tint)
        }
    }

    private var categoryPicker: some View {
        HStack(spacing: 8) {
            WorkspaceSegmentedControl(
                options: Mode.allCases,
                selection: $mode,
                title: \.rawValue,
                horizontalPadding: 10,
                height: 26,
                trackColor: WorkspaceStyle.surfaceRail,
                activeColor: WorkspaceStyle.selected,
                expand: true
            )
            .accessibilityIdentifier("quick-apps.category")

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(WorkspaceButton())
            .accessibilityLabel("Close quick panel")
            .accessibilityIdentifier("quick-apps.close")
            .help("Close (Esc)")
        }
    }

    private var search: some View {
        WorkspaceFilterField(
            query: mode == .apps ? $appQuery : $processQuery,
            focus: $searchFocused,
            prompt: mode == .apps ? "Filter apps" : "Filter…",
            label: mode == .apps ? "Filter running apps" : "Filter local processes by name, project, or PID",
            identifier: "quick-apps.search",
            height: 30,
            fillColor: WorkspaceStyle.surfaceInput
        )
    }

    private var processSortPicker: some View {
        Menu {
            Picker("Sort by", selection: $processSort) {
                ForEach(QuickSort.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(processSort.rawValue)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Image(systemName: processSort == .name ? "arrow.up" : "arrow.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(
                WorkspaceStyle.surfaceInput,
                in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous)
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Sort processes")
        .help("Sort by \(processSort.rawValue)")
    }

    private var processTypePicker: some View {
        Menu {
            Picker("Process type", selection: $processKind) {
                Text("All types").tag(nil as ActivityProcessKind?)
                ForEach(Self.processKinds, id: \.self) { kind in
                    Text(kind.title).tag(Optional(kind))
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(processKind?.title ?? "All")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(
                WorkspaceStyle.surfaceInput,
                in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous)
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Process type")
        .accessibilityValue(processKind?.title ?? "All types")
        .accessibilityIdentifier("quick-processes.type")
        .help(processKind.map { "Process type: \($0.title)" } ?? "Filter by process type")
    }

    @ViewBuilder private var appsList: some View {
        let entries = matchedApps
        if entries.isEmpty {
            emptyLabel(appTerms.isEmpty ? "No apps available to quit" : "No matching apps")
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        appRow(entry)
                        if index + 1 < entries.count {
                            WorkspaceSeparator().padding(.leading, 40)
                        }
                    }
                }
            }
            .frame(height: listHeight(entries))
            .id(appQuery)
        }
    }

    @ViewBuilder private var processesList: some View {
        if let message = model.quickActivityActionMessage {
            Text(verbatim: message)
                .font(.caption)
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .lineLimit(2)
                .padding(.horizontal, 4)
                .accessibilityIdentifier("quick-processes.action-status")
        }

        if let plan = confirmCascadePlan {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: "Stop \(plan.rootName) (PID \(plan.rootPID))?")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)
                Text(verbatim: "\(plan.includedProcesses.count) verified \(plan.includedProcesses.count == 1 ? "process" : "processes") · ~\(formatCompactMemory(plan.estimatedReclaimBytes)) reclaimable" + (plan.skippedProtected.isEmpty ? "" : " · \(plan.skippedProtected.count) protected kept"))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button("Cancel") { confirmCascadePlan = nil }
                    Button("Stop", role: .destructive) {
                        confirmCascadePlan = nil
                        model.executeCascadeStop(plan)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(10)
            .background(
                WorkspaceStyle.surfaceInput,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
        }

        if !model.graphSnapshot.anomalies.isEmpty && processTerms.isEmpty && processKind == nil {
            SmartSignalsStrip(anomalies: model.graphSnapshot.anomalies, compact: true) { anomaly in
                model.handleAnomaly(anomaly)
                onOpenWorkspace()
            }
        }

        if processKind != nil || model.graphSnapshot.roots.isEmpty {
            flatProcessesList
        } else {
            graphProcessesList
        }
    }

    private struct FlattenedQuickNode: Identifiable {
        var id: Int32 { node.pid }
        let node: ProcessNode
        let depth: Int
    }

    private func matchingQuickTree() -> [FlattenedQuickNode] {
        let terms = processTerms
        let roots = model.graphSnapshot.sortedRoots(by: processSort.treeOrder, ascending: processSort == .name)

        func nodeMatches(_ node: ProcessNode) -> Bool {
            guard !terms.isEmpty else { return true }
            return terms.allSatisfy { term in
                let text = String(term)
                if let num = Int(text) {
                    return node.pid == num || node.listeningPorts.contains(where: { $0.port == num })
                }
                return [node.name, node.role.title, node.workspaceName ?? "", node.framework ?? ""].contains {
                    $0.localizedStandardContains(text)
                }
            }
        }

        func subtreeMatches(_ node: ProcessNode) -> Bool {
            nodeMatches(node) || node.children.contains(where: subtreeMatches)
        }

        var output: [FlattenedQuickNode] = []
        func walk(_ node: ProcessNode, depth: Int) {
            if !terms.isEmpty && !subtreeMatches(node) { return }
            output.append(FlattenedQuickNode(node: node, depth: depth))
            let autoExpand = !terms.isEmpty && node.children.contains(where: subtreeMatches)
            if autoExpand || expandedPIDs.contains(node.pid) {
                for child in node.sortedChildren(by: processSort.treeOrder, ascending: processSort == .name) {
                    walk(child, depth: depth + 1)
                }
            }
        }
        for root in roots { walk(root, depth: 0) }
        return output
    }

    @ViewBuilder private var graphProcessesList: some View {
        let rows = matchingQuickTree()
        if rows.isEmpty {
            emptyLabel(processTerms.isEmpty ? "No local activity detected" : "No matching processes")
        } else {
            let contentHeight = rows.reduce(CGFloat(0)) { $0 + ($1.depth == 0 ? Self.rowHeight : Self.childRowHeight) }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                        quickGraphRow(item.node, depth: item.depth)
                        if index + 1 < rows.count {
                            WorkspaceSeparator().padding(.leading, item.depth == 0 ? 40 : 54)
                        }
                    }
                }
            }
            .frame(height: min(maximumBodyHeight, contentHeight))
            .id(processQuery)
        }
    }

    private func quickGraphRow(_ node: ProcessNode, depth: Int) -> some View {
        let isExpanded = expandedPIDs.contains(node.pid) || (!processTerms.isEmpty && node.hasChildren)
        let hovered = hoveredNodePID == node.pid
        let pendingAction = model.pendingLocalActions[node.pid]
        let memory = isExpanded ? node.selfMemoryBytes : node.rolledMemoryBytes
        let memoryMB = Double(memory) / 1_048_576
        let portsToShow = isExpanded
            ? node.listeningPorts.map(\.port)
            : (node.listeningPorts.map(\.port) + node.rolledPorts.filter { port in !node.listeningPorts.contains(where: { $0.port == port }) })
        let resolvedIcon = node.role == .system && (node.appBundlePath == nil || node.appBundlePath?.hasSuffix("loginwindow.app") == true)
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
                defaultSymbol: "terminal"
            )
        let indent = CGFloat(min(depth, 3)) * 16

        return HStack(spacing: 6) {
            if depth > 0 {
                Rectangle()
                    .fill(WorkspaceStyle.hairline)
                    .frame(width: 1, height: 18)
                    .padding(.leading, indent - 8)
                    .accessibilityHidden(true)
            }

            if node.hasChildren {
                Button {
                    if expandedPIDs.contains(node.pid) {
                        expandedPIDs.remove(node.pid)
                    } else {
                        expandedPIDs.insert(node.pid)
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .frame(width: 14, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "Collapse \(node.name)" : "Expand \(node.name)")
            } else {
                Color.clear.frame(width: 14, height: 20)
            }

            ProcessIconView(
                icon: resolvedIcon,
                fallbackSymbol: semantic.symbol,
                fallbackTint: semantic.tint,
                size: depth == 0 ? 22 : 18
            )

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(verbatim: node.name)
                        .font(.system(size: depth == 0 ? 12.5 : 12, weight: depth == 0 ? .semibold : .medium))
                        .foregroundStyle(WorkspaceStyle.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if node.hasChildren && !isExpanded {
                        Text(verbatim: "\(node.descendantCount)")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .padding(.horizontal, 4)
                            .frame(height: 15)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                    }
                }
                HStack(spacing: 6) {
                    Text(verbatim: "PID \(node.pid)")
                        .font(.system(size: 10.5, design: .monospaced).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                    if let firstPort = portsToShow.first {
                        PortJumpChip(port: firstPort, isOrphan: node.isOrphanListener) {
                            model.navigateToPort(firstPort)
                            onOpenWorkspace()
                        }
                    } else if let wsName = node.workspaceName {
                        Text(verbatim: wsName)
                            .font(.system(size: 10.5))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .lineLimit(1)
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if node.hasChildren {
                    if expandedPIDs.contains(node.pid) {
                        expandedPIDs.remove(node.pid)
                    } else {
                        expandedPIDs.insert(node.pid)
                    }
                } else {
                    model.navigateToProcess(pid: node.pid)
                    onOpenWorkspace()
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 4)

            Text(verbatim: formatCompactMemory(memory))
                .font(.system(size: 11.5, weight: memoryMB >= 2048 ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(WorkspaceStyle.memoryHeatColor(megabytes: memoryMB))
                .frame(width: 58, alignment: .trailing)

            if let pendingAction {
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: 24, height: 24)
                    .help(pendingAction)
            } else if node.canStop {
                Button {
                    confirmCascadePlan = model.graphSnapshot.cascadePlan(for: node.pid)
                } label: {
                    Image(systemName: "stop.circle")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(hovered ? WorkspaceStyle.negative : WorkspaceStyle.mutedInk)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButton(destructive: true, cornerRadius: 6))
                .help("Review and stop \(node.name)")
            } else {
                Image(systemName: "lock")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.disabledInk)
                    .frame(width: 24, height: 24)
                    .help(node.stopUnavailableReason ?? "Read-only process")
            }
        }
        .padding(.horizontal, 6)
        .frame(height: depth == 0 ? Self.rowHeight : Self.childRowHeight)
        .background(
            hovered ? WorkspaceStyle.rowHovered : Color.clear,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .onHover { hoveredNodePID = $0 ? node.pid : (hoveredNodePID == node.pid ? nil : hoveredNodePID) }
        .contextMenu {
            Button("Show in Tree") {
                model.navigateToProcess(pid: node.pid)
                onOpenWorkspace()
            }
            if let wsRoot = node.workspaceRoot {
                Button("Open Workspace") {
                    model.navigateToWorkspace(path: wsRoot)
                    onOpenWorkspace()
                }
            }
            if let firstPort = node.rolledPorts.first {
                Button("Show Port :\(firstPort)") {
                    model.navigateToPort(firstPort)
                    onOpenWorkspace()
                }
            }
            Button("Copy PID \(node.pid)") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(String(node.pid), forType: .string)
            }
        }
    }

    @ViewBuilder private var flatProcessesList: some View {
        let entries = matchedProcesses
        if model.activityScanCompletedAt == nil {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text("Scanning this Mac…")
            }
            .font(.callout)
            .foregroundStyle(WorkspaceStyle.mutedInk)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .padding(.horizontal, 8)
        } else if entries.isEmpty {
            emptyLabel(processTerms.isEmpty && processKind == nil ? "No local activity detected" : "No matching processes")
        } else {
            let contentHeight = Self.rowHeight * CGFloat(entries.count)
                + (entries.contains(where: isConfirming) ? Self.confirmationHeight : 0)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, row in
                        processRow(row)
                        if index + 1 < entries.count {
                            WorkspaceSeparator().padding(.leading, 40)
                        }
                    }
                }
            }
            .frame(height: min(maximumBodyHeight, contentHeight))
            .id(processQuery)
        }
    }

    private func emptyLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12.5))
            .foregroundStyle(WorkspaceStyle.mutedInk)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .padding(.horizontal, 8)
    }

    private func listHeight(_ entries: [Entry]) -> CGFloat {
        let extra = entries.reduce(0) { $0 + (warnings[$1.id] == nil ? 0 : 18) }
        return min(maximumBodyHeight, Self.rowHeight * CGFloat(entries.count) + CGFloat(extra))
    }

    private func appRow(_ entry: Entry) -> some View {
        let waiting = pending.contains(entry.id)
        let hovered = hoveredAppID == entry.id
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Group {
                    if let icon = entry.application.icon {
                        Image(nsImage: icon).resizable().scaledToFit()
                    } else {
                        WorkspaceIconSlot(symbol: "app", size: 26, iconSize: 13, cornerRadius: 7)
                    }
                }
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)

                Text(verbatim: entry.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 8)

                Button {
                    quit(entry)
                } label: {
                    HStack(spacing: 5) {
                        if waiting { ProgressView().controlSize(.mini) }
                        Text(waiting ? "Quitting" : "Quit")
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(waiting ? WorkspaceStyle.disabledInk : WorkspaceStyle.inkPrimary)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                }
                .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
                .disabled(waiting)
                .help("Ask \(entry.name) to quit normally")
                .accessibilityLabel(waiting ? "Quitting \(entry.name)" : "Quit \(entry.name)")
                .accessibilityIdentifier("quick-apps.quit.\(entry.id.pid)")
            }
            .frame(height: Self.rowHeight)

            if let warning = warnings[entry.id] {
                Text(verbatim: warning)
                    .font(.caption)
                    .foregroundStyle(WorkspaceStyle.caution)
                    .lineLimit(1)
                    .frame(height: 18, alignment: .topLeading)
                    .padding(.leading, 36)
                    .accessibilityIdentifier("quick-apps.quit-status.\(entry.id.pid)")
            }
        }
        .padding(.horizontal, 8)
        .background(
            hovered ? WorkspaceStyle.rowHovered : Color.clear,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .onHover { hoveredAppID = $0 ? entry.id : (hoveredAppID == entry.id ? nil : hoveredAppID) }
        .contextMenu {
            Button("Quit \(entry.name)") { quit(entry) }
                .disabled(waiting)
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([entry.bundleURL])
            }
        }
    }

    private func isConfirming(_ process: ActivityProcess) -> Bool {
        confirmStop?.id == process.id && confirmStop?.identity == process.identity && process.canStop
    }

    private func compactProcessName(_ name: String) -> String {
        if name == "CoreSimulator services" { return "Simulator services" }
        if name.hasPrefix("Claude Helper ("), let role = name.split(separator: "(").last {
            return "Claude " + role.trimmingCharacters(in: CharacterSet(charactersIn: ")"))
        }
        if name.hasPrefix("Antigravity Helper ("), let role = name.split(separator: "(").last {
            return "Antigravity " + role.trimmingCharacters(in: CharacterSet(charactersIn: ")"))
        }
        if name == "language_server" || name == "Antigravity Language Server" { return "Antigravity Server" }
        if name.hasPrefix("next-server") { return "Next.js server" }
        if name == "Codex (Aperitif Renderer)" { return "Codex Renderer" }
        if name.hasPrefix("com.apple.WebKit.") { return String(name.dropFirst("com.apple.".count)) }
        return name
    }

    private func processRow(_ process: ActivityProcess) -> some View {
        let pid = process.primaryPID
        let pending = pid.flatMap { model.pendingLocalActions[$0] }
        let selected = isConfirming(process)
        let hovered = hoveredProcessID == process.id
        let subtitleParts = WorkspaceStyle.cleanSegments(process.projectContext ?? process.detail)

        let resolvedIcon = ProcessIconResolver.appIcon(
            executablePath: process.executablePath,
            pid: pid,
            fallbackName: process.name
        )
        let semantic = ProcessIconResolver.semanticFallback(
            for: process.name + " " + process.command,
            defaultSymbol: processSymbol(process.kind)
        )

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                ProcessIconView(
                    icon: resolvedIcon,
                    fallbackSymbol: semantic.symbol,
                    fallbackTint: semantic.tint,
                    size: 24
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: compactProcessName(process.name))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(process.name)
                        .accessibilityLabel(process.name)

                    WorkspaceInlineMeta(
                        parts: subtitleParts,
                        spacing: 8,
                        font: .system(size: 11.5)
                    )
                    .help(process.detail)
                    .accessibilityLabel(process.detail)
                }
                .accessibilityElement(children: .combine)
                .layoutPriority(1)

                Spacer(minLength: 6)

                if process.resources.memoryBytes > 0 {
                    let heatColor = WorkspaceStyle.memoryHeatColor(megabytes: process.resources.memoryMegabytes)
                    Text(verbatim: ByteCountFormatter.string(
                        fromByteCount: Int64(clamping: process.resources.memoryBytes), countStyle: .memory
                    ))
                    .font(.system(size: 12, weight: process.resources.memoryMegabytes >= 2048 ? .semibold : .medium).monospacedDigit())
                    .foregroundStyle(heatColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(width: 68, alignment: .trailing)
                    .help("Resident memory")
                }

                if let pending {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 28, height: 28)
                        .accessibilityLabel(pending)
                        .help(pending)
                } else if process.canStop, pid != nil {
                    Button {
                        confirmStop = selected ? nil : process
                    } label: {
                        Image(systemName: "stop.circle")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(selected ? WorkspaceStyle.negative : WorkspaceStyle.mutedInk)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceButton(selected: selected, destructive: true, cornerRadius: 7))
                    .accessibilityLabel("Stop \(process.name)")
                    .accessibilityHint("Review the process before sending a stop request.")
                    .accessibilityIdentifier("quick-processes.stop.\(process.id)")
                    .help("Review and stop \(process.name)")
                } else {
                    // Observation-only processes must never appear stoppable.
                    Image(systemName: "lock")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.disabledInk)
                        .frame(width: 28, height: 28)
                        .help("Read-only system process")
                        .accessibilityLabel("Read-only")
                }
            }
            .frame(height: Self.rowHeight)

            if selected, let target = confirmStop {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Stop this process and its verified children? Unsaved work may be lost.")
                        .font(.caption)
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .lineLimit(2)
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        Button("Cancel") { confirmStop = nil }
                            .accessibilityIdentifier("quick-processes.cancel-stop")
                        Button("Stop", role: .destructive) {
                            confirmStop = nil
                            model.stop(target)
                        }
                        .accessibilityLabel("Confirm stop \(target.name)")
                        .accessibilityIdentifier("quick-processes.confirm-stop")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.leading, 38)
                .padding(.bottom, 6)
                .frame(height: Self.confirmationHeight, alignment: .topLeading)
            }
        }
        .padding(.horizontal, 8)
        .background(
            selected ? WorkspaceStyle.selected : (hovered ? WorkspaceStyle.rowHovered : Color.clear),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .onHover { hoveredProcessID = $0 ? process.id : (hoveredProcessID == process.id ? nil : hoveredProcessID) }
        .contextMenu {
            if let pid {
                Button("Copy PID \(pid)") {
                    let board = NSPasteboard.general
                    board.clearContents()
                    board.setString(String(pid), forType: .string)
                }
            }
            if process.canStop, pid != nil {
                Divider()
                Button("Stop \(compactProcessName(process.name))…", role: .destructive) {
                    confirmStop = process
                }
            }
        }
        .accessibilityIdentifier("quick-processes.row.\(process.id)")
    }

    private func processSymbol(_ kind: ActivityProcessKind) -> String {
        switch kind {
        case .simulator: "iphone"
        case .application: "macwindow"
        case .developerTool: "terminal"
        case .system: "gearshape"
        case .other: "waveform.path"
        }
    }

    private func reload() {
        apps = Self.snapshot()
        let live = Set(apps.map(\.id))
        pending.formIntersection(live)
        warnings = warnings.filter { live.contains($0.key) }
    }

    private static func snapshot() -> [Entry] {
        NSWorkspace.shared.runningApplications.compactMap { entry(for: $0) }.sorted { left, right in
            let order = left.name.localizedStandardCompare(right.name)
            return order == .orderedSame ? left.id.pid < right.id.pid : order == .orderedAscending
        }
    }

    private static func entry(for application: NSRunningApplication) -> Entry? {
        guard !application.isTerminated, application.activationPolicy == .regular,
              application.processIdentifier > 1, application.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let bundleURL = application.bundleURL, bundleURL.pathExtension.lowercased() == "app",
              !bundleURL.path.hasPrefix(coreServicesPath),
              Bundle.main.bundleIdentifier.map({ application.bundleIdentifier != $0 }) != false,
              !protectedBundleIdentifiers.contains(application.bundleIdentifier?.lowercased() ?? "")
        else { return nil }

        let name = application.localizedName
            ?? bundleURL.deletingPathExtension().lastPathComponent
        return Entry(id: .init(pid: application.processIdentifier, start: application.launchDate),
                     name: name, bundleURL: bundleURL, application: application)
    }

    private func quit(_ entry: Entry) {
        let id = entry.id
        guard !pending.contains(id) else { return }
        warnings.removeValue(forKey: id)

        guard let current = NSRunningApplication(processIdentifier: id.pid),
              let observed = Self.entry(for: current),
              observed.id == id, observed.bundleURL == entry.bundleURL,
              id.start != nil || current === entry.application
        else {
            reload()
            return
        }

        guard current.terminate() else {
            if current.isTerminated { reload() }
            else { warnings[id] = "Couldn’t request quit." }
            return
        }

        pending.insert(id)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard pending.contains(id) else { return }
            reload()
            if pending.remove(id) != nil {
                warnings[id] = "Still open. Check for a save prompt."
            }
        }
    }
}
