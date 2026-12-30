import AppKit
import SwiftUI
import UniformTypeIdentifiers

private typealias SpendingState<Value> = SwiftUI.State<Value>

// MARK: - Category Visual Accents

extension SpendingProviderCategory {
    var accentColor: Color {
        switch self {
        case .aiModels: WorkspaceStyle.accentBlue
        case .cloudHosting: WorkspaceStyle.portAccent
        case .databasesInfra: WorkspaceStyle.accentViolet
        case .devTools: WorkspaceStyle.caution
        }
    }

    var shortLabel: String {
        switch self {
        case .aiModels: "AI"
        case .cloudHosting: "Cloud"
        case .databasesInfra: "Infra"
        case .devTools: "Tools"
        }
    }
}

// MARK: - Unified Service Row Model

private struct SpendingServiceItem: Identifiable {
    enum SourceKind {
        case provider(OperationsCostProvider)
        case googleCloud
        case focusCSV
        case subscription(SpendingSubscription)
    }

    let id: String
    let title: String
    let symbol: String
    let category: SpendingProviderCategory
    let sortAmount: Double
    let barAmount: Double
    let primaryValue: String
    let primarySuffix: String?
    let primaryColor: Color
    let errorText: String?
    let breakdown: [SpendingBreakdownItem]
    let kind: SourceKind
}

// MARK: - Main Spending Dashboard View

struct SpendingView: View {
    @ObservedObject var model: OperationsModel
    @AppStorage("operations.billingExportTable") private var exportTable = ""
    @AppStorage("operations.excludeGemini") private var excludeGemini = false
    @AppStorage("operations.monthlyBudget") private var monthlyBudgetText = ""

    @SpendingState private var showingCatalog = false
    @SpendingState private var catalogInitialTab: SpendingCatalogSheet.Tab = .apis
    @SpendingState private var editingProvider: OperationsCostProvider?
    @SpendingState private var selectedCategory: SpendingProviderCategory?
    @SpendingState private var hoveredDayIndex: Int?
    @SpendingState private var hoveredRowID: String?
    @SpendingState private var expandedRows: Set<String> = []
    @SpendingState private var editingBudget = false
    @SpendingState private var budgetDraft = ""

    private var summary: SpendingSummary {
        SpendingAggregator.summarize(
            providerReports: model.providerReports,
            cloudBilling: model.billing,
            focusBilling: model.focusBilling,
            subscriptions: model.spendingConfig.subscriptions,
            useCloudGross: false,
            excludeGeminiFromCloud: excludeGemini
        )
    }

    private var categoryShares: [(category: SpendingProviderCategory, amount: Decimal, share: Double)] {
        SpendingAggregator.categoryTotals(
            providerReports: model.providerReports,
            cloudBilling: model.billing,
            focusBilling: model.focusBilling,
            subscriptions: model.spendingConfig.subscriptions,
            useCloudGross: false,
            excludeGeminiFromCloud: excludeGemini
        )
    }

    private var dailyBuckets: [SpendingDailyBucket] {
        SpendingAggregator.mergedDailyBuckets(providerReports: model.providerReports)
    }

    private var activeProviders: [OperationsCostProvider] {
        OperationsCostProvider.allCases.filter {
            model.spendingConfig.isEnabled($0)
                || OperationsProviderCosts.configured($0)
                || model.providerReports[$0] != nil
        }
    }

    private var enabledSubscriptions: [SpendingSubscription] {
        model.spendingConfig.subscriptions.filter(\.isEnabled)
    }

    private var hasAnySource: Bool {
        !activeProviders.isEmpty
            || model.billing != nil
            || model.focusBilling != nil
            || !model.spendingConfig.subscriptions.isEmpty
    }

    private var monthlyBudgetAmount: Decimal? {
        let trimmed = monthlyBudgetText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let value = Decimal(string: trimmed, locale: Locale(identifier: "en_US_POSIX"))
                ?? Decimal(string: trimmed, locale: .current),
              value > 0 else {
            return nil
        }
        return value
    }

