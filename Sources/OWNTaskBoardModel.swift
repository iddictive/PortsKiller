import Combine
import Foundation

/// Reads only the static local bridge credential from canonical private storage.
/// Callers may use it for loopback authentication/HMAC identity joins; never
/// expose it in a published model, UI, process arguments, diagnostics or logs.
enum OWNLocalBridgeAuth {
    static func loadStaticToken(from url: URL = PortsKillerStorage.bridgeDirectory.appendingPathComponent(".env")) -> String? {
        guard let data = PortsKillerStorage.readPrivateFile(url, maxBytes: 64 * 1024, requirePrivateParent: true) else {
            return nil
        }
        let key = Array("MCP_AUTH_TOKEN".utf8)
        let prefix = key + [61]
        var result: String?
        for line in data.split(separator: 10) {
            let indentation = { (byte: UInt8) in byte == 32 || byte == 9 }
            var candidate = line.drop(while: indentation)
            let export = Array("export".utf8)
            if candidate.starts(with: export), let next = candidate.dropFirst(export.count).first, indentation(next) {
                candidate = candidate.dropFirst(export.count).drop(while: indentation)
            }
            // Reject malformed/duplicate occurrences instead of guessing dotenv precedence.
            guard candidate.starts(with: key) else { continue }
            guard line.starts(with: prefix), result == nil,
                  let raw = String(data: Data(line.dropFirst(prefix.count)), encoding: .utf8) else { return nil }
            var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let first = value.first, first == "'" || first == "\"" {
                guard value.count >= 2, value.last == first else { return nil }
                value = String(value.dropFirst().dropLast())
            }
            guard (32...512).contains(value.utf8.count), value.utf8.allSatisfy({
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }) else { return nil }
            result = value
        }
        return result
    }
}

struct OWNTaskBoardDocument: Decodable, Equatable, Sendable {
    struct TaskRecord: Decodable, Equatable, Identifiable, Sendable {
        enum Status: String, Decodable, Sendable {
            case todo, claimed, blocked, done
        }
        let id: String
        let revision: Int
        let title: String
        let detail: String
        let status: Status
        let createdAt: Double
        let updatedAt: Double
        let createdBy: String
        let assignedTo: String?
        let claimedBy: String?
        let leaseUntil: Double?
        let handoffNote: String?
        let completedBy: String?
        let completedAt: Double?

        enum CodingKeys: String, CodingKey {
            case id, revision, title, detail, status
            case createdAt = "created_at", updatedAt = "updated_at", createdBy = "created_by"
            case assignedTo = "assigned_to", claimedBy = "claimed_by", leaseUntil = "lease_until"
            case handoffNote = "handoff_note", completedBy = "completed_by", completedAt = "completed_at"
        }

        func hasActiveLease(now: Double = Date().timeIntervalSince1970) -> Bool {
            status == .claimed && claimedBy != nil && (leaseUntil ?? 0) > now
        }
    }

    let version: Int
    let revision: Int
    let updatedAt: Double
    let projectName: String?
    let enabled: Bool
    // Retained wire projection for legacy compatibility. Authorization is
    // based exclusively on the normalized, ordered participant list.
    let clientAlias: String?
    let clientAliases: [String]
    let tasks: [TaskRecord]

    static let maxInvitedClients = 16

