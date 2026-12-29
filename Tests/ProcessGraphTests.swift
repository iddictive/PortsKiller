import Darwin
import Foundation
import XCTest
@testable import PortsKiller

final class ProcessGraphTests: XCTestCase {
    private func makeIdentity(pid: Int32, start: UInt64 = 1000) -> ProcessIdentity {
        ProcessIdentity(ownerUID: getuid(), startTimeSeconds: start, startTimeMicroseconds: UInt64(pid))
    }

    func testNestingRollsUpUniqueMemoryAndPorts() throws {
        let uid = getuid()
        let ws = "/tmp/sample-workspace"
        let entries = [
            ProcessGraphRawEntry(
                pid: 100, parentPID: 1, processGroupID: 100, ownerUID: uid,
                cpuPercent: 5.0, memoryBytes: 300 * 1_048_576, uptime: "01:00",
                command: "/Applications/Antigravity.app/Contents/MacOS/Antigravity",
                executablePath: "/Applications/Antigravity.app/Contents/MacOS/Antigravity",
                cwd: nil, workspaceRoot: nil, identity: makeIdentity(pid: 100),
                listeningPorts: [ProcessPort(port: 59944, host: "127.0.0.1", pid: 100, kind: .desktopApp, framework: "Antigravity", name: "Antigravity")],
                isProtectedOverride: nil
            ),
            ProcessGraphRawEntry(
                pid: 101, parentPID: 100, processGroupID: 100, ownerUID: uid,
                cpuPercent: 10.0, memoryBytes: 600 * 1_048_576, uptime: "01:00",
                command: "/Applications/Antigravity.app/Contents/Resources/bin/language_server",
                executablePath: "/Applications/Antigravity.app/Contents/Resources/bin/language_server",
                cwd: nil, workspaceRoot: nil, identity: makeIdentity(pid: 101),
                listeningPorts: [ProcessPort(port: 59945, host: "127.0.0.1", pid: 101, kind: .localService, framework: "LSP", name: "language_server")],
                isProtectedOverride: nil
            ),
            ProcessGraphRawEntry(
                pid: 102, parentPID: 101, processGroupID: 102, ownerUID: uid,
                cpuPercent: 2.0, memoryBytes: 200 * 1_048_576, uptime: "00:30",
                command: "node /tmp/sample-workspace/node_modules/.bin/vite",
                executablePath: "/opt/homebrew/bin/node",
                cwd: ws, workspaceRoot: ws, identity: makeIdentity(pid: 102),
                listeningPorts: [ProcessPort(port: 5173, host: "127.0.0.1", pid: 102, kind: .dev, framework: "Vite", name: "sample-workspace")],
                isProtectedOverride: nil
            ),
        ]

        let (snapshot, _) = ProcessGraphBuilder.build(entries: entries, observerPID: 9999, observerUID: uid, swapUsage: nil)
        XCTAssertEqual(snapshot.roots.count, 1)
        let root = try XCTUnwrap(snapshot.roots.first)
        XCTAssertEqual(root.rolledMemoryBytes, 1_100 * 1_048_576)
        XCTAssertEqual(root.rolledCPU, 17.0, accuracy: 0.001)
        XCTAssertEqual(root.rolledPorts, [5173, 59944, 59945])
        XCTAssertEqual(snapshot.ancestorChain(of: 102), [100, 101])
        XCTAssertEqual(snapshot.portOwners[5173], 102)
        XCTAssertEqual(snapshot.workspaces.first?.ports, [5173])
    }

    func testCycleSafetyAndAnomalies() {
        let uid = getuid()
        let ws = "/tmp/dup-workspace"
        let prevKey = ProcessGraphBuilder.MemoryHistoryKey(pid: 301, startSeconds: 2000)
        let entries = [
            ProcessGraphRawEntry(
                pid: 301, parentPID: 1, processGroupID: 301, ownerUID: uid,
                cpuPercent: 4.0, memoryBytes: 1_000 * 1_048_576, uptime: "05:00",
                command: "node /tmp/dup-workspace/node_modules/.bin/vite",
                executablePath: "/opt/homebrew/bin/node",
                cwd: ws, workspaceRoot: ws, identity: makeIdentity(pid: 301, start: 2000),
                listeningPorts: [ProcessPort(port: 5173, host: "127.0.0.1", pid: 301, kind: .dev, framework: "Vite", name: "dup")],
                isProtectedOverride: false
            ),
            ProcessGraphRawEntry(
                pid: 302, parentPID: 1, processGroupID: 302, ownerUID: uid,
                cpuPercent: 1.0, memoryBytes: 220 * 1_048_576, uptime: "02:00",
                command: "node /tmp/dup-workspace/node_modules/.bin/vite --port 5174",
                executablePath: "/opt/homebrew/bin/node",
                cwd: ws, workspaceRoot: ws, identity: makeIdentity(pid: 302, start: 2001),
                listeningPorts: [ProcessPort(port: 5174, host: "127.0.0.1", pid: 302, kind: .dev, framework: "Vite", name: "dup")],
                isProtectedOverride: false
            ),
            ProcessGraphRawEntry(
                pid: 200, parentPID: 201, processGroupID: 200, ownerUID: uid,
                cpuPercent: 1.0, memoryBytes: 200 * 1_048_576, uptime: "00:10",
                command: "node a.js", executablePath: "/opt/homebrew/bin/node",
                cwd: nil, workspaceRoot: nil, identity: makeIdentity(pid: 200, start: 2002),
                listeningPorts: [], isProtectedOverride: false
            ),
            ProcessGraphRawEntry(
                pid: 201, parentPID: 200, processGroupID: 200, ownerUID: uid,
                cpuPercent: 1.0, memoryBytes: 200 * 1_048_576, uptime: "00:10",
                command: "node b.js", executablePath: "/opt/homebrew/bin/node",
                cwd: nil, workspaceRoot: nil, identity: makeIdentity(pid: 201, start: 2003),
                listeningPorts: [], isProtectedOverride: false
            ),
        ]
        let swap = SwapUsage(usedBytes: 3 * 1_073_741_824, totalBytes: 4 * 1_073_741_824)
        let (snapshot, _) = ProcessGraphBuilder.build(
            entries: entries,
            observerPID: 9999,
            observerUID: uid,
            swapUsage: swap,
            previousMemory: [prevKey: 500 * 1_048_576]
        )
        let kinds = Set(snapshot.anomalies.map(\.kind))
        XCTAssertTrue(kinds.contains(.highSwapPressure))
        XCTAssertTrue(kinds.contains(.duplicateDevServer))
        XCTAssertTrue(kinds.contains(.orphanPortListener))
        XCTAssertTrue(kinds.contains(.growingRAM))
        XCTAssertEqual(snapshot.totalTrackedProcesses, 4)
    }

