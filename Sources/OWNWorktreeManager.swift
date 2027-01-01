import Darwin
import Foundation

// MARK: - Smart Zero-Bloat APFS Shadow Worktree Engine

/// Isolation strategy chosen per task run.
/// - `inPlace`: Zero extra files on disk; used whenever the checkout has no competing active writer.
/// - `shadowCoW`: Zero-bloat macOS APFS Copy-on-Write (`clonefile`) shadow workspace with symlinked
///   heavy dependency directories (`node_modules`, `.build`, `.venv`, `target`, `Pods`) and shared
///   Git object alternates. Never invokes `git worktree add`, never duplicates gigabytes of caches,
///   and auto-vaporizes on Approve, Cancel, or zero-diff exit.
enum OWNWorkspaceIsolationMode: String, Codable, Equatable, Sendable {
    case inPlace = "in_place"
    case shadowCoW = "shadow_cow"

    var label: String {
        switch self {
        case .inPlace: "In-place"
        case .shadowCoW: "APFS CoW Shadow"
        }
    }
}

struct OWNShadowWorktreeSlot: Identifiable, Equatable, Sendable {
    let id: String
    let taskID: String
    let sourceRepoRoot: String
    let workspacePath: String
    let baseBranch: String
    let baseCommit: String
    let mode: OWNWorkspaceIsolationMode
    let createdAt: Date
    var lastTouchedAt: Date
    var diffStat: String?
    var changedFiles: [String]
    var estimatedDeltaBytes: UInt64
    var estimatedSavedBytes: UInt64
}

struct OWNWorktreePoolSummary: Equatable, Sendable {
    let activeSlotCount: Int
    let maxSlots: Int
    let totalDeltaBytes: UInt64
    let totalSavedBytes: UInt64
    let orphanCount: Int
    let slots: [OWNShadowWorktreeSlot]
}

enum OWNWorktreeError: LocalizedError, Sendable {
    case invalidRepository(String)
    case poolExhausted(Int)
    case cloneFailed(String)
    case patchApplyFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidRepository(let msg): "Invalid Git repository: \(msg)"
        case .poolExhausted(let max): "Smart worktree pool limit reached (\(max) active slots). Sweep or approve a finished task first."
        case .cloneFailed(let msg): "Failed to create APFS CoW workspace: \(msg)"
        case .patchApplyFailed(let msg): "Could not cleanly apply shadow patch to main repo: \(msg)"
        }
    }
}

/// Manages zero-bloat APFS Copy-on-Write shadow workspaces for concurrent multi-agent runs.
@MainActor
final class OWNWorktreeManager: ObservableObject {
    static let shared = OWNWorktreeManager()

    /// Maximum concurrent shadow slots allowed on disk at once.
    static let maxShadowSlots = 4

    /// Heavy dependency/build directories that are symlinked read-through instead of cloned/reinstalled.
    nonisolated static let sharedHeavyDirectories: Set<String> = [
        "node_modules", ".build", "target", ".venv", "venv",
        "Pods", "DerivedData", ".next", ".nuxt", ".turbo",
        "vendor", "dist", "build", ".gradle", ".dart_tool",
        "__pycache__", ".pytest_cache", ".mypy_cache"
    ]

    @Published private(set) var slots: [OWNShadowWorktreeSlot] = []
    @Published private(set) var activeInPlaceOwners: [String: String] = [:] // canonicalRepoRoot -> taskID
    @Published private(set) var totalDeltaBytes: UInt64 = 0
    @Published private(set) var totalSavedBytes: UInt64 = 0
    @Published private(set) var lastSweepAt: Date?

    let poolRootURL: URL

    init(poolRootURL: URL? = nil) {
        if let poolRootURL {
            self.poolRootURL = poolRootURL
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.poolRootURL = caches.appendingPathComponent("OWN/shadow-worktrees", isDirectory: true)
        }
    }

    var poolSummary: OWNWorktreePoolSummary {
        OWNWorktreePoolSummary(
            activeSlotCount: slots.count,
            maxSlots: Self.maxShadowSlots,
            totalDeltaBytes: totalDeltaBytes,
            totalSavedBytes: totalSavedBytes,
            orphanCount: discoverOrphanDirectories().count,
            slots: slots
        )
    }

