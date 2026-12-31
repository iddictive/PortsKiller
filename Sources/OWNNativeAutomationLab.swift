import AppKit
import ApplicationServices
import Foundation

/// A disposable native fixture. This is never opened by the normal app launch
/// or exposed by the MCP bridge. No user apps, documents, or credentials enter
/// the fixture, and no permission prompts are issued by the lab.
@MainActor
final class OWNAutomationLabFixture: NSObject {
    static let title = "OWN Native Automation Fixture"
    static let inputID = "own.lab.input"
    static let commitID = "own.lab.commit"
    static let resetID = "own.lab.reset"
    static let outputID = "own.lab.output"
    static let text = "fixture text"
    static let committed = "Committed: fixture text"

    let input = NSTextField(string: "")
    let output = NSTextField(labelWithString: "")
    let commit = NSButton(title: "Commit", target: nil, action: nil)
    let reset = NSButton(title: "Reset", target: nil, action: nil)
    private var panel: NSPanel?

    override init() {
        super.init()
        input.setAccessibilityIdentifier(Self.inputID)
        input.setAccessibilityLabel("Input")
        output.setAccessibilityIdentifier(Self.outputID)
        output.setAccessibilityLabel("Output")
        commit.setAccessibilityIdentifier(Self.commitID)
        commit.setAccessibilityLabel("Commit")
        reset.setAccessibilityIdentifier(Self.resetID)
        reset.setAccessibilityLabel("Reset")
        commit.target = self
        commit.action = #selector(commitInput(_:))
        reset.target = self
        reset.action = #selector(resetInput(_:))
    }

    @objc private func commitInput(_ sender: Any?) {
        output.stringValue = "Committed: " + input.stringValue
    }

    @objc private func resetInput(_ sender: Any?) {
        input.stringValue = ""
        output.stringValue = ""
    }

    // Test-only native panel, not a regular document or interactive app window.
    func presentOffscreen() {
        let panel = NSPanel(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 320, height: 160),
            styleMask: [.titled, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.title = Self.title
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = false
        panel.alphaValue = 0.01
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 160))
        input.frame = NSRect(x: 20, y: 112, width: 280, height: 24)
        commit.frame = NSRect(x: 20, y: 72, width: 120, height: 24)
        reset.frame = NSRect(x: 170, y: 72, width: 120, height: 24)
        output.frame = NSRect(x: 20, y: 24, width: 280, height: 24)
        for control in [input, commit, reset, output] as [NSView] {
            content.addSubview(control)
        }
        panel.contentView = content
        panel.orderBack(nil)
        panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        self.panel = panel
    }
}

/// In-process AppKit control-state observation and native target/action
/// dispatch. Deliberately not AX IPC: its measurements establish only the
/// local executor overhead and native control-state correctness.
@MainActor
final class OWNAutomationLabBackend: OWNAutomationBackend {
    let targetID = "own.lab.in-process"
    let fixture: OWNAutomationLabFixture
    var ambiguousCommit = false
    private var revision: UInt64 = 0
    private var nodes: [OWNAutomationNode] = []

    init(fixture: OWNAutomationLabFixture) { self.fixture = fixture }

    func observe() async throws -> OWNAutomationSnapshot {
        let f = fixture
        var current = [
            OWNAutomationNode(id: OWNAutomationLabFixture.inputID, role: "AXTextField", label: "Input",
                              enabled: f.input.isEnabled, actions: ["setText"], safeValue: f.input.stringValue),
            OWNAutomationNode(id: OWNAutomationLabFixture.commitID, role: "AXButton", label: "Commit",
                              enabled: f.commit.isEnabled, actions: ["press"]),
            OWNAutomationNode(id: OWNAutomationLabFixture.resetID, role: "AXButton", label: "Reset",
                              enabled: f.reset.isEnabled, actions: ["press"]),
            OWNAutomationNode(id: OWNAutomationLabFixture.outputID, role: "AXStaticText", label: "Output",
                              enabled: f.output.isEnabled, actions: [], safeValue: f.output.stringValue)
        ]
        if ambiguousCommit {
            current.append(OWNAutomationNode(id: "own.lab.extra", role: "AXButton", label: "Commit",
                                             enabled: true, actions: ["press"]))
        }
        if current != nodes {
            revision += 1
            nodes = current
        }
        return OWNAutomationSnapshot(targetID: targetID, revision: revision, nodes: current)
    }

