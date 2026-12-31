import Combine
import Darwin
import Foundation

struct ConnectorProfile: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var url: URL

    /// Only credential-free HTTP MCP endpoints. URL paths are preserved so
    /// user-provided nonstandard MCP endpoints work without guessing a route.
    static func validatedURL(_ raw: String) -> URL? {
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, input.utf8.count <= 2_048,
              !input.contains("\\"), !input.contains("*"),
              input.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0) }),
              input.range(of: #"%(?:0[0-9a-f]|1[0-9a-f]|7f|5c)"#, options: [.regularExpression, .caseInsensitive]) == nil,
              input.range(of: #"%(?![0-9a-f]{2})"#, options: [.regularExpression, .caseInsensitive]) == nil,
              let authority = input.range(of: #"://[^/?#]+"#, options: .regularExpression),
              !input[authority].hasSuffix(":"),
              let components = URLComponents(string: input),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(), validHost(host),
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.port.map({ (1...65535).contains($0) }) ?? true,
              components.percentEncodedHost?.contains("%") == false,
              let url = components.url else { return nil }

        let loopback = ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
        guard scheme == "https" || (scheme == "http" && loopback) else { return nil }
        // An HTTP hostname is restricted to literal loopback or localhost; HTTPS
        // still uses the platform TLS trust evaluation and never follows redirects.
        return url
    }

    private static func validHost(_ host: String) -> Bool {
        let ip = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        var v6 = in6_addr()
        if inet_pton(AF_INET6, ip, &v6) == 1 { return true }
        guard host.count <= 253 else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        return !labels.isEmpty && labels.allSatisfy {
            $0.range(of: #"^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$"#, options: .regularExpression) != nil
        }
    }

    /// Callback URLs are exact allowlist entries, not connector endpoints.
    /// The managed bridge supports only queryless HTTPS or explicit-port loopback
    /// HTTP callbacks in runtime_settings.json (legacy env remains independent).
    static func validatedCallback(_ raw: String) -> String? {
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.utf8.allSatisfy({ $0 < 128 }),
              validatedURL(input) != nil,
              let parts = URLComponents(string: input),
              parts.percentEncodedPath.hasPrefix("/"),
              !parts.percentEncodedPath.hasPrefix("//"),
              parts.scheme?.lowercased() == "https" || parts.port != nil else { return nil }
        let path = parts.percentEncodedPath.lowercased()
        guard !path.contains("%2f"),
              !path.replacingOccurrences(of: "%2e", with: ".")
                .split(separator: "/", omittingEmptySubsequences: false)
                .contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        return input
    }
}

enum ConnectorProfileState: String, Sendable, Equatable {
    case notChecked, checking, authRequired, reachable, unavailable, invalidResponse
}

struct ConnectorProfileObservation: Equatable, Sendable {
    var state: ConnectorProfileState
    var httpStatus: Int?
    var checkedAt: Date?
    var oauthDiscoveryVerified: Bool?

    static let notChecked = Self(state: .notChecked, httpStatus: nil, checkedAt: nil, oauthDiscoveryVerified: nil)
}

@MainActor
final class ConnectorProfilesModel: ObservableObject {
    static let shared = ConnectorProfilesModel()
    @Published private(set) var profiles: [ConnectorProfile]
    @Published private(set) var observations: [UUID: ConnectorProfileObservation] = [:]
    @Published private(set) var notice: String?

    private static let defaultsKey = "connectors.userProfiles.v1"
    private static let storageBudget = 256 * 1024
    private let defaults: UserDefaults
    let configurationFolder: URL
    private var storageURL: URL { configurationFolder.appendingPathComponent("connectors.json") }
    private var checkIDs: [UUID: UUID] = [:]
    private var hasCanonicalStore = false
    private var storageWritable = true
    private var canRetireLegacy = false

    /// The only old preference read is the prior non-secret connector list.
    /// Other AppStorage/UserDefaults preferences and project data are untouched.
    init(defaults: UserDefaults = .standard,
         configurationFolder: URL = PortsKillerStorage.configurationDirectory) {
        self.defaults = defaults
        self.configurationFolder = configurationFolder
        let file = configurationFolder.appendingPathComponent("connectors.json")
        let legacyExists = defaults.object(forKey: Self.defaultsKey) != nil
        let legacy = defaults.data(forKey: Self.defaultsKey).flatMap(Self.decodeProfiles)

        if PortsKillerStorage.pathExists(file) {
            if let stored = Self.readProfiles(file) {
                profiles = stored
                hasCanonicalStore = true
                if legacyExists {
                    if let legacy, legacy == stored || legacy.isEmpty {
                        defaults.removeObject(forKey: Self.defaultsKey)
                    } else {
                        notice = "An older connector list differs from the app configuration. The existing list was preserved."
                    }
                }
            } else {
                profiles = legacy ?? []
                storageWritable = false
                notice = "Connector configuration could not be read safely. Existing data was left untouched."
            }
        } else if legacyExists {
            guard let legacy else {
                profiles = []
                storageWritable = false
                notice = "The previous connector list could not be migrated. Existing preferences were left untouched."
                return
            }
            profiles = legacy
            canRetireLegacy = true
            if Self.writeProfiles(legacy, folder: configurationFolder, file: file) {
                hasCanonicalStore = true
                defaults.removeObject(forKey: Self.defaultsKey)
                canRetireLegacy = false
            } else {
                notice = "Connector migration could not be saved. The previous list is still available."
            }
        } else {
            // A fresh install writes nothing until the user saves a profile.
            profiles = []
        }
    }

    private static func decodeProfiles(_ data: Data) -> [ConnectorProfile]? {
        guard data.count <= storageBudget,
              let values = try? JSONDecoder().decode([ConnectorProfile].self, from: data),
              values.count <= 64 else { return nil }
        var seenIDs = Set<UUID>()
        var seenURLs = Set<String>()
        for value in values {
            guard validName(value.name) == value.name,
                  ConnectorProfile.validatedURL(value.url.absoluteString) != nil,
                  seenIDs.insert(value.id).inserted,
                  seenURLs.insert(value.url.absoluteString).inserted else { return nil }
        }
        return values
    }

    private static func readProfiles(_ file: URL) -> [ConnectorProfile]? {
        PortsKillerStorage.readPrivateFile(file, maxBytes: storageBudget, requirePrivateParent: true)
            .flatMap(decodeProfiles)
    }

    private static func writeProfiles(_ values: [ConnectorProfile], folder: URL, file: URL) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(values), data.count <= storageBudget,
              PortsKillerStorage.ensurePrivateDirectory(folder),
              PortsKillerStorage.atomicPrivateWrite(data, to: file),
              let readback = PortsKillerStorage.readPrivateFile(file, maxBytes: storageBudget, requirePrivateParent: true),
              readback == data else { return false }
        return true
    }

    @discardableResult
    func add(name: String, url: String) -> Bool {
        notice = nil
        guard profiles.count < 64 else { notice = "Too many connector profiles."; return false }
        guard let name = Self.validName(name), let endpoint = ConnectorProfile.validatedURL(url) else {
            notice = "Enter a name and an HTTPS URL, or HTTP on loopback. Do not include credentials, query parameters or a fragment."
            return false
        }
        guard !profiles.contains(where: { $0.url == endpoint }) else {
            notice = "This connector endpoint is already saved."
            return false
        }
        return persist(profiles + [ConnectorProfile(id: UUID(), name: name, url: endpoint)])
    }

    @discardableResult
    func update(id: UUID, name: String, url: String) -> Bool {
        notice = nil
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return false }
        guard let name = Self.validName(name), let endpoint = ConnectorProfile.validatedURL(url) else {
            notice = "Enter a name and an HTTPS URL, or HTTP on loopback. Do not include credentials, query parameters or a fragment."
            return false
        }
        guard !profiles.contains(where: { $0.id != id && $0.url == endpoint }) else {
            notice = "This connector endpoint is already saved."
            return false
        }
        let oldURL = profiles[index].url
        var updated = profiles
        updated[index] = .init(id: id, name: name, url: endpoint)
        guard persist(updated) else { return false }
        if endpoint != oldURL {
            checkIDs.removeValue(forKey: id)
            observations.removeValue(forKey: id)
        }
        return true
    }

    func remove(id: UUID) {
        notice = nil
        guard persist(profiles.filter { $0.id != id }) else { return }
        checkIDs.removeValue(forKey: id)
        observations.removeValue(forKey: id)
    }

    /// An explicit user action. Neither adding/loading a saved endpoint nor app
    /// startup sends anything to it. No authentication credentials are stored
    /// or sent, and this check never invokes a tool or its inference workload.
    func check(id: UUID) async {
        guard checkIDs[id] == nil, let profile = profiles.first(where: { $0.id == id }) else { return }
        let ticket = UUID()
        checkIDs[id] = ticket
        observations[id] = .init(state: .checking, httpStatus: nil, checkedAt: nil, oauthDiscoveryVerified: nil)
        let result = await ConnectorProfileProbe.check(profile.url)
        guard checkIDs[id] == ticket, profiles.contains(where: { $0.id == id && $0.url == profile.url }) else { return }
        checkIDs.removeValue(forKey: id)
        observations[id] = result
    }

    private static func validName(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 80,
              value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return value
    }

    private func persist(_ value: [ConnectorProfile]) -> Bool {
        guard storageWritable else {
            notice = "The connector configuration is read-only because its existing data could not be verified."
            return false
        }
        if hasCanonicalStore || PortsKillerStorage.pathExists(storageURL) {
            guard let current = Self.readProfiles(storageURL), current == profiles else {
                notice = "The connector configuration changed outside PortsKiller. Reopen the app before editing."
                return false
            }
        }
        guard Self.writeProfiles(value, folder: configurationFolder, file: storageURL) else {
            notice = "Could not securely save connector profiles. Existing data was preserved."
            return false
        }
        hasCanonicalStore = true
        if canRetireLegacy {
            defaults.removeObject(forKey: Self.defaultsKey)
            canRetireLegacy = false
        }
        profiles = value
        return true
    }
}

