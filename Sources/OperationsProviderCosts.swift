import Foundation
import LocalAuthentication
import Security

enum OperationsCostProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    // AI & Models
    case openAI
    case anthropic
    case openRouter
    case deepSeek
    case xAI
    case fal
    case elevenLabs
    case firecrawl
    case tavily

    // Cloud & Hosting
    case vercel
    case cloudflare
    case railway
    case digitalOcean

    // Databases & Infra
    case supabase
    case neon
    case resend

    // Dev Tools
    case github
    case cursor
    case postHog
    case stripe

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openAI: "OpenAI"
        case .anthropic: "Anthropic"
        case .openRouter: "OpenRouter"
        case .deepSeek: "DeepSeek"
        case .xAI: "xAI"
        case .fal: "fal.ai"
        case .elevenLabs: "ElevenLabs"
        case .firecrawl: "Firecrawl"
        case .tavily: "Tavily"
        case .vercel: "Vercel"
        case .cloudflare: "Cloudflare"
        case .railway: "Railway"
        case .digitalOcean: "DigitalOcean"
        case .supabase: "Supabase"
        case .neon: "Neon"
        case .resend: "Resend"
        case .github: "GitHub"
        case .cursor: "Cursor"
        case .postHog: "PostHog"
        case .stripe: "Stripe"
        }
    }

    var category: SpendingProviderCategory {
        switch self {
        case .openAI, .anthropic, .openRouter, .deepSeek, .xAI, .fal, .elevenLabs, .firecrawl, .tavily:
            .aiModels
        case .vercel, .cloudflare, .railway, .digitalOcean:
            .cloudHosting
        case .supabase, .neon, .resend:
            .databasesInfra
        case .github, .cursor, .postHog, .stripe:
            .devTools
        }
    }

    var symbolName: String {
        switch self {
        case .openAI: "sparkles"
        case .anthropic: "brain.head.profile"
        case .openRouter: "point.3.connected.trianglepath.dotted"
        case .deepSeek: "waveform.path.ecg"
        case .xAI: "xmark.circle"
        case .fal: "bolt.horizontal.circle"
        case .elevenLabs: "waveform"
        case .firecrawl: "flame"
        case .tavily: "magnifyingglass.circle"
        case .vercel: "triangle"
        case .cloudflare: "cloud"
        case .railway: "tram"
        case .digitalOcean: "drop"
        case .supabase: "cylinder.split.1x2"
        case .neon: "bolt.circle"
        case .resend: "envelope"
        case .github: "chevron.left.forwardslash.chevron.right"
        case .cursor: "cursorarrow.rays"
        case .postHog: "chart.bar.xaxis"
        case .stripe: "creditcard"
        }
    }

    var dataModeLabel: String {
        switch self {
        case .openAI, .anthropic, .elevenLabs, .cloudflare, .railway, .digitalOcean, .github, .cursor, .postHog, .stripe:
            "Spend USD"
        case .openRouter, .deepSeek, .xAI, .fal:
            "Credits"
        case .vercel:
            "FOCUS"
        case .firecrawl, .tavily, .resend:
            "Quota"
        case .neon:
            "Meters"
        case .supabase:
            "Plan"
        }
    }

    var credentialHint: String {
        switch self {
        case .openAI: "Organization admin API key"
        case .anthropic: "Organization admin API key (sk-ant-admin...)"
        case .openRouter: "Management or API key"
        case .deepSeek: "DeepSeek API key"
        case .xAI: "Management API key"
        case .fal: "Admin API key"
        case .elevenLabs: "API key (user_read)"
        case .firecrawl: "Firecrawl API key"
        case .tavily: "Tavily API key (tvly-...)"
        case .vercel: "Personal or team access token"
        case .cloudflare: "API token (Account Billing:Read)"
        case .railway: "Account or workspace API token"
        case .digitalOcean: "Billing read token"
        case .supabase: "Personal access token (sbp_...)"
        case .neon: "Organization API key"
        case .resend: "Resend API key (re_...)"
        case .github: "Fine-grained PAT (Billing read)"
        case .cursor: "Team admin API key"
        case .postHog: "Personal API key (billing:read)"
        case .stripe: "Restricted key (Balance Transactions:Read)"
        }
    }

    var tokenPortalURL: URL {
        switch self {
        case .openAI: Self.staticURL("https://platform.openai.com/settings/organization/admin-keys")
        case .anthropic: Self.staticURL("https://platform.claude.com/settings/admin-keys")
        case .openRouter: Self.staticURL("https://openrouter.ai/settings/keys")
        case .deepSeek: Self.staticURL("https://platform.deepseek.com/api_keys")
        case .xAI: Self.staticURL("https://console.x.ai")
        case .fal: Self.staticURL("https://fal.ai/dashboard/keys")
        case .elevenLabs: Self.staticURL("https://elevenlabs.io/app/developers/api-keys")
        case .firecrawl: Self.staticURL("https://www.firecrawl.dev/app/api-keys")
        case .tavily: Self.staticURL("https://app.tavily.com/home")
        case .vercel: Self.staticURL("https://vercel.com/account/tokens")
        case .cloudflare: Self.staticURL("https://dash.cloudflare.com/profile/api-tokens")
        case .railway: Self.staticURL("https://railway.com/account/tokens")
        case .digitalOcean: Self.staticURL("https://cloud.digitalocean.com/account/api/tokens")
        case .supabase: Self.staticURL("https://supabase.com/dashboard/account/tokens")
        case .neon: Self.staticURL("https://console.neon.tech/app/settings/api-keys")
        case .resend: Self.staticURL("https://resend.com/api-keys")
        case .github: Self.staticURL("https://github.com/settings/personal-access-tokens")
        case .cursor: Self.staticURL("https://cursor.com/dashboard?tab=settings")
        case .postHog: Self.staticURL("https://us.posthog.com/settings/user-api-keys")
        case .stripe: Self.staticURL("https://dashboard.stripe.com/apikeys")
        }
    }

    var scopeFieldLabel: String? {
        switch self {
        case .xAI: "Team ID"
        case .vercel: "Team ID or slug"
        case .cloudflare: "Account ID"
        case .railway: "Workspace ID"
        case .supabase: "Org slug"
        case .neon: "Org ID"
        case .github: "Username or org"
        case .postHog: "Region (us / eu)"
        default: nil
        }
    }

    var scopeFieldPlaceholder: String? {
        switch self {
        case .xAI: "team-uuid"
        case .vercel: "Optional (team_... or slug)"
        case .cloudflare: "32-char account ID"
        case .railway: "Workspace UUID"
        case .supabase: "organization-slug"
        case .neon: "org-..."
        case .github: "username or org:acme"
        case .postHog: "us (default) or eu"
        default: nil
        }
    }

    var scopeRequired: Bool {
        switch self {
        case .xAI, .cloudflare, .railway, .supabase, .neon, .github:
            true
        default:
            false
        }
    }

    var supportsUSDTotal: Bool {
        switch self {
        case .openAI, .anthropic, .openRouter, .xAI, .elevenLabs,
             .vercel, .cloudflare, .railway, .digitalOcean,
             .github, .cursor, .postHog, .stripe:
            true
        case .deepSeek, .fal, .firecrawl, .tavily, .supabase, .neon, .resend:
            false
        }
    }

    fileprivate var environmentKeys: [String] {
        switch self {
        case .openAI: ["OPENAI_ADMIN_KEY"]
        case .anthropic: ["ANTHROPIC_ADMIN_KEY", "ANTHROPIC_ADMIN_API_KEY"]
        case .openRouter: ["OPENROUTER_MANAGEMENT_KEY", "OPENROUTER_API_KEY"]
        case .deepSeek: ["DEEPSEEK_API_KEY"]
        case .xAI: ["XAI_MANAGEMENT_KEY", "XAI_MANAGEMENT_API_KEY"]
        case .fal: ["FAL_ADMIN_KEY", "FAL_KEY"]
        case .elevenLabs: ["ELEVENLABS_API_KEY", "XI_API_KEY"]
        case .firecrawl: ["FIRECRAWL_API_KEY"]
        case .tavily: ["TAVILY_API_KEY"]
        case .vercel: ["VERCEL_TOKEN", "VERCEL_API_TOKEN"]
        case .cloudflare: ["CLOUDFLARE_API_TOKEN"]
        case .railway: ["RAILWAY_API_TOKEN", "RAILWAY_TOKEN"]
        case .digitalOcean: ["DIGITALOCEAN_ACCESS_TOKEN", "DIGITALOCEAN_TOKEN"]
        case .supabase: ["SUPABASE_ACCESS_TOKEN"]
        case .neon: ["NEON_API_KEY"]
        case .resend: ["RESEND_API_KEY"]
        case .github: ["GITHUB_BILLING_TOKEN", "GITHUB_TOKEN", "GH_TOKEN"]
        case .cursor: ["CURSOR_ADMIN_API_KEY", "CURSOR_API_KEY"]
        case .postHog: ["POSTHOG_PERSONAL_API_KEY", "POSTHOG_API_KEY"]
        case .stripe: ["STRIPE_RESTRICTED_KEY", "STRIPE_API_KEY", "STRIPE_SECRET_KEY"]
        }
    }

    fileprivate var environmentScopeKeys: [String] {
        switch self {
        case .xAI: ["XAI_TEAM_ID"]
        case .vercel: ["VERCEL_TEAM_ID", "VERCEL_ORG_ID"]
        case .cloudflare: ["CLOUDFLARE_ACCOUNT_ID"]
        case .railway: ["RAILWAY_WORKSPACE_ID"]
        case .supabase: ["SUPABASE_ORG_SLUG"]
        case .neon: ["NEON_ORG_ID"]
        case .github: ["GITHUB_BILLING_SCOPE"]
        case .postHog: ["POSTHOG_REGION"]
        default: []
        }
    }

    fileprivate static func staticURL(_ string: String) -> URL {
        guard let url = URL(string: string) else {
            preconditionFailure("Invalid static URL literal: \(string)")
        }
        return url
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

enum OperationsProviderCostKind: String, Codable, Equatable, Sendable {
    case currentPeriodUsage
    case reportedUsageCosts
    case creditBalance
    case usageQuota
    case subscriptionPlan
}

struct OperationsProviderCostSnapshot: Codable, Equatable, Sendable {
    let provider: OperationsCostProvider
    let amount: Decimal
    let currency: String
    let asOf: Date
    let periodStart: Date?
    let kind: OperationsProviderCostKind
    let remainingBalance: Decimal?
    let projectedAmount: Decimal?
    let quotaUsed: Int?
    let quotaLimit: Int?
    let quotaUnit: String?
    let planName: String?
    let dailyBuckets: [SpendingDailyBucket]
    let breakdown: [SpendingBreakdownItem]

    init(
        provider: OperationsCostProvider,
        amount: Decimal,
        currency: String,
        asOf: Date,
        periodStart: Date?,
        kind: OperationsProviderCostKind,
        remainingBalance: Decimal? = nil,
        projectedAmount: Decimal? = nil,
        quotaUsed: Int? = nil,
        quotaLimit: Int? = nil,
        quotaUnit: String? = nil,
        planName: String? = nil,
        dailyBuckets: [SpendingDailyBucket] = [],
        breakdown: [SpendingBreakdownItem] = []
    ) {
        self.provider = provider
        self.amount = amount
        self.currency = currency
        self.asOf = asOf
        self.periodStart = periodStart
        self.kind = kind
        self.remainingBalance = remainingBalance
        self.projectedAmount = projectedAmount
        self.quotaUsed = quotaUsed
        self.quotaLimit = quotaLimit
        self.quotaUnit = quotaUnit
        self.planName = planName
        self.dailyBuckets = dailyBuckets
        self.breakdown = breakdown
    }

    private enum CodingKeys: String, CodingKey {
        case provider, amount, currency, asOf, periodStart, kind
        case remainingBalance, projectedAmount, quotaUsed, quotaLimit, quotaUnit, planName
        case dailyBuckets, breakdown
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.provider = try container.decode(OperationsCostProvider.self, forKey: .provider)
        self.amount = try container.decode(Decimal.self, forKey: .amount)
        self.currency = try container.decode(String.self, forKey: .currency)
        self.asOf = try container.decode(Date.self, forKey: .asOf)
        self.periodStart = try container.decodeIfPresent(Date.self, forKey: .periodStart)
        self.kind = try container.decode(OperationsProviderCostKind.self, forKey: .kind)
        self.remainingBalance = try container.decodeIfPresent(Decimal.self, forKey: .remainingBalance)
        self.projectedAmount = try container.decodeIfPresent(Decimal.self, forKey: .projectedAmount)
        self.quotaUsed = try container.decodeIfPresent(Int.self, forKey: .quotaUsed)
        self.quotaLimit = try container.decodeIfPresent(Int.self, forKey: .quotaLimit)
        self.quotaUnit = try container.decodeIfPresent(String.self, forKey: .quotaUnit)
        self.planName = try container.decodeIfPresent(String.self, forKey: .planName)
        self.dailyBuckets = try container.decodeIfPresent([SpendingDailyBucket].self, forKey: .dailyBuckets) ?? []
        self.breakdown = try container.decodeIfPresent([SpendingBreakdownItem].self, forKey: .breakdown) ?? []
    }
}

enum OperationsProviderCosts {
    enum Failure: LocalizedError, Equatable {
        case missingCredential
        case missingScope
        case invalidScope
        case rejectedCredential
        case unavailable
        case rateLimited
        case invalidResponse
        case incomplete

        var errorDescription: String? {
            switch self {
            case .missingCredential: "Enter a billing credential to refresh."
            case .missingScope: "Enter the required account or workspace identifier to refresh."
            case .invalidScope: "The provider identifier contains unsupported characters."
            case .rejectedCredential: "The provider rejected the credential or it lacks billing access."
            case .unavailable: "The provider could not be reached. Try again later."
            case .rateLimited: "The provider is rate limiting requests. Try again later."
            case .invalidResponse: "The provider did not return a readable billing total."
            case .incomplete: "The provider returned incomplete cost data. No partial total is shown."
            }
        }
    }

    private static let defaultMaxBytes = 512 * 1024
    private static let largeStreamMaxBytes = 2 * 1024 * 1024

    private static let stripeZeroDecimalCurrencies: Set<String> = [
        "BIF", "CLP", "DJF", "GNF", "JPY", "KMF", "KRW", "MGA",
        "PYG", "RWF", "UGX", "VND", "VUV", "XAF", "XOF", "XPF",
    ]
    private static let stripeThreeDecimalCurrencies: Set<String> = [
        "BHD", "JOD", "KWD", "OMR", "TND",
    ]

    static func configured(_ provider: OperationsCostProvider) -> Bool {
        environmentToken(provider) != nil || OperationsKeychain.hasSavedToken(for: provider)
    }

    private static func environmentToken(_ provider: OperationsCostProvider) -> String? {
        let env = ProcessInfo.processInfo.environment
        return provider.environmentKeys.compactMap { env[$0] }.first { !$0.isEmpty }
    }

    private static func environmentScope(_ provider: OperationsCostProvider) -> String? {
        let env = ProcessInfo.processInfo.environment
        return provider.environmentScopeKeys.compactMap { env[$0] }.first { !$0.isEmpty }
    }

    static func validatedScopeID(_ raw: String?) throws -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.utf8.count <= 128,
              trimmed.range(of: #"^[A-Za-z0-9._:@-]+$"#, options: .regularExpression) != nil,
              !trimmed.contains("..") else {
            throw Failure.invalidScope
        }
        return trimmed
    }

    static func basicAuthHeader(token: String) -> String {
        let encoded = Data("\(token):".utf8).base64EncodedString()
        return "Basic " + encoded
    }

    static func fetch(
        _ provider: OperationsCostProvider,
        token: String? = nil,
        scopeID: String? = nil
    ) async throws -> OperationsProviderCostSnapshot {
        guard let credential = token ?? environmentToken(provider) ?? OperationsKeychain.readToken(for: provider),
              !credential.isEmpty,
              credential.utf8.count <= 4_096,
              credential.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw Failure.missingCredential
        }

        let rawScope = scopeID ?? SpendingConfiguration.load().scopeID(for: provider) ?? environmentScope(provider)
        let resolvedScope = try validatedScopeID(rawScope)
        if provider.scopeRequired && resolvedScope == nil {
            throw Failure.missingScope
        }

        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let now = Date()
        let start = monthStart(at: now)

        if provider == .openRouter {
            return try await fetchOpenRouter(session: session, credential: credential, start: start, now: now)
        }
        if provider == .stripe {
            return try await fetchStripe(session: session, credential: credential, start: start, now: now)
        }

        let request = try buildRequest(
            for: provider,
            credential: credential,
            scopeID: resolvedScope,
            start: start,
            now: now
        )
        let data = try await executeRequest(session: session, request: request, maxBytes: maxBytes(for: provider))
        return try decode(provider: provider, data: data, start: start, fetchedAt: now)
    }

    static func buildRequest(
        for provider: OperationsCostProvider,
        credential: String,
        scopeID: String?,
        start: Date,
        now: Date
    ) throws -> URLRequest {
        let scope = try validatedScopeID(scopeID)
        if provider.scopeRequired && scope == nil {
            throw Failure.missingScope
        }
        let end = max(start.addingTimeInterval(60), now)
        let startISO = formatISO8601(start)
        let endISO = formatISO8601(end)

        switch provider {
        case .openAI:
            let url = try buildURL(
                scheme: "https",
                host: "api.openai.com",
                path: "/v1/organization/costs",
                queryItems: [
                    URLQueryItem(name: "start_time", value: String(Int(start.timeIntervalSince1970))),
                    URLQueryItem(name: "end_time", value: String(max(Int(start.timeIntervalSince1970) + 1, Int(now.timeIntervalSince1970)))),
                    URLQueryItem(name: "bucket_width", value: "1d"),
                    URLQueryItem(name: "limit", value: "31"),
                ]
            )
            return bearerRequest(url: url, credential: credential)

        case .anthropic:
            let url = try buildURL(
                scheme: "https",
                host: "api.anthropic.com",
                path: "/v1/organizations/cost_report",
                queryItems: [
                    URLQueryItem(name: "starting_at", value: startISO),
                    URLQueryItem(name: "ending_at", value: endISO),
                    URLQueryItem(name: "bucket_width", value: "1d"),
                    URLQueryItem(name: "limit", value: "31"),
                ]
            )
            var request = baseRequest(url: url)
            request.setValue(credential, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            return request

        case .openRouter:
            let url = try buildURL(scheme: "https", host: "openrouter.ai", path: "/api/v1/credits")
            return bearerRequest(url: url, credential: credential)

        case .deepSeek:
            let url = try buildURL(scheme: "https", host: "api.deepseek.com", path: "/user/balance")
            return bearerRequest(url: url, credential: credential)

        case .xAI:
            guard let teamID = scope, !teamID.contains(":") else { throw Failure.invalidScope }
            let url = try buildURL(
                scheme: "https",
                host: "management-api.x.ai",
                path: "/v1/billing/teams/\(teamID)/prepaid/balance"
            )
            return bearerRequest(url: url, credential: credential)

        case .fal:
            let url = try buildURL(
                scheme: "https",
                host: "api.fal.ai",
                path: "/v1/account/billing",
                queryItems: [URLQueryItem(name: "expand", value: "credits")]
            )
            var request = baseRequest(url: url)
            request.setValue("Key " + credential, forHTTPHeaderField: "Authorization")
            return request

        case .elevenLabs:
            let url = try buildURL(scheme: "https", host: "api.elevenlabs.io", path: "/v1/user/subscription")
            var request = baseRequest(url: url)
            request.setValue(credential, forHTTPHeaderField: "xi-api-key")
            return request

        case .firecrawl:
            let url = try buildURL(scheme: "https", host: "api.firecrawl.dev", path: "/v2/team/credit-usage")
            return bearerRequest(url: url, credential: credential)

        case .tavily:
            let url = try buildURL(scheme: "https", host: "api.tavily.com", path: "/usage")
            return bearerRequest(url: url, credential: credential)

        case .vercel:
            var items = [
                URLQueryItem(name: "from", value: startISO),
                URLQueryItem(name: "to", value: endISO),
            ]
            if let scope {
                if scope.hasPrefix("team_") {
                    items.append(URLQueryItem(name: "teamId", value: scope))
                } else {
                    items.append(URLQueryItem(name: "slug", value: scope))
                }
            }
            let url = try buildURL(scheme: "https", host: "api.vercel.com", path: "/v1/billing/charges", queryItems: items)
            var request = bearerRequest(url: url, credential: credential)
            request.setValue("application/jsonl, application/x-ndjson, application/json", forHTTPHeaderField: "Accept")
            return request

        case .cloudflare:
            guard let accountID = scope, !accountID.contains(":") else { throw Failure.invalidScope }
            let url = try buildURL(
                scheme: "https",
                host: "api.cloudflare.com",
                path: "/client/v4/accounts/\(accountID)/billing/history",
                queryItems: [URLQueryItem(name: "per_page", value: "50")]
            )
            return bearerRequest(url: url, credential: credential)

        case .railway:
            guard let workspaceID = scope else { throw Failure.missingScope }
            let url = try buildURL(scheme: "https", host: "backboard.railway.com", path: "/graphql/v2")
            var request = bearerRequest(url: url, credential: credential)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let bodyObj: [String: Any] = [
                "query": "query($id: String!) { workspace(id: $id) { name customer { currentUsage creditBalance billingPeriod { start end } } } }",
                "variables": ["id": workspaceID],
            ]
            request.httpBody = try JSONSerialization.data(withJSONObject: bodyObj)
            return request

        case .digitalOcean:
            let url = try buildURL(scheme: "https", host: "api.digitalocean.com", path: "/v2/customers/my/balance")
            return bearerRequest(url: url, credential: credential)

        case .supabase:
            guard let slug = scope, !slug.contains(":") else { throw Failure.invalidScope }
            let url = try buildURL(
                scheme: "https",
                host: "api.supabase.com",
                path: "/v2/organizations/\(slug)/billing/subscription"
            )
            return bearerRequest(url: url, credential: credential)

        case .neon:
            guard let orgID = scope else { throw Failure.missingScope }
            let url = try buildURL(
                scheme: "https",
                host: "console.neon.tech",
                path: "/api/v2/consumption_history/v2/projects",
                queryItems: [
                    URLQueryItem(name: "org_id", value: orgID),
                    URLQueryItem(name: "from", value: startISO),
                    URLQueryItem(name: "to", value: endISO),
                    URLQueryItem(name: "granularity", value: "monthly"),
                    URLQueryItem(name: "metrics", value: "compute_unit_seconds,root_branch_bytes_month,public_network_transfer_bytes"),
                ]
            )
            return bearerRequest(url: url, credential: credential)

        case .resend:
            let url = try buildURL(scheme: "https", host: "api.resend.com", path: "/usage")
            return bearerRequest(url: url, credential: credential)

        case .github:
            guard let rawGitHub = scope else { throw Failure.missingScope }
            let path: String
            if rawGitHub.lowercased().hasPrefix("org:") {
                let org = String(rawGitHub.dropFirst(4))
                guard !org.isEmpty, !org.contains(":"), !org.contains("@") else { throw Failure.invalidScope }
                path = "/orgs/\(org)/settings/billing/usage"
            } else {
                guard !rawGitHub.contains(":"), !rawGitHub.contains("@") else { throw Failure.invalidScope }
                path = "/users/\(rawGitHub)/settings/billing/usage"
            }
            let url = try buildURL(scheme: "https", host: "api.github.com", path: path)
            var request = bearerRequest(url: url, credential: credential)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            return request

        case .cursor:
            let url = try buildURL(scheme: "https", host: "api.cursor.com", path: "/teams/spend")
            var request = baseRequest(url: url)
            request.httpMethod = "POST"
            request.setValue(basicAuthHeader(token: credential), forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("{}".utf8)
            return request

        case .postHog:
            let region = (scope ?? "us").lowercased()
            let host: String
            switch region {
            case "us": host = "us.posthog.com"
            case "eu": host = "eu.posthog.com"
            default: throw Failure.invalidScope
            }
            let url = try buildURL(
                scheme: "https",
                host: host,
                path: "/api/organizations/@current/billing/products/"
            )
            return bearerRequest(url: url, credential: credential)

        case .stripe:
            let url = try buildURL(
                scheme: "https",
                host: "api.stripe.com",
                path: "/v1/balance_transactions",
                queryItems: [
                    URLQueryItem(name: "created[gte]", value: String(Int(start.timeIntervalSince1970))),
                    URLQueryItem(name: "limit", value: "100"),
                ]
            )
            return bearerRequest(url: url, credential: credential)
        }
    }

    // MARK: - Provider-Specific Multi-Step Fetchers

    private static func fetchOpenRouter(
        session: URLSession,
        credential: String,
        start: Date,
        now: Date
    ) async throws -> OperationsProviderCostSnapshot {
        let creditsURL = try buildURL(scheme: "https", host: "openrouter.ai", path: "/api/v1/credits")
        let creditsReq = bearerRequest(url: creditsURL, credential: credential)
        do {
            let data = try await executeRequest(session: session, request: creditsReq, maxBytes: defaultMaxBytes)
            return try decodeOpenRouterCredits(data, fetchedAt: now)
        } catch Failure.rejectedCredential {
            let keyURL = try buildURL(scheme: "https", host: "openrouter.ai", path: "/api/v1/key")
            let keyReq = bearerRequest(url: keyURL, credential: credential)
            let data = try await executeRequest(session: session, request: keyReq, maxBytes: defaultMaxBytes)
            return try decodeOpenRouterKey(data, start: start, fetchedAt: now)
        }
    }

    private static func fetchStripe(
        session: URLSession,
        credential: String,
        start: Date,
        now: Date
    ) async throws -> OperationsProviderCostSnapshot {
        let maxPages = 10
        var allTransactions: [StripeTransaction] = []
        var startingAfter: String?
        var remainingBytes = largeStreamMaxBytes

        for _ in 0..<maxPages {
            var items = [
                URLQueryItem(name: "created[gte]", value: String(Int(start.timeIntervalSince1970))),
                URLQueryItem(name: "limit", value: "100"),
            ]
            if let cursor = startingAfter {
                items.append(URLQueryItem(name: "starting_after", value: cursor))
            }
            let url = try buildURL(
                scheme: "https",
                host: "api.stripe.com",
                path: "/v1/balance_transactions",
                queryItems: items
            )
            let req = bearerRequest(url: url, credential: credential)
            let data = try await executeRequest(session: session, request: req, maxBytes: remainingBytes)
            remainingBytes -= data.count
            guard let page = try? JSONDecoder().decode(StripePage.self, from: data) else {
                throw Failure.invalidResponse
            }
            allTransactions.append(contentsOf: page.data)
            if !page.has_more {
                return try buildStripeSnapshot(transactions: allTransactions, start: start, fetchedAt: now)
            }
            guard let lastID = page.data.last?.id, !lastID.isEmpty else {
                throw Failure.incomplete
            }
            startingAfter = lastID
        }
        throw Failure.incomplete
    }

    // MARK: - HTTP Execution

    private static func maxBytes(for provider: OperationsCostProvider) -> Int {
        switch provider {
        case .vercel, .anthropic, .stripe, .github, .neon:
            largeStreamMaxBytes
        default:
            defaultMaxBytes
        }
    }

    private static func baseRequest(url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private static func bearerRequest(url: URL, credential: String) -> URLRequest {
        var request = baseRequest(url: url)
        request.setValue("Bearer " + credential, forHTTPHeaderField: "Authorization")
        return request
    }

    private static func buildURL(
        scheme: String,
        host: String,
        path: String,
        queryItems: [URLQueryItem]? = nil
    ) throws -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.path = path
        components.queryItems = queryItems
        guard let url = components.url else { throw Failure.invalidScope }
        return url
    }

    private static func executeRequest(
        session: URLSession,
        request: URLRequest,
        maxBytes: Int
    ) async throws -> Data {
        guard maxBytes > 0 else { throw Failure.incomplete }
        do {
            let (body, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
            switch http.statusCode {
            case 200: break
            case 401, 403: throw Failure.rejectedCredential
            case 429: throw Failure.rateLimited
            default: throw Failure.unavailable
            }
            var output = Data()
            for try await byte in body {
                guard output.count < maxBytes else { throw Failure.incomplete }
                output.append(byte)
            }
            return output
        } catch let error as Failure {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Failure.unavailable
        }
    }

    private static func decode(
        provider: OperationsCostProvider,
        data: Data,
        start: Date,
        fetchedAt: Date
    ) throws -> OperationsProviderCostSnapshot {
        switch provider {
        case .openAI: try decodeOpenAI(data, start: start, fetchedAt: fetchedAt)
        case .anthropic: try decodeAnthropic(data, start: start, fetchedAt: fetchedAt)
        case .openRouter: try decodeOpenRouterCredits(data, fetchedAt: fetchedAt)
        case .deepSeek: try decodeDeepSeek(data, fetchedAt: fetchedAt)
        case .xAI: try decodeXAI(data, start: start, fetchedAt: fetchedAt)
        case .fal: try decodeFal(data, fetchedAt: fetchedAt)
        case .elevenLabs: try decodeElevenLabs(data, fetchedAt: fetchedAt)
        case .firecrawl: try decodeFirecrawl(data, fetchedAt: fetchedAt)
        case .tavily: try decodeTavily(data, fetchedAt: fetchedAt)
        case .vercel: try decodeVercel(data, start: start, fetchedAt: fetchedAt)
        case .cloudflare: try decodeCloudflare(data, start: start, fetchedAt: fetchedAt)
        case .railway: try decodeRailway(data, fetchedAt: fetchedAt)
        case .digitalOcean: try decodeDigitalOcean(data)
        case .supabase: try decodeSupabase(data, fetchedAt: fetchedAt)
        case .neon: try decodeNeon(data, start: start, fetchedAt: fetchedAt)
        case .resend: try decodeResend(data, fetchedAt: fetchedAt)
        case .github: try decodeGitHub(data, start: start, fetchedAt: fetchedAt)
        case .cursor: try decodeCursor(data, fetchedAt: fetchedAt)
        case .postHog: try decodePostHog(data, start: start, fetchedAt: fetchedAt)
        case .stripe: try decodeStripe(data, start: start, fetchedAt: fetchedAt)
        }
    }

    // MARK: - Pure Decoders

    static func decodeDigitalOcean(_ data: Data) throws -> OperationsProviderCostSnapshot {
        struct Balance: Decodable {
            let month_to_date_usage: String
            let generated_at: String
        }
        guard let response = try? JSONDecoder().decode(Balance.self, from: data),
              response.month_to_date_usage.range(of: #"^-?[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil,
              let amount = Decimal(string: response.month_to_date_usage, locale: Locale(identifier: "en_US_POSIX")),
              !amount.isNaN,
              let asOf = parseTimestamp(response.generated_at) else { throw Failure.invalidResponse }

        return .init(
            provider: .digitalOcean,
            amount: amount,
            currency: "USD",
            asOf: asOf,
            periodStart: nil,
            kind: .currentPeriodUsage
        )
    }

    static func decodeOpenAI(_ data: Data, start: Date, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        struct Page: Decodable {
            struct Bucket: Decodable {
                struct Result: Decodable {
                    struct Amount: Decodable {
                        let value: FlexibleDecimal
                        let currency: String
                    }
                    let amount: Amount
                    let line_item: String?
                }
                let start_time: Int?
                let results: [Result]
            }
            let data: [Bucket]
            let has_more: Bool
        }
        guard let response = try? JSONDecoder().decode(Page.self, from: data) else {
            throw Failure.invalidResponse
        }
        guard !response.has_more else { throw Failure.incomplete }
        let allResults = response.data.flatMap(\.results)
        guard let first = allResults.first else { throw Failure.incomplete }
        let currency = try validatedCurrency(first.amount.currency)
        guard allResults.allSatisfy({ $0.amount.currency.uppercased() == currency }) else {
            throw Failure.invalidResponse
        }

        let total = allResults.reduce(Decimal.zero) { $0 + $1.amount.value.decimal }
        let calendar = utcCalendar()
        var dailyMap: [Date: Decimal] = [:]
        var breakdownMap: [String: Decimal] = [:]

        for bucket in response.data {
            if let ts = bucket.start_time {
                let day = calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(ts)))
                let bucketTotal = bucket.results.reduce(Decimal.zero) { $0 + $1.amount.value.decimal }
                dailyMap[day, default: .zero] += bucketTotal
            }
            for item in bucket.results {
                if let label = nonEmpty(item.line_item) {
                    breakdownMap[label, default: .zero] += item.amount.value.decimal
                }
            }
        }

        return .init(
            provider: .openAI,
            amount: total,
            currency: currency,
            asOf: fetchedAt,
            periodStart: start,
            kind: .reportedUsageCosts,
            dailyBuckets: sortedDailyBuckets(dailyMap),
            breakdown: sortedBreakdown(breakdownMap)
        )
    }

    static func decodeAnthropic(_ data: Data, start: Date, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        struct Page: Decodable {
            struct Bucket: Decodable {
                struct Result: Decodable {
                    let currency: String?
                    let amount: FlexibleDecimal
                    let cost_type: String?
                    let description: String?
                    let model: String?
                }
                let starting_at: String?
                let results: [Result]
            }
            let data: [Bucket]
            let has_more: Bool?
        }

        guard let response = try? JSONDecoder().decode(Page.self, from: data) else {
            throw Failure.invalidResponse
        }
        if response.has_more == true {
            throw Failure.incomplete
        }

        let calendar = utcCalendar()
        var currency: String?
        var total = Decimal.zero
        var dailyMap: [Date: Decimal] = [:]
        var breakdownMap: [String: Decimal] = [:]

        for bucket in response.data {
            var bucketUSD = Decimal.zero
            for item in bucket.results {
                let code = try validatedCurrency(item.currency ?? "USD")
                if let existing = currency, existing != code {
                    throw Failure.invalidResponse
                }
                currency = code
                let major = item.amount.decimal / Decimal(100)
                guard !major.isNaN else { throw Failure.invalidResponse }
                total += major
                bucketUSD += major
                let label = nonEmpty(item.description) ?? nonEmpty(item.cost_type) ?? nonEmpty(item.model) ?? "API usage"
                breakdownMap[label, default: .zero] += major
            }
            if let startingAt = bucket.starting_at, let date = parseTimestamp(startingAt) {
                let day = calendar.startOfDay(for: date)
                dailyMap[day, default: .zero] += bucketUSD
            }
        }

        return .init(
            provider: .anthropic,
            amount: total,
            currency: currency ?? "USD",
            asOf: fetchedAt,
            periodStart: start,
            kind: .reportedUsageCosts,
            dailyBuckets: sortedDailyBuckets(dailyMap),
            breakdown: sortedBreakdown(breakdownMap)
        )
    }

    static func decodeOpenRouterCredits(_ data: Data, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        struct Response: Decodable {
            struct Payload: Decodable {
                let total_credits: FlexibleDecimal
                let total_usage: FlexibleDecimal
            }
            let data: Payload
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            throw Failure.invalidResponse
        }
        let usage = response.data.total_usage.decimal
        let remaining = response.data.total_credits.decimal - usage
        guard !usage.isNaN, !remaining.isNaN else { throw Failure.invalidResponse }

        return .init(
            provider: .openRouter,
            amount: usage,
            currency: "USD",
            asOf: fetchedAt,
            periodStart: nil,
            kind: .currentPeriodUsage,
            remainingBalance: remaining
        )
    }

    static func decodeOpenRouterKey(_ data: Data, start: Date, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        struct Response: Decodable {
            struct Payload: Decodable {
                let usage_monthly: FlexibleDecimal?
                let usage: FlexibleDecimal?
                let limit: FlexibleDecimal?
                let limit_remaining: FlexibleDecimal?
            }
            let data: Payload
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              let spend = response.data.usage_monthly?.decimal ?? response.data.usage?.decimal else {
            throw Failure.invalidResponse
        }
        let remaining = response.data.limit_remaining?.decimal
        return .init(
            provider: .openRouter,
            amount: spend,
            currency: "USD",
            asOf: fetchedAt,
            periodStart: response.data.usage_monthly != nil ? start : nil,
            kind: .currentPeriodUsage,
            remainingBalance: remaining
        )
    }

    static func decodeDeepSeek(_ data: Data, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        struct Response: Decodable {
            struct Info: Decodable {
                let currency: String
                let total_balance: FlexibleDecimal
                let granted_balance: FlexibleDecimal?
                let topped_up_balance: FlexibleDecimal?
            }
            let is_available: Bool?
            let balance_infos: [Info]
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              !response.balance_infos.isEmpty else {
            throw Failure.invalidResponse
        }
        let chosen = response.balance_infos.first(where: { $0.currency.uppercased() == "USD" }) ?? response.balance_infos[0]
        let currency = try validatedCurrency(chosen.currency)
        var breakdown: [SpendingBreakdownItem] = []
        if let topped = chosen.topped_up_balance?.decimal, topped > 0 {
            breakdown.append(SpendingBreakdownItem(label: "Topped-up balance", amount: topped))
        }
        if let granted = chosen.granted_balance?.decimal, granted > 0 {
            breakdown.append(SpendingBreakdownItem(label: "Granted balance", amount: granted))
        }

        return .init(
            provider: .deepSeek,
            amount: .zero,
            currency: currency,
            asOf: fetchedAt,
            periodStart: nil,
            kind: .creditBalance,
            remainingBalance: chosen.total_balance.decimal,
            breakdown: breakdown
        )
    }

    static func decodeXAI(_ data: Data, start: Date, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        struct AmountBox: Decodable {
            let val: FlexibleDecimal
        }
        struct Change: Decodable {
            let changeOrigin: String?
            let change_origin: String?
            let amount: AmountBox?
            let val: FlexibleDecimal?
            let createTime: String?
            let create_time: String?
            let spendBpKeyYear: Int?
            let spend_bp_key_year: Int?
            let spendBpKeyMonth: Int?
            let spend_bp_key_month: Int?
        }
        struct Response: Decodable {
            let total: AmountBox
            let changes: [Change]?
        }

        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            throw Failure.invalidResponse
        }

        let remainingBalance = (-response.total.val.decimal) / Decimal(100)
        guard !remainingBalance.isNaN else { throw Failure.invalidResponse }

        let calendar = utcCalendar()
        let nextMonth = nextMonthStart(from: start)
        let targetYear = calendar.component(.year, from: start)
        let targetMonth = calendar.component(.month, from: start)

        var spendTotal = Decimal.zero
        var dailyMap: [Date: Decimal] = [:]

        for change in response.changes ?? [] {
            let origin = (change.changeOrigin ?? change.change_origin ?? "").uppercased()
            guard origin == "SPEND" else { continue }
            guard let rawCents = change.amount?.val.decimal ?? change.val?.decimal else {
                throw Failure.invalidResponse
            }

            let createdStr = change.createTime ?? change.create_time
            let createdDate = createdStr.flatMap(parseTimestamp)
            let bpYear = change.spendBpKeyYear ?? change.spend_bp_key_year
            let bpMonth = change.spendBpKeyMonth ?? change.spend_bp_key_month

            let inCurrentMonth: Bool
            if let bpYear, let bpMonth {
                inCurrentMonth = (bpYear == targetYear && bpMonth == targetMonth)
            } else if let createdDate {
                inCurrentMonth = createdDate >= start && createdDate < nextMonth
            } else {
                inCurrentMonth = false
            }

            guard inCurrentMonth else { continue }
            let spendUSD = abs(rawCents) / Decimal(100)
            spendTotal += spendUSD
            if let createdDate {
                let day = calendar.startOfDay(for: createdDate)
                dailyMap[day, default: .zero] += spendUSD
            }
        }

        return .init(
            provider: .xAI,
            amount: spendTotal,
            currency: "USD",
            asOf: fetchedAt,
            periodStart: start,
            kind: .reportedUsageCosts,
            remainingBalance: remainingBalance,
            dailyBuckets: sortedDailyBuckets(dailyMap)
        )
    }

    static func decodeFal(_ data: Data, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        struct Response: Decodable {
            struct Credits: Decodable {
                let current_balance: FlexibleDecimal
                let currency: String?
            }
            let credits: Credits
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            throw Failure.invalidResponse
        }
        let currency = try validatedCurrency(response.credits.currency ?? "USD")
        return .init(
            provider: .fal,
            amount: .zero,
            currency: currency,
            asOf: fetchedAt,
            periodStart: nil,
            kind: .creditBalance,
            remainingBalance: response.credits.current_balance.decimal
        )
    }

    static func decodeElevenLabs(_ data: Data, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        struct Response: Decodable {
            struct NextInvoice: Decodable {
                let amount_due_cents: FlexibleDecimal?
            }
            let tier: String?
            let character_count: Int
            let character_limit: Int
            let currency: String?
            let next_invoice: NextInvoice?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              response.character_count >= 0,
              response.character_limit >= 0 else {
            throw Failure.invalidResponse
        }
        let currency = try validatedCurrency(response.currency ?? "USD")
        let dueAmount: Decimal
        let kind: OperationsProviderCostKind
        if let cents = response.next_invoice?.amount_due_cents?.decimal {
            dueAmount = cents / Decimal(100)
            kind = .currentPeriodUsage
        } else {
            dueAmount = .zero
            kind = .usageQuota
        }

        return .init(
            provider: .elevenLabs,
            amount: dueAmount,
            currency: currency,
            asOf: fetchedAt,
            periodStart: nil,
            kind: kind,
            quotaUsed: response.character_count,
            quotaLimit: response.character_limit,
            quotaUnit: "chars",
            planName: nonEmpty(response.tier)
        )
    }

    static func decodeFirecrawl(_ data: Data, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        struct Response: Decodable {
            struct Payload: Decodable {
                let remainingCredits: Int?
                let remaining_credits: Int?
                let planCredits: Int?
                let plan_credits: Int?
                let billingPeriodStart: String?
            }
            let data: Payload
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              let remaining = response.data.remainingCredits ?? response.data.remaining_credits,
              let planCredits = response.data.planCredits ?? response.data.plan_credits,
              planCredits >= 0 else {
            throw Failure.invalidResponse
        }
        let used = max(0, planCredits - remaining)
        let periodStart = response.data.billingPeriodStart.flatMap(parseTimestamp)

        return .init(
            provider: .firecrawl,
            amount: .zero,
            currency: "CREDITS",
            asOf: fetchedAt,
            periodStart: periodStart,
            kind: .usageQuota,
            quotaUsed: used,
            quotaLimit: planCredits,
            quotaUnit: "credits"
        )
    }

    static func decodeTavily(_ data: Data, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        struct Response: Decodable {
            struct Account: Decodable {
                let current_plan: String?
                let plan_usage: Int
                let plan_limit: Int
            }
            let account: Account
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              response.account.plan_usage >= 0,
              response.account.plan_limit >= 0 else {
            throw Failure.invalidResponse
        }
        return .init(
            provider: .tavily,
            amount: .zero,
            currency: "CREDITS",
            asOf: fetchedAt,
            periodStart: nil,
            kind: .usageQuota,
            quotaUsed: response.account.plan_usage,
            quotaLimit: response.account.plan_limit,
            quotaUnit: "credits",
            planName: nonEmpty(response.account.current_plan)
        )
    }

    static func decodeVercel(_ data: Data, start: Date, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        struct ChargeLine: Decodable {
            let BilledCost: FlexibleDecimal?
            let EffectiveCost: FlexibleDecimal?
            let Currency: String?
            let BillingCurrency: String?
            let ServiceCategory: String?
            let ChargeDescription: String?
            let ServiceName: String?
            let ChargePeriodStart: String?
        }

        guard let text = String(data: data, encoding: .utf8) else {
            throw Failure.invalidResponse
        }
        let lines = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let decoder = JSONDecoder()
        let calendar = utcCalendar()
        var currency: String?
        var total = Decimal.zero
        var dailyMap: [Date: Decimal] = [:]
        var breakdownMap: [String: Decimal] = [:]

        for line in lines {
            guard let lineData = line.data(using: .utf8),
                  let row = try? decoder.decode(ChargeLine.self, from: lineData),
                  let cost = row.EffectiveCost?.decimal ?? row.BilledCost?.decimal else {
                throw Failure.invalidResponse
            }
            let code = try validatedCurrency(row.Currency ?? row.BillingCurrency ?? "USD")
            if let existing = currency, existing != code {
                throw Failure.invalidResponse
            }
            currency = code
            total += cost

            if let periodStr = row.ChargePeriodStart, let date = parseTimestamp(periodStr) {
                let day = calendar.startOfDay(for: date)
                dailyMap[day, default: .zero] += cost
            }
            let label = nonEmpty(row.ServiceCategory)
                ?? nonEmpty(row.ChargeDescription)
                ?? nonEmpty(row.ServiceName)
                ?? "Vercel usage"
            breakdownMap[label, default: .zero] += cost
        }

        return .init(
            provider: .vercel,
            amount: total,
            currency: currency ?? "USD",
            asOf: fetchedAt,
            periodStart: start,
            kind: .reportedUsageCosts,
            dailyBuckets: sortedDailyBuckets(dailyMap),
            breakdown: sortedBreakdown(breakdownMap)
        )
    }

    static func decodeCloudflare(_ data: Data, start: Date, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        struct Response: Decodable {
            struct Entry: Decodable {
                let amount: FlexibleDecimal
                let currency: String
                let description: String?
                let occurred_at: String
                let type: String?
            }
            let success: Bool
            let result: [Entry]
        }

        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              response.success else {
            throw Failure.invalidResponse
        }

        var parsed: [(entry: Response.Entry, date: Date)] = []
        parsed.reserveCapacity(response.result.count)
        for entry in response.result {
            guard let date = parseTimestamp(entry.occurred_at) else { throw Failure.invalidResponse }
            parsed.append((entry, date))
        }

        let nextMonth = nextMonthStart(from: start)
        let currentMonthEntries = parsed.filter { $0.date >= start && $0.date < nextMonth }
        let selected: [(entry: Response.Entry, date: Date)]
        let effectiveStart: Date

        if !currentMonthEntries.isEmpty {
            selected = currentMonthEntries
            effectiveStart = start
        } else if let latestDate = parsed.map(\.date).max() {
            let latestMonthStart = monthStart(at: latestDate)
            let latestNextMonth = nextMonthStart(from: latestMonthStart)
            selected = parsed.filter { $0.date >= latestMonthStart && $0.date < latestNextMonth }
            effectiveStart = latestMonthStart
        } else {
            return .init(
                provider: .cloudflare,
                amount: .zero,
                currency: "USD",
                asOf: fetchedAt,
                periodStart: start,
                kind: .reportedUsageCosts
            )
        }

        let calendar = utcCalendar()
        var currency: String?
        var total = Decimal.zero
        var dailyMap: [Date: Decimal] = [:]
        var breakdownMap: [String: Decimal] = [:]

        for item in selected {
            let code = try validatedCurrency(item.entry.currency)
            if let existing = currency, existing != code {
                throw Failure.invalidResponse
            }
            currency = code
            let amount = item.entry.amount.decimal
            total += amount
            let day = calendar.startOfDay(for: item.date)
            dailyMap[day, default: .zero] += amount
            let label = nonEmpty(item.entry.description) ?? nonEmpty(item.entry.type) ?? "Cloudflare"
            breakdownMap[label, default: .zero] += amount
        }

        return .init(
            provider: .cloudflare,
            amount: total,
            currency: currency ?? "USD",
            asOf: fetchedAt,
            periodStart: effectiveStart,
            kind: .reportedUsageCosts,
            dailyBuckets: sortedDailyBuckets(dailyMap),
            breakdown: sortedBreakdown(breakdownMap)
        )
    }

    static func decodeRailway(_ data: Data, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        struct Response: Decodable {
            struct GraphQLError: Decodable {
                let message: String?
            }
            struct DataPayload: Decodable {
                struct Workspace: Decodable {
                    struct Customer: Decodable {
                        struct BillingPeriod: Decodable {
                            let start: String?
                            let end: String?
                        }
                        let currentUsage: FlexibleDecimal
                        let creditBalance: FlexibleDecimal?
                        let billingPeriod: BillingPeriod?
                    }
                    let name: String?
                    let customer: Customer?
                }
                let workspace: Workspace?
            }
            let data: DataPayload?
            let errors: [GraphQLError]?
        }

        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            throw Failure.invalidResponse
        }
        guard let customer = response.data?.workspace?.customer else {
            if let messages = response.errors?.compactMap(\.message),
               messages.contains(where: { $0.localizedCaseInsensitiveContains("not authorized") || $0.localizedCaseInsensitiveContains("unauthorized") }) {
                throw Failure.rejectedCredential
            }
            throw Failure.invalidResponse
        }

        let periodStart = customer.billingPeriod?.start.flatMap(parseTimestamp)
        return .init(
            provider: .railway,
            amount: customer.currentUsage.decimal,
            currency: "USD",
            asOf: fetchedAt,
            periodStart: periodStart,
            kind: .currentPeriodUsage,
            remainingBalance: customer.creditBalance?.decimal
        )
    }

    static func decodeSupabase(_ data: Data, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        struct Plan: Decodable {
            let id: String?
            let name: String?
        }
        struct BillingCycle: Decodable {
            let start: FlexibleTimestamp?
            let end: FlexibleTimestamp?
        }
        struct Attributes: Decodable {
            let plan: Plan?
            let billing_cycle: BillingCycle?
        }
        struct Wrapper: Decodable {
            struct DataBox: Decodable {
                let attributes: Attributes?
                let plan: Plan?
                let billing_cycle: BillingCycle?
            }
            let data: DataBox?
            let plan: Plan?
            let billing_cycle: BillingCycle?
        }

        guard let response = try? JSONDecoder().decode(Wrapper.self, from: data) else {
            throw Failure.invalidResponse
        }
        let plan = response.data?.attributes?.plan ?? response.data?.plan ?? response.plan
        let cycle = response.data?.attributes?.billing_cycle ?? response.data?.billing_cycle ?? response.billing_cycle
        guard let planName = nonEmpty(plan?.name) ?? nonEmpty(plan?.id) else {
            throw Failure.invalidResponse
        }

        return .init(
            provider: .supabase,
            amount: .zero,
            currency: "PLAN",
            asOf: fetchedAt,
            periodStart: cycle?.start?.date,
            kind: .subscriptionPlan,
            planName: planName
        )
    }

    static func decodeNeon(_ data: Data, start: Date, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        struct Response: Decodable {
            struct Project: Decodable {
                struct Period: Decodable {
                    struct Consumption: Decodable {
                        struct Metric: Decodable {
                            let metric_name: String
                            let value: FlexibleDecimal
                        }
                        let metrics: [Metric]?
                        let compute_unit_seconds: FlexibleDecimal?
                        let root_branch_bytes_month: FlexibleDecimal?
                        let public_network_transfer_bytes: FlexibleDecimal?
                    }
                    let consumption: [Consumption]
                }
                let periods: [Period]
            }
            let projects: [Project]
        }

        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            throw Failure.invalidResponse
        }

        var computeSeconds = Decimal.zero
        var storageByteMonths = Decimal.zero
        var networkBytes = Decimal.zero
        var sawCompute = false
        var sawStorage = false
        var sawNetwork = false

        for project in response.projects {
            for period in project.periods {
                for entry in period.consumption {
                    if let seconds = entry.compute_unit_seconds?.decimal {
                        computeSeconds += seconds
                        sawCompute = true
                    }
                    if let storage = entry.root_branch_bytes_month?.decimal {
                        storageByteMonths += storage
                        sawStorage = true
                    }
                    if let net = entry.public_network_transfer_bytes?.decimal {
                        networkBytes += net
                        sawNetwork = true
                    }
                    for metric in entry.metrics ?? [] {
                        switch metric.metric_name {
                        case "compute_unit_seconds":
                            computeSeconds += metric.value.decimal
                            sawCompute = true
                        case "root_branch_bytes_month":
                            storageByteMonths += metric.value.decimal
                            sawStorage = true
                        case "public_network_transfer_bytes":
                            networkBytes += metric.value.decimal
                            sawNetwork = true
                        default:
                            break
                        }
                    }
                }
            }
        }

        let gibDivisor = Decimal(1_073_741_824)
        var breakdown: [SpendingBreakdownItem] = []
        var quotaUsed: Int?

        if sawCompute {
            let cuHours = computeSeconds / Decimal(3600)
            breakdown.append(SpendingBreakdownItem(label: "Compute", amount: cuHours, detail: "CU-hrs"))
            quotaUsed = Int(NSDecimalNumber(decimal: cuHours).doubleValue.rounded())
        }
        if sawStorage {
            let gbMonths = storageByteMonths / gibDivisor
            breakdown.append(SpendingBreakdownItem(label: "Storage", amount: gbMonths, detail: "GB-month"))
        }
        if sawNetwork {
            let gbTransfer = networkBytes / gibDivisor
            breakdown.append(SpendingBreakdownItem(label: "Network transfer", amount: gbTransfer, detail: "GB"))
        }

        return .init(
            provider: .neon,
            amount: .zero,
            currency: "METERS",
            asOf: fetchedAt,
            periodStart: start,
            kind: .usageQuota,
            quotaUsed: quotaUsed,
            quotaLimit: nil,
            quotaUnit: sawCompute ? "CU-hrs" : nil,
            breakdown: breakdown
        )
    }

    static func decodeResend(_ data: Data, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        struct Response: Decodable {
            struct Emails: Decodable {
                struct Window: Decodable {
                    let used: Int
                    let limit: Int?
                }
                let monthly: Window
                let daily: Window?
            }
            let emails: Emails
        }

        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              response.emails.monthly.used >= 0 else {
            throw Failure.invalidResponse
        }

        var breakdown: [SpendingBreakdownItem] = []
        if let daily = response.emails.daily, daily.used >= 0 {
            let detail = daily.limit.map { "\($0) daily limit" }
            breakdown.append(SpendingBreakdownItem(label: "Daily emails", amount: Decimal(daily.used), detail: detail))
        }

        return .init(
            provider: .resend,
            amount: .zero,
            currency: "EMAILS",
            asOf: fetchedAt,
            periodStart: nil,
            kind: .usageQuota,
            quotaUsed: response.emails.monthly.used,
            quotaLimit: response.emails.monthly.limit,
            quotaUnit: "emails",
            breakdown: breakdown
        )
    }

    static func decodeGitHub(_ data: Data, start: Date, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        struct Response: Decodable {
            struct UsageItem: Decodable {
                let date: String?
                let product: String?
                let sku: String?
                let netAmount: FlexibleDecimal
                let grossAmount: FlexibleDecimal?
            }
            let usageItems: [UsageItem]
        }

        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            throw Failure.invalidResponse
        }

        let calendar = utcCalendar()
        var total = Decimal.zero
        var dailyMap: [Date: Decimal] = [:]
        var breakdownMap: [String: Decimal] = [:]

        for item in response.usageItems {
            let net = item.netAmount.decimal
            total += net
            let label = nonEmpty(item.product) ?? nonEmpty(item.sku) ?? "GitHub"
            breakdownMap[label, default: .zero] += net
            if let dateStr = item.date, let date = parseTimestamp(dateStr) {
                let day = calendar.startOfDay(for: date)
                dailyMap[day, default: .zero] += net
            }
        }

        return .init(
            provider: .github,
            amount: total,
            currency: "USD",
            asOf: fetchedAt,
            periodStart: start,
            kind: .reportedUsageCosts,
            dailyBuckets: sortedDailyBuckets(dailyMap),
            breakdown: sortedBreakdown(breakdownMap)
        )
    }

    static func decodeCursor(_ data: Data, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        struct Response: Decodable {
            struct Member: Decodable {
                let name: String?
                let email: String?
                let spendCents: FlexibleDecimal?
                let overallSpendCents: FlexibleDecimal?
            }
            let teamMemberSpend: [Member]
            let subscriptionCycleStart: Int64?
        }

        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            throw Failure.invalidResponse
        }

        var total = Decimal.zero
        var breakdownMap: [String: Decimal] = [:]

        for member in response.teamMemberSpend {
            guard let cents = member.overallSpendCents?.decimal ?? member.spendCents?.decimal else {
                throw Failure.invalidResponse
            }
            let usd = cents / Decimal(100)
            total += usd
            let label = nonEmpty(member.name) ?? nonEmpty(member.email) ?? "Member"
            breakdownMap[label, default: .zero] += usd
        }

        let periodStart: Date? = response.subscriptionCycleStart.map { raw in
            let seconds: TimeInterval = raw > 10_000_000_000 ? TimeInterval(raw) / 1000.0 : TimeInterval(raw)
            return Date(timeIntervalSince1970: seconds)
        }

        return .init(
            provider: .cursor,
            amount: total,
            currency: "USD",
            asOf: fetchedAt,
            periodStart: periodStart,
            kind: .currentPeriodUsage,
            breakdown: sortedBreakdown(breakdownMap)
        )
    }

    static func decodePostHog(_ data: Data, start: Date, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        struct Response: Decodable {
            struct Product: Decodable {
                let name: String
                let current_cost_usd: FlexibleDecimal?
                let projected_cost_usd: FlexibleDecimal?
            }
            let currency: String?
            let products: [Product]
        }

        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            throw Failure.invalidResponse
        }
        let currency = try validatedCurrency(response.currency ?? "USD")

        var currentTotal = Decimal.zero
        var projectedTotal = Decimal.zero
        var sawProjected = false
        var breakdownMap: [String: Decimal] = [:]

        for product in response.products {
            let current = product.current_cost_usd?.decimal ?? .zero
            currentTotal += current
            if let projected = product.projected_cost_usd?.decimal {
                projectedTotal += projected
                sawProjected = true
            }
            if current != 0 {
                let label = nonEmpty(product.name) ?? "PostHog"
                breakdownMap[label, default: .zero] += current
            }
        }

        return .init(
            provider: .postHog,
            amount: currentTotal,
            currency: currency,
            asOf: fetchedAt,
            periodStart: start,
            kind: .currentPeriodUsage,
            projectedAmount: sawProjected ? projectedTotal : nil,
            breakdown: sortedBreakdown(breakdownMap)
        )
    }

    private struct StripeTransaction: Decodable {
        let id: String?
        let currency: String
        let fee: Int64
        let type: String?
        let reporting_category: String?
        let created: Int64?
    }

    private struct StripePage: Decodable {
        let data: [StripeTransaction]
        let has_more: Bool
    }

    static func decodeStripe(_ data: Data, start: Date, fetchedAt: Date) throws -> OperationsProviderCostSnapshot {
        guard let page = try? JSONDecoder().decode(StripePage.self, from: data) else {
            throw Failure.invalidResponse
        }
        guard !page.has_more else { throw Failure.incomplete }
        return try buildStripeSnapshot(transactions: page.data, start: start, fetchedAt: fetchedAt)
    }

    private static func buildStripeSnapshot(
        transactions: [StripeTransaction],
        start: Date,
        fetchedAt: Date
    ) throws -> OperationsProviderCostSnapshot {
        guard let first = transactions.first else {
            return .init(
                provider: .stripe,
                amount: .zero,
                currency: "USD",
                asOf: fetchedAt,
                periodStart: start,
                kind: .reportedUsageCosts
            )
        }
        let currency = try validatedCurrency(first.currency)
        guard transactions.allSatisfy({ $0.currency.uppercased() == currency }) else {
            throw Failure.invalidResponse
        }

        let divisor: Decimal
        if stripeZeroDecimalCurrencies.contains(currency) {
            divisor = 1
        } else if stripeThreeDecimalCurrencies.contains(currency) {
            divisor = 1000
        } else {
            divisor = 100
        }

        let calendar = utcCalendar()
        var total = Decimal.zero
        var dailyMap: [Date: Decimal] = [:]
        var breakdownMap: [String: Decimal] = [:]

        for txn in transactions {
            let fee = Decimal(txn.fee) / divisor
            total += fee
            let label = nonEmpty(txn.reporting_category) ?? nonEmpty(txn.type) ?? "fee"
            breakdownMap[label, default: .zero] += fee
            if let created = txn.created {
                let day = calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(created)))
                dailyMap[day, default: .zero] += fee
            }
        }

        return .init(
            provider: .stripe,
            amount: total,
            currency: currency,
            asOf: fetchedAt,
            periodStart: start,
            kind: .reportedUsageCosts,
            dailyBuckets: sortedDailyBuckets(dailyMap),
            breakdown: sortedBreakdown(breakdownMap)
        )
    }

    // MARK: - Helpers

    private struct FlexibleDecimal: Decodable {
        let decimal: Decimal

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if (try? container.decode(Bool.self)) != nil {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Boolean is not a valid decimal")
            }
            if let stringValue = try? container.decode(String.self) {
                let trimmed = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.utf8.count <= 40,
                      trimmed.range(of: #"^[+-]?[0-9]+(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?$"#, options: .regularExpression) != nil,
                      let parsed = Decimal(string: trimmed, locale: Locale(identifier: "en_US_POSIX")),
                      !parsed.isNaN else {
                    throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid decimal string")
                }
                self.decimal = parsed
                return
            }
            if let parsed = try? container.decode(Decimal.self), !parsed.isNaN {
                self.decimal = parsed
                return
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected decimal number or string")
        }
    }

    private struct FlexibleTimestamp: Decodable {
        let date: Date

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let str = try? container.decode(String.self), let parsed = OperationsProviderCosts.parseTimestamp(str) {
                self.date = parsed
                return
            }
            if let epoch = try? container.decode(Int64.self) {
                let seconds: TimeInterval = epoch > 10_000_000_000 ? TimeInterval(epoch) / 1000.0 : TimeInterval(epoch)
                self.date = Date(timeIntervalSince1970: seconds)
                return
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid timestamp")
        }
    }

    private static func validatedCurrency(_ raw: String) throws -> String {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard code.range(of: #"^[A-Z]{3}$"#, options: .regularExpression) != nil else {
            throw Failure.invalidResponse
        }
        return code
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func sortedDailyBuckets(_ map: [Date: Decimal]) -> [SpendingDailyBucket] {
        map.map { SpendingDailyBucket(date: $0.key, amount: $0.value) }
            .sorted { $0.date < $1.date }
    }

    private static func sortedBreakdown(_ map: [String: Decimal]) -> [SpendingBreakdownItem] {
        map.map { SpendingBreakdownItem(label: $0.key, amount: $0.value) }
            .sorted { lhs, rhs in
                let leftAbs = abs(lhs.amount)
                let rightAbs = abs(rhs.amount)
                if leftAbs == rightAbs {
                    return lhs.label.localizedStandardCompare(rhs.label) == .orderedAscending
                }
                return leftAbs > rightAbs
            }
    }

    private static func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.gmt
        return calendar
    }

    private static func monthStart(at date: Date) -> Date {
        utcCalendar().dateInterval(of: .month, for: date)?.start ?? date
    }

    private static func nextMonthStart(from start: Date) -> Date {
        let calendar = utcCalendar()
        return calendar.date(byAdding: .month, value: 1, to: start) ?? start.addingTimeInterval(31 * 86_400)
    }

    private static func formatISO8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone.gmt
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    fileprivate static func parseTimestamp(_ value: String) -> Date? {
        let format = ISO8601DateFormatter()
        if let parsed = format.date(from: value) { return parsed }
        format.formatOptions.insert(.withFractionalSeconds)
        if let parsed = format.date(from: value) { return parsed }
        // Support date-only ISO strings (e.g. "2026-04-02")
        let dateOnly = ISO8601DateFormatter()
        dateOnly.timeZone = TimeZone.gmt
        dateOnly.formatOptions = [.withFullDate, .withDashSeparatorInDate]
        return dateOnly.date(from: value)
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}
