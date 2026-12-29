import Foundation
import XCTest
@testable import PortsKiller

final class OperationsWorkspaceSourceTests: XCTestCase {
    @MainActor
    func testTracksStagingNestedFolderUntrackedAndLocalDivergence() async throws {
        let root = try repository()
        defer { try? FileManager.default.removeItem(at: root) }

        try write("base", file: "tracked", at: root)
        try git(["add", "tracked"], at: root)
        try git(["commit", "-m", "base"], at: root)
        try git(["branch", "upstream"], at: root)
        try git(["branch", "--set-upstream-to=upstream"], at: root)
        try git(["switch", "upstream"], at: root)
        try git(["commit", "--allow-empty", "-m", "upstream-only"], at: root)
        try git(["switch", "main"], at: root)
        try git(["commit", "--allow-empty", "-m", "local-only"], at: root)

        try write("staged", file: "tracked", at: root)
        try git(["add", "tracked"], at: root)
        try write("unstaged", file: "tracked", at: root)
        let nested = root.appendingPathComponent("inner", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try write("untracked", file: "line\nbreak", at: nested)
        try write("untracked", file: "two", at: nested)

        let snapshot = try await OperationsWorkspaceSource.read(at: nested)
        XCTAssertEqual(snapshot.root.resolvingSymlinksInPath(), root.resolvingSymlinksInPath())
        XCTAssertEqual(snapshot.branch, "main")
        XCTAssertEqual(snapshot.upstream, "upstream")
        XCTAssertEqual(snapshot.ahead, 1)
        XCTAssertEqual(snapshot.behind, 1)
        XCTAssertEqual(snapshot.staged, 1)
        XCTAssertEqual(snapshot.unstaged, 1)
        XCTAssertEqual(snapshot.untracked, 2)
        XCTAssertEqual(snapshot.dirty, 3, "A file with staged and unstaged edits is one dirty path")
    }

    @MainActor
    func testUnbornAndDetachedWithoutUpstream() async throws {
        let root = try repository()
        defer { try? FileManager.default.removeItem(at: root) }

        let unborn = try await OperationsWorkspaceSource.read(at: root)
        XCTAssertEqual(unborn.branch, "main")
        XCTAssertNil(unborn.upstream)
        XCTAssertNil(unborn.ahead)
        XCTAssertNil(unborn.behind)

        try git(["commit", "--allow-empty", "-m", "base"], at: root)
        try git(["switch", "--detach"], at: root)
        let detached = try await OperationsWorkspaceSource.read(at: root)
        XCTAssertNil(detached.branch)
        XCTAssertNil(detached.upstream)
        XCTAssertEqual(detached.dirty, 0)
    }

    @MainActor
    func testDoesNotRunRepositoryFiltersOrFsmonitor() async throws {
        let root = try repository()
        defer { try? FileManager.default.removeItem(at: root) }

        try write("*.txt filter=marker", file: ".gitattributes", at: root)
        try write("base", file: "tracked.txt", at: root)
        try git(["add", "."], at: root)
        try git(["commit", "-m", "base"], at: root)
        try write("changed content", file: "tracked.txt", at: root)
        try git(["config", "core.fsmonitor", "./unexpected-fsmonitor"], at: root)
        try git(["config", "filter.marker.clean", "touch unexpectedly-ran; cat"], at: root)
        try git(["config", "filter.marker.required", "true"], at: root)
        try write("#!/bin/sh\ntouch unexpectedly-ran\n", file: "unexpected-fsmonitor", at: root)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.appendingPathComponent("unexpected-fsmonitor").path)

        let snapshot = try await OperationsWorkspaceSource.read(at: root)
        XCTAssertEqual(snapshot.unstaged, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("unexpectedly-ran").path))
    }

    private func repository() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try git(["init", "-b", "main"], at: url)
        return url
    }

    private func write(_ contents: String, file: String, at root: URL) throws {
        try contents.write(to: root.appendingPathComponent(file), atomically: true, encoding: .utf8)
    }

    private func git(_ arguments: [String], at root: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = root
        process.arguments = ["-c", "core.fsmonitor=false", "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false"] + arguments
        process.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null"]
        process.standardOutput = FileHandle.nullDevice
        let stderr = Pipe()
        process.standardError = stderr
        try process.run()
        let output = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "Git fixture: " + String(decoding: output, as: UTF8.self), code: Int(process.terminationStatus))
        }
    }
}
