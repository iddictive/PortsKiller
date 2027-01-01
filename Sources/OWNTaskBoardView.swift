import SwiftUI

private typealias BoardState<Value> = SwiftUI.State<Value>

/// Primary OWN Meta-Harness Kanban Board (`Task ≠ Chat`).
/// Combines a 5-stage Drag-and-Drop Kanban, Human Control (`Needs You`) bar,
/// Autopilot multi-provider dispatch (Codex + Antigravity + Cloud), Goal Splitting,
/// and an integrated docked right-side Task Inspector.
struct OWNTaskBoardView: View {
    let serviceRunning: Bool
    var registeredProjects: [ManualProject] = []
    @ObservedObject var model: OWNTaskBoardModel = .shared
    @ObservedObject var orchestrator: OWNOrchestrator = .shared
    @ObservedObject var worktrees: OWNWorktreeManager = .shared
    @Binding var projectFilter: OWNProjectFilter
    @Binding var selectedTaskID: String?
    var onOpenProjects: (() -> Void)? = nil
    var onOpenCloudHub: (() -> Void)? = nil

    @BoardState private var projection: Projection = .kanban
    @BoardState private var providerFilter: ProviderFilter = .all
    @BoardState private var showComposer = false
    @BoardState private var showBoardSettings = false
    @BoardState private var projectDraft = ""
    @BoardState private var shareDraft = false
    @BoardState private var containerWidth: CGFloat = 1000

    private typealias Record = OWNTaskBoardDocument.TaskRecord
    private typealias Stage = OWNTaskBoardDocument.TaskRecord.Stage

    private enum Projection: String, CaseIterable, Identifiable {
        case kanban = "Kanban"
        case list = "List"
        var id: Self { self }
    }

    private enum ProviderFilter: String, CaseIterable, Identifiable {
        case all = "All providers"
        case codex = "Codex"
        case antigravity = "Antigravity"
        case cloud = "Cloud"
        var id: Self { self }

        func matches(_ task: Record) -> Bool {
            switch self {
            case .all: return true
            case .codex: return task.targetProvider == "codex" || task.sessions.contains(where: { $0.provider == "codex" })
            case .antigravity: return task.targetProvider == "antigravity" || task.sessions.contains(where: { $0.provider == "antigravity" })
            case .cloud: return task.targetProvider.hasPrefix("cloud:") || task.assignedTo != nil && task.assignedTo != "owner"
            }
        }
    }

    private var dockInspectorInline: Bool { containerWidth >= 860 }

