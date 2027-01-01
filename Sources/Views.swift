import AppKit
import SwiftUI

// Select the native property wrapper explicitly: SDKs that also provide a
// State macro can omit its plug-in from Command Line Tools installations.
private typealias ViewState<Value> = SwiftUI.State<Value>

private enum AgentSortKey: Equatable { case name, ram, pid }
private enum ProcessSortKey: Equatable { case name, port, cpu, ram }
private enum ActivitySortKey: Equatable { case name, port, cpu, ram }
private enum ActivityDisplayStyle: String, CaseIterable, Identifiable {
    case tree = "Tree"
    case flat = "Flat"
    var id: Self { self }
}

struct MenuContentView: View {
    @EnvironmentObject private var model: AppModel
    @ViewState private var destination: WorkspaceDestination
    private var showingBoard: Bool { destination == .board }
    private var showingChat: Bool { destination == .chat }
    private var showingProjects: Bool { destination == .projects }
    private var showingRuns: Bool { destination == .runs }
    private var showingFederation: Bool { destination == .federation }
    private var showingSettings: Bool { destination == .settings }
    private var showingOperations: Bool { destination == .operations }
    private var showingSpending: Bool { destination == .spending }
    private var showingGeminiBridge: Bool { destination == .geminiBridge }
    @ObservedObject private var geminiBridgeModel = GeminiBridgeModel.shared
    @ObservedObject private var connectorProfilesModel = ConnectorProfilesModel.shared
    @ObservedObject private var boardModel = OWNTaskBoardModel.shared
    @ObservedObject private var orchestrator = OWNOrchestrator.shared
    @ObservedObject private var projectDiscovery = OWNProjectDiscoveryModel.shared
    @ObservedObject private var worktrees = OWNWorktreeManager.shared
    @ObservedObject private var directChat = OWNUniversalChatEngine.shared
    @ObservedObject private var federationModel = OWNFederationModel.shared
    @ObservedObject private var localizer = OWNLocalizer.shared
    @StateObject private var runtimeRegistry = OWNRuntimeRegistryModel()
    @ViewState private var boardProjectFilter: OWNProjectFilter = .all
    @ViewState private var selectedBoardTaskID: String?
    @ViewState private var showToolsNav = false
    @ViewState private var connectorSelection: ConnectorSelection = .managedGemini
    @ViewState private var operationsSection: OperationsView.Section
    @StateObject private var operationsModel: OperationsModel
    @ViewState private var searchByMode: [ProcessViewMode: String] = [:]
    @ViewState private var interruptTarget: AgentActivity?
    @ViewState private var confirmingInterrupt = false
    @ViewState private var agentSortKey: AgentSortKey = .ram
    @ViewState private var agentSortAscending = false
    @ViewState private var processSortKey: ProcessSortKey = .ram
    @ViewState private var processSortAscending = false
    @ViewState private var activitySortKey: ActivitySortKey = .ram
    @ViewState private var activitySortAscending = false
    @ViewState private var activityDisplayStyle: ActivityDisplayStyle = .tree
    @ViewState private var showAgentPIDColumn = false
    @FocusState private var searchFocused: Bool
    var addProjectAction: ((DevProcess?) -> Void)?

    init(
        addProjectAction: ((DevProcess?) -> Void)? = nil,
        initialShowingOperations: Bool = false,
        initialShowingSpending: Bool = false,
        initialShowingSettings: Bool = false,
        initialOperationsSection: OperationsView.Section = .workspace,
        operationsModel: OperationsModel? = nil
    ) {
        self.addProjectAction = addProjectAction
        _destination = ViewState(initialValue: initialShowingSettings ? .settings
            : initialShowingSpending || (initialShowingOperations && initialOperationsSection == .spending) ? .spending
            : initialShowingOperations ? .operations : .board)
        _operationsSection = ViewState(initialValue: initialOperationsSection)
        _operationsModel = StateObject(wrappedValue: operationsModel ?? OperationsModel())
    }

    private var bridgeServiceRunning: Bool {
        geminiBridgeModel.snapshot.isCanonicalInstallation && geminiBridgeModel.snapshot.serviceLoaded
            && geminiBridgeModel.snapshot.serviceIdentityVerified && geminiBridgeModel.snapshot.pid != nil
            && geminiBridgeModel.snapshot.listenerVerified == true && geminiBridgeModel.snapshot.localIdentityVerified
    }

