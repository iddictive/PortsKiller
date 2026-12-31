import Foundation

#if canImport(PortsKiller)
@testable import PortsKiller
#endif

/// Shared fixture checks can also compile beside the standalone plan source on
/// Command Line Tools hosts where XCTest is unavailable.
@MainActor
enum OWNAutomationPlanContractChecks {
    private enum Failure: Error { case expectation(String); case staleMutation }

    private final class Fixture: OWNAutomationBackend {
        let targetID = "disposable-fixture"
        var snapshotTargetID = "disposable-fixture"
        var revision: UInt64 = 1
        var stage = 0
        var text = ""
        var performed = 0
        var observed = 0
        var ambiguous = false
        var disabled = false
        var unsupported = false
        var hiddenValue = false
        var rejectMutation = false
        var corruptRevision = false

        func observe() async throws -> OWNAutomationSnapshot {
            observed += 1
            var nodes: [OWNAutomationNode]
            switch stage {
            case 0:
                nodes = [.init(id: "open", role: "button", label: "Open", enabled: !disabled,
                               actions: unsupported ? [] : ["press"])]
                if ambiguous { nodes.append(.init(id: "open-second", role: "button", label: "Open", enabled: true, actions: ["press"])) }
            case 1:
                nodes = [.init(id: "field", role: "textField", label: "Message", enabled: true,
                               actions: ["setText"], safeValue: hiddenValue ? nil : text),
                         .init(id: "save", role: "button", label: "Save", enabled: true, actions: ["press"])]
            case 2:
                nodes = [.init(id: "done", role: "staticText", label: "Saved", enabled: true,
                               actions: [], safeValue: text)]
            default: nodes = []
            }
            return .init(targetID: snapshotTargetID, revision: corruptRevision ? 1 : revision, nodes: nodes)
        }

        func perform(_ operation: OWNAutomationOperation, nodeID: String, revision: UInt64) async throws {
            guard !rejectMutation, revision == self.revision else { throw Failure.staleMutation }
            switch (operation, nodeID, stage) {
            case (.press, "open", 0): stage = 1
            case (.setText(let value), "field", 1): text = value
            case (.press, "save", 1): stage = 2
            default: throw Failure.expectation("unexpected mutation")
            }
            performed += 1
            self.revision += 1
        }
    }

    private static let open = OWNAutomationSelector(role: "button", label: "Open")
    private static let field = OWNAutomationSelector(id: "field", role: "textField")
    private static let save = OWNAutomationSelector(role: "button", label: "Save")
    private static let done = OWNAutomationSelector(id: "done")

    private static func expect(_ condition: Bool, _ description: String) throws {
        guard condition else { throw Failure.expectation(description) }
    }

    private static func rejects(
        _ expected: OWNAutomationPlanError,
        steps: [OWNAutomationStep],
        fixture: Fixture,
        timeout: Duration = .seconds(5)
    ) async throws {
        do {
            _ = try await OWNAutomationPlanRunner.run(steps, using: fixture, timeout: timeout)
            throw Failure.expectation("expected plan rejection")
        } catch let actual as OWNAutomationPlanError {
            try expect(actual == expected, "unexpected plan rejection: \(actual)")
        }
    }

    static func success() async throws {
        let fixture = Fixture()
        let report = try await OWNAutomationPlanRunner.run([
            .assertExists(open), .press(open), .waitFor(field),
            .setText(field, "fixture text"), .assertValue(field, "fixture text"),
            .press(save), .waitFor(done), .assertValue(done, "fixture text")
        ], using: fixture)
        try expect(report.completedSteps == 8 && report.performedActions == 3, "wrong report counts")
        try expect(report.observationCount == 9 && fixture.performed == 3, "unexpected execution or observation count")
        try expect(report.finalRevision == 4 && fixture.stage == 2, "unexpected final state")
    }

