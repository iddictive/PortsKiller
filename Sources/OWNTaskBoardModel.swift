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
        enum Stage: String, CaseIterable, Decodable, Identifiable, Sendable {
            case backlog
            case inProgress = "in_progress"
            case review
            case blocked
            case done

            var id: String { rawValue }
            var title: String {
                switch self {
                case .backlog: "Backlog"
                case .inProgress: "In Progress"
                case .review: "Needs You"
                case .blocked: "Blocked"
                case .done: "Done"
                }
            }
            var symbol: String {
                switch self {
                case .backlog: "tray"
                case .inProgress: "bolt.circle.fill"
                case .review: "person.crop.circle.badge.checkmark"
                case .blocked: "exclamationmark.octagon"
                case .done: "checkmark.circle.fill"
                }
            }
        }
        enum Priority: String, CaseIterable, Decodable, Identifiable, Sendable {
            case low, normal, high, urgent
            var id: String { rawValue }
            var title: String {
                switch self {
                case .low: "Low"
                case .normal: "Normal"
                case .high: "High"
                case .urgent: "Urgent"
                }
            }
            var sortRank: Int {
                switch self {
                case .urgent: 0
                case .high: 1
                case .normal: 2
                case .low: 3
                }
            }
        }
        struct SessionRecord: Decodable, Equatable, Identifiable, Sendable {
            let id: String
            let provider: String
            let externalSessionID: String?
            let branch: String?
            let worktreeID: String?
            let state: String
            let startedAt: Double
            let updatedAt: Double
            let summary: String?

            enum CodingKeys: String, CodingKey {
                case id, provider, branch, state, summary
                case externalSessionID = "external_session_id"
                case worktreeID = "worktree_id"
                case startedAt = "started_at"
                case updatedAt = "updated_at"
            }
        }
        struct ArtifactsRecord: Decodable, Equatable, Sendable {
            let branch: String?
            let diffStat: String?
            let changedFiles: [String]?
            let verifyStatus: String?
            let summary: String?

            enum CodingKeys: String, CodingKey {
                case branch, summary
                case diffStat = "diff_stat"
                case changedFiles = "changed_files"
                case verifyStatus = "verify_status"
            }
        }

        let id: String
        let revision: Int
        let title: String
        let detail: String
        let status: Status
        let stage: Stage
        let priority: Priority
        let targetProvider: String
        let dependsOn: [String]
        let sessions: [SessionRecord]
        let artifacts: ArtifactsRecord?
        let createdAt: Double
        let updatedAt: Double
        let createdBy: String
        let assignedTo: String?
        let claimedBy: String?
        let leaseUntil: Double?
        let handoffNote: String?
        let completedBy: String?
        let completedAt: Double?
        let comments: [CommentRecord]

        /// A handoff is awaiting owner review, not available for another worker.
        var awaitsReview: Bool { stage == .review || (status == .todo && !(handoffNote ?? "").isEmpty) }

        /// Effective Kanban lane combining explicit stage and live lease status.
        func resolvedStage(now: Double = Date().timeIntervalSince1970) -> Stage {
            if status == .done { return .done }
            if status == .blocked { return .blocked }
            if hasActiveLease(now: now) { return .inProgress }
            if stage == .review || awaitsReview { return .review }
            if stage == .inProgress && !hasActiveLease(now: now) { return .backlog }
            return stage
        }

        struct CommentRecord: Decodable, Equatable, Identifiable, Sendable {
            let id: String
            let author: String
            let createdAt: Double
            let text: String
            let nonce: String

            enum CodingKeys: String, CodingKey {
                case id, author, text, nonce
                case createdAt = "created_at"
            }
        }

        enum CodingKeys: String, CodingKey {
            case id, revision, title, detail, status, comments, stage, priority, sessions, artifacts
            case targetProvider = "target_provider"
            case dependsOn = "depends_on"
            case createdAt = "created_at", updatedAt = "updated_at", createdBy = "created_by"
            case assignedTo = "assigned_to", claimedBy = "claimed_by", leaseUntil = "lease_until"
            case handoffNote = "handoff_note", completedBy = "completed_by", completedAt = "completed_at"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try fields.decode(String.self, forKey: .id)
            revision = try fields.decode(Int.self, forKey: .revision)
            title = try fields.decode(String.self, forKey: .title)
            detail = try fields.decode(String.self, forKey: .detail)
            status = try fields.decode(Status.self, forKey: .status)
            createdAt = try fields.decode(Double.self, forKey: .createdAt)
            updatedAt = try fields.decode(Double.self, forKey: .updatedAt)
            createdBy = try fields.decode(String.self, forKey: .createdBy)
            assignedTo = try fields.decodeIfPresent(String.self, forKey: .assignedTo)
            claimedBy = try fields.decodeIfPresent(String.self, forKey: .claimedBy)
            leaseUntil = try fields.decodeIfPresent(Double.self, forKey: .leaseUntil)
            handoffNote = try fields.decodeIfPresent(String.self, forKey: .handoffNote)
            completedBy = try fields.decodeIfPresent(String.self, forKey: .completedBy)
            completedAt = try fields.decodeIfPresent(Double.self, forKey: .completedAt)
            // Old v1/v2 task snapshots have no comment array. An explicit
            // malformed or null array must not masquerade as an empty thread.
            comments = fields.contains(.comments) ? try fields.decode([CommentRecord].self, forKey: .comments) : []
            if let decodedStage = try fields.decodeIfPresent(Stage.self, forKey: .stage) {
                stage = decodedStage
            } else {
                switch status {
                case .done: stage = .done
                case .blocked: stage = .blocked
                case .claimed: stage = .inProgress
                case .todo: stage = !(handoffNote ?? "").isEmpty ? .review : .backlog
                }
            }
            priority = (try fields.decodeIfPresent(Priority.self, forKey: .priority)) ?? .normal
            targetProvider = (try fields.decodeIfPresent(String.self, forKey: .targetProvider)) ?? "auto"
            dependsOn = (try fields.decodeIfPresent([String].self, forKey: .dependsOn)) ?? []
            sessions = (try fields.decodeIfPresent([SessionRecord].self, forKey: .sessions)) ?? []
            artifacts = try fields.decodeIfPresent(ArtifactsRecord.self, forKey: .artifacts)
        }

        /// Explicit provider targets and dependencies are authoritative for
        /// automatic dispatch. Missing dependencies are not completed work.
        func pendingDependencies(completedIDs: Set<String>) -> Int {
            dependsOn.filter { !completedIDs.contains($0) }.count
        }

        func isWakeEligible(actor: String, completedIDs: Set<String>) -> Bool {
            guard status == .todo, claimedBy == nil, handoffNote == nil,
                  resolvedStage() == .backlog,
                  assignedTo == nil || assignedTo == actor,
                  pendingDependencies(completedIDs: completedIDs) == 0 else { return false }
            // "owner" is an explicit manual target, not the Dot adapter.
            // Existing auto tasks retain their original email-wake behavior.
            return targetProvider == "auto"
                || (actor != "owner" && targetProvider == "cloud:" + actor)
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
    let projectRegistry: OWNProjectRegistryDocument?

    var registry: OWNProjectRegistryDocument { projectRegistry ?? .empty }

    static let maxInvitedClients = 16
    static let maxCommentsPerTask = 32
    static let maxCommentsPerBoard = 128
    static let maxCommentBytes = 1_200

    var commentCount: Int { tasks.reduce(0) { $0 + $1.comments.count } }

    enum CodingKeys: String, CodingKey {
        case version, revision, enabled, tasks
        case updatedAt = "updated_at", projectName = "project_name", clientAlias = "client_alias"
        case clientAliases = "client_aliases"
        case projectRegistry = "project_registry"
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
        projectRegistry = fields.contains(.projectRegistry) ? try fields.decode(OWNProjectRegistryDocument.self, forKey: .projectRegistry) : nil
    }

    func validated(now: Double = Date().timeIntervalSince1970) -> Self? {
        let members = Set(clientAliases)
        guard (version == 1 || version == 2), (0...9_007_199_254_740_991).contains(revision), Self.validTime(updatedAt, now: now),
              projectName.map({ Self.validText($0, limit: 100, allowEmpty: false) }) ?? true,
              !enabled || (projectName != nil && !clientAliases.isEmpty),
              clientAlias == clientAliases.first,
              clientAliases.count <= Self.maxInvitedClients, members.count == clientAliases.count,
              clientAliases.allSatisfy(Self.validAlias),
              version != 1 || clientAliases.count <= 1, tasks.count <= 100,
              commentCount <= Self.maxCommentsPerBoard,
              projectRegistry == nil || (version == 2 && projectRegistry?.validated() != nil) else { return nil }
        var ids = Set<String>()
        var commentIDs = Set<String>()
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
            guard task.comments.count <= Self.maxCommentsPerTask else { return nil }
            var commentNonces = Set<String>()
            for comment in task.comments {
                guard Self.validID(comment.id), commentIDs.insert(comment.id).inserted,
                      Self.validActor(comment.author), Self.validTime(comment.createdAt, now: now),
                      Self.validCommentText(comment.text),
                      comment.text == comment.text.trimmingCharacters(in: .whitespacesAndNewlines),
                      Self.validCommentNonce(comment.nonce),
                      commentNonces.insert(comment.author + ":" + comment.nonce).inserted else { return nil }
            }
        }
        return self
    }

    static func validCommentText(_ text: String) -> Bool {
        validText(text, limit: maxCommentBytes, allowEmpty: false)
    }

    static func validCommentNonce(_ nonce: String) -> Bool {
        validID(nonce) || (nonce.utf8.count == 36 && nonce.range(of: #"^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"#,
                                     options: .regularExpression) != nil)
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

/// Authenticated stable identifiers from the loopback owner endpoint only.
struct OWNTaskBoardIdentity: Decodable, Equatable, Sendable {
    let deviceID: UUID
    let boardID: UUID
    private enum CodingKeys: String, CodingKey { case version; case deviceID = "device_id"; case boardID = "board_id" }
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let version = try fields.decode(Int.self, forKey: .version)
        let device = try fields.decode(String.self, forKey: .deviceID)
        let board = try fields.decode(String.self, forKey: .boardID)
        func canonical(_ raw: String) -> UUID? {
            guard let id = UUID(uuidString: raw), raw == id.uuidString.lowercased(),
                  raw[raw.index(raw.startIndex, offsetBy: 14)] == "4",
                  "89ab".contains(raw[raw.index(raw.startIndex, offsetBy: 19)]) else { return nil }
            return id
        }
        guard version == 1, let deviceID = canonical(device), let boardID = canonical(board), deviceID != boardID else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: fields, debugDescription: "Invalid host identity.")
        }
        self.deviceID = deviceID; self.boardID = boardID
    }
}