    func perform(_ operation: OWNAutomationOperation, nodeID: String, revision: UInt64) async throws {
        let current = try await observe()
        guard current.revision == revision else { throw OWNAutomationPlanError.staleSnapshot }
        guard let node = current.nodes.first(where: { $0.id == nodeID }) else {
            throw OWNAutomationPlanError.missingNode(step: 0)
        }
        guard node.enabled else { throw OWNAutomationPlanError.disabledNode(step: 0) }
        switch (nodeID, operation) {
        case (OWNAutomationLabFixture.inputID, .setText(let text)):
            guard text == OWNAutomationLabFixture.text else { throw OWNAutomationPlanError.unsafeValue(step: 0) }
            fixture.input.stringValue = text
        case (OWNAutomationLabFixture.commitID, .press):
            guard fixture.commit.sendAction(fixture.commit.action, to: fixture.commit.target) else {
                throw OWNAutomationPlanError.unsupportedAction(step: 0)
            }
        case (OWNAutomationLabFixture.resetID, .press):
            guard fixture.reset.sendAction(fixture.reset.action, to: fixture.reset.target) else {
                throw OWNAutomationPlanError.unsupportedAction(step: 0)
            }
        default:
            throw OWNAutomationPlanError.unsupportedAction(step: 0)
        }
        _ = try await observe()
    }
}

@MainActor
enum OWNAutomationLab {
    private struct Summary {
        var observation: [Double] = []
        var dispatch: [Double] = []
        var perStep: [Double] = []
        var batch: [Double] = []
        var perStepObservations = 0
        var batchObservations = 0

        @MainActor func printResults(label: String) {
            for (metric, samples) in [
                ("observe", observation), ("dispatch", dispatch),
                ("sequence_per_step", perStep), ("sequence_batch", batch)
            ] {
                let sorted = samples.sorted()
                guard !sorted.isEmpty else { continue }
                func p(_ fraction: Double) -> Double {
                    sorted[max(0, Int(ceil(Double(sorted.count) * fraction)) - 1)]
                }
                print(String(format: "LAB %@ %@ n=%d p50_ms=%.4f p95_ms=%.4f",
                             label, metric, sorted.count, p(0.50), p(0.95)))
            }
            print("LAB \(label) logical_agent_calls per_step=\(steps.count) batch=1 (not measured network/model latency)")
            print("LAB \(label) observations per_step=\(perStepObservations) batch=\(batchObservations) actions=\(mutations)/sequence")
        }
    }

    private static let input = OWNAutomationSelector(role: "AXTextField", label: "Input")
    private static let commit = OWNAutomationSelector(role: "AXButton", label: "Commit")
    private static let reset = OWNAutomationSelector(role: "AXButton", label: "Reset")
    private static let output = OWNAutomationSelector(role: "AXStaticText", label: "Output")
    static let steps: [OWNAutomationStep] = [
        .press(reset), .assertValue(input, ""), .setText(input, OWNAutomationLabFixture.text),
        .assertValue(input, OWNAutomationLabFixture.text), .press(commit),
        .assertValue(output, OWNAutomationLabFixture.committed)
    ]
    private static let mutations = 3

