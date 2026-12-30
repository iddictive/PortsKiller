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
}

// MARK: - Main Spending Dashboard View

struct SpendingView: View {
    private enum ChartMode: String, CaseIterable, Identifiable {
        case services = "By Service"
        case daily = "Daily"
        var id: Self { self }
    }

    @ObservedObject var model: OperationsModel
    @AppStorage("operations.billingExportTable") private var exportTable = ""
    @AppStorage("operations.excludeGemini") private var excludeGemini = false
    @AppStorage("operations.monthlyBudget") private var monthlyBudgetText = ""

    @SpendingState private var showingCatalog = false
    @SpendingState private var catalogInitialTab: SpendingCatalogSheet.Tab = .apis
    @SpendingState private var editingProvider: OperationsCostProvider?
    @SpendingState private var selectedCategory: SpendingProviderCategory?
    @SpendingState private var chartMode: ChartMode = .services
    @SpendingState private var hoveredDayIndex: Int?
    @SpendingState private var hoveredServiceLabel: String?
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

    private var topServices: [(label: String, category: SpendingProviderCategory, amount: Decimal, share: Double)] {
        SpendingAggregator.topServiceBreakdown(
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
        let configured = OperationsCostProvider.allCases.filter {
            model.spendingConfig.isEnabled($0)
                || OperationsProviderCosts.configured($0)
                || model.providerReports[$0] != nil
        }
        return configured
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
        guard !trimmed.isEmpty, let value = Decimal(string: trimmed, locale: Locale(identifier: "en_US_POSIX")) ?? Decimal(string: trimmed, locale: .current), value > 0 else {
            return nil
        }
        return value
    }

    private var totalSourcesCount: Int {
        activeProviders.count
            + (model.billing != nil ? 1 : 0)
            + (model.focusBilling != nil ? 1 : 0)
            + enabledSubscriptions.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let issue = model.issue {
                issueBanner(issue)
            }

            if !hasAnySource {
                onboardingView
            } else {
                heroStrip
                if !categoryShares.isEmpty || !topServices.isEmpty || !dailyBuckets.isEmpty {
                    chartsRow
                }
                connectedStackSection
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("workspace.spending")
        .onAppear {
            model.loadSaved()
            if !dailyBuckets.isEmpty && chartMode == .services && topServices.count <= 2 {
                chartMode = .daily
            }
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

    func openCatalog(tab: SpendingCatalogSheet.Tab = .apis, provider: OperationsCostProvider? = nil) {
        catalogInitialTab = tab
        editingProvider = provider
        showingCatalog = true
    }

    // MARK: - Hero Strip

    private var heroStrip: some View {
        let sum = summary
        let apiCloudUSD = sum.liveAPIsUSD + sum.googleCloudNetUSD + sum.focusCSVUSD
        let burnSubtitle: String = {
            if sum.subscriptionsUSD > 0 && apiCloudUSD > 0 {
                return "\(compactUSD(apiCloudUSD)) usage · \(compactUSD(sum.subscriptionsUSD)) plans"
            }
            if sum.subscriptionsUSD > 0 {
                return "\(enabledSubscriptions.count) active \(enabledSubscriptions.count == 1 ? "plan" : "plans")"
            }
            return "\(totalSourcesCount) connected \(totalSourcesCount == 1 ? "source" : "sources")"
        }()

        return HStack(spacing: 16) {
            heroMetric(
                label: "Monthly burn",
                value: usd(sum.totalMonthlyUSD),
                detail: burnSubtitle,
                valueSize: 24,
                tone: WorkspaceStyle.ink
            )

            verticalDivider

            heroMetric(
                label: "Daily pace",
                value: "\(usd(sum.dailyBurnRateUSD))/d",
                detail: "Est. \(usd(sum.projectedEndOfMonthUSD)) EOM",
                valueSize: 20,
                tone: WorkspaceStyle.inkPrimary
            )

            verticalDivider

            budgetHeroColumn(totalUSD: sum.totalMonthlyUSD)

            if sum.remainingPrepaidUSD > 0 || !sum.nonUSDPrepaidByCurrency.isEmpty {
                verticalDivider
                let creditDetail = sum.nonUSDPrepaidByCurrency
                    .sorted(by: { $0.key < $1.key })
                    .map { "\(money($0.value, currency: $0.key))" }
                    .joined(separator: " · ")
                heroMetric(
                    label: "Prepaid credits",
                    value: usd(sum.remainingPrepaidUSD),
                    detail: creditDetail.isEmpty ? "Remaining balance" : creditDetail,
                    valueSize: 20,
                    tone: WorkspaceStyle.positive
                )
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
        )
    }

    private func heroMetric(
        label: String,
        value: String,
        detail: String,
        valueSize: CGFloat,
        tone: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .lineLimit(1)
            Text(verbatim: value)
                .font(.system(size: valueSize, weight: .semibold).monospacedDigit())
                .tracking(-0.35)
                .foregroundStyle(tone)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(verbatim: detail)
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(WorkspaceStyle.subtleInk)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func budgetHeroColumn(totalUSD: Decimal) -> some View {
        Button {
            budgetDraft = monthlyBudgetText
            editingBudget = true
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    Text("Budget")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    Spacer(minLength: 2)
                    if let limit = monthlyBudgetAmount {
                        let ratio = doubleValue(totalUSD) / max(0.01, doubleValue(limit))
                        Text(verbatim: "\(Int((ratio * 100).rounded()))%")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(ratio > 1 ? WorkspaceStyle.negative : (ratio >= 0.8 ? WorkspaceStyle.caution : WorkspaceStyle.mutedInk))
                    }
                }

                if let limit = monthlyBudgetAmount {
                    let over = totalUSD > limit
                    let delta = abs(totalUSD - limit)
                    let ratio = min(max(doubleValue(totalUSD) / max(0.01, doubleValue(limit)), 0), 1)
                    Text(verbatim: "\(usd(delta)) \(over ? "over" : "left")")
                        .font(.system(size: 18, weight: .semibold).monospacedDigit())
                        .foregroundStyle(over ? WorkspaceStyle.negative : WorkspaceStyle.positive)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule(style: .continuous)
                                .fill(WorkspaceStyle.track)
                            Capsule(style: .continuous)
                                .fill(over ? WorkspaceStyle.negative : (ratio >= 0.8 ? WorkspaceStyle.caution : WorkspaceStyle.positive))
                                .frame(width: max(4, proxy.size.width * ratio))
                        }
                    }
                    .frame(height: 4)
                    .padding(.top, 2)
                } else {
                    Text("Set limit")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    Text("Track monthly target")
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Edit monthly USD budget")
        .accessibilityIdentifier("operations.budget")
    }

    // MARK: - Infographics & Charts Row

    private var chartsRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 14) {
                categoryDonutPanel
                    .frame(minWidth: 260, maxWidth: .infinity)
                trendAndServicesPanel
                    .frame(minWidth: 300, maxWidth: .infinity)
            }
            VStack(alignment: .leading, spacing: 14) {
                categoryDonutPanel
                trendAndServicesPanel
            }
        }
    }

    private var categoryDonutPanel: some View {
        let slices = categoryShares
        let total = summary.totalMonthlyUSD

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("By category")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)
                Spacer()
                if selectedCategory != nil {
                    Button("All") { selectedCategory = nil }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.accentBlue)
                }
            }

