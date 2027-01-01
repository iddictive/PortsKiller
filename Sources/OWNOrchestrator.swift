import Combine
import Darwin
import Foundation

// MARK: - OWN Meta-Harness Orchestrator (Task Graph + Streaming Timeline + Auto-Verify Self-Heal)

struct OWNActiveTaskRun: Identifiable, Equatable, Sendable {
    let id: String // matches taskID
    let taskID: String
    let taskTitle: String
    let provider: OWNLocalProvider
    let workspaceSlotID: String
    let workspacePath: String
    let isolationMode: OWNWorkspaceIsolationMode
    let branch: String?
    let startedAt: Date
    var externalSessionID: String?
    var latestStep: String
    var lastUpdatedAt: Date
    var phaseLabel: String // "Running" | "Verifying" | "Self-healing"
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
    let verifyPassed: Bool?
}

@MainActor
final class OWNOrchestrator: ObservableObject {
    static let shared = OWNOrchestrator()

    @Published private(set) var availability: [OWNProviderAvailability] = []
    @Published private(set) var activeRuns: [String: OWNActiveTaskRun] = [:]
    @Published private(set) var recentRuns: [OWNRunHistoryEntry] = []
    @Published private(set) var sessionTimelines: [String: [OWNStreamEvent]] = [:]
    @Published private(set) var verificationResults: [String: OWNVerificationResult] = [:]
    @Published private(set) var verifyingTaskIDs: Set<String> = []
    @Published var autopilotEnabled: Bool = false {
        didSet {
            lastOrchestratorNotice = autopilotEnabled
                ? "Autopilot active (max \(maxConcurrency) concurrent runs, Auto-Verify \(autoVerifyEnabled ? "ON" : "OFF"))."
                : nil
        }
    }
    @Published var autoVerifyEnabled: Bool = true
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

    func timeline(for taskID: String) -> [OWNStreamEvent] {
        sessionTimelines[taskID] ?? []
    }

    func appendEvent(_ event: OWNStreamEvent, for taskID: String) {
        var list = sessionTimelines[taskID] ?? []
        list.append(event)
        if list.count > 140 {
            list.removeFirst(list.count - 140)
        }
        sessionTimelines[taskID] = list
    }

    func isDependencyReady(_ task: OWNTaskBoardDocument.TaskRecord, in board: OWNTaskBoardDocument) -> Bool {
        guard !task.dependsOn.isEmpty else { return true }
        let byID = Dictionary(uniqueKeysWithValues: board.tasks.map { ($0.id, $0) })
        return task.dependsOn.allSatisfy { depID in
            guard let dep = byID[depID] else { return true }
            return dep.resolvedStage() == .done
        }
    }

    func pendingDependencyCount(_ task: OWNTaskBoardDocument.TaskRecord, in board: OWNTaskBoardDocument) -> Int {
        guard !task.dependsOn.isEmpty else { return 0 }
        let byID = Dictionary(uniqueKeysWithValues: board.tasks.map { ($0.id, $0) })
        return task.dependsOn.filter { depID in
            guard let dep = byID[depID] else { return false }
            return dep.resolvedStage() != .done
        }.count
    }

    /// Resolves the best local Git working directory for a task (Board checkout link -> local project link -> nil).
    func resolveRepoRoot(for task: OWNTaskBoardDocument.TaskRecord, in board: OWNTaskBoardDocument?) -> (name: String, path: String)? {
        if let board, let cid = board.registry.links[task.id], let checkout = board.registry.checkouts[cid] {
            let name = board.registry.projects[checkout.projectID]?.name ?? URL(fileURLWithPath: checkout.root).lastPathComponent
            return (name, checkout.root)
        }
        if let local = OWNProjectDiscoveryModel.shared.localRepoForTask(taskID: task.id) {
            return (local.name, local.rootPath)
        }
        return nil
    }