private enum ConnectorProfileProbe {
    private struct Response: Sendable {
        let status: Int
        let challenge: String?
        let object: Data?
        let initializeValid: Bool
    }
    private static let maxBody = 64 * 1024

    static func check(_ url: URL) async -> ConnectorProfileObservation {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        // Standard MCP initialize handshake. No tool calls or auth headers.
        request.httpBody = Data(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"PortsKiller","version":"1.0"}}}"#.utf8
        )
        guard let response = await send(request, deadline: deadline, initialize: true) else {
            return observation(.unavailable)
        }
        if response.status == 401 {
            let verified = await oauthDiscovery(for: url, challenge: response.challenge, deadline: deadline)
            return observation(.authRequired, status: 401, oauth: verified)
        }
        if response.status == 200 && response.initializeValid {
            return observation(.reachable, status: response.status)
        }
        return observation(.invalidResponse, status: response.status)
    }

    private static func observation(_ state: ConnectorProfileState, status: Int? = nil, oauth: Bool? = nil) -> ConnectorProfileObservation {
        .init(state: state, httpStatus: status, checkedAt: Date(), oauthDiscoveryVerified: oauth)
    }

    private static func validInitialize(_ data: Data) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["jsonrpc"] as? String == "2.0", json["id"] as? Int == 1,
              let result = json["result"] as? [String: Any],
              let version = result["protocolVersion"] as? String,
              version.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil,
              let server = result["serverInfo"] as? [String: Any],
              let name = server["name"] as? String, !name.isEmpty,
              let serverVersion = server["version"] as? String, !serverVersion.isEmpty,
              result["capabilities"] is [String: Any] else { return false }
        return true
    }

    private static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        func key(_ url: URL) -> String? {
            guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let scheme = c.scheme?.lowercased(), let host = c.host?.lowercased() else { return nil }
            let port = c.port ?? (scheme == "https" ? 443 : 80)
            return "\(scheme)|\(host)|\(port)"
        }
        guard let aKey = key(a), let bKey = key(b) else { return false }
        return aKey == bKey
    }

    private static func sameResource(_ a: URL, _ b: URL) -> Bool {
        guard sameOrigin(a, b),
              let aPath = URLComponents(url: a, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              let bPath = URLComponents(url: b, resolvingAgainstBaseURL: false)?.percentEncodedPath else { return false }
        return (aPath.isEmpty ? "/" : aPath) == (bPath.isEmpty ? "/" : bPath)
    }

    private static func sameOriginURL(_ value: String, origin: URL) -> URL? {
        guard let candidate = ConnectorProfile.validatedURL(value), sameOrigin(candidate, origin) else { return nil }
        return candidate
    }

    private static func wellKnown(_ suffix: String, for base: URL, includePath: Bool) -> URL? {
        guard var c = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        let path = c.percentEncodedPath
        c.percentEncodedPath = "/.well-known/" + suffix + (includePath && path != "/" ? path : "")
        return c.url
    }

    /// Verify only same-origin OAuth discovery. A server is allowed to use a
    /// separate authorization server, but this passive check never contacts it,
    /// and does not label cross-origin metadata as independently verified.
    private static func oauthDiscovery(for endpoint: URL, challenge: String?, deadline: Double) async -> Bool? {
        guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
        var candidates: [URL] = []
        if let challenge, let match = challenge.range(of: #"(?i)resource_metadata\s*=\s*"[^"]{1,2048}""#, options: .regularExpression),
           let start = challenge[match].firstIndex(of: "\"") {
            let value = String(challenge[challenge.index(after: start)..<challenge.index(before: match.upperBound)])
            guard let url = sameOriginURL(value, origin: endpoint),
                  let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
                  path == "/.well-known/oauth-protected-resource" || path.hasPrefix("/.well-known/oauth-protected-resource/") else { return nil }
            candidates = [url]
        } else {
            if let scoped = wellKnown("oauth-protected-resource", for: endpoint, includePath: true) { candidates.append(scoped) }
            if let root = wellKnown("oauth-protected-resource", for: endpoint, includePath: false), !candidates.contains(root) {
                candidates.append(root)
            }
        }
        var resource: [String: Any]?
        for candidate in candidates {
            guard !Task.isCancelled else { return nil }
            guard let response = await send(URLRequest(url: candidate), deadline: deadline, initialize: false),
                  response.status == 200, let bytes = response.object,
                  let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  let name = object["resource"] as? String,
                  let advertised = sameOriginURL(name, origin: endpoint),
                  sameResource(advertised, endpoint) else { continue }
            resource = object
            break
        }
        guard let resource, let servers = resource["authorization_servers"] as? [String] else { return nil }
        guard let issuer = servers.compactMap({ sameOriginURL($0, origin: endpoint) }).first else {
            return nil
        }
        guard let metadata = wellKnown("oauth-authorization-server", for: issuer, includePath: true),
              let response = await send(URLRequest(url: metadata), deadline: deadline, initialize: false),
              response.status == 200, let bytes = response.object,
              let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let issuerValue = object["issuer"] as? String,
              let advertised = sameOriginURL(issuerValue, origin: endpoint),
              sameResource(advertised, issuer),
              let authorize = object["authorization_endpoint"] as? String,
              let token = object["token_endpoint"] as? String,
              sameOriginURL(authorize, origin: endpoint) != nil,
              sameOriginURL(token, origin: endpoint) != nil,
              (object["code_challenge_methods_supported"] as? [String])?.contains("S256") == true else { return false }
        if let registration = object["registration_endpoint"] as? String,
           sameOriginURL(registration, origin: endpoint) == nil { return false }
        return true
    }

    private final class PassiveDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            // TLS certificate validation stays enabled; no HTTP auth, client
            // certificate or default-login credential may be supplied.
            switch challenge.protectionSpace.authenticationMethod {
            case NSURLAuthenticationMethodServerTrust:
                completionHandler(.performDefaultHandling, nil)
            default:
                completionHandler(.rejectProtectionSpace, nil)
            }
        }
    }

    private static func send(_ initial: URLRequest, deadline: Double, initialize: Bool) async -> Response? {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0.1, !Task.isCancelled else { return nil }
        var request = initial
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = min(remaining, 4)
        request.httpShouldHandleCookies = false
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = request.timeoutInterval
        configuration.timeoutIntervalForResource = remaining
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: PassiveDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            let status = http.statusCode
            let challenge = http.value(forHTTPHeaderField: "WWW-Authenticate")
            guard status == 200 else {
                return .init(status: status, challenge: challenge, object: nil, initializeValid: false)
            }
            let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
                .split(separator: ";").first?.trimmingCharacters(in: .whitespaces) ?? ""
            if initialize && type == "text/event-stream" {
                var line = Data(), event = Data(), count = 0
                for try await byte in bytes {
                    count += 1
                    if count > maxBody || ProcessInfo.processInfo.systemUptime >= deadline || Task.isCancelled { break }
                    if byte != 10 { line.append(byte); continue }
                    let text = String(data: line, encoding: .utf8)?.trimmingCharacters(in: .newlines) ?? ""
                    line.removeAll(keepingCapacity: true)
                    if text.isEmpty {
                        if validInitialize(event) { return .init(status: 200, challenge: nil, object: nil, initializeValid: true) }
                        event.removeAll(keepingCapacity: true)
                    } else if text.hasPrefix("data:") {
                        if !event.isEmpty { event.append(10) }
                        event.append(contentsOf: text.dropFirst(5).utf8)
                    }
                }
                return .init(status: 200, challenge: nil, object: nil, initializeValid: validInitialize(event))
            }
            guard type == "application/json" else {
                return .init(status: 200, challenge: nil, object: nil, initializeValid: false)
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < maxBody, ProcessInfo.processInfo.systemUptime < deadline,
                      !Task.isCancelled else { return .init(status: 200, challenge: nil, object: nil, initializeValid: false) }
                data.append(byte)
            }
            return .init(status: 200, challenge: nil, object: initialize ? nil : data,
                         initializeValid: initialize && validInitialize(data))
        } catch {
            return nil
        }
    }
}
