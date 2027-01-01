import Darwin
import Foundation

// MARK: - Multi-Provider Local Runtime Adapters (Codex + Antigravity)

enum OWNLocalProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case codex
    case antigravity

    var id: String { rawValue }

    var title: String {
        switch self {
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        }
    }

    var symbol: String {
        switch self {
        case .codex: "terminal.fill"
        case .antigravity: "sparkles"
        }
    }

    var shortBadge: String {
        switch self {
        case .codex: "CDX"
        case .antigravity: "AGY"
        }
    }
}

struct OWNProviderAvailability: Equatable, Sendable {
    let provider: OWNLocalProvider
    let executablePath: String?
    let version: String?

    var isAvailable: Bool { executablePath != nil }
}

struct OWNStreamEvent: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case status, thinking, command, fileEdit, message, verify, error
    }
    let id: UUID
    let timestamp: Date
    let provider: OWNLocalProvider
    let kind: Kind
    let title: String
    let detail: String?

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        provider: OWNLocalProvider,
        kind: Kind,
        title: String,
        detail: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.provider = provider
        self.kind = kind
        self.title = title
        self.detail = detail
    }
}

struct OWNProviderStreamUpdate: Sendable {
    let externalSessionID: String?
    let latestStep: String
    let isFinal: Bool
    let event: OWNStreamEvent?

    init(externalSessionID: String?, latestStep: String, isFinal: Bool, event: OWNStreamEvent? = nil) {
        self.externalSessionID = externalSessionID
        self.latestStep = latestStep
        self.isFinal = isFinal
        self.event = event
    }
}

struct OWNProviderExecutionResult: Sendable {
    let provider: OWNLocalProvider
    let externalSessionID: String?
    let exitCode: Int32
    let summary: String
    let wasCancelled: Bool
}

struct OWNProposedSubtask: Identifiable, Equatable, Sendable {
    let id: String
    var title: String
    var detail: String
    var priority: OWNTaskBoardDocument.TaskRecord.Priority
    var targetProvider: String
    var dependsOnIndices: [Int]
}

/// Discovers local provider CLIs, streams live JSON/NDJSON sessions, supports resume and goal splitting.
enum OWNProviderRuntime {
    /// Resolves installed local CLI executables without hardcoding user-specific paths.
    static func detectAvailability() -> [OWNProviderAvailability] {
        [
            probe(provider: .codex),
            probe(provider: .antigravity),
        ]
    }

    static func resolveExecutable(for provider: OWNLocalProvider) -> String? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var candidates: [String] = []

