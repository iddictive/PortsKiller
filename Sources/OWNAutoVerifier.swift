import Foundation

// MARK: - Unified Git Diff Parser & Auto-Verification Gate

struct OWNDiffLine: Identifiable, Equatable, Sendable {
    enum Kind: Sendable {
        case hunk, added, removed, context
    }
    let id: Int
    let kind: Kind
    let text: String
}

struct OWNDiffFile: Identifiable, Equatable, Sendable {
    let id: String // relative path
    let path: String
    let additions: Int
    let deletions: Int
    let isUntracked: Bool
    let lines: [OWNDiffLine]
}

struct OWNUnifiedDiffDocument: Equatable, Sendable {
    let repoPath: String
    let branch: String
    let isShadowCoW: Bool
    let files: [OWNDiffFile]
    let totalAdditions: Int
    let totalDeletions: Int
    let shortStat: String
    let truncated: Bool

    var isEmpty: Bool { files.isEmpty }
}

struct OWNVerificationRecipe: Equatable, Sendable {
    let label: String
    let executable: String
    let arguments: [String]
}

struct OWNVerificationResult: Equatable, Sendable {
    let recipeLabel: String
    let passed: Bool
    let exitCode: Int32
    let durationSeconds: Double
    let outputTail: String
    let verifiedAt: Date
}

enum OWNAutoVerifier {
    /// Detects the primary safe build/check command for a repository checkout.
    nonisolated static func detectRecipe(at repoRoot: String) -> OWNVerificationRecipe? {
        let fm = FileManager.default
        let pkgSwift = (repoRoot as NSString).appendingPathComponent("Package.swift")
        if fm.fileExists(atPath: pkgSwift) {
            return OWNVerificationRecipe(label: "swift build", executable: "/usr/bin/swift", arguments: ["build"])
        }

        let pkgJSON = (repoRoot as NSString).appendingPathComponent("package.json")
        if let data = fm.contents(atPath: pkgJSON),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let scripts = obj["scripts"] as? [String: Any] {
            let pm: String
            if fm.fileExists(atPath: (repoRoot as NSString).appendingPathComponent("pnpm-lock.yaml")) { pm = "pnpm" }
            else if fm.fileExists(atPath: (repoRoot as NSString).appendingPathComponent("bun.lockb"))
                        || fm.fileExists(atPath: (repoRoot as NSString).appendingPathComponent("bun.lock")) { pm = "bun" }
            else if fm.fileExists(atPath: (repoRoot as NSString).appendingPathComponent("yarn.lock")) { pm = "yarn" }
            else { pm = "npm" }

            let chosenScript = ["typecheck", "check", "test", "build"].first { scripts[$0] != nil }
            if let script = chosenScript {
                let execPath = resolveTool(pm) ?? "/usr/bin/env"
                let args = execPath == "/usr/bin/env" ? [pm, "run", script] : ["run", script]
                return OWNVerificationRecipe(label: "\(pm) run \(script)", executable: execPath, arguments: args)
            }
        }

        if fm.fileExists(atPath: (repoRoot as NSString).appendingPathComponent("Cargo.toml")),
           let cargo = resolveTool("cargo") {
            return OWNVerificationRecipe(label: "cargo check", executable: cargo, arguments: ["check"])
        }

        if fm.fileExists(atPath: (repoRoot as NSString).appendingPathComponent("pyproject.toml"))
            || fm.fileExists(atPath: (repoRoot as NSString).appendingPathComponent("pytest.ini")),
           let pytest = resolveTool("pytest") {
            return OWNVerificationRecipe(label: "pytest -q", executable: pytest, arguments: ["-q"])
        }

        return nil
    }

