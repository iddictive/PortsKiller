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
        testDesignSystemIntrinsicLayoutAndTokens()
        testAutoWakeQueueAndGuards()
        testMetaHarnessWorktreeAndProviderRuntime()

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

    private static func testDesignSystemIntrinsicLayoutAndTokens() {
        expect(DSIntrinsicMath.autoFitColumns(availableWidth: 680, minItemWidth: 200, spacing: 10, itemCount: 5, maxColumns: 4) == 3,
               "autoFitColumns must fit 3 columns at 680pt")
        expect(DSIntrinsicMath.autoFitColumns(availableWidth: 180, minItemWidth: 200, spacing: 10, itemCount: 5, maxColumns: 4) == 1,
               "autoFitColumns must clamp to 1 column at narrow width")
        expect(DSIntrinsicMath.autoFitColumns(availableWidth: 0, minItemWidth: 200, spacing: 10, itemCount: 5, maxColumns: 4) == 1,
               "autoFitColumns must guard zero width")
        expect(DSIntrinsicMath.splitFitsHorizontally(availableWidth: 640, primaryMinWidth: 300, secondaryMinWidth: 300, spacing: 12) == true,
               "splitFitsHorizontally must allow horizontal split when widths fit")
        expect(DSIntrinsicMath.splitFitsHorizontally(availableWidth: 500, primaryMinWidth: 300, secondaryMinWidth: 300, spacing: 12) == false,
               "splitFitsHorizontally must stack vertically when widths overflow")
        expect(DSIntrinsicMath.clampedRatio(-0.5) == 0 && DSIntrinsicMath.clampedRatio(1.5) == 1 && DSIntrinsicMath.clampedRatio(.nan) == 0,
               "clampedRatio must clamp negative, overflow, and NaN")
        expect(DSTokens.Space.xxs < DSTokens.Space.xs && DSTokens.Space.xs < DSTokens.Space.sm
               && DSTokens.Space.sm < DSTokens.Space.md && DSTokens.Space.md < DSTokens.Space.lg
               && DSTokens.Space.lg < DSTokens.Space.xl && DSTokens.Space.xl < DSTokens.Space.xxl,
               "DSTokens.Space scale must be strictly monotonic")
        expect(DSTokens.Radius.xs < DSTokens.Radius.sm && DSTokens.Radius.sm < DSTokens.Radius.md
               && DSTokens.Radius.md < DSTokens.Radius.well && DSTokens.Radius.well < DSTokens.Radius.lg
               && DSTokens.Radius.lg < DSTokens.Radius.group,
               "DSTokens.Radius scale must be strictly monotonic")
    }

    private static func testAutoWakeQueueAndGuards() {
        let actor = String(repeating: "a", count: 24), other = String(repeating: "b", count: 24)
        func task(_ id: String, _ status: String, _ assigned: String?, _ handoff: String? = nil) -> OWNTaskBoardDocument.TaskRecord? {
            let value: [String: Any] = ["id": String(repeating: id, count: 32), "revision": 1, "title": "Fixture", "detail": "", "status": status,
                "created_at": 100, "updated_at": 100, "created_by": "owner", "assigned_to": assigned as Any? ?? NSNull(),
                "claimed_by": NSNull(), "lease_until": NSNull(), "handoff_note": handoff as Any? ?? NSNull(),
                "completed_by": NSNull(), "completed_at": NSNull(), "comments": []]
            guard let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
            return try? JSONDecoder().decode(OWNTaskBoardDocument.TaskRecord.self, from: data)
        }
        let records = [task("1", "todo", other), task("2", "blocked", nil), task("3", "todo", nil, "Review needed"), task("4", "todo", nil), task("5", "todo", actor)].compactMap { $0 }
        expect(records.count == 5, "Auto-wake fixture decoded")
        expect(records[2].awaitsReview && !records[3].awaitsReview, "Handoff appears in review rather than available")
        expect(OWNWakeSupervisor.fastPolicy(for: .gemini).maxAttemptsPerHour == 12 && OWNWakeSupervisor.fastPolicy(for: .dot).maxAttemptsPerHour == 2, "Fast wake respects Dot event limit")
        expect(OWNWakeSupervisor.nextTask(tasks: records, actor: actor)?.id == String(repeating: "5", count: 32), "Auto-wake prioritizes existing assignment")
        expect(OWNWakeSupervisor.nextTask(tasks: Array(records.dropLast()), actor: actor)?.id == String(repeating: "4", count: 32), "Auto-wake skips other agents, blocks and handoffs")
        let observation = OWNAgentTaskObservation(taskID: String(repeating: "4", count: 32), revision: 1, assignedActorID: actor, claimedActorID: nil, state: .queued, observedAt: 1000, lastProgressAt: 1000, verifiedObservation: true)
        let target = OWNAgentWakeTarget(actorID: actor, targetID: "fixture", provider: .geminiAgent, capability: .geminiEmailNewTask(samePersonalGmailVerified: true))
        var record: OWNAgentWatchdogRecord?
        let disabled = OWNAgentWakeGates(ownerOptIn: false, verifiedTarget: true, sessionLocked: false, userActive: false, quota: .unknown, policyAllows: true, permitsUnknownEmailQuota: true, wakeQueuedImmediately: true)
        expect(OWNAgentWatchdog.evaluate(observation: observation, target: target, gates: disabled, now: 1000, record: &record) == .hold(.ownerOptInRequired), "Wake does not bypass owner consent")
        let enabled = OWNAgentWakeGates(ownerOptIn: true, verifiedTarget: true, sessionLocked: false, userActive: false, quota: .unknown, policyAllows: true, permitsUnknownEmailQuota: true, wakeQueuedImmediately: true)
        if case .dispatch(let intent) = OWNAgentWatchdog.evaluate(observation: observation, target: target, gates: enabled, now: 1000, record: &record) {
            expect(OWNAgentWatchdog.beginDispatch(intentID: intent.id, observation: observation, target: target, gates: enabled, now: 1000, record: &record), "Auto-wake prepares one dispatch")
            expect(OWNAgentWatchdog.recordOutcome(intentID: intent.id, outcome: .submitted, now: 1001, record: &record), "Wake send receipt recorded without claiming execution")
            expect(OWNAgentWatchdog.evaluate(observation: observation, target: target, gates: enabled, now: 1001, record: &record) == .hold(.awaitingAcknowledgement), "No duplicate wake while awaiting claim")
        } else { expect(false, "Eligible queued task should wake") }
    }

    private static func testMetaHarnessWorktreeAndProviderRuntime() {
        // 1. Provider JSONL stream parsing (Codex & Antigravity)
        let codexLine = #"{"type":"thread.started","thread_id":"thr_998877"}"#
        let codexParsed = OWNProviderRuntime.parseStreamLine(codexLine, provider: .codex)
        expect(codexParsed?.externalSessionID == "thr_998877", "Codex thread_id parsed from JSONL")

        let codexMsg = #"{"type":"item.completed","item":{"type":"agent_message","text":"Built Kanban drag and drop"}}"#
        let codexMsgParsed = OWNProviderRuntime.parseStreamLine(codexMsg, provider: .codex)
        expect(codexMsgParsed?.latestStep == "Built Kanban drag and drop" && codexMsgParsed?.isFinal == true, "Codex agent message parsed")

        let agyLine = #"{"type":"result","conversation_id":"conv_1234","result":"Verified tests"}"#
        let agyParsed = OWNProviderRuntime.parseStreamLine(agyLine, provider: .antigravity)
        expect(agyParsed?.externalSessionID == "conv_1234" && agyParsed?.latestStep == "Verified tests", "Antigravity stream-json parsed")

        // 2. Goal decomposition JSON parsing & cycle-safe dependency indices
        let splitJSON = #"[{"title":"Spec","detail":"Audit","priority":"high","provider":"antigravity","depends_on":[]},{"title":"Build","detail":"Code","priority":"urgent","provider":"codex","depends_on":[0,99]}]"#
        let proposed = OWNProviderRuntime.parseDecomposedJSON(splitJSON)
        expect(proposed?.count == 2 && proposed?[1].dependsOnIndices == [0], "Decomposed goal keeps valid dependencies and strips invalid indices")

        // 3. Summary redaction strips secrets & private paths
        let dirty = "Checked /Users/alice/secret/file.txt with Bearer gma_secret1234567890"
        let clean = OWNProviderRuntime.sanitizeSummary(dirty)
        expect(!clean.contains("/Users/") && !clean.contains("gma_secret"), "Provider summary redacts private paths and bearer tokens")

        // 4. Zero-bloat APFS CoW shadow workspace test in a disposable temp Git repo
        let fm = FileManager.default
        let tempBase = fm.temporaryDirectory.appendingPathComponent("own-wt-selftest-\(UUID().uuidString)", isDirectory: true)
        let repoURL = tempBase.appendingPathComponent("repo", isDirectory: true)
        let shadowURL = tempBase.appendingPathComponent("shadow", isDirectory: true)
        defer { try? fm.removeItem(at: tempBase) }
        do {
            try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
            let nodeModules = repoURL.appendingPathComponent("node_modules", isDirectory: true)
            try fm.createDirectory(at: nodeModules, withIntermediateDirectories: true)
            try "dep".write(to: nodeModules.appendingPathComponent("pkg.txt"), atomically: true, encoding: .utf8)
            try "hello\n".write(to: repoURL.appendingPathComponent("main.txt"), atomically: true, encoding: .utf8)
            _ = Shell.run("/usr/bin/git", ["-C", repoURL.path, "init"])
            _ = Shell.run("/usr/bin/git", ["-C", repoURL.path, "config", "user.email", "fixture@example.test"])
            _ = Shell.run("/usr/bin/git", ["-C", repoURL.path, "config", "user.name", "Fixture"])
            _ = Shell.run("/usr/bin/git", ["-C", repoURL.path, "add", "main.txt"])
            _ = Shell.run("/usr/bin/git", ["-C", repoURL.path, "commit", "-m", "init"])

            try OWNWorktreeManager.materializeAPFSShadow(from: repoURL.path, to: shadowURL.path)
            let nmDest = shadowURL.appendingPathComponent("node_modules").path
            let isSymlink = (try? fm.attributesOfItem(atPath: nmDest)[.type] as? FileAttributeType) == .typeSymbolicLink
            expect(isSymlink, "Smart shadow worktree symlinks heavy node_modules instead of duplicating disk bytes")

            // Mutate file in shadow workspace, verify diff, and apply cleanly back to primary repo
            try "hello\nnew-year-own\n".write(to: shadowURL.appendingPathComponent("main.txt"), atomically: true, encoding: .utf8)
            let diff = OWNWorktreeManager.readDiffSummary(at: shadowURL.path)
            expect(diff.changedFiles == ["main.txt"], "Shadow workspace detects exact modified files")

            _ = try OWNWorktreeManager.applyDiff(fromShadow: shadowURL.path, intoPrimary: repoURL.path)
            let primaryContent = try String(contentsOf: repoURL.appendingPathComponent("main.txt"), encoding: .utf8)
            expect(primaryContent.contains("new-year-own"), "Shadow patch applies cleanly to primary repo")
        } catch {
            expect(false, "APFS CoW shadow workspace self-test failed: \(error.localizedDescription)")
        }
    }

}