            if slices.isEmpty {
                Text("Add a USD source or plan to visualize category share.")
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .frame(maxWidth: .infinity, minHeight: 132, alignment: .center)
            } else {
                HStack(spacing: 18) {
                    donutRing(slices: slices, total: total)
                        .frame(width: 124, height: 124)

                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(slices, id: \.category) { slice in
                            let active = selectedCategory == slice.category
                            Button {
                                selectedCategory = active ? nil : slice.category
                            } label: {
                                HStack(spacing: 7) {
                                    Circle()
                                        .fill(slice.category.accentColor)
                                        .frame(width: 7, height: 7)
                                    Text(slice.category.rawValue)
                                        .font(.system(size: 12, weight: active ? .semibold : .medium))
                                        .foregroundStyle(active ? WorkspaceStyle.ink : WorkspaceStyle.inkPrimary)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text(verbatim: "\(Int((slice.share * 100).rounded()))%")
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(WorkspaceStyle.subtleInk)
                                    Text(verbatim: usd(slice.amount))
                                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(WorkspaceStyle.ink)
                                        .frame(minWidth: 56, alignment: .trailing)
                                }
                                .padding(.vertical, 3)
                                .padding(.horizontal, 6)
                                .background(
                                    active ? WorkspaceStyle.selected : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 184, alignment: .topLeading)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
        )
    }

    private func donutRing(
        slices: [(category: SpendingProviderCategory, amount: Decimal, share: Double)],
        total: Decimal
    ) -> some View {
        let segments = computeDonutSegments(slices)
        let centerLabel: String = {
            if let sel = selectedCategory, let hit = slices.first(where: { $0.category == sel }) {
                return usd(hit.amount)
            }
            return usd(total)
        }()
        let centerSub = selectedCategory?.rawValue ?? "Total"

        return ZStack {
            Circle()
                .stroke(WorkspaceStyle.track, lineWidth: 15)

            ForEach(segments) { seg in
                let dimmed = selectedCategory != nil && selectedCategory != seg.category
                Circle()
                    .trim(from: seg.start, to: seg.end)
                    .stroke(
                        seg.category.accentColor.opacity(dimmed ? 0.25 : 0.92),
                        style: StrokeStyle(lineWidth: selectedCategory == seg.category ? 17 : 15, lineCap: .butt)
                    )
                    .rotationEffect(.degrees(-90))
            }

            VStack(spacing: 2) {
                Text(verbatim: centerLabel)
                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(centerSub)
                    .font(.system(size: 10))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                    .lineLimit(1)
            }
            .padding(.horizontal, 16)
        }
    }

    private struct DonutSegment: Identifiable {
        let id: String
        let category: SpendingProviderCategory
        let start: CGFloat
        let end: CGFloat
    }

    private func computeDonutSegments(
        _ slices: [(category: SpendingProviderCategory, amount: Decimal, share: Double)]
    ) -> [DonutSegment] {
        var cursor: CGFloat = 0
        let gap: CGFloat = slices.count > 1 ? 0.008 : 0
        var out: [DonutSegment] = []
        for slice in slices {
            let span = max(0.015, CGFloat(slice.share))
            let start = cursor + gap / 2
            let end = min(1.0, cursor + span - gap / 2)
            if end > start {
                out.append(DonutSegment(id: slice.category.id, category: slice.category, start: start, end: end))
            }
            cursor += span
        }
        return out
    }

    private var trendAndServicesPanel: some View {
        let buckets = dailyBuckets
        let services = topServices
        let showToggle = !buckets.isEmpty

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(chartMode == .daily && showToggle ? "Daily spend" : "Top services")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)

                if chartMode == .daily, let idx = hoveredDayIndex, buckets.indices.contains(idx) {
                    let b = buckets[idx]
                    Text(verbatim: "\(shortDate(b.date)) · \(usd(b.amount))")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.accentBlue)
                }

                Spacer(minLength: 4)

                if showToggle {
                    WorkspaceSegmentedControl(
                        options: ChartMode.allCases,
                        selection: $chartMode,
                        title: \.rawValue,
                        horizontalPadding: 9,
                        height: 22,
                        trackColor: WorkspaceStyle.surfaceRail,
                        activeColor: WorkspaceStyle.selected
                    )
                    .fixedSize()
                }
            }

