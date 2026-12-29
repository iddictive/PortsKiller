import AppKit
import SwiftUI
import UniformTypeIdentifiers

private typealias OperationsState<Value> = SwiftUI.State<Value>

private enum OperationsPalette {
    static let positive = adaptive(
        dark: (0.435, 0.890, 0.643),
        light: (0.090, 0.560, 0.340)
    )
    static let caution = adaptive(
        dark: (0.878, 0.604, 0.243),
        light: (0.720, 0.410, 0.040)
    )
    static let negative = adaptive(
        dark: (0.937, 0.388, 0.345),
        light: (0.760, 0.190, 0.160)
    )
    static let innerWell = Color.primary.opacity(0.04)
    static let softDivider = WorkspaceStyle.hairline.opacity(0.65)
    static let barTrack = Color.primary.opacity(0.065)
    static let barFill = Color.primary.opacity(0.18)

    private static func adaptive(
        dark: (CGFloat, CGFloat, CGFloat),
        light: (CGFloat, CGFloat, CGFloat)
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let rgb = isDark ? dark : light
            return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
        })
    }
}

@MainActor
final class OperationsModel: ObservableObject {
    @Published private(set) var billing: OperationsBillingSnapshot?
    @Published private(set) var focusBilling: OperationsFocusCostSnapshot?
    @Published private(set) var workspace: OperationsWorkspaceSnapshot?
    @Published private(set) var repository: OperationsRepositorySnapshot?
    @Published private(set) var github: OperationsGitHubSnapshot?
    @Published private(set) var providerReports: [OperationsCostProvider: OperationsProviderCostSnapshot] = [:]
    @Published private(set) var cloudProjects: [OperationsCloudProject]?
    @Published private(set) var lastRefreshWasExport = false
    @Published private(set) var busy = false
    @Published private(set) var issue: String?
    private var loaded = false

    private static func savedReport(_ file: String = "report.json") throws -> URL {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        return root.appendingPathComponent("PortsKiller/Operations").appendingPathComponent(file)
    }

    func loadSaved() {
        guard !loaded else { return }
        loaded = true
        do {
            billing = try Self.readLocal(OperationsBillingSnapshot.self, file: "report.json")
            focusBilling = try Self.readLocal(OperationsFocusCostSnapshot.self, file: "focus.json")
        } catch {
            issue = "A local billing snapshot could not be read. Import it again."
        }
    }

