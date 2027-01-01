import Foundation
#if canImport(PortsKiller)
@testable import PortsKiller
#endif

/// No Google, real consent, real Keychain or email. Only an ephemeral local
/// callback and synthetic provider responses, usable on CLT-only hosts.
@MainActor
enum OWNGmailAuthorizationContractChecks {
    enum Failure: Error { case expectation(Int) }
    private static func check(_ condition: Bool, line: Int = #line) throws {
        guard condition else { throw Failure.expectation(line) }
    }

    private final class MemoryStore: OWNGmailSecretStore {
        var values = [String: Data]()
        var interactionModes: [Bool] = []
        // Simulates an ACL that permits an explicit owner verification, but
        // never treats that one operation as persistent background approval.
        var requireExplicitRead = false
        func get(_ key: String) throws -> Data? { try get(key, allowInteraction: false) }
        func get(_ key: String, allowInteraction: Bool) throws -> Data? {
            interactionModes.append(allowInteraction)
            if requireExplicitRead && !allowInteraction { throw OWNGmailAuthFailure.keychain(.keychainAuthenticationFailed) }
            return values[key]
        }
        func set(_ data: Data, key: String) throws { try set(data, key: key, allowInteraction: false) }
        func set(_ data: Data, key: String, allowInteraction: Bool) throws {
            interactionModes.append(allowInteraction)
            values[key] = data
        }
        func delete(_ key: String) throws { values.removeValue(forKey: key) }
    }
    private actor HTTP: OWNGmailAuthorizationHTTP {
        var identity = "1"
        var supplyRefresh = true
        var revoked = false
        var extraScope = false
        var verified = true
        var mismatch = false

        func configure(_ id: String, refresh: Bool = true, revoked: Bool = false,
                       extraScope: Bool = false, verified: Bool = true, mismatch: Bool = false) {
            self.identity = id; supplyRefresh = refresh; self.revoked = revoked
            self.extraScope = extraScope; self.verified = verified; self.mismatch = mismatch
        }
        func request(_ request: URLRequest) async throws -> (Data, Int) {
            if request.url == OWNGmailOAuth.tokenURL {
                guard request.httpMethod == "POST", let body = request.httpBody,
                      let string = String(data: body, encoding: .utf8),
                      let items = URLComponents(string: "http://x/?" + string)?.queryItems else { throw Failure.expectation(#line) }
                let fields = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
                guard fields["client_id"] == "fixture.apps.googleusercontent.com",
                      fields["client_secret"] == "fixture-client-placeholder" else { throw Failure.expectation(#line) }
                if revoked { return (Data(#"{"error":"invalid_grant"}"#.utf8), 400) }
                let id: String
                if fields["grant_type"] == "authorization_code" {
                    guard fields["code"] == "fixture-code",
                          fields["code_verifier"]?.count == 43,
                          fields["redirect_uri"]?.hasPrefix("http://127.0.0.1:") == true else { throw Failure.expectation(#line) }
                    id = identity
                } else if fields["grant_type"] == "refresh_token",
                          let refresh = fields["refresh_token"], refresh.hasPrefix("fixture-refresh-") {
                    id = String(refresh.dropFirst("fixture-refresh-".count))
                } else { throw Failure.expectation(#line) }
                var token: [String: Any] = ["access_token":"fixture-access-" + id, "token_type":"Bearer",
                    "expires_in":3600, "scope":extraScope ? OWNGmailOAuth.scope + " https://mail.google.com/" : OWNGmailOAuth.scope]
                if supplyRefresh { token["refresh_token"] = "fixture-refresh-" + id }
                return (try JSONSerialization.data(withJSONObject: token), 200)
            }
            guard request.url == OWNGmailOAuth.userInfoURL,
                  let header = request.value(forHTTPHeaderField: "Authorization"),
                  header.hasPrefix("Bearer fixture-access-") else { throw Failure.expectation(#line) }
            let actual = String(header.dropFirst("Bearer fixture-access-".count))
            let id = mismatch ? "99" : actual
            let user: [String: Any] = ["sub":id, "email":"fixture" + id + "@example.invalid", "email_verified":verified]
            return (try JSONSerialization.data(withJSONObject: user), 200)
        }
    }

    static func run() async throws {
        let state = "fixture-state"
        let port: UInt16 = 12345
        func request(_ path: String, host: String = "127.0.0.1:12345", additional: String = "") -> Data {
            Data("GET \(path) HTTP/1.1\r\nHost: \(host)\r\n\(additional)\r\n".utf8)
        }
        try check(OWNGmailLoopback.parse(request("/oauth/callback?state=fixture-state&code=fixture-code"), port: port, expectedState: state) == .code("fixture-code"))
        try check(OWNGmailLoopback.parse(request("/oauth/callback?state=wrong&code=fixture-code"), port: port, expectedState: state) == nil)
        try check(OWNGmailLoopback.parse(request("/oauth/callback?state=fixture-state&code=fixture-code", host: "localhost:12345"), port: port, expectedState: state) == nil)
        try check(OWNGmailLoopback.parse(request("/oauth/callback?state=fixture-state&state=fixture-state&code=fixture-code"), port: port, expectedState: state) == nil)
        try check(OWNGmailLoopback.parse(request("/oauth/callback?state=fixture-state&error=access_denied"), port: port, expectedState: state) == .denied)
        try check(OWNGmailLoopback.parse(request("/other?state=fixture-state&code=fixture-code"), port: port, expectedState: state) == nil)
        try check(OWNGmailLoopback.parse(request("/oauth/callback?state=fixture-state&code=fixture-code", additional: "Transfer-Encoding: chunked\r\n"), port: port, expectedState: state) == nil)
        try check(OWNGmailOAuth.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let state1 = try OWNGmailOAuth.random()
        let state2 = try OWNGmailOAuth.random()
        try check(state1.count == 43 && state1 != state2)
        let local = try OWNGmailLoopback(state: state)
        do { _ = try await local.receive(timeout: 0.02); throw Failure.expectation(#line) }
        catch OWNGmailLoopback.Failure.timedOut {}
        do { _ = try await local.receive(timeout: 0.02); throw Failure.expectation(#line) }
        catch OWNGmailLoopback.Failure.alreadyUsed {}
        let cancelled = try OWNGmailLoopback(state: state)
        cancelled.cancel()
        do { _ = try await cancelled.receive(timeout: 1); throw Failure.expectation(#line) }
        catch OWNGmailLoopback.Failure.cancelled {}

        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("own-gmail-fixture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let secretStore = MemoryStore(), http = HTTP()
        let model = OWNGmailAuthorizationModel(configurationFolder: folder, secrets: secretStore, http: http,
            openBrowser: { url in
                guard url.host == "accounts.google.com",
                      let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                      let uri = fields.first(where: { $0.name == "redirect_uri" })?.value,
                      let state = fields.first(where: { $0.name == "state" })?.value,
                      fields.first(where: { $0.name == "scope" })?.value == OWNGmailOAuth.scope,
                      fields.first(where: { $0.name == "code_challenge_method" })?.value == "S256",
                      fields.first(where: { $0.name == "code_challenge" })?.value?.count == 43,
                      fields.first(where: { $0.name == "access_type" })?.value == "offline",
                      var callback = URLComponents(string: uri), callback.host == "127.0.0.1" else { return false }
                callback.queryItems = [.init(name: "state", value: state), .init(name: "code", value: "fixture-code")]
                guard let responseURL = callback.url else { return false }
                Task { _ = try? await URLSession.shared.data(from: responseURL) }
                return true
            })
        try check(!model.isConfigured && model.accounts.isEmpty)
        do { try model.importDesktopClient(Data(#"{"web":{}}"#.utf8)); throw Failure.expectation(#line) }
        catch OWNGmailAuthFailure.invalidClient {}
        try model.importDesktopClient(Data(#"{"installed":{"client_id":"fixture.apps.googleusercontent.com","auth_uri":"https://accounts.google.com/o/oauth2/auth","token_uri":"https://oauth2.googleapis.com/token","redirect_uris":["http://localhost"],"client_secret":"fixture-client-placeholder"}}"#.utf8))
        try await model.connect()
        try check(model.accounts.count == 1 && model.accounts[0].id == OWNGmailOAuth.accountID("1"))
        let first = model.accounts[0]
        await http.configure("2")
        try await model.connect()
        try check(model.accounts.count == 2 && model.accounts[1].id == OWNGmailOAuth.accountID("2"))
        await http.configure("1", refresh: false)
        try await model.connect(reconnectAccountID: first.id)
        secretStore.interactionModes.removeAll()
        let credential = try await model.credential(accountID: first.id)
        try check(credential.accountID == first.id && credential.email == first.email)
        try check(secretStore.interactionModes == [false, false]) // client/refresh reads are noninteractive.

        // A blocked background read never opens native approval UI. Explicit
        // Verify may permit each read and a legitimate refresh rotation; the
        // mode is per call and must not leak into a later background request.
        secretStore.requireExplicitRead = true
        secretStore.interactionModes.removeAll()
        var diagnostic: OWNGmailCredentialDiagnostic?
        do {
            _ = try await model.credential(accountID: first.id, onFailure: { diagnostic = $0 })
            throw Failure.expectation(#line)
        } catch OWNGmailAuthFailure.keychain(.keychainAuthenticationFailed) {}
        try check(diagnostic == .init(stage: .clientItem, reason: .keychainAuthenticationFailed))
        try check(secretStore.interactionModes == [false])
        await http.configure("1", refresh: true)
        secretStore.interactionModes.removeAll()
        let explicitlyVerified = try await model.credential(accountID: first.id, allowInteraction: true)
        try check(explicitlyVerified.accountID == first.id && explicitlyVerified.email == first.email)
        try check(secretStore.interactionModes == [true, true, true])
        secretStore.interactionModes.removeAll()
        do { _ = try await model.credential(accountID: first.id); throw Failure.expectation(#line) }
        catch OWNGmailAuthFailure.keychain(.keychainAuthenticationFailed) {}
        try check(secretStore.interactionModes == [false])
        secretStore.requireExplicitRead = false
        secretStore.interactionModes.removeAll()
        _ = try await model.credential(accountID: first.id)
        try check(secretStore.interactionModes == [false, false, false])
        try check(model.accounts.count == 2 && model.accounts[0] == first)
        await http.configure("2")
        do { try await model.connect(reconnectAccountID: first.id); throw Failure.expectation(#line) }
        catch OWNGmailAuthFailure.accountMismatch {}
        await http.configure("1", mismatch: true)
        do { _ = try await model.credential(accountID: first.id); throw Failure.expectation(#line) }
        catch OWNGmailAuthFailure.accountMismatch {}
        await http.configure("1", revoked: true)
        do { _ = try await model.credential(accountID: first.id); throw Failure.expectation(#line) }
        catch OWNGmailAuthFailure.invalidGrant {}
        await http.configure("1", extraScope: true)
        do { _ = try await model.credential(accountID: first.id); throw Failure.expectation(#line) }
        catch OWNGmailAuthFailure.scope {}
        await http.configure("1", verified: false)
        do { _ = try await model.credential(accountID: first.id); throw Failure.expectation(#line) }
        catch OWNGmailAuthFailure.identity {}
        let metadata = try Data(contentsOf: folder.appendingPathComponent("gmail-accounts.json"))
        let saved = String(decoding: metadata, as: UTF8.self)
        try check(!saved.contains("fixture-refresh") && !saved.contains("fixture-client-placeholder") && !saved.contains("fixture-access"))
        let reloaded = OWNGmailAuthorizationModel(configurationFolder: folder, secrets: secretStore, http: http)
        try check(reloaded.accounts == model.accounts)
        try model.disconnect(accountID: first.id)
        try check(model.accounts.count == 1 && model.accounts[0].id != first.id)
        try check(secretStore.values.count == 2) // Desktop client + other account refresh.
        do { _ = try await model.credential(accountID: first.id); throw Failure.expectation(#line) }
        catch OWNGmailAuthFailure.accountMismatch {}
    }
}

#if canImport(XCTest)
import XCTest
final class OWNGmailAuthorizationTests: XCTestCase {
    @MainActor func testLocalContracts() async throws { try await OWNGmailAuthorizationContractChecks.run() }
}
#endif
