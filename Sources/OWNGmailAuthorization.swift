import AppKit
import Combine
import CryptoKit
import Foundation
import LocalAuthentication
import Security

struct OWNGmailAccount: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let email: String
}

struct OWNGmailAccessCredential: Sendable {
    let accountID: String
    let email: String
    let accessToken: String
}

/// Closed vocabulary for credential diagnostics. Neither OSStatus text nor
/// Google response bodies, account identifiers or credentials may escape.
struct OWNGmailCredentialDiagnostic: Codable, Equatable, Sendable {
    enum Stage: String, Codable, Sendable {
        case admission, metadata, binding, interactionGuard, clientItem, refreshItem
        case tokenRefresh, identityVerification, metadataRecheck, refreshWrite
    }
    enum Reason: String, Codable, Sendable {
        case notConfigured, metadataUnavailable, accountMismatch, busy, missingClientItem, invalidClientItem
        case missingRefreshItem, invalidRefreshItem, keychainInteractionNotAllowed, keychainInteractionRequired
        case keychainDarkWake, keychainAuthenticationFailed, keychainUserCancelled, keychainUnavailable
        case keychainAccessDenied, keychainMissingEntitlement, keychainInvalidQuery, keychainDecodeFailure
        case keychainDataUnavailable, keychainReadOnly, keychainUnknown, keychainGuardRestoreFailed
        case googleInvalidGrant, googleClientRejected, googleRateLimited, googleAccessDenied, googleServiceUnavailable
        case googleResponseRejected, googleNetwork, googleScope, googleIdentity, cancelled, other

        static func keychain(_ status: OSStatus) -> Self {
            switch status {
            case errSecInteractionNotAllowed: .keychainInteractionNotAllowed
            case errSecInteractionRequired: .keychainInteractionRequired
            case errSecInDarkWake: .keychainDarkWake
            case errSecAuthFailed: .keychainAuthenticationFailed
            case errSecUserCanceled: .keychainUserCancelled
            case errSecNotAvailable, errSecNoSuchKeychain, errSecNoDefaultKeychain, errSecInvalidKeychain: .keychainUnavailable
            case errSecNoAccessForItem, errSecRestrictedAPI: .keychainAccessDenied
            case errSecMissingEntitlement: .keychainMissingEntitlement
            case errSecParam, errSecBadReq: .keychainInvalidQuery
            case errSecDecode: .keychainDecodeFailure
            case errSecDataNotAvailable: .keychainDataUnavailable
            case errSecReadOnly, errSecReadOnlyAttr, errSecDataNotModifiable: .keychainReadOnly
            default: .keychainUnknown
            }
        }
    }
    let stage: Stage
    let reason: Reason

    static func classify(_ error: Error, stage: Stage) -> Self {
        if error is CancellationError { return .init(stage: stage, reason: .cancelled) }
        guard let failure = error as? OWNGmailAuthFailure else { return .init(stage: stage, reason: .other) }
        let reason: Reason
        switch failure {
        case .keychain(let detail): reason = detail
        case .keychainGuard(let detail): return .init(stage: .interactionGuard, reason: detail)
        case .notConfigured: reason = .notConfigured
        case .storage:
            reason = [.clientItem, .refreshItem, .refreshWrite, .interactionGuard].contains(stage) ? .keychainUnknown : .metadataUnavailable
        case .accountMismatch: reason = .accountMismatch
        case .busy: reason = .busy
        case .missingClientItem: reason = .missingClientItem
        case .invalidClientItem: reason = .invalidClientItem
        case .refreshRequired: reason = .missingRefreshItem
        case .invalidRefreshItem: reason = .invalidRefreshItem
        case .invalidGrant: reason = .googleInvalidGrant
        case .clientRejected: reason = .googleClientRejected
        case .rateLimited: reason = .googleRateLimited
        case .denied: reason = .googleAccessDenied
        case .providerUnavailable: reason = .googleServiceUnavailable
        case .providerResponseRejected: reason = .googleResponseRejected
        case .network: reason = .googleNetwork
        case .scope: reason = .googleScope
        case .identity: reason = .googleIdentity
        case .cancelled: reason = .cancelled
        default: reason = .other
        }
        return .init(stage: stage, reason: reason)
    }
}

