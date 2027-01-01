import Foundation

/// Ephemeral projection of a verified owner-managed route. This is not a second
/// registry; construct it only after resolving the canonical device, board,
/// OAuth account and agent profile. The transport never selects a fallback.
struct OWNGmailWakeBinding: Sendable {
    let hostID: String
    let projectID: String
    let routeID: String
    let targetID: String
    let actorID: String
    let route: OWNAgentWakeRoute
    let gmailAccountID: String
    let gmailAddress: String
    let recipientAddress: String
    let ownerOptIn: Bool
    let ownerSenderVerified: Bool
    let recipientVerified: Bool
    let targetVerified: Bool
}

/// Current, independently resolved device/project/participant identity. Do not
/// populate this from untrusted email content or the wake intent itself.
struct OWNGmailWakeContext: Sendable {
    let hostID: String
    let projectID: String
    let routeID: String
    let targetID: String
    let actorID: String
}

enum OWNGmailWakeTransportError: Error, Equatable {
    case invalidBinding
    case wrongAccount
    case wrongRoute
    case wrongContext
    case dispatchNotPrepared
    case duplicateDispatch
    case dispatchBudgetExhausted
}

enum OWNGmailWakeSubmission: Equatable, Sendable {
    /// Gmail accepted the message; NOT delivery or Board/provider acknowledgement.
    case submitted(messageID: String)
    /// Explicit Gmail rejection. Never automatically retry this revision.
    case refused(OWNAgentWakeRefusal)
    /// The request may have been accepted. Remain dispatching/uncertain; no retry.
    case unknown

    var watchdogOutcome: OWNAgentWakeOutcome? {
        switch self {
        case .submitted: .submitted
        case .refused(let reason): .refused(reason)
        case .unknown: nil
        }
    }
}

/// Test seam for one HTTP submission. Only the typed caller may construct the
/// request, and only the production adapter knows the fixed Gmail endpoint.
struct OWNGmailWakeHTTPResponse: Sendable {
    let statusCode: Int
    let body: Data
}

protocol OWNGmailWakeHTTPClient: Sendable {
    func send(_ request: URLRequest) async throws -> OWNGmailWakeHTTPResponse
}

