import SwiftUI

private typealias RunsHubState<Value> = SwiftUI.State<Value>

/// Primary Runs & Agents Mission Control (`⌘3`):
/// Local provider health (Codex + Antigravity), Autopilot settings, live streaming runs,
/// recent execution history, and observed local agent runtimes.
struct OWNRunsHubView: View {
    @ObservedObject var boardModel: OWNTaskBoardModel
    @ObservedObject var orchestrator: OWNOrchestrator
    @ObservedObject var runtimeRegistry: OWNRuntimeRegistryModel
    let serviceRunning: Bool
    let onSelectTask: (String) -> Void

    @RunsHubState private var showObservedRuntimes = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            providersStrip
            activeRunsSection
            recentRunsSection

            DisclosureGroup("Observed local runtimes & execution graph", isExpanded: $showObservedRuntimes) {
                OWNRuntimeRegistryView(model: runtimeRegistry) { ref in
                    onSelectTask(ref.taskID)
                }
                .padding(.top, 8)
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(WorkspaceStyle.inkPrimary)
            .padding(12)
            .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task {
            await orchestrator.refreshAvailability()
        }
        .accessibilityIdentifier("own-runs-hub")
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Runs & Providers")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)
                Text("Multi-provider orchestration across Codex, Antigravity, and connected runtimes.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            }
            Spacer()
            HStack(spacing: 8) {
                Stepper("Slots: \(orchestrator.maxConcurrency)", value: $orchestrator.maxConcurrency, in: 1...4)
                    .font(.system(size: 11.5).monospacedDigit())
                    .fixedSize()
                Toggle("Autopilot", isOn: $orchestrator.autopilotEnabled)
                    .toggleStyle(.switch)
                    .font(.system(size: 12, weight: .medium))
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
                            Text(info?.isAvailable == true ? (activeCount > 0 ? "\(activeCount) running" : "Ready") : "Not installed")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(info?.isAvailable == true ? (activeCount > 0 ? WorkspaceStyle.accentBlue : WorkspaceStyle.positive) : WorkspaceStyle.subtleInk)
                        }
                        Text(verbatim: info?.version ?? "Install CLI to enable local dispatch")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
            }
        }
    }

    private var activeRunsSection: some View {
        let runs = orchestrator.activeRuns.values.sorted { $0.startedAt > $1.startedAt }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Active runs")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Text("\(runs.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.subtleInk)
            }
            if runs.isEmpty {
                DSEmptyState(
                    "No active local runs",
                    detail: "Click Play on any Kanban card or turn on Autopilot to dispatch ready tasks automatically.",
                    symbol: "bolt.circle",
                    layout: .inline
                )
            } else {
                ForEach(runs) { run in
                    HStack(alignment: .top, spacing: 10) {
                        ProgressView().controlSize(.small).padding(.top, 2)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(verbatim: run.taskTitle)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(WorkspaceStyle.ink)
                                Text(run.provider.title)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(WorkspaceStyle.accentBlue)
                                Text(run.isolationMode.label)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(WorkspaceStyle.mutedInk)
                                if let branch = run.branch {
                                    Text(branch)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(WorkspaceStyle.subtleInk)
                                }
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
                        Button("Open") { onSelectTask(run.taskID) }
                            .buttonStyle(WorkspaceButton(restingFill: true))
                        Button("Stop") { orchestrator.cancelRun(taskID: run.taskID) }
                            .buttonStyle(WorkspaceButton(restingFill: true, destructive: true))
                    }
                    .padding(11)
                    .background(WorkspaceStyle.accentBlue.opacity(0.08), in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
                }
            }
        }
    }

    private var recentRunsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recent runs")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
            if orchestrator.recentRuns.isEmpty {
                Text("Completed Codex and Antigravity sessions appear here with diff stats and jump links.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            } else {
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
                        Text(entry.finishedAt, style: .relative)
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.subtleInk)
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