    private var selectedCheckoutIDForFilter: String? {
        guard case .project(let pid) = projectFilter, let board = model.board else { return nil }
        return board.registry.checkoutIDs(forProject: pid).first
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left: Main Kanban / List workspace (single vertical scroll owner)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    boardHeader
                    if showBoardSettings, let board = model.board {
                        compactSettings(board)
                    }
                    if let notice = orchestrator.lastOrchestratorNotice {
                        DSBanner(message: notice, tone: .accent, symbol: "sparkles")
                    }
                    if let error = model.error {
                        DSBanner(message: error, tone: .caution, symbol: "exclamationmark.triangle", identifier: "own-board.error")
                    }

                    if model.isLoading {
                        ProgressView().controlSize(.small)
                            .frame(maxWidth: .infinity, minHeight: 80)
                    } else if let board = model.board {
                        needsYouStrip(board)
                        filterBar(board)

                        let tasks = visibleTasks(board)
                        if projection == .kanban {
                            kanbanBoard(board, tasks: tasks)
                        } else {
                            listProjection(board, tasks: tasks)
                        }
                    } else {
                        DSEmptyState(
                            "Board unavailable",
                            detail: serviceRunning
                                ? "The local bridge did not return a valid board."
                                : "Start the local bridge in Tools → Cloud & Bridge to access your task board.",
                            symbol: "rectangle.3.group",
                            layout: .inline
                        )
                    }
                }
                .padding(.horizontal, WorkspaceStyle.gutter)
                .padding(.top, 20)
                .padding(.bottom, 22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .workspaceScrollEdges()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            // Right: Docked Split Inspector on wide windows (never blocks the Kanban!)
            if dockInspectorInline,
               let board = model.board,
               let selectedID = selectedTaskID,
               let task = board.tasks.first(where: { $0.id == selectedID }) {
                WorkspaceSeparator()
                    .frame(width: 1)
                    .frame(maxHeight: .infinity)
                OWNTaskInspectorView(
                    task: task,
                    board: board,
                    model: model,
                    orchestrator: orchestrator,
                    worktrees: worktrees,
                    onClose: { selectedTaskID = nil }
                )
                .frame(width: min(370, max(310, containerWidth * 0.34)))
                .transition(.move(edge: .trailing))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            containerWidth = max(320, width)
        }
        .task(id: serviceRunning) {
            orchestrator.bind(boardModel: model)
            await orchestrator.refreshAvailability()
            await model.poll(serviceRunning: serviceRunning)
        }
        .onChange(of: model.board) { board in
            OWNCommentDraftStore.shared.reconcile(board)
            if let id = selectedTaskID, board?.tasks.contains(where: { $0.id == id }) == false {
                selectedTaskID = nil
            }
        }
        .sheet(isPresented: $showComposer) {
            OWNGoalComposerView(
                model: model,
                orchestrator: orchestrator,
                initialCheckoutID: selectedCheckoutIDForFilter
            )
        }
        .sheet(isPresented: Binding(
            get: { !dockInspectorInline && selectedTaskID != nil },
            set: { if !$0 { selectedTaskID = nil } }
        )) {
            if let board = model.board,
               let id = selectedTaskID,
               let task = board.tasks.first(where: { $0.id == id }) {
                OWNTaskInspectorView(
                    task: task,
                    board: board,
                    model: model,
                    orchestrator: orchestrator,
                    worktrees: worktrees,
                    onClose: { selectedTaskID = nil }
                )
                .frame(minWidth: 420, idealWidth: 480, minHeight: 380, idealHeight: 500)
            }
        }
        .accessibilityIdentifier("own-board")
    }

    // MARK: - Top Header

