import SwiftUI

private typealias DiffState<Value> = SwiftUI.State<Value>

/// Native unified Git Diff & Auto-Verify review surface embedded inside the Task Cockpit.
struct OWNDiffViewerView: View {
    let task: OWNTaskBoardDocument.TaskRecord
    let repoPath: String?
    let shadowSlot: OWNShadowWorktreeSlot?
    @ObservedObject var orchestrator: OWNOrchestrator
    @ObservedObject var worktrees: OWNWorktreeManager
    @ObservedObject var boardModel: OWNTaskBoardModel

    @DiffState private var document: OWNUnifiedDiffDocument?
    @DiffState private var isLoading = false
    @DiffState private var selectedFilePath: String?
    @DiffState private var patchBusy = false
    @DiffState private var patchNotice: String?

    private var effectivePath: String? {
        shadowSlot?.workspacePath ?? repoPath
    }

    private var isVerifying: Bool {
        orchestrator.verifyingTaskIDs.contains(task.id)
    }

    private var verifyResult: OWNVerificationResult? {
        orchestrator.verificationResults[task.id]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            actionHeader
            if let patchNotice {
                DSBanner(message: patchNotice, tone: .accent, symbol: "checkmark.circle")
            }
            if let slot = shadowSlot, slot.mode == .shadowCoW {
                shadowCoWBar(slot)
            }
            if let result = verifyResult {
                verifyCard(result)
            }

            if effectivePath == nil {
                DSEmptyState(
                    "No repository attached",
                    detail: "Bind a project repository in the Plan tab to inspect live Git diffs and run build/test checks.",
                    symbol: "arrow.triangle.branch",
                    layout: .inline
                )
            } else if isLoading && document == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading Git diff…")
                        .font(.system(size: 12))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
                .padding(.vertical, 12)
            } else if let doc = document {
                if doc.isEmpty {
                    DSEmptyState(
                        "Working tree is clean",
                        detail: "Branch \(doc.branch) has no uncommitted changes yet.",
                        symbol: "checkmark.seal",
                        layout: .inline
                    )
                } else {
                    fileFilterStrip(doc)
                    diffHunksList(doc)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: effectivePath) {
            await reloadDiff()
        }
    }

    private var actionHeader: some View {
        HStack(spacing: 8) {
            if let doc = document {
                Label(doc.branch, systemImage: "arrow.triangle.branch")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 5, style: .continuous))

                Text(doc.shortStat)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            }
            Spacer(minLength: 4)
            Button {
                Task { await orchestrator.runManualVerify(task: task, boardModel: boardModel) }
            } label: {
                HStack(spacing: 5) {
                    if isVerifying { ProgressView().controlSize(.mini) }
                    else { Image(systemName: "checkmark.shield") }
                    Text(isVerifying ? "Checking…" : "Run Checks")
                        .font(.system(size: 11, weight: .semibold))
                }
                .padding(.horizontal, 9)
                .frame(height: 26)
            }
            .buttonStyle(WorkspaceButton(restingFill: true))
            .disabled(isVerifying || effectivePath == nil)

            Button {
                Task { await reloadDiff() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(WorkspaceButton(restingFill: true))
            .disabled(isLoading || effectivePath == nil)
            .help("Refresh Git diff")
        }
    }

    private func shadowCoWBar(_ slot: OWNShadowWorktreeSlot) -> some View {
        let delta = ByteCountFormatter.string(fromByteCount: Int64(slot.estimatedDeltaBytes), countStyle: .file)
        let saved = ByteCountFormatter.string(fromByteCount: Int64(slot.estimatedSavedBytes), countStyle: .file)
        return HStack(spacing: 8) {
            Image(systemName: "externaldrive.badge.checkmark")
                .foregroundStyle(WorkspaceStyle.positive)
            VStack(alignment: .leading, spacing: 2) {
                Text("APFS CoW Shadow Workspace")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)
                Text("Delta \(delta), saved \(saved) via zero-copy CoW")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            }
            Spacer()
            Button {
                patchBusy = true
                patchNotice = nil
                Task {
                    do {
                        let applied = try await worktrees.applyShadowPatchAndCleanup(slotID: slot.id)
                        patchNotice = "Applied patch and cleaned shadow: \(applied)"
                        await reloadDiff()
                    } catch {
                        patchNotice = error.localizedDescription
                    }
                    patchBusy = false
                }
            } label: {
                Text("Apply & Clean")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 9)
                    .frame(height: 26)
            }
            .buttonStyle(WorkspacePrimaryButton())
            .disabled(patchBusy)

