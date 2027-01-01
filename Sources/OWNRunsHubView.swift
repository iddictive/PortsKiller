import AppKit
import SwiftUI

private typealias RunsHubState<Value> = SwiftUI.State<Value>

/// Primary Sessions & Live Runs Mission Control (`⌘2`):
/// Live multi-provider execution + discovered Codex (`~/.codex/sessions`) & Antigravity (`agy conversations`)
/// sessions with 1-click `Promote → Task` and `Open Cockpit`.
struct OWNRunsHubView: View {
    @ObservedObject var boardModel: OWNTaskBoardModel
    @ObservedObject var orchestrator: OWNOrchestrator
    @ObservedObject var runtimeRegistry: OWNRuntimeRegistryModel
    @ObservedObject var sessionDiscovery: OWNSessionDiscoveryModel = .shared
    @ObservedObject private var localizer = OWNLocalizer.shared
    let serviceRunning: Bool
    let onSelectTask: (String) -> Void
    var onOpenFederation: (() -> Void)? = nil

    @RunsHubState private var showObservedRuntimes = false
    @RunsHubState private var promotingSessionID: String?
    @RunsHubState private var providerFilter: SessionFilter = .all

    private enum SessionFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case codex = "Codex"
        case antigravity = "Antigravity"
        var id: Self { self }
    }

    private var filteredExternalSessions: [OWNExternalSession] {
        switch providerFilter {
        case .all: sessionDiscovery.sessions
        case .codex: sessionDiscovery.sessions.filter { $0.provider == .codex }
        case .antigravity: sessionDiscovery.sessions.filter { $0.provider == .antigravity }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            providersStrip
            activeRunsSection
            externalSessionsSection
            recentRunsSection

            DisclosureGroup(L("Observed local processes & execution graph"), isExpanded: $showObservedRuntimes) {
                OWNRuntimeRegistryView(model: runtimeRegistry) { ref in
                    onSelectTask(ref.taskID)
                }
                .padding(.top, 8)
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(WorkspaceStyle.inkPrimary)
            .padding(12)
            .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task {
            await orchestrator.refreshAvailability()
            await sessionDiscovery.scan()
        }
        .accessibilityIdentifier("own-runs-hub")
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Sessions & Runs"))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)
                Text(L("Live Codex and Antigravity execution, external chats, and Autopilot controls."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            }
            Spacer()
            HStack(spacing: 10) {
                Toggle(L("Auto-Verify"), isOn: $orchestrator.autoVerifyEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 11.5, weight: .medium))
                Stepper("\(L("Slots")): \(orchestrator.maxConcurrency)", value: $orchestrator.maxConcurrency, in: 1...4)
                    .font(.system(size: 11.5).monospacedDigit())
                    .fixedSize()
                Toggle(L("Autopilot"), isOn: $orchestrator.autopilotEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 11.5, weight: .semibold))
            }
        }
    }

    private var providersStrip: some View {
        HStack(spacing: 10) {
            ForEach(OWNLocalProvider.allCases) { provider in
                let info = orchestrator.availability.first(where: { $0.provider == provider })
                let activeCount = orchestrator.activeRuns.values.filter { $0.provider == provider }.count
                HStack(spacing: 10) {
                    WorkspaceIconSlot(
                        symbol: provider.symbol,
                        size: 32,
                        iconSize: 14,
                        tint: (info?.isAvailable == true) ? WorkspaceStyle.accentBlue : WorkspaceStyle.mutedInk
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(provider.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(WorkspaceStyle.ink)
                            Text(info?.isAvailable == true ? (activeCount > 0 ? LF("%lld running", Int64(activeCount)) : L("Ready")) : L("Not installed"))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(info?.isAvailable == true ? (activeCount > 0 ? WorkspaceStyle.accentBlue : WorkspaceStyle.positive) : WorkspaceStyle.subtleInk)
                        }
                        Text(verbatim: info?.version ?? L("Install CLI to enable local dispatch"))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous)
                        .strokeBorder(WorkspaceStyle.hairline, lineWidth: 0.5)
                )
            }
        }
    }

    private var activeRunsSection: some View {
        let runs = orchestrator.activeRuns.values.sorted { $0.startedAt > $1.startedAt }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Active Runs")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Text("\(runs.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.subtleInk)
            }
            if runs.isEmpty {
                DSEmptyState(
                    "No active local runs",
                    detail: "Press Play on any Kanban card, steer a task from its Cockpit, or enable Autopilot.",
                    symbol: "bolt.circle",
                    layout: .inline
                )
            } else {
                ForEach(runs) { run in
                    HStack(alignment: .top, spacing: 10) {
                        ProgressView().controlSize(.small).padding(.top, 2)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(verbatim: run.taskTitle)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(WorkspaceStyle.ink)
                                Text("\(run.provider.title) (\(run.phaseLabel))")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(WorkspaceStyle.accentBlue)
                                Text(run.isolationMode.label)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(WorkspaceStyle.mutedInk)
                            }
                            Text(verbatim: run.latestStep)
                                .font(.system(size: 11.5))
                                .foregroundStyle(WorkspaceStyle.inkPrimary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 8)
                        Text(run.startedAt, style: .relative)
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                        Button("Cockpit") { onSelectTask(run.taskID) }
                            .buttonStyle(WorkspaceButton(restingFill: true))
                        Button("Stop") { orchestrator.cancelRun(taskID: run.taskID) }
                            .buttonStyle(WorkspaceButton(restingFill: true, destructive: true))
                    }
                    .padding(11)
                    .background(WorkspaceStyle.accentBlue.opacity(0.10), in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
                }
            }
        }
    }

    private var externalSessionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Discovered Chats on this Mac")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Text("\(filteredExternalSessions.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                Spacer()
                WorkspaceSegmentedControl(
                    options: SessionFilter.allCases,
                    selection: $providerFilter,
                    title: \.rawValue,
                    horizontalPadding: 9,
                    height: 24,
                    trackColor: WorkspaceStyle.surfaceRail,
                    activeColor: WorkspaceStyle.selected
                )
                .fixedSize()
                Button {
                    Task { await sessionDiscovery.scan() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(WorkspaceButton(restingFill: true))
                .disabled(sessionDiscovery.isScanning)
            }

            if sessionDiscovery.isScanning && sessionDiscovery.sessions.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Scanning Codex & Antigravity sessions…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
            } else if filteredExternalSessions.isEmpty {
                Text("No local Codex or Antigravity conversations detected yet.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            } else {
                VStack(spacing: 6) {
                    ForEach(filteredExternalSessions.prefix(16)) { session in
                        let linkedID = sessionDiscovery.linkedTaskID(for: session, in: boardModel.board)
                        let busy = promotingSessionID == session.id
                        HStack(spacing: 10) {
                            Text(session.provider.shortBadge)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(session.provider == .codex ? WorkspaceStyle.accentBlue : WorkspaceStyle.accentViolet)
                                .frame(width: 34, height: 24)
                                .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 5, style: .continuous))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: session.title)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(WorkspaceStyle.ink)
                                    .lineLimit(1)
                                HStack(spacing: 8) {
                                    if let proj = session.projectName {
                                        Label(proj, systemImage: "folder")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(WorkspaceStyle.mutedInk)
                                    }
                                    Text(session.updatedAt, style: .relative)
                                        .font(.system(size: 10.5).monospacedDigit())
                                        .foregroundStyle(WorkspaceStyle.subtleInk)
                                    if let sz = session.sizeLabel {
                                        Text(sz)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(WorkspaceStyle.subtleInk)
                                    }
                                }
                            }
                            Spacer(minLength: 8)
                            if let linkedID {
                                Button("Open Task") { onSelectTask(linkedID) }
                                    .buttonStyle(WorkspaceButton(restingFill: true))
                            } else {
                                Button {
                                    promotingSessionID = session.id
                                    Task {
                                        if let newTaskID = await sessionDiscovery.promoteToTask(session, boardModel: boardModel) {
                                            onSelectTask(newTaskID)
                                        }
                                        promotingSessionID = nil
                                    }
                                } label: {
                                    Text(busy ? "Promoting…" : "Promote → Task")
                                        .font(.system(size: 11, weight: .semibold))
                                        .padding(.horizontal, 9)
                                        .frame(height: 26)
                                }
                                .buttonStyle(WorkspaceButton(restingFill: true))
                                .disabled(busy || !boardModel.canMutate)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous))
                    }
                }
            }
        }
    }

    private var recentRunsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !orchestrator.recentRuns.isEmpty {
                Text("Recent Runs")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                ForEach(orchestrator.recentRuns) { entry in
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: entry.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(entry.succeeded ? WorkspaceStyle.positive : WorkspaceStyle.negative)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(verbatim: entry.taskTitle)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(WorkspaceStyle.ink)
                                    .lineLimit(1)
                                Text(entry.provider.title)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(WorkspaceStyle.mutedInk)
                                if let diff = entry.diffStat {
                                    Text(verbatim: diff)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(WorkspaceStyle.positive)
                                }
                            }
                            Text(verbatim: entry.summary)
                                .font(.system(size: 11))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 6)
                        Button("Inspect") { onSelectTask(entry.taskID) }
                            .buttonStyle(WorkspaceButton(restingFill: true))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous))
                }
            }
        }
    }
}
