import Combine
import Darwin
import Foundation

// MARK: - OWN Meta-Harness Orchestrator (Task Graph + Multi-Provider Brain)

struct OWNActiveTaskRun: Identifiable, Equatable, Sendable {
    let id: String // matches taskID
    let taskID: String
    let taskTitle: String
    let provider: OWNLocalProvider
    let workspaceSlotID: String
    let isolationMode: OWNWorkspaceIsolationMode
    let branch: String?
    let startedAt: Date
    var externalSessionID: String?
    var latestStep: String
    var lastUpdatedAt: Date
}

struct OWNRunHistoryEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    let taskID: String
    let taskTitle: String
    let provider: OWNLocalProvider
    let externalSessionID: String?
    let isolationMode: OWNWorkspaceIsolationMode
    let startedAt: Date
    let finishedAt: Date
    let succeeded: Bool
    let summary: String
    let diffStat: String?
}

@MainActor
final class OWNOrchestrator: ObservableObject {
    static let shared = OWNOrchestrator()

    @Published private(set) var availability: [OWNProviderAvailability] = []
    @Published private(set) var activeRuns: [String: OWNActiveTaskRun] = [:]
    @Published private(set) var recentRuns: [OWNRunHistoryEntry] = []
    @Published var autopilotEnabled: Bool = false {
        didSet {
            if autopilotEnabled {
                lastOrchestratorNotice = "Autopilot active (max \(maxConcurrency) concurrent local runs)."
            } else {
                lastOrchestratorNotice = nil
            }
        }
    }
    @Published var maxConcurrency: Int = 2
    @Published var preferShadowIsolation: Bool = false
    @Published private(set) var lastOrchestratorNotice: String?

    private var runningProcesses: [String: Process] = [:]
    private var runningTasks: [String: Task<Void, Never>] = [:]
    private var autopilotTask: Task<Void, Never>?
    private weak var boundBoardModel: OWNTaskBoardModel?
    private var roundRobinCounter: Int = 0

    let worktrees: OWNWorktreeManager

    init(worktrees: OWNWorktreeManager = .shared) {
        self.worktrees = worktrees
    }

    func refreshAvailability() async {
        let detected = await Task.detached(priority: .utility) {
            OWNProviderRuntime.detectAvailability()
        }.value
        availability = detected
    }

    var availableProviders: [OWNLocalProvider] {
        availability.filter(\.isAvailable).map(\.provider)
    }

    func isAvailable(_ provider: OWNLocalProvider) -> Bool {
        availability.first(where: { $0.provider == provider })?.isAvailable ?? false
    }

    func activeRun(for taskID: String) -> OWNActiveTaskRun? {
        activeRuns[taskID]
    }

    /// Returns true when every dependency of `task` is in `.done`.
    func isDependencyReady(_ task: OWNTaskBoardDocument.TaskRecord, in board: OWNTaskBoardDocument) -> Bool {
        guard !task.dependsOn.isEmpty else { return true }
        let byID = Dictionary(uniqueKeysWithValues: board.tasks.map { ($0.id, $0) })
        return task.dependsOn.allSatisfy { depID in
            guard let dep = byID[depID] else { return true }
            return dep.resolvedStage() == .done
        }
    }

    /// Counts unfinished dependencies for UI display.
    func pendingDependencyCount(_ task: OWNTaskBoardDocument.TaskRecord, in board: OWNTaskBoardDocument) -> Int {
        guard !task.dependsOn.isEmpty else { return 0 }
        let byID = Dictionary(uniqueKeysWithValues: board.tasks.map { ($0.id, $0) })
        return task.dependsOn.filter { depID in
            guard let dep = byID[depID] else { return false }
            return dep.resolvedStage() != .done
        }.count
    }

