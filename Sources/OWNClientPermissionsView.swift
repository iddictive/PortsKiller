import AppKit
import Combine
import Foundation
import SwiftUI

private typealias ClientPermissionState<Value> = SwiftUI.State<Value>

enum OWNClientPermissionCapability: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case metadata
    case fileRead = "file_read"
    case fileWrite = "file_write"
    case trash
    case commands, agy, browser
    case nativeGUI = "native_gui"

    var id: Self { self }
    static let editable: [Self] = [.metadata, .fileRead, .fileWrite, .trash]
    var label: String {
        switch self {
        case .metadata: "System metadata"
        case .fileRead: "Read files"
        case .fileWrite: "Write files"
        case .trash: "Move to Trash"
        case .commands: "Commands"
        case .agy: "Antigravity CLI"
        case .browser: "Browser"
        case .nativeGUI: "Native GUI"
        }
    }

    var needsRoot: Bool {
        switch self {
        case .fileRead, .fileWrite, .trash, .commands, .agy: true
        default: false
        }
    }
}

struct OWNClientPolicySnapshot: Equatable, Sendable {
    struct Client: Decodable, Equatable, Identifiable, Sendable {
        let alias: String
        let name: String
        let connected: Bool?
        var id: String { alias }
    }

    struct Grant: Decodable, Equatable, Sendable {
        struct GUI: Decodable, Equatable, Sendable {
            let targetID: String
            let sessionID: String
            let mode: String
            let expiresAt: Double
            let remaining: Int?
            enum CodingKeys: String, CodingKey {
                case targetID = "target_id", sessionID = "session_id", expiresAt = "expires_at"
                case mode, remaining
            }
        }

        let expiresAt: Double
        let capabilities: [OWNClientPermissionCapability]
        let roots: [String: [String]]
        let gui: GUI?
        enum CodingKeys: String, CodingKey {
            case expiresAt = "expires_at"
            case capabilities, roots, gui
        }

        fileprivate var valid: Bool {
            guard OWNClientPolicySnapshot.validTime(expiresAt),
                  !capabilities.isEmpty, Set(capabilities).count == capabilities.count,
                  Set(roots.keys) == Set(capabilities.filter(\.needsRoot).map(\.rawValue)),
                  roots.values.allSatisfy({ values in
                      !values.isEmpty && values.count <= 32 && Set(values).count == values.count
                          && values.allSatisfy(OWNClientPolicySnapshot.validRootText)
                  }) else { return false }
            if let gui {
                guard capabilities.contains(.nativeGUI), OWNClientPolicySnapshot.validOpaqueID(gui.targetID),
                      OWNClientPolicySnapshot.validOpaqueID(gui.sessionID),
                      OWNClientPolicySnapshot.validTime(gui.expiresAt), gui.expiresAt <= expiresAt else { return false }
                if gui.mode == "once" { return gui.remaining == 0 || gui.remaining == 1 }
                return gui.mode == "session" && gui.remaining == nil
            }
            return !capabilities.contains(.nativeGUI)
        }

        var uniqueRoots: [String] { Set(roots.values.flatMap { $0 }).sorted() }
    }

    struct Policy: Decodable, Equatable, Sendable {
        let version: Int
        let revision: Int
        let grants: [String: Grant]
    }

    struct Participant: Identifiable, Equatable, Sendable {
        let alias: String
        let name: String
        let eligible: Bool
        let connected: Bool
        let legacy: Bool
        let grant: Grant?
        var id: String { alias }
    }

    let policy: Policy
    let eligibleClients: [Client]
    let legacyAlias: String?
    let supported: [OWNClientPermissionCapability]
    let hostRoots: [String]
    let boardRevision: Int?
    let boardMembers: [String]
    let boardEnabled: Bool

    var participants: [Participant] {
        let byAlias = Dictionary(uniqueKeysWithValues: eligibleClients.map { ($0.alias, $0) })
        var order = eligibleClients.map(\.alias)
        for alias in policy.grants.keys.sorted() where !order.contains(alias) { order.append(alias) }
        for alias in boardMembers where !order.contains(alias) { order.append(alias) }
        return order.map { alias in
            Participant(alias: alias, name: byAlias[alias]?.name ?? "OAuth client",
                        eligible: byAlias[alias] != nil, connected: byAlias[alias]?.connected ?? false, legacy: alias == legacyAlias,
                        grant: policy.grants[alias])
        }
    }