            if chartMode == .daily && showToggle {
                dailyBarChart(buckets)
            } else if services.isEmpty {
                Text("Refresh a provider or import a billing CSV to inspect top services.")
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .frame(maxWidth: .infinity, minHeight: 132, alignment: .center)
            } else {
                topServicesChart(services)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 184, alignment: .topLeading)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
        )
    }

    private func dailyBarChart(_ buckets: [SpendingDailyBucket]) -> some View {
        let slice = Array(buckets.suffix(21))
        let maxVal = slice.map { max(0, doubleValue($0.amount)) }.max() ?? 1

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(Array(slice.enumerated()), id: \.element.id) { index, bucket in
                    let val = max(0, doubleValue(bucket.amount))
                    let ratio = maxVal > 0 ? max(0.04, val / maxVal) : 0.04
                    let isHovered = hoveredDayIndex == index
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(isHovered ? WorkspaceStyle.accentBlue : WorkspaceStyle.accentBlue.opacity(0.62))
                            .frame(height: max(4, 104 * ratio))
                    }
                    .frame(maxWidth: .infinity, maxHeight: 108)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        hoveredDayIndex = hovering ? index : (hoveredDayIndex == index ? nil : hoveredDayIndex)
                    }
                    .help("\(shortDate(bucket.date)): \(usd(bucket.amount))")
                }
            }
            .frame(height: 108)

            HStack {
                if let first = slice.first {
                    Text(verbatim: shortDate(first.date))
                }
                Spacer()
                Text(verbatim: "Peak \(usd(Decimal(maxVal)))")
                Spacer()
                if let last = slice.last {
                    Text(verbatim: shortDate(last.date))
                }
            }
            .font(.system(size: 10.5).monospacedDigit())
            .foregroundStyle(WorkspaceStyle.subtleInk)
        }
    }

    private func topServicesChart(_ services: [(label: String, category: SpendingProviderCategory, amount: Decimal, share: Double)]) -> some View {
        let visible = services.filter { selectedCategory == nil || $0.category == selectedCategory }.prefix(6)
        let maxVal = visible.map { max(0, doubleValue($0.amount)) }.max() ?? 1

        return VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(visible), id: \.label) { item in
                let ratio = maxVal > 0 ? min(max(doubleValue(item.amount) / maxVal, 0.03), 1) : 0.03
                let hovered = hoveredServiceLabel == item.label
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(verbatim: item.label)
                            .font(.system(size: 12, weight: hovered ? .semibold : .medium))
                            .foregroundStyle(hovered ? WorkspaceStyle.ink : WorkspaceStyle.inkPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 6)
                        Text(verbatim: "\(Int((item.share * 100).rounded()))%")
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                        Text(verbatim: usd(item.amount))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.ink)
                            .frame(minWidth: 58, alignment: .trailing)
                    }
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule(style: .continuous)
                                .fill(WorkspaceStyle.track)
                            Capsule(style: .continuous)
                                .fill(item.category.accentColor.opacity(hovered ? 0.95 : 0.72))
                                .frame(width: max(5, proxy.size.width * ratio))
                        }
                    }
                    .frame(height: 4)
                }
                .onHover { hoveredServiceLabel = $0 ? item.label : (hoveredServiceLabel == item.label ? nil : hoveredServiceLabel) }
            }
        }
    }

    // MARK: - Connected Stack List (Zero Empty Cards, Max 1 Depth)

    private var connectedStackSection: some View {
        let filteredProviders = activeProviders.filter { selectedCategory == nil || $0.category == selectedCategory }
        let filteredPlans = model.spendingConfig.subscriptions.filter { selectedCategory == nil || $0.category == selectedCategory }
        let showCloud = model.billing != nil && (selectedCategory == nil || selectedCategory == .cloudHosting || selectedCategory == .aiModels)
        let showFocus = model.focusBilling != nil && (selectedCategory == nil || selectedCategory == .cloudHosting)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("Connected stack")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.mutedInk)

                Spacer(minLength: 8)

                if let billing = model.billing, billing.rows.contains(where: { $0.service != nil || $0.sku != nil }) {
                    HStack(spacing: 6) {
                        Toggle("", isOn: $excludeGemini)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .accessibilityLabel("Exclude identified Gemini charges")
                        Text("Exclude Gemini")
                            .font(.system(size: 11.5))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                    }
                    .help("Exclude rows named Gemini from Google Cloud totals")
                }

                Button {
                    openCatalog(tab: .apis)
                } label: {
                    Label("Add service", systemImage: "plus")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                }
                .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
            }

            VStack(spacing: 0) {
                if showCloud, let snapshot = model.billing {
                    googleCloudRow(snapshot)
                    WorkspaceSeparator().padding(.leading, 44)
                }

                if showFocus, let focus = model.focusBilling {
                    focusCSVRow(focus)
                    if !filteredProviders.isEmpty || !filteredPlans.isEmpty {
                        WorkspaceSeparator().padding(.leading, 44)
                    }
                }

                ForEach(Array(filteredProviders.enumerated()), id: \.element.id) { index, provider in
                    liveProviderRow(provider)
                    if index + 1 < filteredProviders.count || !filteredPlans.isEmpty {
                        WorkspaceSeparator().padding(.leading, 44)
                    }
                }

                ForEach(Array(filteredPlans.enumerated()), id: \.element.id) { index, plan in
                    subscriptionRow(plan)
                    if index + 1 < filteredPlans.count {
                        WorkspaceSeparator().padding(.leading, 44)
                    }
                }
            }
        }
    }

    private func liveProviderRow(_ provider: OperationsCostProvider) -> some View {
        let report = model.providerReports[provider]
        let errorText = model.providerErrors[provider]
        let budget = model.spendingConfig.budget(for: provider)
        let rowID = "provider:\(provider.rawValue)"
        let expanded = expandedRows.contains(rowID)
        let hasBreakdown = (report?.breakdown.isEmpty == false)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: provider.symbolName)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(provider.category.accentColor)
                    .frame(width: 26, height: 26)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(provider.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.ink)
                        Text(provider.dataModeLabel)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                        if let plan = report?.planName, !plan.isEmpty {
                            Text(verbatim: plan)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(provider.category.accentColor)
                        }
                    }

                    if let errorText {
                        Text(verbatim: errorText)
                            .font(.system(size: 11.5))
                            .foregroundStyle(WorkspaceStyle.caution)
                            .lineLimit(1)
                    } else if let report {
                        HStack(spacing: 8) {
                            Text(verbatim: providerSubtitle(provider: provider, report: report))
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                                .lineLimit(1)
                            if let limit = budget, provider.supportsUSDTotal, report.currency == "USD" {
                                let over = report.amount > limit
                                Text(verbatim: "Limit \(usd(limit))")
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(over ? WorkspaceStyle.negative : WorkspaceStyle.subtleInk)
                            }
                        }
                    } else {
                        Text("Ready to sync · Key saved")
                            .font(.system(size: 11.5))
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    if hasBreakdown { toggleExpand(rowID) }
                }

                providerMetricTrailing(provider: provider, report: report, budget: budget)

                HStack(spacing: 2) {
                    Button {
                        model.refreshProvider(provider)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceButton(cornerRadius: 7))
                    .disabled(model.busy)
                    .help("Refresh \(provider.title)")

                    Button {
                        openCatalog(tab: .apis, provider: provider)
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceButton(cornerRadius: 7))
                    .help("Configure \(provider.title)")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .frame(minHeight: 52)

            if expanded, let items = report?.breakdown, !items.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(items.prefix(8)) { item in
                        HStack(spacing: 8) {
                            Rectangle()
                                .fill(WorkspaceStyle.hairline)
                                .frame(width: 1, height: 14)
                                .padding(.leading, 18)
                            Text(verbatim: item.label)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(WorkspaceStyle.inkPrimary)
                                .lineLimit(1)
                            if let detail = item.detail {
                                Text(verbatim: detail)
                                    .font(.system(size: 11))
                                    .foregroundStyle(WorkspaceStyle.subtleInk)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if item.amount != 0 {
                                Text(verbatim: money(item.amount, currency: report?.currency))
                                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                    .foregroundStyle(WorkspaceStyle.ink)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
        .contextMenu {
            Button("Refresh \(provider.title)") { model.refreshProvider(provider) }
            Button("Configure…") { openCatalog(tab: .apis, provider: provider) }
            Link("Open Billing Portal", destination: provider.tokenPortalURL)
            Divider()
            Button("Disconnect \(provider.title)", role: .destructive) {
                model.disconnectProvider(provider)
            }
        }
    }

    @ViewBuilder
    private func providerMetricTrailing(
        provider: OperationsCostProvider,
        report: OperationsProviderCostSnapshot?,
        budget: Decimal?
    ) -> some View {
        if let report {
            if report.kind == .creditBalance, let rem = report.remainingBalance {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(verbatim: money(rem, currency: report.currency))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.positive)
                    if report.amount > 0 {
                        Text(verbatim: "\(money(report.amount, currency: report.currency)) spent")
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    } else {
                        Text("remaining")
                            .font(.system(size: 10.5))
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                }
                .frame(minWidth: 82, alignment: .trailing)
            } else if let used = report.quotaUsed, let limit = report.quotaLimit, limit > 0 {
                let ratio = min(max(Double(used) / Double(limit), 0), 1)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(verbatim: "\(compactCount(used)) / \(compactCount(limit)) \(report.quotaUnit ?? "")")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(ratio >= 0.9 ? WorkspaceStyle.negative : WorkspaceStyle.inkPrimary)
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(WorkspaceStyle.track)
                            Capsule()
                                .fill(ratio >= 0.9 ? WorkspaceStyle.negative : provider.category.accentColor)
                                .frame(width: max(3, proxy.size.width * ratio))
                        }
                    }
                    .frame(width: 84, height: 3.5)
                }
                .frame(minWidth: 94, alignment: .trailing)
            } else if report.kind == .subscriptionPlan {
                Text(verbatim: report.planName ?? "Active")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .frame(minWidth: 72, alignment: .trailing)
            } else {
                let over = budget.map { report.amount > $0 } ?? false
                VStack(alignment: .trailing, spacing: 1) {
                    Text(verbatim: money(report.amount, currency: report.currency))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(over ? WorkspaceStyle.negative : WorkspaceStyle.ink)
                    if let rem = report.remainingBalance {
                        Text(verbatim: "\(money(rem, currency: report.currency)) left")
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.positive)
                    } else if let proj = report.projectedAmount, proj > 0 {
                        Text(verbatim: "~\(money(proj, currency: report.currency)) est")
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                }
                .frame(minWidth: 82, alignment: .trailing)
            }
        } else {
            Text("—")
                .font(.system(size: 12.5))
                .foregroundStyle(WorkspaceStyle.subtleInk)
                .frame(minWidth: 64, alignment: .trailing)
        }
    }

    private func googleCloudRow(_ snapshot: OperationsBillingSnapshot) -> some View {
        let rows = excludeGemini ? snapshot.rows.filter { !isGemini($0) } : snapshot.rows
        let gross = rows.reduce(Decimal.zero) { $0 + $1.usageCost }
        let net = rows.reduce(Decimal.zero) { $0 + $1.net }
        let savings = net - gross
        var totals: [String: Decimal] = [:]
        for row in rows {
            let label = row.service ?? row.project ?? row.sku ?? "Unclassified"
            totals[label, default: .zero] += row.usageCost
        }
        let breakdown: [(label: String, gross: Decimal)] = totals
            .map { (label: $0.key, gross: $0.value) }
            .sorted { $0.gross == $1.gross ? $0.label < $1.label : $0.gross > $1.gross }
        let rowID = "gcp:billing"
        let expanded = expandedRows.contains(rowID)
        let sourceLabel = model.lastRefreshWasExport ? "BigQuery" : "CSV"

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "cloud")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(SpendingProviderCategory.cloudHosting.accentColor)
                    .frame(width: 26, height: 26)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Google Cloud")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.ink)
                        Text(sourceLabel)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                        if breakdown.contains(where: { $0.label.localizedCaseInsensitiveContains("cloud run") }) {
                            Text("Cloud Run")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(WorkspaceStyle.portAccent)
                        }
                    }

                    Text(verbatim: "\(breakdown.count) services · gross \(money(gross, currency: snapshot.currency))" + (savings != 0 ? " · credits \(money(savings, currency: snapshot.currency))" : ""))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { toggleExpand(rowID) }

                VStack(alignment: .trailing, spacing: 1) {
                    Text(verbatim: money(net, currency: snapshot.currency))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.ink)
                    Text("after credits")
                        .font(.system(size: 10.5))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                }
                .frame(minWidth: 82, alignment: .trailing)

                HStack(spacing: 2) {
                    if !exportTable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            model.refreshExport(exportTable.trimmingCharacters(in: .whitespacesAndNewlines))
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                                .frame(width: 26, height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(WorkspaceButton(cornerRadius: 7))
                        .disabled(model.busy)
                        .help("Refresh BigQuery billing export")
                    }
                    Button {
                        openCatalog(tab: .cloudCSV)
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceButton(cornerRadius: 7))
                    .help("Google Cloud & CSV settings")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .frame(minHeight: 52)

            if expanded {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(breakdown.prefix(10), id: \.label) { item in
                        HStack(spacing: 8) {
                            Rectangle()
                                .fill(WorkspaceStyle.hairline)
                                .frame(width: 1, height: 14)
                                .padding(.leading, 18)
                            Text(verbatim: item.label)
                                .font(.system(size: 11.5, weight: item.label.localizedCaseInsensitiveContains("cloud run") ? .semibold : .medium))
                                .foregroundStyle(WorkspaceStyle.inkPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(verbatim: money(item.gross, currency: snapshot.currency))
                                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(WorkspaceStyle.ink)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
        .contextMenu {
            Button(expanded ? "Collapse breakdown" : "Show services breakdown") { toggleExpand(rowID) }
            Button("Configure BigQuery / Import CSV…") { openCatalog(tab: .cloudCSV) }
            Link("Open Google Cloud Billing", destination: URL(string: "https://console.cloud.google.com/billing")!)
            Divider()
            Button("Forget local snapshot", role: .destructive) { model.forgetBilling() }
        }
    }

    private func focusCSVRow(_ report: OperationsFocusCostSnapshot) -> some View {
        let providers = report.providers.isEmpty ? "FOCUS CSV (\(report.rowCount) rows)" : report.providers.joined(separator: ", ")
        return HStack(spacing: 10) {
            Image(systemName: "doc.text")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(SpendingProviderCategory.cloudHosting.accentColor)
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("FOCUS Export")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)
                    Text("CSV")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                }
                Text(verbatim: providers)
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 1) {
                Text(verbatim: money(report.effectiveCost, currency: report.currency))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.ink)
                Text(verbatim: "billed \(money(report.billedCost, currency: report.currency))")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.subtleInk)
            }
            .frame(minWidth: 82, alignment: .trailing)

            Button {
                model.forgetFocusReport()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(WorkspaceButton(destructive: true, cornerRadius: 7))
            .help("Remove FOCUS snapshot")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .frame(minHeight: 52)
    }

    private func subscriptionRow(_ plan: SpendingSubscription) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "calendar.badge.clock")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(plan.isEnabled ? plan.category.accentColor : WorkspaceStyle.disabledInk)
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: plan.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(plan.isEnabled ? WorkspaceStyle.ink : WorkspaceStyle.mutedInk)
                    Text("Fixed plan")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                }
                Text(plan.category.rawValue)
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(verbatim: "\(money(plan.monthlyAmount, currency: plan.currency))/mo")
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(plan.isEnabled ? WorkspaceStyle.ink : WorkspaceStyle.subtleInk)
                .frame(minWidth: 82, alignment: .trailing)

            HStack(spacing: 4) {
                Toggle("", isOn: Binding(
                    get: { plan.isEnabled },
                    set: { _ in model.toggleSubscription(id: plan.id) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)

                Button {
                    model.removeSubscription(id: plan.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButton(destructive: true, cornerRadius: 6))
                .help("Remove \(plan.name)")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .frame(minHeight: 48)
    }

    // MARK: - Clean Zero-State Onboarding

    private var onboardingView: some View {
        let featured: [OperationsCostProvider] = [
            .openAI, .anthropic, .vercel, .openRouter, .supabase, .github,
            .cursor, .cloudflare, .railway, .neon, .deepSeek, .digitalOcean
        ]

        return VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "chart.pie.fill")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.accentBlue)
                        .frame(width: 34, height: 34)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Track your AI, cloud & dev stack spend")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.ink)
                        Text("Connect read-only billing APIs across 20 services, import Google Cloud (Cloud Run / Gemini) or FOCUS CSVs, and track fixed monthly subscriptions. Keys stay in your macOS Keychain.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        openCatalog(tab: .apis)
                    } label: {
                        Label("Browse all 20 APIs", systemImage: "square.grid.2x2")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.ink)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                    }
                    .buttonStyle(WorkspaceButton(selected: true, cornerRadius: 8))

                    Button {
                        openCatalog(tab: .cloudCSV)
                    } label: {
                        Label("Google Cloud / FOCUS CSV", systemImage: "cloud")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 8))

                    Button {
                        openCatalog(tab: .plans)
                    } label: {
                        Label("Add fixed plans", systemImage: "calendar.badge.plus")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 8))
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                WorkspaceStyle.surfaceL2,
                in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
            )

            VStack(alignment: .leading, spacing: 10) {
                Text("Quick connect")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.mutedInk)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 156), spacing: 8)], spacing: 8) {
                    ForEach(featured) { provider in
                        Button {
                            openCatalog(tab: .apis, provider: provider)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: provider.symbolName)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(provider.category.accentColor)
                                    .frame(width: 18)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(provider.title)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(WorkspaceStyle.ink)
                                        .lineLimit(1)
                                    Text(provider.dataModeLabel)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(WorkspaceStyle.subtleInk)
                                }
                                Spacer(minLength: 2)
                                Image(systemName: "plus")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(WorkspaceStyle.subtleInk)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 44)
                            .background(
                                WorkspaceStyle.surfaceL2,
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Quick add fixed plans")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.mutedInk)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 156), spacing: 8)], spacing: 8) {
                    ForEach(SpendingSubscription.presets.prefix(6)) { preset in
                        Button {
                            model.addSubscription(preset)
                        } label: {
                            HStack(spacing: 4) {
                                Text(verbatim: "+ \(preset.name)")
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(verbatim: compactUSD(preset.monthlyAmount))
                                    .foregroundStyle(WorkspaceStyle.mutedInk)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .padding(.horizontal, 10)
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                        }
                        .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
                    }
                }
            }
        }
    }

    // MARK: - Budget Sheet & Helpers

    private var budgetSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Monthly budget (USD)")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.ink)
            Text("Track combined API, cloud, and fixed-plan spend against your monthly target.")
                .font(.system(size: 12))
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .fixedSize(horizontal: false, vertical: true)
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
                    .frame(height: 30)
                    .buttonStyle(WorkspaceButton(destructive: true, cornerRadius: 8))
                }
                Spacer()
                Button("Cancel") { editingBudget = false }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 8))
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    monthlyBudgetText = budgetDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    editingBudget = false
                }
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 14)
                .frame(height: 30)
                .buttonStyle(WorkspacePrimaryButton(cornerRadius: 8))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
        .background(WorkspaceStyle.canvas(solid: false))
    }

    private func issueBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.caution)
                .padding(.top, 1)
            Text(verbatim: message)
                .font(.callout)
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            WorkspaceStyle.caution.opacity(0.10),
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous)
        )
        .accessibilityIdentifier("operations.read-status")
    }

    private var verticalDivider: some View {
        Rectangle()
            .fill(WorkspaceStyle.hairline)
            .frame(width: 0.5)
            .padding(.vertical, 4)
            .accessibilityHidden(true)
    }

    private func toggleExpand(_ id: String) {
        if expandedRows.contains(id) { expandedRows.remove(id) }
        else { expandedRows.insert(id) }
    }

    private func providerSubtitle(provider: OperationsCostProvider, report: OperationsProviderCostSnapshot) -> String {
        var parts = [provider.category.rawValue]
        if !report.breakdown.isEmpty {
            parts.append("\(report.breakdown.count) items")
        }
        parts.append(report.asOf.formatted(date: .abbreviated, time: .shortened))
        return parts.joined(separator: " · ")
    }

    private func isGemini(_ row: OperationsBillingRow) -> Bool {
        [row.sku, row.service].compactMap { $0 }.contains { value in
            value.range(of: #"(?i)\bgemini\b"#, options: .regularExpression) != nil
        }
    }

    private func usd(_ amount: Decimal) -> String {
        amount.formatted(.currency(code: "USD"))
    }

    private func compactUSD(_ amount: Decimal) -> String {
        let value = doubleValue(amount)
        if abs(value - value.rounded()) < 0.005 {
            return String(format: "$%.0f", value)
        }
        return usd(amount)
    }

    private func money(_ amount: Decimal, currency: String?) -> String {
        if let currency { return amount.formatted(.currency(code: currency)) }
        return amount.formatted(Decimal.FormatStyle().precision(.fractionLength(2)))
    }

    private func doubleValue(_ decimal: Decimal) -> Double {
        NSDecimalNumber(decimal: decimal).doubleValue
    }

    private func shortDate(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day())
    }

    private func compactCount(_ value: Int) -> String {
        if value >= 1_000_000 { return String(format: "%.1fM", Double(value) / 1_000_000) }
        if value >= 1_000 { return String(format: "%.0fK", Double(value) / 1_000) }
        return "\(value)"
    }
}

