import Foundation

#if canImport(PortsKiller)
@testable import PortsKiller
#endif

enum OWNGmailWakeTransportContractChecks {
    private enum Failure: Error { case expectation(String); case network }
    private actor Mock: OWNGmailWakeHTTPClient {
        var requests: [URLRequest] = []
        let response: OWNGmailWakeHTTPResponse?
        init(status: Int = 200, body: String = #"{"id":"fixture-message"}"#, networkFailure: Bool = false) {
            response = networkFailure ? nil : .init(statusCode: status, body: Data(body.utf8))
        }
        func send(_ request: URLRequest) async throws -> OWNGmailWakeHTTPResponse {
            requests.append(request)
            guard let response else { throw Failure.network }
            return response
        }
        func captured() -> [URLRequest] { requests }
    }

    private static let actorID = String(repeating: "a", count: 24)
    private static let hostID = "11111111-1111-1111-1111-111111111111"
    private static let projectID = "22222222-2222-2222-2222-222222222222"
    private static let routeGemini = "33333333-3333-3333-3333-333333333333"
    private static let routeDot = "44444444-4444-4444-4444-444444444444"
    private static let now = 1000.0

    private static func expect(_ condition: Bool, _ description: String) throws {
        guard condition else { throw Failure.expectation(description) }
    }

    private static func credential(_ index: Int, email: String? = nil, token: String = "dummy-access-token") -> OWNGmailAccessCredential {
        .init(accountID: String(repeating: index == 0 ? "b" : "c", count: 64),
              email: email ?? "fixture\(index)@gmail.com", accessToken: token)
    }

    private static func binding(
        _ route: OWNAgentWakeRoute, account: OWNGmailAccessCredential,
        recipient: String? = nil, host: String = hostID, project: String = projectID,
        routeID: String? = nil, enabled: Bool = true, verifiedOwner: Bool = true,
        verifiedRecipient: Bool = true, verifiedTarget: Bool = true
    ) -> OWNGmailWakeBinding {
        let id = routeID ?? (route == .dotMailSignal ? routeDot : routeGemini)
        return .init(hostID: host, projectID: project, routeID: id, targetID: id,
                     actorID: actorID, route: route, gmailAccountID: account.accountID,
                     gmailAddress: account.email,
                     recipientAddress: recipient ?? (route == .dotMailSignal ? "dot-inbox@example.test" : (route == .geminiInboxMonitor ? account.email : "gemini@google.com")),
                     ownerOptIn: enabled, ownerSenderVerified: verifiedOwner,
                     recipientVerified: verifiedRecipient, targetVerified: verifiedTarget)
    }

    private static func context(
        _ binding: OWNGmailWakeBinding, host: String? = nil, project: String? = nil,
        route: String? = nil, target: String? = nil, actor: String? = nil
    ) -> OWNGmailWakeContext {
        .init(hostID: host ?? binding.hostID, projectID: project ?? binding.projectID,
              routeID: route ?? binding.routeID, targetID: target ?? binding.targetID, actorID: actor ?? binding.actorID)
    }

    private static func prepared(
        _ binding: OWNGmailWakeBinding, taskID: String = String(repeating: "d", count: 32)
    ) throws -> (OWNAgentWakeIntent, OWNAgentWatchdogRecord) {
        let target = OWNAgentWakeTarget(actorID: binding.actorID, targetID: binding.targetID,
            provider: binding.route == .dotMailSignal ? .dotAgent : .geminiAgent,
            capability: binding.route == .dotMailSignal
                ? .dotMailSignal(ownerSenderVerified: true, inboxActive: true)
                : (binding.route == .geminiInboxMonitor
                    ? .geminiInboxMonitor(ownerSenderVerified: true, inboxMonitorConfigured: true)
                    : .geminiEmailNewTask(samePersonalGmailVerified: true)))
        let observation = OWNAgentTaskObservation(taskID: taskID, revision: 7,
            assignedActorID: binding.actorID, claimedActorID: nil, state: .queued, observedAt: now,
            lastProgressAt: 100, verifiedObservation: true)
        let gates = OWNAgentWakeGates(ownerOptIn: true, verifiedTarget: true, sessionLocked: false,
                                      userActive: false, quota: .available, policyAllows: true)
        var record: OWNAgentWatchdogRecord?
        guard case .dispatch(let intent) = OWNAgentWatchdog.evaluate(observation: observation,
              target: target, gates: gates, now: now, record: &record),
              OWNAgentWatchdog.beginDispatch(intentID: intent.id, observation: observation, target: target,
                                             gates: gates, now: now, record: &record),
              let record else { throw Failure.expectation("fixture prepare") }
        return (intent, record)
    }

    private static func decodeMIME(_ request: URLRequest) throws -> String {
        guard let payload = request.httpBody,
              let object = try JSONSerialization.jsonObject(with: payload) as? [String: String],
              Set(object.keys) == ["raw"], let raw = object["raw"],
              !raw.contains("+"), !raw.contains("/"), !raw.contains("=") else { throw Failure.expectation("raw base64url") }
        var standard = raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        standard += String(repeating: "=", count: (4 - standard.count % 4) % 4)
        guard let decoded = Data(base64Encoded: standard), let mime = String(data: decoded, encoding: .utf8) else {
            throw Failure.expectation("MIME decode")
        }
        return mime
    }

