import Foundation
import LocalAuthentication
import Security

enum OperationsCostProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case digitalOcean, openAI

    var id: String { rawValue }
    var title: String { self == .digitalOcean ? "DigitalOcean" : "OpenAI" }
    var credentialHint: String {
        self == .digitalOcean ? "Billing read token" : "Organization admin API key"
    }
    var tokenPortalURL: URL {
        switch self {
        case .digitalOcean: URL(string: "https://cloud.digitalocean.com/account/api/tokens")!
        case .openAI: URL(string: "https://platform.openai.com/settings/organization/admin-keys")!
        }
    }

    fileprivate var environmentKeys: [String] {
        self == .digitalOcean ? ["DIGITALOCEAN_ACCESS_TOKEN", "DIGITALOCEAN_TOKEN"] : ["OPENAI_ADMIN_KEY"]
    }
}

enum OperationsKeychain {
    private static let service = "com.md.PortsKiller.operations"

    static func hasSavedToken(for provider: OperationsCostProvider) -> Bool {
        let context = LAContext()
        context.interactionNotAllowed = true
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: provider.rawValue,
            kSecReturnAttributes: true,
            kSecMatchLimit: kSecMatchLimitOne,
            kSecUseAuthenticationContext: context,
        ]
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    static func readToken(for provider: OperationsCostProvider) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: provider.rawValue,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let token = String(data: data, encoding: .utf8),
              !token.isEmpty else { return nil }
        return token
    }

    @discardableResult
    static func saveToken(_ token: String, for provider: OperationsCostProvider) -> Bool {
        deleteToken(for: provider)
        guard let data = token.data(using: .utf8), !data.isEmpty else { return false }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: provider.rawValue,
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlocked,
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    static func deleteToken(for provider: OperationsCostProvider) -> Bool {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: provider.rawValue,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

enum OperationsProviderCostKind: String, Codable, Sendable {
    case currentPeriodUsage, reportedUsageCosts
}

struct OperationsProviderCostSnapshot: Codable, Sendable {
    let provider: OperationsCostProvider
    let amount: Decimal
    let currency: String
    let asOf: Date
    let periodStart: Date?
    let kind: OperationsProviderCostKind
}

enum OperationsProviderCosts {
    enum Failure: LocalizedError {
        case missingCredential, rejectedCredential, unavailable, rateLimited, invalidResponse, incomplete

        var errorDescription: String? {
            switch self {
            case .missingCredential: "Enter a billing credential to refresh."
            case .rejectedCredential: "The provider rejected the credential or it lacks billing access."
            case .unavailable: "The provider could not be reached. Try again later."
            case .rateLimited: "The provider is rate limiting requests. Try again later."
            case .invalidResponse: "The provider did not return a readable billing total."
            case .incomplete: "The provider returned incomplete cost data. No partial total is shown."
            }
        }
    }

    static func configured(_ provider: OperationsCostProvider) -> Bool {
        environmentToken(provider) != nil || OperationsKeychain.hasSavedToken(for: provider)
    }

    private static func environmentToken(_ provider: OperationsCostProvider) -> String? {
        let env = ProcessInfo.processInfo.environment
        return provider.environmentKeys.compactMap { env[$0] }.first { !$0.isEmpty }
    }

    static func fetch(_ provider: OperationsCostProvider, token: String? = nil) async throws -> OperationsProviderCostSnapshot {
        guard let credential = token ?? environmentToken(provider) ?? OperationsKeychain.readToken(for: provider),
              !credential.isEmpty, credential.utf8.count <= 4_096,
              credential.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.missingCredential }

        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let now = Date()
        let start = monthStart(at: now)
        let url: URL
        switch provider {
        case .digitalOcean:
            url = URL(string: "https://api.digitalocean.com/v2/customers/my/balance")!
        case .openAI:
            var components = URLComponents(string: "https://api.openai.com/v1/organization/costs")!
            components.queryItems = [
                .init(name: "start_time", value: String(Int(start.timeIntervalSince1970))),
                .init(name: "end_time", value: String(max(Int(start.timeIntervalSince1970) + 1, Int(now.timeIntervalSince1970)))),
                .init(name: "bucket_width", value: "1d"),
                .init(name: "limit", value: "31")
            ]
            url = components.url!
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Bearer " + credential, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        do {
            let (body, response) = try await session.bytes(for: request)
            guard let response = response as? HTTPURLResponse else { throw Failure.invalidResponse }
            switch response.statusCode {
            case 200: break
            case 401, 403: throw Failure.rejectedCredential
            case 429: throw Failure.rateLimited
            default: throw Failure.unavailable
            }
            var output = Data()
            for try await byte in body {
                guard output.count < 512 * 1024 else { throw Failure.incomplete }
                output.append(byte)
            }
            data = output
        } catch let error as Failure {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Failure.unavailable
        }

        switch provider {
        case .digitalOcean: return try decodeDigitalOcean(data)
        case .openAI: return try decodeOpenAI(data, start: start, fetchedAt: now)
        }
    }

    static func decodeDigitalOcean(_ data: Data) throws -> OperationsProviderCostSnapshot {
        struct Balance: Decodable {
            let month_to_date_usage: String
            let generated_at: String
        }
        guard let response = try? JSONDecoder().decode(Balance.self, from: data),
              response.month_to_date_usage.range(of: #"^-?[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil,
              let amount = Decimal(string: response.month_to_date_usage, locale: Locale(identifier: "en_US_POSIX")),
              let asOf = parseTimestamp(response.generated_at) else { throw Failure.invalidResponse }

        return .init(provider: .digitalOcean, amount: amount, currency: "USD", asOf: asOf,
                     periodStart: nil, kind: .currentPeriodUsage)
    }

    static func decodeOpenAI(_ data: Data, start: Date, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        struct Page: Decodable {
            struct Bucket: Decodable {
                struct Result: Decodable {
                    struct Amount: Decodable {
                        let value: Decimal
                        let currency: String
                    }
                    let amount: Amount
                }
                let results: [Result]
            }
            let data: [Bucket]
            let has_more: Bool
        }
        guard let response = try? JSONDecoder().decode(Page.self, from: data) else {
            throw Failure.invalidResponse
        }
        guard !response.has_more else { throw Failure.incomplete }
        let amounts = response.data.flatMap(\.results).map(\.amount)
        guard let first = amounts.first else { throw Failure.incomplete }
        let currency = first.currency.uppercased()
        guard currency.range(of: #"^[A-Z]{3}$"#, options: .regularExpression) != nil,
              amounts.allSatisfy({ $0.currency.uppercased() == currency }) else { throw Failure.invalidResponse }
        return .init(provider: .openAI, amount: amounts.reduce(0) { $0 + $1.value },
                     currency: currency, asOf: fetchedAt, periodStart: start, kind: .reportedUsageCosts)
    }

    private static func monthStart(at date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.dateInterval(of: .month, for: date)!.start
    }

    private static func parseTimestamp(_ value: String) -> Date? {
        let format = ISO8601DateFormatter()
        if let parsed = format.date(from: value) { return parsed }
        format.formatOptions.insert(.withFractionalSeconds)
        return format.date(from: value)
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