    private var serviceItems: [SpendingServiceItem] {
        var items: [SpendingServiceItem] = []

        if let cloud = model.billing {
            let canFilter = cloud.rows.contains { $0.service != nil || $0.sku != nil }
            let rows = canFilter && excludeGemini ? cloud.rows.filter { !isGeminiRow($0) } : cloud.rows
            let net = rows.reduce(Decimal.zero) { $0 + $1.net }
            var byService: [String: Decimal] = [:]
            for row in rows {
                let key = row.service ?? row.project ?? row.sku ?? "Other"
                byService[key, default: .zero] += row.net
            }
            let breakdown = byService
                .map { SpendingBreakdownItem(label: $0.key, amount: $0.value) }
                .sorted { $0.amount > $1.amount }
            let num = NSDecimalNumber(decimal: max(net, 0)).doubleValue
            items.append(SpendingServiceItem(
                id: "google-cloud",
                title: "Google Cloud",
                symbol: "cloud",
                category: .cloudHosting,
                sortAmount: num,
                barAmount: num,
                primaryValue: formatCurrency(net, code: cloud.currency ?? "USD"),
                primarySuffix: nil,
                primaryColor: WorkspaceStyle.ink,
                errorText: nil,
                breakdown: breakdown,
                kind: .googleCloud
            ))
        }

        if let focus = model.focusBilling {
            let num = NSDecimalNumber(decimal: max(focus.effectiveCost, 0)).doubleValue
            let title = focus.providers.count == 1 ? focus.providers[0] : "FOCUS CSV"
            items.append(SpendingServiceItem(
                id: "focus-csv",
                title: title,
                symbol: "doc.text",
                category: .cloudHosting,
                sortAmount: num,
                barAmount: num,
                primaryValue: formatCurrency(focus.effectiveCost, code: focus.currency),
                primarySuffix: nil,
                primaryColor: WorkspaceStyle.ink,
                errorText: nil,
                breakdown: [],
                kind: .focusCSV
            ))
        }

        for provider in activeProviders {
            let snap = model.providerReports[provider]
            let error = model.providerErrors[provider]
            let formatted = formatProviderPrimary(provider: provider, snapshot: snap)
            items.append(SpendingServiceItem(
                id: "provider-\(provider.rawValue)",
                title: provider.title,
                symbol: provider.symbolName,
                category: provider.category,
                sortAmount: formatted.sortAmount,
                barAmount: formatted.barAmount,
                primaryValue: formatted.value,
                primarySuffix: formatted.suffix,
                primaryColor: formatted.color,
                errorText: error,
                breakdown: snap?.breakdown ?? [],
                kind: .provider(provider)
            ))
        }

        for sub in enabledSubscriptions {
            let num = NSDecimalNumber(decimal: max(sub.monthlyAmount, 0)).doubleValue
            items.append(SpendingServiceItem(
                id: "sub-\(sub.id.uuidString)",
                title: sub.name,
                symbol: sub.category.symbolName,
                category: sub.category,
                sortAmount: num,
                barAmount: num,
                primaryValue: formatWholeOrCents(sub.monthlyAmount, code: sub.currency),
                primarySuffix: "/mo",
                primaryColor: WorkspaceStyle.ink,
                errorText: nil,
                breakdown: [],
                kind: .subscription(sub)
            ))
        }

        if let selectedCategory {
            items = items.filter { $0.category == selectedCategory }
        }

        return items.sorted { lhs, rhs in
            if lhs.sortAmount != rhs.sortAmount { return lhs.sortAmount > rhs.sortAmount }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let issue = model.issue {
                issueBanner(issue)
            }

            if !hasAnySource {
                emptyStage
            } else {
                overviewCard
                serviceList
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("workspace.spending")
        .onAppear {
            model.loadSaved()
        }
        .onChange(of: model.openSpendingCatalogRequest) { _ in
            openCatalog(tab: .apis)
        }
        .sheet(isPresented: $showingCatalog) {
            SpendingCatalogSheet(
                model: model,
                initialTab: catalogInitialTab,
                initialProvider: editingProvider,
                exportTable: $exportTable,
                excludeGemini: $excludeGemini,
                monthlyBudgetText: $monthlyBudgetText
            ) {
                showingCatalog = false
                editingProvider = nil
            }
        }
        .sheet(isPresented: $editingBudget) {
            budgetSheet
        }
    }

    private func openCatalog(tab: SpendingCatalogSheet.Tab, provider: OperationsCostProvider? = nil) {
        catalogInitialTab = tab
        editingProvider = provider
        showingCatalog = true
    }

    private func issueBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11.5))
                .foregroundStyle(WorkspaceStyle.caution)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous)
        )
    }

    // MARK: - Minimal Empty State

    private var emptyStage: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 48)

            VStack(spacing: 10) {
                Image(systemName: "chart.pie")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(WorkspaceStyle.subtleInk)

                Text("No services connected")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.ink)

                Button {
                    openCatalog(tab: .apis)
                } label: {
                    Text("Add service")
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 16)
                        .frame(height: 32)
                }
                .buttonStyle(WorkspacePrimaryButton(cornerRadius: 8))
                .padding(.top, 4)
            }

            HStack(spacing: 8) {
                quickPickButton(title: "OpenAI", symbol: OperationsCostProvider.openAI.symbolName, color: SpendingProviderCategory.aiModels.accentColor) {
                    openCatalog(tab: .apis, provider: .openAI)
                }
                quickPickButton(title: "Anthropic", symbol: OperationsCostProvider.anthropic.symbolName, color: SpendingProviderCategory.aiModels.accentColor) {
                    openCatalog(tab: .apis, provider: .anthropic)
                }
                quickPickButton(title: "Vercel", symbol: OperationsCostProvider.vercel.symbolName, color: SpendingProviderCategory.cloudHosting.accentColor) {
                    openCatalog(tab: .apis, provider: .vercel)
                }
                quickPickButton(title: "Google Cloud", symbol: "cloud", color: SpendingProviderCategory.cloudHosting.accentColor) {
                    openCatalog(tab: .cloudCSV)
                }
            }
            .padding(.top, 6)

            Spacer(minLength: 48)
        }
        .frame(maxWidth: .infinity)
    }

    private func quickPickButton(title: String, symbol: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(color)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
        }
        .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 8))
    }

    // MARK: - Unified Infographic Overview Card

    private var overviewCard: some View {
        HStack(alignment: .center, spacing: 20) {
            // Left: Donut + pace/budget + category shares
            HStack(alignment: .center, spacing: 18) {
                donutChart
                    .frame(width: 100, height: 100)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verbatim: "\(formatCurrency(summary.dailyBurnRateUSD))/d")
                            .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.mutedInk)

                        Button {
                            budgetDraft = monthlyBudgetText
                            editingBudget = true
                        } label: {
                            budgetInlineLabel
                        }
                        .buttonStyle(.plain)
                        .help("Edit monthly budget")
                    }

                    if let budget = monthlyBudgetAmount {
                        let ratio = min(
                            NSDecimalNumber(decimal: summary.totalMonthlyUSD).doubleValue
                                / max(NSDecimalNumber(decimal: budget).doubleValue, 0.01),
                            1.0
                        )
                        let over = summary.totalMonthlyUSD > budget
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(WorkspaceStyle.track)
                                Capsule()
                                    .fill(over ? WorkspaceStyle.negative : (ratio >= 0.85 ? WorkspaceStyle.caution : WorkspaceStyle.positive))
                                    .frame(width: max(4, geo.size.width * ratio))
                            }
                        }
                        .frame(height: 4)
                    }

                    if !categoryShares.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(categoryShares, id: \.category) { entry in
                                let isSelected = selectedCategory == entry.category
                                Button {
                                    withAnimation(.easeOut(duration: 0.14)) {
                                        selectedCategory = isSelected ? nil : entry.category
                                    }
                                } label: {
                                    HStack(spacing: 7) {
                                        Circle()
                                            .fill(entry.category.accentColor)
                                            .frame(width: 6, height: 6)
                                        Text(entry.category.shortLabel)
                                            .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                                            .foregroundStyle(isSelected ? WorkspaceStyle.ink : WorkspaceStyle.mutedInk)
                                        Spacer(minLength: 8)
                                        Text(verbatim: formatWholeOrCents(entry.amount))
                                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                                    }
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(
                                        isSelected ? WorkspaceStyle.selected : .clear,
                                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.top, 2)
                    }
                }
                .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Rectangle()
                .fill(WorkspaceStyle.hairline)
                .frame(width: 1)
                .padding(.vertical, 4)

            // Right: Daily chart when available, otherwise top-4 mini share bars
            rightInfographic
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(height: 158)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
        )
    }

    @ViewBuilder
    private var budgetInlineLabel: some View {
        if let budget = monthlyBudgetAmount {
            let remaining = budget - summary.totalMonthlyUSD
            if remaining >= 0 {
                Text(verbatim: "\(formatWholeOrCents(remaining)) left")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.positive)
            } else {
                Text(verbatim: "\(formatWholeOrCents(-remaining)) over")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.negative)
            }
        } else {
            Text("Set budget")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(WorkspaceStyle.subtleInk)
        }
    }

    private var donutChart: some View {
        ZStack {
            if categoryShares.isEmpty {
                Circle()
                    .stroke(WorkspaceStyle.track, lineWidth: 11)
            } else {
                let slices = donutSlices(from: categoryShares)
                ForEach(slices, id: \.category) { slice in
                    let dimmed = selectedCategory != nil && selectedCategory != slice.category
                    Circle()
                        .trim(from: slice.start, to: max(slice.start + 0.008, slice.end - 0.014))
                        .stroke(
                            slice.category.accentColor.opacity(dimmed ? 0.22 : 0.92),
                            style: StrokeStyle(lineWidth: 11, lineCap: .butt)
                        )
                        .rotationEffect(.degrees(-90))
                }
            }

            Text(verbatim: formatCompactTotal(summary.totalMonthlyUSD))
                .font(.system(size: 16, weight: .semibold).monospacedDigit())
                .foregroundStyle(WorkspaceStyle.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 12)
        }
    }

    private struct DonutSlice {
        let category: SpendingProviderCategory
        let start: CGFloat
        let end: CGFloat
    }

    private func donutSlices(from shares: [(category: SpendingProviderCategory, amount: Decimal, share: Double)]) -> [DonutSlice] {
        var cursor: CGFloat = 0
        return shares.map { item in
            let span = CGFloat(max(item.share, 0.02))
            let start = cursor
            let end = min(1.0, cursor + span)
            cursor = end
            return DonutSlice(category: item.category, start: start, end: end)
        }
    }

    @ViewBuilder
    private var rightInfographic: some View {
        if dailyBuckets.count >= 2 {
            let maxVal = dailyBuckets.map { NSDecimalNumber(decimal: $0.amount).doubleValue }.max() ?? 1
            let ceiling = max(maxVal, 0.01)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Daily")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    Spacer()
                    if let idx = hoveredDayIndex, idx >= 0, idx < dailyBuckets.count {
                        let bucket = dailyBuckets[idx]
                        Text(verbatim: "\(shortDateString(bucket.date))  \(formatCurrency(bucket.amount))")
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.ink)
                    } else {
                        Text(verbatim: "Peak \(formatCurrency(Decimal(maxVal)))")
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                }

                GeometryReader { geo in
                    let barHeight = max(24, geo.size.height - 16)
                    HStack(alignment: .bottom, spacing: 5) {
                        ForEach(Array(dailyBuckets.enumerated()), id: \.offset) { idx, bucket in
                            let val = NSDecimalNumber(decimal: bucket.amount).doubleValue
                            let ratio = min(max(val / ceiling, 0), 1)
                            let active = hoveredDayIndex == idx
                            VStack(spacing: 0) {
                                Spacer(minLength: 0)
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(active ? WorkspaceStyle.accentBlue : WorkspaceStyle.accentBlue.opacity(0.68))
                                    .frame(height: max(3, barHeight * ratio))
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                            .onHover { inside in hoveredDayIndex = inside ? idx : nil }
                        }
                    }
                    .frame(height: barHeight, alignment: .bottom)
                }

                HStack {
                    if let first = dailyBuckets.first {
                        Text(shortDateString(first.date))
                            .font(.system(size: 10.5))
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                    Spacer()
                    if let last = dailyBuckets.last {
                        Text(shortDateString(last.date))
                            .font(.system(size: 10.5))
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                }
            }
        } else {
            // Clean prepaid / top breakdown when no daily time-series is present
            let topItems = Array(serviceItems.filter { $0.barAmount > 0 }.prefix(4))
            let maxBar = max(topItems.first?.barAmount ?? 1, 0.01)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(summary.remainingPrepaidUSD > 0 ? "Credits" : "Top spend")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    Spacer()
                    if summary.remainingPrepaidUSD > 0 {
                        Text(verbatim: "\(formatCurrency(summary.remainingPrepaidUSD)) left")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.positive)
                    }
                }

                VStack(alignment: .leading, spacing: 7) {
                    ForEach(topItems) { item in
                        let ratio = min(max(item.barAmount / maxBar, 0.04), 1.0)
                        HStack(spacing: 8) {
                            Text(item.title)
                                .font(.system(size: 11.5))
                                .foregroundStyle(WorkspaceStyle.inkPrimary)
                                .lineLimit(1)
                                .frame(width: 84, alignment: .leading)
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(WorkspaceStyle.track)
                                    Capsule()
                                        .fill(item.category.accentColor.opacity(0.85))
                                        .frame(width: max(4, geo.size.width * ratio))
                                }
                            }
                            .frame(height: 5)
                            Text(verbatim: item.primaryValue)
                                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(WorkspaceStyle.inkPrimary)
                                .frame(width: 56, alignment: .trailing)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Unified Service List (Directly on Window Canvas)

    private var serviceList: some View {
        let items = serviceItems
        let maxBar = max(items.map(\.barAmount).max() ?? 1, 0.01)

        return VStack(alignment: .leading, spacing: 4) {
            if let selectedCategory {
                HStack(spacing: 6) {
                    Circle()
                        .fill(selectedCategory.accentColor)
                        .frame(width: 6, height: 6)
                    Text(selectedCategory.rawValue)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                    Button {
                        self.selectedCategory = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear category filter")
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(WorkspaceStyle.control, in: Capsule())
                .padding(.bottom, 6)
            }

            ForEach(items) { item in
                serviceRow(item, maxBar: maxBar)
            }
        }
    }

    private func serviceRow(_ item: SpendingServiceItem, maxBar: Double) -> some View {
        let isHovered = hoveredRowID == item.id
        let isExpandable = !item.breakdown.isEmpty
        let isExpanded = expandedRows.contains(item.id)
        let ratio = item.barAmount > 0 ? min(max(item.barAmount / maxBar, 0.03), 1.0) : 0

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: item.symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(item.category.accentColor)
                    .frame(width: 22)

                Text(item.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.ink)
                    .lineLimit(1)
                    .frame(width: 118, alignment: .leading)

                if let errorText = item.errorText {
                    Text(errorText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceStyle.negative)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if ratio > 0 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(WorkspaceStyle.track)
                            Capsule()
                                .fill(item.category.accentColor.opacity(0.78))
                                .frame(width: max(4, geo.size.width * ratio))
                        }
                    }
                    .frame(height: 4)
                    .frame(maxWidth: .infinity)
                } else {
                    Spacer(minLength: 8)
                }

                // Hover-only quiet row action (zero resting icon clutter)
                if isHovered {
                    rowHoverActions(for: item)
                }

                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(verbatim: item.primaryValue)
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(item.primaryColor)
                    if let suffix = item.primarySuffix {
                        Text(suffix)
                            .font(.system(size: 11))
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                }
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: 74, alignment: .trailing)

                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isExpandable ? WorkspaceStyle.subtleInk : .clear)
                    .frame(width: 12)
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
            .background(
                isHovered ? WorkspaceStyle.rowHovered : .clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(Rectangle())
            .onHover { inside in hoveredRowID = inside ? item.id : nil }
            .onTapGesture {
                if isExpandable {
                    withAnimation(.easeOut(duration: 0.14)) {
                        if isExpanded { expandedRows.remove(item.id) }
                        else { expandedRows.insert(item.id) }
                    }
                } else {
                    openEditor(for: item)
                }
            }

            if isExpanded && isExpandable {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(item.breakdown.prefix(8)) { part in
                        HStack(spacing: 10) {
                            Text(part.label)
                                .font(.system(size: 12))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(verbatim: formatCurrency(part.amount))
                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                                .foregroundStyle(WorkspaceStyle.inkPrimary)
                        }
                    }
                }
                .padding(.leading, 46)
                .padding(.trailing, 34)
                .padding(.top, 2)
                .padding(.bottom, 10)
            }
        }
    }

    @ViewBuilder
    private func rowHoverActions(for item: SpendingServiceItem) -> some View {
        switch item.kind {
        case .provider(let provider):
            HStack(spacing: 4) {
                Button {
                    model.refreshProvider(provider, token: nil)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButton(cornerRadius: 6))
                .disabled(model.busy)
                .accessibilityLabel("Refresh \(provider.title)")

                Button {
                    openCatalog(tab: .apis, provider: provider)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButton(cornerRadius: 6))
                .accessibilityLabel("Configure \(provider.title)")
            }
        case .googleCloud, .focusCSV:
            Button {
                openCatalog(tab: .cloudCSV)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(WorkspaceButton(cornerRadius: 6))
            .accessibilityLabel("Configure \(item.title)")
        case .subscription(let sub):
            Button {
                model.removeSubscription(id: sub.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(WorkspaceButton(destructive: true, cornerRadius: 6))
            .accessibilityLabel("Remove \(sub.name)")
        }
    }

    private func openEditor(for item: SpendingServiceItem) {
        switch item.kind {
        case .provider(let provider): openCatalog(tab: .apis, provider: provider)
        case .googleCloud, .focusCSV: openCatalog(tab: .cloudCSV)
        case .subscription: openCatalog(tab: .plans)
        }
    }

    // MARK: - Budget Sheet

    private var budgetSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Monthly budget")
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.ink)

            WorkspaceTextField(placeholder: "250", text: $budgetDraft, symbol: "dollarsign", monospaced: true, height: 34)

            HStack(spacing: 8) {
                if !monthlyBudgetText.isEmpty {
                    Button("Clear", role: .destructive) {
                        monthlyBudgetText = ""
                        editingBudget = false
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.negative)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .buttonStyle(WorkspaceButton(destructive: true, cornerRadius: 7))
                }
                Spacer()
                Button("Cancel") { editingBudget = false }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    monthlyBudgetText = budgetDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    editingBudget = false
                }
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 14)
                .frame(height: 28)
                .buttonStyle(WorkspacePrimaryButton(cornerRadius: 7))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 290)
        .background(WorkspaceStyle.canvas(solid: false))
    }

    // MARK: - Formatting Helpers

    private func formatProviderPrimary(
        provider: OperationsCostProvider,
        snapshot: OperationsProviderCostSnapshot?
    ) -> (value: String, suffix: String?, color: Color, sortAmount: Double, barAmount: Double) {
        guard let snap = snapshot else {
            return ("—", nil, WorkspaceStyle.subtleInk, 0, 0)
        }
        switch snap.kind {
        case .reportedUsageCosts, .currentPeriodUsage:
            let num = NSDecimalNumber(decimal: max(snap.amount, 0)).doubleValue
            if num == 0, let used = snap.quotaUsed, let limit = snap.quotaLimit, limit > 0 {
                let pct = Int(round((Double(used) / Double(limit)) * 100.0))
                return ("\(pct)%", "used", WorkspaceStyle.inkPrimary, 0.01, 0)
            }
            return (formatCurrency(snap.amount, code: snap.currency), nil, WorkspaceStyle.ink, num, num)
        case .creditBalance:
            let rem = snap.remainingBalance ?? snap.amount
            let num = NSDecimalNumber(decimal: max(rem, 0)).doubleValue
            return (formatCurrency(rem, code: snap.currency), "left", WorkspaceStyle.positive, max(num * 0.001, 0.02), 0)
        case .usageQuota:
            if let used = snap.quotaUsed, let limit = snap.quotaLimit, limit > 0 {
                let pct = Int(round((Double(used) / Double(limit)) * 100.0))
                return ("\(pct)%", "quota", pct >= 85 ? WorkspaceStyle.caution : WorkspaceStyle.inkPrimary, 0.01, 0)
            }
            return ("Active", nil, WorkspaceStyle.positive, 0.01, 0)
        case .subscriptionPlan:
            return (snap.planName ?? "Active", nil, WorkspaceStyle.inkPrimary, 0.01, 0)
        }
    }

    private func isGeminiRow(_ row: OperationsBillingRow) -> Bool {
        let fields = [row.service, row.sku].compactMap { $0?.lowercased() }
        return fields.contains { $0.contains("gemini") }
    }
}

