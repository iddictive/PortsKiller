import AppKit
import ApplicationServices
import Foundation
#if canImport(PortsKiller)
@testable import PortsKiller
#endif

@MainActor
enum OWNNativeGUIBrokerChecks {
    enum Failure: Error { case expectation(Int); case nativeFixtureUnavailable }
    private static func check(_ condition: Bool, line: Int = #line) throws {
        guard condition else { throw Failure.expectation(line) }
    }

    private final class Gate: OWNNativeGUISessionGate {
        var status: OWNNativeGUIBrokerFailure?
        var count: UInt32 = 0
        func check() throws { if let status { throw status } }
        func physicalActivityStamp() -> [UInt32] { [count] }
    }
    private final class Backend: OWNAutomationBackend {
        let targetID = UUID().uuidString
        var revision: UInt64 = 0
        var mutations = 0
        var value = ""
        var output = ""
        var delay: Duration = .zero
        var bad = false
        func observe() async throws -> OWNAutomationSnapshot {
            if delay > .zero { try await Task.sleep(for: delay) }
            revision += 1
            var nodes: [OWNAutomationNode] = [
                .init(id: "a", role: "AXButton", label: "Commit", enabled: true, actions: ["press"]),
                .init(id: "b", role: "AXTextField", label: "Input", enabled: true, actions: ["setText"], safeValue: value),
                .init(id: "c", role: "AXStaticText", label: "Output", enabled: true, actions: [], safeValue: output)
            ]
            if bad { nodes.append(.init(id: "secret", role: "AXSecureTextField", label: "Password", enabled: true, actions: [], safeValue: "unapproved")) }
            return .init(targetID: targetID, revision: revision, nodes: nodes)
        }
        func perform(_ operation: OWNAutomationOperation, nodeID: String, revision expected: UInt64) async throws {
            guard expected == revision else { throw OWNAutomationPlanError.staleSnapshot }
            switch operation {
            case .setText(let text): value = text
            case .press: output = "Committed: " + value
            }
            mutations += 1
        }
    }