private final class OWNGmailWakeNoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct OWNGmailWakeURLSessionClient: OWNGmailWakeHTTPClient {
    private enum Failure: Error { case invalidResponse }
    func send(_ request: URLRequest) async throws -> OWNGmailWakeHTTPResponse {
        guard request.url == OWNGmailWakeTransport.endpoint, request.httpMethod == "POST" else {
            throw Failure.invalidResponse
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration, delegate: OWNGmailWakeNoRedirectDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == request.url,
              http.expectedContentLength <= Int64(OWNGmailWakeTransport.maximumResponseBytes) else {
            throw Failure.invalidResponse
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < OWNGmailWakeTransport.maximumResponseBytes else { throw Failure.invalidResponse }
            data.append(byte)
        }
        return .init(statusCode: http.statusCode, body: data)
    }
}

/// One live transport instance per owner coordinator, serializing the replay
/// guard. Persist the watchdog's dispatching record before invoking this method.
/// The in-memory replay set is defense-in-depth; a restarted app must not
/// redispatch a durable .dispatching record simply because its set is empty.
actor OWNGmailWakeTransport {
    static let endpoint = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages/send")!
    static let maximumResponseBytes = 64 * 1024
    static let officialGeminiRecipient = "gemini@google.com"
    private static let dispatchFreshness: Double = 30

    private let client: any OWNGmailWakeHTTPClient
    private var attempted = Set<String>()

    init() { client = OWNGmailWakeURLSessionClient() }
    init(client: any OWNGmailWakeHTTPClient) { self.client = client }

    func send(
        intent: OWNAgentWakeIntent,
        binding: OWNGmailWakeBinding,
        context: OWNGmailWakeContext,
        dispatchRecord: OWNAgentWatchdogRecord,
        credential: OWNGmailAccessCredential,
        now: Double = Date().timeIntervalSince1970
    ) async throws -> OWNGmailWakeSubmission {
        guard binding.ownerOptIn, binding.ownerSenderVerified, binding.recipientVerified, binding.targetVerified,
              [binding.hostID, binding.projectID, binding.routeID].allSatisfy({ UUID(uuidString: $0) != nil }),
              binding.targetID == binding.routeID,
              (Self.validHex(binding.actorID, count: 24) || (binding.route == .dotMailSignal && binding.actorID == "owner")),
              Self.validHex(binding.gmailAccountID, count: 64),
              Self.validHex(intent.taskID, count: 32),
              Self.validEmail(binding.gmailAddress), Self.validEmail(binding.recipientAddress) else {
            throw OWNGmailWakeTransportError.invalidBinding
        }
        guard Self.validEmail(credential.email),
              credential.accountID == binding.gmailAccountID,
              credential.email.lowercased() == binding.gmailAddress.lowercased(),
              Self.validBearer(credential.accessToken) else {
            throw OWNGmailWakeTransportError.wrongAccount
        }
        guard binding.route == intent.route,
              binding.targetID == intent.targetID, binding.actorID == intent.actorID,
              intent.route == .geminiEmailNewTask || intent.route == .geminiInboxMonitor || intent.route == .dotMailSignal else {
            throw OWNGmailWakeTransportError.wrongRoute
        }
        guard context.hostID == binding.hostID, context.projectID == binding.projectID,
              context.routeID == binding.routeID, context.targetID == binding.targetID,
              context.actorID == binding.actorID else {
            throw OWNGmailWakeTransportError.wrongContext
        }
        guard dispatchRecord.intent == intent, dispatchRecord.phase == .dispatching,
              dispatchRecord.refusal == nil, intent.revision >= 0, intent.revision <= 9_007_199_254_740_991,
              (1...OWNAgentWatchdog.maximumAttempts).contains(intent.attempt),
              intent.id == "\(intent.taskID):\(intent.revision):\(intent.attempt)",
              now.isFinite, now >= 0, now <= 253_402_300_799, intent.createdAt.isFinite, intent.createdAt >= 0,
              dispatchRecord.updatedAt.isFinite, dispatchRecord.updatedAt >= intent.createdAt,
              now >= dispatchRecord.updatedAt, now - dispatchRecord.updatedAt <= Self.dispatchFreshness else {
            throw OWNGmailWakeTransportError.dispatchNotPrepared
        }

        let subject: String
        let preamble: String
        let to: String
        switch intent.route {
        case .geminiEmailNewTask:
            // Email with Gemini is an official new-task route. A Workspace
            // identity or any arbitrary recipient must not be substituted.
            let domain = credential.email.split(separator: "@").last?.lowercased()
            guard domain == "gmail.com" || domain == "googlemail.com",
                  binding.recipientAddress == Self.officialGeminiRecipient else {
                throw OWNGmailWakeTransportError.wrongRoute
            }
            to = Self.officialGeminiRecipient
            subject = "OWN board task check"
            preamble = "New task: check the OWN task board on the configured host. Read the current assigned task and verify the task identifier and revision. If they do not match, do nothing. After completing or handing off the verified task, continue with another eligible Board task already assigned to this client or unassigned, if the existing scope and quota permit. Claim each exact revision, skip blocked and review-needed tasks, and stop when no eligible work remains. Do not bypass approvals or resume a paused session."
        case .geminiInboxMonitor:
            // The owner-configured existing Agent monitor watches self-mail.
            // Never substitute Email with Gemini or an arbitrary recipient.
            guard ["gmail.com", "googlemail.com"].contains(credential.email.split(separator: "@").last?.lowercased() ?? ""),
                  binding.recipientAddress.caseInsensitiveCompare(credential.email) == .orderedSame else {
                throw OWNGmailWakeTransportError.wrongRoute
            }
            to = credential.email
            subject = OWNWakeProvider.geminiMonitorSubject
            preamble = "OWN board poll"
        case .dotMailSignal:
            guard binding.recipientAddress.lowercased() != Self.officialGeminiRecipient,
                  binding.recipientAddress.lowercased() != credential.email.lowercased() else {
                throw OWNGmailWakeTransportError.wrongRoute
            }
            to = binding.recipientAddress
            subject = "[OWN-WAKE]"
            preamble = "OWN board poll"
        case .managedCLIResume:
            throw OWNGmailWakeTransportError.wrongRoute
        }

        // Every body line is fixed text or an independently validated opaque
        // identifier. No user-provided subject, note, prompt, repo path or task text.
        let body = [
            preamble,
            "host_id=\(binding.hostID)",
            "route_id=\(binding.routeID)",
            "task_id=\(intent.taskID)",
            "revision=\(intent.revision)",
            "intent_id=\(intent.id)"
        ].joined(separator: "\r\n")
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = TimeZone(secondsFromGMT: 0)
        date.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        let mime = [
            "From: <\(credential.email)>", "To: <\(to)>", "Subject: \(subject)",
            "Date: \(date.string(from: Date(timeIntervalSince1970: now)))",
            "MIME-Version: 1.0", "Content-Type: text/plain; charset=UTF-8",
            "Content-Transfer-Encoding: 7bit", "", body, ""
        ].joined(separator: "\r\n")
        let raw = Data(mime.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let payload = try JSONEncoder().encode(RawMessage(raw: raw))
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = payload

        // Fail closed on replay and on a bounded in-memory set instead of
        // evicting old attempts. The durable watchdog is authoritative across launch.
        guard !Task.isCancelled else { throw OWNGmailWakeTransportError.dispatchNotPrepared }
        let key = intent.id
        guard !attempted.contains(key) else { throw OWNGmailWakeTransportError.duplicateDispatch }
        guard attempted.count < 4_096 else { throw OWNGmailWakeTransportError.dispatchBudgetExhausted }
        attempted.insert(key)

        do {
            let response = try await client.send(request)
            guard response.body.count <= Self.maximumResponseBytes else { return .unknown }
            return Self.classify(response)
        } catch {
            // Do not leak URLSession error userInfo, request headers, response
            // body or email addresses; transport loss is not proof of nonacceptance.
            return .unknown
        }
    }

    private struct RawMessage: Encodable { let raw: String }
    private struct GmailAccepted: Decodable { let id: String }
    private struct GmailErrorEnvelope: Decodable {
        struct Detail: Decodable { let reason: String? }
        struct ErrorBody: Decodable { let errors: [Detail]? }
        let error: ErrorBody
    }

    private static func classify(_ response: OWNGmailWakeHTTPResponse) -> OWNGmailWakeSubmission {
        // Success requires a real Gmail Message id; no optimistic success from HTTP alone.
        if (200...299).contains(response.statusCode) {
            guard let accepted = try? JSONDecoder().decode(GmailAccepted.self, from: response.body),
                  validID(accepted.id) else { return .unknown }
            return .submitted(messageID: accepted.id)
        }
        switch response.statusCode {
        case 400: return .refused(.policy)
        case 401, 404: return .refused(.permission)
        case 429: return .refused(.quota)
        case 403:
            let reasons = (try? JSONDecoder().decode(GmailErrorEnvelope.self, from: response.body))?
                .error.errors?.compactMap(\.reason) ?? []
            let quotaReasons: Set<String> = ["rateLimitExceeded", "userRateLimitExceeded", "dailyLimitExceeded",
                                             "dailyLimitExceededUnreg", "mailRateLimitExceeded", "quotaExceeded"]
            return reasons.contains(where: quotaReasons.contains) ? .refused(.quota) : .refused(.policy)
        default:
            // 3xx, timeout, 5xx and unexpected/malformed responses cannot prove
            // non-delivery. Never retry an uncertain Gmail send automatically.
            return .unknown
        }
    }

    private static func validHex(_ value: String, count: Int) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func validID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private static func validEmail(_ value: String) -> Bool {
        guard value.utf8.count <= 254 else { return false }
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[0].utf8.count <= 64,
              !parts[0].hasPrefix("."), !parts[0].hasSuffix("."), !parts[0].contains(".."),
              parts[0].utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                      || $0 == 45 || $0 == 95 || $0 == 46 || $0 == 43
              }) else { return false }
        let labels = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        return labels.count >= 2 && labels.allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0)
                    || (97...122).contains($0) || $0 == 45 }
        }
    }

    private static func validBearer(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 8_192 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                || [45, 95, 46, 126, 43, 47, 61].contains($0)
        }
    }
}
