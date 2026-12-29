import Foundation

struct OperationsWorkspaceSnapshot: Equatable, Sendable {
    let root: URL
    /// Nil on detached HEAD. An unborn branch still has a name.
    let branch: String?
    let upstream: String?
    /// Measured against local refs only; nil if no comparable upstream exists.
    let ahead: Int?
    let behind: Int?
    let staged: Int
    let unstaged: Int
    let untracked: Int
    let dirty: Int
    let conflicted: Int
}

enum OperationsWorkspaceError: LocalizedError {
    case notDirectory, notRepository, gitUnavailable, statusUnavailable

    var errorDescription: String? {
        switch self {
        case .notDirectory: "Choose a local folder."
        case .notRepository: "No Git working tree found in this folder."
        case .gitUnavailable: "Git could not be started."
        case .statusUnavailable: "Git status could not be read."
        }
    }
}

enum OperationsWorkspaceSource {
    /// Lightweight synchronous check for an enclosing `.git` directory/file without launching Git.
    /// Avoids protected macOS folders so it never triggers TCC prompts.
    static func hasGitRepository(at path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home + "/") {
            let parts = path.dropFirst(home.count + 1).split(separator: "/")
            if let first = parts.first,
               ["Library", "Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music"].contains(String(first)) {
                return false
            }
        }
        var current = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        for _ in 0..<8 {
            if FileManager.default.fileExists(atPath: current.appendingPathComponent(".git").path) {
                return true
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path || parent.path == home || parent.path == "/" { break }
            current = parent
        }
        return false
    }

    static func read(at directory: URL) async throws -> OperationsWorkspaceSnapshot {
        try await Task.detached(priority: .utility) {
            try readSynchronously(at: directory)
        }.value
    }

    private static func readSynchronously(at directory: URL) throws -> OperationsWorkspaceSnapshot {
        let root = try workingTree(at: directory)

        // A repository may configure executable filters. A status read must not launch them.
        let (filterData, filterStatus) = try git([
            "config", "--null", "--name-only", "--get-regexp", "^filter\\..*\\.(clean|smudge|process|required)$"
        ], at: root)
        guard filterStatus == 0 || filterStatus == 1 else { throw OperationsWorkspaceError.statusUnavailable }
        let overrides = try Set(filterData.split(separator: 0).map { entry -> String in
            let name = String(decoding: entry, as: UTF8.self)
            guard name.hasPrefix("filter."), !name.contains("="),
                  let kind = name.split(separator: ".").last,
                  ["clean", "smudge", "process", "required"].contains(kind) else {
                throw OperationsWorkspaceError.statusUnavailable
            }
            return name + (kind == "required" ? "=false" : "=")
        }).sorted().flatMap { ["-c", $0] }
        let (data, status) = try git(overrides + [
            "status", "--porcelain=v2", "--branch", "--ahead-behind", "-z",
            "--untracked-files=all", "--ignore-submodules=all", "--no-renames"
        ], at: root)
        guard status == 0 else { throw OperationsWorkspaceError.statusUnavailable }
        return parse(data, root: root)
    }

    static func workingTree(at directory: URL) throws -> URL {
        var isDirectory: ObjCBool = false
        guard directory.isFileURL,
              FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { throw OperationsWorkspaceError.notDirectory }

        let (rootData, rootStatus) = try git(["rev-parse", "--show-toplevel"], at: directory)
        guard rootStatus == 0, rootData.last == 10 else { throw OperationsWorkspaceError.notRepository }
        return URL(fileURLWithPath: String(decoding: rootData.dropLast(), as: UTF8.self), isDirectory: true)
    }

    static func git(_ arguments: [String], at directory: URL) throws -> (Data, Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = directory
        process.arguments = ["--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.untrackedCache=false"] + arguments
        let environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        process.environment = environment.merging([
            "LC_ALL": "C", "GIT_TERMINAL_PROMPT": "0", "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": ""
        ]) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        do { try process.run() } catch { throw OperationsWorkspaceError.gitUnavailable }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (output, process.terminationStatus)
    }

    private static func parse(_ data: Data, root: URL) -> OperationsWorkspaceSnapshot {
        var branch: String?, upstream: String?, ahead: Int?, behind: Int?
        var staged = 0, unstaged = 0, untracked = 0, dirty = 0, conflicted = 0
        for record in data.split(separator: 0) {
            switch record.first {
            case 35: // #
                let field = String(decoding: record, as: UTF8.self)
                if field.hasPrefix("# branch.head ") {
                    let value = String(field.dropFirst("# branch.head ".count))
                    branch = value == "(detached)" ? nil : value
                } else if field.hasPrefix("# branch.upstream ") {
                    upstream = String(field.dropFirst("# branch.upstream ".count))
                } else if field.hasPrefix("# branch.ab ") {
                    let values = field.dropFirst("# branch.ab ".count).split(separator: " ")
                    if values.count == 2 {
                        ahead = Int(values[0].dropFirst())
                        behind = Int(values[1].dropFirst())
                    }
                }
            case 49: // Ordinary tracked entry. --no-renames disables type 2.
                let codes = Array(record.prefix(4))
                guard codes.count == 4 else { continue }
                dirty += 1
                if codes[2] != 46 { staged += 1 }
                if codes[3] != 46 { unstaged += 1 }
            case 117: // Unmerged entries are reported separately.
                dirty += 1
                conflicted += 1
            case 63: // ?
                dirty += 1
                untracked += 1
            default: break
            }
        }
        return OperationsWorkspaceSnapshot(root: root, branch: branch, upstream: upstream, ahead: ahead, behind: behind,
                                           staged: staged, unstaged: unstaged, untracked: untracked, dirty: dirty, conflicted: conflicted)
    }
}