    func validated() -> Self? {
        guard policy.version == 1, (0...9_007_199_254_740_991).contains(policy.revision),
              policy.grants.count <= 64,
              policy.grants.allSatisfy({ Self.validAlias($0.key) && $0.value.valid }),
              eligibleClients.count <= 64, Set(eligibleClients.map(\.alias)).count == eligibleClients.count,
              eligibleClients.allSatisfy({ Self.validAlias($0.alias) && Self.validLabel($0.name) }),
              legacyAlias.map(Self.validAlias) ?? true,
              boardRevision.map({ $0 >= 0 }) ?? true, boardMembers.count <= 16,
              Set(boardMembers).count == boardMembers.count, boardMembers.allSatisfy(Self.validAlias),
              Set(supported).count == supported.count,
              Set(supported).isSubset(of: Set(OWNClientPermissionCapability.editable)),
              hostRoots.count <= 32, Set(hostRoots).count == hostRoots.count,
              hostRoots.allSatisfy(Self.validRootText) else { return nil }
        return self
    }

    static func validAlias(_ text: String) -> Bool {
        text.utf8.count == 24 && text.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    private static func validLabel(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf8.count <= 256
            && !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            && text.range(of: #"(?i)(?:\bbearer\s+\S+|\bauthorization\s*:|\b(?:password|token|secret|api[_ -]?key)\s*[:=]\s*\S+)"#,
                          options: .regularExpression) == nil
    }

    fileprivate static func validOpaqueID(_ text: String) -> Bool {
        (1...128).contains(text.utf8.count) && text.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    fileprivate static func validTime(_ value: Double) -> Bool {
        value.isFinite && value >= 0 && value <= Date.distantFuture.timeIntervalSince1970
    }

    static func validRootText(_ text: String) -> Bool {
        text.hasPrefix("/") && text != "/" && text.utf8.count <= 4096
            && !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            && URL(fileURLWithPath: text, isDirectory: true).standardizedFileURL.path == text
    }

    /// Native picker chooses a single exact folder, never a wildcard or
    /// implicit parent. The server remains the authoritative policy validator.
    func verifiedRoot(_ raw: String, fileManager: FileManager = .default) -> Bool {
        guard Self.validRootText(raw) else { return false }
        let url = URL(fileURLWithPath: raw, isDirectory: true)
        guard url.resolvingSymlinksInPath().path == raw,
              hostRoots.contains(where: { Self.within(raw, root: $0) }) else { return false }
        var directory: ObjCBool = false
        guard fileManager.fileExists(atPath: raw, isDirectory: &directory), directory.boolValue else { return false }
        let home = fileManager.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        guard Self.within(raw, root: home.path), raw != home.path else { return false }
        let protected = [PortsKillerStorage.bridgeDirectory, PortsKillerStorage.macMCPStateDirectory]
            + [".gemini-remote", ".ssh", ".config", "Library", ".gemini", ".antigravity", ".local", ".aws", ".gnupg", ".Trash"]
            .map { home.appendingPathComponent($0, isDirectory: true) }
        let candidate = raw.lowercased()
        return !protected.contains { item in
            let path = item.resolvingSymlinksInPath().path.lowercased()
            return Self.within(candidate, root: path) || Self.within(path, root: candidate)
        }
    }

    private static func within(_ path: String, root: String) -> Bool {
        path == root || path.hasPrefix(root + "/")
    }
}

struct OWNClientPolicyResponse: Decodable, Sendable {
    let ok: Bool
    let policy: OWNClientPolicySnapshot.Policy?
    let eligibleClients: [OWNClientPolicySnapshot.Client]?
    let legacyAlias: String?
    let supported: [OWNClientPermissionCapability]?
    let hostRoots: [String]?
    let code: String?
    let boardRevision: Int?
    let boardMembers: [String]?
    let boardEnabled: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, policy, code
        case eligibleClients = "eligible_clients", legacyAlias = "legacy_client_alias"
        case supported = "supported_capabilities", hostRoots = "host_roots"
        case boardRevision = "board_revision", boardMembers = "board_members", boardEnabled = "board_enabled"
    }

    var snapshot: OWNClientPolicySnapshot? {
        guard ok, let policy, let eligibleClients, let supported, let hostRoots else { return nil }
        return OWNClientPolicySnapshot(policy: policy, eligibleClients: eligibleClients,
                                       legacyAlias: legacyAlias, supported: supported, hostRoots: hostRoots,
                                       boardRevision: boardRevision, boardMembers: boardMembers ?? [], boardEnabled: boardEnabled ?? false).validated()
    }
}

enum OWNClientPermissionDuration: Int, CaseIterable, Identifiable {
    case fifteenMinutes = 900
    case oneHour = 3600
    case oneDay = 86400
    case oneWeek = 604800
    var id: Self { self }
    var label: String {
        switch self {
        case .fifteenMinutes: "15 min"
        case .oneHour: "1 hour"
        case .oneDay: "1 day"
        case .oneWeek: "7 days"
        }
    }
}

struct OWNClientPolicyGrantDraft: Identifiable {
    let id = UUID()
    let alias: String
    let name: String
    let expectedRevision: Int
    var capabilities: Set<OWNClientPermissionCapability> = []
    var root: String?
    var duration: OWNClientPermissionDuration = .oneHour

