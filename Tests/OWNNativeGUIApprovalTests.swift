import Foundation
#if canImport(PortsKiller)
@testable import PortsKiller
#endif

@MainActor
enum OWNNativeGUIApprovalChecks {
    enum Failure: Error { case expectation(Int) }
    private static func check(_ value: Bool, line: Int = #line) throws {
        guard value else { throw Failure.expectation(line) }
    }

    static func run() throws {
        let metadata = OWNNativeGUIApprovalModel.inventoryApproval
        try check(metadata.values.allSatisfy(\.safeValues.isEmpty))
        let snapshot = OWNAutomationSnapshot(targetID: "test", revision: 1, nodes: [
            .init(id: "a", role: "AXTextField", label: "Input", enabled: true, actions: ["setText"]),
            .init(id: "b", role: "AXButton", label: "Commit", enabled: true, actions: ["press"]),
            .init(id: "c", role: "AXStaticText", label: "Output", enabled: true, actions: [])
        ])
        let found = try OWNNativeGUIApprovalModel.inventory(from: snapshot)
        let ids = Set(found.map(\.id))
        try check(found.count == 3)
        let none = OWNNativeGUIApprovalModel.approvedSelection(inventory: found, selectedIDs: [], press: true, setText: true)
        try check(none.isEmpty)
        let read = OWNNativeGUIApprovalModel.approvedSelection(inventory: found, selectedIDs: ids, press: false, setText: false)
        try check(read.count == 3 && read.values.allSatisfy { !$0.allowPress && !$0.allowSetText && $0.allowedText.isEmpty })
        let input = OWNNativeGUIApprovalModel.approvedSelection(inventory: found,
            selectedIDs: [OWNAutomationLabFixture.inputID], press: true, setText: true)
        try check(input.count == 1 && input[OWNAutomationLabFixture.inputID]?.allowSetText == true
            && input[OWNAutomationLabFixture.inputID]?.allowedText == [OWNAutomationLabFixture.text])
        let malicious = OWNAutomationSnapshot(targetID: "test", revision: 2, nodes: snapshot.nodes + [
            .init(id: "pw", role: "AXSecureTextField", label: "Password", enabled: true, actions: [], safeValue: "secret")
        ])
        do { _ = try OWNNativeGUIApprovalModel.inventory(from: malicious); throw Failure.expectation(#line) }
        catch OWNNativeGUIBrokerFailure.invalidObservation {}
        var valueNode = snapshot.nodes[0]
        valueNode.safeValue = "unapproved"
        do {
            _ = try OWNNativeGUIApprovalModel.inventory(from: .init(targetID: "test", revision: 2, nodes: [valueNode]))
            throw Failure.expectation(#line)
        } catch OWNNativeGUIBrokerFailure.invalidObservation {}
        let plan = try OWNAutomationPlanWire.decode(OWNNativeGUIApprovalModel.proofPlan)
        try check(plan.steps.count == 3)
        let empty = OWNNativeGUIApprovalModel()
        try check(empty.selectedIDs.isEmpty && !empty.allowPress && !empty.allowSetText &&
                  !empty.canGrant && !empty.canProof && !empty.hasLease && empty.fixturePID == nil)
    }

    /// Uses only the explicit disposable fixture. Requires existing TCC
    /// permission and a bundled harness. No user app discovery or prompt.
    static func runNativeFixture(model: OWNNativeGUIApprovalModel) async throws {
        await model.prepareFixture()
        try check(model.status == .ready && model.controls.count == 4 && model.selectedIDs.isEmpty)
        model.chooseAll(true)
        try check(model.canGrant && !model.canProof)
        await model.grantAndInspect()
        try check(model.observed.count == 4 && model.observed.allSatisfy(\.actions.isEmpty) && model.hasLease)
        model.interrupt()
        try check(!model.hasLease)
        model.allowPress = true
        model.allowSetText = true
        try check(model.canProof)
        await model.grantAndProof()
        try check(model.observed.first(where: { $0.label == "Output" })?.safeValue == OWNAutomationLabFixture.committed
                  && model.result?.contains("2 native actions") == true)
    }
}

#if canImport(XCTest)
import XCTest
final class OWNNativeGUIApprovalTests: XCTestCase {
    @MainActor func testControlSelection() throws { try OWNNativeGUIApprovalChecks.run() }
}
#endif