// MARK: - Header Actions

struct SpendingHeaderActions: View {
    @ObservedObject var model: OperationsModel

    var body: some View {
        HStack(spacing: 8) {
            if model.busy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Syncing…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
            }
            if !model.activeConfiguredProviders.isEmpty {
                Button {
                    model.refreshAllConfiguredProviders()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButton(restingFill: true))
                .disabled(model.busy)
                .help("Refresh all connected billing APIs")
                .accessibilityLabel("Refresh all spending providers")
            }
            Button {
                model.requestOpenSpendingCatalog()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Services")
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .padding(.horizontal, 11)
                .frame(height: 30)
            }
            .buttonStyle(WorkspaceButton(restingFill: true))
            .help("Configure APIs, Google Cloud, FOCUS CSV, and fixed plans")
            .accessibilityIdentifier("spending.configure")
        }
    }
}

// MARK: - Provider Catalog & Configuration Sheet

struct SpendingCatalogSheet: View {
    enum Tab: String, CaseIterable, Identifiable {
        case apis = "Live APIs"
        case cloudCSV = "Google & CSV"
        case plans = "Fixed Plans"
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
    @SpendingState private var budgetInput = ""
    @SpendingState private var saveToKeychain = true
    @SpendingState private var hoveredProvider: OperationsCostProvider?
    @FocusState private var searchFocused: Bool

