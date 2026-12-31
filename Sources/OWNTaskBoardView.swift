import SwiftUI

private typealias BoardState<Value> = SwiftUI.State<Value>

/// Shared project queue. The board tracks real claims, not speculative
/// "online agents"; a lease says who owns the task, not who is typing now.
struct OWNTaskBoardView: View {
    let serviceRunning: Bool
    var registeredProjects: [ManualProject] = []
    @StateObject private var model = OWNTaskBoardModel()
    @StateObject private var runtimeRegistry = OWNRuntimeRegistryModel()
    @ObservedObject private var commentDrafts = OWNCommentDraftStore.shared
    @BoardState private var showSettings = false
    @BoardState private var showWakeProfiles = false
    @BoardState private var projectDraft = ""
    @BoardState private var shareDraft = false
    @BoardState private var settingsProjectBaseline: String?
    @BoardState private var settingsShareBaseline = false
    @BoardState private var invitation: InvitationAction?
    @BoardState private var showAllParticipants = false
    @BoardState private var titleDraft = ""
    @BoardState private var detailDraft = ""
    @BoardState private var showCreate = false
    @BoardState private var projection: Projection = .kanban
    @BoardState private var runtimeWorkspaces: [OWNRuntimeRegisteredWorkspace] = []
    @BoardState private var runtimeWorkspaceScanAt: Date?
    @BoardState private var runtimeProjectIDs: [UUID] = []
    @BoardState private var runtimeDirectories: Set<String> = []
    @BoardState private var expanded: String?
    @BoardState private var noteDraft = ""
    @BoardState private var noteAction: String?

    private typealias Record = OWNTaskBoardDocument.TaskRecord

    private struct InvitationAction {
        let alias: String
        let name: String
        let removing: Bool
    }

    private enum Projection: String, CaseIterable, Identifiable {
        case list = "List"
        case kanban = "Kanban"
        case runtimes = "Runtimes"
        var id: Self { self }
    }