// MARK: - Spending Header Actions

struct SpendingHeaderActions: View {
    @ObservedObject var model: OperationsModel

    var body: some View {
        HStack(spacing: 8) {
            if model.busy {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 24, height: 24)
            }
            if !model.activeConfiguredProviders.isEmpty {
                Button {
                    model.refreshAllConfiguredProviders()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButton(restingFill: true))
                .disabled(model.busy)
                .help("Refresh spending")
                .accessibilityLabel("Refresh all spending providers")
            }
            Button {
                model.requestOpenSpendingCatalog()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Add")
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .padding(.horizontal, 11)
                .frame(height: 28)
            }
            .buttonStyle(WorkspaceButton(restingFill: true))
            .help("Add or configure services")
            .accessibilityIdentifier("spending.configure")
        }
    }
}

// MARK: - Clean Modal Sheet (480x440, Zero Prose Noise)

struct SpendingCatalogSheet: View {
    enum Tab: String, CaseIterable, Identifiable {
        case apis = "Services"
        case cloudCSV = "Google"
        case plans = "Plans"
        var id: Self { self }
    }

    @ObservedObject var model: OperationsModel
    @Binding var exportTable: String
    @Binding var excludeGemini: Bool
    @Binding var monthlyBudgetText: String
    let onClose: () -> Void

