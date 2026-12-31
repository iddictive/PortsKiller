import AppKit
import XCTest
@testable import PortsKiller

final class OWNNativeAutomationLabTests: XCTestCase {
    @MainActor
    func testNativeFixtureCommitsTextThroughTargetAction() async throws {
        _ = NSApplication.shared
        let fixture = OWNAutomationLabFixture()
        let backend = OWNAutomationLabBackend(fixture: fixture)
        let report = try await OWNAutomationPlanRunner.run(OWNAutomationLab.steps, using: backend)
        XCTAssertEqual(report.completedSteps, 6)
        XCTAssertEqual(report.performedActions, 3)
        XCTAssertEqual(fixture.input.stringValue, OWNAutomationLabFixture.text)
        XCTAssertEqual(fixture.output.stringValue, OWNAutomationLabFixture.committed)
    }

    @MainActor
    func testNativeFixtureRejectsWrongAmbiguousAndStaleTargetWithoutMutation() async throws {
        _ = NSApplication.shared
        let fixture = OWNAutomationLabFixture()
        let backend = OWNAutomationLabBackend(fixture: fixture)
        try await OWNAutomationLab.verifyNegatives(backend)
        XCTAssertEqual(fixture.output.stringValue, OWNAutomationLabFixture.committed)
    }
}
