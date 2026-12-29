import Foundation

enum SpendingProviderCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case aiModels = "AI & Models"
    case cloudHosting = "Cloud & Hosting"
    case databasesInfra = "Databases & Infra"
    case devTools = "Dev Tools"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .aiModels: "sparkles"
        case .cloudHosting: "cloud"
        case .databasesInfra: "cylinder.split.1x2"
        case .devTools: "wrench.and.screwdriver"
        }
    }
}

struct SpendingDailyBucket: Codable, Hashable, Sendable, Identifiable {
    let date: Date
    let amount: Decimal

    var id: Date { date }

    init(date: Date, amount: Decimal) {
        self.date = date
        self.amount = amount
    }
}

struct SpendingBreakdownItem: Codable, Hashable, Sendable, Identifiable {
    let label: String
    let amount: Decimal
    let detail: String?

    var id: String {
        if let detail, !detail.isEmpty {
            return "\(label)::\(detail)"
        }
        return label
    }

    init(label: String, amount: Decimal, detail: String? = nil) {
        self.label = label
        self.amount = amount
        self.detail = detail
    }
}

struct SpendingSubscription: Codable, Hashable, Sendable, Identifiable {
    let id: UUID
    var name: String
    var category: SpendingProviderCategory
    var monthlyAmount: Decimal
    var currency: String
    var billingDay: Int?
    var portalURL: String?
    var isEnabled: Bool

    init(
        id: UUID = UUID(),
        name: String,
        category: SpendingProviderCategory,
        monthlyAmount: Decimal,
        currency: String = "USD",
        billingDay: Int? = nil,
        portalURL: String? = nil,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.monthlyAmount = monthlyAmount
        self.currency = currency.uppercased()
        self.billingDay = billingDay
        self.portalURL = portalURL
        self.isEnabled = isEnabled
    }

