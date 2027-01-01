import Combine
import SwiftUI

private typealias RegistryState<Value> = SwiftUI.State<Value>

/// Presentation-only owner. The existing app refresh coordinator supplies
/// process/session/repository observations. This view/model has no timer, shell,
/// process scan, Git reads, provider calls, or side effects on a Board task.
@MainActor
final class OWNRuntimeRegistryModel: ObservableObject {
    enum State: Equatable {
        case loading
        case ready(Date)
        case unavailable
    }

    @Published private(set) var state: State = .loading
    @Published private(set) var records: [OWNAgentRuntimeRecord] = []
    @Published private(set) var executionGraph: OWNExecutionGraphSnapshot?
    @Published private(set) var sourceIdentity: OWNTaskBoardIdentity?

    func replace(
        deviceID: UUID,
        boardIdentity: OWNTaskBoardIdentity? = nil,
        processes: [OWNRuntimeProcessObservation],
        workspaces: [OWNRuntimeRegisteredWorkspace] = [],
        adapterSessions: [OWNRuntimeAdapterSession] = [],
        hostedBindings: [OWNRuntimeHostedBinding] = [],
        bridgeActivity: MCPActivityDocument? = nil,
        verifiedBridgeRunning: Bool = false,
        board: OWNTaskBoardDocument? = nil,
        boardVerifiedCurrent: Bool = false,
        observedAt: Date
    ) {
        let next = OWNAgentRuntimeRegistry.project(
            deviceID: deviceID, processes: processes, workspaces: workspaces,
            adapterSessions: adapterSessions, hostedBindings: hostedBindings,
            bridgeActivity: bridgeActivity, verifiedBridgeRunning: verifiedBridgeRunning,
            board: board, boardVerifiedCurrent: boardVerifiedCurrent, now: observedAt
        )
        if next != records { records = next }
        let graph = OWNExecutionGraph.project(board: board, boardVerifiedCurrent: boardVerifiedCurrent,
            runtimes: next, bridgeActivity: bridgeActivity, verifiedBridgeRunning: verifiedBridgeRunning,
            now: observedAt)
        if graph != executionGraph { executionGraph = graph }
        sourceIdentity = boardIdentity?.deviceID == deviceID ? boardIdentity : nil
        if state != .ready(observedAt) { state = .ready(observedAt) }
    }

    func beginLoading() {
        records = []
        executionGraph = nil
        sourceIdentity = nil
        state = .loading
    }

    /// Do not present the previous process/connector snapshot as current when
    /// the source fails. The app's existing refresh owner may try again.
    func markUnavailable() {
        records = []
        executionGraph = nil
        sourceIdentity = nil
        state = .unavailable
    }
}

/// Flat read-only rows for the Agents workspace or a Board inspector. One
/// outer scroll owner is expected. Exact task links navigate, not mutate.
struct OWNRuntimeRegistryView: View {
    @ObservedObject var model: OWNRuntimeRegistryModel
    var onSelectTask: ((OWNRuntimeTaskReference) -> Void)? = nil
    @RegistryState private var expandedID: String?

    private enum Section: String, CaseIterable {
        case sessions = "Provider sessions"
        case processes = "Local runtimes"
        case connectors = "Connectors and hosted agents"