private struct OWNTaskBoardResponse: Decodable, Sendable {
    let ok: Bool
    let identity: OWNTaskBoardIdentity?
    let board: OWNTaskBoardDocument?
    let eligibleClients: [OWNTaskBoardClient]?
    let code: String?

    enum CodingKeys: String, CodingKey {
        case ok, board, code, identity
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
    static func call(body: Data? = nil) async throws -> (OWNTaskBoardDocument, [OWNTaskBoardClient], OWNTaskBoardIdentity?) {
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
        // Persisted board is bounded to 512 KiB; the owner response also
        // contains the eligible OAuth client envelope.
        let limit = 640 * 1024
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
        return (board, clients, result.identity)
    }

    static func savedBoard() -> OWNTaskBoardDocument? {
        let url = PortsKillerStorage.macMCPStateDirectory.appendingPathComponent("own_board.json")
        guard let data = PortsKillerStorage.readPrivateFile(url, maxBytes: 512 * 1024, requirePrivateParent: true),
              let decoded = try? JSONDecoder().decode(OWNTaskBoardDocument.self, from: data) else { return nil }
        if let token = OWNLocalBridgeAuth.loadStaticToken() {
            let fields = [decoded.projectName ?? ""] + decoded.tasks.flatMap {
                [$0.title, $0.detail, $0.handoffNote ?? ""] + $0.comments.map(\.text)
            }
            guard !(fields + decoded.registry.privateDisplayFields).contains(where: { $0.contains(token) }) else { return nil }
        }
        return decoded.validated()
    }
}

enum OWNCommentSubmissionResult: Equatable, Sendable {
    case confirmed
    case rejected
    case uncertain
}

/// Drafts and idempotency nonces stay in memory for this app session, including
/// when switching tasks or leaving and returning to the local board. They are
/// never written to preferences, storage or logs.
@MainActor
final class OWNCommentDraftStore: ObservableObject {
    static let shared = OWNCommentDraftStore()