    var needsRoot: Bool { capabilities.contains(where: \.needsRoot) }
    var orderedCapabilities: [OWNClientPermissionCapability] {
        OWNClientPermissionCapability.editable.filter { capabilities.contains($0) }
    }

    func valid(in snapshot: OWNClientPolicySnapshot) -> Bool {
        guard expectedRevision == snapshot.policy.revision,
              alias != snapshot.legacyAlias, snapshot.eligibleClients.contains(where: { $0.alias == alias }),
              !capabilities.isEmpty, capabilities.isSubset(of: Set(snapshot.supported)),
              capabilities.isSubset(of: Set(OWNClientPermissionCapability.editable)),
              !capabilities.contains(.trash) || capabilities.contains(.fileWrite) else { return false }
        if needsRoot { return root.map { snapshot.verifiedRoot($0) } == true }
        return true
    }

    func payload(in snapshot: OWNClientPolicySnapshot, now: Double = Date().timeIntervalSince1970) -> [String: Any]? {
        guard valid(in: snapshot), now.isFinite, now >= 0 else { return nil }
        var roots: [String: [String]] = [:]
        if let root, needsRoot {
            for capability in orderedCapabilities where capability.needsRoot { roots[capability.rawValue] = [root] }
        }
        return ["action": "set", "alias": alias, "expected_revision": expectedRevision,
                "capabilities": orderedCapabilities.map(\.rawValue), "roots": roots,
                "expires_at": now + Double(duration.rawValue)]
    }
}

private enum OWNClientPolicyFailure: Error {
    case unavailable, invalidResponse, refused(String?)

    var message: String {
        switch self {
        case .unavailable: "The verified local bridge is unavailable. No policy change was confirmed."
        case .invalidResponse: "The bridge returned an invalid policy. No access change was confirmed."
        case .refused(let code):
            switch code {
            case "conflict": "The policy changed elsewhere. Review the refreshed permissions before retrying."
            case "legacy_local_config": "Legacy compatibility is managed in local runtime configuration, not here."
            case "unsupported_capability", "invalid_capability": "One of these rights is not enabled or enforced on this host."
            case "invalid_root": "Choose an exact permitted folder. Private or symlinked locations are not allowed."
            case "invalid_expiry": "Choose a valid, bounded expiration."
            case "denied": "The owner request or client alias was not authorized."
            default: "The bridge did not confirm the policy change. Refresh before retrying."
            }
        }
    }
}

private final class OWNClientPolicyLoopbackDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private enum OWNClientPolicyLocalAPI {
    static func call(body: Data? = nil) async throws -> OWNClientPolicySnapshot {
        guard let token = OWNLocalBridgeAuth.loadStaticToken() else { throw OWNClientPolicyFailure.unavailable }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 5
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.connectionProxyDictionary = ["HTTPEnable": false, "HTTPSEnable": false, "SOCKSEnable": false]
        let session = URLSession(configuration: config, delegate: OWNClientPolicyLoopbackDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: URL(string: "http://127.0.0.1:8787/own/client-policy")!)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            guard body.count <= 32 * 1024 else { throw OWNClientPolicyFailure.invalidResponse }
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (bytes, rawResponse): (URLSession.AsyncBytes, URLResponse)
        do { (bytes, rawResponse) = try await session.bytes(for: request) }
        catch { throw OWNClientPolicyFailure.unavailable }
        // 256 KiB policy file plus bounded lists of aliases and host roots.
        let limit = 512 * 1024
        guard let response = rawResponse as? HTTPURLResponse, response.url == request.url,
              response.expectedContentLength <= Int64(limit) else { throw OWNClientPolicyFailure.invalidResponse }
        var data = Data()
        do {
            for try await byte in bytes {
                guard data.count < limit else { throw OWNClientPolicyFailure.invalidResponse }
                data.append(byte)
            }
        } catch let failure as OWNClientPolicyFailure { throw failure }
        catch { throw OWNClientPolicyFailure.unavailable }
        guard let envelope = try? JSONDecoder().decode(OWNClientPolicyResponse.self, from: data) else {
            throw OWNClientPolicyFailure.invalidResponse
        }
        guard envelope.ok, (200...299).contains(response.statusCode) else {
            throw OWNClientPolicyFailure.refused(envelope.code)
        }
        guard let snapshot = envelope.snapshot else { throw OWNClientPolicyFailure.invalidResponse }
        return snapshot
    }
}

@MainActor
final class OWNClientPermissionsModel: ObservableObject {
    @Published private(set) var snapshot: OWNClientPolicySnapshot?
    @Published private(set) var isOnline = false
    @Published private(set) var isLoading = true
    @Published private(set) var isMutating = false
    @Published private(set) var notice: String?
    private var verifiedService = false
    private var generation = 0
    private var refreshing = false