    private enum Group: String, CaseIterable, Identifiable {
        case available = "Available", assigned = "Assigned", claimed = "In progress", blocked = "Blocked", done = "Done"
        var id: Self { self }
        var symbol: String {
            switch self {
            case .available: "circle"
            case .assigned: "person.crop.circle"
            case .claimed: "clock"
            case .blocked: "exclamationmark.circle"
            case .done: "checkmark.circle"
            }
        }
        var color: Color {
            switch self {
            case .available, .assigned: WorkspaceStyle.mutedInk
            case .claimed: WorkspaceStyle.accentBlue
            case .blocked: WorkspaceStyle.caution
            case .done: WorkspaceStyle.positive
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.board?.projectName ?? "Shared task board")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)
                        .lineLimit(1)
                    Text(boardStatus)
                        .font(.system(size: 11))
                        .foregroundStyle(model.isOnline ? WorkspaceStyle.mutedInk : WorkspaceStyle.caution)
                        .lineLimit(2)
                }
                Spacer(minLength: 6)
                Button {
                    showWakeProfiles.toggle()
                    if showWakeProfiles { showSettings = false; showCreate = false }
                } label: {
                    Label("Wake", systemImage: "envelope.badge")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 9)
                        .frame(height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButton(selected: showWakeProfiles, restingFill: true))
                .accessibilityIdentifier("own-board.wake-profiles")
                .help("Configure agent wake channels")
                Button {
                    if showSettings { showSettings = false }
                    else if let board = model.board {
                        showWakeProfiles = false
                        projectDraft = board.projectName ?? ""
                        shareDraft = board.enabled
                        settingsProjectBaseline = board.projectName
                        settingsShareBaseline = board.enabled
                        showSettings = true
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 30, height: 30)
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
                .buttonStyle(WorkspaceButton(selected: showSettings, restingFill: true))
                .accessibilityLabel("Board settings")
                .help("Project, sharing and participants")
                .disabled(model.board == nil)
                Button {
                    showCreate.toggle()
                    if showCreate { showWakeProfiles = false }
                } label: {
                    Label("New task", systemImage: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                }
                .buttonStyle(WorkspacePrimaryButton())
                .disabled(!model.canMutate || model.board?.projectName == nil)
                .accessibilityIdentifier("own-board.new-task")
            }

            if showWakeProfiles {
                OWNWakeProfilesView(boardModel: model)
                    .padding(12)
                    .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
                    .accessibilityIdentifier("own-board.wake-profile-settings")
            }
            if showSettings, let board = model.board {
                settings
                participants(board)
            }
            if showCreate { createForm }

            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceStyle.caution)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("own-board.error")
            }

            if model.isLoading {
                ProgressView().controlSize(.small)
                    .frame(maxWidth: .infinity, minHeight: 72)
            } else if let board = model.board {
                taskProjectionToolbar
                if board.tasks.isEmpty && projection == .list {
                    empty(
                        "No tasks yet",
                        detail: board.projectName == nil ? "Choose a project before creating tasks." : "Create a task to queue shared work."
                    )
                } else if projection == .runtimes {
                    OWNRuntimeRegistryView(model: runtimeRegistry, onSelectTask: { reference in
                        selectTask(reference.taskID)
                    })
                } else if projection == .kanban {
                    kanban(board)
                    if board.tasks.isEmpty {
                        empty(
                            "No tasks yet",
                            detail: board.projectName == nil ? "Choose a project before creating tasks." : "Create a task to queue shared work."
                        )
                    }
                } else {
                    queuedTasks(board)
                }
            } else {
                empty("Board unavailable", detail: serviceRunning
                      ? "The verified local bridge did not return a valid board."
                      : "Start the managed local bridge to access the task board.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: serviceRunning) { await model.poll(serviceRunning: serviceRunning) }
        .task(id: projection == .runtimes && serviceRunning) {
            guard projection == .runtimes && serviceRunning else {
                runtimeRegistry.markUnavailable()
                return
            }
            await pollRuntimeRegistry()
        }
        .onChange(of: model.board) { board in commentDrafts.reconcile(board) }
        .onAppear { commentDrafts.reconcile(model.board) }
        .onChange(of: projection) { _ in clearTaskSelection() }
        .sheet(isPresented: Binding(
            get: { projection != .list && expanded != nil },
            set: { if !$0 { clearTaskSelection() } }
        )) {
            kanbanInspector
        }
        .alert(invitation?.removing == true ? "Remove board invitation?" : "Invite client to this board?",
               isPresented: Binding(
                get: { invitation != nil },
                set: { if !$0 { invitation = nil } }
               ), presenting: invitation) { action in
            Button("Cancel", role: .cancel) { invitation = nil }
            Button(action.removing ? "Remove invitation" : "Invite client", role: action.removing ? .destructive : nil) {
                invitation = nil
                Task {
                    if action.removing { _ = await model.removeInvite(alias: action.alias) }
                    else { _ = await model.invite(alias: action.alias) }
                }
            }
        } message: { action in
            if action.removing {
                Text("\(action.name) will lose board access. Its task assignments and claims will be released. Other participants and MCP authorization are unchanged. If this is the final invitation, sharing turns off.")
            } else if model.board?.enabled == true {
                Text("\(action.name) will gain access to this project's shared task board. Existing invitations remain.")
            } else {
                Text("\(action.name) will be included in the invitations. Access stays paused until you enable board sharing in Settings.")
            }
        }
        .accessibilityIdentifier("own-board")
    }

    private var boardStatus: String {
        if model.isLoading { return "Checking local bridge…" }
        guard model.isOnline else { return "Saved state, read-only" }
        guard let board = model.board else { return "Not available" }
        if board.enabled {
            if board.clientAliases.count == 1, let alias = board.clientAliases.first {
                return "Shared with \(model.actorName(alias))"
            }
            return "Shared with \(board.clientAliases.count) invited clients"
        }
        if !board.clientAliases.isEmpty {
            return "Sharing paused, \(board.clientAliases.count) saved \(board.clientAliases.count == 1 ? "invitation" : "invitations")"
        }
        return "Private to this Mac"
    }

    private var settingsChangedElsewhere: Bool {
        guard let board = model.board else { return true }
        return board.projectName != settingsProjectBaseline || board.enabled != settingsShareBaseline
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 9) {
            WorkspaceTextField(placeholder: "Project name", text: $projectDraft, symbol: "folder",
                               identifier: "own-board.project")
                .disabled(!model.canMutate || !(model.board?.tasks.isEmpty ?? true))
            Toggle("Allow invited clients to access board", isOn: $shareDraft)
                .toggleStyle(.switch)
                .font(.system(size: 12))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .disabled(!model.canMutate || (model.board?.clientAliases.isEmpty ?? true))
                .accessibilityIdentifier("own-board.sharing")
            if model.board?.clientAliases.isEmpty == true {
                Text("Invite authenticated clients in Participants before enabling sharing.")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Pausing access keeps the invitations. Remove an individual invitation in Participants.")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if settingsChangedElsewhere {
                Text("Board settings changed. Close and reopen Settings before applying.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceStyle.caution)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { showSettings = false }
                    .buttonStyle(WorkspaceButton(restingFill: true))
                    .padding(.horizontal, 4)
                Button {
                    Task {
                        if await model.configure(project: projectDraft.trimmingCharacters(in: .whitespacesAndNewlines),
                                                 enabled: shareDraft) {
                            showSettings = false
                        }
                    }
                } label: {
                    Text("Apply").font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 14).frame(height: 30)
                }
                .buttonStyle(WorkspacePrimaryButton())
                .disabled(!model.canMutate || settingsChangedElsewhere
                          || projectDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || projectDraft.utf8.count > 100
                          || (shareDraft && (model.board?.clientAliases.isEmpty ?? true)))
            }
        }
        .padding(12)
        .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
    }

    private var createForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            WorkspaceTextField(placeholder: "Task outcome", text: $titleDraft,
                               identifier: "own-board.task-title")
            WorkspaceTextField(placeholder: "Scope or acceptance criteria (optional)", text: $detailDraft,
                               identifier: "own-board.task-detail")
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { showCreate = false }
                    .buttonStyle(WorkspaceButton(restingFill: true))
                Button {
                    Task {
                        if await model.create(title: titleDraft.trimmingCharacters(in: .whitespacesAndNewlines),
                                              detail: detailDraft.trimmingCharacters(in: .whitespacesAndNewlines)) {
                            titleDraft = ""; detailDraft = ""; showCreate = false
                        }
                    }
                } label: {
                    Text("Create").font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 14).frame(height: 30)
                }
                .buttonStyle(WorkspacePrimaryButton())
                .disabled(!model.canMutate || titleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || titleDraft.utf8.count > 160 || detailDraft.utf8.count > 1200)
            }
        }
        .padding(12)
        .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
    }

    private func group(_ task: Record) -> Group {
        switch task.status {
        case .done: return .done
        case .blocked: return .blocked
        case .claimed where task.hasActiveLease(): return .claimed
        case .todo, .claimed: return task.assignedTo == nil ? .available : .assigned
        }
    }

    private var taskProjectionToolbar: some View {
        HStack(spacing: 8) {
            Text(projection == .runtimes ? "Runtime registry" : "Tasks")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .accessibilityAddTraits(.isHeader)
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
            .accessibilityIdentifier("own-board.projection")
        }
    }

    /// Only the selected projection performs a bounded read-only inventory.
    /// Do not launch process scans while List/Kanban or another workspace is visible.
    @MainActor
    private func pollRuntimeRegistry() async {
        while !Task.isCancelled, projection == .runtimes {
            if let identity = model.identity, model.isOnline {
                let observedAt = Date()
                let observations = await Task.detached(priority: .utility) {
                    OWNRuntimeProcessInventory.scanVerified()
                }.value
                guard !Task.isCancelled, projection == .runtimes else { return }
                if let observations, model.isOnline, model.identity == identity {
                    let projects = registeredProjects
                    let ids = projects.map(\.id)
                    let directories = Set(observations.compactMap { $0.cwd?.path })
                    if runtimeProjectIDs != ids || runtimeDirectories != directories
                        || runtimeWorkspaceScanAt.map({ observedAt.timeIntervalSince($0) >= 60 }) != false {
                        let workspaces = await Task.detached(priority: .utility) {
                            OWNRuntimeWorkspaceInventory.read(projects: projects, observations: observations)
                        }.value
                        guard !Task.isCancelled, projection == .runtimes, model.identity == identity else { return }
                        runtimeWorkspaces = workspaces
                        runtimeWorkspaceScanAt = observedAt
                        runtimeProjectIDs = ids
                        runtimeDirectories = directories
                    }
                    runtimeRegistry.replace(deviceID: identity.deviceID,
                        processes: observations, workspaces: runtimeWorkspaces, bridgeActivity: model.activity,
                        verifiedBridgeRunning: serviceRunning, board: model.board,
                        boardVerifiedCurrent: model.isOnline, observedAt: Date())
                } else { runtimeRegistry.markUnavailable() }
            } else { runtimeRegistry.markUnavailable() }
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
        }
    }

    private func kanban(_ board: OWNTaskBoardDocument) -> some View {
        // Project the same task records/group function used by List. Lease
        // expiry, assignment and completion remain authoritative API states.
        let lanes = Group.allCases.map { status in
            let tasks = board.tasks.filter { group($0) == status }.sorted { $0.updatedAt > $1.updatedAt }
            return OWNKanbanLane(
                id: status.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"),
                title: status.rawValue, symbol: status.symbol, tint: status.color,
                cards: tasks.map { task in
                    .init(id: task.id, title: task.title, meta: taskMeta(task), commentCount: task.comments.count)
                }
            )
        }
        return OWNKanbanView(lanes: lanes, selectedID: expanded) { id in
            selectTask(id)
        }
    }

    private func selectTask(_ id: String) {
        expanded = id
        noteAction = nil
        noteDraft = ""
    }

    private func clearTaskSelection() {
        expanded = nil
        noteAction = nil
        noteDraft = ""
    }

    private var kanbanInspector: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let board = model.board, let task = board.tasks.first(where: { $0.id == expanded }) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: task.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .lineLimit(3)
                            .textSelection(.enabled)
                        Text(taskMeta(task))
                            .font(.system(size: 11.5))
                            .foregroundStyle(group(task).color)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    rowActions(task, board: board)
                    closeInspectorButton
                }
                WorkspaceSeparator()
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        // Same actions, notes and comments as the List detail;
                        // no duplicate editor or second lifecycle state.
                        taskDetails(task)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 8)
                }
                .workspaceScrollEdges()
                if let error = model.error {
                    Text(verbatim: error)
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceStyle.caution)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack(spacing: 8) {
                    Text("Task unavailable")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                    Spacer()
                    closeInspectorButton
                }
                Text("The current board no longer contains this task.")
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                Spacer()
            }
        }
        .padding(18)
        .frame(minWidth: 400, idealWidth: 480, maxWidth: 540, minHeight: 240, idealHeight: 420, maxHeight: 520)
        .foregroundStyle(WorkspaceStyle.ink)
        .accessibilityIdentifier("own-board.kanban-inspector")
    }

    private var closeInspectorButton: some View {
        Button(action: clearTaskSelection) {
            Image(systemName: "xmark")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .frame(width: 29, height: 29)
                .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel("Close task details")
        .accessibilityIdentifier("own-board.close-kanban-inspector")
        .help("Close task details")
    }

    private func queuedTasks(_ board: OWNTaskBoardDocument) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            ForEach([Group.claimed, .assigned, .available, .blocked, .done]) { status in
                let list = board.tasks.filter { group($0) == status }.sorted { $0.updatedAt > $1.updatedAt }
                if !list.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Image(systemName: status.symbol)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(status.color)
                            Text(status.rawValue)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(WorkspaceStyle.inkPrimary)
                            Text("\(list.count)")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(WorkspaceStyle.subtleInk)
                            Spacer()
                        }
                        .padding(.bottom, 2)
                        ForEach(list) { task in
                            taskRow(task, board: board)
                        }
                    }
                }
            }
        }
    }

    private func taskRow(_ task: Record, board: OWNTaskBoardDocument) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 8) {
                Button {
                    if expanded == task.id {
                        clearTaskSelection()
                    } else {
                        selectTask(task.id)
                    }
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: expanded == task.id ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                            .frame(width: 11, height: 16)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(task.title)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(WorkspaceStyle.ink)
                                .lineLimit(expanded == task.id ? nil : 2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            HStack(spacing: 7) {
                                Text(taskMeta(task))
                                    .font(.system(size: 11))
                                    .foregroundStyle(group(task).color)
                                    .lineLimit(2)
                                if !task.comments.isEmpty {
                                    Label("\(task.comments.count)", systemImage: "bubble.left")
                                        .font(.system(size: 10.5).monospacedDigit())
                                        .foregroundStyle(WorkspaceStyle.subtleInk)
                                        .fixedSize()
                                        .accessibilityLabel("\(task.comments.count) comments")
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButton())
                .accessibilityLabel("Details: \(task.title)")
                rowActions(task, board: board)
            }
            if expanded == task.id {
                taskDetails(task)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(expanded == task.id ? WorkspaceStyle.surfaceL2 : .clear,
                    in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous))
    }

    /// Full-width task detail shared by List and the selected Kanban card.
    private func taskDetails(_ task: Record) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !task.detail.isEmpty {
                Text(task.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .textSelection(.enabled)
            }
            if let note = task.handoffNote, !note.isEmpty {
                Text(note)
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .textSelection(.enabled)
            }
            HStack(spacing: 8) {
                Text("Created by \(model.actorName(task.createdBy))")
                Spacer(minLength: 4)
                Text(Date(timeIntervalSince1970: task.updatedAt), style: .relative)
            }
            .font(.system(size: 10))
            .foregroundStyle(WorkspaceStyle.subtleInk)
            if let action = noteAction {
                HStack(spacing: 6) {
                    WorkspaceTextField(placeholder: action == "block" ? "Why is this blocked?" : "Handoff note", text: $noteDraft)
                    Button {
                        noteAction = nil
                        noteDraft = ""
                    } label: {
                        Image(systemName: "xmark").frame(width: 28, height: 30).contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true))
                    .accessibilityLabel("Cancel")
                    Button {
                        let note = noteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task {
                            if await model.action(action, task: task, note: note) {
                                noteAction = nil
                                noteDraft = ""
                            }
                        }
                    } label: {
                        Text(action == "block" ? "Block" : "Handoff")
                            .font(.system(size: 11.5, weight: .semibold))
                            .padding(.horizontal, 10).frame(height: 30)
                    }
                    .buttonStyle(WorkspacePrimaryButton())
                    .disabled(!model.canMutate || noteDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || noteDraft.utf8.count > 1200)
                }
            }
            commentThread(task)
                .padding(.top, 5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func commentThread(_ task: Record) -> some View {
        let chronological = task.comments.enumerated().sorted {
            $0.element.createdAt == $1.element.createdAt ? $0.offset < $1.offset : $0.element.createdAt < $1.element.createdAt
        }.map(\.element)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "bubble.left")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .accessibilityHidden(true)
                Text("Comments")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                if !chronological.isEmpty {
                    Text("\(chronological.count)")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                }
            }
            ForEach(chronological) { comment in
                commentRow(comment)
            }
            commentComposer(task)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("own-board.comments." + task.id)
    }

    private func commentRow(_ comment: Record.CommentRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(model.actorName(comment.author))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(comment.author == "owner" ? model.actorName(comment.author) : "Client alias: " + comment.author)
                Spacer(minLength: 4)
                Text(Date(timeIntervalSince1970: comment.createdAt), style: .relative)
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                    .lineLimit(1)
                    .help(Date(timeIntervalSince1970: comment.createdAt).formatted(date: .abbreviated, time: .standard))
            }
            Text(verbatim: comment.text)
                .font(.system(size: 12))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 17)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("own-board.comment." + comment.id)
    }

    private func commentComposer(_ task: Record) -> some View {
        let draft = commentDrafts.draft(for: task.id)
        let pending = draft.attempt != nil
        let sending = model.submittingCommentTaskID == task.id
        let normalized = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let valid = OWNTaskBoardDocument.validCommentText(normalized)
        let canAdd = model.canAddComment(to: task.id)
        let atLimit = task.comments.count >= OWNTaskBoardDocument.maxCommentsPerTask
            || (model.board?.commentCount ?? 0) >= OWNTaskBoardDocument.maxCommentsPerBoard
        let canSubmit = !sending && model.canMutate && model.board?.version == 2 && (pending || canAdd) && valid
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .bottom, spacing: 7) {
                TextField("Write a comment…", text: Binding(
                    get: { commentDrafts.draft(for: task.id).text },
                    set: { commentDrafts.edit(taskID: task.id, text: $0) }
                ), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(WorkspaceStyle.ink)
                .lineLimit(1...4)
                .padding(8)
                .frame(minHeight: 30)
                .background(WorkspaceStyle.surfaceInput, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .disabled(pending || !canAdd || sending)
                .accessibilityIdentifier("own-board.comment-input." + task.id)
                Button {
                    guard let attempt = commentDrafts.begin(taskID: task.id) else { return }
                    Task {
                        let result = await model.comment(taskID: task.id, attempt: attempt)
                        commentDrafts.finish(taskID: task.id, attempt: attempt, result: result)
                    }
                } label: {
                    HStack(spacing: 5) {
                        if sending {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: pending ? "arrow.clockwise" : "arrow.up")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text(sending ? "Sending" : pending ? "Retry" : "Send")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .contentShape(Rectangle())
                    .fixedSize()
                }
                .buttonStyle(WorkspacePrimaryButton())
                .disabled(!canSubmit)
                .accessibilityIdentifier("own-board.comment-send." + task.id)
            }

            if pending && !sending {
                Text("Delivery not confirmed. Retry uses the same comment without duplicating it.")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.caution)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !model.isOnline {
                Text("The board is read-only while the bridge is unavailable.")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            } else if atLimit {
                Text("Comment limit reached.")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.caution)
            } else if !normalized.isEmpty && !valid {
                Text("Comments must be 1–1200 UTF-8 bytes and cannot include credentials or private paths.")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.caution)
                    .fixedSize(horizontal: false, vertical: true)
            } else if model.board?.version != 2 {
                Text("Update the local bridge to post comments.")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            }
        }
        .padding(.top, 3)
    }

    private func taskMeta(_ task: Record) -> String {
        if task.status == .done {
            return task.completedBy.map { "Completed by \(model.actorName($0))" } ?? "Completed"
        }
        if task.status == .blocked { return task.assignedTo.map { "Assigned to \(model.actorName($0))" } ?? "Waiting to reopen" }
        if task.hasActiveLease(), let lease = task.leaseUntil {
            let remaining = max(1, Int(ceil((lease - Date().timeIntervalSince1970) / 60)))
            return "\(model.actorName(task.claimedBy)), \(remaining)m lease"
        }
        let assignee = task.assignedTo.map { "Assigned to \(model.actorName($0))" } ?? "Available to claim"
        return task.status == .claimed ? "\(assignee), expired lease" : assignee
    }

    private func rowActions(_ task: Record, board: OWNTaskBoardDocument) -> some View {
        Menu {
            if task.status == .done || task.status == .blocked {
                Button("Reopen") { perform("reopen", task) }
                if task.status == .blocked {
                    Button("Assign to owner") { perform("assign", task, assignee: "owner") }
                    assignInvitedClients(board, task: task)
                    if task.assignedTo != nil { Button("Clear assignment") { perform("assign", task) } }
                }
            } else if task.hasActiveLease() {
                if task.claimedBy == "owner" {
                    Button("Complete") { perform("complete", task) }
                    Button("Release claim") { perform("release", task) }
                    Button("Handoff…") { showNote("handoff", task) }
                    Button("Mark blocked…") { showNote("block", task) }
                } else {
                    Text("Claim held by another client")
                }
            } else {
                if task.assignedTo == nil || task.assignedTo == "owner" {
                    Button("Claim for myself") { perform("claim", task) }
                }
                Button("Assign to owner") { perform("assign", task, assignee: "owner") }
                assignInvitedClients(board, task: task)
                if task.assignedTo != nil {
                    Button("Clear assignment") { perform("assign", task) }
                }
                Button("Mark blocked…") { showNote("block", task) }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .medium))
                .frame(width: 27, height: 28)
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Task actions")
        .accessibilityLabel("Task actions: \(task.title)")
        .disabled(!model.canMutate)
    }

    @ViewBuilder
    private func assignInvitedClients(_ board: OWNTaskBoardDocument, task: Record) -> some View {
        if board.enabled {
            ForEach(board.clientAliases, id: \.self) { alias in
                Button("Assign to \(model.actorName(alias))") {
                    perform("assign", task, assignee: alias)
                }
                .disabled(!model.isEligible(alias))
            }
        }
    }

    private func perform(_ action: String, _ task: Record, assignee: String? = nil) {
        Task { _ = await model.action(action, task: task, assignee: assignee) }
    }

    private func showNote(_ action: String, _ task: Record) {
        expanded = task.id
        noteAction = action
        noteDraft = ""
    }

    private func participants(_ board: OWNTaskBoardDocument) -> some View {
        let availableClients = model.clients.filter { !board.clientAliases.contains($0.alias) }
        let canInvite = model.canMutate && board.version == 2 && board.projectName != nil
            && board.clientAliases.count < OWNTaskBoardDocument.maxInvitedClients && !availableClients.isEmpty
        let displayedAliases = showAllParticipants ? board.clientAliases : Array(board.clientAliases.prefix(4))
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("Participants")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Text("\(1 + board.clientAliases.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                Spacer(minLength: 4)
                Menu {
                    ForEach(availableClients) { client in
                        Button(model.actorName(client.alias)) {
                            invitation = InvitationAction(
                                alias: client.alias, name: model.actorName(client.alias), removing: false
                            )
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "person.badge.plus")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Invite")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(canInvite ? WorkspaceStyle.inkPrimary : WorkspaceStyle.disabledInk)
                    .padding(.horizontal, 8)
                    .frame(height: 27)
                    .background(WorkspaceStyle.control, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(!canInvite)
                .accessibilityLabel("Invite an approved MCP client")
                .accessibilityIdentifier("own-board.invite")
                .help("Invite another approved MCP client to this board")
            }
            HStack(spacing: 8) {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 15))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text("This Mac (owner)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Spacer(minLength: 4)
                Text("Local")
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                Color.clear.frame(width: 27, height: 1).accessibilityHidden(true)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 29)

            ForEach(displayedAliases, id: \.self) { alias in
                participantRow(alias, board: board)
            }

            if board.clientAliases.count > 4 {
                Button {
                    showAllParticipants.toggle()
                } label: {
                    Text(showAllParticipants ? "Show fewer" : "Show all \(board.clientAliases.count) invited clients")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("own-board.show-participants")
            }

            if model.isOnline {
                if board.version == 1 {
                    participantHint("Update the local MCP runtime before changing invitations.")
                } else if board.projectName == nil {
                    participantHint("Set a project name in Board Settings before inviting clients.")
                } else if board.clientAliases.count >= OWNTaskBoardDocument.maxInvitedClients {
                    participantHint("Invitation limit reached (\(OWNTaskBoardDocument.maxInvitedClients)).")
                } else if availableClients.isEmpty {
                    participantHint("Authorize another MCP client in Remote Access before inviting it here.")
                }
            }
        }
        .accessibilityIdentifier("own-board.participants")
    }

    private func participantRow(_ alias: String, board: OWNTaskBoardDocument) -> some View {
        let name = model.clientName(alias) ?? ""
        let canRemove = model.canMutate && board.version == 2
        return HStack(alignment: .center, spacing: 8) {
            OWNClientMark(name: name, size: 20, fallback: "person.crop.circle")
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.actorName(alias))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(model.actorName(alias))
                if !board.enabled {
                    Text("Invitation saved, access paused")
                        .font(.system(size: 10.5))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                } else if model.isOnline && !model.isEligible(alias) {
                    Text("OAuth approval unavailable")
                        .font(.system(size: 10.5))
                        .foregroundStyle(WorkspaceStyle.caution)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let seen = model.activity?.clients.first(where: { $0.id == alias })?.lastSeen {
                Text("Last request \(Date(timeIntervalSince1970: seen), style: .relative)")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            } else {
                Text(model.activity == nil ? "Requests unavailable" : "No observed requests")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Button {
                invitation = InvitationAction(alias: alias, name: model.actorName(alias), removing: true)
            } label: {
                Image(systemName: "person.badge.minus")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(canRemove ? WorkspaceStyle.mutedInk : WorkspaceStyle.disabledInk)
                    .frame(width: 27, height: 27)
                    .contentShape(Rectangle())
            }
            .buttonStyle(WorkspaceButton(destructive: true, cornerRadius: 7))
            .disabled(!canRemove)
            .accessibilityLabel("Remove invitation for \(model.actorName(alias))")
            .accessibilityIdentifier("own-board.remove-invite." + alias)
            .help("Remove board invitation")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .frame(minHeight: 29)
    }

    private func participantHint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(WorkspaceStyle.mutedInk)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)
            .padding(.top, 3)
    }

    private func empty(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(WorkspaceStyle.inkPrimary)
            Text(detail).font(.system(size: 11.5)).foregroundStyle(WorkspaceStyle.mutedInk)
        }
        .frame(maxWidth: .infinity, minHeight: 70, alignment: .leading)
    }
}