        func contains(_ record: OWNAgentRuntimeRecord) -> Bool {
            switch self {
            case .sessions: return record.provenance == .adapterSession
            case .processes: return record.provenance == .localExecutable || record.provenance == .registeredExecutable
            case .connectors: return record.provenance == .ownerRegisteredConnector || record.provenance == .unclassifiedConnector
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch model.state {
            case .loading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking runtime sources")
                        .font(.system(size: 12))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
                .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            case .unavailable:
                empty(
                    "Runtime sources unavailable",
                    detail: "No current process or provider evidence. Refresh the existing workspace to check again.",
                    symbol: "exclamationmark.circle"
                )
            case .ready(let snapshotAt):
                if model.records.isEmpty {
                    empty("No observed runtimes", detail: "No verified local processes or registered connector evidence in this snapshot.",
                          symbol: "terminal")
                } else {
                    ForEach(Section.allCases, id: \.self) { section in
                        let rows = model.records.filter(section.contains).sorted(by: rowOrder)
                        if !rows.isEmpty {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(section.rawValue)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(WorkspaceStyle.mutedInk)
                                VStack(spacing: 2) {
                                    ForEach(rows) { record in
                                        runtimeRow(record)
                                    }
                                }
                            }
                        }
                    }
                    Text("Snapshot: \(snapshotAt, format: .dateTime.hour().minute().second())")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("own.runtime-registry")
    }

    private func rowOrder(_ left: OWNAgentRuntimeRecord, _ right: OWNAgentRuntimeRecord) -> Bool {
        // Adapter active state and actual MCP request count are separate signals.
        func rank(_ row: OWNAgentRuntimeRecord) -> Int {
            if row.state == .blocked || row.quota == .exhausted { return 0 }
            if row.provenance == .adapterSession, row.state == .active { return 1 }
            if row.activeMCPRequests.map({ $0 > 0 }) == true { return 2 }
            if row.state == .processPresent { return 3 }
            return 4
        }
        if rank(left) != rank(right) { return rank(left) < rank(right) }
        let a = providerTitle(left.provider)
        let b = providerTitle(right.provider)
        if a != b { return a.localizedStandardCompare(b) == .orderedAscending }
        return left.id < right.id
    }

    private func runtimeRow(_ record: OWNAgentRuntimeRecord) -> some View {
        let expanded = expandedID == record.id
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: symbol(record))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .frame(width: 25, height: 28)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(providerTitle(record.provider))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.ink)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(statusText(record))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(statusColor(record))
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(identityText(record))
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .lineLimit(2)
                    if let workspace = record.workspace {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Label(workspace.root.lastPathComponent, systemImage: "folder")
                                .lineLimit(1)
                            if let branch = workspace.branch {
                                Label(branch, systemImage: "arrow.triangle.branch")
                                    .lineLimit(1)
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                            } else {
                                Text("Branch unavailable")
                                    .foregroundStyle(WorkspaceStyle.subtleInk)
                                    .lineLimit(1)
                            }
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                    }
                    ForEach(exactTasks(record), id: \.taskID) { task in
                        taskLink(task)
                    }
                }
                Spacer(minLength: 0)
                Button {
                    expandedID = expanded ? nil : record.id
                } label: {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                        .frame(width: 25, height: 25)
                }
                .buttonStyle(WorkspaceButton(selected: expanded))
                .help(expanded ? "Hide runtime evidence" : "Show runtime evidence")
                .accessibilityLabel(expanded ? "Hide runtime evidence" : "Show runtime evidence")
            }