enum OWNGmailAuthFailure: Error, LocalizedError, Equatable, Sendable {
    case invalidClient, notConfigured, storage, busy, browser, random, cancelled
    case denied, callback, network, invalidGrant, scope, identity, refreshRequired, accountMismatch
    case missingClientItem, invalidClientItem, invalidRefreshItem
    case clientRejected, rateLimited, providerUnavailable, providerResponseRejected
    case keychain(OWNGmailCredentialDiagnostic.Reason), keychainGuard(OWNGmailCredentialDiagnostic.Reason)
    var errorDescription: String? {
        switch self {
        case .invalidClient: "Import an OAuth Desktop client JSON from Google Cloud."
        case .notConfigured: "Import a Desktop OAuth client first."
        case .storage: "Secure account storage is unavailable."
        case .busy: "An authorization or refresh is already in progress."
        case .browser: "Could not open the system browser."
        case .random: "Could not generate authorization security values."
        case .cancelled: "Authorization cancelled."
        case .denied: "Google authorization was declined."
        case .callback: "Authorization callback expired or was rejected."
        case .network: "Google authorization service was unavailable."
        case .invalidGrant: "Google authorization expired or was revoked. Reconnect the account."
        case .scope: "Google did not grant the expected send-only email scopes."
        case .identity: "Google did not confirm a verified account."
        case .refreshRequired: "Google did not return offline access. Reconnect and approve access."
        case .accountMismatch: "Google returned a different account. Use the selected account."
        case .missingClientItem: "The configured OAuth client is missing from Keychain. Import that client again."
        case .invalidClientItem: "The saved OAuth client could not be validated."
        case .invalidRefreshItem: "The saved Google authorization could not be validated. Reconnect the account."
        case .clientRejected: "Google rejected the configured OAuth client. Check its application settings."
        case .rateLimited: "Google rate-limited the authorization request. Wait before retrying."
        case .providerUnavailable: "Google authorization is temporarily unavailable."
        case .providerResponseRejected: "Google rejected the authorization request."
        case .keychain(let reason), .keychainGuard(let reason):
            switch reason {
            case .keychainInteractionNotAllowed, .keychainInteractionRequired, .keychainDarkWake, .keychainAuthenticationFailed:
                "Keychain denied or requires owner interaction. Verify access when the Mac is unlocked."
            case .keychainUserCancelled: "Keychain authorization was cancelled."
            default: "Secure account storage is unavailable."
            }
        }
    }
}

