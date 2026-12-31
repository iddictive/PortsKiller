import Foundation

#if canImport(PortsKiller)
@testable import PortsKiller
#endif

enum OWNAutomationPlanWireContractChecks {
    private enum Failure: Error { case expectation(String) }

    private static func expect(_ condition: Bool, _ description: String) throws {
        guard condition else { throw Failure.expectation(description) }
    }

    private static func payload(_ steps: String, timeout: String = "5000", version: String = "1") -> String {
        """
        {"version":\(version),"timeout_ms":\(timeout),"steps":[\(steps)]}
        """
    }

    private static func reject(_ input: String, _ expected: OWNAutomationPlanWireError? = nil) throws {
        do {
            _ = try OWNAutomationPlanWire.decode(Data(input.utf8))
            throw Failure.expectation("accepted invalid plan")
        } catch let error as OWNAutomationPlanWireError {
            try expect(expected == nil || error == expected, "wrong error classification")
        }
    }

    static func accepted() throws {
        let json = #"""
        {
          "version": 1, "timeout_ms": 12,
          "steps": [
            {"op":"assertExists","selector":{"role":"button","label":"Open"}},
            {"op":"press","selector":{"id":"node-3"}},
            {"op":"waitFor","selector":{"id":"field"}},
            {"op":"setText","selector":{"id":"field"},"text":"Привет \uD83D\uDE00"},
            {"op":"assertValue","selector":{"id":"field"},"value":"Привет 😀"}
          ]
        }
        """#
        let plan = try OWNAutomationPlanWire.decode(Data(json.utf8))
        let expected: [OWNAutomationStep] = [
            .assertExists(.init(role: "button", label: "Open")), .press(.init(id: "node-3")),
            .waitFor(.init(id: "field")), .setText(.init(id: "field"), "Привет 😀"),
            .assertValue(.init(id: "field"), "Привет 😀")
        ]
        try expect(plan.steps == expected && plan.timeout == .milliseconds(12), "decoded plan differs")

        let single = #"{"op":"press","selector":{"id":"node"}}"#
        let minimum = try OWNAutomationPlanWire.decode(Data(payload(single, timeout: "1").utf8))
        try expect(minimum.timeout == .milliseconds(1), "minimum timeout")
        let maximum = try OWNAutomationPlanWire.decode(Data(payload(Array(repeating: single, count: 20).joined(separator: ","), timeout: "30000").utf8))
        try expect(maximum.steps.count == 20 && maximum.timeout == .seconds(30), "maximum plan")
        let text = #"{"op":"setText","selector":{"id":"node"},"text":""}"#
        let cleared = try OWNAutomationPlanWire.decode(Data(payload(text).utf8))
        try expect(cleared.steps == [.setText(.init(id: "node"), "")], "legal empty value")
    }

    static func rejected() throws {
        let normal = #"{"op":"press","selector":{"id":"node"}}"#
        let invalidSteps = [
            #"{"op":"exec","selector":{"id":"node"},"command":"whoami"}"#,
            #"{"op":"press","selector":{"id":"node"},"target":"other"}"#,
            #"{"op":"press","selector":{"id":"node","pid":123}}"#,
            #"{"op":"press","selector":{"id":"node","role":"button","label":"Open"}}"#,
            #"{"op":"press","selector":{"role":"button"}}"#,
            #"{"op":"press","selector":{"id":""}}"#,
            #"{"op":"press","selector":{"id":true}}"#,
            #"{"op":"press","selector":{"id":"node"},"text":"x"}"#,
            #"{"op":"setText","selector":{"id":"node"}}"#,
            #"{"op":"setText","selector":{"id":"node"},"text":123}"#,
            #"{"op":"assertValue","selector":{"id":"node"},"text":"x"}"#,
            #"{"op":"waitFor","selector":{"id":"node"},"extra":0}"#,
            #"{"op":"observe","selector":{"id":"node"}}"#,
            #"{"op":"press","selector":[{"id":"node"}]}"#,
            #"{"op":"press","selector":{"id":null}}"#,
            #"{"op":"press","selector":{"id":"node",}}"#,
            #"{"op":"press","selector":{"id":"\q"}}"#,
            #"{"op":"press","selector":{"id":"\uD800"}}"#
        ]
        for input in invalidSteps { try reject(payload(input)) }
        try reject(payload("", timeout: "0"), .invalidSchema)
        try reject(payload(normal, timeout: "0"), .invalidSchema)
        try reject(payload(normal, timeout: "30001"), .invalidSchema)
        try reject(payload(normal, timeout: "1.0"))
        try reject(payload(normal, timeout: "1e0"))
        try reject(payload(normal, timeout: "01"))
        try reject(payload(normal, timeout: "true"))
        try reject(payload(normal, timeout: #""5000""#))
        try reject(payload(normal, version: "2"), .unsupportedVersion)
        try reject(payload(normal, version: "1.0"))
        try reject(payload(Array(repeating: normal, count: 21).joined(separator: ",")), .invalidSchema)
        try reject(payload(normal) + normal)
        try reject(#"{"version":1,"timeout_ms":50,"steps":[],"target":"other"}"#, .invalidSchema)
        try reject(#"{"version":1,"version":1,"timeout_ms":50,"steps":[]}"#, .duplicateField)
        try reject(#"{"version":1,"\u0076ersion":1,"timeout_ms":50,"steps":[]}"#, .duplicateField)
        try reject(payload(#"{"op":"press","op":"press","selector":{"id":"node"}}"#), .duplicateField)
        try reject(payload(#"{"op":"press","selector":{"id":"node","id":"other"}}"#), .duplicateField)
        let longID = String(repeating: "a", count: 1_025)
        try reject(payload("{" + #""op":"press","selector":{"id":""# + longID + #""}}"#), .invalidSchema)
        let longText = String(repeating: "a", count: 4_097)
        try reject(payload("{" + #""op":"setText","selector":{"id":"node"},"text":""# + longText + #""}"#), .invalidSchema)
        try reject(String(repeating: " ", count: OWNAutomationPlanWire.maximumPayloadBytes + 1), .oversizedPayload)
        try reject(String(repeating: "[", count: 1_000), .invalidSchema)
        do {
            _ = try OWNAutomationPlanWire.decode(Data([0xFF, 0xFE]))
            throw Failure.expectation("accepted invalid UTF-8")
        } catch let error as OWNAutomationPlanWireError {
            try expect(error == .malformedJSON, "invalid UTF-8 classification")
        }
    }
}

#if canImport(XCTest) && canImport(PortsKiller)
import XCTest

final class OWNAutomationPlanWireTests: XCTestCase {
    func testVersionedOperationsAndBounds() throws {
        try OWNAutomationPlanWireContractChecks.accepted()
    }

    func testMalformedUnknownDuplicateAndOutOfScopeFields() throws {
        try OWNAutomationPlanWireContractChecks.rejected()
    }
}
#endif
