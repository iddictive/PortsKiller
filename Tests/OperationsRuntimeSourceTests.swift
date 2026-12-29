import Darwin
import Foundation
import XCTest
@testable import PortsKiller

final class OperationsRuntimeSourceTests: XCTestCase {
    func testRepositoryAttributionAndProtectionFromExistingObservations() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = temp.appendingPathComponent("workspace", isDirectory: true)
        let child = root.appendingPathComponent("apps/studio", isDirectory: true)
        let nested = root.appendingPathComponent("submodule", isDirectory: true)
        let alias = temp.appendingPathComponent("shortcut", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("gitdir: ../worktree".utf8).write(to: nested.appendingPathComponent(".git"))
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: child)

        let identity = ProcessIdentity(ownerUID: getuid(), startTimeSeconds: 1, startTimeMicroseconds: 2)
        func listener(_ pid: Int32, _ port: Int, at folder: String, parent: Int32 = 90,
                      kind: ProcessKind = .dev, observed: ProcessIdentity? = nil) -> DevProcess {
            .init(name: "Dev server", pid: pid, parentPID: parent, port: port, host: "127.0.0.1",
                  executable: "/usr/local/bin/node", command: "will-not-be-copied",
                  cwd: folder, framework: "Vite", kind: kind, resources: .empty,
                  projectID: nil, inferredRestartCommand: nil, identity: observed)
        }
        let agent = AgentActivity(id: "agent-one", title: "Local task", detail: "do not export",
                                  pid: 100, kind: .work, identity: identity, memberPIDs: [101],
                                  provider: .codex, projectFolder: child.path)
        let eligible = listener(102, 3000, at: alias.path, observed: identity)
        let model = OperationsRuntimeSource.snapshot(root: root, listeners: [
            eligible, eligible,
            listener(103, 4187, at: child.path, parent: 101, observed: identity),
            listener(104, 5432, at: child.path, kind: .system, observed: identity),
            listener(getpid(), 5670, at: child.path, observed: identity),
            listener(105, 5671, at: child.path),
            listener(106, 9000, at: root.path + "-sibling", observed: identity),
            listener(107, 9001, at: nested.path, observed: identity)
        ], agents: [agent])
        XCTAssertEqual(model.listeners.map(\.port), [3000, 4187, 5432, 5670, 5671])
        XCTAssertEqual(model.listeners.filter(\.canStop).map(\.id), [eligible.id])
        XCTAssertEqual(model.agents.map(\.pid), [100])
        XCTAssertEqual(model.listeners.first?.identity, identity)
    }
}