    struct Attempt: Equatable, Sendable {
        let nonce: String
        let text: String
    }

    struct Draft: Equatable, Sendable {
        var text = ""
        var attempt: Attempt?
    }

    @Published private(set) var entries: [String: Draft] = [:]

    func draft(for taskID: String) -> Draft { entries[taskID] ?? Draft() }

    func edit(taskID: String, text: String) {
        var draft = draft(for: taskID)
        // Freeze exactly what was submitted until receipt or definite rejection.
        guard draft.attempt == nil else { return }
        draft.text = text
        if text.isEmpty { entries.removeValue(forKey: taskID) }
        else { entries[taskID] = draft }
    }

    func begin(taskID: String) -> Attempt? {
        var draft = draft(for: taskID)
        if let attempt = draft.attempt { return attempt }
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard OWNTaskBoardDocument.validCommentText(text) else { return nil }
        let attempt = Attempt(nonce: UUID().uuidString.lowercased(), text: text)
        draft.text = text
        draft.attempt = attempt
        entries[taskID] = draft
        return attempt
    }

    func finish(taskID: String, attempt: Attempt, result: OWNCommentSubmissionResult) {
        guard var draft = entries[taskID], draft.attempt == attempt else { return }
        switch result {
        case .confirmed: entries.removeValue(forKey: taskID)
        case .rejected:
            draft.attempt = nil
            entries[taskID] = draft
        case .uncertain: break // explicit Retry must reuse the same nonce/text
        }
    }

