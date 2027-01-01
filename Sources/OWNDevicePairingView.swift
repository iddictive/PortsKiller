import Foundation
import SwiftUI

private typealias PairingState<Value> = SwiftUI.State<Value>

/// Owner-local control plane. No public bearer token or device credential is
/// exposed by this view. The separate public client must possess its original
/// device code and poll the OAuth server after the user approves here.
struct OWNDevicePairingRequest: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let userCode: String
    let clientName: String
    let clientID: String
    let alias: String
    let expiresAt: Double
    let status: String
    enum CodingKeys: String, CodingKey {
        case id, userCode = "user_code", clientName = "client_name", clientID = "client_id", alias, expiresAt = "expires_at", status
    }
    var valid: Bool {
        (32...64).contains(id.count) && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        && userCode.range(of: #"^[BCDFGHJKLMNPQRSTVWXYZ]{5}-[BCDFGHJKLMNPQRSTVWXYZ]{5}$"#, options: .regularExpression) != nil
        && !clientName.isEmpty && clientName.utf8.count <= 256 && !clientName.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        && !clientID.isEmpty && clientID.utf8.count <= 128 && OWNClientPolicySnapshot.validAlias(alias)
        && expiresAt.isFinite && expiresAt > 0 && status == "pending"
    }
}

private struct OWNDevicePairingResponse: Decodable, Sendable {
    let ok: Bool
    let enabled: Bool
    let requests: [OWNDevicePairingRequest]
    let pairingOpenUntil: Double?
    enum CodingKeys: String, CodingKey { case ok, enabled, requests, pairingOpenUntil = "pairing_open_until" }
}

private final class OWNDevicePairingNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}

private enum OWNDevicePairingAPI {
    static func call(body: Data? = nil) async throws -> OWNDevicePairingResponse {
        guard let token = OWNLocalBridgeAuth.loadStaticToken() else { throw URLError(.userAuthenticationRequired) }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3; config.timeoutIntervalForResource = 5
        config.requestCachePolicy = .reloadIgnoringLocalCacheData; config.urlCache = nil
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        config.connectionProxyDictionary = ["HTTPEnable": false, "HTTPSEnable": false, "SOCKSEnable": false]
        let session = URLSession(configuration: config, delegate: OWNDevicePairingNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var req = URLRequest(url: URL(string: "http://127.0.0.1:8787/own/device-authorization")!)
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.httpMethod = "POST"; req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (bytes, response) = try await session.bytes(for: req)
        guard let http = response as? HTTPURLResponse, http.url == req.url,
              (200...299).contains(http.statusCode), http.expectedContentLength <= 64 * 1024 else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes { guard data.count < 64*1024 else { throw URLError(.dataLengthExceedsMaximum) }; data.append(byte) }
        let value = try JSONDecoder().decode(OWNDevicePairingResponse.self, from: data)
        guard value.ok, value.requests.count <= 16, value.requests.allSatisfy(\.valid),
              Set(value.requests.map(\.id)).count == value.requests.count,
              value.pairingOpenUntil.map({ $0.isFinite && $0 >= 0 }) ?? true
        else { throw URLError(.badServerResponse) }
        return value
    }
}

@MainActor
struct OWNDevicePairingView: View {
    let serviceRunning: Bool
    let showHostSettings: () -> Void
    @PairingState private var response: OWNDevicePairingResponse?
    @PairingState private var pending: OWNDevicePairingRequest?
    @PairingState private var confirmationCode = ""
    @PairingState private var busy = false
    @PairingState private var notice: String?
    @PairingState private var showPairing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup(isExpanded: $showPairing) {
                VStack(alignment: .leading, spacing: 9) {
                    if let response, response.enabled {
                        if let deadline = response.pairingOpenUntil, deadline > Date().timeIntervalSince1970 {
                            Text("Pairing open until \(Date(timeIntervalSince1970: deadline).formatted(date: .omitted, time: .shortened))").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.positive)
                        } else {
                            Button("Open pairing for 5 minutes") { Task { await submit(["action":"open_pairing"]) } }
                                .buttonStyle(WorkspaceButton(restingFill: true)).disabled(busy || !serviceRunning)
                        }
                        if response.requests.isEmpty { Text("No pending connections").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk) }
                        ForEach(response.requests) { request in
                            HStack(spacing: 8) {
                                WorkspaceIconSlot(symbol: "desktopcomputer", size: 28)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: request.clientName).font(.system(size: 12, weight: .semibold))
                                    Text(verbatim: request.userCode).font(.system(size: 15, weight: .medium, design: .monospaced))
                                    Text("Expires \(Date(timeIntervalSince1970: request.expiresAt).formatted(date: .omitted, time: .shortened))").font(.system(size: 10)).foregroundStyle(WorkspaceStyle.mutedInk)
                                }
                                Spacer()
                                Button("Deny", role: .destructive) { Task { await decide(request, action: "deny") } }.buttonStyle(WorkspaceButton())
                                Button("Review") { confirmationCode = ""; pending = request }.buttonStyle(WorkspacePrimaryButton())
                            }.disabled(busy || request.expiresAt <= Date().timeIntervalSince1970)
                            WorkspaceSeparator()
                        }
                    } else if response?.enabled == false {
                        Button("Enable cloud device pairing in Host settings") { showHostSettings() }.buttonStyle(WorkspaceButton(restingFill: true))
                    } else {
                        Text("Pairing status unavailable. Check the host connection.").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.caution)
                    }
                    if let notice { Text(notice).font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk) }
                }.padding(.vertical, 5)
            } label: {
                HStack(spacing: 6) {
                    Text("Pair cloud client").font(.system(size: 13, weight: .semibold))
                    if let count = response?.requests.count, count > 0 { Text("\(count) pending").font(.system(size: 11, weight: .medium)).foregroundStyle(WorkspaceStyle.caution) }
                }
            }
        }
        .onChange(of: response?.requests.count) { count in if (count ?? 0) > 0 { showPairing = true } }
        .task(id: serviceRunning) {
            guard serviceRunning else { response = nil; return }
            while !Task.isCancelled {
                if !busy { await refresh() }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .alert("Authorize cloud client?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { request in
            TextField("Code shown by cloud client", text: $confirmationCode)
            Button("Cancel", role: .cancel) { pending = nil }
            Button("Authorize") {
                guard confirmationCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == request.userCode else { notice = "Code did not match. No access granted."; pending = nil; return }
                pending = nil
                Task { await decide(request, action: "approve") }
            }
        } message: { request in
            Text("Compare the code from the cloud request, then enter it here to authorize \(request.clientName). Board and file permissions must still be granted separately.")
        }
        .accessibilityIdentifier("own.device-pairing")
    }

    private func refresh() async {
        do { response = try await OWNDevicePairingAPI.call() }
        catch { response = nil }
    }
    private func decide(_ request: OWNDevicePairingRequest, action: String) async {
        guard request.expiresAt > Date().timeIntervalSince1970 else { notice = "Pairing request expired."; return }
        await submit(["action":action,"request_id":request.id,"user_code":request.userCode,"expected_status":"pending"])
    }
    private func submit(_ body: [String:String]) async {
        guard !busy, serviceRunning else { return }; busy = true; defer { busy = false }
        do {
            response = try await OWNDevicePairingAPI.call(body: JSONEncoder().encode(body))
            switch body["action"] {
            case "approve": notice = "Authorization confirmed. Set the new client's Board and tool access in Clients."
            case "deny": notice = "Connection denied."
            default: notice = "Pairing window opened."
            }
        } catch { notice = "Pairing action was not confirmed. Check current requests before retrying."; await refresh() }
    }
}