    static func guardrails() async throws {
        let ambiguous = Fixture()
        ambiguous.ambiguous = true
        try await rejects(.ambiguousNode(step: 1), steps: [.press(open)], fixture: ambiguous)
        try expect(ambiguous.performed == 0, "ambiguous mutation")

        let disabled = Fixture()
        disabled.disabled = true
        try await rejects(.disabledNode(step: 1), steps: [.press(open)], fixture: disabled)
        try expect(disabled.performed == 0, "disabled mutation")

        let unsupported = Fixture()
        unsupported.unsupported = true
        try await rejects(.unsupportedAction(step: 1), steps: [.press(open)], fixture: unsupported)
        try expect(unsupported.performed == 0, "unsupported mutation")

        let unsafe = Fixture()
        unsafe.stage = 1
        unsafe.hiddenValue = true
        try await rejects(.unsafeValue(step: 1), steps: [.setText(field, "not allowed")], fixture: unsafe)
        try expect(unsafe.performed == 0, "unsafe mutation")

        let stale = Fixture()
        stale.corruptRevision = true
        try await rejects(.staleSnapshot, steps: [.press(open), .press(save)], fixture: stale)
        try expect(stale.performed == 1 && stale.stage == 1, "continued after stale snapshot")

        let changed = Fixture()
        changed.snapshotTargetID = "different-target"
        try await rejects(.targetChanged, steps: [.press(open)], fixture: changed)
        try expect(changed.performed == 0, "changed target mutation")

        let invalid = Fixture()
        try await rejects(.invalidPlan, steps: [.press(open), .press(.init(role: "button"))], fixture: invalid)
        try expect(invalid.performed == 0 && invalid.observed == 0, "invalid plan was not rejected before execution")
        try await rejects(.invalidPlan, steps: Array(repeating: .assertExists(open), count: 21), fixture: invalid)
        try await rejects(.invalidPlan, steps: [.assertExists(open)], fixture: invalid, timeout: .seconds(31))

        let wrong = Fixture()
        wrong.stage = 1
        try await rejects(.assertionFailed(step: 1), steps: [.assertValue(field, "wrong"), .press(save)], fixture: wrong)
        try expect(wrong.performed == 0, "continued after assertion failure")

        let missing = Fixture()
        try await rejects(.missingNode(step: 1), steps: [.press(done)], fixture: missing)
        try await rejects(.timedOut, steps: [.waitFor(done), .press(open)], fixture: missing, timeout: .milliseconds(50))
        try expect(missing.performed == 0, "continued after timeout")
    }

    static func staleAndCancellation() async throws {
        let rejection = Fixture()
        rejection.rejectMutation = true
        do {
            _ = try await OWNAutomationPlanRunner.run([.press(open), .press(save)], using: rejection)
            throw Failure.expectation("expected mutation rejection")
        } catch Failure.staleMutation {
            try expect(rejection.performed == 0 && rejection.observed == 1, "mutation retried")
        }

        let cancelled = Fixture()
        let task = Task { @MainActor in
            try await OWNAutomationPlanRunner.run([.waitFor(done), .press(open)], using: cancelled)
        }
        // Let the plan enter its observational wait, then reject a conflicting
        // plan and cancel the waiting one. Never run on a real GUI target.
        while cancelled.observed == 0 { await Task.yield() }
        let competing = Fixture()
        try await rejects(.planInProgress, steps: [.press(open)], fixture: competing)
        task.cancel()
        do {
            _ = try await task.value
            throw Failure.expectation("expected cancellation")
        } catch is CancellationError {
            try expect(cancelled.performed == 0 && competing.performed == 0, "cancelled/conflicting plan mutated")
        }
        _ = try await OWNAutomationPlanRunner.run([.press(open)], using: competing)
        try expect(competing.performed == 1, "plan target was not released after cancellation")
    }
}

#if canImport(XCTest) && canImport(PortsKiller)
import XCTest

final class OWNAutomationPlanTests: XCTestCase {
    @MainActor
    func testEightStepLocalSequence() async throws {
        try await OWNAutomationPlanContractChecks.success()
    }

    @MainActor
    func testRejectsInvalidAmbiguousStaleUnsafeTimedOutPlans() async throws {
        try await OWNAutomationPlanContractChecks.guardrails()
    }

    @MainActor
    func testNoMutationRetryCancellationAndTargetSerialization() async throws {
        try await OWNAutomationPlanContractChecks.staleAndCancellation()
    }
}
#endif
