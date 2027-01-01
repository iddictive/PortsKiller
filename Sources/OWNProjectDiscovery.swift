import Combine
import Foundation

// MARK: - Suggested Projects Discovery Engine

struct OWNSuggestedProject: Identifiable, Equatable, Sendable {
    let id: String // canonical root path
    let name: String
    let rootPath: String
    let branch: String
    let dirtyFileCount: Int
    let remoteLabel: String?
    let sourceLabel: String
    let activeAgentCount: Int
    let isAlreadyTracked: Bool
    let trackedProjectID: String?
    let trackedCheckoutID: String?
}

@MainActor
final class OWNProjectDiscoveryModel: ObservableObject {
    static let shared = OWNProjectDiscoveryModel()

    @Published private(set) var suggestions: [OWNSuggestedProject] = []
    @Published private(set) var isScanning = false
    @Published private(set) var lastScanAt: Date?
    @Published private(set) var localTrackedRoots: Set<String> {
        didSet {
            UserDefaults.standard.set(Array(localTrackedRoots).sorted(), forKey: Self.trackedRootsKey)
        }
    }
    @Published private(set) var localTaskRepoLinks: [String: String] {
        didSet {
            UserDefaults.standard.set(localTaskRepoLinks, forKey: Self.taskLinksKey)
        }
    }
    @Published var scanRoots: [String] {
        didSet {
            UserDefaults.standard.set(scanRoots, forKey: Self.rootsDefaultsKey)
        }
    }

    private static let rootsDefaultsKey = "OWN.projectDiscovery.scanRoots"
    private static let trackedRootsKey = "OWN.projectDiscovery.localTrackedRoots"
    private static let taskLinksKey = "OWN.projectDiscovery.localTaskRepoLinks"

    init() {
        self.localTrackedRoots = Set(UserDefaults.standard.stringArray(forKey: Self.trackedRootsKey) ?? [])
        self.localTaskRepoLinks = (UserDefaults.standard.dictionary(forKey: Self.taskLinksKey) as? [String: String]) ?? [:]
        if let saved = UserDefaults.standard.stringArray(forKey: Self.rootsDefaultsKey), !saved.isEmpty {
            self.scanRoots = saved
        } else {
            self.scanRoots = Self.detectDefaultRoots()
        }
    }

    func localRepoForTask(taskID: String) -> OWNSuggestedProject? {
        guard let root = localTaskRepoLinks[taskID] else { return nil }
        return suggestions.first(where: { $0.rootPath == root })
            ?? OWNSuggestedProject(
                id: root, name: URL(fileURLWithPath: root).lastPathComponent,
                rootPath: root, branch: "HEAD", dirtyFileCount: 0, remoteLabel: nil,
                sourceLabel: "Local", activeAgentCount: 0, isAlreadyTracked: true,
                trackedProjectID: nil, trackedCheckoutID: nil
            )
    }

    func bindTask(_ taskID: String, toLocalRepo rootPath: String?) {
        if let rootPath {
            localTaskRepoLinks[taskID] = rootPath
        } else {
            localTaskRepoLinks.removeValue(forKey: taskID)
        }
    }

    var trackedProjects: [OWNSuggestedProject] {
        suggestions.filter(\.isAlreadyTracked)
    }