    private static func readLocal<Value: Decodable>(_ type: Value.Type, file: String) throws -> Value? {
        let url = try savedReport(file)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    private static func writeLocal<Value: Encodable>(_ value: Value, file: String) throws {
        let url = try savedReport(file), folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func store(_ incoming: OperationsBillingSnapshot, fromExport: Bool) {
        billing = incoming
        lastRefreshWasExport = fromExport
        do { try Self.writeLocal(incoming, file: "report.json") }
        catch { issue = "The snapshot is available now but could not be saved locally." }
    }

    func importFocusReport(_ url: URL) {
        perform {
            let report = try await Task.detached(priority: .utility) { try OperationsFocusCosts.importCSV(url) }.value
            self.focusBilling = report
            try Self.writeLocal(report, file: "focus.json")
        }
    }

    func forgetFocusReport() {
        do {
            let path = try Self.savedReport("focus.json")
            if FileManager.default.fileExists(atPath: path.path) { try FileManager.default.removeItem(at: path) }
            focusBilling = nil
            issue = nil
        } catch { issue = "Could not remove the local billing snapshot." }
    }

    func forgetBilling() {
        do {
            let url = try Self.savedReport()
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            billing = nil
            issue = nil
        } catch { issue = "Could not remove the local billing snapshot." }
    }

    private func perform(_ task: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            do { try await task() }
            catch { issue = error.localizedDescription }
        }
    }

    func importReport(_ url: URL) {
        perform {
            let report = try await Task.detached(priority: .utility) { try OperationsCloudSource.importCSV(url) }.value
            self.store(report, fromExport: false)
        }
    }

    func connectCloud() {
        perform { self.cloudProjects = try await OperationsCloudSource.connectedProjects() }
    }

    func refreshExport(_ table: String) {
        perform {
            self.store(try await OperationsCloudSource.queryExport(table), fromExport: true)
        }
    }

    func inspectRepository(_ url: URL) {
        perform {
            let current = try await OperationsWorkspaceSource.read(at: url)
            let details = try await OperationsRepositorySource.read(at: current.root)
            if self.repository?.root != details.root || self.repository?.remote != details.remote {
                self.github = nil
            }
            self.workspace = current
            self.repository = details
        }
    }

    func refreshGitHub() {
        guard let remote = repository?.remote, remote.provider == .github else { return }
        perform { self.github = try await OperationsGitHubSource.read(for: remote) }
    }

    func refreshProvider(_ provider: OperationsCostProvider, token: String? = nil) {
        perform { self.providerReports[provider] = try await OperationsProviderCosts.fetch(provider, token: token) }
    }

    #if DEBUG
    func seedForTesting(
        billing: OperationsBillingSnapshot? = nil,
        focusBilling: OperationsFocusCostSnapshot? = nil,
        workspace: OperationsWorkspaceSnapshot? = nil,
        repository: OperationsRepositorySnapshot? = nil,
        github: OperationsGitHubSnapshot? = nil,
        providerReports: [OperationsCostProvider: OperationsProviderCostSnapshot] = [:],
        cloudProjects: [OperationsCloudProject]? = nil,
        lastRefreshWasExport: Bool = false,
        issue: String? = nil
    ) {
        loaded = true
        self.billing = billing
        self.focusBilling = focusBilling
        self.workspace = workspace
        self.repository = repository
        self.github = github
        self.providerReports = providerReports
        self.cloudProjects = cloudProjects
        self.lastRefreshWasExport = lastRefreshWasExport
        self.issue = issue
    }
    #endif
}

struct OperationsView: View {
    enum Section: String, CaseIterable {
        case workspace = "Workspace"
        case spending = "Spending"
    }

    @ObservedObject var model: OperationsModel
    @EnvironmentObject private var appModel: AppModel
    var openRuntimeSection: (ProcessViewMode) -> Void
    @OperationsState private var section: Section
    @OperationsState private var providerToConnect: OperationsCostProvider?
    @OperationsState private var providerToken = ""
    @AppStorage("operations.billingExportTable") private var exportTable = ""
    @AppStorage("operations.excludeGemini") private var excludeGemini = false
    @AppStorage("operations.monthlyBudget") private var budget = ""
    @OperationsState private var showConnection = false

    init(
        model: OperationsModel,
        initialSection: Section = .workspace,
        openRuntimeSection: @escaping (ProcessViewMode) -> Void
    ) {
        self.model = model
        self.openRuntimeSection = openRuntimeSection
        _section = OperationsState(initialValue: initialSection)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerBar

            if let issue = model.issue {
                issueBanner(issue)
            }

            if section == .workspace {
                workspaceSection
            } else {
                spendingSection
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .accessibilityIdentifier("workspace.operations")
        .onAppear { model.loadSaved() }
        .sheet(item: $providerToConnect, onDismiss: { providerToken = "" }) { provider in
            VStack(alignment: .leading, spacing: 12) {
                Text(provider.title).font(.headline)
                SecureField(provider.credentialHint, text: $providerToken).textFieldStyle(.roundedBorder)
                Text("Used once to read this provider’s costs. Not saved.")
                    .font(.callout).foregroundStyle(WorkspaceStyle.mutedInk)
                HStack {
                    Spacer()
                    Button("Cancel") { providerToConnect = nil }.keyboardShortcut(.cancelAction)
                    Button("Read costs") {
                        let token = providerToken.trimmingCharacters(in: .whitespacesAndNewlines)
                        providerToken = ""
                        providerToConnect = nil
                        model.refreshProvider(provider, token: token)
                    }.keyboardShortcut(.defaultAction)
                        .disabled(providerToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.padding(WorkspaceStyle.gutter).frame(width: 365)
        }
    }

    // MARK: - Chrome

    private var headerBar: some View {
        HStack(spacing: 12) {
            Picker("Operations section", selection: $section) {
                ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Spacer(minLength: 0)

            if model.busy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Reading…").font(.caption).foregroundStyle(WorkspaceStyle.mutedInk)
                }
                .accessibilityLabel("Reading")
            } else if section == .workspace, let root = model.workspace?.root {
                Text(verbatim: abbreviatedPath(root.path))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(1)
                    .truncationMode(.head)
            } else if section == .spending, let billing = model.billing {
                Text("\(model.lastRefreshWasExport ? "Billing export" : "Local snapshot") · \(billing.importedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(1)
            } else if section == .spending {
                Text("Local snapshot")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            }
        }
    }

    private func issueBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(OperationsPalette.caution)
                .padding(.top, 1)
            Text(verbatim: message)
                .font(.callout)
                .foregroundStyle(WorkspaceStyle.ink.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(OperationsPalette.caution.opacity(0.10), in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("operations.read-status")
    }

    private func card<Content: View>(padding: CGFloat = 13, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WorkspaceStyle.group, in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous))
    }

    private func sectionLabel(_ title: String, count: String? = nil) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.ink)
                .accessibilityAddTraits(.isHeader)
            if let count {
                Text(verbatim: count)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .monospacedDigit()
            }
        }
    }