    var body: some View {
        HStack(spacing: 0) {
            navigation
            VStack(alignment: .leading, spacing: 0) {
                if !showingBoard && !showingChat && !showingProjects && !showingRuns && !showingFederation { headerBar }
                if showingBoard {
                    OWNTaskBoardView(
                        serviceRunning: bridgeServiceRunning,
                        registeredProjects: model.projects,
                        model: boardModel,
                        orchestrator: orchestrator,
                        worktrees: worktrees,
                        projectFilter: $boardProjectFilter,
                        selectedTaskID: $selectedBoardTaskID,
                        onOpenProjects: { selectDestination(.projects) },
                        onOpenCloudHub: { selectDestination(.geminiBridge) }
                    )
                    .task { await geminiBridgeModel.refresh() }
                } else if showingChat {
                    OWNDirectChatView(
                        chat: directChat,
                        orchestrator: orchestrator,
                        boardModel: boardModel,
                        discovery: projectDiscovery,
                        onOpenTask: { taskID in
                            selectedBoardTaskID = taskID
                            selectDestination(.board)
                        }
                    )
                    .task {
                        await orchestrator.refreshAvailability()
                        await boardModel.refresh(serviceRunning: bridgeServiceRunning)
                    }
                } else if showingFederation {
                    ScrollView {
                        OWNFederationHubView(
                            federation: federationModel,
                            bridgeModel: geminiBridgeModel,
                            boardModel: boardModel,
                            onOpenCloudSettings: { selectDestination(.geminiBridge) }
                        )
                        .padding(.horizontal, WorkspaceStyle.gutter)
                        .padding(.top, 20)
                        .padding(.bottom, 22)
                    }
                    .workspaceScrollEdges()
                    .task { await geminiBridgeModel.refresh() }
                } else if showingProjects {
                    ScrollView {
                        OWNProjectsHubView(
                            boardModel: boardModel,
                            discovery: projectDiscovery,
                            worktrees: worktrees,
                            manualProjects: model.projects,
                            activeAgents: model.agentActivities,
                            onOpenProjectOnBoard: { projectID in
                                boardProjectFilter = .project(projectID)
                                selectDestination(.board)
                            }
                        )
                        .padding(.horizontal, WorkspaceStyle.gutter)
                        .padding(.top, 20)
                        .padding(.bottom, 22)
                    }
                    .workspaceScrollEdges()
                    .task {
                        await geminiBridgeModel.refresh()
                        await boardModel.refresh(serviceRunning: bridgeServiceRunning)
                    }
                } else if showingRuns {
                    ScrollView {
                        OWNRunsHubView(
                            boardModel: boardModel,
                            orchestrator: orchestrator,
                            runtimeRegistry: runtimeRegistry,
                            serviceRunning: bridgeServiceRunning,
                            onSelectTask: { taskID in
                                selectedBoardTaskID = taskID
                                selectDestination(.board)
                            }
                        )
                        .padding(.horizontal, WorkspaceStyle.gutter)
                        .padding(.top, 20)
                        .padding(.bottom, 22)
                    }
                    .workspaceScrollEdges()
                    .task {
                        await geminiBridgeModel.refresh()
                        await boardModel.refresh(serviceRunning: bridgeServiceRunning)
                        if let identity = boardModel.identity, boardModel.isOnline {
                            let observations = await Task.detached(priority: .utility) {
                                OWNRuntimeProcessInventory.scanVerified()
                            }.value
                            if let observations {
                                let projects = model.projects
                                let workspaces = await Task.detached(priority: .utility) {
                                    OWNRuntimeWorkspaceInventory.read(projects: projects, observations: observations)
                                }.value
                                runtimeRegistry.replace(
                                    deviceID: identity.deviceID,
                                    boardIdentity: identity,
                                    processes: observations,
                                    workspaces: workspaces,
                                    bridgeActivity: boardModel.activity,
                                    verifiedBridgeRunning: bridgeServiceRunning,
                                    board: boardModel.board,
                                    boardVerifiedCurrent: boardModel.isOnline,
                                    observedAt: Date()
                                )
                            }
                        }
                    }
                } else if showingSettings {
                    PreferencesView(addProjectAction: addProjectAction.map { open in { open(nil) } })
                } else if showingGeminiBridge {
                    ScrollView {
                        OWNCloudHubView(
                            bridgeModel: geminiBridgeModel,
                            boardModel: boardModel
                        )
                        .padding(.horizontal, WorkspaceStyle.gutter)
                        .padding(.top, 4)
                        .padding(.bottom, 22)
                    }
                    .workspaceScrollEdges()
                    .task {
                        await geminiBridgeModel.refresh()
                        await boardModel.refresh(serviceRunning: bridgeServiceRunning)
                    }
                } else if showingSpending {
                    ScrollView {
                        SpendingView(model: operationsModel)
                            .padding(.horizontal, WorkspaceStyle.gutter)
                            .padding(.top, 4)
                            .padding(.bottom, 22)
                    }
                    .workspaceScrollEdges()
                } else if showingOperations {
                    ScrollView {
                        OperationsView(
                            model: operationsModel,
                            section: .constant(.workspace),
                            openRuntimeSection: { mode in
                                if model.processViewMode == mode { model.refresh() }
                                selectDestination(WorkspaceDestination(processMode: mode))
                            }
                        )
                        .environmentObject(model)
                        .padding(.horizontal, WorkspaceStyle.gutter)
                        .padding(.top, 4)
                        .padding(.bottom, 22)
                    }
                    .workspaceScrollEdges()
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            if model.processViewMode == .agents, FeatureFlags.sessionRecovery {
                                SessionRecoveryView()
                                    .padding(.bottom, 10)
                            }
                            if let error = model.lastError {
                                DSBanner(message: error, tone: .negative)
                                    .padding(.bottom, DSTokens.Space.lg)
                            }
                            content
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: Bool.self) { geometry in
                            geometry.size.width >= AgentObservationRow.pidColumnThreshold
                        } action: { fits in
                            showAgentPIDColumn = fits
                        }
                        .padding(.horizontal, WorkspaceStyle.gutter)
                        .padding(.top, 4)
                        .padding(.bottom, 20)
                    }
                    .workspaceScrollEdges()
                    .id(model.processViewMode)
                    workspaceFooter
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .ignoresSafeArea(.container, edges: .top)
        .foregroundStyle(WorkspaceStyle.ink)
        .alert(L("Interrupt this command?"), isPresented: $confirmingInterrupt, presenting: interruptTarget) { item in
            Button(L("Cancel"), role: .cancel) {}
            Button(L("Interrupt"), role: .destructive) { model.stopAgent(item) }
        } message: { item in
            if let pid = item.pid {
                Text(LF("Requests a stop for %@ (PID %lld) and its verified child processes. Unsaved output may be lost.", item.title, Int64(pid)))
            }
        }
        .sheet(item: $model.activeCascadePlan) { plan in
            CascadeStopSheet(
                plan: plan,
                onConfirm: { model.executeCascadeStop(plan) },
                onCancel: { model.activeCascadePlan = nil }
            )
        }
        .modifier(OWNTranslationDownloadHost(localizer: localizer))
        .screenBoundedPanel(.processes)
        .onAppear { applyRequestedDestination(model.requestedDestination) }
        .onChange(of: model.requestedDestination) { destination in
            applyRequestedDestination(destination)
        }
    }

    private func selectDestination(_ selected: WorkspaceDestination) {
        searchFocused = false
        if selected == .geminiBridge && destination != selected { connectorSelection = .managedGemini }
        if let mode = selected.processMode, model.processViewMode != mode { model.processViewMode = mode }
        destination = selected
    }

    private func applyRequestedDestination(_ selected: WorkspaceDestination?) {
        guard let selected else { return }
        selectDestination(selected)
        model.requestedDestination = nil
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(L(showingSettings ? "Settings" : showingGeminiBridge ? "Cloud & Bridge" : showingSpending ? "Spending" : showingOperations ? "Workspace" : workspaceTitle))
                    .font(.system(size: 18, weight: .semibold))
                    .tracking(-0.25)
                    .foregroundStyle(WorkspaceStyle.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .accessibilityAddTraits(.isHeader)

                if let countText = headerCountText {
                    Text(verbatim: countText)
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if showingGeminiBridge {
                ConnectorsRefreshButton(
                    bridgeModel: geminiBridgeModel,
                    profilesModel: connectorProfilesModel,
                    selection: connectorSelection
                )
            } else if showingSpending {
                SpendingHeaderActions(model: operationsModel)
            } else if showingOperations {
                if operationsModel.busy {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(L("Reading…"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                    }
                    .accessibilityLabel(L("Reading…"))
                }
            } else if !showingSettings {
                if !showingOperations && model.processViewMode == .activity {
                    WorkspaceSegmentedControl(
                        options: ActivityDisplayStyle.allCases,
                        selection: $activityDisplayStyle,
                        title: { L($0.rawValue) },
                        horizontalPadding: 9,
                        height: 24,
                        trackColor: WorkspaceStyle.surfaceRail,
                        activeColor: WorkspaceStyle.selected
                    )
                    .fixedSize()
                }
                filterField
                refreshButton
            }
        }
        .padding(.horizontal, WorkspaceStyle.gutter)
        .padding(.top, 20)
        .padding(.bottom, 14)
    }

    private var headerCountText: String? {
        if showingSpending || showingGeminiBridge {
            return nil
        }
        guard !showingSettings && !showingOperations, model.activeScanCompletedAt != nil else { return nil }
        switch model.processViewMode {
        case .agents:
            let count = filteredAgents.filter { $0.kind == .work }.count
            return count > 0 ? "\(count) \(count == 1 ? "command" : "commands")" : nil
        case .dev:
            let count = model.processes.count
            return count > 0 ? "\(count) \(count == 1 ? "server" : "servers")" : nil
        case .all:
            let count = model.processes.count
            return count > 0 ? "\(count) listening" : nil
        case .activity:
            let count = model.graphSnapshot.totalTrackedProcesses > 0
                ? model.graphSnapshot.totalTrackedProcesses
                : model.activityProcesses.count
            return count > 0 ? "\(count) tracked" : nil
        }
    }

    private var workspaceFooter: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 8)
            if model.processViewMode == .agents,
               model.agentActivities.contains(where: { $0.kind == .unavailable }) {
                Text(L("Scan unavailable"))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
            } else if let completed = model.activeScanCompletedAt {
                TimelineView(.periodic(from: completed, by: 1)) { context in
                    let seconds = Int(max(0, context.date.timeIntervalSince(completed)))
                    let duration = seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m"
                    Text(LF("Scanned %@ ago", duration))
                }
                .foregroundStyle(WorkspaceStyle.subtleInk)
                .help(L("Time since the last scan for this view"))
                .accessibilityIdentifier("workspace.scan-age")
            } else {
                Text(L("Not yet scanned"))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
            }
            Button { model.toggleWorkspaceScanPause() } label: {
                Image(systemName: model.isWorkspaceScanPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(model.isWorkspaceScanPaused ? WorkspaceStyle.ink : WorkspaceStyle.mutedInk)
                    .frame(width: 26, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(WorkspaceButton(selected: model.isWorkspaceScanPaused, restingFill: true, cornerRadius: 7))
            .accessibilityLabel(L(model.isWorkspaceScanPaused ? "Resume auto-scan" : "Pause auto-scan"))
            .accessibilityIdentifier("workspace.scan-toggle")
            .help(L(model.isWorkspaceScanPaused ? "Resume auto-scan" : "Pause auto-scan"))
        }
        .font(.system(size: 11.5).monospacedDigit())
        .lineLimit(1)
        .padding(.horizontal, WorkspaceStyle.gutter)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private var navigationAnchor: String {
        if showingBoard { return "board" }
        if showingChat { return "chat" }
        if showingProjects { return "projects" }
        if showingRuns { return "runs" }
        if showingFederation { return "federation" }
        if showingSettings { return "settings" }
        if showingGeminiBridge { return "remote-access" }
        if showingSpending { return "spending" }
        if showingOperations { return "workspace" }
        return "process-" + model.processViewMode.rawValue
    }

    private var navigation: some View {
        GeometryReader { geometry in
            // Window controls occupy a fixed region above the scroll viewport.
            // Keeping the top/bottom insets outside the scroll means a short
            // window never places a navigation row under the traffic lights.
            let railWidth = geometry.size.width
            let topInset: CGFloat = 38
            let bottomInset: CGFloat = 12
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    navigationItems(contentWidth: max(0, railWidth - 20))
                        .frame(minHeight: max(0, geometry.size.height - topInset - bottomInset), alignment: .topLeading)
                }
                .workspaceScrollEdges()
                .onAppear { proxy.scrollTo(navigationAnchor) }
                .onChange(of: navigationAnchor) { anchor in proxy.scrollTo(anchor) }
                .onChange(of: geometry.size.height) { _ in proxy.scrollTo(navigationAnchor) }
            }
            .padding(.top, topInset)
            .padding(.bottom, bottomInset)
        }
        .frame(width: 204)
        .frame(maxHeight: .infinity)
        .modifier(WorkspaceRail())
    }

    private func navigationItems(contentWidth: CGFloat) -> some View {
        let activeRunCount = orchestrator.activeRuns.count
        let needsYouCount = boardModel.board?.tasks.filter {
            let st = $0.resolvedStage()
            return st == .review || st == .blocked
        }.count ?? 0
        let trackedProjects = projectDiscovery.trackedProjects

        return VStack(alignment: .leading, spacing: 3) {
            // OWN Brand Header
            HStack(spacing: 8) {
                Text("OWN")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .tracking(1.1)
                    .foregroundStyle(WorkspaceStyle.ink)
                Circle()
                    .fill(boardModel.isOnline ? WorkspaceStyle.positive : WorkspaceStyle.caution)
                    .frame(width: 6, height: 6)
                    .help(L(boardModel.isOnline ? "Local Meta-Harness Online" : "Offline"))
                Spacer()
                if activeRunCount > 0 {
                    Text("\(activeRunCount) \(L("Live").lowercased())")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.accentBlue)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(WorkspaceStyle.accentBlue.opacity(0.14), in: Capsule())
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)

            // Primary OWN Meta-Harness Core
            Button {
                boardProjectFilter = .all
                selectDestination(.board)
            } label: {
                navLabel(
                    needsYouCount > 0 ? "\(L("Board")) (\(needsYouCount))" : L("Board"),
                    symbol: "rectangle.3.group",
                    shortcut: "⌘1",
                    selected: showingBoard && boardProjectFilter == .all,
                    iconTint: needsYouCount > 0 ? WorkspaceStyle.caution : nil
                )
            }
            .buttonStyle(WorkspaceButton(selected: showingBoard && boardProjectFilter == .all))
            .keyboardShortcut("1", modifiers: .command)
            .help(L("Kanban Board (⌘1)"))
            .accessibilityIdentifier("workspace.board-tab")
            .id("board")

            Button { selectDestination(.chat) } label: {
                navLabel(L("Giga-Chat"), symbol: "bubble.left.and.text.bubble.right", shortcut: "⌘2", selected: showingChat)
            }
            .buttonStyle(WorkspaceButton(selected: showingChat))
            .keyboardShortcut("2", modifiers: .command)
            .help(L("Direct Multi-Provider Chat (⌘2)"))
            .accessibilityIdentifier("workspace.chat-tab")
            .id("chat")

            Button { selectDestination(.runs) } label: {
                navLabel(
                    activeRunCount > 0 ? "\(L("Sessions")) (\(activeRunCount))" : L("Sessions"),
                    symbol: "bolt.circle",
                    shortcut: "⌘3",
                    selected: showingRuns,
                    iconTint: activeRunCount > 0 ? WorkspaceStyle.accentBlue : nil
                )
            }
            .buttonStyle(WorkspaceButton(selected: showingRuns))
            .keyboardShortcut("3", modifiers: .command)
            .help(L("Live Runs & Discovered Chats (⌘3)"))
            .accessibilityIdentifier("workspace.runs-tab")
            .id("runs")

            Button { selectDestination(.federation) } label: {
                navLabel(L("Federation"), symbol: "point.3.connected.trianglepath.dotted", shortcut: "⌘4", selected: showingFederation)
            }
            .buttonStyle(WorkspaceButton(selected: showingFederation))
            .keyboardShortcut("4", modifiers: .command)
            .help(L("MCP & Skills Auto-Bridge (⌘4)"))
            .accessibilityIdentifier("workspace.federation-tab")
            .id("federation")

            Button { selectDestination(.projects) } label: {
                navLabel(L("Projects"), symbol: "folder.badge.gearshape", shortcut: "⌘5", selected: showingProjects)
            }
            .buttonStyle(WorkspaceButton(selected: showingProjects))
            .keyboardShortcut("5", modifiers: .command)
            .help(L("Projects & APFS Smart Worktrees (⌘5)"))
            .accessibilityIdentifier("workspace.projects-tab")
            .id("projects")

            // Quick-Switch Tracked Projects directly in Rail
            if !trackedProjects.isEmpty {
                WorkspaceSeparator()
                    .padding(.vertical, 8)
                    .padding(.horizontal, 4)

                HStack {
                    Text(L("Projects"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                    Spacer()
                    Button { selectDestination(.projects) } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                    .buttonStyle(.plain)
                    .help(L("Discover more repositories"))
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 2)

                ForEach(trackedProjects.prefix(6)) { proj in
                    let isSelectedProject: Bool = {
                        guard showingBoard, let pid = proj.trackedProjectID else { return false }
                        return boardProjectFilter == .project(pid)
                    }()
                    Button {
                        if let pid = proj.trackedProjectID {
                            boardProjectFilter = .project(pid)
                            selectDestination(.board)
                        } else {
                            selectDestination(.projects)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "folder")
                                .font(.system(size: 11))
                                .foregroundStyle(isSelectedProject ? WorkspaceStyle.accentBlue : WorkspaceStyle.subtleInk)
                                .frame(width: 15)
                            Text(verbatim: proj.name)
                                .font(.system(size: 12, weight: isSelectedProject ? .semibold : .regular))
                                .foregroundStyle(isSelectedProject ? WorkspaceStyle.ink : WorkspaceStyle.inkPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            if proj.dirtyFileCount > 0 {
                                Circle()
                                    .fill(WorkspaceStyle.caution)
                                    .frame(width: 5, height: 5)
                            }
                        }
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    }
                    .buttonStyle(WorkspaceButton(selected: isSelectedProject))
                }
            }

            WorkspaceSeparator()
                .padding(.vertical, 8)
                .padding(.horizontal, 4)

            // Quiet Collapsed-by-Default System & Cloud Tools
            Button { showToolsNav.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: showToolsNav ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                        .frame(width: 12)
                    Text(L("System & Cloud"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showToolsNav {
                Button {
                    selectDestination(.geminiBridge)
                } label: {
                    navLabel(
                        L("Cloud & Bridge"),
                        symbol: "cloud",
                        shortcut: "⌘6",
                        selected: showingGeminiBridge,
                        iconTint: GeminiBridgePresentation.color(for: geminiBridgeModel.snapshot.state)
                    )
                }
                .buttonStyle(WorkspaceButton(selected: showingGeminiBridge))
                .keyboardShortcut("6", modifiers: .command)
                .accessibilityIdentifier("workspace.gemini-bridge-tab")
                .id("remote-access")

                ForEach([ProcessViewMode.dev, .all, .activity, .agents]) { mode in
                    let selected = destination == WorkspaceDestination(processMode: mode)
                    let route = navigationRoute(for: mode)
                    Button {
                        selectDestination(WorkspaceDestination(processMode: mode))
                    } label: {
                        navLabel(L(mode.title), symbol: route.symbol, selected: selected)
                    }
                    .buttonStyle(WorkspaceButton(selected: selected))
                    .accessibilityIdentifier("workspace.\(mode.rawValue)-tab")
                    .id("process-" + mode.rawValue)
                }

                Button { selectDestination(.operations) } label: {
                    navLabel(L("Git & CI"), symbol: "arrow.triangle.branch", selected: showingOperations)
                }
                .buttonStyle(WorkspaceButton(selected: showingOperations))
                .id("workspace")

                Button { selectDestination(.spending) } label: {
                    navLabel(L("Spending"), symbol: showingSpending ? "chart.pie.fill" : "chart.pie", selected: showingSpending)
                }
                .buttonStyle(WorkspaceButton(selected: showingSpending))
                .id("spending")
            }

            Spacer(minLength: 12)

            SidebarResourceCard(resources: model.systemResources) {
                showToolsNav = true
                selectDestination(.activity)
            }
            .padding(.bottom, 6)

            Button {
                selectDestination(showingSettings ? .board : .settings)
            } label: {
                navLabel(
                    L("Settings"),
                    symbol: showingSettings ? "gearshape.fill" : "gearshape",
                    shortcut: "⌘,",
                    selected: showingSettings
                )
            }
            .buttonStyle(WorkspaceButton(selected: showingSettings))
            .help(L("Settings (⌘,)"))
            .accessibilityIdentifier("workspace.settings")
            .id("settings")
            .keyboardShortcut(",", modifiers: .command)
        }
        .frame(width: contentWidth, alignment: .leading)
        .padding(.horizontal, 10)
    }

    private func navLabel(_ title: String, symbol: String, shortcut: String? = nil, selected: Bool, iconTint: Color? = nil) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(iconTint ?? (selected ? WorkspaceStyle.ink : WorkspaceStyle.mutedInk))
                .frame(width: 17)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? WorkspaceStyle.ink : WorkspaceStyle.inkPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            if let shortcut {
                Spacer(minLength: 0)
                Text(verbatim: shortcut)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(selected ? WorkspaceStyle.mutedInk : WorkspaceStyle.subtleInk)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
    }

    private func navigationRoute(for mode: ProcessViewMode) -> (symbol: String, key: KeyEquivalent, hint: String) {
        switch mode {
        case .dev: ("chevron.left.forwardslash.chevron.right", "5", "⌘5")
        case .all: ("network", "6", "⌘6")
        case .activity: ("waveform.path", "7", "⌘7")
        case .agents: ("terminal", "9", "⌘9")
        }
    }

    private var refreshButton: some View {
        Button { model.refresh() } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceButton(restingFill: true))
        .keyboardShortcut("r", modifiers: .command)
        .accessibilityLabel("Refresh")
        .help("Refresh (⌘R)")
    }

    private var workspaceTitle: String {
        switch model.processViewMode {
        case .agents: "Agent activity"
        case .dev: "Development servers"
        case .all: "Listening ports"
        case .activity: "Resource activity"
        }
    }

    private var filterScope: (prompt: String, label: String, help: String) {
        switch model.processViewMode {
        case .agents:
            (L("Project or PID"), L("Filter agents"), L("Filter by project, command, provider, or PID (⌘F)"))
        case .dev, .all:
            (L("Port, host, or PID"), L("Filter listening processes"), L("Filter by project, framework, host, URL, port, or PID (⌘F)"))
        case .activity:
            (L("App or PID"), L("Filter resource activity"), L("Filter by app, process type, or any PID (⌘F)"))
        }
    }

    private var filterField: some View {
        let scope = filterScope
        return WorkspaceFilterField(
            query: Binding(get: { query }, set: { query = $0 }),
            focus: $searchFocused,
            prompt: scope.prompt,
            label: scope.label,
            identifier: "workspace.filter",
            height: 32,
            clearsOnEscape: true
        )
        // A list column appearing/disappearing must not shift header controls.
        .frame(width: 184)
        .background {
            Button("") { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .focusable(false)
                .accessibilityHidden(true)
        }
        .help(scope.help)
    }

    // Each view owns its filter; switching views never focuses the field or
    // makes the user retype a process ID on the way back.
    private var query: String {
        get { searchByMode[model.processViewMode] ?? "" }
        nonmutating set { searchByMode[model.processViewMode] = newValue }
    }

    private var filterTokens: [Substring] {
        query.split(whereSeparator: { $0.isWhitespace || $0 == "·" })
    }

    /// Search attributes the workspace shows or copies, never raw command arguments.
    private func filter<Row>(_ rows: [Row], text: (Row) -> [String], numbers: (Row) -> [Int]) -> [Row] {
        let tokens = filterTokens
        guard !tokens.isEmpty else { return rows }
        return rows.filter { row in
            let fields = text(row)
            let identifiers = numbers(row)
            return tokens.allSatisfy { token in
                if let number = Int(token) { return identifiers.contains(number) }
                return fields.contains { $0.localizedStandardContains(String(token)) }
            }
        }
    }

    private var filteredAgents: [AgentActivity] {
        filter(model.agentActivities, text: { row in
            [row.title, row.detail, row.kind.title, row.project ?? "", row.toolContext ?? "",
             row.provider?.title ?? "", row.parentName ?? "", row.projectFolder ?? ""]
        }, numbers: { row in
            row.memberPIDs.map(Int.init) + (row.pid.map { [Int($0)] } ?? [])
        })
    }

    @ViewBuilder private var content: some View {
        if let message = model.activeLocalActionMessage {
            Text(verbatim: message)
                .font(.system(size: 12.5))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    WorkspaceStyle.surfaceL2,
                    in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous)
                )
                .padding(.bottom, 12)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("workspace.process-action-status")
        }
        if model.activeScanCompletedAt == nil {
            HStack(spacing: 8) {
                if !model.isWorkspaceScanPaused {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                }
                Text(model.isWorkspaceScanPaused ? "Auto-scan paused" : "Scanning this Mac…")
                    .font(.callout)
            }
            .foregroundStyle(WorkspaceStyle.mutedInk)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                WorkspaceStyle.surfaceL2,
                in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
            )
            .accessibilityIdentifier("workspace.scanning")
        } else {
            switch model.processViewMode {
            case .agents:
                agentList
            case .activity:
                if !model.graphSnapshot.anomalies.isEmpty && filterTokens.isEmpty {
                    SmartSignalsStrip(anomalies: model.graphSnapshot.anomalies) { anomaly in
                        model.handleAnomaly(anomaly)
                    }
                }
                if activityDisplayStyle == .tree && !model.graphSnapshot.roots.isEmpty {
                    processGraphTree
                } else {
                    let all = model.activityProcesses
                    let items = filter(all, text: { [$0.name, $0.kind.title, $0.detail] },
                                       numbers: { $0.targetPIDs.map(Int.init) })
                    if all.isEmpty { EmptyStateView() }
                    else if items.isEmpty { noMatches }
                    else { activityTable(items) }
                }
            case .dev, .all:
                let all = model.processes
                let items = filter(all, text: { row in
                    [row.name, row.kind.title, row.framework, row.cwd ?? "", row.host, row.urlString]
                }, numbers: { [$0.port, Int($0.pid)] })
                if all.isEmpty { EmptyStateView() }
                else if items.isEmpty { noMatches }
                else { processTable(items, title: model.processViewMode == .dev ? "Server" : "Process") }
            }
        }
    }

    private func toggleProcessSort(_ key: ProcessSortKey) {
        if processSortKey == key {
            processSortAscending.toggle()
        } else {
            processSortKey = key
            processSortAscending = (key == .name || key == .port)
        }
    }

    private func sortedProcesses(_ items: [DevProcess]) -> [DevProcess] {
        items.sorted { lhs, rhs in
            let asc = processSortAscending
            switch processSortKey {
            case .name:
                let cmp = lhs.name.localizedStandardCompare(rhs.name)
                if cmp != .orderedSame { return asc ? cmp == .orderedAscending : cmp == .orderedDescending }
                return lhs.port < rhs.port
            case .port:
                if lhs.port != rhs.port { return asc ? lhs.port < rhs.port : lhs.port > rhs.port }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .cpu:
                if lhs.resources.cpuPercent != rhs.resources.cpuPercent {
                    return asc ? lhs.resources.cpuPercent < rhs.resources.cpuPercent : lhs.resources.cpuPercent > rhs.resources.cpuPercent
                }
                return lhs.resources.memoryBytes > rhs.resources.memoryBytes
            case .ram:
                if lhs.resources.memoryBytes != rhs.resources.memoryBytes {
                    return asc ? lhs.resources.memoryBytes < rhs.resources.memoryBytes : lhs.resources.memoryBytes > rhs.resources.memoryBytes
                }
                return lhs.port < rhs.port
            }
        }
    }

    private func processTable(_ items: [DevProcess], title: String) -> some View {
        let sorted = sortedProcesses(items)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: ProcessRow.columnSpacing) {
                WorkspaceSortHeaderButton(
                    title: title,
                    active: processSortKey == .name,
                    ascending: processSortAscending,
                    alignment: .leading
                ) { toggleProcessSort(.name) }
                Spacer(minLength: 0)
                WorkspaceSortHeaderButton(
                    title: "Port",
                    active: processSortKey == .port,
                    ascending: processSortAscending
                ) { toggleProcessSort(.port) }
                .frame(width: ProcessRow.portWidth, alignment: .trailing)
                WorkspaceSortHeaderButton(
                    title: "CPU",
                    active: processSortKey == .cpu,
                    ascending: processSortAscending
                ) { toggleProcessSort(.cpu) }
                .frame(width: ProcessRow.cpuWidth, alignment: .trailing)
                WorkspaceSortHeaderButton(
                    title: "RAM",
                    active: processSortKey == .ram,
                    ascending: processSortAscending
                ) { toggleProcessSort(.ram) }
                .frame(width: ProcessRow.ramWidth, alignment: .trailing)
                Text("Actions")
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                    .frame(width: WorkspaceRowActionMetrics.width, alignment: .center)
            }
            .font(.system(size: 11.5, weight: .medium))
            .padding(.horizontal, 10)
            .padding(.bottom, 8)

            WorkspaceSeparator()

            VStack(spacing: 0) {
                ForEach(Array(sorted.enumerated()), id: \.element.id) { index, process in
                    ProcessRow(
                        process: process,
                        usesDirectActions: true,
                        configureRestart: { addProjectAction?($0) }
                    )
                    if index + 1 < sorted.count {
                        WorkspaceSeparator().padding(.leading, 44)
                    }
                }
            }
        }
    }

    private var activityTreeOrder: ProcessTreeSortOrder {
        switch activitySortKey {
        case .name: .name
        case .port: .ports
        case .cpu: .cpu
        case .ram: .ram
        }
    }

    private struct FlattenedTreeItem: Identifiable {
        var id: Int32 { node.pid }
        let node: ProcessNode
        let depth: Int
    }

    private func flattenedGraphRows() -> [FlattenedTreeItem] {
        let tokens = filterTokens
        let order = activityTreeOrder
        let roots = model.graphSnapshot.sortedRoots(by: order, ascending: activitySortAscending)

        func matches(_ node: ProcessNode) -> Bool {
            guard !tokens.isEmpty else { return true }
            return tokens.allSatisfy { token in
                let text = String(token)
                if let num = Int(text) {
                    return node.pid == num || node.listeningPorts.contains(where: { $0.port == num })
                }
                return [node.name, node.role.title, node.workspaceName ?? "", node.framework ?? ""].contains {
                    $0.localizedStandardContains(text)
                }
            }
        }

        func subtreeMatches(_ node: ProcessNode) -> Bool {
            matches(node) || node.children.contains(where: subtreeMatches)
        }

        var rows: [FlattenedTreeItem] = []
        func walk(_ node: ProcessNode, depth: Int) {
            if !tokens.isEmpty && !subtreeMatches(node) { return }
            rows.append(FlattenedTreeItem(node: node, depth: depth))
            let autoExpand = !tokens.isEmpty && node.children.contains(where: subtreeMatches)
            if autoExpand || model.expandedPIDs.contains(node.pid) {
                for child in node.sortedChildren(by: order, ascending: activitySortAscending) {
                    walk(child, depth: depth + 1)
                }
            }
        }
        for root in roots { walk(root, depth: 0) }
        return rows
    }

    @ViewBuilder private var processGraphTree: some View {
        let rows = flattenedGraphRows()
        if rows.isEmpty {
            noMatches
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: ProcessTreeRowView.columnSpacing) {
                    WorkspaceSortHeaderButton(
                        title: "Process tree",
                        active: activitySortKey == .name,
                        ascending: activitySortAscending,
                        alignment: .leading
                    ) { toggleActivitySort(.name) }
                    Spacer(minLength: 0)
                    WorkspaceSortHeaderButton(
                        title: "Ports",
                        active: activitySortKey == .port,
                        ascending: activitySortAscending
                    ) { toggleActivitySort(.port) }
                    .frame(width: ProcessTreeRowView.portsWidth, alignment: .trailing)
                    WorkspaceSortHeaderButton(
                        title: "CPU",
                        active: activitySortKey == .cpu,
                        ascending: activitySortAscending
                    ) { toggleActivitySort(.cpu) }
                    .frame(width: ProcessTreeRowView.cpuWidth, alignment: .trailing)
                    WorkspaceSortHeaderButton(
                        title: "RAM",
                        active: activitySortKey == .ram,
                        ascending: activitySortAscending
                    ) { toggleActivitySort(.ram) }
                    .frame(width: ProcessTreeRowView.ramWidth, alignment: .trailing)
                    Text("Action")
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                        .frame(width: ProcessTreeRowView.actionWidth, alignment: .center)
                }
                .font(.system(size: 11.5, weight: .medium))
                .padding(.horizontal, 10)
                .padding(.bottom, 8)

                WorkspaceSeparator()

                LazyVStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                        let isExpanded = model.expandedPIDs.contains(item.node.pid)
                            || (!filterTokens.isEmpty && item.node.hasChildren)
                        ProcessTreeRowView(
                            node: item.node,
                            depth: item.depth,
                            isExpanded: isExpanded,
                            isHighlighted: model.highlightedPID == item.node.pid,
                            pendingAction: model.pendingLocalActions[item.node.pid],
                            onToggleExpand: { model.toggleExpanded(pid: item.node.pid) },
                            onPortClick: { port in model.navigateToPort(port) },
                            onWorkspaceClick: { path in model.navigateToWorkspace(path: path) },
                            onRequestStop: { node in model.requestCascadeStop(pid: node.pid) }
                        )
                        if index + 1 < rows.count {
                            WorkspaceSeparator().padding(.leading, item.depth == 0 ? 52 : 68)
                        }
                    }
                }
            }
        }
    }

    private func toggleActivitySort(_ key: ActivitySortKey) {
        if activitySortKey == key {
            activitySortAscending.toggle()
        } else {
            activitySortKey = key
            activitySortAscending = (key == .name || key == .port)
        }
    }

    private func sortedActivity(_ items: [ActivityProcess]) -> [ActivityProcess] {
        items.sorted { lhs, rhs in
            let asc = activitySortAscending
            switch activitySortKey {
            case .name:
                let cmp = lhs.name.localizedStandardCompare(rhs.name)
                if cmp != .orderedSame { return asc ? cmp == .orderedAscending : cmp == .orderedDescending }
                return lhs.resources.memoryBytes > rhs.resources.memoryBytes
            case .port:
                return lhs.resources.memoryBytes > rhs.resources.memoryBytes
            case .cpu:
                if lhs.resources.cpuPercent != rhs.resources.cpuPercent {
                    return asc ? lhs.resources.cpuPercent < rhs.resources.cpuPercent : lhs.resources.cpuPercent > rhs.resources.cpuPercent
                }
                return lhs.resources.memoryBytes > rhs.resources.memoryBytes
            case .ram:
                if lhs.resources.memoryBytes != rhs.resources.memoryBytes {
                    return asc ? lhs.resources.memoryBytes < rhs.resources.memoryBytes : lhs.resources.memoryBytes > rhs.resources.memoryBytes
                }
                return lhs.resources.cpuPercent > rhs.resources.cpuPercent
            }
        }
    }

    private func activityTable(_ items: [ActivityProcess]) -> some View {
        let sorted = sortedActivity(items)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: ActivityProcessRow.columnSpacing) {
                WorkspaceSortHeaderButton(
                    title: "Process",
                    active: activitySortKey == .name,
                    ascending: activitySortAscending,
                    alignment: .leading
                ) { toggleActivitySort(.name) }
                Spacer(minLength: 0)
                WorkspaceSortHeaderButton(
                    title: "CPU",
                    active: activitySortKey == .cpu,
                    ascending: activitySortAscending
                ) { toggleActivitySort(.cpu) }
                .frame(width: ActivityProcessRow.cpuWidth, alignment: .trailing)
                WorkspaceSortHeaderButton(
                    title: "RAM",
                    active: activitySortKey == .ram,
                    ascending: activitySortAscending
                ) { toggleActivitySort(.ram) }
                .frame(width: ActivityProcessRow.ramWidth, alignment: .trailing)
                Text("Action")
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                    .frame(width: ActivityProcessRow.actionWidth, alignment: .center)
            }
            .font(.system(size: 11.5, weight: .medium))
            .padding(.horizontal, 10)
            .padding(.bottom, 8)

            WorkspaceSeparator()

            VStack(spacing: 0) {
                ForEach(Array(sorted.enumerated()), id: \.element.id) { index, item in
                    ActivityProcessRow(process: item)
                    if index + 1 < sorted.count {
                        WorkspaceSeparator().padding(.leading, 44)
                    }
                }
            }
        }
    }

    @ViewBuilder private var agentList: some View {
        let rows = filteredAgents
        let work = rows.filter { $0.kind == .work }
        let services = rows.filter { $0.kind == .service || $0.kind == .host }
        let unavailable = model.agentActivities.first { $0.kind == .unavailable }

        if let message = model.agentActionMessage {
            Text(verbatim: message)
                .font(.system(size: 12.5))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    WorkspaceStyle.surfaceL2,
                    in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous)
                )
                .padding(.bottom, 12)
                .accessibilityIdentifier("agents.action-status")
        }

        if let unavailable {
            agentScanState(unavailable.title, detail: unavailable.detail, symbol: "exclamationmark.circle")
        } else if !filterTokens.isEmpty && rows.isEmpty && !model.agentActivities.isEmpty {
            noMatches
        } else {
            VStack(alignment: .leading, spacing: 18) {
                if !work.isEmpty {
                    agentSection("Local commands", rows: work, showColumns: true)
                } else if filterTokens.isEmpty || model.agentActivities.isEmpty {
                    agentScanState("No local agent commands detected", detail: "Cloud jobs aren’t shown here.", symbol: "terminal")
                }
                if !services.isEmpty {
                    agentSection("Runtimes and services", rows: services, showColumns: work.isEmpty)
                }
            }
        }
    }

    private func agentScanState(_ title: String, detail: String, symbol: String) -> some View {
        DSEmptyState(title, detail: detail, symbol: symbol, layout: .inline)
    }

    private func toggleAgentSort(_ key: AgentSortKey) {
        if agentSortKey == key {
            agentSortAscending.toggle()
        } else {
            agentSortKey = key
            agentSortAscending = (key == .name)
        }
    }

    private func agentSection(_ title: String, rows: [AgentActivity], showColumns: Bool) -> some View {
        let sorted = sortedAgents(rows)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: AgentObservationRow.columnSpacing) {
                if showColumns {
                    WorkspaceSortHeaderButton(
                        title: title,
                        active: agentSortKey == .name,
                        ascending: agentSortAscending,
                        alignment: .leading
                    ) { toggleAgentSort(.name) }
                    .font(.system(size: 12.5, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                } else {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 0)
                if showColumns {
                    WorkspaceSortHeaderButton(
                        title: "RAM",
                        active: agentSortKey == .ram,
                        ascending: agentSortAscending
                    ) { toggleAgentSort(.ram) }
                    .frame(width: AgentObservationRow.ramWidth, alignment: .trailing)
                    if showAgentPIDColumn {
                        WorkspaceSortHeaderButton(
                            title: "PID",
                            active: agentSortKey == .pid,
                            ascending: agentSortAscending
                        ) { toggleAgentSort(.pid) }
                        .frame(width: AgentObservationRow.pidWidth, alignment: .trailing)
                    }
                    Text("Actions")
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                        .frame(width: WorkspaceRowActionMetrics.width)
                }
            }
            .font(.system(size: 11.5, weight: .medium))
            .padding(.horizontal, 10)
            .padding(.bottom, 8)

            WorkspaceSeparator()

            VStack(spacing: 0) {
                ForEach(Array(sorted.enumerated()), id: \.element.id) { index, item in
                    let interrupting = model.stoppingAgentIDs.contains(item.id)
                    AgentObservationRow(
                        item: item,
                        interrupting: interrupting,
                        showPIDColumn: showAgentPIDColumn
                    ) {
                        interruptTarget = item
                        confirmingInterrupt = true
                    }
                    if index + 1 < sorted.count {
                        WorkspaceSeparator().padding(.leading, 44)
                    }
                }
            }
        }
    }

    private func sortedAgents(_ rows: [AgentActivity]) -> [AgentActivity] {
        rows.sorted { lhs, rhs in
            let asc = agentSortAscending
            switch agentSortKey {
            case .name:
                let cmp = lhs.title.localizedStandardCompare(rhs.title)
                if cmp != .orderedSame { return asc ? cmp == .orderedAscending : cmp == .orderedDescending }
                return (lhs.memoryBytes ?? 0) > (rhs.memoryBytes ?? 0)
            case .ram:
                switch (lhs.memoryBytes, rhs.memoryBytes) {
                case let (l?, r?) where l != r:
                    return asc ? l < r : l > r
                case (_?, nil): return true
                case (nil, _?): return false
                default:
                    return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                }
            case .pid:
                switch (lhs.pid, rhs.pid) {
                case let (l?, r?) where l != r:
                    return asc ? l < r : l > r
                case (_?, nil): return true
                case (nil, _?): return false
                default:
                    return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                }
            }
        }
    }

    private var noMatches: some View {
        HStack(spacing: 12) {
            Text("No matches for this filter.")
                .font(.callout)
                .foregroundStyle(WorkspaceStyle.mutedInk)
            Spacer()
            Button("Clear filter") {
                query = ""
                searchFocused = true
            }
            .buttonStyle(.link)
        }
        .padding(16)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
        )
    }
}