    func resolveLocalProvider(for task: OWNTaskBoardDocument.TaskRecord, override: OWNLocalProvider? = nil) -> OWNLocalProvider? {
        if let override {
            return isAvailable(override) ? override : nil
        }
        if task.targetProvider == "codex", isAvailable(.codex) { return .codex }
        if task.targetProvider == "antigravity", isAvailable(.antigravity) { return .antigravity }
        if task.targetProvider.hasPrefix("cloud:") || task.targetProvider == "owner" {
            return nil
        }
        let candidates = availableProviders
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 { return candidates[0] }
        let codexLoad = activeRuns.values.filter { $0.provider == .codex }.count
        let agyLoad = activeRuns.values.filter { $0.provider == .antigravity }.count
        if codexLoad < agyLoad { return .codex }
        if agyLoad < codexLoad { return .antigravity }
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

    /// Interactive steering / follow-up right from the Task Cockpit bottom composer.
    func sendFollowUp(
        task: OWNTaskBoardDocument.TaskRecord,
        message: String,
        provider: OWNLocalProvider?,
        handoff: Bool,
        forceIsolated: Bool,
        boardModel: OWNTaskBoardModel
    ) async {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // Record the owner instruction as an idempotent task comment so every provider sees it.
        let nonce = UUID().uuidString.lowercased()
        let sanitized = OWNProviderRuntime.sanitizeSummary(trimmed, limit: 1100)
        _ = await boardModel.comment(taskID: task.id, attempt: .init(nonce: nonce, text: sanitized))

        let chosenProvider: OWNLocalProvider?
        if let provider {
            chosenProvider = provider
        } else if let lastLocal = task.sessions.last.flatMap({ OWNLocalProvider(rawValue: $0.provider) }) {
            chosenProvider = handoff ? (lastLocal == .codex ? .antigravity : .codex) : lastLocal
        } else {
            chosenProvider = resolveLocalProvider(for: task)
        }

        guard let target = chosenProvider else {
            lastOrchestratorNotice = "Saved note. Install Codex or Antigravity CLI to run locally."
            return
        }

        let resumeID = handoff ? nil : task.sessions.last(where: { $0.provider == target.rawValue && $0.externalSessionID != nil })?.externalSessionID
        if let fresh = boardModel.board?.tasks.first(where: { $0.id == task.id }) {
            await startTaskRun(
                task: fresh,
                boardModel: boardModel,
                providerOverride: target,
                forceIsolated: forceIsolated,
                resumeSessionID: resumeID,
                extraInstruction: trimmed
            )
        }
    }

    /// Runs the repo's detected verification recipe (`swift build`, `npm run typecheck/test`, `pytest`, etc.) manually.
    func runManualVerify(task: OWNTaskBoardDocument.TaskRecord, boardModel: OWNTaskBoardModel) async {
        guard !verifyingTaskIDs.contains(task.id) else { return }
        let slotPath = worktrees.slot(forTask: task.id)?.workspacePath
        guard let targetPath = slotPath ?? resolveRepoRoot(for: task, in: boardModel.board)?.path else {
            lastOrchestratorNotice = "Link a project repository to run build/test checks."
            return
        }
        verifyingTaskIDs.insert(task.id)
        defer { verifyingTaskIDs.remove(task.id) }

        let result = await Task.detached(priority: .userInitiated) {
            OWNAutoVerifier.runVerification(at: targetPath)
        }.value

        if let result {
            verificationResults[task.id] = result
            appendEvent(OWNStreamEvent(
                provider: .codex,
                kind: .verify,
                title: "\(result.recipeLabel) — \(result.passed ? "Passed" : "Failed") (\(String(format: "%.1fs", result.durationSeconds)))",
                detail: result.outputTail
            ), for: task.id)

            if let fresh = boardModel.board?.tasks.first(where: { $0.id == task.id }) {
                var art: [String: Any] = [
                    "verify_status": result.passed ? "passed" : "failed",
                    "summary": OWNProviderRuntime.sanitizeSummary("\(result.recipeLabel): \(result.passed ? "Passed" : "Failed")", limit: 400),
                ]
                if let diff = fresh.artifacts?.diffStat { art["diff_stat"] = diff }
                if let branch = fresh.artifacts?.branch { art["branch"] = branch }
                if let files = fresh.artifacts?.changedFiles { art["changed_files"] = files }
                _ = await boardModel.setMeta(task: fresh, artifacts: art)
            }
        } else {
            lastOrchestratorNotice = "No recognized build/test recipe found in this repository."
        }
    }

    /// Starts (or resumes) a real local Codex or Antigravity session with structured streaming + Auto-Verify Self-Heal.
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

        let repo = resolveRepoRoot(for: task, in: boardModel.board)
        let projectName = repo?.name ?? boardModel.board?.projectName

        let slot: OWNShadowWorktreeSlot?
        let workingDir: String
        let isolationMode: OWNWorkspaceIsolationMode
        let branchName: String?

        if let repo {
            do {
                let acquired = try await worktrees.acquireWorkspace(
                    taskID: task.id,
                    repoRoot: repo.path,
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

        appendEvent(OWNStreamEvent(
            provider: provider,
            kind: .status,
            title: resumeSessionID != nil ? "Resuming \(provider.title)" : "Launching \(provider.title) (\(isolationMode.label))",
            detail: extraInstruction.map { OWNProviderRuntime.sanitizeSummary($0, limit: 220) }
        ), for: task.id)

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
            workspacePath: workingDir,
            isolationMode: isolationMode,
            branch: branchName,
            startedAt: startedAt,
            externalSessionID: resumeSessionID,
            latestStep: resumeSessionID != nil ? "Resuming \(provider.title)…" : "Launching \(provider.title)…",
            lastUpdatedAt: startedAt,
            phaseLabel: "Running"
        )

        let prompt = OWNProviderRuntime.buildTaskPrompt(
            task: task,
            repoName: projectName,
            handoffFrom: handoffSource,
            extraInstruction: extraInstruction
        )

        let taskID = task.id
        let taskTitle = task.title
        let shouldVerify = autoVerifyEnabled && slot != nil

        let runHandle = Task { [weak self] in
            guard let self else { return }
            var result = await OWNProviderRuntime.executeSession(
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
                        guard let self, var run = self.activeRuns[taskID] else { return }
                        if let extID = update.externalSessionID { run.externalSessionID = extID }
                        if !update.latestStep.isEmpty { run.latestStep = update.latestStep }
                        run.lastUpdatedAt = Date()
                        self.activeRuns[taskID] = run
                        if let ev = update.event {
                            self.appendEvent(ev, for: taskID)
                        }
                    }
                }
            )

            // Auto-Verify + 1-Shot Self-Heal Loop!
            var verifyResult: OWNVerificationResult?
            if shouldVerify && result.exitCode == 0 && !result.wasCancelled {
                let diffCheck = await Task.detached(priority: .utility) {
                    OWNWorktreeManager.readDiffSummary(at: workingDir)
                }.value

                if !diffCheck.changedFiles.isEmpty {
                    if var run = self.activeRuns[taskID] {
                        run.phaseLabel = "Verifying"
                        run.latestStep = "Running repository checks…"
                        self.activeRuns[taskID] = run
                    }
                    let firstVerify = await Task.detached(priority: .userInitiated) {
                        OWNAutoVerifier.runVerification(at: workingDir)
                    }.value
                    verifyResult = firstVerify

                    if let v = firstVerify {
                        self.verificationResults[taskID] = v
                        self.appendEvent(OWNStreamEvent(
                            provider: provider,
                            kind: .verify,
                            title: "\(v.recipeLabel) — \(v.passed ? "Passed" : "Failed") (\(String(format: "%.1fs", v.durationSeconds)))",
                            detail: v.outputTail
                        ), for: taskID)

                        // Self-heal ONCE if verification failed and we have a session to resume!
                        if !v.passed && !Task.isCancelled {
                            if var run = self.activeRuns[taskID] {
                                run.phaseLabel = "Self-healing"
                                run.latestStep = "Auto-fixing \(v.recipeLabel) failure…"
                                self.activeRuns[taskID] = run
                            }
                            self.appendEvent(OWNStreamEvent(
                                provider: provider,
                                kind: .status,
                                title: "Auto-Verify failed — invoking 1-shot self-heal",
                                detail: v.recipeLabel
                            ), for: taskID)

                            let healPrompt = "Automated verification (`\(v.recipeLabel)`) failed with exit code \(v.exitCode). Fix all reported errors cleanly and re-verify:\n\n\(v.outputTail)"
                            result = await OWNProviderRuntime.executeSession(
                                provider: provider,
                                workingDirectory: workingDir,
                                prompt: healPrompt,
                                resumeSessionID: result.externalSessionID,
                                onProcessStarted: { [weak self] proc in
                                    Task { @MainActor [weak self] in
                                        self?.runningProcesses[taskID] = proc
                                    }
                                },
                                onUpdate: { [weak self] update in
                                    Task { @MainActor [weak self] in
                                        guard let self, var run = self.activeRuns[taskID] else { return }
                                        if let extID = update.externalSessionID { run.externalSessionID = extID }
                                        if !update.latestStep.isEmpty { run.latestStep = update.latestStep }
                                        run.lastUpdatedAt = Date()
                                        self.activeRuns[taskID] = run
                                        if let ev = update.event {
                                            self.appendEvent(ev, for: taskID)
                                        }
                                    }
                                }
                            )

                            if result.exitCode == 0 && !result.wasCancelled {
                                let secondVerify = await Task.detached(priority: .userInitiated) {
                                    OWNAutoVerifier.runVerification(at: workingDir)
                                }.value
                                verifyResult = secondVerify
                                if let v2 = secondVerify {
                                    self.verificationResults[taskID] = v2
                                    self.appendEvent(OWNStreamEvent(
                                        provider: provider,
                                        kind: .verify,
                                        title: "Re-verify \(v2.recipeLabel) — \(v2.passed ? "Passed" : "Failed")",
                                        detail: v2.outputTail
                                    ), for: taskID)
                                }
                            }
                        }
                    }
                }
            }

            await self.completeTaskRun(
                taskID: taskID,
                taskTitle: taskTitle,
                sessionUUID: sessionUUID,
                provider: provider,
                slot: slot,
                branch: branchName,
                startedAt: startedAt,
                result: result,
                verifyResult: verifyResult,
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
        verifyResult: OWNVerificationResult?,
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
            if inspection.autoCleaned { worktreeIDForRecord = nil }
        } else {
            worktrees.releaseInPlaceLock(taskID: taskID)
        }

        let sessionState = result.wasCancelled ? "cancelled" : (result.exitCode == 0 ? "completed" : "failed")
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

        let verifyStatus: String
        if let v = verifyResult {
            verifyStatus = v.passed ? "passed" : "failed"
        } else if result.wasCancelled {
            verifyStatus = "skipped"
        } else {
            verifyStatus = result.exitCode == 0 ? "unknown" : "failed"
        }

        if let freshTask = boardModel.board?.tasks.first(where: { $0.id == taskID }) {
            var artifacts: [String: Any] = [
                "verify_status": verifyStatus,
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
            } else if result.exitCode == 0 && verifyResult?.passed != false {
                let verifyTag = verifyResult.map { $0.passed ? " · \($0.recipeLabel) ✓" : "" } ?? ""
                let reviewNote = diffStat.map { "[\(provider.title)\(verifyTag)] \($0) — \(sanitizedSummary)" } ?? "[\(provider.title)\(verifyTag)] \(sanitizedSummary)"
                _ = await boardModel.moveStage(task: freshTask, to: .review, note: OWNProviderRuntime.sanitizeSummary(reviewNote, limit: 1100))
            } else {
                let errReason = verifyResult?.passed == false
                    ? "Auto-Verify failed (\(verifyResult!.recipeLabel)): \(verifyResult!.outputTail)"
                    : sanitizedSummary
                _ = await boardModel.moveStage(task: freshTask, to: .blocked, note: OWNProviderRuntime.sanitizeSummary("[\(provider.title)] \(errReason)", limit: 1100))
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
            succeeded: result.exitCode == 0 && !result.wasCancelled && verifyResult?.passed != false,
            summary: sanitizedSummary,
            diffStat: diffStat,
            verifyPassed: verifyResult?.passed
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

    func approveTask(_ task: OWNTaskBoardDocument.TaskRecord, boardModel: OWNTaskBoardModel) async -> Bool {
        if let slot = worktrees.slot(forTask: task.id), slot.mode == .shadowCoW {
            do {
                let applied = try await worktrees.applyShadowPatchAndCleanup(slotID: slot.id)
                lastOrchestratorNotice = "Applied APFS CoW patch: \(applied)"
            } catch {
                lastOrchestratorNotice = error.localizedDescription
                return false
            }
        }
        return await boardModel.approve(task: task, note: "Approved by owner.")
    }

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
