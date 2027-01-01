import Foundation
import XCTest
@testable import PortsKiller

final class OWNComputerUseTargetTests: XCTestCase {
    private func target(window: UInt32 = 27, pid: Int32 = 501, bundle: String = "com.example.editor",
                        executable: String = "/fixture/editor", birth: UInt64 = 10,
                        name: String = "Editor", title: String = "Draft") -> OWNComputerUseWindowTarget {
        .init(windowID: window, pid: pid, bundleID: bundle, executable: URL(fileURLWithPath: executable),
              processIdentity: .init(ownerUID: 501, startTimeSeconds: birth, startTimeMicroseconds: 0),
              applicationName: name, title: title)
    }

    func testWindowNumberAloneCannotIdentifyAReusedOrChangedTarget() {
        let chosen = target()
        XCTAssertTrue(chosen.identifiesSameWindow(as: target(name: "Localized Editor")))
        XCTAssertFalse(chosen.identifiesSameWindow(as: target(window: 28)))
        XCTAssertFalse(chosen.identifiesSameWindow(as: target(pid: 502)))
        XCTAssertFalse(chosen.identifiesSameWindow(as: target(bundle: "com.example.other")))
        XCTAssertFalse(chosen.identifiesSameWindow(as: target(executable: "/fixture/other")))
        XCTAssertFalse(chosen.identifiesSameWindow(as: target(birth: 11)))
        XCTAssertFalse(chosen.identifiesSameWindow(as: target(title: "Other")))
    }

    func testKnownSystemAndCredentialWindowsAreExcludedCaseInsensitively() {
        for bundle in ["com.apple.loginwindow", "com.apple.SecurityAgent", "com.apple.KeychainAccess",
                       "com.apple.passwords", "com.apple.systempreferences", "com.apple.systemsettings",
                       "com.apple.CoreServices.UIAgent", "com.apple.notificationcenterui"] {
            XCTAssertTrue(OWNComputerUseTargetModel.protectedBundle(bundle), bundle)
        }
        XCTAssertFalse(OWNComputerUseTargetModel.protectedBundle("com.example.editor"))
    }
}
