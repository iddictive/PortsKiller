import Combine
import Foundation

/// Local, privacy-preserving telemetry emitted by the managed MCP bridge.
/// It records requests, not a persistent connection or verified product identity.
struct MCPActivityDocument: Codable, Equatable, Sendable {
    struct Client: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let name: String
        let kind: Kind
        let lastSeen: Double

        enum Kind: String, Codable, Sendable { case oauth, local }
        enum CodingKeys: String, CodingKey {
            case id, name, kind
            case lastSeen = "last_seen"
        }
    }

    struct ActiveCall: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let clientID: String
        let tool: String
        let startedAt: Double

        enum CodingKeys: String, CodingKey {
            case id, tool
            case clientID = "client_id"
            case startedAt = "started_at"
        }
    }

    struct FinishedCall: Codable, Equatable, Identifiable, Sendable {
        enum Outcome: String, Codable, Sendable { case success, failure, unknown }
        let id: String
        let clientID: String
        let tool: String
        let startedAt: Double
        let finishedAt: Double
        let durationMS: Double
        let outcome: Outcome

        enum CodingKeys: String, CodingKey {
            case id, tool, outcome
            case clientID = "client_id"
            case startedAt = "started_at"
            case finishedAt = "finished_at"
            case durationMS = "duration_ms"
        }
    }

    let version: Int
    let updatedAt: Double
    let serverStartedAt: Double
    let clients: [Client]
    let active: [ActiveCall]
    let recent: [FinishedCall]

    enum CodingKeys: String, CodingKey {
        case version, clients, active, recent
        case updatedAt = "updated_at"
        case serverStartedAt = "server_started_at"
    }

    func validated(now: Double = Date().timeIntervalSince1970) -> Self? {
        guard version == 1, clients.count <= 64, active.count <= 64, recent.count <= 100,
              Self.validTime(updatedAt, now: now), Self.validTime(serverStartedAt, now: now),
              serverStartedAt <= updatedAt else { return nil }

        // Invalid records are discarded, not passed into SwiftUI identifiers/text.
        // Preserve a request's real observed state, without inventing client identity.
        var clientIDs = Set<String>(), activeIDs = Set<String>(), recentIDs = Set<String>()
        let cleanClients = clients.filter {
            Self.validID($0.id) && Self.validName($0.name) &&
            Self.validTime($0.lastSeen, now: now) && clientIDs.insert($0.id).inserted
        }
        let cleanActive = active.filter {
            Self.validID($0.id) && Self.validID($0.clientID) && Self.validTool($0.tool) &&
            Self.validTime($0.startedAt, now: now) && $0.startedAt >= serverStartedAt &&
            activeIDs.insert($0.id).inserted
        }
        let cleanRecent = recent.filter {
            Self.validID($0.id) && Self.validID($0.clientID) && Self.validTool($0.tool) &&
            Self.validTime($0.startedAt, now: now) && Self.validTime($0.finishedAt, now: now) &&
            $0.finishedAt >= $0.startedAt && $0.durationMS.isFinite && $0.durationMS >= 0 &&
            recentIDs.insert($0.id).inserted
        }
        return Self(version: version, updatedAt: updatedAt, serverStartedAt: serverStartedAt,
                    clients: cleanClients, active: cleanActive, recent: cleanRecent)
    }

    private static func validTime(_ value: Double, now: Double) -> Bool {
        value.isFinite && value >= 0 && value <= now + 600
    }

    private static func validID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 && value.utf8.allSatisfy {
            ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 45 || $0 == 95
        }
    }

    private static func validTool(_ value: String) -> Bool { validID(value) }
    private static func validName(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespaces).isEmpty && value.utf8.count <= 256 &&
        !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) ||
            CharacterSet.newlines.contains($0) })
    }
}

enum MCPActivityReadState: Equatable, Sendable {
    case loading, unavailable, available(MCPActivityDocument)
}

/// Read a single bounded, owner-only regular file using shared private storage. No credentials, request arguments or external paths are read.
enum MCPActivityStore {
    static var canonicalURL: URL {
        PortsKillerStorage.macMCPStateDirectory.appendingPathComponent("bridge_activity.json")
    }

    static func read(from url: URL = canonicalURL) -> MCPActivityReadState {
        guard let data = PortsKillerStorage.readPrivateFile(url, maxBytes: 256 * 1024, requirePrivateParent: true),
              let document = try? JSONDecoder().decode(MCPActivityDocument.self, from: data),
              let validated = document.validated() else { return .unavailable }
        return .available(validated)
    }
}

@MainActor
final class MCPActivityModel: ObservableObject {
    @Published private(set) var state: MCPActivityReadState = .loading
    private let source: URL

    init(source: URL = MCPActivityStore.canonicalURL) { self.source = source }

    /// Called only by the visible activity screen's SwiftUI task.
    func poll() async {
        while !Task.isCancelled {
            let url = source
            let next = await Task.detached(priority: .utility) {
                MCPActivityStore.read(from: url)
            }.value
            guard !Task.isCancelled else { return }
            if next != state { state = next }
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
        }
    }
}
