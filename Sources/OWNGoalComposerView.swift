import SwiftUI

private typealias ComposerState<Value> = SwiftUI.State<Value>

/// Unified sheet for creating either a single task or decomposing a large goal into a subtask DAG.
struct OWNGoalComposerView: View {
    @ObservedObject var model: OWNTaskBoardModel
    @ObservedObject var orchestrator: OWNOrchestrator
    let initialCheckoutID: String?
    @Environment(\.dismiss) private var dismiss

    enum Mode: String, CaseIterable, Identifiable {
        case single = "Single task"
        case split = "Split goal"
        var id: Self { self }
    }

    @ComposerState private var mode: Mode = .single
    @ComposerState private var title = ""
    @ComposerState private var detail = ""
    @ComposerState private var priority: OWNTaskBoardDocument.TaskRecord.Priority = .normal
    @ComposerState private var targetProvider = "auto"
    @ComposerState private var selectedCheckoutID: String?

    // Goal decomposition state
    @ComposerState private var goalPrompt = ""
    @ComposerState private var plannerProvider: OWNLocalProvider = .antigravity
    @ComposerState private var isDecomposing = false
    @ComposerState private var proposedSubtasks: [OWNProposedSubtask] = []
    @ComposerState private var isSubmitting = false

    private var registry: OWNProjectRegistryDocument { model.board?.registry ?? .empty }
    private var allCheckouts: [(id: String, checkout: OWNProjectRegistryDocument.Checkout)] {
        registry.sortedProjectIDs.flatMap { pid in
            registry.checkoutIDs(forProject: pid).compactMap { cid in
                registry.checkouts[cid].map { (id: cid, checkout: $0) }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(mode == .single ? "New task" : "Split goal into tasks")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 6))
                .keyboardShortcut(.cancelAction)
            }

            WorkspaceSegmentedControl(
                options: Mode.allCases,
                selection: $mode,
                title: \.rawValue,
                horizontalPadding: 12,
                height: 28,
                trackColor: WorkspaceStyle.surfaceRail,
                activeColor: WorkspaceStyle.selected,
                expand: true
            )

            // Shared Project checkout picker
            HStack(spacing: 8) {
                Text("Project")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                Spacer()
                Picker("Project", selection: $selectedCheckoutID) {
                    Text("Unlinked").tag(Optional<String>.none)
                    ForEach(allCheckouts, id: \.id) { entry in
                        let name = registry.projects[entry.checkout.projectID]?.name ?? URL(fileURLWithPath: entry.checkout.root).lastPathComponent
                        Text(name).tag(Optional(entry.id))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 240)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if mode == .single {
                        singleForm
                    } else {
                        splitForm
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .workspaceScrollEdges()

            WorkspaceSeparator()

            HStack {
                if let err = model.error {
                    Text(verbatim: err)
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceStyle.caution)
                        .lineLimit(2)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(WorkspaceButton(restingFill: true))
                if mode == .single {
                    Button {
                        submitSingle()
                    } label: {
                        Text(isSubmitting ? "Creating…" : "Create task")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                    }
                    .buttonStyle(WorkspacePrimaryButton())
                    .disabled(isSubmitting || !model.canMutate || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Button {
                        submitSplit()
                    } label: {
                        Text(isSubmitting ? "Creating…" : "Add \(proposedSubtasks.count) tasks to Board")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                    }
                    .buttonStyle(WorkspacePrimaryButton())
                    .disabled(isSubmitting || !model.canMutate || proposedSubtasks.isEmpty)
                }
            }
        }
        .padding(16)
        .frame(minWidth: 480, idealWidth: 540, maxWidth: 620, minHeight: 360, idealHeight: 460, maxHeight: 600)
        .foregroundStyle(WorkspaceStyle.ink)
        .onAppear {
            selectedCheckoutID = initialCheckoutID ?? allCheckouts.first?.id
            if !orchestrator.isAvailable(.antigravity) && orchestrator.isAvailable(.codex) {
                plannerProvider = .codex
            }
        }
    }

    private var singleForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            WorkspaceTextField(placeholder: "Task outcome (imperative)", text: $title, identifier: "own-composer.title")
            TextField("Scope, files, or acceptance criteria (optional)", text: $detail, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .lineLimit(3...6)
                .padding(9)
                .background(WorkspaceStyle.surfaceInput, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Priority")
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    Picker("Priority", selection: $priority) {
                        ForEach(OWNTaskBoardDocument.TaskRecord.Priority.allCases) { p in
                            Text(p.title).tag(p)
                        }
                    }
                    .labelsHidden()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Provider")
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    Picker("Provider", selection: $targetProvider) {
                        Text("Auto (best local)").tag("auto")
                        Text("Codex").tag("codex")
                        Text("Antigravity").tag("antigravity")
                        Text("Owner (manual)").tag("owner")
                    }
                    .labelsHidden()
                }
            }
        }
    }

