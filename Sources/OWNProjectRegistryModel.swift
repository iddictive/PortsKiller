import Foundation

/// Owner-only identity projection from the authoritative Board document.
/// Never copied into remote MCP requests or preferences.
struct OWNProjectRegistryDocument: Decodable, Equatable, Sendable {
    struct Project: Decodable, Equatable, Sendable {
        let name: String
        let remoteID: String?
        enum CodingKeys: String, CodingKey { case name; case remoteID = "remote_id" }
    }
    struct Checkout: Decodable, Equatable, Sendable {
        let projectID: String
        let deviceID: String
        let root: String
        let rootID: String
        let worktreeID: String
        let remoteID: String?
        enum CodingKeys: String, CodingKey {
            case root; case projectID = "project_id", deviceID = "device_id", rootID = "root_id", worktreeID = "worktree_id", remoteID = "remote_id"
        }
    }
    struct History: Decodable, Equatable, Sendable {
        enum Action: String, Decodable, Sendable { case attach, unlink }
        let revision: Int
        let taskID: String
        let checkoutID: String
        let action: Action
        enum CodingKeys: String, CodingKey { case revision, action; case taskID = "task_id", checkoutID = "checkout_id" }
    }
    let version: Int
    let revision: Int
    let projects: [String: Project]
    let checkouts: [String: Checkout]
    let links: [String: String]
    let history: [History]

    static let empty = Self(version: 1, revision: 0, projects: [:], checkouts: [:], links: [:], history: [])

    static func validUUID(_ value: String) -> Bool {
        guard let uuid = UUID(uuidString: value), uuid.uuidString.lowercased() == value else { return false }
        return value[value.index(value.startIndex, offsetBy: 14)] == "4"
            && "89ab".contains(value[value.index(value.startIndex, offsetBy: 19)])
    }
    private static func hex(_ value: String, count: Int) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func validRemote(_ value: String?) -> Bool { value.map { hex($0, count: 64) } ?? true }
    private static func unsafeScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .surrogate, .privateUse, .unassigned: true
        default: false
        }
    }
    private static func resemblesCredential(_ value: String) -> Bool {
        value.range(of: #"(?i)(?:\bbearer\s+\S+|\bauthorization\s*:|\b(?:password|token|secret|api[_ -]?key)\s*[:=]\s*\S+)"#, options: .regularExpression) != nil
    }
    static func validName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 100 && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
            && !resemblesCredential(name)
            && !name.unicodeScalars.contains { unsafeScalar($0) || "/\\@".unicodeScalars.contains($0) }
    }
    static func validRoot(_ root: String) -> Bool {
        root.hasPrefix("/") && root.utf8.count > 1 && root.utf8.count <= 2048 && !resemblesCredential(root)
            && !root.unicodeScalars.contains { unsafeScalar($0) || $0 == "\\" }
            && root.dropFirst().split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
    func validated() -> Self? {
        guard version == 1, (0..<1_000_000_000_000).contains(revision), projects.count <= 32,
              checkouts.count <= 64, links.count <= 100, history.count + links.count <= 128 else { return nil }
        guard projects.allSatisfy({ Self.validUUID($0.key) && Self.validName($0.value.name) && Self.validRemote($0.value.remoteID) }) else { return nil }
        var paths = Set<String>(), roots = Set<String>(), worktrees = Set<String>()
        for (id, checkout) in checkouts {
            guard Self.validUUID(id), Self.validUUID(checkout.deviceID), projects[checkout.projectID] != nil,
                  Self.validRoot(checkout.root), Self.hex(checkout.rootID, count: 64), Self.hex(checkout.worktreeID, count: 64),
                  Self.validRemote(checkout.remoteID), paths.insert(checkout.deviceID + ":" + checkout.root.decomposedStringWithCanonicalMapping.lowercased()).inserted,
                  roots.insert(checkout.deviceID + ":" + checkout.rootID).inserted,
                  worktrees.insert(checkout.deviceID + ":" + checkout.worktreeID).inserted else { return nil }
        }
        var replay: [String: String] = [:]
        var previous = 0
        for item in history {
            guard item.revision > previous, item.revision <= revision, Self.hex(item.taskID, count: 32), checkouts[item.checkoutID] != nil else { return nil }
            switch item.action {
            case .attach:
                guard replay[item.taskID] == nil else { return nil }
                replay[item.taskID] = item.checkoutID
            case .unlink:
                guard replay[item.taskID] == item.checkoutID else { return nil }
                replay.removeValue(forKey: item.taskID)
            }
            previous = item.revision
        }
        return links == replay ? self : nil
    }
    func projectID(forTask taskID: String) -> String? { links[taskID].flatMap { checkouts[$0]?.projectID } }
    var sortedProjectIDs: [String] {
        projects.keys.sorted { lhs, rhs in
            let a = projects[lhs]?.name ?? "", b = projects[rhs]?.name ?? ""
            let comparison = a.localizedStandardCompare(b)
            return comparison == .orderedSame ? lhs < rhs : comparison == .orderedAscending
        }
    }
    func checkoutIDs(forProject projectID: String) -> [String] {
        checkouts.keys.filter { checkouts[$0]?.projectID == projectID }.sorted { lhs, rhs in
            let a = checkouts[lhs]?.root ?? "", b = checkouts[rhs]?.root ?? ""
            return a == b ? lhs < rhs : a < b
        }
    }
    var privateDisplayFields: [String] { projects.values.map(\.name) + checkouts.values.map(\.root) }
}

struct OWNProjectRevisionStamp: Equatable, Sendable {
    let board: Int
    let registry: Int
    let task: Int?
}

enum OWNProjectFilter: Hashable, Sendable {
    case all, unlinked, project(String)
    func includes(_ taskID: String, registry: OWNProjectRegistryDocument?) -> Bool {
        switch self {
        case .all: true
        case .unlinked: registry?.projectID(forTask: taskID) == nil
        case .project(let id): registry?.projectID(forTask: taskID) == id
        }
    }
}
