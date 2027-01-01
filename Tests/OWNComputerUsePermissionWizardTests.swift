import Foundation
#if canImport(PortsKiller)
@testable import PortsKiller
#endif

/// Pure fixtures deliberately never invoke AX/SCK permission requests or
/// System Settings, so this check is safe on a signed or headless host.
enum OWNComputerUsePermissionWizardChecks {
    enum Failure: Error { case expectation(Int) }
    private static func check(_ condition: Bool, line: Int = #line) throws {
        guard condition else { throw Failure.expectation(line) }
    }

    static func run() throws {
        typealias State = OWNComputerUsePermissionState
        func state(_ ax: Bool, _ capture: Bool, supported: Bool = true, requiresCapture: Bool = true) -> State {
            .init(accessibilityGranted: ax, screenRecordingGranted: capture,
                  windowCaptureSupported: supported, requiresScreenRecording: requiresCapture)
        }
        let empty = state(false, false)
        try check(empty.requiredSteps == [.accessibility, .screenRecording] && empty.nextStep == .accessibility)
        try check(empty.completedCount == 0 && !empty.allRequiredGranted)
        let axOnly = state(true, false)
        try check(axOnly.nextStep == .screenRecording && axOnly.completedCount == 1 && !axOnly.allRequiredGranted)
        let captureOnly = state(false, true)
        try check(captureOnly.nextStep == .accessibility && captureOnly.completedCount == 1 && !captureOnly.allRequiredGranted)
        let complete = state(true, true)
        try check(complete.nextStep == nil && complete.completedCount == 2 && complete.allRequiredGranted)
        let unsupported = state(true, true, supported: false)
        try check(unsupported.nextStep == nil && unsupported.completedCount == 1 && !unsupported.granted(.screenRecording) && !unsupported.allRequiredGranted)
        let unsupportedNeedsAX = state(false, false, supported: false)
        try check(unsupportedNeedsAX.nextStep == .accessibility && !unsupportedNeedsAX.allRequiredGranted)
        let semanticOnly = state(true, false, supported: false, requiresCapture: false)
        try check(semanticOnly.requiredSteps == [.accessibility] && semanticOnly.allRequiredGranted)
        try check(State.Step.accessibility.settingsURL.scheme == "x-apple.systempreferences")
        try check(State.Step.accessibility.settingsURL.query == "Privacy_Accessibility")
        try check(State.Step.screenRecording.settingsURL.query == "Privacy_ScreenCapture")
    }
}
#if canImport(XCTest)
import XCTest
final class OWNComputerUsePermissionWizardTests: XCTestCase {
    func testPermissionSequenceAndUnsupportedCapture() throws { try OWNComputerUsePermissionWizardChecks.run() }
}
#endif
