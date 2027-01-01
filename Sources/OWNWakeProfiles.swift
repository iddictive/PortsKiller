import Combine
import Foundation

enum OWNWakeProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case gemini, geminiInboxMonitor, dot, managedCLI, scheduled

    var id: Self { self }
    var title: String {
        switch self {
        case .gemini: "Gemini · new task email"
        case .geminiInboxMonitor: "Gemini · Gmail monitor"
        case .dot: "Dot Agent"
        case .managedCLI: "Managed CLI"
        case .scheduled: "Schedule"
        }
    }
    var symbol: String {
        switch self {
        case .gemini, .geminiInboxMonitor, .dot: "envelope"
        case .managedCLI: "terminal"
        case .scheduled: "clock"
        }
    }
    var isGemini: Bool { self == .gemini || self == .geminiInboxMonitor }
    var usesEmail: Bool { isGemini || self == .dot }
    var setupStatus: String {
        switch self {
        case .gemini, .geminiInboxMonitor, .dot: "Transport unverified"
        case .managedCLI: "CLI integration not configured"
        case .scheduled: "Scheduler not configured"
        }
    }
    static let geminiRecipient = "gemini@google.com"
    static let geminiMonitorSubject = "[OWN-AGENT-WAKE]"
}

/// Owner-entered routing metadata only. An address does not prove ownership.
/// No enablement, OAuth token, credentials or delivery permission is persisted.
/// Future credential storage belongs in the signed native app's Keychain.
struct OWNWakeProfile: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var provider: OWNWakeProvider
    var sender: String?
    var recipient: String?

    // There is deliberately no setter or serialized enabled flag until a
    // separate provider capability verifies authorization and delivery.
    var isEnabled: Bool { false }
    var canTest: Bool { false }
    var status: String { provider.setupStatus }
}

@MainActor
final class OWNWakeProfilesModel: ObservableObject {
    static let shared = OWNWakeProfilesModel()

    @Published private(set) var profiles: [OWNWakeProfile] = []
    @Published private(set) var notice: String?
    @Published private(set) var isWritable: Bool = true

    private struct Document: Codable {
        var version = 1
        var profiles: [OWNWakeProfile]
    }
    private static let maxProfiles = 64
    private static let storageBudget = 64 * 1024
    private let configurationFolder: URL
    private var storageFile: URL { configurationFolder.appendingPathComponent("wake-profiles.json") }
    private var canonicalDocument: Data?

    init(configurationFolder: URL = PortsKillerStorage.configurationDirectory) {
        self.configurationFolder = configurationFolder
        if PortsKillerStorage.pathExists(storageFile) {
            guard let data = Self.read(storageFile), let document = Self.decode(data) else {
                isWritable = false
                notice = "Wake profiles could not be read safely. Existing settings were left untouched."
                return
            }
            canonicalDocument = data
            profiles = document.profiles
        }
    }