    /// Acquires an execution directory for `taskID` on `repoRoot`.
    /// Uses in-place execution with 0 extra disk bytes whenever no other active task holds `repoRoot`
    /// and `forceIsolated` is false. Automatically upgrades to an APFS CoW shadow slot on contention.
    func acquireWorkspace(
        taskID: String,
        repoRoot: String,
        forceIsolated: Bool = false
    ) async throws -> OWNShadowWorktreeSlot {
        let canonical = URL(fileURLWithPath: repoRoot, isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath().path

        if let existing = slots.first(where: { $0.taskID == taskID && $0.sourceRepoRoot == canonical }) {
            return existing
        }

        let currentOwner = activeInPlaceOwners[canonical]
        let needsIsolation = forceIsolated || (currentOwner != nil && currentOwner != taskID)

        let gitInfo = await Task.detached(priority: .userInitiated) {
            Self.readGitHead(at: canonical)
        }.value
        guard let gitInfo else {
            throw OWNWorktreeError.invalidRepository("No verified Git HEAD found at checkout.")
        }

        if !needsIsolation {
            activeInPlaceOwners[canonical] = taskID
            return OWNShadowWorktreeSlot(
                id: "inplace-\(String(taskID.prefix(8)))",
                taskID: taskID,
                sourceRepoRoot: canonical,
                workspacePath: canonical,
                baseBranch: gitInfo.branch,
                baseCommit: gitInfo.commit,
                mode: .inPlace,
                createdAt: Date(),
                lastTouchedAt: Date(),
                diffStat: nil,
                changedFiles: [],
                estimatedDeltaBytes: 0,
                estimatedSavedBytes: 0
            )
        }

        // Recycle any clean idle slot first so we never hit the cap needlessly.
        await sweepCleanSlots()
        guard slots.count < Self.maxShadowSlots else {
            throw OWNWorktreeError.poolExhausted(Self.maxShadowSlots)
        }

        let slotID = "wt-\(String(taskID.prefix(8)))-\(String(UUID().uuidString.prefix(4)).lowercased())"
        let destURL = poolRootURL.appendingPathComponent(slotID, isDirectory: true)

        try await Task.detached(priority: .userInitiated) {
            try Self.materializeAPFSShadow(from: canonical, to: destURL.path)
        }.value

        let savedBytes = await Task.detached(priority: .utility) {
            Self.estimateSavedBytes(atSourceRepo: canonical)
        }.value

        let slot = OWNShadowWorktreeSlot(
            id: slotID,
            taskID: taskID,
            sourceRepoRoot: canonical,
            workspacePath: destURL.path,
            baseBranch: gitInfo.branch,
            baseCommit: gitInfo.commit,
            mode: .shadowCoW,
            createdAt: Date(),
            lastTouchedAt: Date(),
            diffStat: nil,
            changedFiles: [],
            estimatedDeltaBytes: 0,
            estimatedSavedBytes: savedBytes
        )
        slots.append(slot)
        await refreshAccounting()
        return slot
    }

    /// Releases an in-place lock after a task run finishes.
    func releaseInPlaceLock(taskID: String) {
        for (repo, owner) in activeInPlaceOwners where owner == taskID {
            activeInPlaceOwners.removeValue(forKey: repo)
        }
    }

    /// Inspects git diff inside a slot (either in-place or shadowCoW) and updates its diff metadata.
    /// If a shadow slot finished with 0 changed files, vaporizes it immediately to keep disk at 0 bytes.
    func inspectAndMaybeAutoClean(slot: OWNShadowWorktreeSlot) async -> (diffStat: String?, changedFiles: [String], autoCleaned: Bool) {
        let path = slot.workspacePath
        let result = await Task.detached(priority: .utility) {
            Self.readDiffSummary(at: path)
        }.value

        if slot.mode == .inPlace {
            releaseInPlaceLock(taskID: slot.taskID)
            return (result.diffStat, result.changedFiles, false)
        }

        if result.changedFiles.isEmpty {
            await discardSlot(id: slot.id)
            return (nil, [], true)
        }

        let deltaBytes = await Task.detached(priority: .utility) {
            Self.measureModifiedBytes(at: path, changedFiles: result.changedFiles)
        }.value

        if let index = slots.firstIndex(where: { $0.id == slot.id }) {
            slots[index].diffStat = result.diffStat
            slots[index].changedFiles = result.changedFiles
            slots[index].estimatedDeltaBytes = deltaBytes
            slots[index].lastTouchedAt = Date()
        }
        recomputeTotalDelta()
        return (result.diffStat, result.changedFiles, false)
    }

    /// Applies the shadow workspace's diff cleanly onto the primary repo checkout (`git apply --3way`)
    /// and vaporizes the shadow workspace on success.
    func applyShadowPatchAndCleanup(slotID: String) async throws -> String {
        guard let slot = slots.first(where: { $0.id == slotID && $0.mode == .shadowCoW }) else {
            return "No shadow workspace to apply."
        }
        let summary = try await Task.detached(priority: .userInitiated) {
            try Self.applyDiff(fromShadow: slot.workspacePath, intoPrimary: slot.sourceRepoRoot)
        }.value
        await discardSlot(id: slotID)
        return summary
    }

    /// Permanently deletes a shadow workspace slot and reclaims its disk space.
    func discardSlot(id: String) async {
        guard let index = slots.firstIndex(where: { $0.id == id }) else { return }
        let path = slots[index].workspacePath
        slots.remove(at: index)
        await Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(atPath: path)
        }.value
        recomputeTotalDelta()
    }

