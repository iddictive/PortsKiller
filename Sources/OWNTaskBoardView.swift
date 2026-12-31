import SwiftUI

private typealias BoardState<Value> = SwiftUI.State<Value>

/// Shared project queue. The board tracks real claims, not speculative
/// "online agents"; a lease says who owns the task, not who is typing now.
struct OWNTaskBoardView: View {
    let serviceRunning: Bool
    @StateObject private var model = OWNTaskBoardModel()
    @BoardState private var showSettings = false
    @BoardState private var projectDraft = ""
    @BoardState private var inviteDraft = ""
    @BoardState private var shareDraft = false
    @BoardState private var titleDraft = ""
    @BoardState private var detailDraft = ""
    @BoardState private var showCreate = false
    @BoardState private var expanded: String?
    @BoardState private var noteDraft = ""
    @BoardState private var noteAction: String?

    private typealias Record = OWNTaskBoardDocument.TaskRecord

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
                    if showSettings { showSettings = false }
                    else if let board = model.board {
                        projectDraft = board.projectName ?? ""
                        inviteDraft = board.clientAlias ?? ""
                        shareDraft = board.enabled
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
                .help("Choose a project and invited client")
                .disabled(!model.canMutate)
                Button {
                    showCreate.toggle()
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

            if showSettings, model.board != nil { settings }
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
                if board.tasks.isEmpty {
                    empty(
                        "No tasks yet",
                        detail: board.projectName == nil ? "Choose a project before creating tasks." : "Create a task to queue shared work."
                    )
                } else {
                    queuedTasks(board)
                }
                clientsLine(board)
            } else {
                empty("Board unavailable", detail: serviceRunning
                      ? "The verified local bridge did not return a valid board."
                      : "Start the managed local bridge to access the task board.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: serviceRunning) { await model.poll(serviceRunning: serviceRunning) }
        .accessibilityIdentifier("own-board")
    }

    private var boardStatus: String {
        if model.isLoading { return "Checking local bridge…" }
        guard model.isOnline else { return "Saved state · Read-only" }
        guard let board = model.board else { return "Not available" }
        if board.enabled, let client = board.clientAlias {
            return "Shared with \(model.actorName(client))"
        }
        return "Private to this Mac"
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 9) {
            WorkspaceTextField(placeholder: "Project name", text: $projectDraft, symbol: "folder",
                               identifier: "own-board.project")
                .disabled(!(model.board?.tasks.isEmpty ?? true))
            Toggle("Share board with invited client", isOn: $shareDraft)
                .toggleStyle(.switch)
                .font(.system(size: 12))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
            Picker("Invited client", selection: $inviteDraft) {
                Text("None").tag("")
                if !inviteDraft.isEmpty, !model.clients.contains(where: { $0.alias == inviteDraft }) {
                    Text("Previously invited [\(String(inviteDraft.prefix(8)))]").tag(inviteDraft)
                }
                ForEach(model.clients) { client in
                    Text("\(client.name) [\(String(client.alias.prefix(8)))]").tag(client.alias)
                }
            }
            .font(.system(size: 12))
            Text("Invite only the client that should see this project. Labels are self-reported; the alias identifies the authenticated client.")
                .font(.system(size: 11))
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { showSettings = false }
                    .buttonStyle(WorkspaceButton(restingFill: true))
                    .padding(.horizontal, 4)
                Button {
                    Task {
                        if await model.configure(project: projectDraft.trimmingCharacters(in: .whitespacesAndNewlines),
                                                 enabled: shareDraft,
                                                 clientAlias: !inviteDraft.isEmpty ? inviteDraft : nil) {
                            showSettings = false
                        }
                    }
                } label: {
                    Text("Apply").font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 14).frame(height: 30)
                }
                .buttonStyle(WorkspacePrimaryButton())
                .disabled(!model.canMutate || projectDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || projectDraft.utf8.count > 100 || (shareDraft && inviteDraft.isEmpty))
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
                        expanded = nil
                    } else {
                        expanded = task.id
                    }
                    noteAction = nil
                    noteDraft = ""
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
                            Text(taskMeta(task))
                                .font(.system(size: 11))
                                .foregroundStyle(group(task).color)
                                .lineLimit(2)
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
                            Image(systemName: "xmark").frame(width: 28, height: 30)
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
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(expanded == task.id ? WorkspaceStyle.surfaceL2 : .clear,
                    in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous))
    }

    private func taskMeta(_ task: Record) -> String {
        if task.status == .done {
            return task.completedBy.map { "Completed by \(model.actorName($0))" } ?? "Completed"
        }
        if task.status == .blocked { return task.assignedTo.map { "Assigned to \(model.actorName($0))" } ?? "Waiting to reopen" }
        if task.hasActiveLease(), let lease = task.leaseUntil {
            let remaining = max(1, Int(ceil((lease - Date().timeIntervalSince1970) / 60)))
            return "\(model.actorName(task.claimedBy)) · \(remaining)m lease"
        }
        let assignee = task.assignedTo.map { "Assigned to \(model.actorName($0))" } ?? "Available to claim"
        return task.status == .claimed ? "\(assignee) · Expired lease" : assignee
    }

    private func rowActions(_ task: Record, board: OWNTaskBoardDocument) -> some View {
        Menu {
            if task.status == .done || task.status == .blocked {
                Button("Reopen") { perform("reopen", task) }
                if task.status == .blocked {
                    Button("Assign to owner") { perform("assign", task, assignee: "owner") }
                    if let alias = board.clientAlias, board.enabled {
                        Button("Assign to invited client") { perform("assign", task, assignee: alias) }
                    }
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
                if let alias = board.clientAlias, board.enabled {
                    Button("Assign to invited client") { perform("assign", task, assignee: alias) }
                }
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

    private func perform(_ action: String, _ task: Record, assignee: String? = nil) {
        Task { _ = await model.action(action, task: task, assignee: assignee) }
    }

    private func showNote(_ action: String, _ task: Record) {
        expanded = task.id
        noteAction = action
        noteDraft = ""
    }

    private func clientsLine(_ board: OWNTaskBoardDocument) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Participants")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.mutedInk)
            HStack(spacing: 7) {
                Image(systemName: "person.crop.circle")
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                Text("This Mac (owner)")
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Spacer()
                Text("Local")
                    .foregroundStyle(WorkspaceStyle.subtleInk)
            }
            .font(.system(size: 11.5))
            if board.enabled, let alias = board.clientAlias {
                HStack(spacing: 7) {
                    OWNClientMark(name: model.clients.first(where: { $0.alias == alias })?.name
                                    ?? model.activity?.clients.first(where: { $0.id == alias })?.name ?? "",
                                  size: 20, fallback: "person.crop.circle")
                    Text(model.actorName(alias))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                        .lineLimit(1)
                    Spacer()
                    if let seen = model.activity?.clients.first(where: { $0.id == alias })?.lastSeen {
                        Text("Last request \(Date(timeIntervalSince1970: seen), style: .relative)")
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    } else {
                        Text(model.activity == nil ? "Requests unavailable" : "No observed requests")
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                }
                .font(.system(size: 11.5))
            }
        }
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
