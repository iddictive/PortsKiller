import Foundation
import XCTest
@testable import PortsKiller

final class OperationsRepositorySourceTests: XCTestCase {
    @MainActor
    func testHistoryUsesLocalHeadAndBoundsOutput() async throws {
        let root = try repository()
        defer { try? FileManager.default.removeItem(at: root) }

        for i in 0..<10 {
            try git(["commit", "--allow-empty", "-m", "Revision \(i)"], at: root)
        }
        let subject = "Latest \u{202e}" + String(repeating: "x", count: 180)
        try git(["commit", "--allow-empty", "-m", subject, "-m", "Hidden body"], at: root)
        try git(["switch", "--detach"], at: root)
        try git(["config", "remote.origin.url", "https://user:never-display-this@github.com/owner/repo.git"], at: root)

        let snapshot = try await OperationsRepositorySource.read(at: root)
        XCTAssertEqual(snapshot.recentCommits.count, 8)
        XCTAssertTrue(snapshot.recentCommits[0].subject.hasPrefix("Latest "))
        XCTAssertFalse(snapshot.recentCommits[0].subject.contains("\u{202e}"))
        XCTAssertLessThanOrEqual(snapshot.recentCommits[0].subject.count, 120)
        XCTAssertEqual(snapshot.recentCommits[1].subject, "Revision 9")
        XCTAssertEqual(snapshot.recentCommits.last?.subject, "Revision 3")
        XCTAssertEqual(snapshot.recentCommits[0].shortID.count, 8)
        XCTAssertEqual(snapshot.remote?.browserURL.absoluteString, "https://github.com/owner/repo")
    }

    @MainActor
    func testUnbornRepoHasNoHistoryAndNonWebOriginHasNoLink() async throws {
        let root = try repository()
        defer { try? FileManager.default.removeItem(at: root) }
        try git(["config", "remote.origin.url", "/path/to/local/repo.git"], at: root)

        let snapshot = try await OperationsRepositorySource.read(at: root)
        XCTAssertTrue(snapshot.recentCommits.isEmpty)
        XCTAssertNil(snapshot.remote)
    }

    func testOnlyKnownCanonicalRepoURLsAreOffered() {
        XCTAssertEqual(OperationsRepositorySource.browserRemote("git@github.com:org/repo.git")?.slug, "org/repo")
        XCTAssertEqual(OperationsRepositorySource.browserRemote("ssh://git@gitlab.com/org/team/repo.git")?.provider, .gitlab)
        XCTAssertEqual(OperationsRepositorySource.browserRemote("https://bitbucket.org/org/repo.git")?.provider, .bitbucket)
        for value in [
            "git@github.com.evil.invalid:org/repo.git", "git@github.com:org/../secret",
            "https://github.com@evil.invalid/org/repo", "https://github.com/org/%2frepo",
            "ssh://git@github.com:2222/org/repo.git", "https://github.com/org/repo?token=secret",
            "ext::shell command", "https://github.com/org/repo/extra",
            "https://github.com/org//repo", "https://github.com//org/repo"
        ] {
            XCTAssertNil(OperationsRepositorySource.browserRemote(value), value)
        }
    }

    private func repository() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try git(["init", "-b", "main"], at: url)
        return url
    }

    private func git(_ arguments: [String], at root: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = root
        process.arguments = ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false"] + arguments
        process.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null"]
        process.standardError = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "Git fixture", code: Int(process.terminationStatus))
        }
    }
}