    /// Probes common developer parent folders inside `~` without embedding any private absolute paths.
    static func detectDefaultRoots() -> [String] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            "05_Repo", "Projects", "Developer", "Code", "Repos", "src", "Workspace", "workspace", "dev"
        ]
        return candidates
            .map { (home as NSString).appendingPathComponent($0) }
            .filter { path in
                var isDir: ObjCBool = false
                return fm.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
            }
    }

    func addScanRoot(_ path: String) {
        let canonical = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path
        if !scanRoots.contains(canonical) {
            scanRoots.append(canonical)
        }
    }

    func removeScanRoot(_ path: String) {
        scanRoots.removeAll { $0 == path }
    }

    func scan(
        manualProjects: [ManualProject],
        registry: OWNProjectRegistryDocument,
        activeAgents: [AgentActivity] = []
    ) async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }

        let roots = scanRoots
        let trackedByRoot = Dictionary(
            registry.checkouts.map { (cid, checkout) in
                (URL(fileURLWithPath: checkout.root).standardizedFileURL.resolvingSymlinksInPath().path, (id: cid, checkout: checkout))
            },
            uniquingKeysWith: { first, _ in first }
        )

        let localTracked = localTrackedRoots
        let discovered = await Task.detached(priority: .utility) {
            Self.discoverRepos(
                scanRoots: roots,
                manualProjects: manualProjects,
                activeAgents: activeAgents,
                trackedByRoot: trackedByRoot,
                localTrackedRoots: localTracked
            )
        }.value

        suggestions = discovered
        lastScanAt = Date()
    }

    /// 1-click onboarding: tracks the repo locally immediately (guaranteed never to silently fail
    /// on bridge `allowed_roots` limits) AND also registers it in the Board checkout registry when permitted.
    func trackProject(_ suggestion: OWNSuggestedProject, boardModel: OWNTaskBoardModel) async -> Bool {
        let canonical = URL(fileURLWithPath: suggestion.rootPath, isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath().path
        localTrackedRoots.insert(canonical)

        var registeredProjectID: String? = suggestion.trackedProjectID
        var registeredCheckoutID: String? = suggestion.trackedCheckoutID

        if let stamp1 = boardModel.projectStamp() {
            let registry = boardModel.board?.registry ?? .empty
            let projectID: String?
            if let existing = registry.projects.first(where: { $0.value.name.caseInsensitiveCompare(suggestion.name) == .orderedSame }) {
                projectID = existing.key
            } else {
                let newID = UUID().uuidString.lowercased()
                let ok = await boardModel.registerProject(id: newID, name: suggestion.name, stamp: stamp1)
                projectID = ok ? newID : nil
            }
            if let projectID, let stamp2 = boardModel.projectStamp() {
                let checkoutID = UUID().uuidString.lowercased()
                if await boardModel.registerCheckout(id: checkoutID, projectID: projectID, root: canonical, stamp: stamp2) {
                    registeredProjectID = projectID
                    registeredCheckoutID = checkoutID
                }
            }
        }

        if let idx = suggestions.firstIndex(where: { $0.id == suggestion.id }) {
            let old = suggestions[idx]
            suggestions[idx] = OWNSuggestedProject(
                id: old.id,
                name: old.name,
                rootPath: old.rootPath,
                branch: old.branch,
                dirtyFileCount: old.dirtyFileCount,
                remoteLabel: old.remoteLabel,
                sourceLabel: old.sourceLabel,
                activeAgentCount: old.activeAgentCount,
                isAlreadyTracked: true,
                trackedProjectID: registeredProjectID,
                trackedCheckoutID: registeredCheckoutID
            )
        }
        return true
    }

    func untrackLocalProject(rootPath: String) {
        let canonical = URL(fileURLWithPath: rootPath, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path
        localTrackedRoots.remove(canonical)
        if let idx = suggestions.firstIndex(where: { $0.rootPath == canonical }) {
            let old = suggestions[idx]
            suggestions[idx] = OWNSuggestedProject(
                id: old.id, name: old.name, rootPath: old.rootPath, branch: old.branch,
                dirtyFileCount: old.dirtyFileCount, remoteLabel: old.remoteLabel,
                sourceLabel: old.sourceLabel, activeAgentCount: old.activeAgentCount,
                isAlreadyTracked: old.trackedCheckoutID != nil,
                trackedProjectID: old.trackedProjectID,
                trackedCheckoutID: old.trackedCheckoutID
            )
        }
    }

    nonisolated private static func discoverRepos(
        scanRoots: [String],
        manualProjects: [ManualProject],
        activeAgents: [AgentActivity],
        trackedByRoot: [String: (id: String, checkout: OWNProjectRegistryDocument.Checkout)],
        localTrackedRoots: Set<String>
    ) -> [OWNSuggestedProject] {
        let fm = FileManager.default
        var candidates: [String: String] = [:] // canonicalRoot -> sourceLabel

        func consider(_ path: String, source: String) {
            guard path.hasPrefix("/") else { return }
            let canonical = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path
            let gitDir = (canonical as NSString).appendingPathComponent(".git")
            guard fm.fileExists(atPath: gitDir) else { return }
            if candidates[canonical] == nil {
                candidates[canonical] = source
            }
        }

        for checkout in trackedByRoot.keys {
            consider(checkout, source: "Tracked")
        }
        for project in manualProjects {
            consider(project.cwd, source: "Saved Dev")
        }
        for agent in activeAgents {
            if let folder = agent.projectFolder {
                consider(folder, source: "Active Agent")
            }
        }
        for root in scanRoots {
            guard let children = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for child in children.sorted() where !child.hasPrefix(".") {
                let full = (root as NSString).appendingPathComponent(child)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue else { continue }
                consider(full, source: URL(fileURLWithPath: root).lastPathComponent)
                if candidates.count >= 64 { break }
            }
            if candidates.count >= 64 { break }
        }

        let agentFolders = activeAgents.compactMap(\.projectFolder).map {
            URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path
        }

        var results: [OWNSuggestedProject] = []
        for (rootPath, source) in candidates {
            let name = URL(fileURLWithPath: rootPath).lastPathComponent
            let branchRes = Shell.run("/usr/bin/git", ["-C", rootPath, "rev-parse", "--abbrev-ref", "HEAD"])
            let branch = branchRes.status == 0
                ? branchRes.output.trimmingCharacters(in: .whitespacesAndNewlines)
                : "detached"
            let statusRes = Shell.run("/usr/bin/git", ["-C", rootPath, "status", "--porcelain"])
            let dirtyCount = statusRes.status == 0
                ? statusRes.output.split(separator: "\n", omittingEmptySubsequences: true).count
                : 0
            let remoteRes = Shell.run("/usr/bin/git", ["-C", rootPath, "remote", "get-url", "origin"])
            let remoteLabel: String? = remoteRes.status == 0 ? parseRemoteHost(remoteRes.output) : nil
            let agentCount = agentFolders.filter { $0 == rootPath || $0.hasPrefix(rootPath + "/") }.count
            let tracked = trackedByRoot[rootPath]

            results.append(OWNSuggestedProject(
                id: rootPath,
                name: name,
                rootPath: rootPath,
                branch: branch.isEmpty ? "HEAD" : branch,
                dirtyFileCount: dirtyCount,
                remoteLabel: remoteLabel,
                sourceLabel: source,
                activeAgentCount: agentCount,
                isAlreadyTracked: tracked != nil || localTrackedRoots.contains(rootPath),
                trackedProjectID: tracked?.checkout.projectID,
                trackedCheckoutID: tracked?.id
            ))
        }

        return results.sorted { lhs, rhs in
            if lhs.isAlreadyTracked != rhs.isAlreadyTracked { return lhs.isAlreadyTracked && !rhs.isAlreadyTracked }
            if lhs.activeAgentCount != rhs.activeAgentCount { return lhs.activeAgentCount > rhs.activeAgentCount }
            if lhs.dirtyFileCount != rhs.dirtyFileCount { return lhs.dirtyFileCount > rhs.dirtyFileCount }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    nonisolated private static func parseRemoteHost(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("github.com") { return "GitHub" }
        if trimmed.contains("gitlab.com") { return "GitLab" }
        if trimmed.contains("bitbucket.org") { return "Bitbucket" }
        return "Remote"
    }
}