    private var boardHeader: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(model.board?.projectName ?? "OWN Task Board")
                        .font(.system(size: 18, weight: .semibold))
                        .tracking(-0.25)
                        .foregroundStyle(WorkspaceStyle.ink)
                        .lineLimit(1)
                    providerStatusBadges
                }
                Text(headerSubtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(model.isOnline ? WorkspaceStyle.mutedInk : WorkspaceStyle.caution)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            // Autopilot Toggle
            HStack(spacing: 6) {
                Toggle("Autopilot", isOn: $orchestrator.autopilotEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(orchestrator.autopilotEnabled ? WorkspaceStyle.accentBlue : WorkspaceStyle.mutedInk)
                    .disabled(orchestrator.availableProviders.isEmpty || !model.canMutate)
                    .help("Automatically dispatch dependency-ready Backlog tasks to available Codex / Antigravity workers")
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(
                orchestrator.autopilotEnabled ? WorkspaceStyle.accentBlue.opacity(0.12) : WorkspaceStyle.surfaceWell,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )

            Button {
                if showBoardSettings {
                    showBoardSettings = false
                } else if let board = model.board {
                    projectDraft = board.projectName ?? ""
                    shareDraft = board.enabled
                    showBoardSettings = true
                }
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 12.5, weight: .medium))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(WorkspaceButton(selected: showBoardSettings, restingFill: true))
            .disabled(model.board == nil)
            .help("Board settings")

            Button {
                showComposer = true
            } label: {
                Label("New / Split", systemImage: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 11)
                    .frame(height: 30)
            }
            .buttonStyle(WorkspacePrimaryButton())
            .keyboardShortcut("n", modifiers: .command)
            .disabled(!model.canMutate || model.board?.projectName == nil)
            .accessibilityIdentifier("own-board.new-task")
        }
    }

    private var providerStatusBadges: some View {
        HStack(spacing: 5) {
            ForEach(OWNLocalProvider.allCases) { prov in
                let ready = orchestrator.isAvailable(prov)
                let active = orchestrator.activeRuns.values.filter { $0.provider == prov }.count
                HStack(spacing: 4) {
                    Circle()
                        .fill(active > 0 ? WorkspaceStyle.accentBlue : (ready ? WorkspaceStyle.positive : WorkspaceStyle.subtleInk))
                        .frame(width: 6, height: 6)
                    Text(active > 0 ? "\(prov.shortBadge) \(active)" : prov.shortBadge)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(ready ? WorkspaceStyle.inkPrimary : WorkspaceStyle.subtleInk)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(WorkspaceStyle.surfaceWell, in: Capsule())
                .help(ready ? "\(prov.title) CLI ready (\(active) running)" : "\(prov.title) CLI not detected")
            }
        }
    }

    private var headerSubtitle: String {
        if model.isLoading { return "Connecting to local board…" }
        guard model.isOnline else { return "Offline read-only snapshot" }
        let activeCount = orchestrator.activeRuns.count
        let slotCount = worktrees.slots.count
        var parts: [String] = []
        if activeCount > 0 { parts.append("\(activeCount) local \(activeCount == 1 ? "run" : "runs") active") }
        if slotCount > 0 { parts.append("\(slotCount) APFS CoW \(slotCount == 1 ? "shadow" : "shadows")") }
        if let board = model.board, board.enabled, !board.clientAliases.isEmpty {
            parts.append("\(board.clientAliases.count) cloud \(board.clientAliases.count == 1 ? "agent" : "agents") connected")
        }
        return parts.isEmpty ? "Task-first multi-provider control plane" : parts.joined(separator: "  —  ")
    }

    // MARK: - Human Control Strip (`Needs You`)

    @ViewBuilder
    private func needsYouStrip(_ board: OWNTaskBoardDocument) -> some View {
        let attention = visibleTasks(board).filter { task in
            let st = task.resolvedStage()
            return st == .review || st == .blocked || worktrees.slot(forTask: task.id)?.mode == .shadowCoW
        }
        if !attention.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "person.crop.circle.badge.exclamationmark")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.caution)
                    Text("Needs your decision")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)
                    Text("\(attention.count)")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.caution)
                    Spacer()
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(attention.prefix(6)) { task in
                            let st = task.resolvedStage()
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: task.title)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(WorkspaceStyle.ink)
                                        .lineLimit(1)
                                    Text(st == .blocked ? "Blocked" : (worktrees.slot(forTask: task.id) != nil ? "Patch ready + review" : "Ready for approval"))
                                        .font(.system(size: 10))
                                        .foregroundStyle(st == .blocked ? WorkspaceStyle.negative : WorkspaceStyle.caution)
                                }
                                .frame(maxWidth: 190, alignment: .leading)

                                if st == .review {
                                    Button("Approve") {
                                        Task { _ = await orchestrator.approveTask(task, boardModel: model) }
                                    }
                                    .buttonStyle(WorkspacePrimaryButton())
                                    .controlSize(.small)
                                    .disabled(!model.canMutate)
                                }
                                Button("Inspect") {
                                    selectedTaskID = task.id
                                }
                                .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 6))
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }
            .padding(11)
            .background(WorkspaceStyle.caution.opacity(0.08), in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
        }
    }

    // MARK: - Filter Bar

    private func filterBar(_ board: OWNTaskBoardDocument) -> some View {
        HStack(spacing: 8) {
            OWNProjectFilterBar(model: model, selection: $projectFilter, registeredProjects: registeredProjects)

            if let onOpenProjects, board.registry.projects.isEmpty {
                Button("Discover projects") { onOpenProjects() }
                    .buttonStyle(WorkspaceButton(restingFill: true))
                    .font(.system(size: 11.5, weight: .medium))
            }

            Menu {
                ForEach(ProviderFilter.allCases) { item in
                    Button {
                        providerFilter = item
                    } label: {
                        if providerFilter == item { Label(item.rawValue, systemImage: "checkmark") }
                        else { Text(item.rawValue) }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                    Text(providerFilter.rawValue)
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .menuStyle(.borderlessButton)

            Spacer(minLength: 4)

            WorkspaceSegmentedControl(
                options: Projection.allCases,
                selection: $projection,
                title: \.rawValue,
                horizontalPadding: 10,
                height: 24,
                trackColor: WorkspaceStyle.surfaceRail,
                activeColor: WorkspaceStyle.selected
            )
            .fixedSize()
        }
    }

    // MARK: - Projections

    private func visibleTasks(_ board: OWNTaskBoardDocument) -> [Record] {
        board.tasks.filter { task in
            projectFilter.includes(task.id, registry: board.projectRegistry) && providerFilter.matches(task)
        }
    }

    private func kanbanBoard(_ board: OWNTaskBoardDocument, tasks: [Record]) -> some View {
        let lanes: [OWNKanbanLane] = Stage.allCases.map { stage in
            let laneTasks = tasks
                .filter { effectiveStage($0) == stage }
                .sorted { lhs, rhs in
                    if lhs.priority.sortRank != rhs.priority.sortRank {
                        return lhs.priority.sortRank < rhs.priority.sortRank
                    }
                    return lhs.updatedAt > rhs.updatedAt
                }
            return OWNKanbanLane(
                id: stage.rawValue,
                stage: stage,
                title: stage.title,
                symbol: stage.symbol,
                tint: stageTint(stage),
                cards: laneTasks.map { buildCard($0, board: board) }
            )
        }

        return OWNKanbanView(
            lanes: lanes,
            selectedID: selectedTaskID,
            canMutate: model.canMutate,
            select: { id in selectedTaskID = (selectedTaskID == id) ? nil : id },
            onMoveCard: { cardID, targetStage in
                guard let task = board.tasks.first(where: { $0.id == cardID }) else { return }
                Task { _ = await model.moveStage(task: task, to: targetStage) }
            },
            onQuickRun: { cardID in
                guard let task = board.tasks.first(where: { $0.id == cardID }) else { return }
                Task { await orchestrator.startTaskRun(task: task, boardModel: model) }
            },
            onQuickStop: { cardID in
                orchestrator.cancelRun(taskID: cardID)
            },
            onQuickApprove: { cardID in
                guard let task = board.tasks.first(where: { $0.id == cardID }) else { return }
                Task { _ = await orchestrator.approveTask(task, boardModel: model) }
            }
        )
    }

    private func listProjection(_ board: OWNTaskBoardDocument, tasks: [Record]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if tasks.isEmpty {
                DSEmptyState("No tasks match", detail: "Create a task or split a goal with ⌘N.", symbol: "tray", layout: .inline)
            } else {
                ForEach(Stage.allCases) { stage in
                    let group = tasks.filter { effectiveStage($0) == stage }.sorted { $0.priority.sortRank < $1.priority.sortRank }
                    if !group.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Image(systemName: stage.symbol)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(stageTint(stage))
                                Text(stage.title)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                                Text("\(group.count)")
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(WorkspaceStyle.subtleInk)
                            }
                            ForEach(group) { task in
                                let card = buildCard(task, board: board)
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(task.priority == .urgent ? WorkspaceStyle.negative : task.priority == .high ? WorkspaceStyle.caution : WorkspaceStyle.accentBlue.opacity(0.6))
                                        .frame(width: 6, height: 6)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: card.title)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(WorkspaceStyle.ink)
                                            .lineLimit(1)
                                        Text(verbatim: card.liveStep ?? card.meta)
                                            .font(.system(size: 11))
                                            .foregroundStyle(card.isRunning ? WorkspaceStyle.accentBlue : WorkspaceStyle.mutedInk)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if let projectName = card.projectName {
                                        Text(verbatim: projectName)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(WorkspaceStyle.subtleInk)
                                    }
                                    if let badge = card.providerBadge {
                                        Text(verbatim: badge)
                                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(WorkspaceStyle.mutedInk)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(
                                    selectedTaskID == task.id ? WorkspaceStyle.selected : WorkspaceStyle.surfaceL2,
                                    in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous)
                                )
                                .contentShape(Rectangle())
                                .onTapGesture { selectedTaskID = task.id }
                            }
                        }
                    }
                }
            }
        }
    }

    private func compactSettings(_ board: OWNTaskBoardDocument) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            WorkspaceTextField(placeholder: "Board name", text: $projectDraft, symbol: "folder")
                .disabled(!model.canMutate || !board.tasks.isEmpty)
            HStack(spacing: 10) {
                Toggle("Share with invited cloud agents", isOn: $shareDraft)
                    .toggleStyle(.switch)
                    .font(.system(size: 12))
                    .disabled(!model.canMutate || board.clientAliases.isEmpty)
                Spacer()
                if let onOpenCloudHub {
                    Button("Manage Cloud Agents") { onOpenCloudHub() }
                        .buttonStyle(WorkspaceButton(restingFill: true))
                }
                Button("Save") {
                    Task {
                        if await model.configure(project: projectDraft.trimmingCharacters(in: .whitespacesAndNewlines), enabled: shareDraft) {
                            showBoardSettings = false
                        }
                    }
                }
                .buttonStyle(WorkspacePrimaryButton())
                .disabled(!model.canMutate || projectDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
    }

    // MARK: - Card Builder

    private func effectiveStage(_ task: Record) -> Stage {
        if orchestrator.activeRun(for: task.id) != nil { return .inProgress }
        return task.resolvedStage()
    }

    private func buildCard(_ task: Record, board: OWNTaskBoardDocument) -> OWNKanbanLane.Card {
        let run = orchestrator.activeRun(for: task.id)
        let stage = effectiveStage(task)
        let checkout = board.registry.links[task.id].flatMap { board.registry.checkouts[$0] }
        let projectName = checkout.flatMap { board.registry.projects[$0.projectID]?.name }
        let pendingDeps = orchestrator.pendingDependencyCount(task, in: board)

        let badge: String?
        if let run {
            badge = run.provider.shortBadge
        } else if task.targetProvider == "codex" {
            badge = "CDX"
        } else if task.targetProvider == "antigravity" {
            badge = "AGY"
        } else if task.targetProvider.hasPrefix("cloud:") {
            badge = "CLOUD"
        } else if let lastSess = task.sessions.last {
            badge = lastSess.provider == "codex" ? "CDX" : lastSess.provider == "antigravity" ? "AGY" : lastSess.provider.uppercased()
        } else {
            badge = nil
        }

        let meta: String
        if let run {
            meta = "\(run.provider.title) · \(run.isolationMode.label)"
        } else if stage == .done {
            meta = task.completedBy.map { "Done by \(model.actorName($0))" } ?? "Done"
        } else if stage == .review {
            meta = task.artifacts?.diffStat ?? "Awaiting your review"
        } else if stage == .blocked {
            meta = task.handoffNote ?? "Blocked"
        } else if pendingDeps > 0 {
            meta = "Waiting on \(pendingDeps) \(pendingDeps == 1 ? "task" : "tasks")"
        } else if let last = task.sessions.last, let sum = last.summary, !sum.isEmpty {
            meta = sum
        } else {
            meta = task.targetProvider == "auto" ? "Ready for auto-dispatch" : "Target: \(task.targetProvider)"
        }

        return OWNKanbanLane.Card(
            id: task.id,
            title: task.title,
            meta: meta,
            stage: stage,
            priority: task.priority,
            projectName: projectName,
            providerBadge: badge,
            isRunning: run != nil,
            liveStep: run?.latestStep,
            pendingDependencies: pendingDeps,
            sessionCount: task.sessions.count,
            commentCount: task.comments.count,
            hasShadowPatch: worktrees.slot(forTask: task.id)?.mode == .shadowCoW,
            canQuickRun: (stage == .backlog || stage == .blocked) && pendingDeps == 0 && !orchestrator.availableProviders.isEmpty,
            canQuickApprove: stage == .review
        )
    }

    private func stageTint(_ stage: Stage) -> Color {
        switch stage {
        case .backlog: WorkspaceStyle.mutedInk
        case .inProgress: WorkspaceStyle.accentBlue
        case .review: WorkspaceStyle.caution
        case .blocked: WorkspaceStyle.negative
        case .done: WorkspaceStyle.positive
        }
    }
}