private enum WorkspaceRowActionMetrics {
    static let size: CGFloat = 26
    static let spacing: CGFloat = 2
    static let width = 4 * size + 3 * spacing
}

private struct WorkspaceRowActions<Reveal: View, Copy: View, Extra: View, Stop: View>: View {
    @ViewBuilder var reveal: () -> Reveal
    @ViewBuilder var copy: () -> Copy
    @ViewBuilder var extra: () -> Extra
    @ViewBuilder var stop: () -> Stop

    var body: some View {
        HStack(spacing: WorkspaceRowActionMetrics.spacing) {
            reveal().frame(width: WorkspaceRowActionMetrics.size)
            copy().frame(width: WorkspaceRowActionMetrics.size)
            extra().frame(width: WorkspaceRowActionMetrics.size)
            stop().frame(width: WorkspaceRowActionMetrics.size)
        }
        .frame(width: WorkspaceRowActionMetrics.width, height: WorkspaceRowActionMetrics.size)
    }
}

private struct WorkspaceRowAction: View {
    let title: String
    let symbol: String
    var role: ButtonRole?
    var unavailableReason: String?
    var pending: String?
    var selected = false
    var hint: String?
    let action: () -> Void
    @ViewState private var hovered = false

    init(_ title: String, symbol: String, role: ButtonRole? = nil,
         unavailableReason: String? = nil, pending: String? = nil,
         selected: Bool = false, hint: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.role = role
        self.unavailableReason = unavailableReason
        self.pending = pending
        self.selected = selected
        self.hint = hint
        self.action = action
    }