    static let presets: [SpendingSubscription] = [
        SpendingSubscription(
            id: UUID(uuid: (0xA1, 0x00, 0x00, 0x01, 0x50, 0x4B, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01)),
            name: "Cursor Pro",
            category: .devTools,
            monthlyAmount: 20,
            currency: "USD",
            billingDay: nil,
            portalURL: "https://cursor.com/dashboard?tab=billing",
            isEnabled: true
        ),
        SpendingSubscription(
            id: UUID(uuid: (0xA1, 0x00, 0x00, 0x02, 0x50, 0x4B, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02)),
            name: "Claude Max",
            category: .aiModels,
            monthlyAmount: 100,
            currency: "USD",
            billingDay: nil,
            portalURL: "https://claude.ai/settings/billing",
            isEnabled: true
        ),
        SpendingSubscription(
            id: UUID(uuid: (0xA1, 0x00, 0x00, 0x03, 0x50, 0x4B, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03)),
            name: "ChatGPT Plus",
            category: .aiModels,
            monthlyAmount: 20,
            currency: "USD",
            billingDay: nil,
            portalURL: "https://chatgpt.com/#settings/Subscription",
            isEnabled: true
        ),
        SpendingSubscription(
            id: UUID(uuid: (0xA1, 0x00, 0x00, 0x04, 0x50, 0x4B, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04)),
            name: "ChatGPT Pro",
            category: .aiModels,
            monthlyAmount: 200,
            currency: "USD",
            billingDay: nil,
            portalURL: "https://chatgpt.com/#settings/Subscription",
            isEnabled: true
        ),
        SpendingSubscription(
            id: UUID(uuid: (0xA1, 0x00, 0x00, 0x05, 0x50, 0x4B, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x05)),
            name: "Vercel Pro",
            category: .cloudHosting,
            monthlyAmount: 20,
            currency: "USD",
            billingDay: nil,
            portalURL: "https://vercel.com/dashboard/usage",
            isEnabled: true
        ),
        SpendingSubscription(
            id: UUID(uuid: (0xA1, 0x00, 0x00, 0x06, 0x50, 0x4B, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x06)),
            name: "Supabase Pro",
            category: .databasesInfra,
            monthlyAmount: 25,
            currency: "USD",
            billingDay: nil,
            portalURL: "https://supabase.com/dashboard/org/_/billing",
            isEnabled: true
        ),
        SpendingSubscription(
            id: UUID(uuid: (0xA1, 0x00, 0x00, 0x07, 0x50, 0x4B, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x07)),
            name: "GitHub Copilot",
            category: .devTools,
            monthlyAmount: 10,
            currency: "USD",
            billingDay: nil,
            portalURL: "https://github.com/settings/billing",
            isEnabled: true
        ),
        SpendingSubscription(
            id: UUID(uuid: (0xA1, 0x00, 0x00, 0x08, 0x50, 0x4B, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x08)),
            name: "Cloudflare Paid",
            category: .cloudHosting,
            monthlyAmount: 5,
            currency: "USD",
            billingDay: nil,
            portalURL: "https://dash.cloudflare.com/profile",
            isEnabled: true
        ),
        SpendingSubscription(
            id: UUID(uuid: (0xA1, 0x00, 0x00, 0x09, 0x50, 0x4B, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x09)),
            name: "Hetzner VPS",
            category: .cloudHosting,
            monthlyAmount: 10,
            currency: "USD",
            billingDay: nil,
            portalURL: "https://console.hetzner.cloud",
            isEnabled: true
        ),
        SpendingSubscription(
            id: UUID(uuid: (0xA1, 0x00, 0x00, 0x0A, 0x50, 0x4B, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x0A)),
            name: "Fly.io",
            category: .cloudHosting,
            monthlyAmount: 10,
            currency: "USD",
            billingDay: nil,
            portalURL: "https://fly.io/dashboard/personal/billing",
            isEnabled: true
        ),
        SpendingSubscription(
            id: UUID(uuid: (0xA1, 0x00, 0x00, 0x0B, 0x50, 0x4B, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x0B)),
            name: "Render",
            category: .cloudHosting,
            monthlyAmount: 19,
            currency: "USD",
            billingDay: nil,
            portalURL: "https://dashboard.render.com/billing",
            isEnabled: true
        ),
        SpendingSubscription(
            id: UUID(uuid: (0xA1, 0x00, 0x00, 0x0C, 0x50, 0x4B, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x0C)),
            name: "Perplexity Pro",
            category: .aiModels,
            monthlyAmount: 20,
            currency: "USD",
            billingDay: nil,
            portalURL: "https://www.perplexity.ai/settings/account",
            isEnabled: true
        ),
    ]
}

struct SpendingConfiguration: Codable, Equatable, Sendable {
    var enabledProviders: [OperationsCostProvider]
    var scopeIDs: [String: String]
    var providerBudgets: [String: Decimal]
    var subscriptions: [SpendingSubscription]

    init(
        enabledProviders: [OperationsCostProvider] = [],
        scopeIDs: [String: String] = [:],
        providerBudgets: [String: Decimal] = [:],
        subscriptions: [SpendingSubscription] = []
    ) {
        self.enabledProviders = enabledProviders
        self.scopeIDs = scopeIDs
        self.providerBudgets = providerBudgets
        self.subscriptions = subscriptions
    }

    private enum CodingKeys: String, CodingKey {
        case enabledProviders, scopeIDs, providerBudgets, subscriptions
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawProviders = try container.decodeIfPresent([String].self, forKey: .enabledProviders) ?? []
        var seen = Set<OperationsCostProvider>()
        self.enabledProviders = rawProviders.compactMap { raw in
            guard let provider = OperationsCostProvider(rawValue: raw), seen.insert(provider).inserted else {
                return nil
            }
            return provider
        }
        self.scopeIDs = try container.decodeIfPresent([String: String].self, forKey: .scopeIDs) ?? [:]
        self.providerBudgets = try container.decodeIfPresent([String: Decimal].self, forKey: .providerBudgets) ?? [:]
        self.subscriptions = try container.decodeIfPresent([SpendingSubscription].self, forKey: .subscriptions) ?? []
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabledProviders.map(\.rawValue), forKey: .enabledProviders)
        let cleanedScopes = scopeIDs.compactMapValues { raw -> String? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        try container.encode(cleanedScopes, forKey: .scopeIDs)
        try container.encode(providerBudgets, forKey: .providerBudgets)
        try container.encode(subscriptions, forKey: .subscriptions)
    }