    @SpendingState private var activeTab: Tab
    @SpendingState private var selectedProvider: OperationsCostProvider?
    @SpendingState private var searchQuery = ""
    @SpendingState private var filterCategory: SpendingProviderCategory?
    @SpendingState private var tokenInput = ""
    @SpendingState private var scopeInput = ""
    @SpendingState private var hoveredProvider: OperationsCostProvider?
    @FocusState private var searchFocused: Bool

    @SpendingState private var customPlanName = ""
    @SpendingState private var customPlanPrice = ""

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(
        model: OperationsModel,
        initialTab: Tab,
        initialProvider: OperationsCostProvider?,
        exportTable: Binding<String>,
        excludeGemini: Binding<Bool>,
        monthlyBudgetText: Binding<String>,
        onClose: @escaping () -> Void
    ) {
        self.model = model
        _exportTable = exportTable
        _excludeGemini = excludeGemini
        _monthlyBudgetText = monthlyBudgetText
        self.onClose = onClose
        _activeTab = SpendingState(initialValue: initialTab)
        _selectedProvider = SpendingState(initialValue: initialProvider)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let provider = selectedProvider, activeTab == .apis {
                providerSetupForm(provider)
            } else {
                // Single clean top bar — tabs + Done, zero competing title
                HStack(spacing: 10) {
                    WorkspaceSegmentedControl(
                        options: Tab.allCases,
                        selection: $activeTab,
                        title: \.rawValue,
                        horizontalPadding: 13,
                        height: 28,
                        trackColor: WorkspaceStyle.surfaceRail,
                        activeColor: WorkspaceStyle.selected
                    )
                    .fixedSize()

                    Spacer()

                    Button(action: onClose) {
                        Text("Done")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 8))
                    .keyboardShortcut(.cancelAction)
                }

                switch activeTab {
                case .apis:
                    providerCatalogList
                case .cloudCSV:
                    googleAndCSVTab
                case .plans:
                    fixedPlansTab
                }
            }
        }
        .padding(18)
        .frame(width: 480, height: 440)
        .background(WorkspaceStyle.canvas(solid: reduceTransparency))
        .onAppear {
            if let provider = selectedProvider {
                loadDraft(for: provider)
            }
            if activeTab == .cloudCSV {
                model.refreshCloudAccountStatus()
            }
        }
        .onChange(of: activeTab) { next in
            if next == .cloudCSV {
                model.refreshCloudAccountStatus()
            }
        }
        .onChange(of: selectedProvider) { next in
            if let next { loadDraft(for: next) }
        }
    }

    private func loadDraft(for provider: OperationsCostProvider) {
        tokenInput = ""
        scopeInput = model.spendingConfig.scopeID(for: provider) ?? ""
    }

    // MARK: Tab 1 — Services (Single-Line Clean Catalog)

    private var providerCatalogList: some View {
        let filtered = OperationsCostProvider.allCases.filter { provider in
            if let filterCategory, provider.category != filterCategory { return false }
            let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if q.isEmpty { return true }
            return provider.title.localizedCaseInsensitiveContains(q)
                || provider.category.rawValue.localizedCaseInsensitiveContains(q)
        }

        return VStack(alignment: .leading, spacing: 10) {
            WorkspaceFilterField(
                query: $searchQuery,
                focus: $searchFocused,
                prompt: "Search services…",
                label: "Search services",
                identifier: "spending.search",
                height: 32
            )

            if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack(spacing: 6) {
                    categoryFilterChip(title: "All", active: filterCategory == nil) { filterCategory = nil }
                    ForEach(SpendingProviderCategory.allCases) { cat in
                        categoryFilterChip(title: cat.shortLabel, active: filterCategory == cat) {
                            filterCategory = filterCategory == cat ? nil : cat
                        }
                    }
                }
            }

            ScrollView {
                VStack(spacing: 2) {
                    ForEach(filtered) { provider in
                        let connected = OperationsProviderCosts.configured(provider) || model.providerReports[provider] != nil
                        let hovered = hoveredProvider == provider
                        Button {
                            selectedProvider = provider
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: provider.symbolName)
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(provider.category.accentColor)
                                    .frame(width: 22)

                                Text(provider.title)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(WorkspaceStyle.ink)

                                Spacer()

                                if connected {
                                    Circle()
                                        .fill(WorkspaceStyle.positive)
                                        .frame(width: 6, height: 6)
                                }

                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(WorkspaceStyle.subtleInk)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 36)
                            .background(
                                hovered ? WorkspaceStyle.rowHovered : .clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in hoveredProvider = inside ? provider : nil }
                    }
                }
            }
        }
    }

    private func categoryFilterChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? WorkspaceStyle.ink : WorkspaceStyle.mutedInk)
                .padding(.horizontal, 10)
                .frame(height: 24)
        }
        .buttonStyle(WorkspaceButton(selected: active, restingFill: !active, cornerRadius: 7))
    }

    // MARK: Drilled Provider Setup (1–2 Inputs, Zero Prose, Zero Nested Card)

    private func providerSetupForm(_ provider: OperationsCostProvider) -> some View {
        let hasSaved = OperationsProviderCosts.configured(provider)
        let needsToken = !hasSaved && tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let needsScope = provider.scopeRequired && scopeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button {
                    selectedProvider = nil
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Services")
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                }
                .buttonStyle(WorkspaceButton(cornerRadius: 7))

                Spacer()

                Link(destination: provider.tokenPortalURL) {
                    HStack(spacing: 4) {
                        Text("Get key")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(WorkspaceStyle.control, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            }

            HStack(spacing: 10) {
                Image(systemName: provider.symbolName)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(provider.category.accentColor)
                Text(provider.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)
                if hasSaved {
                    Circle()
                        .fill(WorkspaceStyle.positive)
                        .frame(width: 7, height: 7)
                }
            }
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(hasSaved ? "API key" : "API key")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    WorkspaceSecureField(
                        placeholder: hasSaved ? "Saved in Keychain" : shortKeyHint(for: provider),
                        text: $tokenInput,
                        height: 34
                    )
                }

                if let scopeLabel = provider.scopeFieldLabel {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(scopeLabel)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                        WorkspaceTextField(
                            placeholder: provider.scopeRequired ? "Required" : "Optional",
                            text: $scopeInput,
                            monospaced: true,
                            height: 34
                        )
                    }
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: 10) {
                if hasSaved || model.spendingConfig.isEnabled(provider) {
                    Button {
                        model.disconnectProvider(provider)
                        selectedProvider = nil
                    } label: {
                        Text("Disconnect")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.negative)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                    }
                    .buttonStyle(WorkspaceButton(destructive: true, cornerRadius: 8))
                } else {
                    HStack(spacing: 5) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10))
                        Text("macOS Keychain")
                            .font(.system(size: 11.5))
                    }
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                }

                Spacer()

                Button {
                    let cleanToken = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanScope = scopeInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    model.connectProvider(
                        provider,
                        token: cleanToken.isEmpty ? nil : cleanToken,
                        saveToKeychain: true,
                        scopeID: cleanScope.isEmpty ? nil : cleanScope,
                        monthlyBudget: model.spendingConfig.budget(for: provider)
                    )
                    onClose()
                } label: {
                    Text(hasSaved ? "Save" : "Connect")
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 16)
                        .frame(height: 30)
                }
                .buttonStyle(WorkspacePrimaryButton(cornerRadius: 8))
                .disabled(needsToken || needsScope)
            }
        }
    }

    private func shortKeyHint(for provider: OperationsCostProvider) -> String {
        switch provider {
        case .openAI, .anthropic: "Admin API key"
        case .stripe: "Restricted key"
        case .github: "Personal access token"
        default: "Paste API key"
        }
    }

    // MARK: Tab 2 — Google Cloud & CSV (1 Surface, Zero Prose)

    private var googleAndCSVTab: some View {
        let unselectedTables = model.discoveredBillingTables.filter { $0 != exportTable }

        return VStack(alignment: .leading, spacing: 18) {
            // Account strip (single clean container)
            HStack(spacing: 10) {
                Image(systemName: "cloud.fill")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(SpendingProviderCategory.cloudHosting.accentColor)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Google Cloud")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)
                    if let account = model.cloudAccount {
                        Text(verbatim: account.account)
                            .font(.system(size: 11.5))
                            .foregroundStyle(WorkspaceStyle.positive)
                            .lineLimit(1)
                    } else if !model.cloudSDKInstalled {
                        Text("gcloud CLI not installed")
                            .font(.system(size: 11.5))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                    } else {
                        Text("Not signed in")
                            .font(.system(size: 11.5))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                    }
                }

                Spacer(minLength: 8)

                if model.cloudSDKInstalled {
                    if model.cloudAccount == nil {
                        Button {
                            model.signInToGoogleCloud()
                        } label: {
                            HStack(spacing: 5) {
                                if model.signingInCloud { ProgressView().controlSize(.mini) }
                                Text("Sign in")
                            }
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 13)
                            .frame(height: 28)
                        }
                        .buttonStyle(WorkspacePrimaryButton(cornerRadius: 8))
                        .disabled(model.signingInCloud)
                    } else {
                        Button {
                            model.signInToGoogleCloud()
                        } label: {
                            HStack(spacing: 5) {
                                if model.signingInCloud { ProgressView().controlSize(.mini) }
                                Text("Switch")
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .padding(.horizontal, 11)
                            .frame(height: 28)
                        }
                        .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 8))
                        .disabled(model.signingInCloud)
                    }
                } else {
                    Link(destination: URL(string: "https://cloud.google.com/sdk/docs/install")!) {
                        HStack(spacing: 4) {
                            Text("Install")
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .background(WorkspaceStyle.control, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
            .padding(14)
            .background(
                WorkspaceStyle.surfaceL2,
                in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
            )

            if let issue = model.issue, !issue.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceStyle.caution)
                    Text(issue)
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceStyle.caution)
                        .lineLimit(2)
                }
            }

            // BigQuery export (flat on canvas)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("BigQuery export")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    Spacer()
                    if model.cloudAccount != nil {
                        Button {
                            model.discoverGoogleBillingTables()
                        } label: {
                            HStack(spacing: 4) {
                                if model.discoveringBillingTables {
                                    ProgressView().controlSize(.mini)
                                }
                                Text(model.discoveringBillingTables ? "Scanning…" : "Auto-find")
                            }
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                        }
                        .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 6))
                        .disabled(model.discoveringBillingTables)
                    }
                }

                HStack(spacing: 8) {
                    WorkspaceTextField(
                        placeholder: "project.dataset.table",
                        text: $exportTable,
                        monospaced: true,
                        height: 32,
                        identifier: "operations.export-table"
                    )
                    Button {
                        model.refreshExport(exportTable.trimmingCharacters(in: .whitespacesAndNewlines))
                        onClose()
                    } label: {
                        Text("Sync")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                    }
                    .buttonStyle(WorkspacePrimaryButton(cornerRadius: 8))
                    .disabled(exportTable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                }

                if !unselectedTables.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(unselectedTables.prefix(3), id: \.self) { table in
                            Button {
                                exportTable = table
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "tablecells")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(WorkspaceStyle.mutedInk)
                                    Text(verbatim: table)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                }
                                .padding(.horizontal, 8)
                                .frame(height: 26)
                                .background(
                                    WorkspaceStyle.surfaceWell,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else if model.didSearchBillingTables && model.discoveredBillingTables.isEmpty && !model.discoveringBillingTables {
                    Text("No billing tables found")
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                }
            }

            // CSV import row (flat on canvas)
            VStack(alignment: .leading, spacing: 8) {
                Text("CSV import")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.mutedInk)

                HStack(spacing: 8) {
                    Button {
                        pickCSV { url in
                            model.importReport(url)
                            onClose()
                        }
                    } label: {
                        Text("Google Billing…")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 8))

                    Button {
                        pickCSV { url in
                            model.importFocusReport(url)
                            onClose()
                        }
                    } label: {
                        Text("FOCUS CSV…")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 8))

                    Spacer()

                    Link(destination: URL(string: "https://console.cloud.google.com/billing")!) {
                        HStack(spacing: 3) {
                            Text("Console")
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    }
                }
            }

            Spacer(minLength: 0)

            WorkspaceSeparator()

            HStack {
                Text("Exclude Gemini")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Spacer()
                Toggle("", isOn: $excludeGemini)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        }
    }

    // MARK: Tab 3 — Fixed Plans (Zero Prose, Clean 2-Column Presets + 1 Custom Row)

    private var fixedPlansTab: some View {
        let cols = [
            GridItem(.flexible(), spacing: 8),
            GridItem(.flexible(), spacing: 8),
        ]

        return VStack(alignment: .leading, spacing: 14) {
            ScrollView {
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(SpendingSubscription.presets) { preset in
                        let existing = model.spendingConfig.subscriptions.first {
                            $0.name.caseInsensitiveCompare(preset.name) == .orderedSame
                        }
                        let added = existing != nil
                        Button {
                            if let existing {
                                model.removeSubscription(id: existing.id)
                            } else {
                                model.addSubscription(preset)
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: added ? "checkmark.circle.fill" : preset.category.symbolName)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(added ? WorkspaceStyle.positive : preset.category.accentColor)
                                    .frame(width: 16)
                                Text(preset.name)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(WorkspaceStyle.ink)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(verbatim: formatWholeOrCents(preset.monthlyAmount, code: preset.currency))
                                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                                    .foregroundStyle(added ? WorkspaceStyle.positive : WorkspaceStyle.mutedInk)
                            }
                            .padding(.horizontal, 11)
                            .frame(height: 36)
                            .background(
                                added ? WorkspaceStyle.positive.opacity(0.10) : WorkspaceStyle.surfaceL2,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            WorkspaceSeparator()

            HStack(spacing: 8) {
                WorkspaceTextField(placeholder: "Custom plan", text: $customPlanName, height: 32)
                WorkspaceTextField(placeholder: "20", text: $customPlanPrice, symbol: "dollarsign", monospaced: true, height: 32)
                    .frame(width: 84)
                Button {
                    let cleanName = customPlanName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let price = Decimal(
                        string: customPlanPrice.trimmingCharacters(in: .whitespacesAndNewlines),
                        locale: Locale(identifier: "en_US_POSIX")
                    ) ?? Decimal(
                        string: customPlanPrice.trimmingCharacters(in: .whitespacesAndNewlines),
                        locale: .current
                    )
                    guard !cleanName.isEmpty, let price, price > 0 else { return }
                    model.addSubscription(SpendingSubscription(
                        name: cleanName,
                        category: .devTools,
                        monthlyAmount: price,
                        currency: "USD"
                    ))
                    customPlanName = ""
                    customPlanPrice = ""
                } label: {
                    Text("Add")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                }
                .buttonStyle(WorkspacePrimaryButton(cornerRadius: 8))
                .disabled(
                    customPlanName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || customPlanPrice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
    }

    private func pickCSV(_ handle: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.commaSeparatedText]
        if panel.runModal() == .OK, let url = panel.url {
            handle(url)
        }
    }
}

// MARK: - Compact Currency Formatters

private func formatCurrency(_ amount: Decimal, code: String = "USD") -> String {
    let f = NumberFormatter()
    f.numberStyle = .currency
    f.currencyCode = code
    if code.uppercased() == "USD" { f.currencySymbol = "$" }
    f.maximumFractionDigits = 2
    f.minimumFractionDigits = 2
    return f.string(from: NSDecimalNumber(decimal: amount)) ?? "$\(amount)"
}

private func formatWholeOrCents(_ amount: Decimal, code: String = "USD") -> String {
    let num = NSDecimalNumber(decimal: amount).doubleValue
    let isWhole = abs(num.rounded() - num) < 0.005
    let f = NumberFormatter()
    f.numberStyle = .currency
    f.currencyCode = code
    if code.uppercased() == "USD" { f.currencySymbol = "$" }
    f.maximumFractionDigits = isWhole ? 0 : 2
    f.minimumFractionDigits = isWhole ? 0 : 2
    return f.string(from: NSDecimalNumber(decimal: amount)) ?? "$\(amount)"
}

private func formatCompactTotal(_ amount: Decimal) -> String {
    let num = NSDecimalNumber(decimal: amount).doubleValue
    if num >= 1000 {
        return String(format: "$%.0f", num)
    }
    return formatWholeOrCents(amount)
}

private func shortDateString(_ date: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "MMM d"
    return f.string(from: date)
}
