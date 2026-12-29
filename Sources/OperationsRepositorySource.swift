import Foundation

struct OperationsRepositorySnapshot: Equatable, Sendable {
    let root: URL
    let remote: OperationsRepositoryRemote?
    let recentCommits: [OperationsRepositoryCommit]
}

struct OperationsRepositoryCommit: Equatable, Identifiable, Sendable {
    let id: String
    let subject: String
    let committedAt: Date
    var shortID: String { String(id.prefix(8)) }
}

struct OperationsRepositoryRemote: Equatable, Sendable {
    enum Provider: String, Equatable, Sendable {
        case github = "GitHub", gitlab = "GitLab", bitbucket = "Bitbucket"

        var host: String {
            switch self {
            case .github: "github.com"
            case .gitlab: "gitlab.com"
            case .bitbucket: "bitbucket.org"
            }
        }
    }

    let provider: Provider
    let slug: String
    let browserURL: URL
}

enum OperationsRepositorySource {
    private static let historyLimit = 8

    static func read(at directory: URL) async throws -> OperationsRepositorySnapshot {
        try await Task.detached(priority: .utility) {
            let root = try OperationsWorkspaceSource.workingTree(at: directory)
            return try OperationsRepositorySnapshot(root: root, remote: origin(at: root), recentCommits: history(at: root))
        }.value
    }

    private static func origin(at root: URL) throws -> OperationsRepositoryRemote? {
        // Do not apply insteadOf rewriting or return the raw configured string. It may contain credentials.
        let (data, status) = try OperationsWorkspaceSource.git(["config", "--null", "--get-all", "remote.origin.url"], at: root)
        guard status == 0, let first = data.split(separator: 0).first else { return nil }
        return browserRemote(String(decoding: first, as: UTF8.self))
    }

    private static func history(at root: URL) throws -> [OperationsRepositoryCommit] {
        let (data, status) = try OperationsWorkspaceSource.git([
            "log", "-z", "--no-show-signature", "--no-notes", "--no-decorate", "--no-patch", "--no-color",
            "--max-count=\(historyLimit)", "--format=%H%x00%ct%x00%<(120,trunc)%s", "HEAD", "--"
        ], at: root)
        if status != 0 {
            let (reference, headStatus) = try OperationsWorkspaceSource.git(["symbolic-ref", "--quiet", "HEAD"], at: root)
            // An unborn branch is normal. A damaged detached HEAD or missing object is not.
            guard headStatus == 0, reference.last == 10 else { throw OperationsWorkspaceError.statusUnavailable }
            let name = String(decoding: reference.dropLast(), as: UTF8.self)
            guard name.hasPrefix("refs/heads/") else { throw OperationsWorkspaceError.statusUnavailable }
            let (_, refStatus) = try OperationsWorkspaceSource.git(["show-ref", "--verify", "--quiet", "--", name], at: root)
            guard refStatus == 1 else { throw OperationsWorkspaceError.statusUnavailable }
            return []
        }

        let fields = data.split(separator: 0, omittingEmptySubsequences: false)
        guard fields.last?.isEmpty == true, (fields.count - 1).isMultiple(of: 3) else {
            throw OperationsWorkspaceError.statusUnavailable
        }
        return try stride(from: 0, to: fields.count - 1, by: 3).map { i in
            let id = String(decoding: fields[i], as: UTF8.self)
            guard [40, 64].contains(id.utf8.count),
                  id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  let timestamp = Int64(String(decoding: fields[i + 1], as: UTF8.self)) else {
                throw OperationsWorkspaceError.statusUnavailable
            }
            let text = String(decoding: fields[i + 2], as: UTF8.self)
            let subject = text.unicodeScalars.filter {
                switch $0.properties.generalCategory {
                case .control, .format, .lineSeparator, .paragraphSeparator: false
                default: true
                }
            }
            return OperationsRepositoryCommit(id: id, subject: String(String.UnicodeScalarView(subject)).trimmingCharacters(in: .whitespaces),
                                              committedAt: Date(timeIntervalSince1970: TimeInterval(timestamp)))
        }
    }

    static func browserRemote(_ value: String) -> OperationsRepositoryRemote? {
        let parts: (host: String, path: String)
        if value.contains("://") {
            guard let url = URLComponents(string: value),
                  let scheme = url.scheme?.lowercased(),
                  ["https", "http", "ssh", "git+ssh", "git"].contains(scheme),
                  let host = url.host, url.port == nil, url.query == nil, url.fragment == nil else { return nil }
            parts = (host, String(url.percentEncodedPath.dropFirst()))
        } else {
            // OpenSSH shorthand. Never accept a local path or a Git remote helper command.
            let pair = value.split(separator: ":", maxSplits: 1)
            guard pair.count == 2, !pair[0].contains("/"),
                  let host = pair[0].split(separator: "@").last,
                  !pair[1].contains(":") else { return nil }
            parts = (String(host), String(pair[1]))
        }
        guard let provider = [OperationsRepositoryRemote.Provider.github, .gitlab, .bitbucket]
            .first(where: { $0.host == parts.host.lowercased() }) else { return nil }
        var path = parts.path
        if path.hasSuffix(".git") { path.removeLast(4) }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard (2...10).contains(segments.count), provider == .gitlab || segments.count == 2,
              segments.allSatisfy({ segment in
                  !segment.isEmpty && segment != "." && segment != ".." && segment.utf8.count <= 100 &&
                      segment.utf8.allSatisfy {
                          (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
                      }
              }), let url = URL(string: "https://\(provider.host)/\(path)") else { return nil }
        return OperationsRepositoryRemote(provider: provider, slug: path, browserURL: url)
    }
}
