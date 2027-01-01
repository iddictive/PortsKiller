import SwiftUI

private typealias InspectorState<Value> = SwiftUI.State<Value>

/// Full 3-Tab Interactive Task Cockpit (`Task != Chat`):
/// - Stream: multi-provider structured timeline (Codex + Antigravity + Cloud) + live bottom composer
/// - Diff & Checks: real colored unified Git diff + Auto-Verify runner + APFS CoW shadow patch apply
/// - Plan: repo checkout, priority, dependencies, and subtask splitting
struct OWNTaskInspectorView: View {
    let task: OWNTaskBoardDocument.TaskRecord
    let board: OWNTaskBoardDocument
    @ObservedObject var model: OWNTaskBoardModel
    @ObservedObject var orchestrator: OWNOrchestrator
    @ObservedObject var worktrees: OWNWorktreeManager
    @ObservedObject var discovery: OWNProjectDiscoveryModel = .shared
    @ObservedObject var sessionDiscovery: OWNSessionDiscoveryModel = .shared
    var isExpandedFocus: Bool = false
    var onToggleExpandFocus: (() -> Void)? = nil
    let onClose: () -> Void

    enum Tab: String, CaseIterable, Identifiable {
        case stream = "Stream"
        case diff = "Diff & Checks"
        case plan = "Plan"
        var id: Self { self }
    }

    enum ComposerMode: String, CaseIterable, Identifiable {
        case run = "Steer / Run"
        case handoff = "Handoff"
        case note = "Note only"
        var id: Self { self }
    }

    @InspectorState private var tab: Tab = .stream
    @InspectorState private var composerText = ""
    @InspectorState private var composerMode: ComposerMode = .run
    @InspectorState private var composerProvider: String = "auto"
    @InspectorState private var forceShadowCoW = false
    @InspectorState private var sendingComposer = false