    /// Resolves which local provider should execute `task`.
    func resolveLocalProvider(for task: OWNTaskBoardDocument.TaskRecord, override: OWNLocalProvider? = nil) -> OWNLocalProvider? {
        if let override {
            return isAvailable(override) ? override : nil
        }
        if task.targetProvider == "codex", isAvailable(.codex) { return .codex }
        if task.targetProvider == "antigravity", isAvailable(.antigravity) { return .antigravity }
        if task.targetProvider.hasPrefix("cloud:") || task.targetProvider == "owner" {
            return nil
        }
        // Auto-routing: prefer least-loaded available local provider with round-robin tie break
        let candidates = availableProviders
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 { return candidates[0] }
        let codexLoad = activeRuns.values.filter { $0.provider == .codex }.count
        let agyLoad = activeRuns.values.filter { $0.provider == .antigravity }.count
        if codexLoad < agyLoad { return .codex }
        if agyLoad < codexLoad { return .antigravity }
        // Heuristic: architecture/review/spec leans Antigravity; implementation/refactor/fix leans Codex
        let lower = (task.title + " " + task.detail).lowercased()
        if lower.contains("plan") || lower.contains("spec") || lower.contains("audit") || lower.contains("review") || lower.contains("design") {
            return .antigravity
        }
        if lower.contains("implement") || lower.contains("fix") || lower.contains("refactor") || lower.contains("test") || lower.contains("build") {
            return .codex
        }
        roundRobinCounter += 1
        return roundRobinCounter % 2 == 0 ? .codex : .antigravity
    }

