import Darwin
import Foundation

/// Deterministic CLT-safe self-tests invoked via `PortsKiller --run-self-tests`.
/// Exits before `NSApplication.run()` so Hosts without Xcode/XCTest verify core invariants.
@MainActor
enum SelfTests {
    private static var failures: [String] = []

    static func runAllAndExit() -> Never {
        failures = []
        testProcessGraphNestingAndNoDoubleCounting()
        testProcessGraphCycleSafety()
        testProcessGraphAnomaliesAndGrowth()
        testCascadeStopSeparatesProtectedChildren()
        testMenuBarPresentationHasCleanMetrics()
        testProcessScannerClassifiesKnownServices()
        testWorkspaceGitGuardRejectsNonGitFolder()
        testSpendingDecodersAndAggregator()
        testLiveScanProducesConsistentGraph()
        testConnectorConfigurationAndURLGuard()
        testNativeAutomationWireGuard()

        if failures.isEmpty {
            print("[PASS] PortsKiller self-tests: all checks passed")
            exit(0)
        } else {
            for failure in failures {
                print("[FAIL] \(failure)")
            }
            exit(1)
        }
    }

    private static func testConnectorConfigurationAndURLGuard() {
        expect(ConnectorProfile.validatedURL("https://example.test/mcp") != nil, "HTTPS MCP accepted")
        expect(ConnectorProfile.validatedURL("http://127.0.0.1:8787/mcp") != nil, "Loopback MCP accepted")
        expect(ConnectorProfile.validatedURL("http://example.test/mcp") == nil, "Unencrypted remote endpoint rejected")
        expect(ConnectorProfile.validatedURL("https://user:pw@example.test/mcp") == nil, "Embedded credentials rejected")
        expect(ConnectorProfile.validatedCallback("http://127.0.0.1:49152/callback") != nil, "Exact loopback callback accepted")
        expect(ConnectorProfile.validatedCallback("https://example.test/*") == nil, "Wildcard callback rejected")
        let old = Data(#"{"allowed_roots":["/example/workspace"],"command_profile":"workspace","agy_enabled":true}"#.utf8)
        let config = try? JSONDecoder().decode(GeminiBridgeConfiguration.self, from: old)
        expect(config?.oauthRedirectURIs == [], "Old configuration reads without OAuth overrides")
        expect(config?.allowNativeLoopbackCallbacks == false, "Legacy configuration does not enable native callback registration")
        let native = Data(#"{"allowed_roots":["/example/workspace"],"command_profile":"workspace","agy_enabled":true,"allow_native_loopback_callbacks":true}"#.utf8)
        expect((try? JSONDecoder().decode(GeminiBridgeConfiguration.self, from: native))?.allowNativeLoopbackCallbacks == true,
               "Explicit native OAuth switch decodes")
        let malformed = Data(#"{"allowed_roots":["/example/workspace"],"command_profile":"workspace","agy_enabled":true,"allow_native_loopback_callbacks":"true"}"#.utf8)
        expect((try? JSONDecoder().decode(GeminiBridgeConfiguration.self, from: malformed)) == nil,
               "Native OAuth switch rejects non-boolean values")
        expect(GeminiBridgeSnapshot.empty.canRestart == false, "Unknown launchd owner not controllable")
    }

    private static func testNativeAutomationWireGuard() {
        let valid = Data(#"{"version":1,"timeout_ms":5000,"steps":[{"op":"press","selector":{"role":"AXButton","label":"Commit"}}]}"#.utf8)
        expect((try? OWNAutomationPlanWire.decode(valid))?.steps.count == 1, "Native local plan schema")
        let invalid = [
            #"{"version":1,"timeout_ms":5000,"steps":[{"op":"shell","selector":{"id":"x"}}]}"#,
            #"{"version":1,"version":1,"timeout_ms":5000,"steps":[{"op":"press","selector":{"id":"x"}}]}"#,
            #"{"version":1,"timeout_ms":5000,"target":"foreign","steps":[{"op":"press","selector":{"id":"x"}}]}"#
        ]
        for value in invalid {
            expect((try? OWNAutomationPlanWire.decode(Data(value.utf8))) == nil, "Unapproved native plan rejected")
        }
    }

    private static func expect(_ condition: Bool, _ message: String) {
        if !condition { failures.append(message) }
    }

    private static func makeIdentity(pid: Int32, start: UInt64 = 1000) -> ProcessIdentity {
        ProcessIdentity(ownerUID: getuid(), startTimeSeconds: start, startTimeMicroseconds: UInt64(pid))
    }

    private static func testProcessGraphNestingAndNoDoubleCounting() {
        let uid = getuid()
        let ws = "/tmp/demo-app"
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
                command: "node /tmp/demo-app/node_modules/.bin/vite",
                executablePath: "/opt/homebrew/bin/node",
                cwd: ws, workspaceRoot: ws, identity: makeIdentity(pid: 102),
                listeningPorts: [ProcessPort(port: 5173, host: "127.0.0.1", pid: 102, kind: .dev, framework: "Vite", name: "demo-app")],
                isProtectedOverride: nil
            ),
        ]

        let (snapshot, _) = ProcessGraphBuilder.build(entries: entries, observerPID: 9999, observerUID: uid, swapUsage: nil)
        expect(snapshot.roots.count == 1, "Expected 1 root node, got \(snapshot.roots.count)")
        let root = snapshot.roots.first
        expect(root?.pid == 100, "Expected root PID 100")
        expect(root?.rolledMemoryBytes == 1100 * 1_048_576, "Rolled memory must equal exact sum 1100 MB (no double counting)")
        expect(root?.rolledCPU == 17.0, "Rolled CPU must equal 17.0")
        expect(root?.rolledPorts == [5173, 59944, 59945], "Rolled ports must merge descendants")
        expect(root?.descendantCount == 2, "Expected 2 descendants under root")
        expect(snapshot.ancestorChain(of: 102) == [100, 101], "Ancestor chain for PID 102 must be [100, 101]")
        expect(snapshot.portOwners[5173] == 102, "Port 5173 must map to PID 102")
        expect(snapshot.workspaces.count == 1 && snapshot.workspaces[0].ports == [5173], "Workspace link summary must include port 5173")
    }

    private static func testProcessGraphCycleSafety() {
        let uid = getuid()
        let entries = [
            ProcessGraphRawEntry(
                pid: 200, parentPID: 201, processGroupID: 200, ownerUID: uid,
                cpuPercent: 1.0, memoryBytes: 200 * 1_048_576, uptime: "00:10",
                command: "node a.js", executablePath: "/opt/homebrew/bin/node",
                cwd: nil, workspaceRoot: nil, identity: makeIdentity(pid: 200),
                listeningPorts: [], isProtectedOverride: false
            ),
            ProcessGraphRawEntry(
                pid: 201, parentPID: 200, processGroupID: 200, ownerUID: uid,
                cpuPercent: 1.0, memoryBytes: 200 * 1_048_576, uptime: "00:10",
                command: "node b.js", executablePath: "/opt/homebrew/bin/node",
                cwd: nil, workspaceRoot: nil, identity: makeIdentity(pid: 201),
                listeningPorts: [], isProtectedOverride: false
            ),
        ]
        let (snapshot, _) = ProcessGraphBuilder.build(entries: entries, observerPID: 9999, observerUID: uid, swapUsage: nil)
        expect(snapshot.totalTrackedProcesses == 2, "Cycle must terminate cleanly with both nodes tracked")
    }

    private static func testProcessGraphAnomaliesAndGrowth() {
        let uid = getuid()
        let ws = "/tmp/dup-project"
        let id1 = makeIdentity(pid: 301, start: 2000)
        let id2 = makeIdentity(pid: 302, start: 2001)
        let prevKey = ProcessGraphBuilder.MemoryHistoryKey(pid: 301, startSeconds: 2000)
        let entries = [
            ProcessGraphRawEntry(
                pid: 301, parentPID: 1, processGroupID: 301, ownerUID: uid,
                cpuPercent: 4.0, memoryBytes: 1_000 * 1_048_576, uptime: "05:00",
                command: "node /tmp/dup-project/node_modules/.bin/vite",
                executablePath: "/opt/homebrew/bin/node",
                cwd: ws, workspaceRoot: ws, identity: id1,
                listeningPorts: [ProcessPort(port: 5173, host: "127.0.0.1", pid: 301, kind: .dev, framework: "Vite", name: "dup")],
                isProtectedOverride: false
            ),
            ProcessGraphRawEntry(
                pid: 302, parentPID: 1, processGroupID: 302, ownerUID: uid,
                cpuPercent: 1.0, memoryBytes: 220 * 1_048_576, uptime: "02:00",
                command: "node /tmp/dup-project/node_modules/.bin/vite --port 5174",
                executablePath: "/opt/homebrew/bin/node",
                cwd: ws, workspaceRoot: ws, identity: id2,
                listeningPorts: [ProcessPort(port: 5174, host: "127.0.0.1", pid: 302, kind: .dev, framework: "Vite", name: "dup")],
                isProtectedOverride: false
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
        expect(kinds.contains(.highSwapPressure), "Expected highSwapPressure anomaly")
        expect(kinds.contains(.duplicateDevServer), "Expected duplicateDevServer anomaly")
        expect(kinds.contains(.orphanPortListener), "Expected orphanPortListener anomaly")
        expect(kinds.contains(.growingRAM), "Expected growingRAM anomaly")
        expect(snapshot.reclaimCandidates().count == 2, "Expected 2 reclaim candidates")
    }

    private static func testCascadeStopSeparatesProtectedChildren() {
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
        guard let plan = snapshot.cascadePlan(for: 400) else {
            expect(false, "Expected valid cascade plan for PID 400")
            return
        }
        expect(plan.includedProcesses.map(\.pid).sorted() == [400, 401], "Cascade plan must include only stoppable PIDs [400, 401]")
        expect(plan.skippedProtected.map(\.pid) == [402], "Cascade plan must isolate protected PID 402")
        expect(plan.affectedPorts == [3000], "Cascade plan must report freed port 3000")
        expect(plan.estimatedReclaimBytes == 350 * 1_048_576, "Reclaim estimate must exclude protected child")
    }

    private static func testMenuBarPresentationHasCleanMetrics() {
        let resources = SystemResourceUsage(
            cpuPercent: 28.4,
            memoryUsedBytes: 24 * 1_073_741_824,
            memoryTotalBytes: 48 * 1_073_741_824,
            swap: SwapUsage(usedBytes: 2 * 1_073_741_824, totalBytes: 4 * 1_073_741_824)
        )
        let ramPres = MenuBarStatusPresentation(resources: resources, metric: .ram)
        expect(ramPres.metricLabel == "50%", "RAM label must be 50%")
        expect(ramPres.showsSwapIndicator, "Swap active must report true")
        let glyph = MenuBarStatusGlyph.makeTemplateGlyph(size: NSSize(width: 17, height: 17))
        expect(glyph.isTemplate, "Menu bar glyph must be a template image")
    }

    private static func testProcessScannerClassifiesKnownServices() {
        let scanner = ProcessScanner()
        let sample = scanner.classifyForTest(combined: "/Users/example/.codex/bin/codex-hooks-rs", cwd: nil)
        expect(sample == .localService, "codex-hooks-rs must classify as localService, got \(sample)")
        let lsp = scanner.classifyForTest(combined: "/Applications/Antigravity.app/Contents/Resources/bin/language_server", cwd: nil)
        expect(lsp == .localService, "language_server must classify as localService, got \(lsp)")
    }

    private static func testWorkspaceGitGuardRejectsNonGitFolder() {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("PortsKiller-git-guard-\(UUID().uuidString)", isDirectory: true)
        let plainDir = base.appendingPathComponent("scratch", isDirectory: true)
        let repoDir = base.appendingPathComponent("repo", isDirectory: true)
        let nestedDir = repoDir.appendingPathComponent("apps/web", isDirectory: true)
        try? fm.createDirectory(at: plainDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: repoDir.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        expect(!OperationsWorkspaceSource.hasGitRepository(at: plainDir.path), "Plain folder without .git must not route to Git Operations")
        expect(OperationsWorkspaceSource.hasGitRepository(at: repoDir.path), "Git repo root must return true")
        expect(OperationsWorkspaceSource.hasGitRepository(at: nestedDir.path), "Nested folder inside Git repo must return true")
    }

    private static func testSpendingDecodersAndAggregator() {
        let now = Date()
        let anthropicJSON = Data("""
        {"data":[{"starting_at":"2026-12-01T00:00:00Z","ending_at":"2026-12-02T00:00:00Z","results":[{"amount":"14250.50","currency":"USD","description":"Claude Opus"}]}],"has_more":false}
        """.utf8)
        let anthropic = try? OperationsProviderCosts.decodeAnthropic(anthropicJSON, start: now, fetchedAt: now)
        expect(anthropic?.amount == Decimal(string: "142.505"), "Anthropic cents must divide by 100")

        let xaiJSON = Data("""
        {"total":{"val":"-15000"},"changes":[{"changeOrigin":"SPEND","amount":{"val":"-750"},"createdAt":"2026-12-10T10:00:00Z"}]}
        """.utf8)
        let xai = try? OperationsProviderCosts.decodeXAI(xaiJSON, start: now, fetchedAt: now)
        expect(xai?.remainingBalance == Decimal(150), "xAI inverted-sign prepaid cents must decode to +150 USD")

        let vercelJSONL = Data("""
        {"BilledCost":12.5,"EffectiveCost":10.0,"Currency":"USD","ServiceCategory":"Serverless","ChargePeriodStart":"2026-12-02T00:00:00Z"}
        {"BilledCost":5.0,"EffectiveCost":5.0,"Currency":"USD","ServiceCategory":"Bandwidth","ChargePeriodStart":"2026-12-03T00:00:00Z"}
        """.utf8)
        let vercel = try? OperationsProviderCosts.decodeVercel(vercelJSONL, start: now, fetchedAt: now)
        expect(vercel?.amount == Decimal(15), "Vercel JSONL EffectiveCost sum must be 15 USD")
        expect(vercel?.dailyBuckets.count == 2, "Vercel JSONL must populate 2 daily buckets")

        let firecrawlJSON = Data("""
        {"success":true,"data":{"remainingCredits":400,"planCredits":1000}}
        """.utf8)
        let fc = try? OperationsProviderCosts.decodeFirecrawl(firecrawlJSON, fetchedAt: now)
        expect(fc?.quotaUsed == 600 && fc?.quotaLimit == 1000, "Firecrawl credit quota must decode cleanly")

        var reports: [OperationsCostProvider: OperationsProviderCostSnapshot] = [:]
        if let vercel { reports[.vercel] = vercel }
        if let fc { reports[.firecrawl] = fc }
        let subs = [SpendingSubscription(name: "Cursor Pro", category: .devTools, monthlyAmount: 20, currency: "USD")]
        let summary = SpendingAggregator.summarize(providerReports: reports, cloudBilling: nil, focusBilling: nil, subscriptions: subs)
        expect(summary.totalMonthlyUSD == Decimal(35), "Aggregator must sum USD spend + plans without mixing non-USD credits")
    }

    private static func testLiveScanProducesConsistentGraph() {
        let listeners = ProcessScanner().scan(manualProjects: [], mode: .all)
        let resources = SystemResourceMonitor().sample()
        let (snapshot, _) = ProcessGraphScanner().scan(listeners: listeners, swapUsage: resources.swap)
        expect(snapshot.totalTrackedProcesses > 0, "Live graph must track at least one process")
        expect(!snapshot.roots.isEmpty, "Live graph must produce root nodes")
    }
}