    private static let controls: [String: OWNNativeAXBackend.Control] = [
        "own.lab.input": .init(label: "Input", role: "AXTextField", allowSetText: true,
                               safeValues: ["", "fixture text"], allowedText: ["fixture text"]),
        "own.lab.commit": .init(label: "Commit", role: "AXButton", allowPress: true),
        "own.lab.output": .init(label: "Output", role: "AXStaticText", safeValues: ["", "Committed: fixture text"])
    ]
    private static let plan = Data(#"{"version":1,"timeout_ms":3000,"steps":[{"op":"setText","selector":{"role":"AXTextField","label":"Input"},"text":"fixture text"},{"op":"press","selector":{"role":"AXButton","label":"Commit"}},{"op":"assertValue","selector":{"role":"AXStaticText","label":"Output"},"value":"Committed: fixture text"}]}"#.utf8)
    private static let press = Data(#"{"version":1,"timeout_ms":3000,"steps":[{"op":"press","selector":{"role":"AXButton","label":"Commit"}}]}"#.utf8)
    private static let assertOnly = Data(#"{"version":1,"timeout_ms":3000,"steps":[{"op":"assertExists","selector":{"role":"AXButton","label":"Commit"}}]}"#.utf8)

    private static func grant(_ broker: OWNNativeGUIBroker, capabilities: OWNNativeGUICapabilities = .all,
                              ttl: Duration = .seconds(5)) async throws -> OWNNativeGUILease {
        try await broker.grantOwnerSelectedApp(pid: 1, expectedBundleID: "fixture.mock",
             expectedWindowTitle: "Fixture", approvedControls: controls, capabilities: capabilities, ttl: ttl)
    }

    static func run() async throws {
        let gate = Gate(), backend = Backend()
        let broker = OWNNativeGUIBroker(fixtureGate: gate, fixtureBackend: { _ in backend })
        func denied(_ expected: OWNNativeGUIBrokerFailure, _ body: () async throws -> Void) async throws {
            do { try await body(); throw Failure.expectation(#line) }
            catch let failure as OWNNativeGUIBrokerFailure { try check(failure == expected) }
        }

        gate.status = .permissionUnavailable
        try await denied(.permissionUnavailable) { _ = try await grant(broker) }
        gate.status = nil
        let read = try await grant(broker, capabilities: .observe)
        let view = try await broker.observe(leaseID: read.id)
        try check(view.nodes.count == 3 && view.nodes.allSatisfy { $0.actions.isEmpty })
        try await denied(.capabilityDenied) { _ = try await broker.execute(planJSON: press, leaseID: read.id) }
        try check(backend.mutations == 0)
        let selected = try await grant(broker)
        try await denied(.leaseUnavailable) { _ = try await broker.observe(leaseID: read.id) }
        try await denied(.invalidPlan) {
            _ = try await broker.execute(planJSON: Data(#"{"version":1,"timeout_ms":1000,"targetID":"other","steps":[]}"#.utf8), leaseID: selected.id)
        }
        try await denied(.capabilityDenied) {
            _ = try await broker.execute(planJSON: Data(#"{"version":1,"timeout_ms":1000,"steps":[{"op":"press","selector":{"role":"AXButton","label":"Commit"}},{"op":"setText","selector":{"role":"AXTextField","label":"Input"},"text":"unapproved"}]}"#.utf8), leaseID: selected.id)
        }
        try check(backend.mutations == 0)
        let report = try await broker.execute(planJSON: plan, leaseID: selected.id)
        try check(report.completedSteps == 3 && report.performedActions == 2 && backend.output == "Committed: fixture text")

        // Any owner input since approval revokes that lease before the next call.
        gate.count += 1
        try await denied(.userIntervened) { _ = try await broker.observe(leaseID: selected.id) }
        try check(broker.selectedLease == nil)
        let locked = try await grant(broker)
        gate.status = .sessionUnavailable
        try await denied(.sessionUnavailable) { _ = try await broker.observe(leaseID: locked.id) }
        gate.status = nil
        try check(broker.selectedLease == nil)

        let expired = try await grant(broker, ttl: .milliseconds(50))
        try await Task.sleep(for: .milliseconds(65))
        try await denied(.leaseExpired) { _ = try await broker.observe(leaseID: expired.id) }

        let other = OWNNativeGUIBroker(fixtureGate: gate, fixtureBackend: { _ in Backend() })
        let otherLease = try await grant(other)
        let active = try await grant(broker)
        backend.delay = .milliseconds(120)
        let task = Task { @MainActor in try await broker.execute(planJSON: assertOnly, leaseID: active.id) }
        try await Task.sleep(for: .milliseconds(20))
        try await denied(.busy) { _ = try await broker.observe(leaseID: active.id) }
        try await denied(.busy) { _ = try await other.observe(leaseID: otherLease.id) }
        broker.interrupt()
        try await denied(.interrupted) { _ = try await task.value }
        try check(backend.mutations == 2)
        backend.delay = .zero

        let observed = try await grant(broker)
        backend.delay = .milliseconds(120)
        let interrupted = Task { @MainActor in try await broker.execute(planJSON: plan, leaseID: observed.id) }
        try await Task.sleep(for: .milliseconds(35))
        gate.count += 1
        try await denied(.userIntervened) { _ = try await interrupted.value }
        try check(backend.mutations == 2 && broker.selectedLease == nil)
        backend.delay = .zero

        let clean = try await grant(broker)
        backend.bad = true
        try await denied(.invalidObservation) { _ = try await broker.observe(leaseID: clean.id) }
        backend.bad = false
        broker.revoke()
        try await denied(.leaseUnavailable) { _ = try await broker.execute(planJSON: press, leaseID: clean.id) }
    }

    /// Real native AX test only in a bundled disposable lab process with the
    /// same executable as its fixture. No user app selection or TCC prompt.
    static func runNativeFixture() async throws -> (Int, Int, Double) {
        guard AXIsProcessTrusted(), let bundle = Bundle.main.bundleIdentifier,
              let executable = Bundle.main.executableURL else { throw Failure.nativeFixtureUnavailable }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--native-automation-fixture"]
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let broker = OWNNativeGUIBroker()
        let deadline = ContinuousClock.now + .seconds(5)
        var lease: OWNNativeGUILease?
        var lastError: Error?
        while ContinuousClock.now < deadline, process.isRunning {
            do {
                lease = try await broker.grantOwnerSelectedApp(pid: process.processIdentifier,
                    expectedBundleID: bundle, expectedWindowTitle: OWNAutomationLabFixture.title,
                    approvedControls: controls, capabilities: .all, ttl: .seconds(10), allowBackgroundFixture: true)
                break
            } catch {
                lastError = error
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        guard let lease else { throw lastError ?? Failure.nativeFixtureUnavailable }
        let initial = try await broker.observe(leaseID: lease.id)
        try check(initial.nodes.count == controls.count)
        let report = try await broker.execute(planJSON: plan, leaseID: lease.id)
        let observed = try await broker.observe(leaseID: lease.id)
        try check(observed.nodes.first(where: { $0.label == "Output" })?.safeValue == "Committed: fixture text")
        broker.revoke()
        return (report.completedSteps, report.performedActions, report.elapsedMilliseconds)
    }
}

#if canImport(XCTest)
import XCTest
final class OWNNativeGUIBrokerTests: XCTestCase {
    @MainActor func testContracts() async throws { try await OWNNativeGUIBrokerChecks.run() }
}
#endif