    private var iconTint: Color {
        if unavailableReason != nil {
            return WorkspaceStyle.disabledInk.opacity(0.65)
        }
        if role == .destructive && hovered {
            return WorkspaceStyle.negative
        }
        if selected || hovered {
            return WorkspaceStyle.ink
        }
        return WorkspaceStyle.mutedInk
    }

    var body: some View {
        Group {
            if let pending {
                ProgressView().controlSize(.mini)
                    .accessibilityLabel(pending)
            } else {
                Button(role: role, action: action) {
                    Image(systemName: symbol)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(iconTint)
                        .frame(width: WorkspaceRowActionMetrics.size, height: WorkspaceRowActionMetrics.size)
                }
                .buttonStyle(WorkspaceButton(selected: selected, destructive: role == .destructive, cornerRadius: 7))
                .disabled(unavailableReason != nil)
                .onHover { hovered = $0 }
                .accessibilityLabel(title)
                .accessibilityHint(unavailableReason ?? hint ?? "")
            }
        }
        .frame(width: WorkspaceRowActionMetrics.size, height: WorkspaceRowActionMetrics.size)
        .contentShape(Rectangle())
        .help(unavailableReason ?? pending ?? title)
    }
}

private struct AgentObservationRow: View {
    nonisolated static let pidColumnThreshold: CGFloat = 500
    static let horizontalInset: CGFloat = 10
    static let columnSpacing: CGFloat = 12
    static let ramWidth: CGFloat = 72
    static let pidWidth: CGFloat = 54
    @EnvironmentObject private var model: AppModel
    let item: AgentActivity
    let interrupting: Bool
    let showPIDColumn: Bool
    let onInterrupt: () -> Void
    @ViewState private var copied = false
    @ViewState private var showingDetails = false
    @ViewState private var expandedChildren = false
    @ViewState private var hovered = false

