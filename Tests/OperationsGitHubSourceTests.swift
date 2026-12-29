import Foundation
import XCTest
@testable import PortsKiller

final class OperationsGitHubSourceTests: XCTestCase {
    @MainActor
    func testReadsBoundedStatusAndNeverUsesProviderTargetURLs() async throws {
        let remote = try XCTUnwrap(OperationsRepositorySource.browserRemote("git@github.com:Owner/Repo.git"))
        let snapshot = try await OperationsGitHubSource.read(for: remote) { path, projection in
            XCTAssertFalse(projection.contains("log_url"))
            XCTAssertFalse(projection.contains("html_url"))
            switch path {
            case "repos/Owner/Repo/actions/runs?per_page=6":
                return Data(#"[{"id":91,"name":"Build","head_branch":"main","status":"completed","conclusion":"failure","updated_at":"2025-11-01T03:00:00Z","html_url":"https://untrusted.example/secret"}]"#.utf8)
            case "repos/Owner/Repo/deployments?per_page=4":
                return Data(#"[{"id":90,"environment":"prod","ref":"main","updated_at":"2025-11-01T01:00:00Z"},{"id":89,"environment":"prod","ref":"main","updated_at":"2025-10-31T01:00:00Z"},{"id":88,"environment":"staging","ref":"staging","updated_at":"2025-10-31T01:00:00Z"}]"#.utf8)
            case "repos/Owner/Repo/deployments/90/statuses?per_page=1":
                return Data(#"[{"state":"in_progress","updated_at":"2025-11-01T02:00:00Z","target_url":"https://untrusted.example/sensitive"}]"#.utf8)
            case "repos/Owner/Repo/deployments/88/statuses?per_page=1":
                return Data("[]".utf8)
            default:
                XCTFail("Unexpected endpoint")
                throw OperationsGitHubError.requestFailed
            }
        }
        XCTAssertEqual(snapshot.workflowRuns.first?.conclusion, "failure")
        XCTAssertEqual(snapshot.workflowRuns.first?.browserURL.absoluteString, "https://github.com/Owner/Repo/actions/runs/91")
        XCTAssertEqual(snapshot.deployments.count, 2)
        XCTAssertEqual(snapshot.deployments.first?.state, "in_progress")
        XCTAssertEqual(snapshot.deployments.first?.browserURL.absoluteString, "https://github.com/Owner/Repo/deployments")
        XCTAssertNil(snapshot.deployments.last?.state)
        XCTAssertTrue(snapshot.deploymentDataAvailable)
    }

    @MainActor
    func testDeploymentUnavailableDoesNotEraseUsableWorkflowResults() async throws {
        let remote = try XCTUnwrap(OperationsRepositorySource.browserRemote("https://github.com/owner/repo"))
        let snapshot = try await OperationsGitHubSource.read(for: remote) { path, _ in
            if path.hasSuffix("/actions/runs?per_page=6") {
                return Data(#"[{"id":99,"name":"CI","head_branch":null,"status":"queued","conclusion":null,"updated_at":"2025-11-01T03:00:00Z"}]"#.utf8)
            }
            throw OperationsGitHubError.requestFailed
        }
        XCTAssertEqual(snapshot.workflowRuns.first?.state, "queued")
        XCTAssertNil(snapshot.workflowRuns.first?.conclusion)
        XCTAssertEqual(snapshot.deployments.count, 0)
        XCTAssertFalse(snapshot.deploymentDataAvailable)
    }

    @MainActor
    func testRejectsNonGitHubAndForgedRemotesBeforeMakingRequest() async throws {
        let gitlab = try XCTUnwrap(OperationsRepositorySource.browserRemote("https://gitlab.com/owner/repo"))
        let forged = OperationsRepositoryRemote(provider: .github, slug: "owner/repo",
            browserURL: try XCTUnwrap(URL(string: "https://untrusted.example/owner/repo")))
        for remote in [gitlab, forged] {
            do {
                _ = try await OperationsGitHubSource.read(for: remote) { _, _ in
                    XCTFail("Invalid origin caused a request")
                    return Data()
                }
                XCTFail("Invalid origin was accepted")
            } catch OperationsGitHubError.unsupportedRemote {}
        }
    }
}
