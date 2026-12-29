import Foundation

struct OperationsGitHubSnapshot: Equatable, Sendable {
    let workflowRuns: [OperationsGitHubRun]
    let deployments: [OperationsGitHubDeployment]
    /// False when deployment data could not be loaded completely, not proof of no deployments.
    let deploymentDataAvailable: Bool
}

struct OperationsGitHubRun: Equatable, Identifiable, Sendable {
    let id: Int64
    let workflow: String
    let ref: String?
    let state: String
    let conclusion: String?
    let updatedAt: Date
    let browserURL: URL
}

struct OperationsGitHubDeployment: Equatable, Identifiable, Sendable {
    let id: Int64
    let environment: String
    let ref: String
    /// Nil if GitHub has not recorded a status or the status could not be read.
    let state: String?
    let updatedAt: Date
    let browserURL: URL
}

enum OperationsGitHubError: LocalizedError {
    case unsupportedRemote, cliMissing, notSignedIn, requestFailed, invalidResponse

    var errorDescription: String? {
        switch self {
        case .unsupportedRemote: "Choose a repository with a GitHub origin."
        case .cliMissing: "GitHub CLI is not installed in a recognized location."
        case .notSignedIn: "Sign in to GitHub CLI with gh auth login."
        case .requestFailed: "GitHub did not return this repository’s status. Check access or try again."
        case .invalidResponse: "GitHub returned an unreadable status response."
        }
    }
}

enum OperationsGitHubSource {
    typealias Request = @Sendable (_ relativePath: String, _ projection: String) throws -> Data

    static func read(for remote: OperationsRepositoryRemote) async throws -> OperationsGitHubSnapshot {
        try await read(for: remote, request: ghGET)
    }

    // Test seam: fixtures exercise the request plan and response decoding without the network.
    static func read(for remote: OperationsRepositoryRemote, request: @escaping Request) async throws -> OperationsGitHubSnapshot {
        guard remote.provider == .github,
              let safe = OperationsRepositorySource.browserRemote("https://github.com/" + remote.slug),
              safe.slug == remote.slug, safe.browserURL == remote.browserURL else {
            throw OperationsGitHubError.unsupportedRemote
        }
        return try await Task.detached(priority: .utility) {
            let repository = "repos/" + safe.slug
            let runs: [RunResponse] = try decode(request(repository + "/actions/runs?per_page=6",
                ".workflow_runs | map({id,name,head_branch,status,conclusion,updated_at})"))
            let workflowRuns = try runs.map { run in
                guard run.id > 0, let link = URL(string: safe.browserURL.absoluteString + "/actions/runs/\(run.id)") else {
                    throw OperationsGitHubError.invalidResponse
                }
                return OperationsGitHubRun(id: run.id, workflow: shortText(run.name ?? "Workflow"),
                    ref: run.head_branch.map(shortText), state: shortText(run.status),
                    conclusion: run.conclusion.map(shortText), updatedAt: run.updated_at, browserURL: link)
            }

            // Deployments are a best-effort separate permission and are never inferred from CI outcomes.
            let deploymentLink = safe.browserURL.appendingPathComponent("deployments")
            var complete = true
            var deployments: [OperationsGitHubDeployment] = []
            do {
                let records: [DeploymentResponse] = try decode(request(repository + "/deployments?per_page=4",
                    "map({id,environment,ref,updated_at})"))
                var environments = Set<String>()
                for record in records where record.id > 0 {
                    guard environments.insert(record.environment).inserted else { continue }
                    let status: DeploymentStatusResponse?
                    do {
                        let results: [DeploymentStatusResponse] = try decode(request(
                            repository + "/deployments/\(record.id)/statuses?per_page=1", "map({state,updated_at})"))
                        status = results.first
                    } catch {
                        complete = false
                        status = nil
                    }
                    deployments.append(OperationsGitHubDeployment(id: record.id,
                        environment: shortText(record.environment), ref: shortText(record.ref),
                        state: status.map { shortText($0.state) }, updatedAt: status?.updated_at ?? record.updated_at,
                        browserURL: deploymentLink))
                    if deployments.count == 2 { break }
                }
            } catch {
                complete = false
            }
            return OperationsGitHubSnapshot(workflowRuns: workflowRuns, deployments: deployments, deploymentDataAvailable: complete)
        }.value
    }

    private struct RunResponse: Decodable {
        let id: Int64
        let name: String?
        let head_branch: String?
        let status: String
        let conclusion: String?
        let updated_at: Date
    }

    private struct DeploymentResponse: Decodable {
        let id: Int64
        let environment: String
        let ref: String
        let updated_at: Date
    }

    private struct DeploymentStatusResponse: Decodable {
        let state: String
        let updated_at: Date
    }

    private static func shortText(_ text: String) -> String {
        let scalars = text.unicodeScalars.prefix(160).filter {
            switch $0.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: false
            default: true
            }
        }
        return String(String.UnicodeScalarView(scalars))
    }

    private static func decode<T: Decodable>(_ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { return try decoder.decode(T.self, from: data) }
        catch { throw OperationsGitHubError.invalidResponse }
    }

    private static func ghGET(_ relativePath: String, _ projection: String) throws -> Data {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            "/opt/homebrew/bin/gh", "/usr/local/bin/gh",
            home.appendingPathComponent(".local/bin/gh").path, "/opt/local/bin/gh"
        ]
        guard let cli = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw OperationsGitHubError.cliMissing
        }
        let command = Process()
        command.executableURL = URL(fileURLWithPath: cli)
        command.currentDirectoryURL = home
        command.arguments = ["api", "--hostname", "github.com", "--method", "GET",
                             "-H", "Accept: application/vnd.github+json", "--jq", projection, relativePath]
        // Use the user's gh login/Keychain; do not extract or propagate API tokens or debug flags.
        command.environment = [
            "HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1",
            "NO_COLOR": "1"
        ]
        command.standardInput = FileHandle.nullDevice
        command.standardError = FileHandle.nullDevice
        let stdout = Pipe()
        command.standardOutput = stdout
        do { try command.run() } catch { throw OperationsGitHubError.cliMissing }
        let deadline = DispatchWorkItem {
            if command.isRunning { command.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10, execute: deadline)
        defer { deadline.cancel() }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        command.waitUntilExit()
        if command.terminationStatus == 4 { throw OperationsGitHubError.notSignedIn }
        guard command.terminationStatus == 0 else { throw OperationsGitHubError.requestFailed }
        return data
    }
}