    /// Sweeps any clean shadow slots and orphaned cache directories under `poolRootURL`.
    func sweepCleanSlots(includeOrphans: Bool = true) async {
        var toRemove: [String] = []
        for slot in slots where slot.mode == .shadowCoW {
            let summary = await Task.detached(priority: .utility) {
                Self.readDiffSummary(at: slot.workspacePath)
            }.value
            if summary.changedFiles.isEmpty {
                toRemove.append(slot.id)
            }
        }
        for id in toRemove {
            await discardSlot(id: id)
        }
        if includeOrphans {
            let orphans = discoverOrphanDirectories()
            await Task.detached(priority: .utility) {
                for url in orphans {
                    try? FileManager.default.removeItem(at: url)
                }
            }.value
        }
        lastSweepAt = Date()
        await refreshAccounting()
    }

    func refreshAccounting() async {
        for idx in slots.indices {
            let slot = slots[idx]
            guard slot.mode == .shadowCoW else { continue }
            let diff = await Task.detached(priority: .utility) { Self.readDiffSummary(at: slot.workspacePath) }.value
            let delta = await Task.detached(priority: .utility) { Self.measureModifiedBytes(at: slot.workspacePath, changedFiles: diff.changedFiles) }.value
            slots[idx].diffStat = diff.diffStat
            slots[idx].changedFiles = diff.changedFiles
            slots[idx].estimatedDeltaBytes = delta
        }
        recomputeTotalDelta()
    }

    func slot(forTask taskID: String) -> OWNShadowWorktreeSlot? {
        slots.first(where: { $0.taskID == taskID })
    }

    private func recomputeTotalDelta() {
        totalDeltaBytes = slots.reduce(0) { $0 + $1.estimatedDeltaBytes }
        totalSavedBytes = slots.reduce(0) { $0 + $1.estimatedSavedBytes }
    }

    nonisolated static func estimateSavedBytes(atSourceRepo repoPath: String) -> UInt64 {
        let fm = FileManager.default
        var targets: [String] = []
        let gitObjects = (repoPath as NSString).appendingPathComponent(".git/objects")
        if fm.fileExists(atPath: gitObjects) { targets.append(gitObjects) }
        for heavy in sharedHeavyDirectories {
            let full = (repoPath as NSString).appendingPathComponent(heavy)
            if fm.fileExists(atPath: full) { targets.append(full) }
        }
        guard !targets.isEmpty else { return 0 }
        let du = Shell.run("/usr/bin/du", ["-sk"] + targets)
        guard du.status == 0 else { return 0 }
        var totalKB: UInt64 = 0
        for line in du.output.split(separator: "\n") {
            if let kb = UInt64(line.split(whereSeparator: \.isWhitespace).first ?? "") {
                totalKB += kb
            }
        }
        return totalKB * 1024
    }