    func scopeID(for provider: OperationsCostProvider) -> String? {
        guard let raw = scopeIDs[provider.rawValue] else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    mutating func setScopeID(_ value: String?, for provider: OperationsCostProvider) {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            scopeIDs.removeValue(forKey: provider.rawValue)
        } else {
            scopeIDs[provider.rawValue] = trimmed
        }
    }

    func budget(for provider: OperationsCostProvider) -> Decimal? {
        guard let amount = providerBudgets[provider.rawValue], amount > 0 else { return nil }
        return amount
    }

    mutating func setBudget(_ value: Decimal?, for provider: OperationsCostProvider) {
        if let value, value > 0 {
            providerBudgets[provider.rawValue] = value
        } else {
            providerBudgets.removeValue(forKey: provider.rawValue)
        }
    }

    func isEnabled(_ provider: OperationsCostProvider) -> Bool {
        enabledProviders.contains(provider)
    }

    mutating func setEnabled(_ enabled: Bool, for provider: OperationsCostProvider) {
        if enabled {
            if !enabledProviders.contains(provider) {
                enabledProviders.append(provider)
            }
        } else {
            enabledProviders.removeAll { $0 == provider }
        }
    }

    private static let configFileName = "spending-config.json"
    private static let cacheFileName = "spending-reports-cache.json"

    static func operationsDirectory() throws -> URL {
        let root = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return root.appendingPathComponent("PortsKiller/Operations", isDirectory: true)
    }

    static func load() -> SpendingConfiguration {
        guard let dir = try? operationsDirectory() else { return SpendingConfiguration() }
        return load(from: dir)
    }

    static func load(from directory: URL) -> SpendingConfiguration {
        let url = directory.appendingPathComponent(configFileName)
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(SpendingConfiguration.self, from: data) else {
            return SpendingConfiguration()
        }
        return decoded
    }

    func save() throws {
        let dir = try Self.operationsDirectory()
        try save(to: dir)
    }

    func save(to directory: URL) throws {
        try Self.writeSecureJSON(self, to: directory.appendingPathComponent(Self.configFileName), directory: directory)
    }

    static func loadCachedReports() -> [OperationsCostProvider: OperationsProviderCostSnapshot] {
        guard let dir = try? operationsDirectory() else { return [:] }
        return loadCachedReports(from: dir)
    }

    static func loadCachedReports(from directory: URL) -> [OperationsCostProvider: OperationsProviderCostSnapshot] {
        let url = directory.appendingPathComponent(cacheFileName)
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return [:]
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let rawMap = try? decoder.decode([String: OperationsProviderCostSnapshot].self, from: data) else {
            return [:]
        }
        var result: [OperationsCostProvider: OperationsProviderCostSnapshot] = [:]
        result.reserveCapacity(rawMap.count)
        for (key, snapshot) in rawMap {
            if let provider = OperationsCostProvider(rawValue: key), snapshot.provider == provider {
                result[provider] = snapshot
            }
        }
        return result
    }

    static func saveCachedReports(_ reports: [OperationsCostProvider: OperationsProviderCostSnapshot]) throws {
        let dir = try operationsDirectory()
        try saveCachedReports(reports, to: dir)
    }

    static func saveCachedReports(
        _ reports: [OperationsCostProvider: OperationsProviderCostSnapshot],
        to directory: URL
    ) throws {
        var rawMap: [String: OperationsProviderCostSnapshot] = [:]
        rawMap.reserveCapacity(reports.count)
        for (provider, snapshot) in reports {
            rawMap[provider.rawValue] = snapshot
        }
        try writeSecureJSON(rawMap, to: directory.appendingPathComponent(cacheFileName), directory: directory, iso8601Dates: true)
    }