    var canMutate: Bool { verifiedService && isOnline && !isMutating && snapshot != nil }

    func poll(serviceRunning: Bool) async {
        verifiedService = serviceRunning
        if !serviceRunning { isOnline = false; isLoading = false }
        while !Task.isCancelled {
            await refresh()
            do { try await Task.sleep(for: .seconds(8)) }
            catch { return }
        }
    }

    func refresh() async {
        guard !isMutating, !refreshing else { return }
        guard verifiedService else {
            isOnline = false
            isLoading = false
            return
        }
        refreshing = true
        let observed = generation
        defer { refreshing = false }
        do {
            let latest = try await OWNClientPolicyLocalAPI.call()
            guard !Task.isCancelled, observed == generation, verifiedService else { return }
            snapshot = latest
            isOnline = true
        } catch {
            guard observed == generation, !Task.isCancelled else { return }
            isOnline = false
        }
        isLoading = false
    }

    func grant(_ draft: OWNClientPolicyGrantDraft) async -> Bool {
        guard canMutate, let snapshot, let payload = draft.payload(in: snapshot) else {
            notice = "The selection or policy is no longer current. Refresh and review before granting."
            return false
        }
        return await mutate(payload)
    }

    func revoke(alias: String, expectedRevision: Int) async -> Bool {
        guard canMutate, let snapshot, expectedRevision == snapshot.policy.revision,
              alias != snapshot.legacyAlias, snapshot.policy.grants[alias] != nil,
              OWNClientPolicySnapshot.validAlias(alias) else {
            notice = "The saved grant is no longer current. Refresh before revoking."
            return false
        }
        return await mutate(["action": "revoke", "alias": alias, "expected_revision": expectedRevision])
    }

    func changeBoard(alias: String, enabled: Bool, snapshot: OWNClientPolicySnapshot) async -> Bool {
        guard canMutate, self.snapshot == snapshot, let boardRevision = snapshot.boardRevision else { return false }
        return await mutate(["action": "board_access", "alias": alias, "enabled": enabled,
                             "expected_revision": snapshot.policy.revision, "board_revision": boardRevision])
    }

    func disconnect(alias: String, policyRevision: Int, boardRevision: Int) async -> Bool {
        guard canMutate, let snapshot, snapshot.policy.revision == policyRevision,
              snapshot.boardRevision == boardRevision else { return false }
        return await mutate(["action": "disconnect", "alias": alias,
                             "expected_revision": policyRevision, "board_revision": boardRevision])
    }

    private static func confirmed(_ payload: [String: Any], in snapshot: OWNClientPolicySnapshot) -> Bool {
        guard let alias = payload["alias"] as? String, let action = payload["action"] as? String,
              let revision = payload["expected_revision"] as? Int else { return false }
        if action == "disconnect" {
            return !snapshot.eligibleClients.contains(where: { $0.alias == alias }) && !snapshot.boardMembers.contains(alias)
                && snapshot.policy.grants[alias] == nil && snapshot.legacyAlias != alias
        }
        if action == "board_access", let enabled = payload["enabled"] as? Bool {
            return snapshot.boardMembers.contains(alias) == enabled
        }
        guard snapshot.policy.revision == revision + 1, snapshot.legacyAlias != alias else { return false }
        if action == "revoke" { return snapshot.policy.grants[alias] == nil }
        guard action == "set", let grant = snapshot.policy.grants[alias],
              let capabilities = payload["capabilities"] as? [String],
              let roots = payload["roots"] as? [String: [String]],
              let expiresAt = payload["expires_at"] as? Double else { return false }
        return Set(grant.capabilities.map(\.rawValue)) == Set(capabilities)
            && grant.roots == roots && grant.expiresAt == expiresAt && grant.gui == nil
    }