    static func routingMatrix() async throws {
        let mock = Mock()
        let transport = OWNGmailWakeTransport(client: mock)
        for index in 0...1 {
            for route in [OWNAgentWakeRoute.dotMailSignal, .geminiEmailNewTask, .geminiInboxMonitor] {
                let sender = credential(index)
                let bound = binding(route, account: sender)
                let character = route == .dotMailSignal ? (index == 0 ? "1" : "2") : (route == .geminiInboxMonitor ? (index == 0 ? "5" : "6") : (index == 0 ? "3" : "4"))
                let (intent, record) = try prepared(bound, taskID: String(repeating: character, count: 32))
                let result = try await transport.send(intent: intent, binding: bound, context: context(bound),
                                                       dispatchRecord: record, credential: sender, now: now)
                try expect(result == .submitted(messageID: "fixture-message") && result.watchdogOutcome == .submitted,
                           "successful transport not labelled submitted")
                let captured = await mock.captured()
                guard let request = captured.last else { throw Failure.expectation("no request") }
                try expect(request.url == OWNGmailWakeTransport.endpoint && request.httpMethod == "POST", "wrong Gmail endpoint")
                try expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer dummy-access-token", "wrong OAuth header")
                let mime = try decodeMIME(request)
                try expect(mime.contains("From: <\(sender.email)>\r\n"), "wrong sender")
                try expect(mime.contains("To: <\(bound.recipientAddress)>\r\n"), "wrong recipient")
                let subject = route == .dotMailSignal ? "[OWN-WAKE]" : (route == .geminiInboxMonitor ? "[OWN-AGENT-WAKE]" : "OWN board task check")
                try expect(mime.contains("Subject: \(subject)\r\n"), "wrong subject")
                try expect(mime.contains("host_id=\(bound.hostID)\r\nroute_id=\(bound.routeID)\r\ntask_id=\(intent.taskID)\r\nrevision=7\r\nintent_id=\(intent.id)\r\n"), "malformed routing metadata")
                try expect(!mime.contains(sender.accessToken) && !mime.contains(sender.accountID) && !mime.contains(bound.projectID),
                           "private metadata leaked")
            }
        }
        let count = await mock.captured().count
        try expect(count == 6, "two-account three-route request count")
    }

    private static func rejects(
        _ expected: OWNGmailWakeTransportError,
        transport: OWNGmailWakeTransport, intent: OWNAgentWakeIntent,
        binding bound: OWNGmailWakeBinding, context: OWNGmailWakeContext,
        record: OWNAgentWatchdogRecord, sender: OWNGmailAccessCredential, at: Double = now
    ) async throws {
        do {
            _ = try await transport.send(intent: intent, binding: bound, context: context,
                                         dispatchRecord: record, credential: sender, now: at)
            throw Failure.expectation("invalid dispatch accepted")
        } catch let actual as OWNGmailWakeTransportError {
            try expect(actual == expected, "unexpected rejection")
        }
    }