    private func kpiTile(
        label: String,
        value: String,
        detail: String? = nil,
        size: CGFloat = 20,
        tone: Color = WorkspaceStyle.ink
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .lineLimit(1)
            Text(verbatim: value)
                .font(.system(size: size, weight: .semibold, design: .monospaced))
                .foregroundStyle(tone)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            if let detail {
                Text(verbatim: detail)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(OperationsPalette.innerWell, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func statusBadge(_ raw: String) -> some View {
        let label = statusLabel(raw)
        let color = statusColor(raw)
        return HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 5.5, height: 5.5)
                .accessibilityHidden(true)
            Text(verbatim: label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.12), in: Capsule(style: .continuous))
    }

    private func rowDivider() -> some View {
        Rectangle()
            .fill(OperationsPalette.softDivider)
            .frame(height: 0.5)
            .accessibilityHidden(true)
    }

    // MARK: - Spending

    private var spendingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            billingSection
            otherProviders
            focusSection
        }
    }

    private var billingSection: some View {
        card {
            HStack(spacing: 8) {
                sectionLabel("Google Cloud")
                if let projects = model.cloudProjects {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(OperationsPalette.positive)
                            .frame(width: 5.5, height: 5.5)
                        Text("\(projects.count) projects")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(OperationsPalette.innerWell, in: Capsule(style: .continuous))
                    .accessibilityLabel("Google CLI signed in, \(projects.count) visible projects")
                }
                Spacer(minLength: 8)
                if !exportTable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    button("Refresh", "arrow.clockwise") {
                        model.refreshExport(exportTable.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                }
                button("Import CSV", "square.and.arrow.down") { pick(folder: false, then: model.importReport) }
                Menu {
                    Button("Check Google sign-in") { model.connectCloud() }
                    Button("Existing BigQuery export…") { showConnection = true }
                    Link("Billing reports in Google Cloud", destination: URL(string: "https://console.cloud.google.com/billing")!)
                    if model.billing != nil { Button("Forget local snapshot", role: .destructive) { model.forgetBilling() } }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 28, height: 26)
                        .background(WorkspaceStyle.control, in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Google Cloud options")
            }

            if let snapshot = model.billing {
                report(snapshot)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    Text("No spending data yet")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.ink)
                    Text("Import a Billing Reports CSV grouped by SKU, or connect an existing BigQuery billing export.")
                        .font(.callout)
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            }
        }
        .sheet(isPresented: $showConnection) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Existing billing export").font(.headline)
                Text("Use an existing standard billing export. PortsKiller uses the local Google CLI sign-in and doesn’t create tables or save access tokens. A query is limited to 256 MiB and may count toward BigQuery usage.")
                    .font(.callout).foregroundStyle(WorkspaceStyle.mutedInk).fixedSize(horizontal: false, vertical: true)
                TextField("project.dataset.table", text: $exportTable).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("operations.export-table")
                HStack {
                    Spacer()
                    Button("Done") { showConnection = false }.keyboardShortcut(.cancelAction)
                    Button("Read this month") {
                        showConnection = false
                        model.refreshExport(exportTable.trimmingCharacters(in: .whitespacesAndNewlines))
                    }.keyboardShortcut(.defaultAction).disabled(exportTable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(WorkspaceStyle.gutter)
            .frame(width: 410)
        }
    }

    private func report(_ snapshot: OperationsBillingSnapshot) -> some View {
        let canFilter = snapshot.rows.contains { $0.service != nil || $0.sku != nil }
        let rows = canFilter && excludeGemini ? snapshot.rows.filter { !isGemini($0) } : snapshot.rows
        let gross = rows.reduce(Decimal.zero) { $0 + $1.usageCost }
        let net = rows.reduce(Decimal.zero) { $0 + $1.net }
        let savings = net - gross
        var totals: [String: Decimal] = [:]
        for row in rows {
            let label = row.service ?? row.project ?? row.sku ?? "Unclassified"
            totals[label, default: .zero] += row.usageCost
        }
        let groups: [(label: String, gross: Decimal)] = totals
            .map { (label: $0.key, gross: $0.value) }
            .sorted { $0.gross == $1.gross ? $0.label < $1.label : $0.gross > $1.gross }
        let maxGross = groups.map { abs(NSDecimalNumber(decimal: $0.gross).doubleValue) }.max() ?? 0
        let showsBudget = snapshot.currency != nil && isCurrentMonthlyExport(snapshot)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                kpiTile(
                    label: "Before credits",
                    value: money(gross, currency: snapshot.currency),
                    detail: snapshot.periodLabel ?? "Period not supplied",
                    size: 21
                )
                kpiTile(
                    label: "After credits",
                    value: money(net, currency: snapshot.currency),
                    detail: model.lastRefreshWasExport ? "Billing export" : "Local snapshot",
                    size: 21
                )
                if savings != .zero {
                    kpiTile(
                        label: "Credits",
                        value: money(savings, currency: snapshot.currency),
                        detail: gross > .zero ? percentSaved(savings: savings, gross: gross) : "Applied",
                        size: 21,
                        tone: savings < .zero ? OperationsPalette.positive : WorkspaceStyle.ink
                    )
                }
            }

            if snapshot.currency == nil {
                Text("Source did not specify currency.")
                    .font(.caption)
                    .foregroundStyle(OperationsPalette.caution)
            }

            if canFilter || showsBudget {
                HStack(alignment: .center, spacing: 12) {
                    if canFilter {
                        Toggle("Exclude identified Gemini charges", isOn: $excludeGemini)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 12))
                            .foregroundStyle(WorkspaceStyle.ink.opacity(0.88))
                            .help("Only rows explicitly named Gemini are excluded. Other Vertex AI charges stay visible.")
                    }
                    Spacer(minLength: 8)
                    if let currency = snapshot.currency, showsBudget {
                        budgetControl(currency: currency, gross: gross)
                    }
                }
            }

