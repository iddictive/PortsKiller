import AppKit
import SwiftUI

private typealias ProjectsHubState<Value> = SwiftUI.State<Value>

/// Primary Projects workspace: Tracked Projects, auto-discovered Suggested Projects,
/// and the zero-bloat APFS Smart Worktree Pool monitor.
struct OWNProjectsHubView: View {
    @ObservedObject var boardModel: OWNTaskBoardModel
    @ObservedObject var discovery: OWNProjectDiscoveryModel
    @ObservedObject var worktrees: OWNWorktreeManager
    @ObservedObject private var localizer = OWNLocalizer.shared
    let manualProjects: [ManualProject]
    let activeAgents: [AgentActivity]
    let onOpenProjectOnBoard: (String) -> Void

    @ProjectsHubState private var trackingRoot: String?
    @ProjectsHubState private var searchText = ""

    private var registry: OWNProjectRegistryDocument { boardModel.board?.registry ?? .empty }
    private var trackedSuggestions: [OWNSuggestedProject] {
        filteredSuggestions.filter(\.isAlreadyTracked)
    }
    private var untrackedSuggestions: [OWNSuggestedProject] {
        filteredSuggestions.filter { !$0.isAlreadyTracked }
    }
    private var filteredSuggestions: [OWNSuggestedProject] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return discovery.suggestions }
        return discovery.suggestions.filter {
            $0.name.localizedStandardContains(q) || $0.branch.localizedStandardContains(q) || $0.sourceLabel.localizedStandardContains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            topToolbar
            smartWorktreePoolBar

            if !trackedSuggestions.isEmpty {
                sectionHeader(L("Tracked in OWN"), count: trackedSuggestions.count)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 420), spacing: 10)], spacing: 10) {
                    ForEach(trackedSuggestions) { item in
                        trackedCard(item)
                    }
                }
            }

            sectionHeader(L("Suggested projects"), count: untrackedSuggestions.count)
            if discovery.isScanning && discovery.suggestions.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L("Scanning local Git repositories…"))
                        .font(.system(size: 12))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
                .padding(.vertical, 12)
            } else if untrackedSuggestions.isEmpty {
                DSEmptyState(
                    L("No new suggested repositories"),
                    detail: L("Add a parent folder (e.g. your repos directory) to discover Git projects automatically."),
                    symbol: "folder.badge.plus",
                    layout: .inline
                )
            } else {
                VStack(spacing: 6) {
                    ForEach(untrackedSuggestions) { item in
                        suggestedRow(item)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task {
            await discovery.scan(manualProjects: manualProjects, registry: registry, activeAgents: activeAgents)
            await worktrees.refreshAccounting()
        }
        .accessibilityIdentifier("own-projects-hub")
    }

    private var topToolbar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Projects"))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)
                Text(L("Track repositories in one click and run agents without disk bloat."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            }
            Spacer(minLength: 8)
            WorkspaceTextField(placeholder: L("Filter projects…"), text: $searchText, symbol: "magnifyingglass")
                .frame(width: 180)
            Button {
                addScanFolder()
            } label: {
                Label(L("Add folder"), systemImage: "folder.badge.plus")
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 10)
                    .frame(height: 30)
            }
            .buttonStyle(WorkspaceButton(restingFill: true))
            Button {
                Task {
                    await discovery.scan(manualProjects: manualProjects, registry: registry, activeAgents: activeAgents)
                    await worktrees.refreshAccounting()
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(WorkspaceButton(restingFill: true))
            .disabled(discovery.isScanning)
            .help(L("Rescan projects"))
        }
    }

    private var smartWorktreePoolBar: some View {
        let summary = worktrees.poolSummary
        let deltaLabel = ByteCountFormatter.string(fromByteCount: Int64(summary.totalDeltaBytes), countStyle: .file)
        let savedLabel = ByteCountFormatter.string(fromByteCount: Int64(summary.totalSavedBytes), countStyle: .file)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "externaldrive.badge.checkmark")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.positive)
                VStack(alignment: .leading, spacing: 2) {
                    Text("APFS CoW Smart Worktree Pool")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                    Text("In-place when idle; zero-copy shadow workspaces on concurrent runs with shared dependencies.")
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
                Spacer(minLength: 8)
                DSStatPill(label: "Slots", value: "\(summary.activeSlotCount)/\(summary.maxSlots)")
                DSStatPill(label: "Delta", value: deltaLabel, tint: summary.totalDeltaBytes == 0 ? WorkspaceStyle.positive : WorkspaceStyle.caution)
                if summary.totalSavedBytes > 0 {
                    DSStatPill(label: "Saved", value: savedLabel, tint: WorkspaceStyle.positive)
                }
                Button {
                    Task { await worktrees.sweepCleanSlots(includeOrphans: true) }
                } label: {
                    Label("Sweep", systemImage: "sparkles")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                }
                .buttonStyle(WorkspaceButton(restingFill: true))
                .help("Reclaim clean and orphaned shadow workspaces")
            }

            if !summary.slots.isEmpty {
                WorkspaceSeparator()
                ForEach(summary.slots) { slot in
                    HStack(spacing: 8) {
                        Text(URL(fileURLWithPath: slot.sourceRepoRoot).lastPathComponent)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                        Text(slot.baseBranch)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                        if let diff = slot.diffStat {
                            Text(verbatim: diff)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(WorkspaceStyle.positive)
                        }
                        Spacer()
                        Button("Apply") {
                            Task { _ = try? await worktrees.applyShadowPatchAndCleanup(slotID: slot.id) }
                        }
                        .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 5))
                        Button("Discard") {
                            Task { await worktrees.discardSlot(id: slot.id) }
                        }
                        .buttonStyle(WorkspaceButton(restingFill: true, destructive: true, cornerRadius: 5))
                    }
                    .font(.system(size: 11))
                }
            }
        }
        .padding(12)
        .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous))
    }

    private func trackedCard(_ item: OWNSuggestedProject) -> some View {
        let projectTasks = boardModel.board?.tasks.filter { task in
            guard let pid = item.trackedProjectID else { return false }
            return OWNProjectFilter.project(pid).includes(task.id, registry: boardModel.board?.projectRegistry)
        } ?? []
        let activeCount = projectTasks.filter { $0.resolvedStage() == .inProgress }.count
        let reviewCount = projectTasks.filter { $0.resolvedStage() == .review }.count

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: item.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        Label(item.branch, systemImage: "arrow.triangle.branch")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .lineLimit(1)
                        if item.dirtyFileCount > 0 {
                            Text("\(item.dirtyFileCount) modified")
                                .font(.system(size: 10.5))
                                .foregroundStyle(WorkspaceStyle.caution)
                        }
                    }
                }
                Spacer(minLength: 4)
                if let pid = item.trackedProjectID {
                    Button {
                        onOpenProjectOnBoard(pid)
                    } label: {
                        Text("Open Board")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 9)
                            .frame(height: 26)
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true))
                }
            }

            HStack(spacing: 10) {
                Text("\(projectTasks.count) tasks")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                if activeCount > 0 {
                    Text("\(activeCount) active")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.accentBlue)
                }
                if reviewCount > 0 {
                    Text("\(reviewCount) review")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.caution)
                }
                Spacer()
                if item.activeAgentCount > 0 {
                    Label("\(item.activeAgentCount)", systemImage: "terminal")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.positive)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
    }

    private func suggestedRow(_ item: OWNSuggestedProject) -> some View {
        let isBusy = trackingRoot == item.rootPath
        return HStack(spacing: 10) {
            WorkspaceIconSlot(symbol: "folder", size: 28, iconSize: 13)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: item.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.ink)
                    Text(item.branch)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    if item.dirtyFileCount > 0 {
                        Text("\(item.dirtyFileCount) dirty")
                            .font(.system(size: 10.5))
                            .foregroundStyle(WorkspaceStyle.caution)
                    }
                }
                Text("\(item.sourceLabel)\(item.remoteLabel.map { "  \($0)" } ?? "")")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
            }
            Spacer(minLength: 8)
            Button {
                trackingRoot = item.rootPath
                Task {
                    _ = await discovery.trackProject(item, boardModel: boardModel)
                    trackingRoot = nil
                }
            } label: {
                HStack(spacing: 5) {
                    if isBusy { ProgressView().controlSize(.mini) }
                    Text(isBusy ? "Tracking…" : "Track in OWN")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .padding(.horizontal, 10)
                .frame(height: 27)
            }
            .buttonStyle(WorkspaceButton(restingFill: true))
            .disabled(isBusy)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous))
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
            Text("\(count)")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(WorkspaceStyle.subtleInk)
        }
    }

    private func addScanFolder() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Scan folder"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                discovery.addScanRoot(url.path)
                await discovery.scan(manualProjects: manualProjects, registry: registry, activeAgents: activeAgents)
            }
        }
    }
}