    static func guardrailsAndReplay() async throws {
        let mock = Mock()
        let transport = OWNGmailWakeTransport(client: mock)
        let sender = credential(0)
        let valid = binding(.dotMailSignal, account: sender)
        let (intent, record) = try prepared(valid)
        try await rejects(.wrongAccount, transport: transport, intent: intent, binding: valid, context: context(valid),
                          record: record, sender: credential(1))
        try await rejects(.wrongAccount, transport: transport, intent: intent, binding: valid, context: context(valid),
                          record: record, sender: credential(0, email: "not-selected@gmail.com"))
        try await rejects(.wrongAccount, transport: transport, intent: intent, binding: valid, context: context(valid),
                          record: record, sender: credential(0, token: "token\r\nBcc: another@example.test"))
        for bad in [context(valid, host: projectID), context(valid, project: hostID),
                    context(valid, route: routeGemini), context(valid, target: routeGemini),
                    context(valid, actor: "wrong-actor")] {
            try await rejects(.wrongContext, transport: transport, intent: intent, binding: valid, context: bad,
                              record: record, sender: sender)
        }
        for bad in [binding(.dotMailSignal, account: sender, verifiedOwner: false),
                    binding(.dotMailSignal, account: sender, enabled: false),
                    binding(.dotMailSignal, account: sender, verifiedRecipient: false),
                    binding(.dotMailSignal, account: sender, verifiedTarget: false),
                    binding(.dotMailSignal, account: sender, recipient: "dot@example.test\r\nBcc: victim@example.test"),
                    binding(.dotMailSignal, account: sender, recipient: "a..b@example.test"),
                    binding(.dotMailSignal, account: sender, host: "unvalidated-host")] {
            try await rejects(.invalidBinding, transport: transport, intent: intent, binding: bad, context: context(bad),
                              record: record, sender: sender)
        }
        let wrongRecipient = binding(.dotMailSignal, account: sender, recipient: "gemini@google.com")
        try await rejects(.wrongRoute, transport: transport, intent: intent, binding: wrongRecipient,
                          context: context(wrongRecipient), record: record, sender: sender)
        let gemini = binding(.geminiEmailNewTask, account: sender, recipient: "other@example.test")
        let (geminiIntent, geminiRecord) = try prepared(gemini)
        try await rejects(.wrongRoute, transport: transport, intent: geminiIntent, binding: gemini,
                          context: context(gemini), record: geminiRecord, sender: sender)
        for recipient in ["gemini@google.com", "someone-else@gmail.com"] {
            let monitor = binding(.geminiInboxMonitor, account: sender, recipient: recipient)
            let (monitorIntent, monitorRecord) = try prepared(monitor)
            try await rejects(.wrongRoute, transport: transport, intent: monitorIntent, binding: monitor,
                              context: context(monitor), record: monitorRecord, sender: sender)
        }
        let workspace = credential(0, email: "fixture@example.test")
        let workspaceGemini = binding(.geminiEmailNewTask, account: workspace)
        let (workspaceIntent, workspaceRecord) = try prepared(workspaceGemini)
        try await rejects(.wrongRoute, transport: transport, intent: workspaceIntent, binding: workspaceGemini,
                          context: context(workspaceGemini), record: workspaceRecord, sender: workspace)
        let malformed = OWNAgentWakeIntent(id: "bad\r\n", taskID: intent.taskID, revision: intent.revision,
                                           targetID: intent.targetID, actorID: intent.actorID, route: intent.route,
                                           attempt: 1, createdAt: now)
        let malformedRecord = OWNAgentWatchdogRecord(intent: malformed, phase: .dispatching, updatedAt: now,
                                                       retryNotBefore: nil, refusal: nil)
        try await rejects(.dispatchNotPrepared, transport: transport, intent: malformed, binding: valid,
                          context: context(valid), record: malformedRecord, sender: sender)
        var pending = record
        pending.phase = .intent
        try await rejects(.dispatchNotPrepared, transport: transport, intent: intent, binding: valid,
                          context: context(valid), record: pending, sender: sender)
        try await rejects(.dispatchNotPrepared, transport: transport, intent: intent, binding: valid,
                          context: context(valid), record: record, sender: sender, at: now + 31)
        let before = await mock.captured().count
        try expect(before == 0, "rejected dispatch reached network")
        _ = try await transport.send(intent: intent, binding: valid, context: context(valid),
                                     dispatchRecord: record, credential: sender, now: now)
        try await rejects(.duplicateDispatch, transport: transport, intent: intent, binding: valid,
                          context: context(valid), record: record, sender: sender)
        let after = await mock.captured().count
        try expect(after == 1, "replay sent again")
    }

    static func failureSemantics() async throws {
        let sender = credential(0)
        let bound = binding(.dotMailSignal, account: sender)
        let (intent, record) = try prepared(bound)
        let cases: [(Mock, OWNGmailWakeSubmission)] = [
            (Mock(status: 401), .refused(.permission)),
            (Mock(status: 403, body: #"{"error":{"errors":[{"reason":"userRateLimitExceeded"}]}}"#), .refused(.quota)),
            (Mock(status: 429), .refused(.quota)),
            (Mock(status: 400), .refused(.policy)),
            (Mock(status: 302), .unknown),
            (Mock(status: 503), .unknown),
            (Mock(status: 200, body: #"{"id":"malformed id"}"#), .unknown),
            (Mock(networkFailure: true), .unknown)
        ]
        for (mock, expected) in cases {
            let transport = OWNGmailWakeTransport(client: mock)
            let result = try await transport.send(intent: intent, binding: bound, context: context(bound),
                                                   dispatchRecord: record, credential: sender, now: now)
            try expect(result == expected, "wrong failure outcome")
            var watchdogRecord: OWNAgentWatchdogRecord? = record
            if let outcome = result.watchdogOutcome {
                try expect(OWNAgentWatchdog.recordOutcome(intentID: intent.id, outcome: outcome, now: now,
                                                          record: &watchdogRecord), "watchdog outcome not accepted")
                try expect(watchdogRecord?.phase == .refused, "definite rejection must stop")
            } else {
                try expect(watchdogRecord?.phase == .dispatching, "unknown became positive outcome")
            }
            try await rejects(.duplicateDispatch, transport: transport, intent: intent, binding: bound,
                              context: context(bound), record: record, sender: sender)
            let count = await mock.captured().count
            try expect(count == 1, "failure auto-retried")
        }
    }
}

#if canImport(XCTest) && canImport(PortsKiller)
import XCTest
final class OWNGmailWakeTransportTests: XCTestCase {
    func testTwoAccountsThreeRoutesAndExactMIME() async throws {
        try await OWNGmailWakeTransportContractChecks.routingMatrix()
    }
    func testWrongIdentityScopeMalformedHeadersAndReplay() async throws {
        try await OWNGmailWakeTransportContractChecks.guardrailsAndReplay()
    }
    func testDefiniteRefusalVersusUnknownDelivery() async throws {
        try await OWNGmailWakeTransportContractChecks.failureSemantics()
    }
}
#endif
