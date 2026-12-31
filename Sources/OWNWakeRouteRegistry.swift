import Combine
import Foundation

/// Owner's explicit per-route consent and dispatch ceilings. These are
/// configuration, not evidence of permission, quotas or a delivery guarantee.
struct OWNWakeRoutePolicy: Codable, Equatable, Sendable {
    var ownerOptIn = false
    var cooldownSeconds = 300
    var maxAttemptsPerHour = 3

    var isValid: Bool {
        (60...3_600).contains(cooldownSeconds) && (1...12).contains(maxAttemptsPerHour)
    }

    /// The dispatcher must supply durable, reconciled attempt times for this
    /// route (including any uncertain submission) and persist the next intent
    /// atomically before delivery. This function does not create that ledger.
    func allowsDispatch(now: Double, attemptTimes: [Double]) -> Bool {
        guard ownerOptIn, isValid, now.isFinite, now >= 0,
              attemptTimes.count <= 10_000,
              attemptTimes.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= now })
        else { return false }
        if let latest = attemptTimes.max(), now - latest < Double(cooldownSeconds) {
            return false
        }
        return attemptTimes.filter { now - $0 < 3_600 }.count < maxAttemptsPerHour
    }
}

/// Nonsecret owner-selected binding to one device, board, participant, profile
/// and account. Identifiers are opaque; no display names, mail addresses,
/// passwords, Google subjects, OAuth tokens or cached verification are stored.
struct OWNWakeRoute: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var deviceID: UUID
    var boardID: UUID
    var participantAlias: String
    var profileID: UUID
    var provider: OWNWakeProvider
    var gmailAccountID: String?
    var policy = OWNWakeRoutePolicy()

    fileprivate struct Key: Hashable {
        let deviceID: UUID
        let boardID: UUID
        let participantAlias: String
        let profileID: UUID
        let provider: OWNWakeProvider
        let gmailAccountID: String?
    }

    fileprivate var key: Key {
        Key(deviceID: deviceID, boardID: boardID, participantAlias: participantAlias,
            profileID: profileID, provider: provider, gmailAccountID: gmailAccountID)
    }

    fileprivate var isValid: Bool {
        guard Self.validAlias(participantAlias), policy.isValid,
              !Self.zeroUUID(id), !Self.zeroUUID(deviceID),
              !Self.zeroUUID(boardID), !Self.zeroUUID(profileID) else { return false }
        if provider.usesEmail {
            guard let gmailAccountID else { return false }
            return Self.validAccountID(gmailAccountID)
        }
        return gmailAccountID == nil
    }

    fileprivate static func validAlias(_ value: String) -> Bool {
        value.utf8.count == 24 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    fileprivate static func validAccountID(_ value: String) -> Bool {
        // Google adapter's opaque SHA256("google:" + authenticated subject).
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    fileprivate static func zeroUUID(_ value: UUID) -> Bool {
        value.uuidString == "00000000-0000-0000-0000-000000000000"
    }
}

/// Must be constructed from *current* verified adapter observations, not
/// persisted route metadata or values supplied by a remote model. A missing
/// identity is nil; prior cached Gmail metadata alone is not verification.
/// Profile verification includes the current owner-approved destination.
struct OWNWakeRouteContext: Sendable {
    let verifiedDeviceID: UUID?
    let verifiedBoardID: UUID?
    let boardParticipantAliases: Set<String>
    let participantAlias: String
    let verifiedProfileID: UUID?
    let profileProvider: OWNWakeProvider?
    let verifiedGmailAccountID: String?
    let accountVerified: Bool
    let profileVerified: Bool
}

enum OWNWakeRouteHold: String, Equatable, Sendable {
    case registryUnavailable, invalidContext, deviceUnverified, boardUnverified
    case participantMissingOrRevoked, profileUnverified, accountUnverified
    case routeMissing, routeMismatch, ambiguousRoute, ownerOptInRequired
    case unsupportedProvider
}

enum OWNWakeRouteResolution: Equatable, Sendable {
    case resolved(OWNWakeRoute)
    case hold(OWNWakeRouteHold)
}

/// Canonical owner-local registry. An opted-in persisted route is still
/// unverified until resolved against a new trusted context on every dispatch.
/// No sender, scheduler, account refresh or external access belongs here.
@MainActor
final class OWNWakeRouteRegistry: ObservableObject {
    static let shared = OWNWakeRouteRegistry()

    @Published private(set) var routes: [OWNWakeRoute] = []
    @Published private(set) var notice: String?
    @Published private(set) var isWritable = true

    private struct Document: Codable {
        var version = 1
        let routes: [OWNWakeRoute]
    }
    private static let maxRoutes = 128
    private static let storageBudget = 128 * 1024
    private let configurationFolder: URL
    private var storageFile: URL { configurationFolder.appendingPathComponent("wake-routes.json") }
    private var canonicalDocument: Data?

    init(configurationFolder: URL = PortsKillerStorage.configurationDirectory) {
        self.configurationFolder = configurationFolder
        if PortsKillerStorage.pathExists(storageFile) {
            guard let data = Self.read(storageFile), let document = Self.decode(data) else {
                isWritable = false
                notice = "Wake routes could not be read safely. Existing settings were left untouched."
                return
            }
            canonicalDocument = data
            routes = document.routes
        }
    }

    /// A newly created or changed binding cannot silently inherit consent.
    /// Use setOwnerOptIn for a deliberate, separate owner action. Editing only
    /// bounds can retain the current consent without changing the route scope.
    @discardableResult
    func save(_ value: OWNWakeRoute) -> Bool {
        guard checkUnchanged(), value.isValid else { return false }
        var next = routes
        var candidate = value
        if let index = routes.firstIndex(where: { $0.id == value.id }) {
            let old = routes[index]
            candidate.policy.ownerOptIn = old.key == value.key && old.policy.ownerOptIn
                && value.policy.ownerOptIn
            next[index] = candidate
        } else {
            guard routes.count < Self.maxRoutes else {
                notice = "Maximum of 128 wake routes reached."
                return false
            }
            candidate.policy.ownerOptIn = false
            next.append(candidate)
        }
        guard Set(next.map(\.key)).count == next.count else {
            notice = "This exact device, board, participant, profile and account route already exists."
            return false
        }
        return persist(next)
    }

    @discardableResult
    func setOwnerOptIn(id: UUID, enabled: Bool) -> Bool {
        guard checkUnchanged(), let index = routes.firstIndex(where: { $0.id == id }),
              !enabled || routes[index].provider.usesEmail else { return false }
        var next = routes
        next[index].policy.ownerOptIn = enabled
        return persist(next)
    }

    @discardableResult
    func remove(id: UUID) -> Bool {
        guard checkUnchanged(), routes.contains(where: { $0.id == id }) else { return false }
        return persist(routes.filter { $0.id != id })
    }

    /// No fallback to a default profile/account/device. An explicit route ID
    /// must match every current binding. Without an ID only one exact match
    /// may resolve, and persisted duplicate bindings invalidate the registry.
    func resolve(routeID: UUID? = nil, context: OWNWakeRouteContext) -> OWNWakeRouteResolution {
        guard checkUnchanged() else { return .hold(.registryUnavailable) }
        guard let deviceID = context.verifiedDeviceID, !OWNWakeRoute.zeroUUID(deviceID)
        else { return .hold(.deviceUnverified) }
        guard let boardID = context.verifiedBoardID, !OWNWakeRoute.zeroUUID(boardID)
        else { return .hold(.boardUnverified) }
        guard OWNWakeRoute.validAlias(context.participantAlias),
              context.boardParticipantAliases.count <= 16,
              context.boardParticipantAliases.allSatisfy(OWNWakeRoute.validAlias)
        else { return .hold(.invalidContext) }
        guard context.boardParticipantAliases.contains(context.participantAlias)
        else { return .hold(.participantMissingOrRevoked) }
        guard context.profileVerified, let profileID = context.verifiedProfileID,
              !OWNWakeRoute.zeroUUID(profileID), let provider = context.profileProvider
        else { return .hold(.profileUnverified) }
        guard provider.usesEmail else { return .hold(.unsupportedProvider) }
        guard context.accountVerified, let accountID = context.verifiedGmailAccountID,
              OWNWakeRoute.validAccountID(accountID)
        else { return .hold(.accountUnverified) }

        let key = OWNWakeRoute.Key(deviceID: deviceID, boardID: boardID,
                                  participantAlias: context.participantAlias, profileID: profileID,
                                  provider: provider, gmailAccountID: accountID)
        if let routeID {
            guard let route = routes.first(where: { $0.id == routeID }) else { return .hold(.routeMissing) }
            guard route.key == key else { return .hold(.routeMismatch) }
        }
        let matches = routes.filter { $0.key == key }
        guard matches.count <= 1 else { return .hold(.ambiguousRoute) }
        guard let route = matches.first else { return .hold(.routeMissing) }
        guard route.policy.ownerOptIn else { return .hold(.ownerOptInRequired) }
        return .resolved(route)
    }

    private static func read(_ url: URL) -> Data? {
        PortsKillerStorage.readPrivateFile(url, maxBytes: storageBudget, requirePrivateParent: true)
    }

    private static func decode(_ data: Data) -> Document? {
        guard data.count <= storageBudget,
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(raw.keys) == ["version", "routes"],
              let rawRoutes = raw["routes"] as? [[String: Any]],
              rawRoutes.allSatisfy({ route in
                  let required: Set<String> = ["id", "deviceID", "boardID", "participantAlias", "profileID", "provider", "policy"]
                  let keys = Set(route.keys)
                  guard required.isSubset(of: keys), keys.isSubset(of: required.union(["gmailAccountID"])),
                        let policy = route["policy"] as? [String: Any],
                        Set(policy.keys) == ["ownerOptIn", "cooldownSeconds", "maxAttemptsPerHour"] else { return false }
                  return true
              }),
              let document = try? JSONDecoder().decode(Document.self, from: data),
              document.version == 1, document.routes.count <= maxRoutes,
              document.routes.allSatisfy(\.isValid),
              Set(document.routes.map(\.id)).count == document.routes.count,
              Set(document.routes.map(\.key)).count == document.routes.count
        else { return nil }
        return document
    }

    private func checkUnchanged() -> Bool {
        guard isWritable else { return false }
        let unchanged: Bool
        if let canonicalDocument {
            unchanged = Self.read(storageFile) == canonicalDocument
        } else {
            unchanged = !PortsKillerStorage.pathExists(storageFile)
        }
        guard unchanged else {
            isWritable = false
            notice = "Wake routes changed outside the app. Reopen the app before using them."
            return false
        }
        return true
    }

    private func persist(_ next: [OWNWakeRoute]) -> Bool {
        guard checkUnchanged() else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(Document(routes: next)), data.count <= Self.storageBudget,
              Self.decode(data)?.routes == next,
              PortsKillerStorage.ensurePrivateDirectory(configurationFolder),
              PortsKillerStorage.atomicPrivateWrite(data, to: storageFile),
              Self.read(storageFile) == data else {
            notice = "Could not securely save wake routes."
            return false
        }
        canonicalDocument = data
        routes = next
        notice = nil
        return true
    }
}