            Button("Discard") {
                Task {
                    await worktrees.discardSlot(id: slot.id)
                    await reloadDiff()
                }
            }
            .buttonStyle(WorkspaceButton(restingFill: true, destructive: true))
            .disabled(patchBusy)
        }
        .padding(10)
        .background(WorkspaceStyle.positive.opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func verifyCard(_ result: OWNVerificationResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: result.passed ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(result.passed ? WorkspaceStyle.positive : WorkspaceStyle.negative)
                Text("\(result.recipeLabel) (\(result.passed ? "Passed" : "Failed"))")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)
                Spacer()
                Text(String(format: "%.1fs", result.durationSeconds))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
            }
            if !result.outputTail.isEmpty {
                Text(verbatim: result.outputTail)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(result.passed ? 3 : 10)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (result.passed ? WorkspaceStyle.positive : WorkspaceStyle.negative).opacity(0.09),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }

    private func fileFilterStrip(_ doc: OWNUnifiedDiffDocument) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button {
                    selectedFilePath = nil
                } label: {
                    Text("All (\(doc.files.count))")
                        .font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                }
                .buttonStyle(WorkspaceButton(selected: selectedFilePath == nil, restingFill: true, cornerRadius: 6))

                ForEach(doc.files) { file in
                    Button {
                        selectedFilePath = (selectedFilePath == file.path) ? nil : file.path
                    } label: {
                        HStack(spacing: 4) {
                            Text(URL(fileURLWithPath: file.path).lastPathComponent)
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            if file.additions > 0 {
                                Text("+\(file.additions)")
                                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(WorkspaceStyle.positive)
                            }
                            if file.deletions > 0 {
                                Text("-\(file.deletions)")
                                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(WorkspaceStyle.negative)
                            }
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                    }
                    .buttonStyle(WorkspaceButton(selected: selectedFilePath == file.path, restingFill: true, cornerRadius: 6))
                }
            }
        }
    }

    private func diffHunksList(_ doc: OWNUnifiedDiffDocument) -> some View {
        let visibleFiles = selectedFilePath == nil
            ? doc.files
            : doc.files.filter { $0.path == selectedFilePath }
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(visibleFiles) { file in
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Text(verbatim: file.path)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if file.isUntracked {
                            Text("NEW")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(WorkspaceStyle.positive)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(WorkspaceStyle.positive.opacity(0.16), in: RoundedRectangle(cornerRadius: 3))
                        }
                        Spacer()
                        Text("+\(file.additions) -\(file.deletions)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(WorkspaceStyle.surfaceWell)

                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(file.lines) { line in
                            Text(verbatim: line.text)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(lineColor(line.kind))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 1.5)
                                .background(lineBackground(line.kind))
                        }
                    }
                    .textSelection(.enabled)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(WorkspaceStyle.hairline, lineWidth: 0.5)
                )
            }
            if doc.truncated {
                Text("Diff truncated to keep review responsive.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
            }
        }
    }

    private func lineColor(_ kind: OWNDiffLine.Kind) -> Color {
        switch kind {
        case .added: WorkspaceStyle.positive
        case .removed: WorkspaceStyle.negative
        case .hunk: WorkspaceStyle.accentBlue
        case .context: WorkspaceStyle.inkPrimary.opacity(0.85)
        }
    }

    private func lineBackground(_ kind: OWNDiffLine.Kind) -> Color {
        switch kind {
        case .added: WorkspaceStyle.positive.opacity(0.10)
        case .removed: WorkspaceStyle.negative.opacity(0.10)
        case .hunk: WorkspaceStyle.accentBlue.opacity(0.08)
        case .context: Color.clear
        }
    }

    private func reloadDiff() async {
        guard let path = effectivePath else {
            document = nil
            return
        }
        isLoading = true
        let isShadow = shadowSlot?.mode == .shadowCoW
        let loaded = await Task.detached(priority: .utility) {
            OWNAutoVerifier.readUnifiedDiff(at: path, isShadowCoW: isShadow)
        }.value
        document = loaded
        isLoading = false
    }
}