struct OWNGmailDesktopClient: Codable, Equatable, Sendable {
    let clientID: String
    let clientSecret: String?
    static func validID(_ value: String) -> Bool {
        value.utf8.count <= 256 && value.range(of: #"^[A-Za-z0-9_-]+\.apps\.googleusercontent\.com$"#, options: .regularExpression) != nil
    }
    static func importJSON(_ data: Data) throws -> Self {
        guard data.count <= 65536,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["web"] == nil, let installed = object["installed"] as? [String: Any],
              let id = installed["client_id"] as? String, validID(id),
              installed["auth_uri"] as? String == "https://accounts.google.com/o/oauth2/auth" ||
                installed["auth_uri"] as? String == "https://accounts.google.com/o/oauth2/v2/auth",
              installed["token_uri"] as? String == "https://oauth2.googleapis.com/token",
              let redirects = installed["redirect_uris"] as? [String],
              redirects.contains(where: { $0 == "http://localhost" || $0 == "http://127.0.0.1" }) else {
            throw OWNGmailAuthFailure.invalidClient
        }
        let secret = installed["client_secret"] as? String
        guard installed["client_secret"] == nil || (secret.map(Self.validSecret) ?? false)
        else { throw OWNGmailAuthFailure.invalidClient }
        return Self(clientID: id, clientSecret: secret)
    }
    static func validSecret(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 8192 && value.utf8.allSatisfy { (33...126).contains($0) }
    }
}

protocol OWNGmailSecretStore {
    func get(_ key: String) throws -> Data?
    func set(_ data: Data, key: String) throws
    func delete(_ key: String) throws
    // A per-operation allowance, never saved or shared with another request.
    func get(_ key: String, allowInteraction: Bool) throws -> Data?
    func set(_ data: Data, key: String, allowInteraction: Bool) throws
}

extension OWNGmailSecretStore {
    // Non-Keychain fixture stores do not need to prompt; their old contract
    // remains compatible unless they explicitly exercise interaction modes.
    func get(_ key: String, allowInteraction: Bool) throws -> Data? { try get(key) }
    func set(_ data: Data, key: String, allowInteraction: Bool) throws { try set(data, key: key) }
}

/// Stable across ordinary app updates/renames using the same signed bundle.
/// No secret reads on initial UI metadata load, no environment fallback.
struct OWNGmailKeychain: OWNGmailSecretStore {
    private static let service = "com.md.PortsKiller.own.gmail.oauth.v1"
    private func query(_ key: String, allowInteraction: Bool = false) -> [String: Any] {
        // Only the explicit owner Verify operation passes true. This merely
        // allows the OS to present its authorization UI; it grants nothing.
        let context = LAContext()
        context.interactionNotAllowed = !allowInteraction
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
                kSecAttrAccount as String: key, kSecAttrSynchronizable as String: false,
                kSecUseAuthenticationContext as String: context]
    }
    func get(_ key: String) throws -> Data? { try get(key, allowInteraction: false) }
    func get(_ key: String, allowInteraction: Bool) throws -> Data? {
        var request = query(key, allowInteraction: allowInteraction)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw OWNGmailAuthFailure.keychain(.keychain(status)) }
        guard let data = item as? Data, data.count <= 65536 else { throw OWNGmailAuthFailure.keychain(.keychainDecodeFailure) }
        return data
    }
    func set(_ data: Data, key: String) throws { try set(data, key: key, allowInteraction: false) }
    func set(_ data: Data, key: String, allowInteraction: Bool) throws {
        guard data.count <= 65536 else { throw OWNGmailAuthFailure.storage }
        let request = query(key, allowInteraction: allowInteraction)
        let status = SecItemUpdate(request as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var new = request
            new[kSecValueData as String] = data
            let inserted = SecItemAdd(new as CFDictionary, nil)
            guard inserted == errSecSuccess else { throw OWNGmailAuthFailure.keychain(.keychain(inserted)) }
        } else if status != errSecSuccess { throw OWNGmailAuthFailure.keychain(.keychain(status)) }
    }
    func delete(_ key: String) throws {
        let result = SecItemDelete(query(key) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw OWNGmailAuthFailure.keychain(.keychain(result)) }
    }
}

protocol OWNGmailAuthorizationHTTP: Sendable {
    func request(_ request: URLRequest) async throws -> (Data, Int)
}

struct OWNGmailAuthorizationURLSession: OWNGmailAuthorizationHTTP {
    private final class Delegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
                              ? .performDefaultHandling : .rejectProtectionSpace, nil)
        }
    }
    func request(_ request: URLRequest) async throws -> (Data, Int) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: Delegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, raw) = try await session.bytes(for: request)
            guard let response = raw as? HTTPURLResponse else { throw OWNGmailAuthFailure.network }
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < 65536 else { throw OWNGmailAuthFailure.network }
                data.append(byte)
            }
            return (data, response.statusCode)
        } catch is CancellationError { throw OWNGmailAuthFailure.cancelled }
        catch { throw OWNGmailAuthFailure.network } // Never propagate request/response strings.
    }
}

enum OWNGmailOAuth {
    static let scope = "openid email https://www.googleapis.com/auth/gmail.send"
    static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!
    static let userInfoURL = URL(string: "https://openidconnect.googleapis.com/v1/userinfo")!
    private static let authorizationURL = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!

    struct Token: Decodable, Sendable {
        let access_token: String
        let refresh_token: String?
        let token_type: String
        let expires_in: Int
        let scope: String?
    }