    func reconcile(_ board: OWNTaskBoardDocument?) {
        guard let board else { return }
        for task in board.tasks {
            guard let attempt = entries[task.id]?.attempt else { continue }
            if task.comments.contains(where: {
                $0.author == "owner" && $0.nonce == attempt.nonce && $0.text == attempt.text
            }) {
                entries.removeValue(forKey: task.id)
            }
        }
    }
}

@MainActor
final class OWNTaskBoardModel: ObservableObject {
    static let shared = OWNTaskBoardModel()

    @Published private(set) var board: OWNTaskBoardDocument?
    @Published private(set) var identity: OWNTaskBoardIdentity?
    @Published private(set) var clients: [OWNTaskBoardClient] = []
    @Published private(set) var isOnline = false
    @Published private(set) var isLoading = true
    @Published private(set) var isMutating = false
    @Published private(set) var submittingCommentTaskID: String?
    @Published private(set) var error: String?
    @Published private(set) var activity: MCPActivityDocument?
    private var generation = 0
    private var verifiedService = false

    var canMutate: Bool { isOnline && !isMutating && board != nil }

    func poll(serviceRunning: Bool) async {
        verifiedService = serviceRunning
        while !Task.isCancelled {
            await refresh(serviceRunning: serviceRunning)
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
        }
    }