    private var splitForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Describe the feature or milestone to split into parallel & dependent tasks…", text: $goalPrompt, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .lineLimit(3...6)
                .padding(10)
                .background(WorkspaceStyle.surfaceInput, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            HStack(spacing: 8) {
                Picker("Planner", selection: $plannerProvider) {
                    ForEach(OWNLocalProvider.allCases) { prov in
                        Text("Plan via \(prov.title)").tag(prov)
                    }
                }
                .labelsHidden()
                .frame(width: 170)

                Spacer()

                Button {
                    runDecomposition()
                } label: {
                    HStack(spacing: 6) {
                        if isDecomposing { ProgressView().controlSize(.mini) }
                        else { Image(systemName: "wand.and.stars") }
                        Text(isDecomposing ? "Splitting…" : "Decompose")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                }
                .buttonStyle(WorkspacePrimaryButton())
                .disabled(isDecomposing || goalPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !proposedSubtasks.isEmpty {
                WorkspaceSeparator()
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(proposedSubtasks.enumerated()), id: \.element.id) { idx, item in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text("#\(idx + 1)")
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(WorkspaceStyle.accentBlue)
                                TextField("Title", text: Binding(
                                    get: { proposedSubtasks[idx].title },
                                    set: { proposedSubtasks[idx].title = $0 }
                                ))
                                .textFieldStyle(.plain)
                                .font(.system(size: 12, weight: .medium))

                                Picker("", selection: Binding(
                                    get: { proposedSubtasks[idx].targetProvider },
                                    set: { proposedSubtasks[idx].targetProvider = $0 }
                                )) {
                                    Text("Auto").tag("auto")
                                    Text("Codex").tag("codex")
                                    Text("AGY").tag("antigravity")
                                }
                                .labelsHidden()
                                .frame(width: 78)

                                Button {
                                    removeProposed(at: idx)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(WorkspaceStyle.mutedInk)
                                }
                                .buttonStyle(.plain)
                            }
                            Text(verbatim: item.detail)
                                .font(.system(size: 11))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                                .lineLimit(2)
                            if !item.dependsOnIndices.isEmpty {
                                let labels = item.dependsOnIndices.map { "#\($0 + 1)" }.joined(separator: ", ")
                                Text("Depends on \(labels)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(WorkspaceStyle.subtleInk)
                            }
                        }
                        .padding(9)
                        .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
        }
    }

    private func removeProposed(at index: Int) {
        proposedSubtasks.remove(at: index)
        for idx in proposedSubtasks.indices {
            proposedSubtasks[idx].dependsOnIndices = proposedSubtasks[idx].dependsOnIndices.compactMap { dep in
                if dep == index { return nil }
                return dep > index ? dep - 1 : dep
            }
        }
    }

    private func runDecomposition() {
        let prompt = goalPrompt
        let checkout = selectedCheckoutID.flatMap { registry.checkouts[$0] }
        let projectName = checkout.flatMap { registry.projects[$0.projectID]?.name }
        let prov = plannerProvider
        isDecomposing = true
        Task {
            let result = await OWNProviderRuntime.decomposeGoal(
                goal: prompt,
                projectName: projectName,
                workingDirectory: checkout?.root,
                preferredProvider: prov
            )
            proposedSubtasks = result
            isDecomposing = false
        }
    }

    private func submitSingle() {
        isSubmitting = true
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDetail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let ok = await model.create(
                title: cleanTitle,
                detail: cleanDetail,
                priority: priority,
                targetProvider: targetProvider,
                checkoutID: selectedCheckoutID
            )
            isSubmitting = false
            if ok { dismiss() }
        }
    }

    private func submitSplit() {
        isSubmitting = true
        let drafts: [OWNTaskBoardModel.BulkTaskDraft] = proposedSubtasks.enumerated().map { idx, item in
            OWNTaskBoardModel.BulkTaskDraft(
                tempID: "sub-\(idx)",
                title: item.title.trimmingCharacters(in: .whitespacesAndNewlines),
                detail: item.detail.trimmingCharacters(in: .whitespacesAndNewlines),
                priority: item.priority,
                targetProvider: item.targetProvider,
                dependsOn: item.dependsOnIndices.map { "sub-\($0)" }
            )
        }
        Task {
            let ok = await model.bulkCreate(tasks: drafts, checkoutID: selectedCheckoutID)
            isSubmitting = false
            if ok { dismiss() }
        }
    }
}