    private var activeRun: OWNActiveTaskRun? { orchestrator.activeRun(for: task.id) }
    private var shadowSlot: OWNShadowWorktreeSlot? { worktrees.slot(forTask: task.id) }
    private var stage: OWNTaskBoardDocument.TaskRecord.Stage { activeRun != nil ? .inProgress : task.resolvedStage() }
    private var repoInfo: (name: String, path: String)? { orchestrator.resolveRepoRoot(for: task, in: board) }
    private var timeline: [OWNStreamEvent] { orchestrator.timeline(for: task.id) }
    private var isDepReady: Bool { orchestrator.isDependencyReady(task, in: board) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            cockpitHeader
            WorkspaceSeparator()
            tabBar
            WorkspaceSeparator()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch tab {
                    case .stream:
                        streamTabContent
                    case .diff:
                        OWNDiffViewerView(
                            task: task,
                            repoPath: repoInfo?.path,
                            shadowSlot: shadowSlot,
                            orchestrator: orchestrator,
                            worktrees: worktrees,
                            boardModel: model
                        )
                    case .plan:
                        planTabContent
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .workspaceScrollEdges()

            WorkspaceSeparator()
            pinnedBottomBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(WorkspaceStyle.surfaceL0.opacity(0.95))
        .onAppear {
            if stage == .review && (shadowSlot != nil || task.artifacts?.diffStat != nil) {
                tab = .diff
            }
        }
        .accessibilityIdentifier("own-board.task-inspector")
    }

    // MARK: - Header

    private var cockpitHeader: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: task.title)
                    .font(.system(size: 14.5, weight: .semibold))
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
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(stageTint)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(stageTint.opacity(0.15), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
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

                    if let repo = repoInfo {
                        Label(repo.name, systemImage: "folder")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 4)

            if let onToggleExpandFocus {
                Button(action: onToggleExpandFocus) {
                    Image(systemName: isExpandedFocus ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 6))
                .help(isExpandedFocus ? "Dock cockpit" : "Expand full cockpit")
            }

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 6))
            .keyboardShortcut(.cancelAction)
            .help("Close cockpit")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var tabBar: some View {
        HStack(spacing: 8) {
            WorkspaceSegmentedControl(
                options: Tab.allCases,
                selection: $tab,
                title: \.rawValue,
                horizontalPadding: 11,
                height: 25,
                trackColor: WorkspaceStyle.surfaceRail,
                activeColor: WorkspaceStyle.selected
            )
            .fixedSize()

            Spacer()

            if let activeRun {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text("\(activeRun.provider.shortBadge) \(activeRun.phaseLabel)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.accentBlue)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(WorkspaceStyle.accentBlue.opacity(0.14), in: Capsule())
            } else if let v = orchestrator.verificationResults[task.id] {
                Label(v.passed ? "Checks OK" : "Checks Failed", systemImage: v.passed ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(v.passed ? WorkspaceStyle.positive : WorkspaceStyle.negative)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: - Tab 1: Stream

    private var streamTabContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            sessionPillsStrip

            if let run = activeRun {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.mini)
                        Text("\(run.provider.title) (\(run.phaseLabel))")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.accentBlue)
                        Text(run.isolationMode.label)
                            .font(.system(size: 10.5))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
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
                .background(WorkspaceStyle.accentBlue.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if !timeline.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(timeline) { ev in
                        eventRow(ev)
                    }
                }
            }

            if let note = task.handoffNote, !note.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Latest Handoff", systemImage: "arrow.triangle.swap")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.caution)
                    Text(verbatim: note)
                        .font(.system(size: 12))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            let comments = task.comments.sorted { $0.createdAt < $1.createdAt }
            if !comments.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(comments) { comment in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(model.actorName(comment.author))
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(comment.author == "owner" ? WorkspaceStyle.accentBlue : WorkspaceStyle.inkPrimary)
                                Spacer()
                                Text(Date(timeIntervalSince1970: comment.createdAt), style: .relative)
                                    .font(.system(size: 10).monospacedDigit())
                                    .foregroundStyle(WorkspaceStyle.subtleInk)
                            }
                            Text(verbatim: comment.text)
                                .font(.system(size: 12))
                                .foregroundStyle(WorkspaceStyle.inkPrimary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }

            if timeline.isEmpty && task.sessions.isEmpty && comments.isEmpty && (task.handoffNote ?? "").isEmpty {
                DSEmptyState(
                    "Ready to launch",
                    detail: "Type an instruction below and press ⌘↩ to run Codex or Antigravity directly inside this task, or attach an existing chat above.",
                    symbol: "sparkles",
                    layout: .inline
                )
            }
        }
    }

    private var sessionPillsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(task.sessions) { s in
                    HStack(spacing: 5) {
                        Circle()
                            .fill(s.state == "running" ? WorkspaceStyle.accentBlue : s.state == "completed" ? WorkspaceStyle.positive : s.state == "failed" ? WorkspaceStyle.negative : WorkspaceStyle.subtleInk)
                            .frame(width: 6, height: 6)
                        Text(s.provider.capitalized)
                            .font(.system(size: 10.5, weight: .semibold))
                        if let ext = s.externalSessionID {
                            Text(String(ext.prefix(8)))
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(WorkspaceStyle.subtleInk)
                        }
                        if activeRun == nil, let ext = s.externalSessionID,
                           let local = OWNLocalProvider(rawValue: s.provider),
                           orchestrator.isAvailable(local) {
                            Button {
                                Task {
                                    await orchestrator.startTaskRun(
                                        task: task, boardModel: model,
                                        providerOverride: local,
                                        forceIsolated: forceShadowCoW,
                                        resumeSessionID: ext
                                    )
                                }
                            } label: {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 8.5))
                                    .foregroundStyle(WorkspaceStyle.accentBlue)
                            }
                            .buttonStyle(.plain)
                            .help("Resume this \(local.title) session")
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(WorkspaceStyle.surfaceWell, in: Capsule())
                }

                Menu {
                    if sessionDiscovery.sessions.isEmpty {
                        Button("Scan Codex & Antigravity chats") {
                            Task { await sessionDiscovery.scan() }
                        }
                    } else {
                        ForEach(sessionDiscovery.sessions.prefix(12)) { ext in
                            Button("[\(ext.provider.shortBadge)] \(ext.title)") {
                                Task { _ = await sessionDiscovery.attach(ext, to: task.id, boardModel: model) }
                            }
                        }
                        Divider()
                        Button("Rescan chats…") {
                            Task { await sessionDiscovery.scan() }
                        }
                    }
                } label: {
                    Label("Attach chat", systemImage: "link.badge.plus")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(WorkspaceStyle.surfaceWell, in: Capsule())
                }
                .menuStyle(.borderlessButton)
            }
        }
    }

    private func eventRow(_ ev: OWNStreamEvent) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: eventSymbol(ev.kind))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(eventColor(ev.kind))
                .frame(width: 16, height: 16)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: ev.title)
                        .font(.system(size: 11.5, weight: ev.kind == .command ? .medium : .semibold, design: ev.kind == .command ? .monospaced : .default))
                        .foregroundStyle(WorkspaceStyle.ink)
                        .lineLimit(2)
                    Spacer()
                    Text(ev.timestamp, format: .dateTime.hour().minute().second())
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                }
                if let detail = ev.detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(.system(size: 11.5, design: ev.kind == .command || ev.kind == .verify ? .monospaced : .default))
                        .foregroundStyle(WorkspaceStyle.inkPrimary.opacity(0.9))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ev.kind == .error ? WorkspaceStyle.negative.opacity(0.10) :
                ev.kind == .verify ? WorkspaceStyle.positive.opacity(0.08) :
                WorkspaceStyle.surfaceWell.opacity(0.75),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }

    // MARK: - Tab 3: Plan & Graph

    private var planTabContent: some View {
        let candidates = board.tasks.filter { $0.id != task.id && !task.dependsOn.contains($0.id) }
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Project Repository")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.mutedInk)

                Menu {
                    Button("Unlinked") {
                        discovery.bindTask(task.id, toLocalRepo: nil)
                    }
                    if !discovery.suggestions.isEmpty {
                        Divider()
                        ForEach(discovery.suggestions.prefix(20)) { repo in
                            Button("\(repo.name) (\(repo.branch))") {
                                discovery.bindTask(task.id, toLocalRepo: repo.rootPath)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder")
                        Text(repoInfo?.name ?? "Select repository…")
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9))
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .menuStyle(.borderlessButton)

                OWNTaskCheckoutView(model: model, task: task)
            }

            HStack {
                Text("Default Provider")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                Spacer()
                Menu {
                    Button("Auto (least loaded)") { setProvider("auto") }
                    Button("Codex") { setProvider("codex") }
                    Button("Antigravity") { setProvider("antigravity") }
                    Button("Owner (manual)") { setProvider("owner") }
                    if board.enabled && !board.clientAliases.isEmpty {
                        Divider()
                        ForEach(board.clientAliases, id: \.self) { alias in
                            Button("Cloud: \(model.actorName(alias))") { setProvider("cloud:" + alias) }
                        }
                    }
                } label: {
                    Text(task.targetProvider.capitalized)
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .menuStyle(.borderlessButton)
                .disabled(!model.canMutate)
            }

            if !task.detail.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Scope & Acceptance")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    Text(verbatim: task.detail)
                        .font(.system(size: 12))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Dependencies")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    Spacer()
                    if !candidates.isEmpty && model.canMutate {
                        Menu {
                            ForEach(candidates) { c in
                                Button(c.title) {
                                    Task { _ = await model.setMeta(task: task, dependsOn: task.dependsOn + [c.id]) }
                                }
                            }
                        } label: {
                            Label("Add prerequisite", systemImage: "plus")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .menuStyle(.borderlessButton)
                    }
                }
                if task.dependsOn.isEmpty {
                    Text("No blocking prerequisites.")
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                } else {
                    ForEach(task.dependsOn, id: \.self) { depID in
                        if let dep = board.tasks.first(where: { $0.id == depID }) {
                            let done = dep.resolvedStage() == .done
                            HStack(spacing: 6) {
                                Image(systemName: done ? "checkmark.circle.fill" : "lock.fill")
                                    .foregroundStyle(done ? WorkspaceStyle.positive : WorkspaceStyle.caution)
                                Text(verbatim: dep.title)
                                    .font(.system(size: 11.5))
                                    .lineLimit(1)
                                Spacer()
                                Button {
                                    let updated = task.dependsOn.filter { $0 != depID }
                                    Task { _ = await model.setMeta(task: task, dependsOn: updated) }
                                } label: {
                                    Image(systemName: "xmark").font(.system(size: 9.5))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(7)
                            .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    // MARK: - Pinned Bottom Composer + Human Review Bar

    private var pinnedBottomBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if activeRun != nil {
                HStack(spacing: 8) {
                    Text("Agent working in \(activeRun?.isolationMode.label ?? "workspace")")
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    Spacer()
                    Button {
                        orchestrator.cancelRun(taskID: task.id)
                    } label: {
                        Label("Stop Run", systemImage: "stop.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .padding(.horizontal, 10)
                            .frame(height: 27)
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true, destructive: true))
                }
            } else if stage == .review {
                HStack(spacing: 8) {
                    Button {
                        Task { _ = await orchestrator.approveTask(task, boardModel: model) }
                    } label: {
                        Label(shadowSlot != nil ? "Approve & Apply Patch" : "Approve → Done", systemImage: "checkmark")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 12)
                            .frame(height: 29)
                    }
                    .buttonStyle(WorkspacePrimaryButton())
                    .disabled(!model.canMutate)

                    Button {
                        tab = .diff
                    } label: {
                        Label("Review Diff", systemImage: "doc.text.magnifyingglass")
                            .font(.system(size: 11.5, weight: .medium))
                            .padding(.horizontal, 9)
                            .frame(height: 29)
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true))
                    Spacer()
                }
            } else if stage != .done {
                HStack(spacing: 6) {
                    if orchestrator.isAvailable(.codex) {
                        Button {
                            Task {
                                await orchestrator.startTaskRun(
                                    task: task, boardModel: model,
                                    providerOverride: .codex, forceIsolated: forceShadowCoW
                                )
                            }
                        } label: {
                            Label("Run Codex", systemImage: OWNLocalProvider.codex.symbol)
                                .font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 9)
                                .frame(height: 26)
                        }
                        .buttonStyle(WorkspacePrimaryButton())
                        .disabled(!model.canMutate || !isDepReady)
                    }
                    if orchestrator.isAvailable(.antigravity) {
                        Button {
                            Task {
                                await orchestrator.startTaskRun(
                                    task: task, boardModel: model,
                                    providerOverride: .antigravity, forceIsolated: forceShadowCoW
                                )
                            }
                        } label: {
                            Label("Run Antigravity", systemImage: OWNLocalProvider.antigravity.symbol)
                                .font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 9)
                                .frame(height: 26)
                        }
                        .buttonStyle(WorkspaceButton(restingFill: true))
                        .disabled(!model.canMutate || !isDepReady)
                    }
                    Spacer()
                    Toggle("CoW", isOn: $forceShadowCoW)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 10.5))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .help("Isolate in zero-bloat APFS Copy-on-Write shadow workspace")
                }
            }

            VStack(spacing: 6) {
                TextField(
                    composerMode == .note ? "Add a comment to this task…" :
                        composerMode == .handoff ? "Handoff instructions for the next provider…" :
                        "Steer, ask, or send follow-up to Codex / Antigravity…",
                    text: $composerText,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(WorkspaceStyle.ink)
                .lineLimit(1...5)
                .padding(8)
                .background(WorkspaceStyle.surfaceInput, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(WorkspaceStyle.hairline, lineWidth: 0.5)
                )

                HStack(spacing: 6) {
                    Picker("", selection: $composerMode) {
                        ForEach(ComposerMode.allCases) { m in Text(m.rawValue).tag(m) }
                    }
                    .labelsHidden()
                    .frame(width: 96)

                    if composerMode != .note {
                        Picker("", selection: $composerProvider) {
                            Text("Auto").tag("auto")
                            Text("Codex").tag("codex")
                            Text("Antigravity").tag("antigravity")
                        }
                        .labelsHidden()
                        .frame(width: 96)
                    }

                    Spacer()

                    Button {
                        submitComposer()
                    } label: {
                        HStack(spacing: 4) {
                            if sendingComposer { ProgressView().controlSize(.mini) }
                            else { Image(systemName: composerMode == .note ? "arrow.up" : "paperplane.fill") }
                            Text(composerMode == .note ? "Comment" : "Send")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                    }
                    .buttonStyle(WorkspacePrimaryButton())
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(sendingComposer || !model.canMutate || composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(WorkspaceStyle.surfaceRail.opacity(0.85))
    }

    private func submitComposer() {
        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let mode = composerMode
        let prov: OWNLocalProvider? = composerProvider == "codex" ? .codex
            : composerProvider == "antigravity" ? .antigravity : nil
        let isolated = forceShadowCoW
        composerText = ""
        sendingComposer = true
        tab = .stream
        Task {
            if mode == .note {
                let nonce = UUID().uuidString.lowercased()
                _ = await model.comment(taskID: task.id, attempt: .init(nonce: nonce, text: OWNProviderRuntime.sanitizeSummary(text, limit: 1100)))
            } else {
                await orchestrator.sendFollowUp(
                    task: task,
                    message: text,
                    provider: prov,
                    handoff: mode == .handoff,
                    forceIsolated: isolated,
                    boardModel: model
                )
            }
            sendingComposer = false
        }
    }

    private func setProvider(_ value: String) {
        Task { _ = await model.setMeta(task: task, targetProvider: value) }
    }

    private func eventSymbol(_ kind: OWNStreamEvent.Kind) -> String {
        switch kind {
        case .status: "circle.fill"
        case .thinking: "brain"
        case .command: "terminal"
        case .fileEdit: "doc.badge.gearshape"
        case .message: "text.bubble.fill"
        case .verify: "checkmark.shield.fill"
        case .error: "exclamationmark.triangle.fill"
        }
    }

    private func eventColor(_ kind: OWNStreamEvent.Kind) -> Color {
        switch kind {
        case .status: WorkspaceStyle.subtleInk
        case .thinking: WorkspaceStyle.accentViolet
        case .command: WorkspaceStyle.accentBlue
        case .fileEdit: WorkspaceStyle.positive
        case .message: WorkspaceStyle.inkPrimary
        case .verify: WorkspaceStyle.positive
        case .error: WorkspaceStyle.negative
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