    func refresh(serviceRunning: Bool) async {
        guard !isMutating else { return }
        verifiedService = serviceRunning
        let startGeneration = generation
        let observedActivity = await Task.detached(priority: .utility) {
            MCPActivityStore.read()
        }.value
        if case .available(let document) = observedActivity { activity = document } else { activity = nil }
        // Always attempt authenticated loopback /own/board directly so buttons unlock
        // in <15ms even while secondary launchd/Tailscale probes are still running.
        do {
            let (document, eligible, observedIdentity) = try await OWNTaskBoardLocalAPI.call()
            guard !Task.isCancelled, startGeneration == generation else { return }
            board = document
            clients = eligible
            identity = observedIdentity
            isOnline = true
            isLoading = false
            return
        } catch {
            // No raw network error, body, authorization value, or task text in log/UI.
        }
        let saved = await Task.detached(priority: .utility) { OWNTaskBoardLocalAPI.savedBoard() }.value
        guard !Task.isCancelled, startGeneration == generation else { return }
        board = saved
        clients = []
        identity = nil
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

    func create(
        title: String,
        detail: String,
        priority: OWNTaskBoardDocument.TaskRecord.Priority = .normal,
        targetProvider: String = "auto",
        dependsOn: [String] = [],
        checkoutID: String? = nil
    ) async -> Bool {
        guard let board else { return false }
        var payload: [String: Any] = [
            "action": "create",
            "expected_revision": board.revision,
            "title": title,
            "detail": detail,
            "priority": priority.rawValue,
            "target_provider": targetProvider,
        ]
        if !dependsOn.isEmpty { payload["depends_on"] = dependsOn }
        let beforeIDs = Set(board.tasks.map(\.id))
        guard await mutate(payload) else { return false }
        if let checkoutID, let updated = self.board,
           let created = updated.tasks.first(where: { !beforeIDs.contains($0.id) }),
           let stamp = projectStamp(task: created) {
            _ = await changeCheckout(taskID: created.id, checkoutID: checkoutID, unlink: false, stamp: stamp)
        }
        return true
    }

    struct BulkTaskDraft: Sendable {
        let tempID: String
        let title: String
        let detail: String
        let priority: OWNTaskBoardDocument.TaskRecord.Priority
        let targetProvider: String
        let dependsOn: [String]
    }

    func bulkCreate(tasks: [BulkTaskDraft], checkoutID: String? = nil) async -> Bool {
        guard let board, !tasks.isEmpty else { return false }
        let serialized: [[String: Any]] = tasks.map { item in
            [
                "temp_id": item.tempID,
                "title": item.title,
                "detail": item.detail,
                "priority": item.priority.rawValue,
                "target_provider": item.targetProvider,
                "depends_on": item.dependsOn,
            ]
        }
        var payload: [String: Any] = [
            "action": "bulk_create",
            "expected_revision": board.revision,
            "tasks": serialized,
        ]
        if let checkoutID {
            payload["checkout_id"] = checkoutID
            payload["registry_revision"] = board.registry.revision
        }
        return await mutate(payload)
    }

    func moveStage(task: OWNTaskBoardDocument.TaskRecord, to stage: OWNTaskBoardDocument.TaskRecord.Stage, note: String? = nil) async -> Bool {
        var payload: [String: Any] = [
            "action": "move_stage",
            "task_id": task.id,
            "expected_revision": task.revision,
            "stage": stage.rawValue,
        ]
        if let note { payload["note"] = note }
        return await mutate(payload)
    }

    func setMeta(
        task: OWNTaskBoardDocument.TaskRecord,
        priority: OWNTaskBoardDocument.TaskRecord.Priority? = nil,
        targetProvider: String? = nil,
        dependsOn: [String]? = nil,
        artifacts: [String: Any]? = nil
    ) async -> Bool {
        var payload: [String: Any] = [
            "action": "set_meta",
            "task_id": task.id,
            "expected_revision": task.revision,
        ]
        if let priority { payload["priority"] = priority.rawValue }
        if let targetProvider { payload["target_provider"] = targetProvider }
        if let dependsOn { payload["depends_on"] = dependsOn }
        if let artifacts { payload["artifacts"] = artifacts }
        return await mutate(payload)
    }

    func upsertSession(
        taskID: String,
        sessionID: String? = nil,
        provider: String,
        externalSessionID: String? = nil,
        branch: String? = nil,
        worktreeID: String? = nil,
        state: String,
        summary: String? = nil
    ) async -> Bool {
        var payload: [String: Any] = [
            "action": "upsert_session",
            "task_id": taskID,
            "provider": provider,
            "state": state,
        ]
        if let sessionID { payload["session_id"] = sessionID }
        if let externalSessionID { payload["external_session_id"] = externalSessionID }
        if let branch { payload["branch"] = branch }
        if let worktreeID { payload["worktree_id"] = worktreeID }
        if let summary { payload["summary"] = summary }
        return await mutate(payload)
    }

    func approve(task: OWNTaskBoardDocument.TaskRecord, note: String? = nil) async -> Bool {
        var payload: [String: Any] = [
            "action": "approve",
            "task_id": task.id,
            "expected_revision": task.revision,
        ]
        if let note { payload["note"] = note }
        return await mutate(payload)
    }

    func requestChanges(
        task: OWNTaskBoardDocument.TaskRecord,
        feedback: String,
        targetProvider: String? = nil
    ) async -> Bool {
        var payload: [String: Any] = [
            "action": "request_changes",
            "task_id": task.id,
            "expected_revision": task.revision,
            "nonce": UUID().uuidString.lowercased(),
            "text": feedback,
        ]
        if let targetProvider { payload["target_provider"] = targetProvider }
        return await mutate(payload)
    }

    func canAddComment(to taskID: String) -> Bool {
        guard canMutate, let board, board.version == 2,
              let task = board.tasks.first(where: { $0.id == taskID }) else { return false }
        return task.comments.count < OWNTaskBoardDocument.maxCommentsPerTask
            && board.commentCount < OWNTaskBoardDocument.maxCommentsPerBoard
    }

    /// Append-only and idempotent. A timeout or unconfirmed response does not
    /// consume the draft nonce. The owner may explicitly retry the same text.
    func comment(taskID: String, attempt: OWNCommentDraftStore.Attempt) async -> OWNCommentSubmissionResult {
        guard OWNTaskBoardDocument.validCommentNonce(attempt.nonce),
              OWNTaskBoardDocument.validCommentText(attempt.text),
              attempt.text == attempt.text.trimmingCharacters(in: .whitespacesAndNewlines),
              let board, board.version == 2,
              let task = board.tasks.first(where: { $0.id == taskID }) else { return .rejected }

        if let existing = task.comments.first(where: { $0.author == "owner" && $0.nonce == attempt.nonce }) {
            return existing.text == attempt.text ? .confirmed : .rejected
        }
        guard canMutate else { return .uncertain }
        // Don't block an explicit retry at the capacity boundary: the server
        // checks idempotent nonce replay before its append limits.
        let payload: [String: Any] = ["action": "comment", "task_id": taskID,
                                      "nonce": attempt.nonce, "text": attempt.text]
        guard let body = try? JSONSerialization.data(withJSONObject: payload), body.count <= 32 * 1024 else { return .rejected }
        generation += 1
        isMutating = true
        submittingCommentTaskID = taskID
        defer { submittingCommentTaskID = nil }
        error = nil
        do {
            let (document, eligible, observedIdentity) = try await OWNTaskBoardLocalAPI.call(body: body)
            self.board = document
            clients = eligible
            identity = observedIdentity
            isOnline = true
            isMutating = false
            if confirmedComment(taskID: taskID, attempt: attempt) { return .confirmed }
            // A success response with no matching nonce is not a receipt.
            error = "The bridge did not confirm the comment. Retry the same draft."
            await refresh(serviceRunning: verifiedService)
            if confirmedComment(taskID: taskID, attempt: attempt) {
                error = nil
                return .confirmed
            }
            return .uncertain
        } catch {
            let failure = error as? OWNTaskBoardFailure ?? .failed
            self.error = failure.displayText
            isMutating = false
            await refresh(serviceRunning: verifiedService)
            if confirmedComment(taskID: taskID, attempt: attempt) {
                self.error = nil
                return .confirmed
            }
            // Only an authoritative board read after an explicit rejection
            // can unlock the text for editing without risking a duplicate
            // after an earlier uncertain submission.
            if isOnline {
                switch failure {
                case .invalid, .denied, .conflict: return .rejected
                default: break
                }
            }
            return .uncertain
        }
    }

    private func confirmedComment(taskID: String, attempt: OWNCommentDraftStore.Attempt) -> Bool {
        board?.tasks.first(where: { $0.id == taskID })?.comments.contains(where: {
            $0.author == "owner" && $0.nonce == attempt.nonce && $0.text == attempt.text
        }) == true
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

    func projectStamp(task: OWNTaskBoardDocument.TaskRecord? = nil) -> OWNProjectRevisionStamp? {
        guard let board, board.version == 2 else { return nil }
        return .init(board: board.revision, registry: board.registry.revision, task: task?.revision)
    }

    func registerProject(id: String, name: String, stamp: OWNProjectRevisionStamp) async -> Bool {
        guard OWNProjectRegistryDocument.validUUID(id), OWNProjectRegistryDocument.validName(name),
              projectStamp() == stamp else { return rejectStaleProjectAction() }
        return await mutate(["action": "register_project", "expected_revision": stamp.board,
                             "registry_revision": stamp.registry, "project_id": id, "name": name], receipt: {
            ($0.revision == stamp.board && $0.registry.revision == stamp.registry
             || $0.revision == stamp.board + 1 && $0.registry.revision == stamp.registry + 1)
                && $0.registry.projects[id]?.name == name
        })
    }

    func registerCheckout(id: String, projectID: String, root: String, stamp: OWNProjectRevisionStamp) async -> Bool {
        guard OWNProjectRegistryDocument.validUUID(id), OWNProjectRegistryDocument.validRoot(root),
              board?.registry.projects[projectID] != nil, projectStamp() == stamp else { return rejectStaleProjectAction() }
        return await mutate(["action": "register_checkout", "expected_revision": stamp.board,
                             "registry_revision": stamp.registry, "project_id": projectID, "checkout_id": id, "root": root], receipt: {
            ($0.revision == stamp.board && $0.registry.revision == stamp.registry
             || $0.revision == stamp.board + 1 && $0.registry.revision == stamp.registry + 1)
                && $0.registry.checkouts[id]?.projectID == projectID && $0.registry.checkouts[id]?.root == root
        })
    }

    func changeCheckout(taskID: String, checkoutID: String, unlink: Bool, stamp: OWNProjectRevisionStamp) async -> Bool {
        guard let board, let task = board.tasks.first(where: { $0.id == taskID }), task.status != .claimed,
              board.registry.checkouts[checkoutID] != nil, projectStamp(task: task) == stamp,
              let taskRevision = stamp.task,
              unlink ? board.registry.links[taskID] == checkoutID : board.registry.links[taskID] == nil else { return rejectStaleProjectAction() }
        return await mutate(["action": unlink ? "unlink_checkout" : "attach_checkout", "expected_revision": stamp.board,
                             "registry_revision": stamp.registry, "task_id": taskID, "task_revision": taskRevision,
                             "checkout_id": checkoutID], receipt: {
            $0.revision == stamp.board + 1 && $0.registry.revision == stamp.registry + 1
                && $0.tasks.first(where: { $0.id == taskID })?.revision == taskRevision + 1
                && (unlink ? $0.registry.links[taskID] == nil : $0.registry.links[taskID] == checkoutID)
        })
    }

    private func rejectStaleProjectAction() -> Bool {
        error = "Project association changed. Review the current board before retrying."
        return false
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

    private func mutate(_ payload: [String: Any], receipt: ((OWNTaskBoardDocument) -> Bool)? = nil) async -> Bool {
        guard canMutate, let body = try? JSONSerialization.data(withJSONObject: payload), body.count <= 32 * 1024 else { return false }
        generation += 1
        isMutating = true
        error = nil
        do {
            let (document, eligible, observedIdentity) = try await OWNTaskBoardLocalAPI.call(body: body)
            board = document
            clients = eligible
            identity = observedIdentity
            isOnline = true
            isMutating = false
            if let receipt, !receipt(document) {
                error = "The bridge did not confirm the project change. Review the current board."
                await refresh(serviceRunning: verifiedService)
                return false
            }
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