    func testCascadeStopIsolatesProtectedChildren() throws {
        let uid = getuid()
        let entries = [
            ProcessGraphRawEntry(
                pid: 400, parentPID: 1, processGroupID: 400, ownerUID: uid,
                cpuPercent: 1.0, memoryBytes: 200 * 1_048_576, uptime: "01:00",
                command: "node dev.js", executablePath: "/opt/homebrew/bin/node",
                cwd: "/tmp/proj", workspaceRoot: "/tmp/proj", identity: makeIdentity(pid: 400),
                listeningPorts: [ProcessPort(port: 3000, host: "127.0.0.1", pid: 400, kind: .dev, framework: "Node", name: "proj")],
                isProtectedOverride: false
            ),
            ProcessGraphRawEntry(
                pid: 401, parentPID: 400, processGroupID: 400, ownerUID: uid,
                cpuPercent: 0.5, memoryBytes: 150 * 1_048_576, uptime: "01:00",
                command: "node worker.js", executablePath: "/opt/homebrew/bin/node",
                cwd: "/tmp/proj", workspaceRoot: "/tmp/proj", identity: makeIdentity(pid: 401),
                listeningPorts: [], isProtectedOverride: false
            ),
            ProcessGraphRawEntry(
                pid: 402, parentPID: 400, processGroupID: 400, ownerUID: uid,
                cpuPercent: 0.1, memoryBytes: 50 * 1_048_576, uptime: "01:00",
                command: "/Applications/ChatGPT.app/Contents/Resources/codex",
                executablePath: "/Applications/ChatGPT.app/Contents/Resources/codex",
                cwd: nil, workspaceRoot: nil, identity: makeIdentity(pid: 402),
                listeningPorts: [], isProtectedOverride: true
            ),
        ]
        let (snapshot, _) = ProcessGraphBuilder.build(entries: entries, observerPID: 9999, observerUID: uid, swapUsage: nil)
        let plan = try XCTUnwrap(snapshot.cascadePlan(for: 400))
        XCTAssertEqual(plan.includedProcesses.map(\.pid).sorted(), [400, 401])
        XCTAssertEqual(plan.skippedProtected.map(\.pid), [402])
        XCTAssertEqual(plan.affectedPorts, [3000])
        XCTAssertEqual(plan.estimatedReclaimBytes, 350 * 1_048_576)
    }

    func testScannerClassifiesKnownServices() {
        let scanner = ProcessScanner()
        XCTAssertEqual(scanner.classifyForTest(combined: "/Users/example/.codex/bin/codex-hooks-rs", cwd: nil), .localService)
        XCTAssertEqual(scanner.classifyForTest(combined: "/Applications/Antigravity.app/Contents/Resources/bin/language_server", cwd: nil), .localService)
    }

    func testWorkspaceGitGuardRejectsNonGitFolder() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("PortsKiller-git-guard-\(UUID().uuidString)", isDirectory: true)
        let plainDir = base.appendingPathComponent("scratch", isDirectory: true)
        let repoDir = base.appendingPathComponent("repo", isDirectory: true)
        let nestedDir = repoDir.appendingPathComponent("apps/web", isDirectory: true)
        try fm.createDirectory(at: plainDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: repoDir.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        XCTAssertFalse(OperationsWorkspaceSource.hasGitRepository(at: plainDir.path))
        XCTAssertTrue(OperationsWorkspaceSource.hasGitRepository(at: repoDir.path))
        XCTAssertTrue(OperationsWorkspaceSource.hasGitRepository(at: nestedDir.path))
    }
}