    private var symbol: String {
        switch item.kind {
        case .work: "terminal"
        case .service: "gearshape.2"
        case .host: "macwindow"
        case .unavailable: "exclamationmark.circle"
        }
    }

    private var primary: String { item.title }

    private var secondaryParts: [String] {
        guard item.kind == .work else {
            let parts = WorkspaceStyle.cleanSegments(item.detail)
            if showPIDColumn, let pid = item.pid {
                let duplicate = "PID \(pid)"
                let filtered = parts.filter { $0.localizedCaseInsensitiveCompare(duplicate) != .orderedSame }
                if !filtered.isEmpty { return filtered }
            }
            return parts
        }
        let context = item.toolContext.flatMap {
            item.title.localizedStandardContains($0) ? nil : $0
        }
        let portLabels = item.listeningPorts.prefix(2).map { ":\($0)" }
        let values = ([item.project, item.provider?.title, context].compactMap { $0 } + portLabels)
            .filter { $0.localizedCaseInsensitiveCompare(primary) != .orderedSame }
        if !values.isEmpty { return values }
        if let started = item.startedAt {
            return ["Started \(started.formatted(date: .omitted, time: .standard))"]
        }
        return [item.kind.title]
    }

    private var secondaryAccessible: String {
        secondaryParts.joined(separator: ", ")
    }

    private var memory: String? { item.memoryBytes.map(byteString) }
    private var pid: String? { item.pid.map { String($0) } }
    private var cpu: String? {
        item.cpuPercent.map { String(format: $0 < 10 ? "%.1f%%" : "%.0f%%", $0) }
    }
    private var parent: String? {
        let fields = [item.parentName, item.parentPID.map { "PID \($0)" }].compactMap { $0 }
        return fields.isEmpty ? nil : fields.joined(separator: ", ")
    }

    private var stopUnavailableReason: String? {
        switch item.kind {
        case .work:
            return item.pid != nil && item.identity != nil
                ? nil
                : "The process group could not be verified for a safe stop."
        case .service:
            return "Tool services are read-only here."
        case .host:
            return "Agent runtimes are read-only here."
        case .unavailable:
            return "There is no process to stop."
        }
    }

    private var copyablePIDs: [Int32] {
        let members = item.memberPIDs
        return members.isEmpty ? item.pid.map { [$0] } ?? [] : members
    }

    private var expandableChildNodes: [ProcessNode] {
        if let pid = item.pid, let node = model.graphSnapshot.nodesByPID[pid], !node.children.isEmpty {
            return node.sortedChildren(by: .ram, ascending: false)
        }
        return item.memberPIDs
            .filter { $0 != item.pid }
            .compactMap { model.graphSnapshot.nodesByPID[$0] }
            .sorted { $0.rolledMemoryBytes > $1.rolledMemoryBytes }
    }