    /// Attaches the autopilot scheduling loop to the active board model.
    func bind(boardModel: OWNTaskBoardModel) {
        boundBoardModel = boardModel
        guard autopilotTask == nil else { return }
        autopilotTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.autopilotTick()
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    private func autopilotTick() async {
        guard autopilotEnabled, let boardModel = boundBoardModel, boardModel.canMutate,
              let board = boardModel.board else { return }
        if availability.isEmpty { await refreshAvailability() }
        guard !availableProviders.isEmpty else { return }
        let freeSlots = max(0, maxConcurrency - activeRuns.count)
        guard freeSlots > 0 else { return }

        // Select ready backlog tasks ordered by priority, then oldest updated
        let readyTasks = board.tasks
            .filter { task in
                task.resolvedStage() == .backlog
                    && activeRuns[task.id] == nil
                    && !task.targetProvider.hasPrefix("cloud:")
                    && task.targetProvider != "owner"
                    && isDependencyReady(task, in: board)
            }
            .sorted { lhs, rhs in
                if lhs.priority.sortRank != rhs.priority.sortRank {
                    return lhs.priority.sortRank < rhs.priority.sortRank
                }
                return lhs.createdAt < rhs.createdAt
            }

        for task in readyTasks.prefix(freeSlots) {
            guard let provider = resolveLocalProvider(for: task) else { continue }
            await startTaskRun(task: task, boardModel: boardModel, providerOverride: provider)
        }
    }

    /// Starts (or resumes) a real local Codex or Antigravity session for a task.
    func startTaskRun(
        task: OWNTaskBoardDocument.TaskRecord,
        boardModel: OWNTaskBoardModel,
        providerOverride: OWNLocalProvider? = nil,
        forceIsolated: Bool? = nil,
        resumeSessionID: String? = nil,
        extraInstruction: String? = nil
    ) async {
        if availability.isEmpty { await refreshAvailability() }
        guard activeRuns[task.id] == nil else { return }
        guard let provider = resolveLocalProvider(for: task, override: providerOverride) else {
            lastOrchestratorNotice = "No available local provider CLI for \"\(task.title)\"."
            return
        }

        // Resolve project checkout directory from Board registry (fallback to current home/temp read-only if unlinked)
        let checkout = boardModel.board.flatMap { board -> OWNProjectRegistryDocument.Checkout? in
            guard let cid = board.registry.links[task.id] else { return nil }
            return board.registry.checkouts[cid]
        }
        let projectName = checkout.flatMap { boardModel.board?.registry.projects[$0.projectID]?.name }
            ?? boardModel.board?.projectName

        let slot: OWNShadowWorktreeSlot?
        let workingDir: String
        let isolationMode: OWNWorkspaceIsolationMode
        let branchName: String?

        if let checkout {
            do {
                let acquired = try await worktrees.acquireWorkspace(
                    taskID: task.id,
                    repoRoot: checkout.root,
                    forceIsolated: forceIsolated ?? preferShadowIsolation
                )
                slot = acquired
                workingDir = acquired.workspacePath
                isolationMode = acquired.mode
                branchName = acquired.baseBranch
            } catch {
                lastOrchestratorNotice = error.localizedDescription
                return
            }
        } else {
            slot = nil
            workingDir = FileManager.default.temporaryDirectory.path
            isolationMode = .inPlace
            branchName = nil
        }

        let startedAt = Date()
        let sessionUUID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let handoffSource = task.sessions.last(where: { $0.provider != provider.rawValue })

        // Move task to in_progress and record running session
        _ = await boardModel.moveStage(task: task, to: .inProgress)
        _ = await boardModel.upsertSession(
            taskID: task.id,
            sessionID: sessionUUID,
            provider: provider.rawValue,
            externalSessionID: resumeSessionID,
            branch: branchName,
            worktreeID: slot?.mode == .shadowCoW ? slot?.id : nil,
            state: "running",
            summary: resumeSessionID != nil ? "Resuming \(provider.title) session…" : "Starting \(provider.title) session…"
        )

        activeRuns[task.id] = OWNActiveTaskRun(
            id: task.id,
            taskID: task.id,
            taskTitle: task.title,
            provider: provider,
            workspaceSlotID: slot?.id ?? "unlinked",
            isolationMode: isolationMode,
            branch: branchName,
            startedAt: startedAt,
            externalSessionID: resumeSessionID,
            latestStep: resumeSessionID != nil ? "Resuming \(provider.title)…" : "Launching \(provider.title)…",
            lastUpdatedAt: startedAt
        )

        let prompt = OWNProviderRuntime.buildTaskPrompt(
            task: task,
            repoName: projectName,
            handoffFrom: handoffSource,
            extraInstruction: extraInstruction
        )

        let taskID = task.id
        let taskTitle = task.title
        let runHandle = Task { [weak self] in
            guard let self else { return }
            let result = await OWNProviderRuntime.executeSession(
                provider: provider,
                workingDirectory: workingDir,
                prompt: prompt,
                resumeSessionID: resumeSessionID,
                onProcessStarted: { [weak self] proc in
                    Task { @MainActor [weak self] in
                        self?.runningProcesses[taskID] = proc
                    }
                },
                onUpdate: { [weak self] update in
                    Task { @MainActor [weak self] in
                        guard var run = self?.activeRuns[taskID] else { return }
                        if let extID = update.externalSessionID { run.externalSessionID = extID }
                        if !update.latestStep.isEmpty { run.latestStep = update.latestStep }
                        run.lastUpdatedAt = Date()
                        self?.activeRuns[taskID] = run
                    }
                }
            )

            await self.completeTaskRun(
                taskID: taskID,
                taskTitle: taskTitle,
                sessionUUID: sessionUUID,
                provider: provider,
                slot: slot,
                branch: branchName,
                startedAt: startedAt,
                result: result,
                boardModel: boardModel
            )
        }
        runningTasks[task.id] = runHandle
    }

    private func completeTaskRun(
        taskID: String,
        taskTitle: String,
        sessionUUID: String,
        provider: OWNLocalProvider,
        slot: OWNShadowWorktreeSlot?,
        branch: String?,
        startedAt: Date,
        result: OWNProviderExecutionResult,
        boardModel: OWNTaskBoardModel
    ) async {
        runningProcesses.removeValue(forKey: taskID)
        runningTasks.removeValue(forKey: taskID)
        activeRuns.removeValue(forKey: taskID)

        var diffStat: String?
        var changedFiles: [String] = []
        var worktreeIDForRecord: String? = slot?.mode == .shadowCoW ? slot?.id : nil

        if let slot {
            let inspection = await worktrees.inspectAndMaybeAutoClean(slot: slot)
            diffStat = inspection.diffStat
            changedFiles = inspection.changedFiles
            if inspection.autoCleaned {
                worktreeIDForRecord = nil
            }
        } else {
            worktrees.releaseInPlaceLock(taskID: taskID)
        }

        let sessionState: String
        if result.wasCancelled { sessionState = "cancelled" }
        else if result.exitCode == 0 { sessionState = "completed" }
        else { sessionState = "failed" }

        let sanitizedSummary = OWNProviderRuntime.sanitizeSummary(result.summary, limit: 550)

        _ = await boardModel.upsertSession(
            taskID: taskID,
            sessionID: sessionUUID,
            provider: provider.rawValue,
            externalSessionID: result.externalSessionID,
            branch: branch,
            worktreeID: worktreeIDForRecord,
            state: sessionState,
            summary: sanitizedSummary
        )

        if let freshTask = boardModel.board?.tasks.first(where: { $0.id == taskID }) {
            var artifacts: [String: Any] = [
                "verify_status": result.exitCode == 0 ? "passed" : (result.wasCancelled ? "skipped" : "failed"),
                "summary": sanitizedSummary,
            ]
            if let branch { artifacts["branch"] = branch }
            if let diffStat { artifacts["diff_stat"] = OWNProviderRuntime.sanitizeSummary(diffStat, limit: 220) }
            if !changedFiles.isEmpty { artifacts["changed_files"] = changedFiles }
            _ = await boardModel.setMeta(task: freshTask, artifacts: artifacts)
        }

        if let freshTask = boardModel.board?.tasks.first(where: { $0.id == taskID }) {
            if result.wasCancelled {
                _ = await boardModel.moveStage(task: freshTask, to: .backlog, note: "Run cancelled by owner.")
            } else if result.exitCode == 0 {
                let reviewNote = diffStat.map { "[\(provider.title)] \($0) — \(sanitizedSummary)" } ?? "[\(provider.title)] \(sanitizedSummary)"
                _ = await boardModel.moveStage(task: freshTask, to: .review, note: OWNProviderRuntime.sanitizeSummary(reviewNote, limit: 1100))
            } else {
                _ = await boardModel.moveStage(task: freshTask, to: .blocked, note: OWNProviderRuntime.sanitizeSummary("[\(provider.title) failed] \(sanitizedSummary)", limit: 1100))
            }
        }

        recentRuns.insert(OWNRunHistoryEntry(
            id: UUID(),
            taskID: taskID,
            taskTitle: taskTitle,
            provider: provider,
            externalSessionID: result.externalSessionID,
            isolationMode: slot?.mode ?? .inPlace,
            startedAt: startedAt,
            finishedAt: Date(),
            succeeded: result.exitCode == 0 && !result.wasCancelled,
            summary: sanitizedSummary,
            diffStat: diffStat
        ), at: 0)
        if recentRuns.count > 40 {
            recentRuns.removeLast(recentRuns.count - 40)
        }
    }

    func cancelRun(taskID: String) {
        if let proc = runningProcesses[taskID], proc.isRunning {
            proc.terminate()
        }
        runningTasks[taskID]?.cancel()
        worktrees.releaseInPlaceLock(taskID: taskID)
    }

    /// 1-click Human Approval: applies any pending shadow worktree patch, cleans up disk, and marks task Done.
    func approveTask(_ task: OWNTaskBoardDocument.TaskRecord, boardModel: OWNTaskBoardModel) async -> Bool {
        if let slot = worktrees.slot(forTask: task.id), slot.mode == .shadowCoW {
            do {
                let applied = try await worktrees.applyShadowPatchAndCleanup(slotID: slot.id)
                lastOrchestratorNotice = "Applied shadow patch: \(applied)"
            } catch {
                lastOrchestratorNotice = error.localizedDescription
                return false
            }
        }
        return await boardModel.approve(task: task, note: "Approved by owner.")
    }

    /// 1-click Request Changes: posts feedback, returns task to backlog, and optionally relaunches provider right away.
    func requestChanges(
        _ task: OWNTaskBoardDocument.TaskRecord,
        feedback: String,
        targetProvider: String?,
        autoRerun: Bool,
        boardModel: OWNTaskBoardModel
    ) async -> Bool {
        let trimmed = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let ok = await boardModel.requestChanges(task: task, feedback: trimmed, targetProvider: targetProvider)
        guard ok else { return false }
        if autoRerun, let updated = boardModel.board?.tasks.first(where: { $0.id == task.id }) {
            let preferred: OWNLocalProvider? = targetProvider == "codex" ? .codex
                : targetProvider == "antigravity" ? .antigravity : nil
            let resumeID = updated.sessions.last(where: {
                (preferred == nil || $0.provider == preferred?.rawValue) && $0.externalSessionID != nil
            })?.externalSessionID
            await startTaskRun(
                task: updated,
                boardModel: boardModel,
                providerOverride: preferred,
                resumeSessionID: resumeID,
                extraInstruction: trimmed
            )
        }
        return true
    }

    /// Hands off a task to a different local provider while keeping all task history, comments, and sessions intact.
    func handoffTask(
        _ task: OWNTaskBoardDocument.TaskRecord,
        to provider: OWNLocalProvider,
        note: String? = nil,
        boardModel: OWNTaskBoardModel
    ) async {
        _ = await boardModel.setMeta(task: task, targetProvider: provider.rawValue)
        if let updated = boardModel.board?.tasks.first(where: { $0.id == task.id }) {
            await startTaskRun(
                task: updated,
                boardModel: boardModel,
                providerOverride: provider,
                extraInstruction: note
            )
        }
    }
}