    nonisolated static func runVerification(at repoRoot: String) -> OWNVerificationResult? {
        guard let recipe = detectRecipe(at: repoRoot) else { return nil }
        let start = Date()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: recipe.executable)
        proc.arguments = recipe.arguments
        proc.currentDirectoryURL = URL(fileURLWithPath: repoRoot, isDirectory: true)
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", env["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")
        proc.environment = env

        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = outPipe
        proc.standardInput = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            return OWNVerificationResult(
                recipeLabel: recipe.label,
                passed: false,
                exitCode: 127,
                durationSeconds: Date().timeIntervalSince(start),
                outputTail: "Failed to run \(recipe.label): \(error.localizedDescription)",
                verifiedAt: Date()
            )
        }

        // Bounded timeout: 90s max for fast verification gate
        let deadline = Date().addingTimeInterval(90)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.15)
        }
        if proc.isRunning {
            proc.terminate()
            proc.waitUntilExit()
            return OWNVerificationResult(
                recipeLabel: recipe.label,
                passed: false,
                exitCode: 124,
                durationSeconds: 90,
                outputTail: "\(recipe.label) timed out after 90s.",
                verifiedAt: Date()
            )
        }

        let rawData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let fullText = String(decoding: rawData, as: UTF8.self)
        let tailLines = fullText.split(separator: "\n", omittingEmptySubsequences: false).suffix(30).joined(separator: "\n")
        let cleanTail = OWNProviderRuntime.sanitizeSummary(tailLines, limit: 1_200)

        return OWNVerificationResult(
            recipeLabel: recipe.label,
            passed: proc.terminationStatus == 0,
            exitCode: proc.terminationStatus,
            durationSeconds: Date().timeIntervalSince(start),
            outputTail: cleanTail.isEmpty ? (proc.terminationStatus == 0 ? "Passed cleanly." : "Exited \(proc.terminationStatus).") : cleanTail,
            verifiedAt: Date()
        )
    }

    /// Reads and parses a bounded unified Git diff for the Diff & Checks Review tab.
    nonisolated static func readUnifiedDiff(at repoPath: String, isShadowCoW: Bool) -> OWNUnifiedDiffDocument {
        let head = OWNWorktreeManager.readGitHead(at: repoPath)
        let branch = head?.branch ?? "HEAD"

        let statusRes = Shell.run("/usr/bin/git", ["-C", repoPath, "status", "--porcelain"])
        var untrackedPaths: Set<String> = []
        if statusRes.status == 0 {
            for line in statusRes.output.split(separator: "\n", omittingEmptySubsequences: true) {
                if line.hasPrefix("?? "), line.count > 3 {
                    let path = String(line.dropFirst(3)).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                    if !path.isEmpty { untrackedPaths.insert(path) }
                }
            }
        }

        let diffRes = Shell.run("/usr/bin/git", ["-C", repoPath, "diff", "--no-color", "--unified=3"])
        let parsed = parseUnifiedDiff(diffRes.output, untrackedPaths: untrackedPaths, repoPath: repoPath)

        let totalAdd = parsed.files.reduce(0) { $0 + $1.additions }
        let totalDel = parsed.files.reduce(0) { $0 + $1.deletions }
        let count = parsed.files.count
        let shortStat = count == 0
            ? "Clean working tree"
            : "\(count) \(count == 1 ? "file" : "files")  +\(totalAdd) -\(totalDel)"

        return OWNUnifiedDiffDocument(
            repoPath: repoPath,
            branch: branch,
            isShadowCoW: isShadowCoW,
            files: parsed.files,
            totalAdditions: totalAdd,
            totalDeletions: totalDel,
            shortStat: shortStat,
            truncated: parsed.truncated
        )
    }

    nonisolated static func parseUnifiedDiff(
        _ rawDiff: String,
        untrackedPaths: Set<String>,
        repoPath: String
    ) -> (files: [OWNDiffFile], truncated: Bool) {
        var files: [OWNDiffFile] = []
        var truncated = false
        let maxLinesPerFile = 180
        let maxFiles = 30

        var currentPath: String?
        var currentLines: [OWNDiffLine] = []
        var adds = 0
        var dels = 0
        var lineCounter = 0

        func flushCurrent() {
            guard let path = currentPath else { return }
            files.append(OWNDiffFile(
                id: path,
                path: path,
                additions: adds,
                deletions: dels,
                isUntracked: false,
                lines: currentLines
            ))
            currentPath = nil
            currentLines = []
            adds = 0
            dels = 0
        }

        for rawLine in rawDiff.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line.hasPrefix("diff --git ") {
                flushCurrent()
                if files.count >= maxFiles {
                    truncated = true
                    break
                }
                if let bRange = line.range(of: " b/") {
                    currentPath = String(line[bRange.upperBound...])
                } else {
                    currentPath = "file-\(files.count + 1)"
                }
                continue
            }
            guard currentPath != nil else { continue }
            if line.hasPrefix("index ") || line.hasPrefix("--- ") || line.hasPrefix("+++ ") || line.hasPrefix("new file") || line.hasPrefix("deleted file") {
                continue
            }
            if currentLines.count >= maxLinesPerFile {
                truncated = true
                continue
            }
            lineCounter += 1
            if line.hasPrefix("@@") {
                currentLines.append(OWNDiffLine(id: lineCounter, kind: .hunk, text: line))
            } else if line.hasPrefix("+") {
                adds += 1
                currentLines.append(OWNDiffLine(id: lineCounter, kind: .added, text: line))
            } else if line.hasPrefix("-") {
                dels += 1
                currentLines.append(OWNDiffLine(id: lineCounter, kind: .removed, text: line))
            } else {
                currentLines.append(OWNDiffLine(id: lineCounter, kind: .context, text: line))
            }
        }
        flushCurrent()

        // Include small previews for untracked new files
        let fm = FileManager.default
        for rel in untrackedPaths.sorted() where files.count < maxFiles {
            let full = (repoPath as NSString).appendingPathComponent(rel)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: full, isDirectory: &isDir), !isDir.boolValue else { continue }
            guard let data = fm.contents(atPath: full), data.count <= 64 * 1024,
                  let text = String(data: data, encoding: .utf8) else {
                files.append(OWNDiffFile(id: rel, path: rel, additions: 0, deletions: 0, isUntracked: true, lines: []))
                continue
            }
            let rawLines = text.split(separator: "\n", omittingEmptySubsequences: false).prefix(60)
            let diffLines = rawLines.enumerated().map { idx, l in
                OWNDiffLine(id: 100_000 + files.count * 1000 + idx, kind: .added, text: "+" + String(l))
            }
            files.append(OWNDiffFile(
                id: rel,
                path: rel,
                additions: rawLines.count,
                deletions: 0,
                isUntracked: true,
                lines: diffLines
            ))
        }

        return (files, truncated)
    }

    nonisolated private static func resolveTool(_ name: String) -> String? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "\(home)/.local/bin/\(name)",
            "\(home)/.cargo/bin/\(name)",
        ]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            for dir in path.split(separator: ":") {
                candidates.append("\(dir)/\(name)")
            }
        }
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }
}