    private func discoverOrphanDirectories() -> [URL] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: poolRootURL, includingPropertiesForKeys: nil) else {
            return []
        }
        let known = Set(slots.map(\.workspacePath))
        return entries.filter { !known.contains($0.path) }
    }

    // MARK: - Low-Level APFS CoW & Git Helpers (Non-Isolated)

    nonisolated static func readGitHead(at repoRoot: String) -> (branch: String, commit: String)? {
        let branchRes = Shell.run("/usr/bin/git", ["-C", repoRoot, "rev-parse", "--abbrev-ref", "HEAD"])
        let commitRes = Shell.run("/usr/bin/git", ["-C", repoRoot, "rev-parse", "--short", "HEAD"])
        guard branchRes.status == 0, commitRes.status == 0 else { return nil }
        let branch = branchRes.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let commit = commitRes.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !branch.isEmpty, !commit.isEmpty else { return nil }
        return (branch, commit)
    }

    /// Creates a zero-bloat APFS Copy-on-Write shadow workspace:
    /// 1. Heavy dependency dirs (`node_modules`, `.build`, `.venv`, etc.) are symlinked -> 0 bytes copied.
    /// 2. `.git` shares `objects` via alternates + symlinks refs/packed-refs, cloning only `index` & `HEAD` -> ~KB, 0 object duplication.
    /// 3. Source files use `Darwin.clonefile` (APFS CoW) -> 0 extra physical blocks until mutated!
    nonisolated static func materializeAPFSShadow(from sourceRoot: String, to destRoot: String) throws {
        let fm = FileManager.default
        let destURL = URL(fileURLWithPath: destRoot, isDirectory: true)
        try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destRoot) {
            try fm.removeItem(atPath: destRoot)
        }
        try fm.createDirectory(atPath: destRoot, withIntermediateDirectories: true)

        let entries = try fm.contentsOfDirectory(atPath: sourceRoot)
        for entry in entries {
            let srcPath = (sourceRoot as NSString).appendingPathComponent(entry)
            let dstPath = (destRoot as NSString).appendingPathComponent(entry)

            if entry == ".git" {
                try setupLightweightGitDir(sourceRepo: sourceRoot, destRepo: destRoot)
                continue
            }

            if sharedHeavyDirectories.contains(entry) {
                try fm.createSymbolicLink(atPath: dstPath, withDestinationPath: srcPath)
                continue
            }

            // Use APFS clonefile (CoW, 0 extra bytes on APFS); gracefully fall back to cp -cR / copyItem.
            let rc = clonefile(srcPath, dstPath, 0)
            if rc != 0 {
                let cp = Shell.run("/bin/cp", ["-cR", srcPath, dstPath])
                if cp.status != 0 {
                    try fm.copyItem(atPath: srcPath, toPath: dstPath)
                }
            }
        }
    }

    /// Creates a minimal `.git` directory sharing `.git/objects` via `alternates` so zero git history
    /// bytes are duplicated while keeping `index` and `HEAD` isolated from the primary checkout.
    nonisolated private static func setupLightweightGitDir(sourceRepo: String, destRepo: String) throws {
        let fm = FileManager.default
        let srcGit = (sourceRepo as NSString).appendingPathComponent(".git")
        let dstGit = (destRepo as NSString).appendingPathComponent(".git")

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: srcGit, isDirectory: &isDir), isDir.boolValue else {
            throw OWNWorktreeError.cloneFailed("Primary repo .git directory not found.")
        }

        try fm.createDirectory(atPath: dstGit, withIntermediateDirectories: true)
        let dstObjectsInfo = (dstGit as NSString).appendingPathComponent("objects/info")
        try fm.createDirectory(atPath: dstObjectsInfo, withIntermediateDirectories: true)

        // Share all git objects with zero disk duplication via alternates.
        let srcObjects = (srcGit as NSString).appendingPathComponent("objects")
        let alternatesPath = (dstObjectsInfo as NSString).appendingPathComponent("alternates")
        try (srcObjects + "\n").write(toFile: alternatesPath, atomically: true, encoding: .utf8)

        // Clone tiny mutable state files (`HEAD`, `index`, `config`), symlink read-only refs/hooks.
        for mutable in ["HEAD", "index", "config"] {
            let s = (srcGit as NSString).appendingPathComponent(mutable)
            let d = (dstGit as NSString).appendingPathComponent(mutable)
            if fm.fileExists(atPath: s) {
                if clonefile(s, d, 0) != 0 {
                    try fm.copyItem(atPath: s, toPath: d)
                }
            }
        }
        for shared in ["refs", "packed-refs"] {
            let s = (srcGit as NSString).appendingPathComponent(shared)
            let d = (dstGit as NSString).appendingPathComponent(shared)
            if fm.fileExists(atPath: s) && !fm.fileExists(atPath: d) {
                try fm.createSymbolicLink(atPath: d, withDestinationPath: s)
            }
        }
        // Build a private `.git/info/exclude` combining the primary repo's excludes
        // with all symlinked heavy directories so `git status`/`git diff`/`git apply`
        // never treat shared dependency symlinks as untracked changes.
        let dstInfoDir = (dstGit as NSString).appendingPathComponent("info")
        try fm.createDirectory(atPath: dstInfoDir, withIntermediateDirectories: true)
        let srcExclude = (srcGit as NSString).appendingPathComponent("info/exclude")
        var excludeText = (try? String(contentsOfFile: srcExclude, encoding: .utf8)) ?? ""
        if !excludeText.isEmpty && !excludeText.hasSuffix("\n") { excludeText += "\n" }
        excludeText += "# OWN zero-bloat APFS CoW shared symlinks\n"
        for heavy in sharedHeavyDirectories.sorted() {
            excludeText += "/\(heavy)\n"
        }
        let dstExclude = (dstInfoDir as NSString).appendingPathComponent("exclude")
        try excludeText.write(toFile: dstExclude, atomically: true, encoding: .utf8)
    }

    nonisolated static func readDiffSummary(at repoPath: String) -> (diffStat: String?, changedFiles: [String]) {
        let statusRes = Shell.run("/usr/bin/git", ["-C", repoPath, "status", "--porcelain"])
        guard statusRes.status == 0 else { return (nil, []) }
        let lines = statusRes.output.split(separator: "\n", omittingEmptySubsequences: true)
        var files: [String] = []
        for line in lines {
            guard line.count >= 4 else { continue }
            let rawPath = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            let clean = rawPath.components(separatedBy: " -> ").last ?? rawPath
            let unquoted = clean.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if !unquoted.isEmpty && !unquoted.hasPrefix("/") && !unquoted.contains("..") {
                files.append(unquoted)
            }
        }
        guard !files.isEmpty else { return (nil, []) }
        let statRes = Shell.run("/usr/bin/git", ["-C", repoPath, "diff", "--shortstat"])
        let statLine = statRes.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = statLine.isEmpty ? "\(files.count) changed \(files.count == 1 ? "file" : "files")" : statLine
        return (label, Array(files.prefix(64)))
    }

    nonisolated static func measureModifiedBytes(at workspacePath: String, changedFiles: [String]) -> UInt64 {
        let fm = FileManager.default
        var total: UInt64 = 0
        for rel in changedFiles {
            let full = (workspacePath as NSString).appendingPathComponent(rel)
            if let attrs = try? fm.attributesOfItem(atPath: full),
               let size = attrs[.size] as? NSNumber {
                total += size.uint64Value
            }
        }
        return total
    }

    nonisolated static func applyDiff(fromShadow shadowPath: String, intoPrimary primaryPath: String) throws -> String {
        // Stage untracked files with intent-to-add so git diff captures new files too.
        _ = Shell.run("/usr/bin/git", ["-C", shadowPath, "add", "-N", "."])
        let diffRes = Shell.run("/usr/bin/git", ["-C", shadowPath, "diff", "--binary"])
        guard diffRes.status == 0 else {
            throw OWNWorktreeError.patchApplyFailed("Failed to generate diff from shadow workspace.")
        }
        let patch = diffRes.output
        guard !patch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "No changes to apply."
        }

        let tempPatch = FileManager.default.temporaryDirectory
            .appendingPathComponent("own-shadow-\(UUID().uuidString).patch")
        defer { try? FileManager.default.removeItem(at: tempPatch) }
        try patch.write(to: tempPatch, atomically: true, encoding: .utf8)

        let applyRes = Shell.run("/usr/bin/git", ["-C", primaryPath, "apply", "--3way", tempPatch.path])
        guard applyRes.status == 0 else {
            throw OWNWorktreeError.patchApplyFailed(applyRes.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let summary = readDiffSummary(at: shadowPath)
        return summary.diffStat ?? "Applied \(summary.changedFiles.count) files."
    }
}