    private static func writeSecureJSON<Value: Encodable>(
        _ value: Value,
        to fileURL: URL,
        directory: URL,
        iso8601Dates: Bool = false
    ) throws {
        let fm = FileManager.default
        try fm.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if iso8601Dates {
            encoder.dateEncodingStrategy = .iso8601
        }
        let data = try encoder.encode(value)
        try data.write(to: fileURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}

struct SpendingSummary: Equatable, Sendable {
    let liveAPIsUSD: Decimal
    let googleCloudNetUSD: Decimal
    let googleCloudGrossUSD: Decimal
    let focusCSVUSD: Decimal
    let focusCSVBilledUSD: Decimal
    let subscriptionsUSD: Decimal
    let totalMonthlyUSD: Decimal
    let remainingPrepaidUSD: Decimal
    let dailyBurnRateUSD: Decimal
    let projectedEndOfMonthUSD: Decimal
    let nonUSDSpendByCurrency: [String: Decimal]
    let nonUSDPrepaidByCurrency: [String: Decimal]
}

enum SpendingAggregator {
    static func isUSDSpendSnapshot(_ snapshot: OperationsProviderCostSnapshot) -> Bool {
        guard snapshot.provider.supportsUSDTotal else { return false }
        guard snapshot.currency.uppercased() == "USD" else { return false }
        switch snapshot.kind {
        case .currentPeriodUsage, .reportedUsageCosts:
            return true
        case .creditBalance, .usageQuota, .subscriptionPlan:
            return false
        }
    }

    static func summarize(
        providerReports: [OperationsCostProvider: OperationsProviderCostSnapshot],
        cloudBilling: OperationsBillingSnapshot? = nil,
        focusBilling: OperationsFocusCostSnapshot? = nil,
        subscriptions: [SpendingSubscription] = [],
        useCloudGross: Bool = false,
        excludeGeminiFromCloud: Bool = false,
        asOf: Date = Date()
    ) -> SpendingSummary {
        var liveAPIsUSD = Decimal.zero
        var remainingPrepaidUSD = Decimal.zero
        var nonUSDSpend: [String: Decimal] = [:]
        var nonUSDPrepaid: [String: Decimal] = [:]

        let calendar = utcCalendar()
        let daysInMonth = max(1, calendar.range(of: .day, in: .month, for: asOf)?.count ?? 30)
        let elapsedDays = max(1, min(daysInMonth, calendar.component(.day, from: asOf)))
        let projectionRatio = Decimal(daysInMonth) / Decimal(elapsedDays)

        var projectedVariableUSD = Decimal.zero

        for (_, snapshot) in providerReports {
            let currency = snapshot.currency.uppercased()

            if let remaining = snapshot.remainingBalance, !remaining.isNaN, remaining > 0 {
                if currency == "USD" {
                    remainingPrepaidUSD += remaining
                } else if isISO3Currency(currency) {
                    nonUSDPrepaid[currency, default: .zero] += remaining
                }
            }

            if isUSDSpendSnapshot(snapshot) {
                liveAPIsUSD += snapshot.amount
                if let explicitProjection = snapshot.projectedAmount, !explicitProjection.isNaN {
                    projectedVariableUSD += explicitProjection
                } else {
                    projectedVariableUSD += snapshot.amount * projectionRatio
                }
            } else if snapshot.provider.supportsUSDTotal,
                      (snapshot.kind == .currentPeriodUsage || snapshot.kind == .reportedUsageCosts),
                      isISO3Currency(currency),
                      currency != "USD",
                      snapshot.amount != 0 {
                nonUSDSpend[currency, default: .zero] += snapshot.amount
            }
        }

        let (cloudNetUSD, cloudGrossUSD) = cloudUSDTotals(
            cloudBilling,
            excludeGemini: excludeGeminiFromCloud,
            nonUSDOut: &nonUSDSpend,
            useCloudGross: useCloudGross
        )
        let activeCloudUSD = useCloudGross ? cloudGrossUSD : cloudNetUSD
        projectedVariableUSD += activeCloudUSD * projectionRatio

        let focusUSD: Decimal
        let focusBilledUSD: Decimal
        if let focusBilling {
            let currency = focusBilling.currency.uppercased()
            if currency == "USD" {
                focusUSD = focusBilling.effectiveCost
                focusBilledUSD = focusBilling.billedCost
            } else {
                focusUSD = .zero
                focusBilledUSD = .zero
                if isISO3Currency(currency), focusBilling.effectiveCost != 0 {
                    nonUSDSpend[currency, default: .zero] += focusBilling.effectiveCost
                }
            }
        } else {
            focusUSD = .zero
            focusBilledUSD = .zero
        }
        projectedVariableUSD += focusUSD * projectionRatio

        var subscriptionsUSD = Decimal.zero
        for sub in subscriptions where sub.isEnabled && sub.monthlyAmount > 0 {
            let currency = sub.currency.uppercased()
            if currency == "USD" {
                subscriptionsUSD += sub.monthlyAmount
            } else if isISO3Currency(currency) {
                nonUSDSpend[currency, default: .zero] += sub.monthlyAmount
            }
        }

        let variableUSD = liveAPIsUSD + activeCloudUSD + focusUSD
        let totalMonthlyUSD = variableUSD + subscriptionsUSD
        let dailyBurnRateUSD = (variableUSD / Decimal(elapsedDays)) + (subscriptionsUSD / Decimal(daysInMonth))
        let projectedEndOfMonthUSD = projectedVariableUSD + subscriptionsUSD

        return SpendingSummary(
            liveAPIsUSD: liveAPIsUSD,
            googleCloudNetUSD: cloudNetUSD,
            googleCloudGrossUSD: cloudGrossUSD,
            focusCSVUSD: focusUSD,
            focusCSVBilledUSD: focusBilledUSD,
            subscriptionsUSD: subscriptionsUSD,
            totalMonthlyUSD: totalMonthlyUSD,
            remainingPrepaidUSD: remainingPrepaidUSD,
            dailyBurnRateUSD: dailyBurnRateUSD,
            projectedEndOfMonthUSD: projectedEndOfMonthUSD,
            nonUSDSpendByCurrency: nonUSDSpend,
            nonUSDPrepaidByCurrency: nonUSDPrepaid
        )
    }

    static func categoryTotals(
        providerReports: [OperationsCostProvider: OperationsProviderCostSnapshot],
        cloudBilling: OperationsBillingSnapshot? = nil,
        focusBilling: OperationsFocusCostSnapshot? = nil,
        subscriptions: [SpendingSubscription] = [],
        useCloudGross: Bool = false,
        excludeGeminiFromCloud: Bool = false
    ) -> [(category: SpendingProviderCategory, amount: Decimal, share: Double)] {
        var totals: [SpendingProviderCategory: Decimal] = [:]

        for (provider, snapshot) in providerReports where isUSDSpendSnapshot(snapshot) && snapshot.amount > 0 {
            totals[provider.category, default: .zero] += snapshot.amount
        }

        var ignoredNonUSD: [String: Decimal] = [:]
        let (cloudNet, cloudGross) = cloudUSDTotals(
            cloudBilling,
            excludeGemini: excludeGeminiFromCloud,
            nonUSDOut: &ignoredNonUSD,
            useCloudGross: useCloudGross
        )
        let activeCloud = useCloudGross ? cloudGross : cloudNet
        if activeCloud > 0 {
            totals[.cloudHosting, default: .zero] += activeCloud
        }

        if let focusBilling, focusBilling.currency.uppercased() == "USD", focusBilling.effectiveCost > 0 {
            totals[.cloudHosting, default: .zero] += focusBilling.effectiveCost
        }

        for sub in subscriptions where sub.isEnabled && sub.currency.uppercased() == "USD" && sub.monthlyAmount > 0 {
            totals[sub.category, default: .zero] += sub.monthlyAmount
        }

        let positiveTotal = totals.values.reduce(Decimal.zero) { $0 + $1 }
        let totalDouble = NSDecimalNumber(decimal: positiveTotal).doubleValue

        return totals
            .filter { $0.value > 0 }
            .map { category, amount in
                let share = totalDouble > 0 ? NSDecimalNumber(decimal: amount).doubleValue / totalDouble : 0
                return (category: category, amount: amount, share: share)
            }
            .sorted { lhs, rhs in
                if lhs.amount == rhs.amount {
                    return lhs.category.rawValue < rhs.category.rawValue
                }
                return lhs.amount > rhs.amount
            }
    }

    static func topServiceBreakdown(
        providerReports: [OperationsCostProvider: OperationsProviderCostSnapshot],
        cloudBilling: OperationsBillingSnapshot? = nil,
        focusBilling: OperationsFocusCostSnapshot? = nil,
        subscriptions: [SpendingSubscription] = [],
        useCloudGross: Bool = false,
        excludeGeminiFromCloud: Bool = false
    ) -> [(label: String, category: SpendingProviderCategory, amount: Decimal, share: Double)] {
        struct Key: Hashable {
            let label: String
            let category: SpendingProviderCategory
        }

        var totals: [Key: Decimal] = [:]

        for (provider, snapshot) in providerReports where isUSDSpendSnapshot(snapshot) && snapshot.amount > 0 {
            totals[Key(label: provider.title, category: provider.category), default: .zero] += snapshot.amount
        }

        var ignoredNonUSD: [String: Decimal] = [:]
        let (cloudNet, cloudGross) = cloudUSDTotals(
            cloudBilling,
            excludeGemini: excludeGeminiFromCloud,
            nonUSDOut: &ignoredNonUSD,
            useCloudGross: useCloudGross
        )
        let activeCloud = useCloudGross ? cloudGross : cloudNet
        if activeCloud > 0 {
            totals[Key(label: "Google Cloud", category: .cloudHosting), default: .zero] += activeCloud
        }

        if let focusBilling, focusBilling.currency.uppercased() == "USD", focusBilling.effectiveCost > 0 {
            let label = focusBilling.providers.isEmpty
                ? "FOCUS Report"
                : focusBilling.providers.joined(separator: ", ")
            totals[Key(label: label, category: .cloudHosting), default: .zero] += focusBilling.effectiveCost
        }

        for sub in subscriptions where sub.isEnabled && sub.currency.uppercased() == "USD" && sub.monthlyAmount > 0 {
            totals[Key(label: sub.name, category: sub.category), default: .zero] += sub.monthlyAmount
        }

        let positiveTotal = totals.values.reduce(Decimal.zero) { $0 + $1 }
        let totalDouble = NSDecimalNumber(decimal: positiveTotal).doubleValue

        return totals
            .filter { $0.value > 0 }
            .map { key, amount in
                let share = totalDouble > 0 ? NSDecimalNumber(decimal: amount).doubleValue / totalDouble : 0
                return (label: key.label, category: key.category, amount: amount, share: share)
            }
            .sorted { lhs, rhs in
                if lhs.amount == rhs.amount {
                    return lhs.label.localizedStandardCompare(rhs.label) == .orderedAscending
                }
                return lhs.amount > rhs.amount
            }
    }

    static func mergedDailyBuckets(
        providerReports: [OperationsCostProvider: OperationsProviderCostSnapshot]
    ) -> [SpendingDailyBucket] {
        let calendar = utcCalendar()
        var byDay: [Date: Decimal] = [:]

        for (_, snapshot) in providerReports where isUSDSpendSnapshot(snapshot) {
            for bucket in snapshot.dailyBuckets where !bucket.amount.isNaN {
                let day = calendar.startOfDay(for: bucket.date)
                byDay[day, default: .zero] += bucket.amount
            }
        }

        return byDay
            .map { SpendingDailyBucket(date: $0.key, amount: $0.value) }
            .sorted { $0.date < $1.date }
    }

    static func totalRemainingPrepaidUSD(
        providerReports: [OperationsCostProvider: OperationsProviderCostSnapshot]
    ) -> Decimal {
        providerReports.values.reduce(Decimal.zero) { sum, snapshot in
            guard snapshot.currency.uppercased() == "USD",
                  let remaining = snapshot.remainingBalance,
                  !remaining.isNaN,
                  remaining > 0 else {
                return sum
            }
            return sum + remaining
        }
    }

    static func dailyBurnRateUSD(
        providerReports: [OperationsCostProvider: OperationsProviderCostSnapshot],
        cloudBilling: OperationsBillingSnapshot? = nil,
        focusBilling: OperationsFocusCostSnapshot? = nil,
        subscriptions: [SpendingSubscription] = [],
        useCloudGross: Bool = false,
        excludeGeminiFromCloud: Bool = false,
        asOf: Date = Date()
    ) -> Decimal {
        summarize(
            providerReports: providerReports,
            cloudBilling: cloudBilling,
            focusBilling: focusBilling,
            subscriptions: subscriptions,
            useCloudGross: useCloudGross,
            excludeGeminiFromCloud: excludeGeminiFromCloud,
            asOf: asOf
        ).dailyBurnRateUSD
    }

    static func projectedEndOfMonthUSD(
        providerReports: [OperationsCostProvider: OperationsProviderCostSnapshot],
        cloudBilling: OperationsBillingSnapshot? = nil,
        focusBilling: OperationsFocusCostSnapshot? = nil,
        subscriptions: [SpendingSubscription] = [],
        useCloudGross: Bool = false,
        excludeGeminiFromCloud: Bool = false,
        asOf: Date = Date()
    ) -> Decimal {
        summarize(
            providerReports: providerReports,
            cloudBilling: cloudBilling,
            focusBilling: focusBilling,
            subscriptions: subscriptions,
            useCloudGross: useCloudGross,
            excludeGeminiFromCloud: excludeGeminiFromCloud,
            asOf: asOf
        ).projectedEndOfMonthUSD
    }

    private static func cloudUSDTotals(
        _ snapshot: OperationsBillingSnapshot?,
        excludeGemini: Bool,
        nonUSDOut: inout [String: Decimal],
        useCloudGross: Bool
    ) -> (net: Decimal, gross: Decimal) {
        guard let snapshot else { return (.zero, .zero) }
        let canFilter = snapshot.rows.contains { $0.service != nil || $0.sku != nil }
        let rows = (canFilter && excludeGemini)
            ? snapshot.rows.filter { !isGeminiRow($0) }
            : snapshot.rows
        let net = rows.reduce(Decimal.zero) { $0 + $1.net }
        let gross = rows.reduce(Decimal.zero) { $0 + $1.usageCost }
        guard let rawCurrency = snapshot.currency?.uppercased() else {
            return (.zero, .zero)
        }
        if rawCurrency == "USD" {
            return (net, gross)
        }
        let nonUSDAmount = useCloudGross ? gross : net
        if isISO3Currency(rawCurrency), nonUSDAmount != 0 {
            nonUSDOut[rawCurrency, default: .zero] += nonUSDAmount
        }
        return (.zero, .zero)
    }

    private static func isGeminiRow(_ row: OperationsBillingRow) -> Bool {
        let fields = [row.service, row.sku].compactMap { $0?.lowercased() }
        return fields.contains { $0.contains("gemini") }
    }

    private static func isISO3Currency(_ value: String) -> Bool {
        value.count == 3 && value.unicodeScalars.allSatisfy { ("A"..."Z").contains($0) }
    }

    private static func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.gmt
        return calendar
    }
}
