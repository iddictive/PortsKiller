import SwiftUI

private typealias GraphState<Value> = SwiftUI.State<Value>

/// A task-first provenance projection, driven by the very same read-only
/// refresh as Runtimes. A connector's MCP calls are deliberately a separate
/// lane: matching its Board assignment does not prove a call belongs to that
/// task, or to any specific provider session.
struct OWNExecutionGraphView: View {
    @ObservedObject var model: OWNRuntimeRegistryModel
    let currentIdentity: OWNTaskBoardIdentity?
    let currentBoardRevision: Int?
    var onSelectTask: (String) -> Void
    @GraphState private var selectedTaskID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch model.state {
            case .loading:
                loading("Checking execution evidence")
            case .unavailable:
                DSEmptyState( "Execution evidence unavailable",
                             detail: "No verified current Board or runtime source.",
                             symbol: "exclamationmark.circle", layout: .inline)
            case .ready:
                if let graph = model.executionGraph, let revision = graph.boardRevision,
                   let currentBoardRevision {
                    if revision == currentBoardRevision, let currentIdentity,
                       model.sourceIdentity == currentIdentity { graphContent(graph) }
                    else { loading("Board changed; updating execution evidence") }
                } else {
                    DSEmptyState( "Board evidence unavailable",
                                 detail: "No current verified task revision.",
                                 symbol: "exclamationmark.circle", layout: .inline)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("own.execution-graph")
    }

    private func loading(_ title: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(title).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.mutedInk)
        }
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
    }

    private func graphContent(_ graph: OWNExecutionGraphSnapshot) -> some View {
        let nodes = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.id, $0) })
        let outgoing = Dictionary(grouping: graph.edges, by: \.fromID)
        let incoming = Dictionary(grouping: graph.edges, by: \.toID)
        let tasks = graph.nodes.filter { $0.kind == .task }.sorted(by: taskOrder)
        let task = tasks.first(where: { $0.id == selectedTaskID }) ?? tasks.first
        let requests = graph.nodes.filter { $0.kind == .request }.sorted(by: requestOrder)
        let taskLinks: [OWNExecutionEdge] = task.flatMap { outgoing[$0.id] } ?? []
        let runtimeLinks: [OWNExecutionEdge] = taskLinks.filter { nodes[$0.toID]?.kind == .runtime }
        let evidenceEdges = taskLinks.filter { $0.kind == .producedEvidence }
        let evidenceNodes: [OWNExecutionNode] = evidenceEdges.compactMap { nodes[$0.toID] }
        let evidence = evidenceNodes.filter { $0.kind == .evidence }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Board r\(graph.boardRevision ?? 0)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                Text("\(graph.runtimeCount) runtimes")
                    .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
                Spacer(minLength: 4)
                Text(graph.generatedAt, format: .dateTime.hour().minute().second())
                    .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WorkspaceStyle.subtleInk)
            }
            if graph.truncated {
                Text("Bounded snapshot; additional records not displayed.")
                    .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.caution)
            }
            if let task {
                taskPicker(tasks, selected: task)
                taskNode(task)
                if runtimeLinks.isEmpty {
                    Label("No verified task-to-runtime link", systemImage: "link.badge.plus")
                        .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
                        .padding(.leading, 8)
                } else {
                    taskRelationships(runtimeLinks, nodes: nodes, incoming: incoming)
                }
                if !evidence.isEmpty { taskEvidence(evidence) }
            } else {
                DSEmptyState( "No Board tasks", detail: "There are no verified tasks in this snapshot.",
                             symbol: "checklist", layout: .inline)
            }
            WorkspaceSeparator().padding(.vertical, 2)
            requestLane(requests, graph: graph, nodes: nodes, incoming: incoming)
        }
    }

    private func taskPicker(_ tasks: [OWNExecutionNode], selected: OWNExecutionNode) -> some View {
        HStack(spacing: 6) {
            Text("Task relationships")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(WorkspaceStyle.inkPrimary)
            Spacer(minLength: 4)
            if tasks.count > 1 {
                Menu {
                    ForEach(tasks) { task in
                        Button { selectedTaskID = task.id } label: {
                            if task.id == selected.id { Label(task.label, systemImage: "checkmark") }
                            else { Text(verbatim: task.label) }
                        }
                    }
                } label: {
                    Label("Choose task", systemImage: "chevron.up.chevron.down")
                        .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.inkPrimary)
                }
                .accessibilityIdentifier("own.execution-graph.select-task")
            }
        }
    }

    private func taskNode(_ task: OWNExecutionNode) -> some View {
        HStack(alignment: .top, spacing: 8) {
            WorkspaceIconSlot(symbol: "checklist", size: 28, iconSize: 15)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: task.label).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text(status(task)).foregroundStyle(statusTint(task))
                    if let revision = task.taskRevision {
                        Text("r\(revision)").font(.system(size: 11, design: .monospaced)).foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                    if let actor = task.actorAlias {
                        Text(actor == "owner" ? "Owner" : "Client \(String(actor.prefix(8)))")
                            .foregroundStyle(WorkspaceStyle.mutedInk).lineLimit(1)
                    }
                }.font(.system(size: 11))
            }
            Spacer(minLength: 4)
            if let id = task.taskID {
                Button { onSelectTask(id) } label: {
                    Label("Open", systemImage: "arrow.up.right").font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 7).frame(height: 25)
                }
                .buttonStyle(WorkspaceButton(restingFill: true))
                .accessibilityIdentifier("own.execution-graph.open-task")
            }
        }
        .padding(9)
        .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous))
        .accessibilityIdentifier("own.execution-graph.task-node")
    }

    private func taskRelationships(_ links: [OWNExecutionEdge], nodes: [String: OWNExecutionNode],
                                   incoming: [String: [OWNExecutionEdge]]) -> some View {
        // Assignment and claim may point to the same connector. Show the
        // strongest verified relationship once, rather than duplicating it.
        let byRuntime = Dictionary(grouping: links, by: \.toID)
        let ids = byRuntime.keys.sorted()
        return VStack(alignment: .leading, spacing: 3) {
            ForEach(ids, id: \.self) { id in
                if let node = nodes[id], let edge = byRuntime[id]?.sorted(by: { relationRank($0.kind) < relationRank($1.kind) }).first {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "arrow.turn.down.right").font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.subtleInk).frame(width: 26, height: 30)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(relation(edge.kind)).font(.system(size: 10.5, weight: .medium)).foregroundStyle(WorkspaceStyle.mutedInk)
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(runtimeLabel(node)).font(.system(size: 12, weight: .medium)).foregroundStyle(WorkspaceStyle.inkPrimary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 4)
                                Text(status(node)).font(.system(size: 11)).foregroundStyle(statusTint(node))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if let branch = node.branch {
                                Label(branch, systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(WorkspaceStyle.mutedInk).lineLimit(1)
                            }
                            if let parent = (incoming[node.id] ?? []).first(where: { $0.kind == .parentRuntime }),
                               let parentNode = nodes[parent.fromID] {
                                Text("Parent: \(runtimeLabel(parentNode))").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk).lineLimit(1)
                            }
                        }
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous))
                    }
                    .accessibilityIdentifier("own.execution-graph.runtime-edge")
                }
            }
        }
        .padding(.leading, 6)
    }

    private func taskEvidence(_ evidence: [OWNExecutionNode]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Board evidence").font(.system(size: 11, weight: .semibold)).foregroundStyle(WorkspaceStyle.mutedInk)
            ForEach(evidence.sorted { $0.id < $1.id }) { node in
                HStack(spacing: 7) {
                    WorkspaceIconSlot(symbol: node.evidenceKind == .activeLease ? "clock" : "checkmark.seal", size: 21, iconSize: 11)
                    Text(node.evidenceKind == .handoffRecorded ? "Handoff recorded" : node.label)
                        .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.inkPrimary).lineLimit(1)
                    Spacer(minLength: 4)
                    if let lease = node.leaseUntil {
                        Text("Until \(lease, format: .dateTime.hour().minute().second())")
                            .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WorkspaceStyle.subtleInk)
                    } else if let at = node.observedAt {
                        Text(at, format: .dateTime.hour().minute().second())
                            .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                }
                .accessibilityIdentifier("own.execution-graph.task-evidence")
            }
        }
        .padding(.leading, 8)
    }

    private func requestLane(_ requests: [OWNExecutionNode], graph: OWNExecutionGraphSnapshot,
                             nodes: [String: OWNExecutionNode], incoming: [String: [OWNExecutionEdge]]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text("MCP request evidence").font(.system(size: 12, weight: .semibold)).foregroundStyle(WorkspaceStyle.inkPrimary)
                Spacer(minLength: 4)
                if graph.bridgeCurrent {
                    Text("\(graph.activeRequestCount) in flight").font(.system(size: 11)).foregroundStyle(graph.activeRequestCount > 0 ? WorkspaceStyle.accentBlue : WorkspaceStyle.mutedInk)
                } else {
                    Text("Current telemetry unavailable").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.caution)
                }
            }
            Text("Client-level observations, not task or session attribution.")
                .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
            if requests.isEmpty {
                Text(graph.bridgeCurrent ? "No requests in this snapshot." : "No retained request evidence.")
                    .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.subtleInk).padding(.vertical, 4)
            } else {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(requests) { request in
                        let connectorEdge = (incoming[request.id] ?? []).first { $0.kind == .observedRequest }
                        let connector = connectorEdge.flatMap { nodes[$0.fromID] }
                        requestRow(request, connector: connector)
                    }
                }
            }
        }
    }

    private func requestRow(_ request: OWNExecutionNode, connector: OWNExecutionNode?) -> some View {
        HStack(alignment: .top, spacing: 8) {
            WorkspaceIconSlot(symbol: "network", size: 25, iconSize: 13)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(connector.map(runtimeLabel) ?? unlinkedClient(request))
                        .font(.system(size: 10.5)).foregroundStyle(WorkspaceStyle.mutedInk).lineLimit(1)
                    Image(systemName: "arrow.right").font(.system(size: 9)).foregroundStyle(WorkspaceStyle.subtleInk).accessibilityHidden(true)
                    Text(verbatim: request.label).font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.inkPrimary).lineLimit(1)
                }
                if let at = request.observedAt {
                    Text(at, format: .dateTime.hour().minute().second())
                        .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WorkspaceStyle.subtleInk)
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 4) {
                Text(status(request)).font(.system(size: 11, weight: .medium)).foregroundStyle(statusTint(request))
                if let duration = request.durationMS, duration.isFinite, duration >= 0 {
                    Text("\(duration, format: .number.precision(.fractionLength(0))) ms")
                        .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WorkspaceStyle.subtleInk)
                }
            }
        }
        .padding(.vertical, 4).padding(.horizontal, 5)
        .accessibilityIdentifier("own.execution-graph.mcp-request")
    }

    private func runtimeLabel(_ node: OWNExecutionNode) -> String {
        guard let provider = node.provider else { return node.label }
        return node.label.replacingOccurrences(of: provider.rawValue, with: OWNRuntimeRegistryView.providerTitle(provider), options: [.anchored])
    }

    private func unlinkedClient(_ node: OWNExecutionNode) -> String {
        node.actorAlias.map { "Unlinked client \(String($0.prefix(8)))" } ?? "Unlinked client"
    }

    private func taskOrder(_ a: OWNExecutionNode, _ b: OWNExecutionNode) -> Bool {
        func rank(_ state: OWNExecutionStatus) -> Int {
            switch state { case .claimed: 0; case .review: 1; case .todo: 2; case .blocked: 3; case .done: 5; default: 4 }
        }
        if rank(a.status) != rank(b.status) { return rank(a.status) < rank(b.status) }
        if a.observedAt != b.observedAt { return (a.observedAt ?? .distantPast) > (b.observedAt ?? .distantPast) }
        return a.id < b.id
    }

    private func requestOrder(_ a: OWNExecutionNode, _ b: OWNExecutionNode) -> Bool {
        if a.isLive != b.isLive { return a.isLive }
        if a.observedAt != b.observedAt { return (a.observedAt ?? .distantPast) > (b.observedAt ?? .distantPast) }
        return a.id < b.id
    }

    private func relationRank(_ kind: OWNExecutionEdgeKind) -> Int {
        switch kind { case .boundSession: 0; case .claimedBy: 1; case .assignedTo: 2; case .completedBy: 3; default: 4 }
    }

    private func relation(_ kind: OWNExecutionEdgeKind) -> String {
        switch kind {
        case .assignedTo: return "Assigned participant"
        case .claimedBy: return "Claimed participant"
        case .boundSession: return "Exact session binding"
        case .completedBy: return "Completed by participant"
        case .parentRuntime: return "Parent runtime"
        case .observedRequest: return "Observed request"
        case .producedEvidence: return "Recorded evidence"
        }
    }

    private func status(_ node: OWNExecutionNode) -> String {
        let connector = node.provenance == .ownerRegisteredConnector || node.provenance == .unclassifiedConnector
        switch node.status {
        case .todo: return node.actorAlias == nil ? "Available" : "Assigned"
        case .review: return "Review"
        case .claimed: return "Claimed"
        case .blocked: return "Blocked"
        case .done: return "Done"
        case .processPresent: return "Process present"
        case .requestObserved: return node.kind == .request ? "In flight" : "Request observed"
        case .active: return connector ? "Session unknown" : "Active session"
        case .idle: return connector ? "No request observed" : "Idle session"
        case .paused: return connector ? "Session unknown" : "Paused session"
        case .succeeded: return "Succeeded"
        case .failed: return "Failed"
        case .unknown: return connector ? "Session unknown" : "Unknown"
        }
    }

    private func statusTint(_ node: OWNExecutionNode) -> Color {
        if node.isLive { return WorkspaceStyle.accentBlue }
        switch node.status {
        case .done, .succeeded: return WorkspaceStyle.positive
        case .blocked, .review, .failed: return WorkspaceStyle.caution
        default: return WorkspaceStyle.mutedInk
        }
    }
}