    private static func measure(_ start: DispatchTime) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
    }

    /// All sequence measurements execute the same six operations and assert
    /// the same result. No inserted delay or assumed agent latency.
    private static func benchmark(_ backend: any OWNAutomationBackend, iterations: Int) async throws -> Summary {
        var summary = Summary()
        _ = try await OWNAutomationPlanRunner.run(steps, using: backend) // unmeasured warm-up
        for i in 0..<iterations {
            let t = DispatchTime.now()
            let snapshot = try await backend.observe()
            summary.observation.append(measure(t))
            guard let reset = snapshot.nodes.first(where: { $0.role == "AXButton" && $0.label == "Reset" }) else {
                throw OWNAutomationPlanError.missingNode(step: 0)
            }
            let d = DispatchTime.now()
            try await backend.perform(.press, nodeID: reset.id, revision: snapshot.revision)
            summary.dispatch.append(measure(d))

            // Alternate order to reduce warm-cache/order bias.
            func runPerStep() async throws {
                let t = DispatchTime.now()
                var observed = 0
                var actions = 0
                for step in steps {
                    let report = try await OWNAutomationPlanRunner.run([step], using: backend)
                    observed += report.observationCount
                    actions += report.performedActions
                }
                summary.perStep.append(measure(t))
                summary.perStepObservations = observed
                guard actions == mutations else { throw OWNAutomationPlanError.invalidSnapshot }
            }
            func runBatch() async throws {
                let t = DispatchTime.now()
                let report = try await OWNAutomationPlanRunner.run(steps, using: backend)
                summary.batch.append(measure(t))
                summary.batchObservations = report.observationCount
                guard report.completedSteps == steps.count, report.performedActions == mutations else {
                    throw OWNAutomationPlanError.invalidSnapshot
                }
            }
            if i.isMultiple(of: 2) {
                try await runPerStep()
                try await runBatch()
            } else {
                try await runBatch()
                try await runPerStep()
            }
        }
        return summary
    }

    static func verifyNegatives(_ backend: OWNAutomationLabBackend) async throws {
        func rejected(_ steps: [OWNAutomationStep], as expected: OWNAutomationPlanError) async throws {
            do {
                _ = try await OWNAutomationPlanRunner.run(steps, using: backend)
            } catch let error as OWNAutomationPlanError where error == expected {
                return
            }
            throw OWNAutomationPlanError.invalidSnapshot
        }
        _ = try await OWNAutomationPlanRunner.run([.press(reset)], using: backend)
        try await rejected([.press(OWNAutomationSelector(id: "own.lab.wrong"))], as: .missingNode(step: 1))
        backend.ambiguousCommit = true
        try await rejected([.press(commit)], as: .ambiguousNode(step: 1))
        backend.ambiguousCommit = false
        let old = try await backend.observe()
        try await backend.perform(.setText(OWNAutomationLabFixture.text), nodeID: OWNAutomationLabFixture.inputID,
                                  revision: old.revision)
        do {
            try await backend.perform(.press, nodeID: OWNAutomationLabFixture.commitID, revision: old.revision)
            throw OWNAutomationPlanError.invalidSnapshot
        } catch OWNAutomationPlanError.staleSnapshot {}
        try await rejected([.assertValue(output, OWNAutomationLabFixture.committed)], as: .assertionFailed(step: 1))
        guard backend.fixture.output.stringValue.isEmpty else { throw OWNAutomationPlanError.invalidSnapshot }
        _ = try await OWNAutomationPlanRunner.run(steps, using: backend)
        guard backend.fixture.output.stringValue == OWNAutomationLabFixture.committed else {
            throw OWNAutomationPlanError.invalidSnapshot
        }
    }

    static func runFixtureAndExit() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let fixture = OWNAutomationLabFixture()
        fixture.presentOffscreen()
        // Watchdog covers an interrupted lab or accidental direct CLI launch.
        let parent = getppid()
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            if getppid() != parent { exit(0) }
        }
        Timer.scheduledTimer(withTimeInterval: 120, repeats: false) { _ in exit(0) }
        withExtendedLifetime(fixture) { app.run() }
        exit(0)
    }

    static func runAndExit() async -> Never {
        _ = NSApplication.shared
        do {
            let backend = OWNAutomationLabBackend(fixture: OWNAutomationLabFixture())
            try await verifyNegatives(backend)
            print("LAB in_process_appkit negatives=wrong,ambiguous,stale,assertion passed")
            try await benchmark(backend, iterations: 50).printResults(label: "in_process_appkit")
        } catch {
            print("LAB in_process_appkit failed: \(error)")
            exit(1)
        }
        exit(await runCrossProcess())
    }

    private static func runCrossProcess() async -> Int32 {
        guard AXIsProcessTrusted() else {
            print("LAB cross_process_ax unavailable: Accessibility permission not granted to lab process")
            return 2
        }
        guard let bundleID = Bundle.main.bundleIdentifier else {
            print("LAB cross_process_ax unavailable: lab requires a bundled app with bundle identifier")
            return 2
        }
        let process = Process()
        process.executableURL = Bundle.main.executableURL
        process.arguments = ["--native-automation-fixture"]
        do { try process.run() } catch {
            print("LAB cross_process_ax fixture launch failed")
            return 1
        }
        defer {
            if process.isRunning { process.terminate() }
        }
        let controls: [String: OWNNativeAXBackend.Control] = [
            OWNAutomationLabFixture.inputID: .init(label: "Input", role: "AXTextField",
                allowSetText: true, safeValues: ["", OWNAutomationLabFixture.text],
                allowedText: [OWNAutomationLabFixture.text]),
            OWNAutomationLabFixture.commitID: .init(label: "Commit", role: "AXButton", allowPress: true),
            OWNAutomationLabFixture.resetID: .init(label: "Reset", role: "AXButton", allowPress: true),
            OWNAutomationLabFixture.outputID: .init(label: "Output", role: "AXStaticText",
                safeValues: ["", OWNAutomationLabFixture.committed])
        ]
        var backend: OWNNativeAXBackend?
        var readiness = "fixture not ready"
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        // Outside measured timings: wait only for the disposable fixture to be ready.
        while process.isRunning, clock.now < deadline {
            do {
                let candidate = try OWNNativeAXBackend(pid: process.processIdentifier,
                    expectedBundleID: bundleID, expectedWindowTitle: OWNAutomationLabFixture.title,
                    approvedControls: controls, allowBackgroundFixture: true)
                let snapshot = try await candidate.observe()
                if snapshot.nodes.count == controls.count {
                    backend = candidate
                    break
                }
                readiness = "approved controls \(snapshot.nodes.count)/\(controls.count)"
            } catch let failure as OWNNativeAXBackend.Failure {
                readiness = String(describing: failure)
            } catch {
                readiness = "unexpected fixture error"
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard let backend else {
            print("LAB cross_process_ax unavailable: scoped fixture identity/controls did not resolve (\(readiness))")
            return 2
        }
        do {
            let snapshot = try await backend.observe()
            let absent = OWNAutomationSelector(id: "own.lab.absent")
            do {
                _ = try await OWNAutomationPlanRunner.run([.press(absent)], using: backend)
                throw OWNAutomationPlanError.invalidSnapshot
            } catch OWNAutomationPlanError.missingNode(step: 1) {}
            guard !snapshot.nodes.isEmpty else { throw OWNAutomationPlanError.invalidSnapshot }
            for (index, step) in steps.enumerated() {
                do { _ = try await OWNAutomationPlanRunner.run([step], using: backend) }
                catch {
                    print("LAB cross_process_ax preflight step=\(index + 1) failed: \(error)")
                    return 1
                }
            }
            try await benchmark(backend, iterations: 12).printResults(label: "cross_process_ax")
            print("LAB cross_process_ax fixture native state assertions passed")
            return 0
        } catch {
            print("LAB cross_process_ax failed: \(error)")
            return 1
        }
    }
}