            rowDivider()

            if groups.isEmpty {
                Text("The selected report contains no charge rows.")
                    .font(.callout)
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("TOP CHARGES")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(0.55)
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                        Spacer()
                        Text("GROSS")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(0.55)
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                    }
                    .padding(.bottom, 2)

                    ForEach(Array(groups.prefix(8)), id: \.label) { item in
                        let value = abs(NSDecimalNumber(decimal: item.gross).doubleValue)
                        let share = maxGross > 0 ? min(max(value / maxGross, 0.03), 1.0) : 0
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 10) {
                                Text(verbatim: item.label)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(WorkspaceStyle.ink.opacity(0.92))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 8)
                                if gross > .zero && item.gross >= .zero {
                                    Text(verbatim: percentShare(item.gross, total: gross))
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(WorkspaceStyle.mutedInk)
                                        .monospacedDigit()
                                }
                                Text(verbatim: money(item.gross, currency: snapshot.currency))
                                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(WorkspaceStyle.ink)
                                    .monospacedDigit()
                                    .frame(minWidth: 74, alignment: .trailing)
                            }
                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    Capsule(style: .continuous)
                                        .fill(OperationsPalette.barTrack)
                                    Capsule(style: .continuous)
                                        .fill(OperationsPalette.barFill)
                                        .frame(width: max(4, proxy.size.width * share))
                                }
                            }
                            .frame(height: 3.5)
                            .accessibilityHidden(true)
                        }
                        .padding(.vertical, 2)
                    }

                    if groups.count > 8 {
                        Text("\(groups.count - 8) smaller groups included in the total.")
                            .font(.caption)
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .padding(.top, 2)
                    }
                }
            }
        }
    }

    private func budgetControl(currency: String, gross: Decimal) -> some View {
        HStack(spacing: 7) {
            Text("Budget")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(WorkspaceStyle.mutedInk)
            TextField(currency, text: $budget)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .frame(width: 68)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(OperationsPalette.innerWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityIdentifier("operations.budget")
            if let amount = Decimal(string: budget, locale: .current), amount > 0 {
                let over = gross > amount
                Text("\(money(abs(gross - amount), currency: currency)) \(over ? "over" : "left")")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(over ? OperationsPalette.negative : OperationsPalette.positive)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
    }

    private var otherProviders: some View {
        HStack(alignment: .top, spacing: 10) {
            ForEach(OperationsCostProvider.allCases) { provider in
                providerCard(provider)
            }
        }
    }

    private func providerCard(_ provider: OperationsCostProvider) -> some View {
        let report = model.providerReports[provider]
        return card(padding: 13) {
            HStack(spacing: 8) {
                Text(provider.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)
                Spacer(minLength: 6)
                button(report == nil ? "Read costs" : "Refresh", "arrow.clockwise") {
                    if OperationsProviderCosts.configured(provider) { model.refreshProvider(provider) }
                    else { providerToConnect = provider }
                }
            }
            if let report {
                Text(verbatim: money(report.amount, currency: report.currency))
                    .font(.system(size: 22, weight: .semibold, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.ink)
                    .monospacedDigit()
                Text("Reported · \(report.asOf.formatted(date: .abbreviated, time: .shortened))")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(1)
            } else {
                Text("—")
                    .font(.system(size: 20, weight: .medium, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.mutedInk.opacity(0.65))
                Text("Not loaded")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            }
        }
    }

    private var focusSection: some View {
        card(padding: 14) {
            HStack(spacing: 8) {
                sectionLabel("FOCUS reports")
                Spacer(minLength: 8)
                button("Import CSV", "square.and.arrow.down") { pick(folder: false, then: model.importFocusReport) }
                if model.focusBilling != nil {
                    Menu {
                        Button("Forget local snapshot", role: .destructive) { model.forgetFocusReport() }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 28, height: 26)
                            .background(WorkspaceStyle.control, in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("FOCUS report options")
                }
            }
            if let report = model.focusBilling {
                let style = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: TimeZone(secondsFromGMT: 0)!)
                HStack(spacing: 8) {
                    kpiTile(label: "Billed in file", value: money(report.billedCost, currency: report.currency), size: 19)
                    kpiTile(label: "Effective in file", value: money(report.effectiveCost, currency: report.currency), size: 19)
                }
                Text("\(report.periodStart.formatted(style)) → \(report.periodEnd.formatted(style)) UTC (end exclusive) · \(report.providers.isEmpty ? "FOCUS CSV · \(report.rowCount) rows" : report.providers.joined(separator: ", "))")
                    .font(.caption)
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(2)
            } else {
                Text("Read one billing period and currency from a FOCUS cost CSV. No account connection required.")
                    .font(.callout)
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Workspace

    private var workspaceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let state = model.workspace {
                repositoryCard(state)
                runtimeCard(state.root)
                if model.repository?.remote?.provider == .github {
                    githubStatusCard
                }
                if let commits = model.repository?.recentCommits, !commits.isEmpty {
                    commitsCard(commits)
                }
            } else {
                emptyWorkspaceCard
            }
        }
    }

    private var emptyWorkspaceCard: some View {
        card(padding: 18) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "folder")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .frame(width: 34, height: 34)
                    .background(OperationsPalette.innerWell, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 5) {
                    Text("Inspect a local repository")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)
                    Text("See local Git changes and compare with the last fetched upstream. Nothing is pushed or fetched here.")
                        .font(.callout)
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .fixedSize(horizontal: false, vertical: true)
                    projectMenu(label: "Choose project")
                        .padding(.top, 6)
                }
            }
        }
    }

    private func repositoryCard(_ state: OperationsWorkspaceSnapshot) -> some View {
        let localTotal = state.staged + state.unstaged + state.untracked
        let localDetail = localTotal == 0
            ? "Clean working tree"
            : "\(state.staged) staged · \(state.unstaged) unstaged · \(state.untracked) new"
        let upstreamValue: String = {
            if let ahead = state.ahead, let behind = state.behind {
                return "↑\(ahead)  ↓\(behind)"
            }
            return "—"
        }()
        let upstreamDetail = state.upstream ?? "No local upstream"

        return card {
            HStack(spacing: 10) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .frame(width: 30, height: 30)
                    .background(OperationsPalette.innerWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: state.root.lastPathComponent)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 10, weight: .medium))
                        Text(verbatim: state.branch ?? "Detached HEAD")
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    if let remote = model.repository?.remote {
                        Link(destination: remote.browserURL) {
                            HStack(spacing: 4) {
                                Text(remote.provider.rawValue)
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.ink)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(WorkspaceStyle.control, in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous))
                        }
                        .help(remote.slug)
                    }
                    Button { model.inspectRepository(state.root) } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 28, height: 26)
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true))
                    .disabled(model.busy)
                    .accessibilityLabel("Recheck workspace")
                    .help("Recheck workspace")

                    projectMenu(label: "Change")
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    kpiTile(
                        label: "Local changes",
                        value: localTotal == 0 ? "Clean" : "\(localTotal) files",
                        detail: localDetail,
                        size: 18,
                        tone: localTotal == 0 ? OperationsPalette.positive : WorkspaceStyle.ink
                    )
                    kpiTile(
                        label: "Upstream",
                        value: upstreamValue,
                        detail: upstreamDetail,
                        size: 18,
                        tone: state.upstream == nil ? WorkspaceStyle.mutedInk : WorkspaceStyle.ink
                    )
                    if state.conflicted > 0 {
                        kpiTile(
                            label: "Conflicts",
                            value: String(state.conflicted),
                            detail: "Resolve before merge",
                            size: 18,
                            tone: OperationsPalette.negative
                        )
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    kpiTile(
                        label: "Local changes",
                        value: localTotal == 0 ? "Clean" : "\(localTotal) files",
                        detail: localDetail,
                        size: 18,
                        tone: localTotal == 0 ? OperationsPalette.positive : WorkspaceStyle.ink
                    )
                    kpiTile(
                        label: "Upstream",
                        value: upstreamValue,
                        detail: upstreamDetail,
                        size: 18,
                        tone: state.upstream == nil ? WorkspaceStyle.mutedInk : WorkspaceStyle.ink
                    )
                    if state.conflicted > 0 {
                        kpiTile(
                            label: "Conflicts",
                            value: String(state.conflicted),
                            detail: "Resolve before merge",
                            size: 18,
                            tone: OperationsPalette.negative
                        )
                    }
                }
            }
        }
    }

    private func projectMenu(label: String) -> some View {
        Menu {
            ForEach(appModel.projects) { project in
                Button(project.name) { model.inspectRepository(URL(fileURLWithPath: project.cwd)) }
            }
            if !appModel.projects.isEmpty { Divider() }
            Button("Choose folder…") { pick(folder: true, then: model.inspectRepository) }
        } label: {
            Label(label, systemImage: "folder")
                .font(.system(size: 11.5, weight: .medium))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(WorkspaceStyle.control, in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(model.busy)
    }

    private func runtimeCard(_ root: URL) -> some View {
        let listeners = appModel.operationsListenerObservation
        let runtime = OperationsRuntimeSource.snapshot(root: root, listeners: listeners ?? [], agents: appModel.agentActivities)
        let totalCount = runtime.listeners.count + runtime.agents.count
        let portsWord = runtime.listeners.count == 1 ? "port" : "ports"
        let agentsWord = runtime.agents.count == 1 ? "agent" : "agents"
        let countLabel: String? = listeners == nil ? nil : "\(runtime.listeners.count) \(portsWord) · \(runtime.agents.count) \(agentsWord)"

        return card {
            HStack(spacing: 6) {
                sectionLabel("Local runtime", count: countLabel)
                Spacer(minLength: 8)
                if appModel.isOperationsRuntimeRefreshing {
                    ProgressView().controlSize(.small).accessibilityLabel("Scanning this Mac")
                } else {
                    button("Scan", "arrow.clockwise") { appModel.refreshOperationsRuntime() }
                }
                button("Ports", "network") { openRuntimeSection(.all) }
                button("Agents", "terminal") { openRuntimeSection(.agents) }
            }

            if listeners == nil {
                Text("Scan this Mac to match listeners and agent commands to the project.")
                    .font(.callout)
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            } else if totalCount == 0 {
                Text("No project listeners in the last scan.")
                    .font(.callout)
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(runtime.listeners.enumerated()), id: \.element.id) { index, listener in
                        if index > 0 { rowDivider() }
                        HStack(spacing: 8) {
                            Circle()
                                .fill(OperationsPalette.positive)
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                            Text(verbatim: listener.name)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(WorkspaceStyle.ink)
                                .lineLimit(1)
                            if !listener.framework.isEmpty {
                                Text(verbatim: listener.framework)
                                    .font(.system(size: 11))
                                    .foregroundStyle(WorkspaceStyle.mutedInk)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Text(verbatim: ":\(listener.port)")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(WorkspaceStyle.ink)
                                .monospacedDigit()
                            Text(verbatim: "PID \(listener.pid)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                                .monospacedDigit()
                                .frame(minWidth: 68, alignment: .trailing)
                        }
                        .padding(.vertical, 7)
                    }

                    ForEach(Array(runtime.agents.enumerated()), id: \.element.id) { index, agent in
                        if index > 0 || !runtime.listeners.isEmpty { rowDivider() }
                        HStack(spacing: 8) {
                            Image(systemName: "terminal")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                                .frame(width: 12)
                                .accessibilityHidden(true)
                            Text(verbatim: agent.name)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(WorkspaceStyle.ink)
                                .lineLimit(1)
                            if let provider = agent.provider {
                                Text(provider.title)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(WorkspaceStyle.mutedInk)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(OperationsPalette.innerWell, in: Capsule(style: .continuous))
                            }
                            Spacer(minLength: 8)
                            Text(verbatim: "PID \(agent.pid)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                                .monospacedDigit()
                        }
                        .padding(.vertical, 7)
                    }
                }
            }
        }
    }

    private var githubStatusCard: some View {
        card {
            HStack(spacing: 8) {
                sectionLabel("GitHub delivery")
                Spacer(minLength: 8)
                button(model.github == nil ? "Check status" : "Refresh", "arrow.clockwise") {
                    model.refreshGitHub()
                }
            }

            if let github = model.github {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(github.deployments.enumerated()), id: \.element.id) { index, deployment in
                        if index > 0 { rowDivider() }
                        HStack(spacing: 8) {
                            Link(deployment.environment, destination: deployment.browserURL)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(WorkspaceStyle.ink)
                                .lineLimit(1)
                            Text(verbatim: deployment.ref)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 8)
                            statusBadge(deployment.state ?? "Unknown")
                        }
                        .padding(.vertical, 7)
                    }

                    if !github.deploymentDataAvailable {
                        Text("Deployment information is incomplete.")
                            .font(.caption)
                            .foregroundStyle(OperationsPalette.caution)
                            .padding(.vertical, 4)
                    }

                    if !github.deployments.isEmpty && !github.workflowRuns.isEmpty {
                        rowDivider()
                            .padding(.vertical, 2)
                    }

                    ForEach(Array(github.workflowRuns.enumerated()), id: \.element.id) { index, run in
                        if index > 0 { rowDivider() }
                        let rawState = run.conclusion ?? run.state
                        HStack(spacing: 8) {
                            Circle()
                                .fill(statusColor(rawState))
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                            Link(run.workflow, destination: run.browserURL)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(WorkspaceStyle.ink)
                                .lineLimit(1)
                            if let ref = run.ref {
                                Text(verbatim: ref)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(WorkspaceStyle.mutedInk)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 8)
                            Text(verbatim: statusLabel(rawState))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(statusColor(rawState))
                                .lineLimit(1)
                            Text(run.updatedAt, format: .dateTime.month(.abbreviated).day())
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                                .monospacedDigit()
                                .frame(minWidth: 46, alignment: .trailing)
                        }
                        .padding(.vertical, 6)
                    }

                    if github.workflowRuns.isEmpty && github.deployments.isEmpty {
                        Text("GitHub returned no recent records.")
                            .font(.callout)
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                    }
                }
            } else {
                Text("Read recent workflows and deployments using your local GitHub CLI sign-in.")
                    .font(.callout)
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func commitsCard(_ commits: [OperationsRepositoryCommit]) -> some View {
        card {
            sectionLabel("Recent commits", count: "\(commits.count)")
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(commits.enumerated()), id: \.element.id) { index, commit in
                    if index > 0 { rowDivider() }
                    HStack(spacing: 10) {
                        Text(verbatim: commit.shortID)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .monospacedDigit()
                            .frame(width: 66, alignment: .leading)
                        Text(verbatim: commit.subject.isEmpty ? "(no subject)" : commit.subject)
                            .font(.system(size: 12))
                            .foregroundStyle(WorkspaceStyle.ink.opacity(0.92))
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(commit.committedAt, format: .dateTime.month(.abbreviated).day())
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .monospacedDigit()
                    }
                    .padding(.vertical, 5.5)
                }
            }
        }
    }

    // MARK: - Helpers

    private func statusLabel(_ value: String) -> String {
        value.replacingOccurrences(of: "_", with: " ").capitalized
    }

    private func statusColor(_ raw: String) -> Color {
        switch raw.lowercased() {
        case "success", "active", "completed":
            OperationsPalette.positive
        case "failure", "failed", "error", "timed_out", "action_required":
            OperationsPalette.negative
        case "pending", "queued", "in_progress", "waiting", "requested":
            OperationsPalette.caution
        default:
            WorkspaceStyle.mutedInk
        }
    }

    private func isCurrentMonthlyExport(_ snapshot: OperationsBillingSnapshot) -> Bool {
        guard snapshot.periodLabel == "Current month · UTC" else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.isDate(snapshot.importedAt, equalTo: Date(), toGranularity: .month)
    }

    private func money(_ amount: Decimal, currency: String?) -> String {
        let style = Decimal.FormatStyle().precision(.fractionLength(2))
        if let currency { return amount.formatted(.currency(code: currency)) }
        return amount.formatted(style)
    }

    private func percentShare(_ part: Decimal, total: Decimal) -> String {
        let p = NSDecimalNumber(decimal: part).doubleValue
        let t = NSDecimalNumber(decimal: total).doubleValue
        guard t > 0 else { return "" }
        return "\(Int((p / t * 100).rounded()))%"
    }

    private func percentSaved(savings: Decimal, gross: Decimal) -> String {
        let s = abs(NSDecimalNumber(decimal: savings).doubleValue)
        let g = NSDecimalNumber(decimal: gross).doubleValue
        guard g > 0 else { return "Applied" }
        return "\(Int((s / g * 100).rounded()))% saved"
    }

    private func abbreviatedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) { return "~" + path.dropFirst(home.count) }
        return path
    }

    private func isGemini(_ row: OperationsBillingRow) -> Bool {
        [row.sku, row.service].compactMap { $0 }.contains { value in
            value.range(of: #"(?i)\bgemini\b"#, options: .regularExpression) != nil
        }
    }

    private func button(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 11.5, weight: .medium))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
        }
        .buttonStyle(WorkspaceButton(restingFill: true))
        .disabled(model.busy)
    }

    private func pick(folder: Bool, then: @escaping @MainActor (URL) -> Void) {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folder
        panel.canChooseFiles = !folder
        panel.allowsMultipleSelection = false
        panel.prompt = folder ? "Choose" : "Import"
        if !folder { panel.allowedContentTypes = [.commaSeparatedText] }
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let url = panel.url else { return }
            Task { @MainActor in then(url) }
        }
    }
}