    var body: some View {
        let children = expandableChildNodes
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Self.columnSpacing) {
                rowLabel
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if !children.isEmpty || item.memberPIDs.count > 1 {
                            expandedChildren.toggle()
                        } else {
                            showingDetails.toggle()
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(primary), \(secondaryAccessible)")
                    .accessibilityValue(accessibleSummary)
                    .accessibilityIdentifier("agents.row.\(item.id)")
                rowActions
            }
            .padding(.horizontal, Self.horizontalInset)
            .padding(.vertical, 8)
            .frame(minHeight: 54)

            if expandedChildren {
                VStack(alignment: .leading, spacing: 4) {
                    if !children.isEmpty {
                        ForEach(children.prefix(8)) { child in
                            HStack(spacing: 8) {
                                Rectangle()
                                    .fill(WorkspaceStyle.hairline)
                                    .frame(width: 1, height: 18)
                                    .padding(.leading, 22)
                                    .accessibilityHidden(true)
                                Text(verbatim: child.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                                    .lineLimit(1)
                                Text(verbatim: "PID \(child.pid)")
                                    .font(.system(size: 11, design: .monospaced).monospacedDigit())
                                    .foregroundStyle(WorkspaceStyle.subtleInk)
                                ForEach(child.listeningPorts.prefix(2)) { port in
                                    PortJumpChip(port: port.port) {
                                        model.navigateToPort(port.port)
                                    }
                                }
                                Spacer(minLength: 4)
                                Text(verbatim: formatCPU(child.rolledCPU))
                                    .font(.system(size: 11.5).monospacedDigit())
                                    .foregroundStyle(WorkspaceStyle.cpuHeatColor(percent: child.rolledCPU))
                                Text(verbatim: formatCompactMemory(child.rolledMemoryBytes))
                                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                    .foregroundStyle(WorkspaceStyle.memoryHeatColor(megabytes: child.rolledMemoryMegabytes))
                                    .frame(width: 64, alignment: .trailing)
                            }
                            .padding(.vertical, 2)
                        }
                    } else if item.memberPIDs.count > 1 {
                        Text(verbatim: "Process group PIDs: " + item.memberPIDs.prefix(10).map(String.init).joined(separator: ", "))
                            .font(.system(size: 11.5, design: .monospaced).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .padding(.leading, 36)
                    }
                    if let folder = item.projectFolder {
                        HStack(spacing: 6) {
                            Image(systemName: "folder")
                                .font(.system(size: 10))
                                .foregroundStyle(WorkspaceStyle.subtleInk)
                            Text(verbatim: folder)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(WorkspaceStyle.subtleInk)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            Button("Show in Tree") {
                                if let pid = item.pid { model.navigateToProcess(pid: pid) }
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                        }
                        .padding(.leading, 36)
                        .padding(.top, 2)
                    }
                }
                .padding(.horizontal, Self.horizontalInset)
                .padding(.bottom, 8)
            }
        }
        .background(
            hovered ? WorkspaceStyle.rowHovered : Color.clear,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous)
        )
        .onHover { hovered = $0 }
        .contextMenu {
            if let pid = item.pid {
                Button("Show in Process Tree") { model.navigateToProcess(pid: pid) }
            }
            if let path = item.projectFolder {
                if OperationsWorkspaceSource.hasGitRepository(at: path) {
                    Button("Open Workspace in Operations") { model.navigateToWorkspace(path: path) }
                }
                Button("Reveal Folder in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path, isDirectory: true)])
                }
            }
            if !copyablePIDs.isEmpty {
                Button(copyablePIDs.count > 1 ? "Copy \(copyablePIDs.count) PIDs" : "Copy PID") {
                    let board = NSPasteboard.general
                    board.clearContents()
                    if board.setString(copyablePIDs.map(String.init).joined(separator: "\n"), forType: .string) {
                        copied = true
                    }
                }
            }
            Button("Process Details") { showingDetails.toggle() }
            if stopUnavailableReason == nil {
                Divider()
                Button("Stop \(primary)…", role: .destructive) { onInterrupt() }
            }
        }
        .id(item.id)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.4))
            if !Task.isCancelled { copied = false }
        }
    }

    private var rowLabel: some View {
        let resolvedIcon = ProcessIconResolver.appIcon(
            executablePath: nil,
            pid: item.kind == .work ? nil : item.pid,
            provider: item.kind == .work ? nil : item.provider,
            fallbackName: item.kind == .work ? nil : item.title
        )
        let semantic = ProcessIconResolver.semanticFallback(
            for: item.title + " " + (item.toolContext ?? ""),
            defaultSymbol: symbol
        )
        let memoryMB = item.memoryBytes.map { Double($0) / 1_048_576 } ?? 0
        let ramColor: Color = item.memoryBytes != nil
            ? WorkspaceStyle.memoryHeatColor(megabytes: memoryMB)
            : WorkspaceStyle.subtleInk

        let hasExpandableChildren = !expandableChildNodes.isEmpty || item.memberPIDs.count > 1

        return HStack(spacing: Self.columnSpacing) {
            HStack(spacing: 4) {
                if hasExpandableChildren {
                    Image(systemName: expandedChildren ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                        .frame(width: 12)
                        .accessibilityHidden(true)
                } else {
                    Color.clear.frame(width: 12)
                }
                ProcessIconView(
                    icon: resolvedIcon,
                    fallbackSymbol: semantic.symbol,
                    fallbackTint: semantic.tint,
                    size: 24
                )
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: primary)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 8) {
                    if !showPIDColumn, let pid {
                        Text("PID \(pid)")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                            .monospacedDigit()
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    if let folder = item.projectFolder, let proj = item.project {
                        WorkspaceJumpChip(name: proj, rootPath: folder) {
                            model.navigateToWorkspace(path: folder)
                        }
                    }
                    ForEach(item.listeningPorts.prefix(2), id: \.self) { port in
                        PortJumpChip(port: port) {
                            model.navigateToPort(port)
                        }
                    }
                    let extraParts = secondaryParts.filter { part in
                        if part.hasPrefix(":") && part.dropFirst().allSatisfy(\.isNumber) { return false }
                        if item.projectFolder != nil && part == item.project { return false }
                        return true
                    }
                    if !extraParts.isEmpty {
                        WorkspaceInlineMeta(parts: extraParts, spacing: 8, font: .system(size: 12))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(verbatim: memory ?? "—")
                .font(.system(size: 12.5, weight: memoryMB >= 2048 ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(ramColor)
                .fixedSize(horizontal: true, vertical: false)
                .frame(width: Self.ramWidth, alignment: .trailing)

            if showPIDColumn {
                Text(verbatim: pid ?? "—")
                    .font(.system(size: 12, design: .monospaced).monospacedDigit())
                    .foregroundStyle(pid != nil ? WorkspaceStyle.mutedInk : WorkspaceStyle.subtleInk)
                    .frame(width: Self.pidWidth, alignment: .trailing)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var accessibleSummary: String {
        let size = memory.map { "RAM \($0)" } ?? "RAM unavailable"
        let processID = pid.map { "PID \($0)" }
            ?? (copyablePIDs.isEmpty ? "PID unavailable" : "\(copyablePIDs.count) process IDs")
        return [size, processID].joined(separator: ", ")
    }

    private var inspector: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: primary)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.ink)
                .accessibilityAddTraits(.isHeader)
                .lineLimit(2)
            if item.kind == .work {
                inspectorPair(("Project", item.project), ("Provider", item.provider?.title))
                inspectorPair(
                    ("Classification", item.toolContext ?? item.kind.title),
                    ("Started", item.startedAt?.formatted(date: .abbreviated, time: .standard))
                )
                inspectorPair(("PID", pid), ("RAM", memory))
                if cpu != nil || item.groupedProcessCount != nil {
                    inspectorPair(("CPU", cpu), ("Processes", item.groupedProcessCount.map(String.init)))
                }
            } else {
                inspectorPair(("Provider", item.provider?.title ?? item.kind.title), ("PID", pid))
                if memory != nil || cpu != nil {
                    inspectorPair(("RAM", memory), ("CPU", cpu))
                }
            }
            if !item.listeningPorts.isEmpty {
                inspectorFact("Listening ports", item.listeningPorts.map { ":\($0)" }.joined(separator: ", "))
            }
            if let folder = item.projectFolder {
                inspectorFact("Project folder", folder)
            }
            if let parent {
                inspectorFact("Parent process", parent)
            }
            if copyablePIDs.count > 1 {
                inspectorFact("Process IDs", copyablePIDs.map(String.init).joined(separator: ", "))
            }
            if let reason = stopUnavailableReason {
                Text(verbatim: reason)
                    .font(.caption)
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(width: 326, alignment: .leading)
    }

    @ViewBuilder private func inspectorPair(_ first: (String, String?), _ second: (String, String?)) -> some View {
        if first.1 != nil || second.1 != nil {
            HStack(alignment: .top, spacing: 14) {
                inspectorFact(first.0, first.1)
                inspectorFact(second.0, second.1)
            }
        }
    }

    @ViewBuilder private func inspectorFact(_ label: String, _ value: String?) -> some View {
        if let value {
            VStack(alignment: .leading, spacing: 3) {
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                Text(verbatim: value)
                    .font(.system(size: 12.5).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                .accessibilityHidden(true)
        }
    }

    private var rowActions: some View {
        WorkspaceRowActions {
            WorkspaceRowAction("Reveal project in Finder", symbol: "folder",
                               unavailableReason: item.projectFolder == nil ? "No project folder was verified for this process." : nil) {
                guard let path = item.projectFolder else { return }
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path, isDirectory: true)])
            }
            .accessibilityIdentifier("agents.reveal.\(item.id)")
        } copy: {
            copyPIDButton
        } extra: {
            WorkspaceRowAction("Process details", symbol: "info.circle", selected: showingDetails) {
                showingDetails.toggle()
            }
            .accessibilityIdentifier("agents.details.\(item.id)")
            .popover(isPresented: $showingDetails, arrowEdge: .trailing) {
                FittingScrollView { inspector }
                    .frame(width: 326)
                    .frame(maxHeight: 340)
            }
        } stop: {
            WorkspaceRowAction("Stop \(primary)…", symbol: "stop.circle", role: .destructive,
                               unavailableReason: stopUnavailableReason,
                               pending: interrupting ? "Waiting for this command to exit." : nil,
                               hint: "Requests a stop for this command and its verified child processes.") {
                onInterrupt()
            }
            .accessibilityIdentifier("agents.interrupt.\(item.id)")
        }
    }

    private var copyPIDButton: some View {
        let copyTitle = copyablePIDs.count > 1 ? "Copy \(copyablePIDs.count) PIDs" : "Copy PID"
        return WorkspaceRowAction(copied ? "Copied" : copyTitle,
                                  symbol: copied ? "checkmark" : "document.on.document",
                                  unavailableReason: copyablePIDs.isEmpty ? "No process IDs available." : nil) {
            let board = NSPasteboard.general
            board.clearContents()
            if board.setString(copyablePIDs.map(String.init).joined(separator: "\n"), forType: .string) {
                copied = true
            }
        }
        .accessibilityIdentifier("agents.copy-pid.\(item.id)")
    }
}

private struct SessionRecoveryView: View {
    @EnvironmentObject private var model: AppModel
    @ViewState private var isExpanded = false

    private var snapshot: SessionRecoverySnapshot { model.sessionRecoverySnapshot }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(spacing: 6) {
                if snapshot.recentEvents.isEmpty {
                    Text("No recovery events yet")
                        .font(.caption)
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                } else {
                    ForEach(snapshot.recentEvents.prefix(5)) { event in
                        HStack(spacing: 8) {
                            Image(systemName: event.succeeded ? "checkmark.circle" : "exclamationmark.circle")
                                .foregroundStyle(event.succeeded ? WorkspaceStyle.mutedInk : WorkspaceStyle.caution)
                                .frame(width: 14)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(event.title)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                                Text(event.detail)
                                    .font(.caption2)
                                    .foregroundStyle(WorkspaceStyle.mutedInk)
                                    .lineLimit(1)
                            }

                            Spacer()

                            Text(event.date, style: .time)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(WorkspaceStyle.subtleInk)
                        }
                    }
                }
            }
            .padding(.top, 4)
        } label: {
            HStack(spacing: 10) {
                Text(snapshot.statusText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(snapshot.issue == nil ? WorkspaceStyle.mutedInk : WorkspaceStyle.caution)

                Spacer()

                if snapshot.pendingCount > 0 {
                    Text("\(snapshot.pendingCount) pending")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
        )
    }
}

private struct EmptyStateView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        DSEmptyState(emptyTitle, detail: emptyDetail, symbol: emptySymbol, layout: .centered)
    }

    private var emptySymbol: String {
        switch model.processViewMode {
        case .agents: "terminal"
        case .dev: "chevron.left.forwardslash.chevron.right"
        case .all: "network.slash"
        case .activity: "waveform.path"
        }
    }

    private var emptyTitle: String {
        switch model.processViewMode {
        case .agents: return "No local agent commands observed"
        case .dev: return "No dev servers running"
        case .all: return "No listening ports found"
        case .activity: return "No heavy background processes"
        }
    }

    private var emptyDetail: String {
        switch model.processViewMode {
        case .agents: return "Only activity on this Mac is shown."
        case .dev: return "Refresh or add a project to launch one."
        case .all: return "Refresh to scan local TCP listeners."
        case .activity: return "Simulators appear here even without an open port."
        }
    }
}

private struct ActivityProcessRow: View {
    static let columnSpacing: CGFloat = 12
    static let cpuWidth: CGFloat = 56
    static let ramWidth: CGFloat = 74
    static let actionWidth: CGFloat = 44

    @EnvironmentObject private var model: AppModel
    let process: ActivityProcess

    @ViewState private var confirmingStop = false
    @ViewState private var hovered = false

    private var pending: String? {
        process.primaryPID.flatMap { model.pendingLocalActions[$0] }
    }

    private var symbol: String {
        switch process.kind {
        case .simulator: "iphone"
        case .application: "macwindow"
        case .developerTool: "terminal"
        case .system: "gearshape"
        case .other: "waveform.path"
        }
    }

    private var cpuText: String {
        process.resources.cpuPercent < 10
            ? String(format: "%.1f%%", process.resources.cpuPercent)
            : String(format: "%.0f%%", process.resources.cpuPercent)
    }

    private var cpuColor: Color {
        WorkspaceStyle.cpuHeatColor(percent: process.resources.cpuPercent)
    }

    private var memoryText: String {
        formatMemory(bytes: process.resources.memoryBytes, megabytes: process.resources.memoryMegabytes)
    }

    var body: some View {
        let resolvedIcon = ProcessIconResolver.appIcon(
            executablePath: process.executablePath,
            pid: process.primaryPID,
            fallbackName: process.name
        )
        let semantic = ProcessIconResolver.semanticFallback(
            for: process.name + " " + process.command,
            defaultSymbol: symbol
        )
        let ramColor = WorkspaceStyle.memoryHeatColor(megabytes: process.resources.memoryMegabytes)

        HStack(spacing: Self.columnSpacing) {
            ProcessIconView(
                icon: resolvedIcon,
                fallbackSymbol: semantic.symbol,
                fallbackTint: semantic.tint,
                size: 24
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: process.name)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)

                WorkspaceInlineMeta(
                    parts: [process.kind.title] + WorkspaceStyle.cleanSegments(process.detail),
                    spacing: 8,
                    font: .system(size: 12)
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(verbatim: cpuText)
                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                .foregroundStyle(cpuColor)
                .frame(width: Self.cpuWidth, alignment: .trailing)

            Text(verbatim: memoryText)
                .font(.system(size: 12.5, weight: process.resources.memoryMegabytes >= 2048 ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(ramColor)
                .frame(width: Self.ramWidth, alignment: .trailing)

            Group {
                if process.canStop, process.primaryPID != nil {
                    WorkspaceRowAction(
                        pending ?? "Stop \(process.name)",
                        symbol: "stop.circle",
                        role: .destructive,
                        pending: pending
                    ) {
                        confirmingStop = true
                    }
                    .confirmationDialog("Stop \(process.name)?", isPresented: $confirmingStop) {
                        Button("Stop", role: .destructive) { model.stop(process) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(
                            process.kind == .simulator
                                ? "Requests a stop for the simulator and its verified child processes."
                                : "Requests a stop for \(process.name) and its verified child processes."
                        )
                    }
                } else {
                    Color.clear
                        .frame(width: WorkspaceRowActionMetrics.size, height: WorkspaceRowActionMetrics.size)
                }
            }
            .frame(width: Self.actionWidth, alignment: .center)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minHeight: 54)
        .background(
            hovered ? WorkspaceStyle.rowHovered : Color.clear,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous)
        )
        .onHover { hovered = $0 }
        .contextMenu {
            if let pid = process.primaryPID {
                Button("Copy PID \(pid)") {
                    let board = NSPasteboard.general
                    board.clearContents()
                    board.setString(String(pid), forType: .string)
                }
            }
            if process.canStop, process.primaryPID != nil {
                Divider()
                Button("Stop \(process.name)…", role: .destructive) { confirmingStop = true }
            }
        }
        .help("Uptime \(process.resources.uptime.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
}

private struct ProcessRow: View {
    static let columnSpacing: CGFloat = 10
    static let portWidth: CGFloat = 54
    static let cpuWidth: CGFloat = 46
    static let ramWidth: CGFloat = 60

    @EnvironmentObject private var model: AppModel
    let process: DevProcess
    var usesDirectActions = false
    var configureRestart: (DevProcess) -> Void
    @ViewState private var confirmingAction = false
    @ViewState private var confirmingRestart = false
    @ViewState private var showingLogs = false
    @ViewState private var copiedURL = false
    @ViewState private var hovered = false
    private var pending: String? { model.pendingLocalActions[process.pid] }

    private var symbol: String {
        switch process.kind {
        case .dev: "chevron.left.forwardslash.chevron.right"
        case .jsTool: "terminal"
        case .localService: "cylinder"
        case .desktopApp: "macwindow"
        case .system: "gearshape"
        case .unknown: "exclamationmark.triangle"
        }
    }

    private var iconTint: Color {
        process.kind == .unknown ? WorkspaceStyle.caution : WorkspaceStyle.inkPrimary
    }

    private var cpuText: String {
        process.resources.cpuPercent < 10
            ? String(format: "%.1f%%", process.resources.cpuPercent)
            : String(format: "%.0f%%", process.resources.cpuPercent)
    }

    private var cpuColor: Color {
        WorkspaceStyle.cpuHeatColor(percent: process.resources.cpuPercent)
    }

    private var memoryText: String {
        formatMemory(bytes: process.resources.memoryBytes, megabytes: process.resources.memoryMegabytes)
    }

    private var displayAddress: String {
        let trimmed = process.host.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "*" || trimmed == "127.0.0.1" || trimmed == "::1" || trimmed == "::" || trimmed == "0.0.0.0" {
            return "localhost"
        }
        return trimmed
    }

    private var frameworkTag: String? {
        let fw = process.framework.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fw.isEmpty, fw.localizedCaseInsensitiveCompare(process.name) != .orderedSame else { return nil }
        return fw
    }

    var body: some View {
        let resolvedIcon = ProcessIconResolver.appIcon(
            executablePath: process.executable,
            pid: process.pid,
            fallbackName: process.name
        )
        let semantic = ProcessIconResolver.semanticFallback(
            for: process.framework + " " + process.name + " " + process.executable,
            defaultSymbol: symbol
        )
        let ramColor = WorkspaceStyle.memoryHeatColor(megabytes: process.resources.memoryMegabytes)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Self.columnSpacing) {
                ProcessIconView(
                    icon: resolvedIcon,
                    fallbackSymbol: semantic.symbol,
                    fallbackTint: process.kind == .unknown ? WorkspaceStyle.caution : semantic.tint,
                    size: 24
                )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if process.name.hasPrefix("@"), let package = process.name.split(separator: "/").last {
                            ViewThatFits(in: .horizontal) {
                                Text(verbatim: process.name).fixedSize(horizontal: true, vertical: false)
                                Text(verbatim: String(package)).lineLimit(1)
                            }
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.ink)
                            .accessibilityLabel(process.name)
                            .help(process.name)
                        } else {
                            Text(verbatim: process.name)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(WorkspaceStyle.ink)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        if let frameworkTag {
                            Text(verbatim: frameworkTag)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }

                    addressLine
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if usesDirectActions {
                    Button { model.open(process) } label: {
                        Text(verbatim: ":\(process.port)")
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.portAccent)
                            .frame(width: Self.portWidth, alignment: .trailing)
                    }
                    .buttonStyle(.plain)
                    .help("Open \(process.urlString) in browser")
                    .accessibilityHidden(true)

                    Text(verbatim: cpuText)
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(cpuColor)
                        .frame(width: Self.cpuWidth, alignment: .trailing)
                        .help("Uptime \(process.resources.uptime.trimmingCharacters(in: .whitespacesAndNewlines))")

                    Text(verbatim: memoryText)
                        .font(.system(size: 12.5, weight: process.resources.memoryMegabytes >= 2048 ? .semibold : .medium).monospacedDigit())
                        .foregroundStyle(ramColor)
                        .frame(width: Self.ramWidth, alignment: .trailing)

                    directActions
                } else {
                    Text(verbatim: "\(cpuText)  \(memoryText)")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    processMenu
                }
            }

            if !usesDirectActions, let projectID = process.projectID {
                DisclosureGroup {
                    LogView(text: model.runner.logs(for: projectID))
                        .padding(.top, 4)
                } label: {
                    Label("Logs", systemImage: "doc.text.magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
                .padding(.leading, 42)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minHeight: 54)
        .background(
            (model.highlightedPort == process.port || model.highlightedPID == process.pid)
                ? WorkspaceStyle.accentBlue.opacity(0.14)
                : (hovered ? WorkspaceStyle.rowHovered : Color.clear),
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous)
        )
        .onHover { hovered = $0 }
        .contextMenu {
            Button("Open in Browser") { model.open(process) }
            Button("Show in Process Tree") { model.navigateToProcess(pid: process.pid) }
            if let wsRoot = model.graphSnapshot.nodesByPID[process.pid]?.workspaceRoot,
               OperationsWorkspaceSource.hasGitRepository(at: wsRoot) {
                Button("Open Workspace in Operations") { model.navigateToWorkspace(path: wsRoot) }
            }
            Button("Copy URL") {
                model.copyURL(process)
                copiedURL = true
            }
            if process.cwd != nil {
                Button("Reveal in Finder") { model.revealProjectFolder(process) }
            }
            Divider()
            if process.canRestart {
                Button("Restart…") { requestAction(restart: true) }
                    .disabled(!process.canStop || pending != nil)
            } else {
                Button("Set up restart…") { configureRestart(process) }
            }
            if process.canStop {
                Button("Stop…", role: .destructive) { requestAction(restart: false) }
                    .disabled(pending != nil)
            }
        }
        .task(id: copiedURL) {
            guard copiedURL else { return }
            try? await Task.sleep(for: .seconds(1.4))
            if !Task.isCancelled { copiedURL = false }
        }
    }

    private var addressLine: some View {
        let graphNode = model.graphSnapshot.nodesByPID[process.pid]
        let parentNode = graphNode.flatMap { model.graphSnapshot.nodesByPID[$0.parentPID] }
        return HStack(spacing: 8) {
            Button(displayAddress) { model.open(process) }
                .buttonStyle(.plain)
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .help("Open \(process.urlString) in browser")
                .accessibilityLabel("Open \(process.urlString)")
            Button {
                model.navigateToProcess(pid: process.pid)
            } label: {
                Text(verbatim: "PID \(process.pid)")
                    .font(.system(size: 11.5, design: .monospaced).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.subtleInk)
            }
            .buttonStyle(.plain)
            .help("Show PID \(process.pid) in process tree")
            if let wsRoot = graphNode?.workspaceRoot, let wsName = graphNode?.workspaceName {
                WorkspaceJumpChip(name: wsName, rootPath: wsRoot) {
                    model.navigateToWorkspace(path: wsRoot)
                }
            } else if let parent = parentNode {
                let compactParent = parent.name.replacingOccurrences(of: " Language Server", with: " LSP")
                Text(verbatim: "under \(compactParent)")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                    .lineLimit(1)
            }
            if graphNode?.isOrphanListener == true {
                Text("Orphan")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.caution)
            }
        }
        .font(.system(size: 12).monospacedDigit())
        .lineLimit(1)
    }

    private var directActions: some View {
        WorkspaceRowActions {
            WorkspaceRowAction("Reveal project in Finder", symbol: "folder",
                               unavailableReason: process.cwd == nil ? "No project folder was found for this process." : nil) {
                model.revealProjectFolder(process)
            }
            .accessibilityIdentifier("dev.reveal.\(process.id)")
        } copy: {
            WorkspaceRowAction(copiedURL ? "Copied" : "Copy URL",
                               symbol: copiedURL ? "checkmark" : "document.on.document") {
                model.copyURL(process)
                copiedURL = true
            }
            .accessibilityIdentifier("dev.copy-url.\(process.id)")
        } extra: {
            processMenu
        } stop: {
            WorkspaceRowAction("Stop \(process.name)…", symbol: "stop.circle", role: .destructive,
                               unavailableReason: process.stopUnavailableReason,
                               pending: pending, hint: "Opens a confirmation before stopping this process.") {
                requestAction(restart: false)
            }
            .accessibilityIdentifier("dev.stop.\(process.id)")
        }
    }

    private var processMenu: some View {
        Menu {
            if !usesDirectActions {
                Button("Open in Browser") { model.open(process) }
                Button("Copy URL") { model.copyURL(process) }
                Button("Reveal in Finder") { model.revealProjectFolder(process) }
                    .disabled(process.cwd == nil)
                Divider()
            }
            if process.canRestart {
                Button("Restart…") { requestAction(restart: true) }
                    .disabled(!process.canStop || pending != nil)
            } else {
                Button("Set up restart…") { configureRestart(process) }
            }
            if usesDirectActions, process.projectID != nil {
                Button("Show Logs") { showingLogs = true }
            }
            if !usesDirectActions {
                Button("Stop…", role: .destructive) { requestAction(restart: false) }
                    .disabled(!process.canStop || pending != nil)
            }
            if let note = pending ?? process.stopUnavailableReason {
                Text(verbatim: note)
            }
        } label: {
            Group {
                if !usesDirectActions, pending != nil {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
            }
            .frame(width: usesDirectActions ? WorkspaceRowActionMetrics.size : 22,
                   height: usesDirectActions ? WorkspaceRowActionMetrics.size : 22)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Actions for \(process.name) on port \(process.port)")
        .accessibilityValue(pending ?? "")
        .help("More actions")
        .popover(isPresented: $showingLogs, arrowEdge: .trailing) {
            if let projectID = process.projectID {
                ScrollView {
                    LogView(text: model.runner.logs(for: projectID))
                        .padding(14)
                }
                .frame(width: 420, height: 250)
            }
        }
        .confirmationDialog(
            "\(confirmingRestart ? "Restart" : "Stop") \(process.name) on port \(process.port)?",
            isPresented: $confirmingAction
        ) {
            if confirmingRestart {
                Button("Restart", role: .destructive) { model.restart(process) }
            } else {
                Button("Stop Process", role: .destructive) { model.stop(process) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmingRestart
                 ? "Starts the project again only after the old process group exits and the port is free."
                 : "Requests a stop for PID \(process.pid) and its verified child processes.")
        }
    }

    private func requestAction(restart: Bool) {
        guard process.canStop, pending == nil else { return }
        if !restart, let plan = model.graphSnapshot.cascadePlan(for: process.pid), plan.includedProcesses.count > 1 || !plan.skippedProtected.isEmpty {
            model.activeCascadePlan = plan
            return
        }
        confirmingRestart = restart
        confirmingAction = true
    }
}

private struct IconActionButton: View {
    let title: String
    let systemImage: String
    let role: ButtonRole?
    let disabled: Bool
    let action: () -> Void
    @ViewState private var hovered = false

    init(
        _ title: String,
        systemImage: String,
        role: ButtonRole? = nil,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.disabled = disabled
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(role == .destructive && hovered ? WorkspaceStyle.negative : (hovered ? WorkspaceStyle.ink : WorkspaceStyle.mutedInk))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(WorkspaceButton(destructive: role == .destructive, cornerRadius: 7))
        .onHover { hovered = $0 }
        .disabled(disabled)
        .help(title)
        .accessibilityLabel(title)
    }
}

struct AddProjectView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var localizer = OWNLocalizer.shared
    let onClose: () -> Void

    private let inspector = PackageScriptInspector()

    @ViewState private var name = ""
    @ViewState private var cwd = ""
    @ViewState private var command = ""
    @ViewState private var port = "3000"
    @ViewState private var packageManager = "npm"
    @ViewState private var scripts: [PackageScript] = []
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ViewState private var selectedScript = ""
    @ViewState private var inspectedFolder: String?
    @ViewState private var suggestedCommand: String?
    @ViewState private var suggestedName: String?
    @ViewState private var suggestedPort: String? = "3000"
    @ViewState private var folderState = "Choose a project folder to find its launch scripts."

    init(process: DevProcess? = nil, onClose: @escaping () -> Void) {
        self.onClose = onClose
        if let process {
            _name = State(initialValue: process.name)
            _cwd = State(initialValue: process.cwd ?? "")
            _port = State(initialValue: String(process.port))
            _suggestedPort = State(initialValue: nil)
            _inspectedFolder = State(initialValue: process.cwd)
            _folderState = State(initialValue: "Enter the command used to start this process.")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("Add project"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)
                Spacer()
                Button(L("Cancel")) { onClose() }
            }

            FittingScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    SettingsBlock {
                        FieldBlock(title: L("Project folder")) {
                            HStack(spacing: 8) {
                                TextField(L("Path to a folder"), text: folderChoice)
                                    .textFieldStyle(.plain)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(
                                        WorkspaceStyle.surfaceWell,
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )
                                    .accessibilityLabel(L("Project folder"))
                                    .onSubmit { loadFolder() }

                                Button {
                                    chooseFolder()
                                } label: {
                                    Label(L("Choose…"), systemImage: "folder")
                                        .font(.system(size: 12, weight: .medium))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                }
                                .buttonStyle(WorkspaceButton(restingFill: true))
                            }
                        }

                        Text(L(folderState))
                            .font(.caption)
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    SettingsBlock {
                        HStack(spacing: 10) {
                            FieldBlock(title: L("Name")) {
                                TextField(L("Project name"), text: $name)
                                    .textFieldStyle(.plain)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(
                                        WorkspaceStyle.surfaceWell,
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )
                            }

                            FieldBlock(title: L("Port")) {
                                TextField("3000", text: $port)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 13, design: .monospaced))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(
                                        WorkspaceStyle.surfaceWell,
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )
                                    .accessibilityLabel(L("Port"))
                            }
                            .frame(width: 92)
                        }

                        if !scripts.isEmpty {
                            FieldBlock(title: L("Package manager")) {
                                Picker(L("Package manager"), selection: managerChoice) {
                                    Text("npm").tag("npm")
                                    Text("pnpm").tag("pnpm")
                                    Text("yarn").tag("yarn")
                                    Text("bun").tag("bun")
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                            }

                            ScriptPreviewList(scripts: scripts, selectedScript: scriptChoice)
                        }

                        FieldBlock(title: L("Launch command")) {
                            TextField(L("Enter a command"), text: $command)
                                .font(.system(size: 12.5, design: .monospaced))
                                .textFieldStyle(.plain)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    WorkspaceStyle.surfaceWell,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .accessibilityLabel(L("Launch command"))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let validationMessage, !folderPath.isEmpty, validationMessage != folderState {
                Text(L(validationMessage))
                    .font(.caption)
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button {
                    loadFolder()
                } label: {
                    Label(L("Load Scripts"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .disabled(folderPath.isEmpty)

                Spacer()

                Button(L("Save")) {
                    saveProject(start: false)
                }
                .disabled(validationMessage != nil)

                Button(L("Save & Start")) {
                    saveProject(start: true)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(validationMessage != nil)
            }
        }
        .padding(20)
        .background(WorkspaceStyle.canvas(solid: reduceTransparency))
        .screenBoundedPanel(.project)
    }

    private var folderPath: String { (trimmed(cwd) as NSString).expandingTildeInPath }

    private var folderChoice: Binding<String> {
        Binding(get: { cwd }, set: { path in
            cwd = path
            guard folderPath != inspectedFolder else { return }
            if command == suggestedCommand { command = "" }
            inspectedFolder = nil
            suggestedCommand = nil
            selectedScript = ""
            scripts = []
            folderState = "Load scripts from this folder or enter a launch command."
        })
    }

    private var managerChoice: Binding<String> {
        Binding(get: { packageManager }, set: { manager in
            packageManager = manager
            if command == suggestedCommand { applySelectedScript() }
        })
    }

    private var scriptChoice: Binding<String> {
        Binding(get: { command == suggestedCommand ? selectedScript : "" }, set: { script in
            selectedScript = script
            applySelectedScript()
        })
    }

    private var validationMessage: String? {
        if folderPath.isEmpty { return "Choose a project folder before saving." }
        if !isDirectory(folderPath) { return "Enter the path to an existing folder." }
        if trimmed(name).isEmpty { return "Enter a project name." }
        if Int(trimmed(port)).map({ (1...65535).contains($0) }) != true { return "Use a port from 1 to 65535." }
        if trimmed(command).isEmpty { return "Select a script or enter a launch command." }
        return nil
    }

    private func trimmed(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func isDirectory(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Folder"

        if panel.runModal() == .OK, let url = panel.url {
            cwd = url.path
            loadFolder()
        }
    }

    private func loadFolder() {
        let cleaned = folderPath
        inspectedFolder = cleaned
        cwd = cleaned

        guard isDirectory(cleaned) else {
            folderState = "Enter the path to an existing folder."
            if command == suggestedCommand { command = "" }
            suggestedCommand = nil
            selectedScript = ""
            scripts = []
            return
        }

        let info = inspector.inspect(cwd: cleaned)
        if trimmed(name).isEmpty || name == suggestedName {
            name = info?.name ?? URL(fileURLWithPath: cleaned).lastPathComponent
            suggestedName = name
        }
        guard let info, !info.scripts.isEmpty else {
            folderState = "No package scripts found. Enter a launch command."
            if command == suggestedCommand { command = "" }
            suggestedCommand = nil
            selectedScript = ""
            scripts = []
            return
        }

        let shouldSuggestCommand = trimmed(command).isEmpty || command == suggestedCommand
        let preferred = info.scripts.first { $0.name == selectedScript } ?? info.scripts[0]
        packageManager = info.packageManager
        if trimmed(port).isEmpty || port == suggestedPort {
            port = String(info.suggestedPort)
            suggestedPort = port
        }
        scripts = info.scripts
        selectedScript = preferred.name
        if shouldSuggestCommand { applySelectedScript() }
        folderState = "Scripts from package.json"
    }

    private func applySelectedScript() {
        guard scripts.contains(where: { $0.name == selectedScript }) else { return }
        let generated = inspector.command(packageManager: packageManager, scriptName: selectedScript)
        command = generated
        suggestedCommand = generated
    }

    private func saveProject(start: Bool) {
        guard validationMessage == nil, let portNumber = Int(trimmed(port)) else { return }
        let project = ManualProject(
            name: trimmed(name),
            cwd: folderPath,
            command: trimmed(command),
            port: portNumber
        )
        model.addProject(project)
        if start {
            model.start(project)
        }
        onClose()
    }
}

struct PreferencesView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var updater = GitHubUpdater.shared
    @ObservedObject private var localizer = OWNLocalizer.shared
    var addProjectAction: (() -> Void)? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SettingsBlock {
                    OWNLanguageSettingsSection()
                }

                SettingsBlock {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("Launch at login"))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(WorkspaceStyle.ink)
                            Text(L("Start OWN in the menu bar after macOS login."))
                                .font(.system(size: 12))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                        }

                        Spacer()

                        Toggle(
                            "",
                            isOn: Binding(
                                get: { model.loginItemEnabled },
                                set: { model.setLoginItemEnabled($0) }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .accessibilityLabel(L("Launch at login"))
                    }

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("Menu bar metric"))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(WorkspaceStyle.ink)
                            Text(L("Live system readout beside the status icon."))
                                .font(.system(size: 12))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                        }

                        Spacer(minLength: 12)

                        WorkspaceSegmentedControl(
                            options: MenuBarMetric.allCases,
                            selection: $model.menuBarMetric,
                            title: { L($0.title) },
                            horizontalPadding: 12,
                            height: 26,
                            trackColor: WorkspaceStyle.surfaceWell,
                            activeColor: WorkspaceStyle.selected
                        )
                    }
                    .padding(.top, 4)
                }

                SettingsBlock {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("Application data"))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(WorkspaceStyle.ink)
                            Text(L("Saved projects, connector settings and private runtime storage"))
                                .font(.system(size: 12))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                        }
                        Spacer(minLength: 8)
                        Button {
                            let directory = PortsKillerStorage.appDirectory
                            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                            NSWorkspace.shared.activateFileViewerSelecting([directory])
                        } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 32, height: 30)
                        }
                        .buttonStyle(WorkspaceButton(restingFill: true))
                        .help(L("Reveal OWN application data"))
                        .accessibilityLabel(L("Reveal application data"))
                    }
                }

                SettingsBlock {
                    VStack(alignment: .leading, spacing: 14) {
                        if FeatureFlags.sessionRecovery {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(L("Codex session recovery"))
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(WorkspaceStyle.ink)
                                    Text(L("Disable to stop reading ~/.codex sessions and skip resume attempts when apps crash."))
                                        .font(.system(size: 12))
                                        .foregroundStyle(WorkspaceStyle.mutedInk)
                                }

                                Spacer()

                                Toggle(
                                    "",
                                    isOn: Binding(
                                        get: { model.isSessionRecoveryEnabled },
                                        set: { model.setSessionRecoveryEnabled($0) }
                                    )
                                )
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .accessibilityLabel(L("Codex session recovery"))
                            }
                        }

                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(L("Software updates"))
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(WorkspaceStyle.ink)
                                    .accessibilityAddTraits(.isHeader)
                                Text(updater.isAvailable ? LF("Installed version %@", updater.currentVersion) : LF("Version %@", updater.currentVersion))
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(WorkspaceStyle.mutedInk)
                            }
                            Spacer(minLength: 0)
                            if updater.isAvailable {
                                Button {
                                    updater.checkForUpdates(manual: true)
                                } label: {
                                    Label(L(updater.isChecking ? "Checking…" : "Check for updates"), systemImage: "arrow.clockwise")
                                        .font(.system(size: 12, weight: .medium))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                }
                                .buttonStyle(WorkspaceButton(restingFill: true))
                                .disabled(updater.isChecking || updater.isDownloading)
                                .fixedSize()
                            }
                        }

                        if updater.isAvailable {
                            updateFeedback

                            HStack {
                                Text(L("Automatically check for updates"))
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                                Spacer()
                                Toggle("", isOn: $updater.automaticallyChecksForUpdates)
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                            }

                            HStack {
                                Text(L("Automatically download updates"))
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(updater.automaticallyChecksForUpdates ? WorkspaceStyle.inkPrimary : WorkspaceStyle.subtleInk)
                                Spacer()
                                Toggle("", isOn: $updater.automaticallyDownloadsUpdates)
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                                    .disabled(!updater.automaticallyChecksForUpdates)
                                    .help(L(updater.automaticallyChecksForUpdates ? "Downloads updates before asking to install." : "Turn on automatic checks first."))
                            }
                        } else {
                            Text(L("To update automatically, open the copy of OWN installed in Applications."))
                                .font(.system(size: 12))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(L("Saved projects"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                        if !model.projects.isEmpty {
                            Text(verbatim: "\(model.projects.count)")
                                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(WorkspaceStyle.subtleInk)
                        }
                        Spacer()
                        if let addProjectAction {
                            Button(action: addProjectAction) {
                                Label(L("Add project"), systemImage: "plus")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                            }
                            .buttonStyle(WorkspaceButton(restingFill: true))
                            .accessibilityIdentifier("settings.add-project")
                        }
                    }
                    .padding(.horizontal, 4)

                    if model.projects.isEmpty {
                        SettingsBlock {
                            Text(L("No saved projects yet. Add one to launch and restart dev servers with one click."))
                                .font(.system(size: 12.5))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                        }
                    } else {
                        VStack(spacing: 2) {
                            ForEach(model.projects) { project in
                                ProjectPreferenceRow(project: project)
                                    .environmentObject(model)
                            }
                        }
                        .padding(6)
                        .background(
                            WorkspaceStyle.surfaceL2,
                            in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
                        )
                    }
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, WorkspaceStyle.gutter)
            .padding(.top, 4)
            .padding(.bottom, 20)
        }
        .workspaceScrollEdges()
    }

    @ViewBuilder private var updateFeedback: some View {
        if updater.isDownloading {
            ProgressView("Downloading update", value: updater.downloadProgress)
                .controlSize(.small)
        } else if updater.isChecking {
            Text("Checking GitHub Releases…")
                .font(.caption)
                .foregroundStyle(WorkspaceStyle.mutedInk)
        } else {
            if let error = updater.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(WorkspaceStyle.negative)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if updater.updateAvailable, let version = updater.latestVersion, updater.downloadURL != nil {
                HStack(spacing: 8) {
                    Text("Version \(version) available")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button {
                        updater.startDownload()
                    } label: {
                        Label("Download update", systemImage: "square.and.arrow.down")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true))
                    .fixedSize()
                    .help("Downloads the update. Installation requires confirmation.")
                }
            } else if updater.error == nil, updater.latestVersion != nil {
                Text("Up to date")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.positive)
            }
        }
    }
}