    private func mutate(_ payload: [String: Any]) async -> Bool {
        guard canMutate, let data = try? JSONSerialization.data(withJSONObject: payload) else { return false }
        generation += 1
        isMutating = true
        notice = nil
        do {
            let updated = try await OWNClientPolicyLocalAPI.call(body: data)
            snapshot = updated
            isOnline = verifiedService
            isMutating = false
            guard Self.confirmed(payload, in: updated) else {
                notice = "The bridge returned a policy but did not confirm the requested change. Review the current permissions."
                return false
            }
            notice = payload["action"] as? String == "disconnect" ? "Client disconnected. OAuth, Board and scoped access removed." : "Client access updated."
            return true
        } catch {
            notice = (error as? OWNClientPolicyFailure ?? .unavailable).message
            isMutating = false
            isOnline = false
            // Do not retry a permission mutation automatically. A later GET
            // may confirm the result without repeating it.
            await refresh()
            return false
        }
    }
}

struct OWNClientPermissionsView: View {
    let serviceRunning: Bool
    var onAccessChanged: () -> Void = {}
    @StateObject private var model = OWNClientPermissionsModel()
    @ClientPermissionState private var draft: OWNClientPolicyGrantDraft?
    @ClientPermissionState private var expandedAlias: String?
    @ClientPermissionState private var pending: Intent?