    /// Conservative ASCII mailbox validation. Reject header-injection,
    /// display names, credentials, unqualified names and multiple recipients.
    static func validatedEmail(_ raw: String) -> String? {
        guard raw.utf8.count <= 254,
              raw.unicodeScalars.allSatisfy({ $0.isASCII && !CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        let value = raw.trimmingCharacters(in: .whitespaces)
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].utf8.count <= 64,
              parts[0].range(of: #"^[A-Za-z0-9!#$%&'*+/=?^_`{|}~.-]+$"#, options: .regularExpression) != nil,
              !parts[0].hasPrefix("."), !parts[0].hasSuffix("."), !parts[0].contains("..")
        else { return nil }
        let domain = parts[1].lowercased()
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.last?.range(of: #"^[a-z]{2,63}$"#, options: .regularExpression) != nil,
              labels.allSatisfy({ $0.range(of: #"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$"#,
                                              options: .regularExpression) != nil })
        else { return nil }
        return "\(parts[0])@\(domain)"
    }

    static func validatedName(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80, name.utf8.count <= 320,
              raw.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return name
    }

    static func candidate(id: UUID, name: String, provider: OWNWakeProvider,
                          sender: String, recipient: String) -> OWNWakeProfile? {
        guard let name = validatedName(name) else { return nil }
        switch provider {
        case .gemini:
            guard let sender = validatedEmail(sender), sender.lowercased().hasSuffix("@gmail.com"),
                  recipient.isEmpty || recipient == OWNWakeProvider.geminiRecipient else { return nil }
            return .init(id: id, name: name, provider: provider, sender: sender, recipient: OWNWakeProvider.geminiRecipient)
        case .geminiInboxMonitor:
            guard let sender = validatedEmail(sender), sender.lowercased().hasSuffix("@gmail.com"),
                  recipient.isEmpty || validatedEmail(recipient)?.caseInsensitiveCompare(sender) == .orderedSame else { return nil }
            return .init(id: id, name: name, provider: provider, sender: sender, recipient: sender)
        case .dot:
            guard let sender = validatedEmail(sender), let recipient = validatedEmail(recipient),
                  sender.caseInsensitiveCompare(recipient) != .orderedSame else { return nil }
            return .init(id: id, name: name, provider: provider, sender: sender, recipient: recipient)
        case .managedCLI, .scheduled:
            // Placeholder routes never retain email addresses or run tasks.
            guard sender.isEmpty, recipient.isEmpty else { return nil }
            return .init(id: id, name: name, provider: provider, sender: nil, recipient: nil)
        }
    }

    @discardableResult
    func save(id: UUID? = nil, name: String, provider: OWNWakeProvider,
              sender: String, recipient: String) -> Bool {
        guard isWritable else { return false }
        guard let profile = Self.candidate(id: id ?? UUID(), name: name, provider: provider,
                                           sender: sender, recipient: recipient) else {
            notice = provider.isGemini
                ? "Enter a profile name and your personal Gmail address."
                : provider == .dot
                    ? "Enter a profile name and two distinct email addresses."
                    : "Enter a profile name."
            return false
        }
        guard !profiles.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(profile.name) == .orderedSame }) else {
            notice = "This profile name is already in use."
            return false
        }
        var next = profiles
        if let id {
            guard let index = profiles.firstIndex(where: { $0.id == id }) else {
                notice = "The profile no longer exists."
                return false
            }
            if next[index].provider != provider && next[index].provider.isGemini && provider.isGemini {
                notice = "Create a separate Gemini profile for a different transport."
                return false
            }
            next[index] = profile
        } else {
            guard next.count < Self.maxProfiles else {
                notice = "Maximum of 64 wake profiles reached."
                return false
            }
            next.append(profile)
        }
        return persist(next)
    }

    @discardableResult
    func remove(id: UUID) -> Bool {
        guard isWritable, profiles.contains(where: { $0.id == id }) else { return false }
        return persist(profiles.filter { $0.id != id })
    }

    private static func read(_ url: URL) -> Data? {
        PortsKillerStorage.readPrivateFile(url, maxBytes: storageBudget, requirePrivateParent: true)
    }

    private static func decode(_ data: Data) -> Document? {
        guard data.count <= storageBudget,
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(raw.keys) == ["version", "profiles"],
              let rawProfiles = raw["profiles"] as? [[String: Any]],
              rawProfiles.allSatisfy({ Set($0.keys).isSubset(of: ["id", "name", "provider", "sender", "recipient"]) }),
              let document = try? JSONDecoder().decode(Document.self, from: data),
              document.version == 1, document.profiles.count <= maxProfiles else { return nil }
        var ids = Set<UUID>(), names = Set<String>()
        for profile in document.profiles {
            guard ids.insert(profile.id).inserted, names.insert(profile.name.lowercased()).inserted,
                  candidate(id: profile.id, name: profile.name, provider: profile.provider,
                            sender: profile.sender ?? "", recipient: profile.recipient ?? "") == profile
            else { return nil }
        }
        return document
    }

    private func persist(_ next: [OWNWakeProfile]) -> Bool {
        guard isWritable else { return false }
        if let canonicalDocument {
            guard Self.read(storageFile) == canonicalDocument else {
                notice = "Wake settings changed outside the app. Reopen the app before editing."
                isWritable = false
                return false
            }
        } else if PortsKillerStorage.pathExists(storageFile) {
            notice = "Wake settings changed outside the app. Reopen the app before editing."
            isWritable = false
            return false
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let document = Document(profiles: next)
        guard let data = try? encoder.encode(document), data.count <= Self.storageBudget,
              Self.decode(data)?.profiles == next,
              PortsKillerStorage.ensurePrivateDirectory(configurationFolder),
              PortsKillerStorage.atomicPrivateWrite(data, to: storageFile),
              Self.read(storageFile) == data else {
            notice = "Could not securely save wake profiles."
            return false
        }
        canonicalDocument = data
        profiles = next
        notice = nil
        return true
    }
}