    enum CodingKeys: String, CodingKey {
        case version, revision, enabled, tasks
        case updatedAt = "updated_at", projectName = "project_name", clientAlias = "client_alias"
        case clientAliases = "client_aliases"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        version = try fields.decode(Int.self, forKey: .version)
        revision = try fields.decode(Int.self, forKey: .revision)
        updatedAt = try fields.decode(Double.self, forKey: .updatedAt)
        projectName = try fields.decodeIfPresent(String.self, forKey: .projectName)
        enabled = try fields.decode(Bool.self, forKey: .enabled)
        guard fields.contains(.clientAlias) else {
            throw DecodingError.keyNotFound(CodingKeys.clientAlias, .init(codingPath: fields.codingPath, debugDescription: "Missing client alias projection."))
        }
        clientAlias = try fields.decodeIfPresent(String.self, forKey: .clientAlias)
        if version == 1 {
            guard !fields.contains(.clientAliases) else {
                throw DecodingError.dataCorruptedError(forKey: .clientAliases, in: fields, debugDescription: "Invalid legacy participant list.")
            }
            clientAliases = clientAlias.map { [$0] } ?? []
        } else if version == 2 {
            clientAliases = try fields.decode([String].self, forKey: .clientAliases)
        } else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: fields, debugDescription: "Unsupported board version.")
        }
        tasks = try fields.decode([TaskRecord].self, forKey: .tasks)
    }

    func validated(now: Double = Date().timeIntervalSince1970) -> Self? {
        let members = Set(clientAliases)
        guard (version == 1 || version == 2), (0...9_007_199_254_740_991).contains(revision), Self.validTime(updatedAt, now: now),
              projectName.map({ Self.validText($0, limit: 100, allowEmpty: false) }) ?? true,
              !enabled || (projectName != nil && !clientAliases.isEmpty),
              clientAlias == clientAliases.first,
              clientAliases.count <= Self.maxInvitedClients, members.count == clientAliases.count,
              clientAliases.allSatisfy(Self.validAlias),
              version != 1 || clientAliases.count <= 1, tasks.count <= 100 else { return nil }
        var ids = Set<String>()
        for task in tasks {
            guard Self.validID(task.id), ids.insert(task.id).inserted, task.revision >= 1, task.revision <= revision,
                  Self.validText(task.title, limit: 160, allowEmpty: false),
                  Self.validText(task.detail, limit: 1_200, allowEmpty: true),
                  task.handoffNote.map({ Self.validText($0, limit: 1_200, allowEmpty: true) }) ?? true,
                  Self.validTime(task.createdAt, now: now), Self.validTime(task.updatedAt, now: now),
                  task.createdAt <= task.updatedAt,
                  Self.validActor(task.createdBy), task.assignedTo.map(Self.validActor) ?? true,
                  task.claimedBy.map(Self.validActor) ?? true, task.completedBy.map(Self.validActor) ?? true,
                  task.completedAt.map({ Self.validTime($0, now: now) }) ?? true,
                  task.leaseUntil.map({ $0.isFinite && $0 >= 0 && $0 <= now + 7200 }) ?? true else { return nil }
            if task.status == .claimed {
                guard let actor = task.claimedBy, actor == "owner" || members.contains(actor),
                      task.leaseUntil != nil else { return nil }
            } else if task.claimedBy != nil || task.leaseUntil != nil { return nil }
            if let actor = task.assignedTo, actor != "owner", !members.contains(actor) { return nil }
            if task.status == .done {
                guard task.completedBy != nil, task.completedAt != nil else { return nil }
            } else if task.completedBy != nil || task.completedAt != nil { return nil }
        }
        return self
    }

    fileprivate static func validActor(_ text: String) -> Bool { text == "owner" || validAlias(text) }
    fileprivate static func validAlias(_ text: String) -> Bool {
        text.utf8.count == 24 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    fileprivate static func validID(_ text: String) -> Bool {
        text.utf8.count == 32 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    fileprivate static func validText(_ text: String, limit: Int, allowEmpty: Bool) -> Bool {
        text.utf8.count <= limit &&
            (allowEmpty || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) &&
            !text.unicodeScalars.contains {
                CharacterSet.controlCharacters.contains($0) && $0.value != 10 && $0.value != 9
            } &&
            text.range(of: #"(?i)(?:\bbearer\s+\S+|\bauthorization\s*:|\b(?:password|token|secret|api[_ -]?key)\s*[:=]\s*\S+)"#, options: .regularExpression) == nil &&
            text.range(of: #"(?:^|[\s"'])(?:~/(?:\.|Library/)|/(?:Users|home|private|etc|var|tmp|Library|Volumes)(?:/|\b))"#, options: .regularExpression) == nil
    }
    fileprivate static func validTime(_ time: Double, now: Double) -> Bool { time.isFinite && time >= 0 && time <= now + 600 }
}

struct OWNTaskBoardClient: Decodable, Equatable, Identifiable, Sendable {
    let alias: String
    let name: String
    var id: String { alias }

    fileprivate var valid: Bool {
        OWNTaskBoardDocument.validAlias(alias) &&
            OWNTaskBoardDocument.validText(name, limit: 256, allowEmpty: false) &&
            !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }
}

private struct OWNTaskBoardResponse: Decodable, Sendable {
    let ok: Bool
    let board: OWNTaskBoardDocument?
    let eligibleClients: [OWNTaskBoardClient]?
    let code: String?

    enum CodingKeys: String, CodingKey {
        case ok, board, code
        case eligibleClients = "eligible_clients"
    }
}

private enum OWNTaskBoardFailure: Error {
    case unavailable, invalidResponse, conflict, denied, invalid, failed

    var displayText: String {
        switch self {
        case .unavailable: "The local bridge is unavailable. The saved board is read-only."
        case .invalidResponse: "The board response was invalid. Nothing was displayed as live."
        case .conflict: "The board or task changed elsewhere. Check the latest state and try again."
        case .denied: "This action is not permitted in the current task state."
        case .invalid: "The board rejected the request. Check the task fields."
        case .failed: "The bridge did not confirm the change. Check the latest state before retrying."
        }
    }
}

/// Authentication is never sent anywhere but the fixed non-redirecting loopback endpoint.
private final class OWNTaskBoardLocalDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private enum OWNTaskBoardLocalAPI {
    static func call(body: Data? = nil) async throws -> (OWNTaskBoardDocument, [OWNTaskBoardClient]) {
        guard let token = OWNLocalBridgeAuth.loadStaticToken() else { throw OWNTaskBoardFailure.unavailable }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 4
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.connectionProxyDictionary = ["HTTPEnable": false, "HTTPSEnable": false, "SOCKSEnable": false]
        let session = URLSession(configuration: configuration, delegate: OWNTaskBoardLocalDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: URL(string: "http://127.0.0.1:8787/own/board")!)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (bytes, rawResponse): (URLSession.AsyncBytes, URLResponse)
        do { (bytes, rawResponse) = try await session.bytes(for: request) }
        catch { throw OWNTaskBoardFailure.unavailable }
        guard let response = rawResponse as? HTTPURLResponse,
              response.url == request.url else { throw OWNTaskBoardFailure.invalidResponse }
        var data = Data()
        let limit = 256 * 1024
        guard response.expectedContentLength <= Int64(limit) else { throw OWNTaskBoardFailure.invalidResponse }
        do {
            for try await byte in bytes {
                guard data.count < limit else { throw OWNTaskBoardFailure.invalidResponse }
                data.append(byte)
            }
        } catch let failure as OWNTaskBoardFailure { throw failure }
        catch { throw OWNTaskBoardFailure.failed }
        guard let result = try? JSONDecoder().decode(OWNTaskBoardResponse.self, from: data) else {
            throw OWNTaskBoardFailure.invalidResponse
        }
        guard result.ok, (200...299).contains(response.statusCode) else {
            switch result.code {
            case "conflict": throw OWNTaskBoardFailure.conflict
            case "denied": throw OWNTaskBoardFailure.denied
            case "invalid": throw OWNTaskBoardFailure.invalid
            default: throw OWNTaskBoardFailure.failed
            }
        }
        guard let board = result.board?.validated(), let clients = result.eligibleClients,
              clients.count <= 64, clients.allSatisfy(\.valid),
              Set(clients.map(\.alias)).count == clients.count else { throw OWNTaskBoardFailure.invalidResponse }
        return (board, clients)
    }

    static func savedBoard() -> OWNTaskBoardDocument? {
        let url = PortsKillerStorage.macMCPStateDirectory.appendingPathComponent("own_board.json")
        guard let data = PortsKillerStorage.readPrivateFile(url, maxBytes: 256 * 1024, requirePrivateParent: true),
              let decoded = try? JSONDecoder().decode(OWNTaskBoardDocument.self, from: data) else { return nil }
        if let token = OWNLocalBridgeAuth.loadStaticToken() {
            let fields = [decoded.projectName ?? ""] + decoded.tasks.flatMap { [$0.title, $0.detail, $0.handoffNote ?? ""] }
            guard !fields.contains(where: { $0.contains(token) }) else { return nil }
        }
        return decoded.validated()
    }
}

@MainActor
final class OWNTaskBoardModel: ObservableObject {
    @Published private(set) var board: OWNTaskBoardDocument?
    @Published private(set) var clients: [OWNTaskBoardClient] = []
    @Published private(set) var isOnline = false
    @Published private(set) var isLoading = true
    @Published private(set) var isMutating = false
    @Published private(set) var error: String?
    @Published private(set) var activity: MCPActivityDocument?
    private var generation = 0
    private var verifiedService = false

    var canMutate: Bool { verifiedService && isOnline && !isMutating && board != nil }

    func poll(serviceRunning: Bool) async {
        verifiedService = serviceRunning
        if !serviceRunning { isOnline = false }
        while !Task.isCancelled {
            await refresh(serviceRunning: serviceRunning)
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
        }
    }

    func refresh(serviceRunning: Bool) async {
        guard !isMutating else { return }
        let startGeneration = generation
        let observedActivity = await Task.detached(priority: .utility) {
            MCPActivityStore.read()
        }.value
        if case .available(let document) = observedActivity { activity = document } else { activity = nil }
        if serviceRunning {
            do {
                let (document, eligible) = try await OWNTaskBoardLocalAPI.call()
                guard !Task.isCancelled, startGeneration == generation else { return }
                board = document
                clients = eligible
                isOnline = true
                isLoading = false
                return
            } catch {
                // No raw network error, body, authorization value, or task text in log/UI.
            }
        }
        let saved = await Task.detached(priority: .utility) { OWNTaskBoardLocalAPI.savedBoard() }.value
        guard !Task.isCancelled, startGeneration == generation else { return }
        board = saved
        clients = []
        isOnline = false
        isLoading = false
    }

    /// Changing the project/share switch never replaces invitations. Use the
    /// full current participant list with its board revision, not a stale
    /// single-client picker or an invitation draft.
    func configure(project: String, enabled: Bool) async -> Bool {
        guard let board, !enabled || !board.clientAliases.isEmpty else { return false }
        var payload: [String: Any] = ["action": "configure", "expected_revision": board.revision,
                                      "project_name": project, "enabled": enabled]
        if board.version == 2 {
            payload["client_aliases"] = board.clientAliases
        } else {
            // A still-running v1 service supports existing project/share
            // settings only; its sole invitation is preserved unchanged.
            payload["client_alias"] = board.clientAliases.first as Any? ?? NSNull()
        }
        return await mutate(payload)
    }

    func invite(alias: String) async -> Bool {
        guard let board, board.version == 2, board.projectName != nil,
              !board.clientAliases.contains(alias),
              board.clientAliases.count < OWNTaskBoardDocument.maxInvitedClients,
              clients.contains(where: { $0.alias == alias }) else { return false }
        return await mutate(["action": "invite", "expected_revision": board.revision,
                             "client_alias": alias])
    }

    func removeInvite(alias: String) async -> Bool {
        guard let board, board.version == 2, board.clientAliases.contains(alias) else { return false }
        return await mutate(["action": "remove_invite", "expected_revision": board.revision,
                             "client_alias": alias])
    }

    func create(title: String, detail: String) async -> Bool {
        guard let board else { return false }
        return await mutate(["action": "create", "expected_revision": board.revision,
                             "title": title, "detail": detail])
    }

    func action(_ action: String, task: OWNTaskBoardDocument.TaskRecord,
                assignee: String? = nil, note: String? = nil) async -> Bool {
        var request: [String: Any] = [
            "action": action, "task_id": task.id, "expected_revision": task.revision
        ]
        if action == "assign" { request["assignee"] = assignee as Any? ?? NSNull() }
        if let note { request["note"] = note }
        return await mutate(request)
    }

    func actorName(_ actor: String?) -> String {
        guard let actor else { return "Unassigned" }
        if actor == "owner" { return "This Mac (owner)" }
        let suffix = String(actor.prefix(8))
        return "\(clientName(actor) ?? "Client") [\(suffix)]"
    }

    func clientName(_ alias: String) -> String? {
        clients.first(where: { $0.alias == alias })?.name
            ?? activity?.clients.first(where: { $0.id == alias })?.name
    }

    func isEligible(_ alias: String) -> Bool {
        clients.contains { $0.alias == alias }
    }

    private func mutate(_ payload: [String: Any]) async -> Bool {
        guard canMutate, let body = try? JSONSerialization.data(withJSONObject: payload), body.count <= 32 * 1024 else { return false }
        generation += 1
        isMutating = true
        error = nil
        do {
            let (document, eligible) = try await OWNTaskBoardLocalAPI.call(body: body)
            board = document
            clients = eligible
            isOnline = true
            isMutating = false
            return true
        } catch {
            self.error = (error as? OWNTaskBoardFailure ?? .failed).displayText
            isMutating = false
            // Never auto-retry a mutation. Refresh and let the owner decide.
            await refresh(serviceRunning: verifiedService)
            return false
        }
    }
}