    private struct Intent {
        enum Kind { case revoke, disconnect, board(Bool) }
        let kind: Kind
        let alias: String
        let name: String
        let snapshot: OWNClientPolicySnapshot
        var title: String {
            switch kind { case .revoke: "Remove tool access?"; case .disconnect: "Disconnect client?"; case .board(let enabled): enabled ? "Allow Board access?" : "Remove Board access?" }
        }
        var detail: String {
            switch kind {
            case .revoke: "Remove tool permissions for \(name). Board and OAuth remain connected."
            case .disconnect: "Disconnect \(name) (…\(alias.suffix(6))), revoke all OAuth tokens, remove Board membership and tool grants. The client must authorize again to reconnect."
            case .board(let enabled): enabled ? "Invite \(name) to the shared Board. No file permissions change." : "Remove Board membership and release its task assignments. Tool permissions and OAuth remain connected."
            }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text("Clients").font(.system(size: 13, weight: .semibold)).foregroundStyle(WorkspaceStyle.inkPrimary)
                Spacer()
                if model.isLoading || model.isMutating { ProgressView().controlSize(.small) }
                else if !model.isOnline { Text("Offline").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.caution) }
                Button { Task { await model.refresh() } } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 11.5, weight: .medium)).frame(width: 28, height: 28).contentShape(Rectangle())
                }.buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
                    .disabled(!serviceRunning || model.isMutating).accessibilityLabel("Refresh clients")
                    .accessibilityIdentifier("own-client-policy.refresh")
            }
            if let notice = model.notice {
                Text(verbatim: notice).font(.system(size: 11.5)).foregroundStyle(WorkspaceStyle.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("own-client-policy.notice")
            }
            if let snapshot = model.snapshot {
                if !model.isOnline { Text("Last verified access · read-only").font(.system(size: 11.5)).foregroundStyle(WorkspaceStyle.caution) }
                if snapshot.participants.isEmpty {
                    Text("No authorized clients. Connect a client in Setup.").font(.system(size: 12)).foregroundStyle(WorkspaceStyle.mutedInk)
                }
                ForEach(snapshot.participants) { participant in participantRow(participant, snapshot: snapshot) }
            } else if !model.isLoading {
                Text("Client access unavailable. Start or check the bridge.").font(.system(size: 12)).foregroundStyle(WorkspaceStyle.mutedInk)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .task(id: serviceRunning) { await model.poll(serviceRunning: serviceRunning) }
            .sheet(item: $draft) { draft in OWNClientPermissionGrantEditor(model: model, draft: draft) }
            .alert(pending?.title ?? "Change access?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { intent in
                Button("Cancel", role: .cancel) { pending = nil }
                Button("Confirm", role: .destructive) {
                    pending = nil
                    Task {
                        switch intent.kind {
                        case .revoke: if await model.revoke(alias: intent.alias, expectedRevision: intent.snapshot.policy.revision) { onAccessChanged() }
                        case .disconnect:
                            if let revision = intent.snapshot.boardRevision, await model.disconnect(alias: intent.alias, policyRevision: intent.snapshot.policy.revision, boardRevision: revision) { onAccessChanged() }
                        case .board(let enabled): if await model.changeBoard(alias: intent.alias, enabled: enabled, snapshot: intent.snapshot) { onAccessChanged() }
                        }
                    }
                }
            } message: { intent in Text(intent.detail) }
            .accessibilityIdentifier("own-client-policy")
    }

    private func participantRow(_ participant: OWNClientPolicySnapshot.Participant, snapshot: OWNClientPolicySnapshot) -> some View {
        let board = snapshot.boardMembers.contains(participant.alias)
        let scoped = participant.connected && participant.grant.map { $0.expiresAt > Date().timeIntervalSince1970 } == true
        let legacy = participant.legacy
        let expanded = expandedAlias == participant.alias
        let access = [board && snapshot.boardEnabled && participant.connected ? "Board" : nil, scoped ? "Tools" : nil, legacy && participant.connected ? "Legacy tools" : nil].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 9) {
            Button { expandedAlias = expanded ? nil : participant.alias } label: {
                HStack(spacing: 9) {
                    OWNClientMark(name: participant.name, isLocal: false, size: 30, fallback: "person.crop.circle")
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            Text(verbatim: participant.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(WorkspaceStyle.inkPrimary)
                            Text("…" + participant.alias.suffix(6)).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WorkspaceStyle.subtleInk)
                        }
                        Text(participant.connected ? (access.isEmpty ? "Authorized · no access" : access) : participant.eligible ? "Reconnect required" : "Disconnected · stored rules")
                            .font(.system(size: 11)).foregroundStyle(legacy || !participant.eligible ? WorkspaceStyle.caution : WorkspaceStyle.mutedInk)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").foregroundStyle(WorkspaceStyle.mutedInk).font(.system(size: 11, weight: .medium))
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("\(participant.name) client settings").accessibilityIdentifier("own-client-policy.client." + participant.alias)
            if expanded {
                WorkspaceSeparator()
                HStack {
                    Text("OAuth").font(.system(size: 12, weight: .medium))
                    Spacer(); Text(participant.connected ? "Authorized" : participant.eligible ? "Reconnect required" : "Disconnected").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
                }
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Board access").font(.system(size: 12, weight: .medium))
                        Text(snapshot.boardRevision == nil ? "Update bridge to manage" : board ? (snapshot.boardEnabled ? "Invited" : "Sharing paused") : "Not invited").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
                    }
                    Spacer()
                    Button(board ? "Remove…" : "Allow…") { pending = .init(kind: .board(!board), alias: participant.alias, name: participant.name, snapshot: snapshot) }
                        .buttonStyle(WorkspaceButton(restingFill: true)).disabled(!model.canMutate || snapshot.boardRevision == nil || (!board && (!snapshot.boardEnabled || !participant.connected)))
                }
                WorkspaceSeparator()
                HStack {
                    Text("Tool access").font(.system(size: 12, weight: .medium))
                    Spacer()
                    if !legacy && participant.connected {
                        Button(participant.grant == nil ? "Grant…" : "Edit…") {
                            var value = OWNClientPolicyGrantDraft(alias: participant.alias, name: participant.name, expectedRevision: snapshot.policy.revision)
                            if let grant = participant.grant {
                                value.capabilities = Set(grant.capabilities.filter { snapshot.supported.contains($0) })
                                if grant.uniqueRoots.count == 1 { value.root = grant.uniqueRoots[0] }
                                let remaining = grant.expiresAt - Date().timeIntervalSince1970
                                value.duration = OWNClientPermissionDuration.allCases.first(where: { Double($0.rawValue) >= remaining }) ?? .oneWeek
                            } else if snapshot.supported.contains(.metadata) { value.capabilities = [.metadata] }
                            draft = value
                        }.buttonStyle(WorkspaceButton(restingFill: true)).disabled(!model.canMutate || snapshot.supported.isEmpty)
                    }
                    if participant.grant != nil && !legacy {
                        Button("Remove…") { pending = .init(kind: .revoke, alias: participant.alias, name: participant.name, snapshot: snapshot) }
                            .buttonStyle(WorkspaceButton(restingFill: true, destructive: true)).disabled(!model.canMutate)
                    }
                }
                if legacy { Text("Legacy host-wide tool profile. Disconnect to revoke this identity; reconnect for scoped access.").font(.system(size: 11.5)).foregroundStyle(WorkspaceStyle.caution) }
                else if let grant = participant.grant { grantDetails(grant, participant: participant, supported: snapshot.supported) }
                else { Text("No tool rights. Choose Grant to give basic metadata or specific folder access.").font(.system(size: 11.5)).foregroundStyle(WorkspaceStyle.mutedInk) }
                WorkspaceSeparator()
                HStack {
                    Text(verbatim: participant.alias).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WorkspaceStyle.subtleInk).textSelection(.enabled).lineLimit(1)
                    Spacer()
                    Button("Disconnect…") { pending = .init(kind: .disconnect, alias: participant.alias, name: participant.name, snapshot: snapshot) }
                        .buttonStyle(WorkspaceButton(restingFill: true, destructive: true)).disabled(!model.canMutate || snapshot.boardRevision == nil)
                }
            }
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
    }

    private func grantDetails(_ grant: OWNClientPolicySnapshot.Grant, participant: OWNClientPolicySnapshot.Participant,
                              supported: [OWNClientPermissionCapability]) -> some View {
        let expired = grant.expiresAt <= Date().timeIntervalSince1970
        let unavailable = grant.capabilities.filter { !supported.contains($0) }
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(expired ? "Expired grant" : participant.eligible ? "Scoped grant" : "Stored grant")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(expired || !participant.eligible ? WorkspaceStyle.caution : WorkspaceStyle.inkPrimary)
                Spacer(minLength: 4)
                Text((expired ? "" : "Expires ") + Date(timeIntervalSince1970: grant.expiresAt).formatted(date: .abbreviated, time: .shortened))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .help("Expires at " + Date(timeIntervalSince1970: grant.expiresAt).formatted(date: .abbreviated, time: .standard))
            }
            Text(grant.capabilities.map(\.label).joined(separator: ", "))
                .font(.system(size: 11.5))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(grant.uniqueRoots, id: \.self) { root in
                VStack(alignment: .leading, spacing: 3) {
                    Text(grant.capabilities.filter { grant.roots[$0.rawValue]?.contains(root) == true }.map(\.label).joined(separator: ", "))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                    Text(verbatim: root)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(root)
                }
            }
            if !unavailable.isEmpty {
                Text("Not enforced by current host policy: " + unavailable.map(\.label).joined(separator: ", "))
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.caution)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct OWNClientPermissionGrantEditor: View {
    @ObservedObject var model: OWNClientPermissionsModel
    @ClientPermissionState var draft: OWNClientPolicyGrantDraft
    @ClientPermissionState private var confirm = false
    @ClientPermissionState private var rootNotice: String?
    @Environment(\.dismiss) private var dismiss

    private var snapshot: OWNClientPolicySnapshot? { model.snapshot }
    private var replacing: Bool { snapshot?.policy.grants[draft.alias] != nil }
    private var stale: Bool { snapshot?.policy.revision != draft.expectedRevision }
    private var canReview: Bool {
        model.canMutate && (snapshot.map { draft.valid(in: $0) } ?? false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(replacing ? "Replace scoped grant" : "Grant client access")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.ink)
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    identity
                    capabilityChoices
                    if draft.needsRoot { folderChoice }
                    durationChoice
                    if replacing {
                        Text("This replaces all existing scoped rights for this alias with only the selected rights.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(WorkspaceStyle.caution)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if stale {
                        Text("Policy changed. Close and reopen the grant to review the current permissions.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(WorkspaceStyle.caution)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let notice = model.notice {
                        Text(verbatim: notice)
                            .font(.system(size: 11.5))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .workspaceScrollEdges()
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(WorkspaceButton(restingFill: true))
                    .keyboardShortcut(.cancelAction)
                Button {
                    confirm = true
                } label: {
                    Text("Review grant")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspacePrimaryButton())
                .disabled(!canReview)
                .accessibilityIdentifier("own-client-policy.review")
            }
        }
        .padding(DSTokens.Space.xl + 2)
        .frame(minWidth: 400, idealWidth: 440, maxWidth: 520, minHeight: 400, idealHeight: 470, maxHeight: 560)
        .alert(replacing ? "Replace this grant?" : "Grant scoped access?", isPresented: $confirm) {
            Button("Cancel", role: .cancel) {}
            Button(replacing ? "Replace grant" : "Grant access", role: replacing ? .destructive : nil) {
                Task { if await model.grant(draft) { dismiss() } }
            }
        } message: {
            Text(confirmationMessage)
        }
        .accessibilityIdentifier("own-client-policy.editor")
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: draft.name)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .lineLimit(1)
            Text(verbatim: draft.alias)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .textSelection(.enabled)
        }
    }

    private var capabilityChoices: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Tool capabilities")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
            ForEach(OWNClientPermissionCapability.editable) { capability in
                let supported = snapshot?.supported.contains(capability) == true
                let prerequisite = capability != .trash || draft.capabilities.contains(.fileWrite)
                Toggle(isOn: Binding(
                    get: { draft.capabilities.contains(capability) },
                    set: { enabled in
                        if enabled { draft.capabilities.insert(capability) }
                        else {
                            draft.capabilities.remove(capability)
                            if capability == .fileWrite { draft.capabilities.remove(.trash) }
                        }
                    }
                )) {
                    HStack(spacing: 6) {
                        Text(capability.label)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                        Spacer(minLength: 4)
                        if !supported {
                            Text("Host disabled")
                                .font(.system(size: 10.5))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                        } else if !prerequisite {
                            Text("Requires write")
                                .font(.system(size: 10.5))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                        }
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!supported || !prerequisite || stale || !model.canMutate)
                .accessibilityIdentifier("own-client-policy.cap." + capability.rawValue)
            }
            Text("Edit requires read and write. Commands, browser, Antigravity CLI and native GUI are not granted here.")
                .font(.system(size: 11))
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var folderChoice: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text("Exact folder")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Spacer(minLength: 4)
                Button {
                    chooseFolder()
                } label: {
                    Label("Choose…", systemImage: "folder")
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 8)
                        .frame(height: 27)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
                .disabled(stale || !model.canMutate)
                .accessibilityIdentifier("own-client-policy.choose-root")
            }
            if let root = draft.root {
                Text(verbatim: root)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(snapshot?.verifiedRoot(root) == true ? WorkspaceStyle.inkPrimary : WorkspaceStyle.caution)
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(root)
            } else {
                Text("Select one dedicated folder. Every selected file capability is limited to it.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let rootNotice {
                Text(verbatim: rootNotice)
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.caution)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let roots = snapshot?.hostRoots, !roots.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(roots, id: \.self) { root in
                            Text(verbatim: root)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                                .lineLimit(2)
                                .textSelection(.enabled)
                                .help(root)
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    Text("Owner-approved host folders (\(roots.count))")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
            }
        }
    }

    private func chooseFolder() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.prompt = "Select folder"
        if let root = draft.root { panel.directoryURL = URL(fileURLWithPath: root, isDirectory: true) }
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let url = panel.url else { return }
            Task { @MainActor in
                let path = url.path
                guard model.snapshot?.verifiedRoot(path) == true else {
                    draft.root = nil
                    rootNotice = "Choose an existing, non-symlink folder within the approved host folders, outside private storage."
                    return
                }
                draft.root = path
                rootNotice = nil
            }
        }
    }

    private var durationChoice: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Expires after")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
            WorkspaceSegmentedControl(options: OWNClientPermissionDuration.allCases, selection: $draft.duration,
                                      title: \.label, horizontalPadding: 9, height: 24,
                                      trackColor: WorkspaceStyle.surfaceRail, activeColor: WorkspaceStyle.selected)
                .fixedSize()
                .disabled(stale || !model.canMutate)
                .accessibilityIdentifier("own-client-policy.duration")
        }
    }

    private var confirmationMessage: String {
        var lines = [
            "\(draft.name) (\(draft.alias))",
            "Rights: " + draft.orderedCapabilities.map(\.label).joined(separator: ", "),
            "Expires after \(draft.duration.label)."
        ]
        if draft.needsRoot, let root = draft.root { lines.append("Exact folder: \(root)") }
        if replacing { lines.append("All previous scoped rights for this alias will be replaced.") }
        return lines.joined(separator: "\n")
    }
}