private struct FieldBlock<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        DSFieldGroup(title: title) { content }
    }
}

private struct ScriptPreviewList: View {
    let scripts: [PackageScript]
    @Binding var selectedScript: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Scripts")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(WorkspaceStyle.mutedInk)

            VStack(spacing: 4) {
                ForEach(scripts) { script in
                    Button {
                        selectedScript = script.name
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: selectedScript == script.name ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selectedScript == script.name ? WorkspaceStyle.ink : WorkspaceStyle.subtleInk)

                            Text(script.name)
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(WorkspaceStyle.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(width: 92, alignment: .leading)

                            Text(script.body)
                                .font(.caption)
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                    }
                    .buttonStyle(WorkspaceButton(selected: selectedScript == script.name))
                    .accessibilityAddTraits(selectedScript == script.name ? .isSelected : [])
                    .help("\(script.name): \(script.body)")
                }
            }
        }
    }
}

private struct SettingsBlock<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        DSSurfaceCard(padding: DSTokens.Space.xl, spacing: DSTokens.Space.lg + 2) { content }
    }
}

private struct ProjectPreferenceRow: View {
    @EnvironmentObject private var model: AppModel
    let project: ManualProject
    @ViewState private var hovered = false

    var body: some View {
        HStack(spacing: 12) {
            WorkspaceIconSlot(symbol: "folder", size: 30, iconSize: 13)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(project.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)
                        .lineLimit(1)
                    Text(verbatim: ":\(project.port)")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            WorkspaceStyle.surfaceWell,
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                }

                HStack(spacing: 10) {
                    Text(verbatim: project.command)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .lineLimit(1)
                    Text(verbatim: abbreviatedHomePath(project.cwd))
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 3) {
                IconActionButton("Start", systemImage: "play.fill") {
                    model.start(project)
                }
                IconActionButton("Reveal in Finder", systemImage: "folder") {
                    model.revealProject(project)
                }
                IconActionButton("Remove", systemImage: "trash", role: .destructive) {
                    model.removeProject(id: project.id)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(
            hovered ? WorkspaceStyle.rowHovered : Color.clear,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous)
        )
        .onHover { hovered = $0 }
    }
}

struct LogView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Last launch")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                Spacer()
                if !text.isEmpty {
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .accessibilityLabel("Copy launch log")
                }
            }

            Text(text.isEmpty ? "No logs for this launch yet." : text)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(10)
                .background(
                    WorkspaceStyle.surfaceWell,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
        }
    }
}

private func byteString(_ bytes: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .memory)
}

private func abbreviatedHomePath(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    if path.hasPrefix(home) { return "~" + path.dropFirst(home.count) }
    return path
}

private func formatMemory(bytes: UInt64, megabytes: Double) -> String {
    if bytes > 0 {
        return byteString(bytes)
    }
    if megabytes >= 1024 {
        return String(format: "%.1f GB", megabytes / 1024)
    }
    return String(format: "%.0f MB", megabytes)
}