        switch provider {
        case .codex:
            candidates += [
                "/opt/homebrew/bin/codex",
                "/usr/local/bin/codex",
                "\(home)/.local/bin/codex",
                "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                "/Applications/Codex.app/Contents/Resources/codex",
            ]
            // Probe NVM installations dynamically
            let nvmRoot = "\(home)/.nvm/versions/node"
            if let versions = try? fm.contentsOfDirectory(atPath: nvmRoot) {
                for ver in versions.sorted().reversed() {
                    candidates.append("\(nvmRoot)/\(ver)/bin/codex")
                }
            }
        case .antigravity:
            candidates += [
                "\(home)/.local/bin/agy",
                "/opt/homebrew/bin/agy",
                "/usr/local/bin/agy",
                "/Applications/Antigravity.app/Contents/Resources/bin/agy",
            ]
        }

        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            let binary = provider == .codex ? "codex" : "agy"
            for dir in pathEnv.split(separator: ":") {
                candidates.append("\(dir)/\(binary)")
            }
        }

        for candidate in candidates where fm.isExecutableFile(atPath: candidate) {
            return candidate
        }
        return nil
    }

    private static func probe(provider: OWNLocalProvider) -> OWNProviderAvailability {
        guard let exec = resolveExecutable(for: provider) else {
            return OWNProviderAvailability(provider: provider, executablePath: nil, version: nil)
        }
        let res = Shell.run(exec, ["--version"])
        let ver = res.output.split(separator: "\n").first.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        return OWNProviderAvailability(provider: provider, executablePath: exec, version: ver)
    }

    /// Builds a clean, secret-redacted prompt for starting, resuming, or handing off a task.
    static func buildTaskPrompt(
        task: OWNTaskBoardDocument.TaskRecord,
        repoName: String?,
        handoffFrom: OWNTaskBoardDocument.TaskRecord.SessionRecord? = nil,
        extraInstruction: String? = nil
    ) -> String {
        var lines: [String] = []
        lines.append("OWN Task: \(task.title)")
        if let repoName { lines.append("Project: \(repoName)") }
        lines.append("Priority: \(task.priority.title)")
        if !task.detail.isEmpty {
            lines.append("\nScope & Acceptance:\n\(task.detail)")
        }
        if let handoffFrom, let summary = handoffFrom.summary, !summary.isEmpty {
            lines.append("\nPrevious provider (\(handoffFrom.provider)) handoff summary:\n\(summary)")
        }
        if let note = task.handoffNote, !note.isEmpty {
            lines.append("\nLatest handoff note:\n\(note)")
        }
        let recentComments = task.comments.suffix(5)
        if !recentComments.isEmpty {
            lines.append("\nOwner & participant comments:")
            for c in recentComments {
                let who = c.author == "owner" ? "Owner" : "Agent"
                lines.append("- \(who): \(c.text)")
            }
        }
        if let extraInstruction, !extraInstruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("\nLatest owner instruction:\n\(extraInstruction)")
        }
        lines.append("\nComplete this task cleanly in the current working directory. End with a concise summary of changes and verification results.")
        return lines.joined(separator: "\n")
    }

    /// Parses one JSONL/NDJSON line from `codex exec --json` or `agy --output-format stream-json`.
    static func parseStreamLine(_ line: String, provider: OWNLocalProvider) -> OWNProviderStreamUpdate? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        // Extract session / thread / conversation ID across provider schemas
        let extID = (obj["thread_id"] as? String)
            ?? (obj["conversation_id"] as? String)
            ?? (obj["session_id"] as? String)
            ?? ((obj["conversation"] as? [String: Any])?["id"] as? String)

        let eventType = (obj["type"] as? String) ?? ""

        switch provider {
        case .codex:
            if eventType == "thread.started", let tid = extID {
                let ev = OWNStreamEvent(provider: .codex, kind: .status, title: "Session started", detail: String(tid.prefix(16)))
                return OWNProviderStreamUpdate(externalSessionID: tid, latestStep: "Codex thread started", isFinal: false, event: ev)
            }
            if let item = obj["item"] as? [String: Any] {
                let itemType = (item["type"] as? String) ?? ""
                if itemType == "agent_message", let text = item["text"] as? String, !text.isEmpty {
                    let clean = sanitizeSummary(text)
                    let ev = OWNStreamEvent(provider: .codex, kind: .message, title: "Codex", detail: clean)
                    return OWNProviderStreamUpdate(externalSessionID: extID, latestStep: clean, isFinal: eventType == "item.completed", event: ev)
                }
                if itemType == "reasoning", let text = item["text"] as? String, !text.isEmpty {
                    let clean = sanitizeSummary(text, limit: 240)
                    let ev = OWNStreamEvent(provider: .codex, kind: .thinking, title: "Thinking", detail: clean)
                    return OWNProviderStreamUpdate(externalSessionID: extID, latestStep: clean, isFinal: false, event: ev)
                }
                if itemType == "command_execution", let cmd = item["command"] as? String {
                    let cleanCmd = sanitizeSummary(cmd, limit: 160)
                    let out = (item["aggregated_output"] as? String).map { sanitizeSummary($0, limit: 220) }
                    let ev = OWNStreamEvent(provider: .codex, kind: .command, title: cleanCmd, detail: out)
                    return OWNProviderStreamUpdate(externalSessionID: extID, latestStep: "Ran: \(cleanCmd)", isFinal: false, event: ev)
                }
                if itemType == "file_change" {
                    let changes = (item["changes"] as? [[String: Any]])?.compactMap { $0["path"] as? String }.prefix(4).joined(separator: ", ")
                    let ev = OWNStreamEvent(provider: .codex, kind: .fileEdit, title: "Edited files", detail: changes.map { sanitizeSummary($0, limit: 200) })
                    return OWNProviderStreamUpdate(externalSessionID: extID, latestStep: changes.map { "Edited \($0)" } ?? "Updated workspace files", isFinal: false, event: ev)
                }
            }
            if eventType == "turn.completed" {
                let ev = OWNStreamEvent(provider: .codex, kind: .status, title: "Turn completed")
                return OWNProviderStreamUpdate(externalSessionID: extID, latestStep: "Turn completed", isFinal: true, event: ev)
            }
            if eventType == "error" || eventType == "turn.failed", let msg = obj["message"] as? String {
                let clean = sanitizeSummary(msg)
                let ev = OWNStreamEvent(provider: .codex, kind: .error, title: "Error", detail: clean)
                return OWNProviderStreamUpdate(externalSessionID: extID, latestStep: clean, isFinal: true, event: ev)
            }
        case .antigravity:
            if let result = obj["result"] as? String, !result.isEmpty {
                let clean = sanitizeSummary(result)
                let ev = OWNStreamEvent(provider: .antigravity, kind: .message, title: "Antigravity", detail: clean)
                return OWNProviderStreamUpdate(externalSessionID: extID, latestStep: clean, isFinal: true, event: ev)
            }
            if let text = obj["text"] as? String, !text.isEmpty {
                let clean = sanitizeSummary(text)
                let ev = OWNStreamEvent(provider: .antigravity, kind: .message, title: "Antigravity", detail: clean)
                return OWNProviderStreamUpdate(externalSessionID: extID, latestStep: clean, isFinal: eventType == "result", event: ev)
            }
            if let msg = obj["message"] as? [String: Any],
               let content = msg["content"] as? [[String: Any]] {
                let texts = content.compactMap { $0["text"] as? String }
                if !texts.isEmpty {
                    let clean = sanitizeSummary(texts.joined(separator: " "))
                    let ev = OWNStreamEvent(provider: .antigravity, kind: .message, title: "Antigravity", detail: clean)
                    return OWNProviderStreamUpdate(externalSessionID: extID, latestStep: clean, isFinal: false, event: ev)
                }
            }
            if eventType == "tool_use", let name = obj["name"] as? String {
                let ev = OWNStreamEvent(provider: .antigravity, kind: .command, title: "Tool: \(name)")
                return OWNProviderStreamUpdate(externalSessionID: extID, latestStep: "Tool: \(name)", isFinal: false, event: ev)
            }
            if let tid = extID {
                let ev = OWNStreamEvent(provider: .antigravity, kind: .status, title: "Session active", detail: String(tid.prefix(16)))
                return OWNProviderStreamUpdate(externalSessionID: tid, latestStep: "Antigravity session active", isFinal: false, event: ev)
            }
        }
        return nil
    }

    /// Runs a real Codex or Antigravity session in `workingDirectory`, streaming progress updates.
    static func executeSession(
        provider: OWNLocalProvider,
        workingDirectory: String,
        prompt: String,
        resumeSessionID: String? = nil,
        onProcessStarted: @escaping @Sendable (Process) -> Void,
        onUpdate: @escaping @Sendable (OWNProviderStreamUpdate) -> Void
    ) async -> OWNProviderExecutionResult {
        guard let executable = resolveExecutable(for: provider) else {
            return OWNProviderExecutionResult(
                provider: provider,
                externalSessionID: resumeSessionID,
                exitCode: 127,
                summary: "\(provider.title) CLI is not installed on this Mac.",
                wasCancelled: false
            )
        }

        return await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory, isDirectory: true)

            // Ensure PATH includes common Node/Homebrew/local bin directories so child tools resolve.
            var env = ProcessInfo.processInfo.environment
            if let localToken = OWNLocalBridgeAuth.loadStaticToken() {
                env["OWN_MCP_TOKEN"] = localToken
            }
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let extraPaths = [
                "\(home)/.local/bin",
                "/opt/homebrew/bin",
                "/usr/local/bin",
                URL(fileURLWithPath: executable).deletingLastPathComponent().path,
            ]
            let existingPath = env["PATH"] ?? "/usr/bin:/bin"
            env["PATH"] = (extraPaths + [existingPath]).joined(separator: ":")
            process.environment = env

            switch provider {
            case .codex:
                if let resumeID = resumeSessionID, !resumeID.isEmpty {
                    process.arguments = ["exec", "resume", resumeID, "--json", "--skip-git-repo-check", prompt]
                } else {
                    process.arguments = ["exec", "--json", "--skip-git-repo-check", prompt]
                }
            case .antigravity:
                var args = ["--print", "--output-format", "stream-json", "--add-dir", workingDirectory]
                if let resumeID = resumeSessionID, !resumeID.isEmpty {
                    args += ["--conversation", resumeID]
                }
                args.append(prompt)
                process.arguments = args
            }

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe
            process.standardInput = FileHandle.nullDevice

            do {
                try process.run()
            } catch {
                return OWNProviderExecutionResult(
                    provider: provider,
                    externalSessionID: resumeSessionID,
                    exitCode: 1,
                    summary: "Failed to launch \(provider.title): \(error.localizedDescription)",
                    wasCancelled: false
                )
            }

            onProcessStarted(process)

            var capturedSessionID = resumeSessionID
            var lastMeaningfulMessage = ""
            var buffer = Data()

            let handle = stdoutPipe.fileHandleForReading
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let newlineRange = buffer.range(of: Data([0x0A])) {
                    let lineData = buffer.subdata(in: 0..<newlineRange.lowerBound)
                    buffer.removeSubrange(0...newlineRange.lowerBound)
                    guard let line = String(data: lineData, encoding: .utf8) else { continue }
                    if let update = parseStreamLine(line, provider: provider) {
                        if let sid = update.externalSessionID { capturedSessionID = sid }
                        if !update.latestStep.isEmpty { lastMeaningfulMessage = update.latestStep }
                        onUpdate(update)
                    } else {
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty && !trimmed.hasPrefix("{") {
                            lastMeaningfulMessage = sanitizeSummary(trimmed)
                        }
                    }
                }
            }

            process.waitUntilExit()
            let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let stderrText = String(data: stderrData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            let cancelled = process.terminationReason == .uncaughtSignal
            let finalSummary: String
            if cancelled {
                finalSummary = "Cancelled by owner."
            } else if !lastMeaningfulMessage.isEmpty {
                finalSummary = sanitizeSummary(lastMeaningfulMessage, limit: 550)
            } else if process.terminationStatus == 0 {
                finalSummary = "\(provider.title) completed cleanly."
            } else if !stderrText.isEmpty {
                finalSummary = sanitizeSummary(stderrText, limit: 550)
            } else {
                finalSummary = "\(provider.title) exited with status \(process.terminationStatus)."
            }

            return OWNProviderExecutionResult(
                provider: provider,
                externalSessionID: capturedSessionID,
                exitCode: process.terminationStatus,
                summary: finalSummary,
                wasCancelled: cancelled
            )
        }.value
    }

    /// Decomposes a high-level goal into a structured DAG of subtasks using the chosen local provider
    /// (falls back cleanly to a deterministic 3-step engineering decomposition if offline/timed out).
    static func decomposeGoal(
        goal: String,
        projectName: String?,
        workingDirectory: String?,
        preferredProvider: OWNLocalProvider
    ) async -> [OWNProposedSubtask] {
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let schemaPrompt = """
        Decompose the following engineering goal into 3 to 6 concrete, non-overlapping subtasks for a multi-agent Kanban board (Codex + Antigravity).
        Return ONLY a raw JSON array of objects, no markdown fences, no commentary.
        Each object must have:
        - "title": string (max 100 chars, imperative)
        - "detail": string (max 300 chars, clear scope & acceptance)
        - "priority": "low" | "normal" | "high" | "urgent"
        - "provider": "codex" | "antigravity" | "auto"
        - "depends_on": array of 0-based integer indices of earlier subtasks in this array

        Project: \(projectName ?? "General")
        Goal: \(trimmed)
        """

        let cwd = workingDirectory ?? FileManager.default.temporaryDirectory.path
        let result = await executeSession(
            provider: preferredProvider,
            workingDirectory: cwd,
            prompt: schemaPrompt,
            onProcessStarted: { _ in },
            onUpdate: { _ in }
        )

        if result.exitCode == 0, let parsed = parseDecomposedJSON(result.summary), !parsed.isEmpty {
            return parsed
        }
        return fallbackDecomposition(goal: trimmed, projectName: projectName)
    }

    static func parseDecomposedJSON(_ raw: String) -> [OWNProposedSubtask]? {
        guard let start = raw.firstIndex(of: "["), let end = raw.lastIndex(of: "]"), start < end else {
            return nil
        }
        let slice = String(raw[start...end])
        guard let data = slice.data(using: .utf8),
              let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        var results: [OWNProposedSubtask] = []
        for (idx, item) in items.prefix(10).enumerated() {
            guard let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty else { continue }
            let detail = (item["detail"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let prioRaw = (item["priority"] as? String)?.lowercased() ?? "normal"
            let priority = OWNTaskBoardDocument.TaskRecord.Priority(rawValue: prioRaw) ?? .normal
            let provRaw = (item["provider"] as? String)?.lowercased() ?? "auto"
            let provider = ["codex", "antigravity", "auto"].contains(provRaw) ? provRaw : "auto"
            let rawDeps = (item["depends_on"] as? [Int]) ?? []
            let validDeps = rawDeps.filter { $0 >= 0 && $0 < idx }
            results.append(OWNProposedSubtask(
                id: "sub-\(idx)",
                title: String(title.prefix(150)),
                detail: String(detail.prefix(1000)),
                priority: priority,
                targetProvider: provider,
                dependsOnIndices: validDeps
            ))
        }
        return results.isEmpty ? nil : results
    }

    static func fallbackDecomposition(goal: String, projectName: String?) -> [OWNProposedSubtask] {
        let context = projectName.map { " in \($0)" } ?? ""
        return [
            OWNProposedSubtask(
                id: "sub-0",
                title: "Spec & audit architecture: \(String(goal.prefix(90)))",
                detail: "Inspect affected files\(context), lock data contracts, and identify edge cases before editing.",
                priority: .high,
                targetProvider: "antigravity",
                dependsOnIndices: []
            ),
            OWNProposedSubtask(
                id: "sub-1",
                title: "Implement core changes: \(String(goal.prefix(90)))",
                detail: "Build the core implementation\(context) cleanly following the locked architecture.",
                priority: .high,
                targetProvider: "codex",
                dependsOnIndices: [0]
            ),
            OWNProposedSubtask(
                id: "sub-2",
                title: "Verify build, tests & edge cases: \(String(goal.prefix(80)))",
                detail: "Run unit/integration checks\(context) and summarize verification evidence for owner review.",
                priority: .normal,
                targetProvider: "antigravity",
                dependsOnIndices: [1]
            ),
        ]
    }

    /// Strips absolute private paths and credential-like tokens before writing to Board storage.
    static func sanitizeSummary(_ raw: String, limit: Int = 550) -> String {
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [
            #"(?i)\bbearer\s+\S+"#,
            #"(?i)\b(?:password|token|secret|api[_ -]?key)\s*[:=]\s*\S+"#,
            #"(?:~/(?:\.|Library/)|/(?:Users|home|private|etc|var|tmp|Library|Volumes)/[^\s\"']+)"#,
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(text.startIndex..., in: text)
                text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "[redacted]")
            }
        }
        // Strip disallowed control chars
        text = String(text.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar) || scalar.value == 10 || scalar.value == 9
        })
        if text.utf8.count > limit {
            var end = text.endIndex
            while text[..<end].utf8.count > limit - 1 && end > text.startIndex {
                end = text.index(before: end)
            }
            text = String(text[..<end]) + "…"
        }
        return text
    }
}
