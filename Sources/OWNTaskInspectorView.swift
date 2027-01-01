import SwiftUI

private typealias InspectorState<Value> = SwiftUI.State<Value>

/// Integrated right-side Task Inspector (`Task ≠ Chat`).
/// Displays task metadata, dependencies, linked multi-provider sessions,
/// zero-bloat APFS CoW shadow patch actions, human review controls, and comments.
struct OWNTaskInspectorView: View {
    let task: OWNTaskBoardDocument.TaskRecord
    let board: OWNTaskBoardDocument
    @ObservedObject var model: OWNTaskBoardModel
    @ObservedObject var orchestrator: OWNOrchestrator
    @ObservedObject var worktrees: OWNWorktreeManager
    @ObservedObject private var commentDrafts = OWNCommentDraftStore.shared
    let onClose: () -> Void

    @InspectorState private var showChangesComposer = false
    @InspectorState private var changesText = ""
    @InspectorState private var changesProvider: String = "auto"
    @InspectorState private var changesAutoRerun = true
    @InspectorState private var forceShadowIsolation = false
    @InspectorState private var patchActionBusy = false
    @InspectorState private var patchError: String?

    private var activeRun: OWNActiveTaskRun? { orchestrator.activeRun(for: task.id) }
    private var shadowSlot: OWNShadowWorktreeSlot? { worktrees.slot(forTask: task.id) }
    private var stage: OWNTaskBoardDocument.TaskRecord.Stage { task.resolvedStage() }
    private var isDepReady: Bool { orchestrator.isDependencyReady(task, in: board) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            WorkspaceSeparator()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    humanAndRunControls
                    if let slot = shadowSlot, slot.mode == .shadowCoW {
                        shadowPatchCard(slot)
                    }
                    if let activeRun {
                        liveRunCard(activeRun)
                    }
                    metadataGrid
                    if !task.detail.isEmpty {
                        detailSection
                    }
                    if let note = task.handoffNote, !note.isEmpty {
                        handoffNoteSection(note)
                    }
                    if let artifacts = task.artifacts {
                        artifactsSection(artifacts)
                    }
                    dependenciesSection
                    sessionsSection
                    commentsSection
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .workspaceScrollEdges()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(WorkspaceStyle.surfaceL2)
        .accessibilityIdentifier("own-board.task-inspector")
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: task.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                HStack(spacing: 6) {
                    Menu {
                        ForEach(OWNTaskBoardDocument.TaskRecord.Stage.allCases) { target in
                            Button {
                                Task { _ = await model.moveStage(task: task, to: target) }
                            } label: {
                                Label(target.title, systemImage: target.symbol)
                            }
                        }
                    } label: {
                        Label(stage.title, systemImage: stage.symbol)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(stageTint)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(stageTint.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .menuStyle(.borderlessButton)
                    .disabled(!model.canMutate || activeRun != nil)

                    Menu {
                        ForEach(OWNTaskBoardDocument.TaskRecord.Priority.allCases) { prio in
                            Button(prio.title) {
                                Task { _ = await model.setMeta(task: task, priority: prio) }
                            }
                        }
                    } label: {
                        Text(task.priority.title)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .menuStyle(.borderlessButton)
                    .disabled(!model.canMutate)
                }
            }
            Spacer(minLength: 4)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 6))
            .keyboardShortcut(.cancelAction)
            .help("Close inspector")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    // MARK: - Human Control & Dispatch Bar

    private var humanAndRunControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let activeRun {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Running in \(activeRun.provider.title)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.accentBlue)
                    Spacer()
                    Button {
                        orchestrator.cancelRun(taskID: task.id)
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true, destructive: true))
                }
            } else if stage == .review {
                HStack(spacing: 8) {
                    Button {
                        Task { _ = await orchestrator.approveTask(task, boardModel: model) }
                    } label: {
                        Label("Approve", systemImage: "checkmark")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                    }
                    .buttonStyle(WorkspacePrimaryButton())
                    .disabled(!model.canMutate)

                    Button {
                        changesProvider = task.targetProvider
                        showChangesComposer.toggle()
                    } label: {
                        Label("Request changes", systemImage: "arrow.uturn.backward")
                            .font(.system(size: 11.5, weight: .medium))
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                    }
                    .buttonStyle(WorkspaceButton(selected: showChangesComposer, restingFill: true))
                    .disabled(!model.canMutate)
                }
            } else if stage != .done {
                HStack(spacing: 6) {
                    if orchestrator.isAvailable(.codex) {
                        Button {
                            Task {
                                await orchestrator.startTaskRun(
                                    task: task, boardModel: model,
                                    providerOverride: .codex,
                                    forceIsolated: forceShadowIsolation
                                )
                            }
                        } label: {
                            Label("Codex", systemImage: OWNLocalProvider.codex.symbol)
                                .font(.system(size: 11.5, weight: .semibold))
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                        }
                        .buttonStyle(WorkspacePrimaryButton())
                        .disabled(!model.canMutate || !isDepReady)
                    }
                    if orchestrator.isAvailable(.antigravity) {
                        Button {
                            Task {
                                await orchestrator.startTaskRun(
                                    task: task, boardModel: model,
                                    providerOverride: .antigravity,
                                    forceIsolated: forceShadowIsolation
                                )
                            }
                        } label: {
                            Label("Antigravity", systemImage: OWNLocalProvider.antigravity.symbol)
                                .font(.system(size: 11.5, weight: .semibold))
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                        }
                        .buttonStyle(WorkspaceButton(restingFill: true))
                        .disabled(!model.canMutate || !isDepReady)
                    }
                    Spacer(minLength: 4)
                    Toggle("CoW", isOn: $forceShadowIsolation)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .help("Force zero-bloat APFS Copy-on-Write shadow workspace even when repo is idle")
                }
                if !isDepReady {
                    Text("Blocked by unfinished dependencies below.")
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceStyle.caution)
                }
            } else {
                HStack(spacing: 8) {
                    Label("Completed", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.positive)
                    Spacer()
                    Button("Reopen") {
                        Task { _ = await model.moveStage(task: task, to: .backlog) }
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true))
                    .disabled(!model.canMutate)
                }
            }

            if showChangesComposer {
                VStack(alignment: .leading, spacing: 7) {
                    TextField("What needs to change?", text: $changesText, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .lineLimit(2...4)
                        .padding(8)
                        .background(WorkspaceStyle.surfaceInput, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    HStack(spacing: 8) {
                        Picker("Provider", selection: $changesProvider) {
                            Text("Auto").tag("auto")
                            Text("Codex").tag("codex")
                            Text("Antigravity").tag("antigravity")
                        }
                        .labelsHidden()
                        .frame(width: 112)
                        Toggle("Auto-rerun", isOn: $changesAutoRerun)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 11))
                        Spacer()
                        Button("Send") {
                            let text = changesText
                            let prov = changesProvider
                            let rerun = changesAutoRerun
                            Task {
                                if await orchestrator.requestChanges(task, feedback: text, targetProvider: prov, autoRerun: rerun, boardModel: model) {
                                    changesText = ""
                                    showChangesComposer = false
                                }
                            }
                        }
                        .buttonStyle(WorkspacePrimaryButton())
                        .disabled(changesText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(10)
                .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    // MARK: - Live Run & Shadow Patch Cards

    private func liveRunCard(_ run: OWNActiveTaskRun) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(run.isolationMode.label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.accentBlue)
                if let branch = run.branch {
                    Label(branch, systemImage: "arrow.triangle.branch")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
                Spacer()
                Text(run.startedAt, style: .relative)
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.subtleInk)
            }
            Text(verbatim: run.latestStep)
                .font(.system(size: 11.5))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WorkspaceStyle.accentBlue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func shadowPatchCard(_ slot: OWNShadowWorktreeSlot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "doc.badge.gearshape")
                    .foregroundStyle(WorkspaceStyle.positive)
                Text("APFS CoW Shadow Patch")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: Int64(slot.estimatedDeltaBytes), countStyle: .file))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
            }
            if let stat = slot.diffStat {
                Text(verbatim: stat)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            }
            if let patchError {
                Text(verbatim: patchError)
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.negative)
            }
            HStack(spacing: 8) {
                Button {
                    patchActionBusy = true
                    patchError = nil
                    Task {
                        do {
                            _ = try await worktrees.applyShadowPatchAndCleanup(slotID: slot.id)
                        } catch {
                            patchError = error.localizedDescription
                        }
                        patchActionBusy = false
                    }
                } label: {
                    Text("Apply to repo & clean")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                }
                .buttonStyle(WorkspacePrimaryButton())
                .disabled(patchActionBusy)

                Button("Discard") {
                    Task { await worktrees.discardSlot(id: slot.id) }
                }
                .buttonStyle(WorkspaceButton(restingFill: true, destructive: true))
                .disabled(patchActionBusy)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WorkspaceStyle.positive.opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Metadata, Details, Artifacts

    private var metadataGrid: some View {
        VStack(alignment: .leading, spacing: 8) {
            OWNTaskCheckoutView(model: model, task: task)

            HStack(spacing: 8) {
                Text("Target provider")
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                Spacer()
                Menu {
                    Button("Auto (best local)") { setProvider("auto") }
                    Button("Codex") { setProvider("codex") }
                    Button("Antigravity") { setProvider("antigravity") }
                    Button("Owner (manual)") { setProvider("owner") }
                    if board.enabled && !board.clientAliases.isEmpty {
                        Divider()
                        ForEach(board.clientAliases, id: \.self) { alias in
                            Button("Cloud: \(model.actorName(alias))") {
                                setProvider("cloud:" + alias)
                            }
                        }
                    }
                } label: {
                    Text(providerDisplayName(task.targetProvider))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .menuStyle(.borderlessButton)
                .disabled(!model.canMutate)
            }
        }
    }

    private var detailSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Scope")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.mutedInk)
            Text(verbatim: task.detail)
                .font(.system(size: 12))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func handoffNoteSection(_ note: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Latest Handoff")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.mutedInk)
            Text(verbatim: note)
                .font(.system(size: 11.5))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }

    private func artifactsSection(_ artifacts: OWNTaskBoardDocument.TaskRecord.ArtifactsRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Evidence")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.mutedInk)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if let branch = artifacts.branch {
                        Label(branch, systemImage: "arrow.triangle.branch")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                    }
                    if let diff = artifacts.diffStat {
                        Text(verbatim: diff)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                    }
                }
                if let files = artifacts.changedFiles, !files.isEmpty {
                    Text(verbatim: files.prefix(6).joined(separator: ", ") + (files.count > 6 ? " +\(files.count - 6) more" : ""))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                        .lineLimit(2)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }

    // MARK: - Dependencies

    private var dependenciesSection: some View {
        let candidates = board.tasks.filter { $0.id != task.id && !task.dependsOn.contains($0.id) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Dependencies")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                Spacer()
                if !candidates.isEmpty && model.canMutate {
                    Menu {
                        ForEach(candidates) { candidate in
                            Button(candidate.title) {
                                Task { _ = await model.setMeta(task: task, dependsOn: task.dependsOn + [candidate.id]) }
                            }
                        }
                    } label: {
                        Label("Add", systemImage: "plus")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                    }
                    .menuStyle(.borderlessButton)
                }
            }
            if task.dependsOn.isEmpty {
                Text("No prerequisites")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
            } else {
                ForEach(task.dependsOn, id: \.self) { depID in
                    if let dep = board.tasks.first(where: { $0.id == depID }) {
                        let done = dep.resolvedStage() == .done
                        HStack(spacing: 6) {
                            Image(systemName: done ? "checkmark.circle.fill" : "clock")
                                .font(.system(size: 11))
                                .foregroundStyle(done ? WorkspaceStyle.positive : WorkspaceStyle.caution)
                            Text(verbatim: dep.title)
                                .font(.system(size: 11.5))
                                .foregroundStyle(WorkspaceStyle.inkPrimary)
                                .lineLimit(1)
                            Spacer()
                            if model.canMutate {
                                Button {
                                    let updated = task.dependsOn.filter { $0 != depID }
                                    Task { _ = await model.setMeta(task: task, dependsOn: updated) }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(WorkspaceStyle.subtleInk)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
            }
        }
    }

    // MARK: - Sessions (Task ≠ Chat)

    private var sessionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Provider Sessions")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                if !task.sessions.isEmpty {
                    Text("\(task.sessions.count)")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                }
                Spacer()
                if activeRun == nil && stage != .done && model.canMutate {
                    Menu {
                        if orchestrator.isAvailable(.codex) {
                            Button("Handoff to Codex") {
                                Task { await orchestrator.handoffTask(task, to: .codex, boardModel: model) }
                            }
                        }
                        if orchestrator.isAvailable(.antigravity) {
                            Button("Handoff to Antigravity") {
                                Task { await orchestrator.handoffTask(task, to: .antigravity, boardModel: model) }
                            }
                        }
                    } label: {
                        Label("Handoff", systemImage: "arrow.left.arrow.right")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                    }
                    .menuStyle(.borderlessButton)
                }
            }

            if task.sessions.isEmpty {
                Text("No provider sessions attached yet. Run Codex or Antigravity above to bind a session.")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(task.sessions.reversed()) { session in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(session.provider.capitalized)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(WorkspaceStyle.inkPrimary)
                            Text(session.state)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(session.state == "completed" ? WorkspaceStyle.positive : session.state == "failed" ? WorkspaceStyle.negative : WorkspaceStyle.accentBlue)
                            if let ext = session.externalSessionID {
                                Text(String(ext.prefix(12)))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(WorkspaceStyle.subtleInk)
                            }
                            Spacer()
                            if activeRun == nil, let ext = session.externalSessionID,
                               let local = OWNLocalProvider(rawValue: session.provider),
                               orchestrator.isAvailable(local) {
                                Button("Resume") {
                                    Task {
                                        await orchestrator.startTaskRun(
                                            task: task,
                                            boardModel: model,
                                            providerOverride: local,
                                            resumeSessionID: ext
                                        )
                                    }
                                }
                                .font(.system(size: 10.5, weight: .medium))
                                .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 5))
                                .disabled(!model.canMutate)
                            }
                        }
                        if let summary = session.summary, !summary.isEmpty {
                            Text(verbatim: summary)
                                .font(.system(size: 11))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            }
        }
    }

    // MARK: - Comments

    private var commentsSection: some View {
        let chronological = task.comments.sorted { $0.createdAt < $1.createdAt }
        let draft = commentDrafts.draft(for: task.id)
        let pending = draft.attempt != nil
        let sending = model.submittingCommentTaskID == task.id
        let normalized = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let valid = OWNTaskBoardDocument.validCommentText(normalized)
        let canSubmit = !sending && model.canMutate && board.version == 2 && valid

        return VStack(alignment: .leading, spacing: 7) {
            Text("Comments (\(chronological.count))")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.mutedInk)
            ForEach(chronological) { comment in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(model.actorName(comment.author))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                        Spacer()
                        Text(Date(timeIntervalSince1970: comment.createdAt), style: .relative)
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                    Text(verbatim: comment.text)
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(WorkspaceStyle.surfaceWell.opacity(0.65), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            HStack(alignment: .bottom, spacing: 6) {
                TextField("Add note or instruction…", text: Binding(
                    get: { commentDrafts.draft(for: task.id).text },
                    set: { commentDrafts.edit(taskID: task.id, text: $0) }
                ), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .lineLimit(1...4)
                .padding(7)
                .background(WorkspaceStyle.surfaceInput, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .disabled(pending || sending)

                Button {
                    guard let attempt = commentDrafts.begin(taskID: task.id) else { return }
                    Task {
                        let result = await model.comment(taskID: task.id, attempt: attempt)
                        commentDrafts.finish(taskID: task.id, attempt: attempt, result: result)
                    }
                } label: {
                    Image(systemName: sending ? "hourglass" : "arrow.up")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(WorkspacePrimaryButton())
                .disabled(!canSubmit)
            }
        }
    }

    // MARK: - Helpers

    private func setProvider(_ value: String) {
        Task { _ = await model.setMeta(task: task, targetProvider: value) }
    }

    private func providerDisplayName(_ raw: String) -> String {
        switch raw {
        case "auto": return "Auto"
        case "codex": return "Codex"
        case "antigravity": return "Antigravity"
        case "owner": return "Owner"
        default:
            if raw.hasPrefix("cloud:") {
                let alias = String(raw.dropFirst(6))
                return "Cloud: \(model.actorName(alias))"
            }
            return raw
        }
    }

    private var stageTint: Color {
        switch stage {
        case .backlog: WorkspaceStyle.mutedInk
        case .inProgress: WorkspaceStyle.accentBlue
        case .review: WorkspaceStyle.caution
        case .blocked: WorkspaceStyle.negative
        case .done: WorkspaceStyle.positive
        }
    }
}