    static func random() throws -> String {
        var random = Data(count: 32)
        let status = random.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard status == errSecSuccess else { throw OWNGmailAuthFailure.random }
        return base64URL(random)
    }
    private static func base64URL(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func challenge(_ verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }
    static func accountID(_ sub: String) -> String {
        SHA256.hash(data: Data(("google:" + sub).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func authorizationURL(clientID: String, redirect: String, state: String, verifier: String,
                                 loginHint: String? = nil) -> URL {
        var url = URLComponents(url: authorizationURL, resolvingAgainstBaseURL: false)!
        url.queryItems = [
            .init(name: "client_id", value: clientID), .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: scope),
            .init(name: "state", value: state), .init(name: "code_challenge", value: challenge(verifier)),
            .init(name: "code_challenge_method", value: "S256"), .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent select_account")
        ]
        if let loginHint { url.queryItems?.append(.init(name: "login_hint", value: loginHint)) }
        return url.url!
    }

    static func token(client: OWNGmailDesktopClient, fields: [String: String],
                      isRefresh: Bool, http: any OWNGmailAuthorizationHTTP) async throws -> Token {
        var parameters = fields
        parameters["client_id"] = client.clientID
        if let secret = client.clientSecret { parameters["client_secret"] = secret }
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(parameters.keys.sorted().map {
            "\(formEncode($0))=\(formEncode(parameters[$0]!))"
        }.joined(separator: "&").utf8)
        let (body, status) = try await http.request(request)
        if status != 200 {
            let error = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"] as? String
            switch error {
            case "invalid_grant": throw OWNGmailAuthFailure.invalidGrant
            case "invalid_client", "unauthorized_client": throw OWNGmailAuthFailure.clientRejected
            case "access_denied": throw OWNGmailAuthFailure.denied
            case "invalid_scope": throw OWNGmailAuthFailure.scope
            default:
                if status == 429 { throw OWNGmailAuthFailure.rateLimited }
                if (500...599).contains(status) { throw OWNGmailAuthFailure.providerUnavailable }
                throw OWNGmailAuthFailure.providerResponseRejected
            }
        }
        guard body.count <= 65536, let token = try? JSONDecoder().decode(Token.self, from: body),
              token.token_type.caseInsensitiveCompare("Bearer") == .orderedSame,
              OWNGmailDesktopClient.validSecret(token.access_token), (1...86400).contains(token.expires_in),
              token.refresh_token.map(OWNGmailDesktopClient.validSecret) ?? true else { throw OWNGmailAuthFailure.providerResponseRejected }
        if let granted = token.scope {
            let normalized = Set(granted.split(separator: " ").map {
                $0 == "https://www.googleapis.com/auth/userinfo.email" ? "email" : String($0)
            })
            guard normalized == Set(scope.split(separator: " ").map(String.init)) else { throw OWNGmailAuthFailure.scope }
        } else if !isRefresh { throw OWNGmailAuthFailure.scope }
        return token
    }

    @MainActor static func verifiedAccount(token: String, http: any OWNGmailAuthorizationHTTP) async throws -> OWNGmailAccount {
        struct UserInfo: Decodable { let sub: String; let email: String; let email_verified: Bool }
        var request = URLRequest(url: userInfoURL)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (data, status) = try await http.request(request)
        if status == 429 { throw OWNGmailAuthFailure.rateLimited }
        if (500...599).contains(status) { throw OWNGmailAuthFailure.providerUnavailable }
        if status == 401 || status == 403 { throw OWNGmailAuthFailure.denied }
        guard status == 200, data.count <= 65536,
              let user = try? JSONDecoder().decode(UserInfo.self, from: data),
              user.email_verified, !user.sub.isEmpty, user.sub.utf8.count <= 256,
              user.sub.utf8.allSatisfy({ (33...126).contains($0) }),
              let email = OWNWakeProfilesModel.validatedEmail(user.email),
              email == user.email else { throw OWNGmailAuthFailure.identity }
        return .init(id: accountID(user.sub), email: email)
    }
    private static func formEncode(_ string: String) -> String {
        string.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"))!
    }
}

@MainActor
final class OWNGmailAuthorizationModel: ObservableObject {
    static let shared = OWNGmailAuthorizationModel()
    @Published private(set) var accounts: [OWNGmailAccount] = []
    @Published private(set) var isConfigured = false
    @Published private(set) var isBusy = false
    @Published private(set) var notice: String?
    @Published private(set) var isWritable = true
    private var clientID: String?
    private var canonical: Data?
    private var inFlight = Set<String>()
    private let folder: URL
    private var file: URL { folder.appendingPathComponent("gmail-accounts.json") }
    private let secrets: any OWNGmailSecretStore
    private let http: any OWNGmailAuthorizationHTTP
    private let openBrowser: @MainActor (URL) -> Bool
    private var listener: OWNGmailLoopback?
    private var authorizationGeneration = UUID()

    private struct Metadata: Codable {
        let version: Int
        let clientID: String?
        let accounts: [OWNGmailAccount]
    }

    init(configurationFolder: URL = PortsKillerStorage.configurationDirectory,
         secrets: any OWNGmailSecretStore = OWNGmailKeychain(),
         http: any OWNGmailAuthorizationHTTP = OWNGmailAuthorizationURLSession(),
         openBrowser: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.openBrowser = openBrowser
        self.folder = configurationFolder
        self.secrets = secrets
        self.http = http
        if PortsKillerStorage.pathExists(file) {
            guard let data = read(), let info = Self.decode(data) else {
                isWritable = false
                notice = "Google account settings could not be read safely."
                return
            }
            canonical = data
            clientID = info.clientID
            accounts = info.accounts
            isConfigured = info.clientID != nil
        }
    }

    func importDesktopClient(_ data: Data) throws {
        guard !isBusy, inFlight.isEmpty else { throw OWNGmailAuthFailure.busy }
        let client = try OWNGmailDesktopClient.importJSON(data)
        guard accounts.isEmpty || client.clientID == clientID else { throw OWNGmailAuthFailure.accountMismatch }
        try verifyStorage()
        let key = clientKey(client.clientID)
        try secrets.set(JSONEncoder().encode(client), key: key)
        try persist(client: client.clientID, accounts: accounts)
        notice = nil
    }

    func cancel() {
        authorizationGeneration = UUID()
        listener?.cancel()
    }

    /// Must be invoked by an owner action. System browser shows actual Google
    /// consent; no browser credential extraction or silent sign-in.
    func connect(reconnectAccountID: String? = nil) async throws {
        guard !isBusy, inFlight.isEmpty else { throw OWNGmailAuthFailure.busy }
        try verifyStorage()
        let client = try readClient()
        let old = reconnectAccountID.flatMap { id in accounts.first(where: { $0.id == id }) }
        guard reconnectAccountID == nil || old != nil else { throw OWNGmailAuthFailure.accountMismatch }
        isBusy = true; notice = nil
        let generation = UUID()
        authorizationGeneration = generation
        defer { listener?.cancel(); listener = nil; isBusy = false }
        let state = try OWNGmailOAuth.random(), verifier = try OWNGmailOAuth.random()
        let local = try OWNGmailLoopback(state: state)
        listener = local
        let redirect = local.redirectURI
        let authURL = OWNGmailOAuth.authorizationURL(clientID: client.clientID, redirect: redirect,
                                                    state: state, verifier: verifier, loginHint: old?.email)
        guard openBrowser(authURL) else { throw OWNGmailAuthFailure.browser }
        let code: String
        do { code = try await local.receive() } catch OWNGmailLoopback.Failure.denied {
            throw OWNGmailAuthFailure.denied
        } catch OWNGmailLoopback.Failure.cancelled {
            throw OWNGmailAuthFailure.cancelled
        } catch { throw OWNGmailAuthFailure.callback }
        try ensureCurrent(generation)
        let token = try await OWNGmailOAuth.token(client: client, fields: [
            "grant_type":"authorization_code", "code":code, "redirect_uri":redirect, "code_verifier":verifier
        ], isRefresh: false, http: http)
        try ensureCurrent(generation)
        let account = try await OWNGmailOAuth.verifiedAccount(token: token.access_token, http: http)
        try ensureCurrent(generation)
        if let old, account.id != old.id { throw OWNGmailAuthFailure.accountMismatch }
        try storeAuthorized(account: account, refresh: token.refresh_token, client: client)
    }

    /// Verified send capability is acquired for exactly the selected account,
    /// not from a default mailbox. Access tokens live only in memory.
    func credential(accountID: String, allowInteraction: Bool = false,
                    onFailure: ((OWNGmailCredentialDiagnostic) -> Void)? = nil) async throws -> OWNGmailAccessCredential {
        var stage: OWNGmailCredentialDiagnostic.Stage = .admission
        do {
            guard !isBusy, inFlight.insert(accountID).inserted else { throw OWNGmailAuthFailure.busy }
            defer { inFlight.remove(accountID) }
            stage = .metadata
            try verifyStorage()
            stage = .binding
            guard let account = accounts.first(where: { $0.id == accountID }) else { throw OWNGmailAuthFailure.accountMismatch }
            stage = .interactionGuard
            let (client, refresh) = try withoutBackgroundKeychainInteraction(allowInteraction: allowInteraction) {
                stage = .clientItem
                let client = try readClient(allowInteraction: allowInteraction)
                stage = .refreshItem
                guard let data = try secrets.get(refreshKey(account.id, client.clientID), allowInteraction: allowInteraction) else { throw OWNGmailAuthFailure.refreshRequired }
                guard let refresh = String(data: data, encoding: .utf8),
                      OWNGmailDesktopClient.validSecret(refresh) else { throw OWNGmailAuthFailure.invalidRefreshItem }
                return (client, refresh)
            }
            stage = .tokenRefresh
            let token = try await OWNGmailOAuth.token(client: client,
                fields: ["grant_type":"refresh_token", "refresh_token":refresh], isRefresh: true, http: http)
            stage = .identityVerification
            let verified = try await OWNGmailOAuth.verifiedAccount(token: token.access_token, http: http)
            guard verified == account else { throw OWNGmailAuthFailure.accountMismatch }
            try Task.checkCancellation()
            stage = .metadataRecheck
            try verifyStorage()
            if let replacement = token.refresh_token {
                stage = .refreshWrite
                try withoutBackgroundKeychainInteraction(allowInteraction: allowInteraction) {
                    try secrets.set(Data(replacement.utf8), key: refreshKey(account.id, client.clientID), allowInteraction: allowInteraction)
                }
            }
            return .init(accountID: account.id, email: account.email, accessToken: token.access_token)
        } catch {
            // A callback carries only the known stage/reason vocabulary. Keep
            // the caller's existing typed error contract, never raw strings.
            onFailure?(.classify(error, stage: stage))
            throw error
        }
    }

    // Legacy macOS file-backed Keychain can present an ACL dialog even with
    // LAContext.interactionNotAllowed. The process-local legacy UI guard
    // applies only to these synchronous reads/writes; restore it before any
    // suspension. Manual owner-initiated verification may request consent.
    private func withoutBackgroundKeychainInteraction<T>(allowInteraction: Bool, _ operation: () throws -> T) throws -> T {
        guard !allowInteraction, secrets is OWNGmailKeychain else { return try operation() }
        var previous = DarwinBoolean(false)
        let prior = SecKeychainGetUserInteractionAllowed(&previous)
        guard prior == errSecSuccess else { throw OWNGmailAuthFailure.keychainGuard(.keychain(prior)) }
        let disabled = SecKeychainSetUserInteractionAllowed(false)
        guard disabled == errSecSuccess else { throw OWNGmailAuthFailure.keychainGuard(.keychain(disabled)) }
        // Restore synchronously before any await, on both success and error.
        // If restoration itself fails, fail closed; do not return a credential.
        let result = Result { try operation() }
        guard SecKeychainSetUserInteractionAllowed(previous.boolValue) == errSecSuccess else {
            throw OWNGmailAuthFailure.keychainGuard(.keychainGuardRestoreFailed)
        }
        return try result.get()
    }

    /// Local disconnect only. It never revokes other OAuth grants for the
    /// owner's Google Cloud project; Google Account security can revoke them.
    func disconnect(accountID: String) throws {
        guard !isBusy, inFlight.isEmpty else { throw OWNGmailAuthFailure.busy }
        try verifyStorage()
        guard let clientID, accounts.contains(where: { $0.id == accountID }) else { return }
        try secrets.delete(refreshKey(accountID, clientID))
        try persist(client: clientID, accounts: accounts.filter { $0.id != accountID })
    }

    private func ensureCurrent(_ generation: UUID) throws {
        guard authorizationGeneration == generation, !Task.isCancelled else { throw OWNGmailAuthFailure.cancelled }
    }
    private func readClient(allowInteraction: Bool = false) throws -> OWNGmailDesktopClient {
        guard let clientID else { throw OWNGmailAuthFailure.notConfigured }
        guard let data = try secrets.get(clientKey(clientID), allowInteraction: allowInteraction) else { throw OWNGmailAuthFailure.missingClientItem }
        guard let client = try? JSONDecoder().decode(OWNGmailDesktopClient.self, from: data),
              client.clientID == clientID, OWNGmailDesktopClient.validID(clientID),
              client.clientSecret.map(OWNGmailDesktopClient.validSecret) ?? true else { throw OWNGmailAuthFailure.invalidClientItem }
        return client
    }
    private func storeAuthorized(account: OWNGmailAccount, refresh: String?, client: OWNGmailDesktopClient) throws {
        try verifyStorage()
        let key = refreshKey(account.id, client.clientID)
        var updated = accounts
        let existing = updated.firstIndex(where: { $0.id == account.id })
        guard existing != nil || updated.count < 64 else { throw OWNGmailAuthFailure.storage }
        if let refresh {
            try secrets.set(Data(refresh.utf8), key: key)
        } else {
            // Google may omit refresh_token on reconnect; never clear it.
            guard existing != nil, let current = try secrets.get(key),
                  let value = String(data: current, encoding: .utf8), OWNGmailDesktopClient.validSecret(value)
            else { throw OWNGmailAuthFailure.refreshRequired }
        }
        if let existing { updated[existing] = account } else { updated.append(account) }
        do { try persist(client: client.clientID, accounts: updated) }
        catch {
            if existing == nil { try? secrets.delete(key) }
            throw error
        }
    }
    private func clientKey(_ id: String) -> String { "desktop:" + OWNGmailOAuth.accountID(id) }
    private func refreshKey(_ id: String, _ client: String) -> String { "refresh:" + OWNGmailOAuth.accountID(client) + ":" + id }
    private func read() -> Data? { PortsKillerStorage.readPrivateFile(file, maxBytes: 65536, requirePrivateParent: true) }
    private static func decode(_ data: Data) -> Metadata? {
        guard data.count <= 65536,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys).isSubset(of: ["version", "clientID", "accounts"]),
              let rows = object["accounts"] as? [[String: Any]], rows.allSatisfy({ Set($0.keys) == ["id", "email"] }),
              let result = try? JSONDecoder().decode(Metadata.self, from: data),
              result.version == 1, result.accounts.count <= 64,
              result.clientID.map(OWNGmailDesktopClient.validID) ?? result.accounts.isEmpty,
              Set(result.accounts.map(\.id)).count == result.accounts.count,
              result.accounts.allSatisfy({ $0.id.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil
                && OWNWakeProfilesModel.validatedEmail($0.email) == $0.email }) else { return nil }
        return result
    }
    private func verifyStorage() throws {
        guard isWritable else { throw OWNGmailAuthFailure.storage }
        if let canonical {
            guard read() == canonical else { isWritable = false; throw OWNGmailAuthFailure.storage }
        } else if PortsKillerStorage.pathExists(file) { isWritable = false; throw OWNGmailAuthFailure.storage }
    }
    private func persist(client: String?, accounts values: [OWNGmailAccount]) throws {
        try verifyStorage()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(Metadata(version: 1, clientID: client, accounts: values)),
              Self.decode(data) != nil, PortsKillerStorage.ensurePrivateDirectory(folder),
              PortsKillerStorage.atomicPrivateWrite(data, to: file), read() == data
        else { throw OWNGmailAuthFailure.storage }
        clientID = client; accounts = values; isConfigured = client != nil; canonical = data
    }
}
