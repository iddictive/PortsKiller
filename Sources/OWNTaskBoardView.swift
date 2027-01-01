import SwiftUI

private typealias BoardState<Value> = SwiftUI.State<Value>

/// Primary OWN 2080 Task-First Kanban Workspace (`Task != Chat`).
/// Features an inline Command/Goal Bar, Human Decision ribbon (`Needs You`),
/// 5-column Drag-and-Drop Kanban, and an expandable 3-tab interactive Task Cockpit.
struct OWNTaskBoardView: View {
    let serviceRunning: Bool
    var registeredProjects: [ManualProject] = []
    @ObservedObject var model: OWNTaskBoardModel = .shared
    @ObservedObject var orchestrator: OWNOrchestrator = .shared
    @ObservedObject var worktrees: OWNWorktreeManager = .shared
    @ObservedObject var discovery: OWNProjectDiscoveryModel = .shared
    @ObservedObject private var localizer = OWNLocalizer.shared
    @Binding var projectFilter: OWNProjectFilter
    @Binding var selectedTaskID: String?
    var onOpenProjects: (() -> Void)? = nil
    var onOpenCloudHub: (() -> Void)? = nil

    @BoardState private var projection: Projection = .kanban
    @BoardState private var providerFilter: ProviderFilter = .all
    @BoardState private var quickGoalText = ""
    @BoardState private var quickAdding = false
    @BoardState private var showComposer = false
    @BoardState private var composerInitialGoal = ""
    @BoardState private var showBoardSettings = false
    @BoardState private var projectDraft = ""
    @BoardState private var shareDraft = false
    @BoardState private var cockpitExpandedFocus = false
    @BoardState private var containerWidth: CGFloat = 1100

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
            case .cloud: return task.targetProvider.hasPrefix("cloud:") || (task.assignedTo != nil && task.assignedTo != "owner")
            }
        }
    }

    private var dockCockpitInline: Bool { containerWidth >= 860 }

    private var selectedCheckoutIDForFilter: String? {
        guard case .project(let pid) = projectFilter, let board = model.board else { return nil }
        return board.registry.checkoutIDs(forProject: pid).first
    }

    var body: some View {
        HStack(spacing: 0) {
            if !(cockpitExpandedFocus && selectedTaskID != nil && dockCockpitInline) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        boardHeader
                        inlineGoalCommandBar
                        if showBoardSettings, let board = model.board {
                            compactSettings(board)
                        }
                        if let notice = orchestrator.lastOrchestratorNotice {
                            DSBanner(message: LD(notice), tone: .accent, symbol: "sparkles")
                        }
                        if let error = model.error {
                            DSBanner(message: LD(error), tone: .caution, symbol: "exclamationmark.triangle", identifier: "own-board.error")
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
                                L("Board unavailable"),
                                detail: L("Start the local bridge in Tools → Cloud & Bridge to connect your task graph."),
                                symbol: "rectangle.3.group",
                                layout: .inline
                            )
                        }
                    }
                    .padding(.horizontal, WorkspaceStyle.gutter)
                    .padding(.top, 18)
                    .padding(.bottom, 22)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .workspaceScrollEdges()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }

            // Right: Docked 3-Tab Interactive Task Cockpit (expandable to full canvas!)
            if dockCockpitInline,
               let board = model.board,
               let selectedID = selectedTaskID,
               let task = board.tasks.first(where: { $0.id == selectedID }) {
                if !cockpitExpandedFocus {
                    WorkspaceSeparator()
                        .frame(width: 1)
                        .frame(maxHeight: .infinity)
                }
                OWNTaskInspectorView(
                    task: task,
                    board: board,
                    model: model,
                    orchestrator: orchestrator,
                    worktrees: worktrees,
                    isExpandedFocus: cockpitExpandedFocus,
                    onToggleExpandFocus: { cockpitExpandedFocus.toggle() },
                    onClose: {
                        cockpitExpandedFocus = false
                        selectedTaskID = nil
                    }
                )
                .frame(
                    maxWidth: cockpitExpandedFocus ? .infinity : min(500, max(400, containerWidth * 0.42)),
                    maxHeight: .infinity
                )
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
                cockpitExpandedFocus = false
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
            get: { !dockCockpitInline && selectedTaskID != nil },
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
                .frame(minWidth: 460, idealWidth: 540, minHeight: 440, idealHeight: 580)
            }
        }
        .accessibilityIdentifier("own-board")
    }

    // MARK: - Header

    private var boardHeader: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(boardHeadingTitle)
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

            HStack(spacing: 8) {
                Toggle(L("Auto-Verify"), isOn: $orchestrator.autoVerifyEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .help(L("Automatically run repo build/test checks and self-heal once on failure"))

                Toggle(L("Autopilot"), isOn: $orchestrator.autopilotEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(orchestrator.autopilotEnabled ? WorkspaceStyle.accentBlue : WorkspaceStyle.inkPrimary)
                    .disabled(orchestrator.availableProviders.isEmpty || !model.canMutate)
                    .help(L("Automatically dispatch dependency-ready Backlog tasks to available Codex / Antigravity workers"))
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(
                orchestrator.autopilotEnabled ? WorkspaceStyle.accentBlue.opacity(0.14) : WorkspaceStyle.surfaceWell,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(orchestrator.autopilotEnabled ? WorkspaceStyle.accentBlue.opacity(0.35) : WorkspaceStyle.hairline, lineWidth: 0.5)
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
            .help(L("Board settings"))
        }
    }

    private var boardHeadingTitle: String {
        if case .project(let pid) = projectFilter,
           let name = model.board?.registry.projects[pid]?.name {
            return name
        }
        return L("OWN Board")
    }

    // MARK: - Inline 2080 Command / Goal Bar

    private var inlineGoalCommandBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.accentBlue)
                .padding(.leading, 4)

            TextField(L("Drop a task or describe a goal to split across Codex & Antigravity…"), text: $quickGoalText)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(WorkspaceStyle.ink)
                .onSubmit { createQuickTask() }

            Button {
                createQuickTask()
            } label: {
                Text(L(quickAdding ? "Adding…" : "Add Task"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .padding(.horizontal, 10)
                    .frame(height: 26)
            }
            .buttonStyle(WorkspaceButton(restingFill: true))
            .disabled(quickAdding || !model.canMutate || quickGoalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Button {
                composerInitialGoal = quickGoalText
                showComposer = true
            } label: {
                Label(L("Split Goal"), systemImage: "wand.and.stars")
                    .font(.system(size: 11.5, weight: .semibold))
                    .padding(.horizontal, 10)
                    .frame(height: 26)
            }
            .buttonStyle(WorkspacePrimaryButton())
            .keyboardShortcut("n", modifiers: .command)
            .disabled(!model.canMutate)
            .accessibilityIdentifier("own-board.new-task")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(WorkspaceStyle.surfaceInput, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(WorkspaceStyle.hairline, lineWidth: 0.75)
        )
    }

    private func createQuickTask() {
        let title = quickGoalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, model.canMutate else { return }
        quickAdding = true
        quickGoalText = ""
        Task {
            _ = await model.create(
                title: String(title.prefix(155)),
                detail: "",
                priority: .normal,
                targetProvider: "auto",
                checkoutID: selectedCheckoutIDForFilter
            )
            quickAdding = false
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
        if model.isLoading { return L("Connecting to local board…") }
        guard model.isOnline else { return L("Offline read-only snapshot") }
        let activeCount = orchestrator.activeRuns.count
        let slotCount = worktrees.slots.count
        var parts: [String] = []
        if activeCount > 0 { parts.append(LF("%lld local runs active", Int64(activeCount))) }
        if slotCount > 0 { parts.append(LF("%lld APFS CoW shadows", Int64(slotCount))) }
        if let board = model.board, board.enabled, !board.clientAliases.isEmpty {
            parts.append(LF("%lld cloud agents", Int64(board.clientAliases.count)))
        }
        return parts.isEmpty ? L("Task-first multi-provider control plane") : parts.joined(separator: ", ")
    }

    // MARK: - Human Decision Ribbon (`Needs You`)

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
                    Text(L("Needs your decision"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)
                    Text("\(attention.count)")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.caution)
                    Spacer()
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(attention.prefix(8)) { task in
                            let st = task.resolvedStage()
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: LD(task.title))
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(WorkspaceStyle.ink)
                                        .lineLimit(1)
                                    Text(L(st == .blocked ? "Blocked" : (worktrees.slot(forTask: task.id) != nil ? "Patch ready for review" : "Ready for approval")))
                                        .font(.system(size: 10))
                                        .foregroundStyle(st == .blocked ? WorkspaceStyle.negative : WorkspaceStyle.caution)
                                }
                                .frame(maxWidth: 190, alignment: .leading)

                                if st == .review {
                                    Button(L("Approve")) {
                                        Task { _ = await orchestrator.approveTask(task, boardModel: model) }
                                    }
                                    .buttonStyle(WorkspacePrimaryButton())
                                    .controlSize(.small)
                                    .disabled(!model.canMutate)
                                }
                                Button(L("Cockpit")) {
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
            .overlay(
                RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous)
                    .strokeBorder(WorkspaceStyle.caution.opacity(0.22), lineWidth: 0.5)
            )
        }
    }

    // MARK: - Filter Bar

    private func filterBar(_ board: OWNTaskBoardDocument) -> some View {
        HStack(spacing: 8) {
            OWNProjectFilterBar(model: model, selection: $projectFilter, registeredProjects: registeredProjects)

            if let onOpenProjects, board.registry.projects.isEmpty && discovery.trackedProjects.isEmpty {
                Button(L("Discover repos")) { onOpenProjects() }
                    .buttonStyle(WorkspaceButton(restingFill: true))
                    .font(.system(size: 11.5, weight: .medium))
            }

            Menu {
                ForEach(ProviderFilter.allCases) { item in
                    Button {
                        providerFilter = item
                    } label: {
                        if providerFilter == item { Label(L(item.rawValue), systemImage: "checkmark") }
                        else { Text(L(item.rawValue)) }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                    Text(L(providerFilter.rawValue))
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Spacer(minLength: 4)

            WorkspaceSegmentedControl(
                options: Projection.allCases,
                selection: $projection,
                title: { L($0.rawValue) },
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
                title: L(stage.title),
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
                selectedTaskID = cardID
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
                DSEmptyState(L("No tasks match"), detail: L("Type a task in the command bar above or split a goal with ⌘N."), symbol: "tray", layout: .inline)
            } else {
                ForEach(Stage.allCases) { stage in
                    let group = tasks.filter { effectiveStage($0) == stage }.sorted { $0.priority.sortRank < $1.priority.sortRank }
                    if !group.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Image(systemName: stage.symbol)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(stageTint(stage))
                                Text(L(stage.title))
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
        let projectName = orchestrator.resolveRepoRoot(for: task, in: board)?.name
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
            meta = "\(run.provider.title) (\(L(run.phaseLabel)))"
        } else if stage == .done {
            meta = task.completedBy.map { LF("Done by %@", model.actorName($0)) } ?? L("Done")
        } else if stage == .review {
            meta = task.artifacts?.diffStat ?? L("Awaiting your review")
        } else if stage == .blocked {
            meta = task.handoffNote.map { LD($0) } ?? L("Blocked")
        } else if pendingDeps > 0 {
            meta = LF("Waiting on %lld tasks", Int64(pendingDeps))
        } else if let last = task.sessions.last, let sum = last.summary, !sum.isEmpty {
            meta = LD(sum)
        } else {
            meta = task.targetProvider == "auto" ? L("Ready for auto-dispatch") : "\(L("Target")): \(task.targetProvider)"
        }

        return OWNKanbanLane.Card(
            id: task.id,
            title: LD(task.title),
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