            if expanded {
                details(record)
                    .padding(.leading, 34)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(expanded ? WorkspaceStyle.surfaceL2 : .clear,
                    in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous))
        .accessibilityIdentifier("own.runtime-row")
    }

    private func details(_ record: OWNAgentRuntimeRecord) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            evidenceLine("Source", provenanceTitle(record.provenance))
            if let process = record.process {
                let identity = process.identity
                let start = Date(timeIntervalSince1970: Double(identity.startTimeSeconds)
                                 + Double(identity.startTimeMicroseconds) / 1_000_000)
                HStack(spacing: 6) {
                    Text("Process start").foregroundStyle(WorkspaceStyle.subtleInk)
                    Text(start, format: .dateTime.year().month(.abbreviated).day().hour().minute().second())
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                }
                .font(.system(size: 11, design: .monospaced))
            }
            if let parentID = record.parentRuntimeID,
               let parent = model.records.first(where: { $0.id == parentID }) {
                evidenceLine("Parent", parent.sessionID.map { "Session " + abbreviated($0) }
                             ?? parent.process.map { "PID \($0.pid)" } ?? providerTitle(parent.provider))
            }
            if let observedAt = record.lastObservedAt {
                HStack(spacing: 6) {
                    Text("Observed").foregroundStyle(WorkspaceStyle.subtleInk)
                    Text(observedAt, format: .dateTime.hour().minute().second())
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                }
                .font(.system(size: 11))
            } else {
                evidenceLine("Observed", "No request or session evidence")
            }

            if record.provenance == .adapterSession {
                evidenceLine("Quota", quotaTitle(record.quota), caution: record.quota == .exhausted)
            } else if record.provenance == .ownerRegisteredConnector || record.provenance == .unclassifiedConnector {
                evidenceLine("Session", "Unknown")
                if record.activeMCPRequests == nil { evidenceLine("Requests", "Current telemetry unavailable") }
            } else {
                evidenceLine("Session", "Not observed")
            }

            if let workspace = record.workspace, let stamp = workspace.metadataObservedAt {
                HStack(spacing: 6) {
                    Text("Repository snapshot").foregroundStyle(WorkspaceStyle.subtleInk)
                    Text(stamp, format: .dateTime.month(.abbreviated).day().hour().minute())
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                }
                .font(.system(size: 11))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func evidenceLine(_ label: String, _ value: String, caution: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label).foregroundStyle(WorkspaceStyle.subtleInk)
            Text(value).foregroundStyle(caution ? WorkspaceStyle.caution : WorkspaceStyle.inkPrimary)
                .lineLimit(2)
        }
        .font(.system(size: 11))
    }

    private func exactTasks(_ record: OWNAgentRuntimeRecord) -> [OWNRuntimeTaskReference] {
        // An assignment to an OAuth participant is not proof that a particular
        // session is handling it. Only explicit current adapter/Board binding.
        record.tasks.filter { $0.relation == .exactSessionBinding }
    }

    @ViewBuilder
    private func taskLink(_ task: OWNRuntimeTaskReference) -> some View {
        let label = "Task \(abbreviated(task.taskID)) · r\(task.revision)"
        if let onSelectTask {
            Button {
                onSelectTask(task)
            } label: {
                Label(label, systemImage: "checklist")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .padding(.vertical, 3)
                    .padding(.horizontal, 5)
            }
            .buttonStyle(WorkspaceButton(restingFill: true))
            .help("Open the exact linked Board task")
        } else {
            Label(label, systemImage: "checklist")
                .font(.system(size: 11))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
        }
    }

    private func empty(_ title: String, detail: String, symbol: String) -> some View {
        DSEmptyState(title, detail: detail, symbol: symbol, layout: .inline)
            .frame(minHeight: 64)
    }

    private func abbreviated(_ value: String) -> String {
        value.count <= 8 ? value : String(value.prefix(8)) + "…"
    }

    private func identityText(_ record: OWNAgentRuntimeRecord) -> String {
        if let session = record.sessionID, let process = record.process {
            return "Session \(abbreviated(session)) · PID \(process.pid)"
        }
        if let process = record.process {
            return "PID \(process.pid) · \(provenanceTitle(record.provenance))"
        }
        if let actor = record.actorAlias {
            return "\(provenanceTitle(record.provenance)) · Client \(abbreviated(actor))"
        }
        return provenanceTitle(record.provenance)
    }

    private func statusText(_ record: OWNAgentRuntimeRecord) -> String {
        if record.provenance == .ownerRegisteredConnector || record.provenance == .unclassifiedConnector {
            if let count = record.activeMCPRequests, count > 0 {
                return "\(count) MCP request\(count == 1 ? "" : "s") in flight"
            }
            return record.state == .requestObserved ? "Request observed" : "Session unknown"
        }
        switch record.state {
        case .processPresent: return "Process present"
        case .requestObserved: return "Request observed"
        case .active: return "Active session"
        case .idle: return "Idle session"
        case .paused: return "Paused session"
        case .blocked: return "Blocked session"
        case .done: return "Completed session"
        case .unknown: return "State unknown"
        }
    }

    private func statusColor(_ record: OWNAgentRuntimeRecord) -> Color {
        if record.provenance == .adapterSession {
            if record.state == .active { return WorkspaceStyle.positive }
            if record.state == .blocked || record.quota == .exhausted { return WorkspaceStyle.caution }
        }
        if record.activeMCPRequests.map({ $0 > 0 }) == true { return WorkspaceStyle.accentBlue }
        return WorkspaceStyle.mutedInk
    }

    private func quotaTitle(_ quota: OWNRuntimeQuota) -> String {
        switch quota {
        case .available: "Available"
        case .exhausted: "Exhausted"
        case .unknown: "Unknown"
        }
    }

    private func provenanceTitle(_ provenance: OWNRuntimeProvenance) -> String {
        switch provenance {
        case .localExecutable: "Recognized executable"
        case .registeredExecutable: "Owner-registered executable"
        case .adapterSession: "Provider adapter"
        case .ownerRegisteredConnector: "Owner-linked profile"
        case .unclassifiedConnector: "Authenticated MCP client"
        }
    }

    private func providerTitle(_ provider: OWNRuntimeProvider) -> String { Self.providerTitle(provider) }

    static func providerTitle(_ provider: OWNRuntimeProvider) -> String {
        switch provider {
        case .codexCLI: "Codex CLI"
        case .antigravityCLI: "Antigravity CLI"
        case .antigravityACP: "Antigravity ACP"
        case .antigravityDesktop: "Antigravity Desktop"
        case .antigravityLanguageServer: "Antigravity language server"
        case .claudeCLI: "Claude Code"
        case .claudeDesktop: "Claude Desktop"
        case .hostedGeminiAgent: "Gemini Agent"
        case .hostedDot: "Dot"
        case .unknownMCPClient: "Custom MCP client"
        }
    }

    private func symbol(_ record: OWNAgentRuntimeRecord) -> String {
        switch record.provenance {
        case .adapterSession: return "terminal"
        case .localExecutable, .registeredExecutable:
            if record.provider == .antigravityDesktop || record.provider == .claudeDesktop { return "macwindow" }
            if record.provider == .antigravityLanguageServer { return "cpu" }
            return "terminal"
        case .ownerRegisteredConnector, .unclassifiedConnector: return "network"
        }
    }
}