    @SpendingState private var customPlanName = ""
    @SpendingState private var customPlanPrice = ""
    @SpendingState private var customPlanCategory: SpendingProviderCategory = .aiModels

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
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Text("Configure spending")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)
                Spacer()
                WorkspaceSegmentedControl(
                    options: Tab.allCases,
                    selection: $activeTab,
                    title: \.rawValue,
                    horizontalPadding: 11,
                    height: 26,
                    trackColor: WorkspaceStyle.surfaceRail,
                    activeColor: WorkspaceStyle.selected
                )
                .fixedSize()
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
                if let provider = selectedProvider {
                    providerSetupForm(provider)
                } else {
                    providerCatalogList
                }
            case .cloudCSV:
                cloudAndCSVTab
            case .plans:
                fixedPlansTab
            }
        }
        .padding(20)
        .frame(width: 640, height: 540)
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
        budgetInput = model.spendingConfig.budget(for: provider).map { "\($0)" } ?? ""
        saveToKeychain = true
    }

    // MARK: Tab 1 — Live APIs Catalog

    private var providerCatalogList: some View {
        let filtered = OperationsCostProvider.allCases.filter { provider in
            if let filterCategory, provider.category != filterCategory { return false }
            let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if q.isEmpty { return true }
            return provider.title.localizedStandardContains(q)
                || provider.category.rawValue.localizedStandardContains(q)
                || provider.dataModeLabel.localizedStandardContains(q)
        }

        return VStack(alignment: .leading, spacing: 10) {
            WorkspaceFilterField(
                query: $searchQuery,
                focus: $searchFocused,
                prompt: "Search 20 providers (Vercel, OpenAI, Supabase, Claude…)",
                label: "Search spending providers",
                identifier: "spending.catalog-search",
                height: 32,
                clearsOnEscape: true
            )

            HStack(spacing: 6) {
                categoryChip(title: "All", selected: filterCategory == nil) { filterCategory = nil }
                ForEach(SpendingProviderCategory.allCases) { cat in
                    categoryChip(title: cat.rawValue, selected: filterCategory == cat) { filterCategory = cat }
                }
                Spacer(minLength: 0)
            }

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(filtered.enumerated()), id: \.element.id) { index, provider in
                        let connected = OperationsProviderCosts.configured(provider) || model.spendingConfig.isEnabled(provider)
                        let hovered = hoveredProvider == provider
                        Button {
                            selectedProvider = provider
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: provider.symbolName)
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(provider.category.accentColor)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(provider.title)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(WorkspaceStyle.ink)
                                        Text(provider.dataModeLabel)
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundStyle(WorkspaceStyle.subtleInk)
                                    }
                                    Text(provider.credentialHint)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(WorkspaceStyle.mutedInk)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                Text(connected ? "Connected" : "Set up")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(connected ? WorkspaceStyle.positive : WorkspaceStyle.inkPrimary)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(WorkspaceStyle.subtleInk)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 48)
                            .background(
                                hovered ? WorkspaceStyle.rowHovered : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { hoveredProvider = $0 ? provider : (hoveredProvider == provider ? nil : hoveredProvider) }
                        if index + 1 < filtered.count {
                            WorkspaceSeparator().padding(.leading, 44)
                        }
                    }
                }
            }
        }
    }

    private func categoryChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? WorkspaceStyle.ink : WorkspaceStyle.mutedInk)
                .padding(.horizontal, 10)
                .frame(height: 26)
        }
        .buttonStyle(WorkspaceButton(selected: selected, restingFill: !selected, cornerRadius: 7))
    }

    // MARK: Tab 1b — Provider Setup Step Form

    private func providerSetupForm(_ provider: OperationsCostProvider) -> some View {
        let hasSaved = OperationsKeychain.hasSavedToken(for: provider)
        let needsScope = provider.scopeRequired && scopeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let needsToken = !hasSaved && tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Button {
                    selectedProvider = nil
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("All providers")
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                }
                .buttonStyle(WorkspaceButton(cornerRadius: 7))

                Spacer()

                Link(destination: provider.tokenPortalURL) {
                    HStack(spacing: 5) {
                        Text("Open \(provider.title) keys")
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

            HStack(spacing: 12) {
                Image(systemName: provider.symbolName)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(provider.category.accentColor)
                    .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.title)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)
                    Text("\(provider.category.rawValue) · \(provider.dataModeLabel) · Read-only sync")
                        .font(.system(size: 12))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
                Spacer()
                if hasSaved {
                    Text("Key saved in Keychain")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.positive)
                }
            }
            .padding(14)
            .background(
                WorkspaceStyle.surfaceL2,
                in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
            )

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(hasSaved ? "API key (leave blank to keep saved key)" : "API key")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    WorkspaceSecureField(placeholder: provider.credentialHint, text: $tokenInput, height: 34)
                }

                if let scopeLabel = provider.scopeFieldLabel {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(provider.scopeRequired ? "\(scopeLabel) · required" : "\(scopeLabel) · optional")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                        WorkspaceTextField(
                            placeholder: provider.scopeFieldPlaceholder ?? scopeLabel,
                            text: $scopeInput,
                            symbol: "building.2",
                            monospaced: true,
                            height: 34
                        )
                    }
                }

                if provider.supportsUSDTotal {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Monthly alert limit in USD · optional")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                        WorkspaceTextField(placeholder: "50", text: $budgetInput, symbol: "dollarsign", monospaced: true, height: 34)
                            .frame(width: 160)
                    }
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Save key in macOS Keychain")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                        Text("Stored locally in Login Keychain; never written to disk or git.")
                            .font(.system(size: 11))
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                    Spacer()
                    Toggle("", isOn: $saveToKeychain)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                .padding(.top, 2)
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
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                    }
                    .buttonStyle(WorkspaceButton(destructive: true, cornerRadius: 8))
                }
                Spacer()
                Button {
                    let cleanToken = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanScope = scopeInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    let budgetDecimal = Decimal(string: budgetInput.trimmingCharacters(in: .whitespacesAndNewlines), locale: Locale(identifier: "en_US_POSIX"))
                    model.connectProvider(
                        provider,
                        token: cleanToken.isEmpty ? nil : cleanToken,
                        saveToKeychain: saveToKeychain,
                        scopeID: cleanScope.isEmpty ? nil : cleanScope,
                        monthlyBudget: budgetDecimal
                    )
                    onClose()
                } label: {
                    Text("Save & Sync")
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 16)
                        .frame(height: 32)
                }
                .buttonStyle(WorkspacePrimaryButton(cornerRadius: 8))
                .disabled(needsToken || needsScope)
            }
        }
    }

    // MARK: Tab 2 — Google Cloud Sign-In, Auto-Discovery & CSV

    private var cloudAndCSVTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Section 1: Google Cloud Account & Sign-in
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: "cloud.fill")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(SpendingProviderCategory.cloudHosting.accentColor)
                            .frame(width: 28, height: 28)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Google Cloud")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(WorkspaceStyle.ink)
                            if let account = model.cloudAccount {
                                let projectSuffix = model.cloudProjects.map { " · \($0.count) \($0.count == 1 ? "project" : "projects")" } ?? ""
                                Text(verbatim: "Signed in as \(account.account)\(projectSuffix)")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(WorkspaceStyle.positive)
                                    .lineLimit(1)
                            } else if !model.cloudSDKInstalled {
                                Text("Google Cloud CLI not installed · use CSV import below or install gcloud")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(WorkspaceStyle.mutedInk)
                            } else {
                                Text("Sign in with your Google account to query Cloud Run, Gemini, and billing exports.")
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
                                    HStack(spacing: 6) {
                                        if model.signingInCloud {
                                            ProgressView().controlSize(.mini)
                                        } else {
                                            Image(systemName: "person.badge.key")
                                                .font(.system(size: 11.5, weight: .semibold))
                                        }
                                        Text("Sign in with Google")
                                    }
                                    .font(.system(size: 12, weight: .semibold))
                                    .padding(.horizontal, 12)
                                    .frame(height: 30)
                                }
                                .buttonStyle(WorkspacePrimaryButton(cornerRadius: 8))
                                .disabled(model.signingInCloud)
                                .help("Opens Google OAuth sign-in in your browser via local gcloud CLI")
                            } else {
                                Button {
                                    model.signInToGoogleCloud()
                                } label: {
                                    HStack(spacing: 6) {
                                        if model.signingInCloud {
                                            ProgressView().controlSize(.mini)
                                        } else {
                                            Image(systemName: "arrow.triangle.2.circlepath")
                                                .font(.system(size: 11, weight: .medium))
                                        }
                                        Text("Switch account")
                                    }
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                                    .padding(.horizontal, 11)
                                    .frame(height: 28)
                                }
                                .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 8))
                                .disabled(model.signingInCloud)
                                .help("Sign in with another Google account via local gcloud CLI")
                            }
                        } else {
                            Link(destination: URL(string: "https://cloud.google.com/sdk/docs/install")!) {
                                HStack(spacing: 4) {
                                    Text("Install gcloud")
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

                    if let issue = model.issue, !issue.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(WorkspaceStyle.caution)
                            Text(issue)
                                .font(.system(size: 11.5))
                                .foregroundStyle(WorkspaceStyle.caution)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    WorkspaceSeparator()

                    // BigQuery Export discovery + sync
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("BigQuery billing export (Cloud Run, Vertex AI, Gemini)")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(WorkspaceStyle.inkPrimary)
                            Spacer()
                            if model.cloudAccount != nil {
                                Button {
                                    model.discoverGoogleBillingTables()
                                } label: {
                                    HStack(spacing: 5) {
                                        if model.discoveringBillingTables {
                                            ProgressView().controlSize(.mini)
                                        } else {
                                            Image(systemName: "sparkle.magnifyingglass")
                                                .font(.system(size: 10.5, weight: .medium))
                                        }
                                        Text(model.discoveringBillingTables ? "Scanning…" : "Auto-find table")
                                    }
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                                    .padding(.horizontal, 9)
                                    .frame(height: 24)
                                }
                                .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 6))
                                .disabled(model.discoveringBillingTables)
                                .help("Free metadata scan for gcp_billing_export_* tables across your projects (0 bytes billed)")
                            }
                        }

                        if !model.discoveredBillingTables.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(model.discoveredBillingTables, id: \.self) { table in
                                    Button {
                                        exportTable = table
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: exportTable == table ? "checkmark.circle.fill" : "tablecells")
                                                .font(.system(size: 11))
                                                .foregroundStyle(exportTable == table ? WorkspaceStyle.positive : WorkspaceStyle.mutedInk)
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
                                            exportTable == table ? WorkspaceStyle.selected : WorkspaceStyle.surfaceWell,
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        } else if model.didSearchBillingTables && !model.discoveringBillingTables {
                            Text("No billing export tables found across your projects. Import a Billing CSV or paste a table path manually.")
                                .font(.system(size: 11))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        HStack(spacing: 8) {
                            WorkspaceTextField(
                                placeholder: "project.dataset.gcp_billing_export_v1_...",
                                text: $exportTable,
                                symbol: "cylinder",
                                monospaced: true,
                                height: 32,
                                identifier: "operations.export-table"
                            )
                            Button {
                                model.refreshExport(exportTable.trimmingCharacters(in: .whitespacesAndNewlines))
                                onClose()
                            } label: {
                                Text("Sync month")
                                    .font(.system(size: 12, weight: .semibold))
                                    .padding(.horizontal, 12)
                                    .frame(height: 32)
                            }
                            .buttonStyle(WorkspacePrimaryButton(cornerRadius: 8))
                            .disabled(exportTable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                        }

                        HStack(spacing: 8) {
                            Button {
                                pickCSV { url in
                                    model.importReport(url)
                                    onClose()
                                }
                            } label: {
                                Label("Import Billing CSV…", systemImage: "square.and.arrow.down")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                                    .padding(.horizontal, 11)
                                    .frame(height: 30)
                            }
                            .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 8))

                            Link(destination: URL(string: "https://console.cloud.google.com/billing")!) {
                                HStack(spacing: 4) {
                                    Text("Billing Console")
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 9.5, weight: .semibold))
                                }
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                                .padding(.horizontal, 10)
                                .frame(height: 30)
                            }

                            Spacer()
                            Text("256 MiB query cap")
                                .font(.system(size: 11))
                                .foregroundStyle(WorkspaceStyle.subtleInk)
                        }
                    }

                    WorkspaceSeparator()

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Exclude Gemini charges")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(WorkspaceStyle.inkPrimary)
                            Text("Keep Cloud Run, Storage, and other Vertex AI separate from Gemini SKUs.")
                                .font(.system(size: 11))
                                .foregroundStyle(WorkspaceStyle.subtleInk)
                        }
                        Spacer()
                        Toggle("", isOn: $excludeGemini)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }
                .padding(16)
                .background(
                    WorkspaceStyle.surfaceL2,
                    in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
                )

                // Section 2: FOCUS CSV & Monthly Budget side-by-side
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("FOCUS CSV import")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.ink)
                        Text("Offline multi-cloud CSV (Vercel, Cloudflare, AWS, Azure).")
                            .font(.system(size: 11.5))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button {
                            pickCSV { url in
                                model.importFocusReport(url)
                                onClose()
                            }
                        } label: {
                            Label("Import FOCUS CSV…", systemImage: "doc.badge.plus")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(WorkspaceStyle.inkPrimary)
                                .padding(.horizontal, 11)
                                .frame(height: 30)
                        }
                        .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 8))
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        WorkspaceStyle.surfaceL2,
                        in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
                    )

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Monthly budget")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.ink)
                        Text("Target total USD burn across APIs, cloud, and plans.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        HStack(spacing: 8) {
                            WorkspaceTextField(placeholder: "250", text: $monthlyBudgetText, symbol: "dollarsign", monospaced: true, height: 30)
                                .frame(width: 110)
                            Text("USD / mo")
                                .font(.system(size: 11.5))
                                .foregroundStyle(WorkspaceStyle.subtleInk)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        WorkspaceStyle.surfaceL2,
                        in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
                    )
                }
            }
        }
    }

    // MARK: Tab 3 — Fixed Plans

    private var fixedPlansTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Add fixed developer plans that do not offer a personal billing API (Cursor Pro, Claude Max, ChatGPT Pro, Hetzner, Fly.io, Render).")
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceStyle.mutedInk)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 8)], spacing: 8) {
                    ForEach(SpendingSubscription.presets) { preset in
                        let alreadyAdded = model.spendingConfig.subscriptions.contains {
                            $0.name.localizedCaseInsensitiveCompare(preset.name) == .orderedSame
                        }
                        Button {
                            if !alreadyAdded { model.addSubscription(preset) }
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: alreadyAdded ? "checkmark.circle.fill" : preset.category.symbolName)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(alreadyAdded ? WorkspaceStyle.positive : preset.category.accentColor)
                                Text(verbatim: preset.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(WorkspaceStyle.ink)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(verbatim: preset.monthlyAmount.formatted(.currency(code: preset.currency)))
                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(alreadyAdded ? WorkspaceStyle.positive : WorkspaceStyle.mutedInk)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 36)
                            .background(
                                alreadyAdded ? WorkspaceStyle.positive.opacity(0.10) : WorkspaceStyle.surfaceL2,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(alreadyAdded)
                    }
                }

                WorkspaceSeparator()

                VStack(alignment: .leading, spacing: 10) {
                    Text("Custom monthly plan")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)

                    HStack(spacing: 8) {
                        WorkspaceTextField(placeholder: "Name (e.g. Hetzner VPS)", text: $customPlanName, height: 32)
                        WorkspaceTextField(placeholder: "20", text: $customPlanPrice, symbol: "dollarsign", monospaced: true, height: 32)
                            .frame(width: 96)
                        Button {
                            let name = customPlanName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !name.isEmpty,
                                  let amount = Decimal(string: customPlanPrice.trimmingCharacters(in: .whitespacesAndNewlines), locale: Locale(identifier: "en_US_POSIX")),
                                  amount > 0 else { return }
                            model.addSubscription(SpendingSubscription(
                                name: name,
                                category: customPlanCategory,
                                monthlyAmount: amount,
                                currency: "USD"
                            ))
                            customPlanName = ""
                            customPlanPrice = ""
                        } label: {
                            Text("Add plan")
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 12)
                                .frame(height: 32)
                        }
                        .buttonStyle(WorkspacePrimaryButton(cornerRadius: 8))
                        .disabled(customPlanName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || Decimal(string: customPlanPrice.trimmingCharacters(in: .whitespacesAndNewlines), locale: Locale(identifier: "en_US_POSIX")) == nil)
                    }

                    WorkspaceSegmentedControl(
                        options: SpendingProviderCategory.allCases,
                        selection: $customPlanCategory,
                        title: \.rawValue,
                        horizontalPadding: 9,
                        height: 24,
                        trackColor: WorkspaceStyle.surfaceRail,
                        activeColor: WorkspaceStyle.selected,
                        expand: true
                    )
                }
            }
        }
    }

    private func pickCSV(then: @escaping @MainActor (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Import"
        panel.allowedContentTypes = [.commaSeparatedText]
        if panel.runModal() == .OK, let url = panel.url {
            then(url)
        }
    }
}
