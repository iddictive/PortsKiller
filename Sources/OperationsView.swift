import AppKit
import SwiftUI
import UniformTypeIdentifiers

private typealias OperationsState<Value> = SwiftUI.State<Value>

@MainActor
final class OperationsModel: ObservableObject {
    @Published private(set) var billing: OperationsBillingSnapshot?
    @Published private(set) var focusBilling: OperationsFocusCostSnapshot?
    @Published private(set) var workspace: OperationsWorkspaceSnapshot?
    @Published private(set) var repository: OperationsRepositorySnapshot?
    @Published private(set) var github: OperationsGitHubSnapshot?
    @Published private(set) var providerReports: [OperationsCostProvider: OperationsProviderCostSnapshot] = [:]
    @Published private(set) var providerErrors: [OperationsCostProvider: String] = [:]
    @Published var spendingConfig: SpendingConfiguration = SpendingConfiguration()
    @Published var openSpendingCatalogRequest = 0
    @Published private(set) var cloudProjects: [OperationsCloudProject]?
    @Published private(set) var cloudAccount: OperationsCloudAccount?
    @Published private(set) var cloudSDKInstalled: Bool = OperationsCloudSource.isSDKInstalled()
    @Published private(set) var signingInCloud = false
    @Published private(set) var discoveringBillingTables = false
    @Published private(set) var didSearchBillingTables = false
    @Published private(set) var discoveredBillingTables: [String] = []
    @Published private(set) var lastRefreshWasExport = false

    func requestOpenSpendingCatalog() {
        openSpendingCatalogRequest &+= 1
    }

    func refreshCloudAccountStatus() {
        cloudSDKInstalled = OperationsCloudSource.isSDKInstalled()
        guard cloudSDKInstalled else {
            cloudAccount = nil
            return
        }
        Task {
            if let accounts = try? await OperationsCloudSource.authAccounts() {
                self.cloudAccount = accounts.first(where: \.isActive) ?? accounts.first
            }
            if self.cloudAccount != nil, self.cloudProjects == nil {
                self.cloudProjects = try? await OperationsCloudSource.connectedProjects()
            }
        }
    }

    func signInToGoogleCloud() {
        guard !signingInCloud else { return }
        let switching = cloudAccount != nil
        signingInCloud = true
        issue = nil
        Task {
            defer { signingInCloud = false }
            do {
                try await OperationsCloudSource.signInWithGoogle(force: switching)
                let accounts = try await OperationsCloudSource.authAccounts()
                self.cloudAccount = accounts.first(where: \.isActive) ?? accounts.first
                self.cloudProjects = try? await OperationsCloudSource.connectedProjects()
                if let projects = self.cloudProjects, !projects.isEmpty {
                    self.discoverGoogleBillingTables()
                }
            } catch {
                self.issue = error.localizedDescription
            }
        }
    }

    func discoverGoogleBillingTables() {
        guard !discoveringBillingTables else { return }
        discoveringBillingTables = true
        Task {
            defer { discoveringBillingTables = false }
            let projects: [OperationsCloudProject]
            if let existing = self.cloudProjects {
                projects = existing
            } else if let fetched = try? await OperationsCloudSource.connectedProjects() {
                self.cloudProjects = fetched
                projects = fetched
            } else {
                return
            }
            self.discoveredBillingTables = await OperationsCloudSource.discoverBillingTables(in: projects)
            self.didSearchBillingTables = true
        }
    }
    @Published private(set) var busy = false
    @Published private(set) var issue: String?
    private var loaded = false

    var activeConfiguredProviders: [OperationsCostProvider] {
        OperationsCostProvider.allCases.filter {
            spendingConfig.isEnabled($0) || OperationsProviderCosts.configured($0) || providerReports[$0] != nil
        }
    }

    private static func savedReport(_ file: String = "report.json") throws -> URL {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        return root.appendingPathComponent("PortsKiller/Operations").appendingPathComponent(file)
    }

    func loadSaved() {
        guard !loaded else { return }
        loaded = true
        spendingConfig = SpendingConfiguration.load()
        let cached = SpendingConfiguration.loadCachedReports()
        if !cached.isEmpty {
            providerReports.merge(cached) { current, _ in current }
        }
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

    func autoCheckCloudIfNeeded() {
        guard cloudProjects == nil, !busy else { return }
        Task {
            if let projects = try? await OperationsCloudSource.connectedProjects() {
                self.cloudProjects = projects
            }
        }
    }

    func refreshExport(_ table: String) {
        perform {
            self.store(try await OperationsCloudSource.queryExport(table), fromExport: true)
        }
    }

    func inspectRepository(_ url: URL, loadGitHub: Bool = false) {
        perform {
            let current = try await OperationsWorkspaceSource.read(at: url)
            let details = try await OperationsRepositorySource.read(at: current.root)
            if self.repository?.root != details.root || self.repository?.remote != details.remote {
                self.github = nil
            }
            self.workspace = current
            self.repository = details
            if loadGitHub, let remote = details.remote, remote.provider == .github {
                self.github = try? await OperationsGitHubSource.read(for: remote)
            }
        }
    }

    func refreshGitHub() {
        guard let remote = repository?.remote, remote.provider == .github else { return }
        perform { self.github = try await OperationsGitHubSource.read(for: remote) }
    }

    func refreshProvider(_ provider: OperationsCostProvider, token: String? = nil) {
        let scope = spendingConfig.scopeID(for: provider)
        perform {
            do {
                let snapshot = try await OperationsProviderCosts.fetch(provider, token: token, scopeID: scope)
                self.providerReports[provider] = snapshot
                self.providerErrors[provider] = nil
                self.spendingConfig.setEnabled(true, for: provider)
                try? self.spendingConfig.save()
                try? SpendingConfiguration.saveCachedReports(self.providerReports)
            } catch {
                self.providerErrors[provider] = error.localizedDescription
                throw error
            }
        }
    }

    func connectProvider(
        _ provider: OperationsCostProvider,
        token: String?,
        saveToKeychain: Bool,
        scopeID: String?,
        monthlyBudget: Decimal?
    ) {
        if let token, !token.isEmpty, saveToKeychain {
            OperationsKeychain.saveToken(token, for: provider)
        }
        spendingConfig.setScopeID(scopeID, for: provider)
        spendingConfig.setBudget(monthlyBudget, for: provider)
        spendingConfig.setEnabled(true, for: provider)
        try? spendingConfig.save()
        refreshProvider(provider, token: saveToKeychain ? nil : token)
    }

    func disconnectProvider(_ provider: OperationsCostProvider) {
        OperationsKeychain.deleteToken(for: provider)
        spendingConfig.setEnabled(false, for: provider)
        spendingConfig.setScopeID(nil, for: provider)
        spendingConfig.setBudget(nil, for: provider)
        providerReports.removeValue(forKey: provider)
        providerErrors.removeValue(forKey: provider)
        try? spendingConfig.save()
        try? SpendingConfiguration.saveCachedReports(providerReports)
    }

    func refreshAllConfiguredProviders() {
        let targets = activeConfiguredProviders
        guard !targets.isEmpty, !busy else { return }
        busy = true
        issue = nil
        let scopes = spendingConfig.scopeIDs
        Task {
            defer { busy = false }
            let results = await withTaskGroup(of: (OperationsCostProvider, Result<OperationsProviderCostSnapshot, Error>).self) { group in
                for provider in targets {
                    let scope = scopes[provider.rawValue]
                    group.addTask {
                        do {
                            let snap = try await OperationsProviderCosts.fetch(provider, token: nil, scopeID: scope)
                            return (provider, .success(snap))
                        } catch {
                            return (provider, .failure(error))
                        }
                    }
                }
                var collected: [(OperationsCostProvider, Result<OperationsProviderCostSnapshot, Error>)] = []
                for await item in group { collected.append(item) }
                return collected
            }
            for (provider, outcome) in results {
                switch outcome {
                case let .success(snap):
                    self.providerReports[provider] = snap
                    self.providerErrors[provider] = nil
                case let .failure(error):
                    self.providerErrors[provider] = error.localizedDescription
                }
            }
            try? SpendingConfiguration.saveCachedReports(self.providerReports)
        }
    }

    func addSubscription(_ subscription: SpendingSubscription) {
        spendingConfig.subscriptions.append(subscription)
        try? spendingConfig.save()
    }

    func toggleSubscription(id: UUID) {
        guard let idx = spendingConfig.subscriptions.firstIndex(where: { $0.id == id }) else { return }
        spendingConfig.subscriptions[idx].isEnabled.toggle()
        try? spendingConfig.save()
    }

    func removeSubscription(id: UUID) {
        spendingConfig.subscriptions.removeAll { $0.id == id }
        try? spendingConfig.save()
    }

    #if DEBUG
    func seedForTesting(
        billing: OperationsBillingSnapshot? = nil,
        focusBilling: OperationsFocusCostSnapshot? = nil,
        workspace: OperationsWorkspaceSnapshot? = nil,
        repository: OperationsRepositorySnapshot? = nil,
        github: OperationsGitHubSnapshot? = nil,
        providerReports: [OperationsCostProvider: OperationsProviderCostSnapshot] = [:],
        spendingConfig: SpendingConfiguration = SpendingConfiguration(),
        cloudProjects: [OperationsCloudProject]? = nil,
        cloudAccount: OperationsCloudAccount? = nil,
        cloudSDKInstalled: Bool = true,
        discoveredBillingTables: [String] = [],
        didSearchBillingTables: Bool = false,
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
        self.spendingConfig = spendingConfig
        self.cloudProjects = cloudProjects
        self.cloudAccount = cloudAccount
        self.cloudSDKInstalled = cloudSDKInstalled
        self.discoveredBillingTables = discoveredBillingTables
        self.didSearchBillingTables = didSearchBillingTables
        self.lastRefreshWasExport = lastRefreshWasExport
        self.issue = issue
    }
    #endif
}

struct OperationsView: View {
    enum Section: String, CaseIterable, Identifiable {
        case workspace = "Workspace"
        case spending = "Spending"

        var id: Self { self }
    }

    @ObservedObject var model: OperationsModel
    @EnvironmentObject private var appModel: AppModel
    @Binding var section: Section
    var openRuntimeSection: (ProcessViewMode) -> Void
    @OperationsState private var providerToConnect: OperationsCostProvider?
    @OperationsState private var providerToken = ""
    @OperationsState private var saveProviderToken = true
    @OperationsState private var didAutoCheckCloud = false
    @AppStorage("operations.billingExportTable") private var exportTable = ""
    @AppStorage("operations.excludeGemini") private var excludeGemini = false
    @AppStorage("operations.monthlyBudget") private var budget = ""
    @AppStorage("operations.selectedWorkspacePath") private var selectedWorkspacePath = ""
    @OperationsState private var showConnection = false

    init(
        model: OperationsModel,
        section: Binding<Section>,
        openRuntimeSection: @escaping (ProcessViewMode) -> Void
    ) {
        self.model = model
        _section = section
        self.openRuntimeSection = openRuntimeSection
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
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
        .accessibilityIdentifier("workspace.operations")
        .onAppear {
            model.loadSaved()
            if let requested = appModel.requestedWorkspaceURL {
                appModel.requestedWorkspaceURL = nil
                model.inspectRepository(requested, loadGitHub: true)
            } else {
                autoRestoreWorkspaceIfNeeded()
            }
            if section == .spending && !didAutoCheckCloud {
                didAutoCheckCloud = true
                model.autoCheckCloudIfNeeded()
            }
        }
        .onChange(of: appModel.requestedWorkspaceURL) { requested in
            guard let requested else { return }
            appModel.requestedWorkspaceURL = nil
            section = .workspace
            model.inspectRepository(requested, loadGitHub: true)
        }
        .onChange(of: section) { next in
            if next == .spending && !didAutoCheckCloud {
                didAutoCheckCloud = true
                model.autoCheckCloudIfNeeded()
            }
        }
        .onChange(of: model.workspace?.root) { root in
            if let path = root?.path, !path.isEmpty {
                selectedWorkspacePath = path
            }
        }
        .sheet(item: $providerToConnect, onDismiss: { providerToken = "" }) { provider in
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(provider.title).font(.headline)
                    Spacer()
                    Link(destination: provider.tokenPortalURL) {
                        HStack(spacing: 4) {
                            Text("Get token")
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .font(.system(size: 12, weight: .medium))
                    }
                }
                WorkspaceSecureField(placeholder: provider.credentialHint, text: $providerToken, height: 34)
                HStack(spacing: 10) {
                    Text("Save token in macOS Keychain")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.ink)
                    Spacer()
                    Toggle("", isOn: $saveProviderToken)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                Text(saveProviderToken
                     ? "Stored locally in your macOS Login Keychain for future refreshes."
                     : "Used once to read this provider’s costs. Not saved.")
                    .font(.caption).foregroundStyle(WorkspaceStyle.mutedInk)
                HStack {
                    if OperationsKeychain.hasSavedToken(for: provider) {
                        Button("Remove saved", role: .destructive) {
                            OperationsKeychain.deleteToken(for: provider)
                            providerToConnect = nil
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.negative)
                        .buttonStyle(WorkspaceButton(restingFill: true))
                    }
                    Spacer()
                    Button("Cancel") { providerToConnect = nil }
                        .keyboardShortcut(.cancelAction)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .buttonStyle(WorkspaceButton(restingFill: true))
                    Button("Read costs") {
                        let token = providerToken.trimmingCharacters(in: .whitespacesAndNewlines)
                        if saveProviderToken {
                            OperationsKeychain.saveToken(token, for: provider)
                        }
                        providerToken = ""
                        providerToConnect = nil
                        model.refreshProvider(provider, token: token)
                    }
                    .keyboardShortcut(.defaultAction)
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                    .buttonStyle(WorkspacePrimaryButton())
                    .disabled(providerToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.padding(WorkspaceStyle.gutter).frame(width: 390)
        }
    }

    // MARK: - Primitives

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
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            WorkspaceStyle.caution.opacity(0.10),
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("operations.read-status")
    }

    private func card<Content: View>(padding: CGFloat = 16, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            content()
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
        )
    }

    private func sectionLabel(_ title: String, subtitle: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.ink)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(verbatim: subtitle)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                    .lineLimit(1)
            }
        }
    }

    private func kpiWell(
        label: String,
        value: String,
        detail: String? = nil,
        size: CGFloat = 22,
        tone: Color = WorkspaceStyle.ink
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .lineLimit(1)
            Text(verbatim: value)
                .font(.system(size: size, weight: .semibold).monospacedDigit())
                .tracking(-0.35)
                .foregroundStyle(tone)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if let detail {
                Text(verbatim: detail)
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.top, 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var verticalMetricDivider: some View {
        Rectangle()
            .fill(WorkspaceStyle.hairline)
            .frame(width: 0.5)
            .padding(.vertical, 4)
            .accessibilityHidden(true)
    }

    // MARK: - Spending

    private var spendingSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            billingSection
            otherProviders
            focusSection
        }
    }

    private var billingSection: some View {
        card {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("Google Cloud")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.ink)
                            .accessibilityAddTraits(.isHeader)
                        if let projects = model.cloudProjects {
                            Text("\(projects.count) \(projects.count == 1 ? "project" : "projects") connected")
                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                                .foregroundStyle(WorkspaceStyle.positive)
                                .accessibilityLabel("Google CLI signed in, \(projects.count) visible projects")
                        }
                    }

                    if let billing = model.billing {
                        let source = model.lastRefreshWasExport ? "Billing export" : "Local snapshot"
                        Text("\(source), \(billing.importedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    if !exportTable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        actionButton("Refresh", "arrow.clockwise") {
                            model.refreshExport(exportTable.trimmingCharacters(in: .whitespacesAndNewlines))
                        }
                    }
                    actionButton("Import CSV", "square.and.arrow.down") { pick(folder: false, then: model.importReport) }
                    Menu {
                        Button("Check Google sign-in") { model.connectCloud() }
                        Button("Existing BigQuery export…") { showConnection = true }
                        Link("Billing reports in Google Cloud", destination: URL(string: "https://console.cloud.google.com/billing")!)
                        if model.billing != nil { Button("Forget local snapshot", role: .destructive) { model.forgetBilling() } }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .frame(width: 28, height: 28)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .background(
                        WorkspaceStyle.control,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .accessibilityLabel("Google Cloud options")
                }
            }

            if let snapshot = model.billing {
                report(snapshot)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.cloudProjects != nil ? "Google Cloud CLI connected" : "No spending data yet")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.ink)
                    Text("Import a Billing Reports CSV grouped by SKU, or point to an existing BigQuery billing export.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        actionButton("BigQuery export…", "cylinder") { showConnection = true }
                        Link(destination: URL(string: "https://console.cloud.google.com/billing")!) {
                            HStack(spacing: 4) {
                                Text("Billing console")
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(
                                WorkspaceStyle.control,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                        }
                    }
                    .padding(.top, 2)
                }
                .padding(.vertical, 2)
            }
        }
        .sheet(isPresented: $showConnection) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Existing billing export").font(.headline)
                Text("Use an existing standard billing export. PortsKiller uses the local Google CLI sign-in and doesn’t create tables or save access tokens. A query is limited to 256 MiB and may count toward BigQuery usage.")
                    .font(.callout).foregroundStyle(WorkspaceStyle.mutedInk).fixedSize(horizontal: false, vertical: true)
                WorkspaceTextField(
                    placeholder: "project.dataset.table",
                    text: $exportTable,
                    symbol: "cylinder",
                    monospaced: true,
                    height: 34,
                    identifier: "operations.export-table"
                )
                HStack {
                    Spacer()
                    Button("Done") { showConnection = false }
                        .keyboardShortcut(.cancelAction)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .buttonStyle(WorkspaceButton(restingFill: true))
                    Button("Read this month") {
                        showConnection = false
                        model.refreshExport(exportTable.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    .keyboardShortcut(.defaultAction)
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                    .buttonStyle(WorkspacePrimaryButton())
                    .disabled(exportTable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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

        return VStack(alignment: .leading, spacing: 14) {
            WorkspaceSeparator()
            HStack(spacing: 16) {
                kpiWell(
                    label: "Before credits",
                    value: money(gross, currency: snapshot.currency),
                    detail: cleanPeriodLabel(snapshot.periodLabel) ?? "Period not supplied"
                )
                verticalMetricDivider
                kpiWell(
                    label: "After credits",
                    value: money(net, currency: snapshot.currency),
                    detail: model.lastRefreshWasExport ? "Billing export" : "Local snapshot"
                )
                if savings != .zero {
                    verticalMetricDivider
                    kpiWell(
                        label: "Credits",
                        value: money(savings, currency: snapshot.currency),
                        detail: gross > .zero ? percentSaved(savings: savings, gross: gross) : "Applied",
                        tone: savings < .zero ? WorkspaceStyle.positive : WorkspaceStyle.ink
                    )
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            WorkspaceSeparator()

            if snapshot.currency == nil {
                Text("Source did not specify currency.")
                    .font(.caption)
                    .foregroundStyle(WorkspaceStyle.caution)
            }

            if canFilter || showsBudget {
                HStack(alignment: .center, spacing: 14) {
                    if canFilter {
                        HStack(spacing: 8) {
                            Toggle("", isOn: $excludeGemini)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .accessibilityLabel("Exclude identified Gemini charges")
                            Text("Exclude identified Gemini charges")
                                .font(.system(size: 12))
                                .foregroundStyle(WorkspaceStyle.inkPrimary)
                        }
                        .help("Only rows explicitly named Gemini are excluded. Other Vertex AI charges stay visible.")
                    }
                    Spacer(minLength: 8)
                    if let currency = snapshot.currency, showsBudget {
                        budgetControl(currency: currency, gross: gross)
                    }
                }
                .padding(.vertical, 2)
            }

            if groups.isEmpty {
                Text("The selected report contains no charge rows.")
                    .font(.callout)
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Top charges")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                        Spacer()
                        Text("Gross")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                    }

                    VStack(spacing: 10) {
                        ForEach(Array(groups.prefix(8)), id: \.label) { item in
                            let value = abs(NSDecimalNumber(decimal: item.gross).doubleValue)
                            let share = maxGross > 0 ? min(max(value / maxGross, 0.03), 1.0) : 0
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 10) {
                                    Text(verbatim: item.label)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 8)
                                    if gross > .zero && item.gross >= .zero {
                                        Text(verbatim: percentShare(item.gross, total: gross))
                                            .font(.system(size: 11.5).monospacedDigit())
                                            .foregroundStyle(WorkspaceStyle.subtleInk)
                                    }
                                    Text(verbatim: money(item.gross, currency: snapshot.currency))
                                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                                        .foregroundStyle(WorkspaceStyle.ink)
                                        .frame(minWidth: 74, alignment: .trailing)
                                }
                                GeometryReader { proxy in
                                    ZStack(alignment: .leading) {
                                        Capsule(style: .continuous)
                                            .fill(WorkspaceStyle.track)
                                        Capsule(style: .continuous)
                                            .fill(WorkspaceStyle.barFill)
                                            .frame(width: max(5, proxy.size.width * share))
                                    }
                                }
                                .frame(height: 4)
                                .accessibilityHidden(true)
                            }
                        }
                    }

                    if groups.count > 8 {
                        Text("\(groups.count - 8) smaller groups included in the total.")
                            .font(.caption)
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func budgetControl(currency: String, gross: Decimal) -> some View {
        HStack(spacing: 8) {
            Text("Budget")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(WorkspaceStyle.mutedInk)
            TextField(currency, text: $budget)
                .textFieldStyle(.plain)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(WorkspaceStyle.ink)
                .frame(width: 66)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    WorkspaceStyle.surfaceWell,
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .accessibilityIdentifier("operations.budget")
            if let amount = Decimal(string: budget, locale: .current), amount > 0 {
                let over = gross > amount
                Text("\(money(abs(gross - amount), currency: currency)) \(over ? "over" : "left")")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(over ? WorkspaceStyle.negative : WorkspaceStyle.positive)
                    .lineLimit(1)
            }
        }
    }

    private var otherProviders: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(OperationsCostProvider.allCases) { provider in
                providerCard(provider)
            }
        }
    }

    private func providerCard(_ provider: OperationsCostProvider) -> some View {
        let report = model.providerReports[provider]
        let hasSaved = OperationsProviderCosts.configured(provider)
        return card(padding: 16) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)
                    if hasSaved && report == nil {
                        Text("Token saved")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.positive)
                    }
                }
                Spacer(minLength: 6)
                if hasSaved {
                    actionButton("Refresh", "arrow.clockwise") { model.refreshProvider(provider) }
                } else {
                    actionButton("Connect", "key") { providerToConnect = provider }
                }
            }
            if let report {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: money(report.amount, currency: report.currency))
                        .font(.system(size: 24, weight: .semibold).monospacedDigit())
                        .tracking(-0.4)
                        .foregroundStyle(WorkspaceStyle.ink)
                    Text("Reported \(report.asOf.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                        .lineLimit(1)
                }
            } else {
                HStack(spacing: 8) {
                    Text(provider.credentialHint)
                        .font(.system(size: 12))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Link(destination: provider.tokenPortalURL) {
                        HStack(spacing: 3) {
                            Text("Get token")
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private var focusSection: some View {
        card(padding: 16) {
            HStack(spacing: 8) {
                sectionLabel("FOCUS reports")
                Spacer(minLength: 8)
                actionButton("Import CSV", "square.and.arrow.down") { pick(folder: false, then: model.importFocusReport) }
                if model.focusBilling != nil {
                    Menu {
                        Button("Forget local snapshot", role: .destructive) { model.forgetFocusReport() }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .frame(width: 28, height: 28)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .background(
                        WorkspaceStyle.control,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .accessibilityLabel("FOCUS report options")
                }
            }
            if let report = model.focusBilling {
                let style = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: TimeZone(secondsFromGMT: 0)!)
                WorkspaceSeparator()
                HStack(spacing: 16) {
                    kpiWell(label: "Billed in file", value: money(report.billedCost, currency: report.currency), size: 20)
                    verticalMetricDivider
                    kpiWell(label: "Effective in file", value: money(report.effectiveCost, currency: report.currency), size: 20)
                }
                .fixedSize(horizontal: false, vertical: true)
                WorkspaceSeparator()
                HStack(spacing: 12) {
                    Text("\(report.periodStart.formatted(style)) – \(report.periodEnd.formatted(style)) UTC (end exclusive)")
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(report.providers.isEmpty ? "FOCUS CSV (\(report.rowCount) rows)" : report.providers.joined(separator: ", "))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .lineLimit(1)
                }
                .font(.system(size: 11.5).monospacedDigit())
            } else {
                Text("Read one billing period and currency from a FOCUS cost CSV. No account connection required.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Workspace

    private var workspaceSection: some View {
        VStack(alignment: .leading, spacing: 14) {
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
        card(padding: 20) {
            HStack(alignment: .top, spacing: 14) {
                WorkspaceIconSlot(symbol: "folder", size: 36, iconSize: 16, cornerRadius: 10)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Inspect a local repository")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)
                    Text("See local Git changes and compare with the last fetched upstream. Nothing is pushed or fetched here.")
                        .font(.system(size: 12.5))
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
            : "\(state.staged) staged, \(state.unstaged) unstaged, \(state.untracked) new"
        let upstreamValue: String = {
            if let ahead = state.ahead, let behind = state.behind {
                return "↑\(ahead)  ↓\(behind)"
            }
            return "—"
        }()
        let upstreamDetail = state.upstream ?? "No local upstream"

        return card {
            HStack(spacing: 12) {
                WorkspaceIconSlot(
                    symbol: "chevron.left.forwardslash.chevron.right",
                    size: 34,
                    iconSize: 13.5,
                    tint: WorkspaceStyle.inkPrimary,
                    cornerRadius: 9
                )

                VStack(alignment: .leading, spacing: 3) {
                    repositoryTitleMenu(state.root.lastPathComponent)
                    HStack(spacing: 10) {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.triangle.branch")
                                .font(.system(size: 10, weight: .medium))
                            Text(verbatim: state.branch ?? "Detached HEAD")
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        }
                        .foregroundStyle(WorkspaceStyle.mutedInk)

                        Text(verbatim: abbreviatedPath(state.root.path))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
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
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(
                                WorkspaceStyle.control,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                        }
                        .help(remote.slug)
                    }
                    Button { model.inspectRepository(state.root) } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 8))
                    .disabled(model.busy)
                    .accessibilityLabel("Recheck workspace")
                    .help("Recheck workspace")
                }
            }

            WorkspaceSeparator()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    kpiWell(
                        label: "Local changes",
                        value: localTotal == 0 ? "Clean" : "\(localTotal) files",
                        detail: localDetail,
                        size: 21,
                        tone: localTotal == 0 ? WorkspaceStyle.positive : WorkspaceStyle.caution
                    )
                    verticalMetricDivider
                    kpiWell(
                        label: "Upstream",
                        value: upstreamValue,
                        detail: upstreamDetail,
                        size: 21,
                        tone: state.upstream == nil ? WorkspaceStyle.mutedInk : WorkspaceStyle.ink
                    )
                    if state.conflicted > 0 {
                        verticalMetricDivider
                        kpiWell(
                            label: "Conflicts",
                            value: String(state.conflicted),
                            detail: "Resolve before merge",
                            size: 21,
                            tone: WorkspaceStyle.negative
                        )
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 10) {
                    kpiWell(
                        label: "Local changes",
                        value: localTotal == 0 ? "Clean" : "\(localTotal) files",
                        detail: localDetail,
                        size: 21,
                        tone: localTotal == 0 ? WorkspaceStyle.positive : WorkspaceStyle.caution
                    )
                    WorkspaceSeparator()
                    kpiWell(
                        label: "Upstream",
                        value: upstreamValue,
                        detail: upstreamDetail,
                        size: 21,
                        tone: state.upstream == nil ? WorkspaceStyle.mutedInk : WorkspaceStyle.ink
                    )
                    if state.conflicted > 0 {
                        WorkspaceSeparator()
                        kpiWell(
                            label: "Conflicts",
                            value: String(state.conflicted),
                            detail: "Resolve before merge",
                            size: 21,
                            tone: WorkspaceStyle.negative
                        )
                    }
                }
            }
        }
    }

    private var discoveredRepositories: [(name: String, url: URL)] {
        var seen = Set<String>()
        var results: [(name: String, url: URL)] = []
        for ws in appModel.graphSnapshot.workspaces {
            let url = URL(fileURLWithPath: ws.rootPath, isDirectory: true).standardizedFileURL
            if seen.insert(url.path).inserted {
                let portSuffix = ws.ports.first.map { " (:\($0))" } ?? ""
                results.append((ws.name + portSuffix, url))
            }
        }
        for project in appModel.projects {
            let url = URL(fileURLWithPath: project.cwd, isDirectory: true).standardizedFileURL
            if seen.insert(url.path).inserted {
                results.append((project.name, url))
            }
        }
        let anchorPath = model.workspace?.root.path ?? selectedWorkspacePath
        if !anchorPath.isEmpty {
            let parent = URL(fileURLWithPath: anchorPath, isDirectory: true).deletingLastPathComponent()
            let fm = FileManager.default
            if let children = try? fm.contentsOfDirectory(
                at: parent,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                let repos = children
                    .filter { fm.fileExists(atPath: $0.appendingPathComponent(".git").path) }
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                for repo in repos.prefix(24) {
                    let standardized = repo.standardizedFileURL
                    if seen.insert(standardized.path).inserted {
                        results.append((standardized.lastPathComponent, standardized))
                    }
                }
            }
        }
        return results
    }

    private func autoRestoreWorkspaceIfNeeded() {
        if model.workspace == nil {
            let candidate = !selectedWorkspacePath.isEmpty ? selectedWorkspacePath : (appModel.projects.first?.cwd ?? "")
            if !candidate.isEmpty {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDir), isDir.boolValue {
                    model.inspectRepository(URL(fileURLWithPath: candidate, isDirectory: true), loadGitHub: true)
                }
            }
        }
        if appModel.operationsListenerObservation == nil, !appModel.isOperationsRuntimeRefreshing {
            appModel.refreshOperationsRuntime()
        }
    }

    private func repositoryTitleMenu(_ title: String) -> some View {
        let repos = discoveredRepositories
        return Menu {
            ForEach(repos, id: \.url.path) { repo in
                Button(repo.name) { model.inspectRepository(repo.url, loadGitHub: true) }
            }
            if !repos.isEmpty { Divider() }
            Button("Choose folder…") { pick(folder: true) { model.inspectRepository($0, loadGitHub: true) } }
        } label: {
            HStack(spacing: 6) {
                Text(verbatim: title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(model.busy)
        .help("Switch repository")
        .accessibilityLabel("Repository \(title), switch project")
    }

    private func projectMenu(label: String) -> some View {
        let repos = discoveredRepositories
        return Menu {
            ForEach(repos, id: \.url.path) { repo in
                Button(repo.name) { model.inspectRepository(repo.url, loadGitHub: true) }
            }
            if !repos.isEmpty { Divider() }
            Button("Choose folder…") { pick(folder: true) { model.inspectRepository($0, loadGitHub: true) } }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "folder")
                    .font(.system(size: 11, weight: .medium))
                Text(label)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(WorkspaceStyle.inkPrimary)
            .padding(.horizontal, 10)
            .frame(height: 28)
        }
        .menuStyle(.button)
        .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 8))
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(model.busy)
    }

    private func runtimeCard(_ root: URL) -> some View {
        let listeners = appModel.operationsListenerObservation
        let runtime = OperationsRuntimeSource.snapshot(root: root, listeners: listeners ?? [], agents: appModel.agentActivities)
        let totalCount = runtime.listeners.count + runtime.agents.count
        let portsWord = runtime.listeners.count == 1 ? "port" : "ports"
        let agentsWord = runtime.agents.count == 1 ? "agent" : "agents"
        let countLabel: String? = listeners == nil ? nil : "\(runtime.listeners.count) \(portsWord), \(runtime.agents.count) \(agentsWord)"

        return card {
            HStack(spacing: 6) {
                sectionLabel("Local runtime", subtitle: countLabel)
                Spacer(minLength: 8)
                if appModel.isOperationsRuntimeRefreshing {
                    ProgressView().controlSize(.small).accessibilityLabel("Scanning this Mac")
                } else {
                    actionButton("Scan", "arrow.clockwise") { appModel.refreshOperationsRuntime() }
                }
                actionButton("Ports", "network") { openRuntimeSection(.all) }
                actionButton("Agents", "terminal") { openRuntimeSection(.agents) }
            }

            if listeners == nil {
                Text("Scan this Mac to match listeners and agent commands to the project.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            } else if totalCount == 0 {
                Text("No project listeners in the last scan.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(runtime.listeners) { listener in
                        HStack(spacing: 10) {
                            WorkspaceIconSlot(
                                symbol: "network",
                                size: 26,
                                iconSize: 11.5,
                                tint: WorkspaceStyle.positive,
                                cornerRadius: 7
                            )
                            Button {
                                appModel.navigateToProcess(pid: listener.pid)
                                openRuntimeSection(.activity)
                            } label: {
                                Text(verbatim: listener.name)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(WorkspaceStyle.ink)
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain)
                            .help("Show PID \(listener.pid) in process tree")
                            if !listener.framework.isEmpty {
                                Text(verbatim: listener.framework)
                                    .font(.system(size: 12))
                                    .foregroundStyle(WorkspaceStyle.mutedInk)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            PortJumpChip(port: listener.port) {
                                appModel.navigateToPort(listener.port)
                                openRuntimeSection(.all)
                            }
                            Text(verbatim: "PID \(listener.pid)")
                                .font(.system(size: 11.5, design: .monospaced).monospacedDigit())
                                .foregroundStyle(WorkspaceStyle.subtleInk)
                                .frame(minWidth: 74, alignment: .trailing)
                        }
                        .padding(.vertical, 3)
                    }

                    ForEach(runtime.agents) { agent in
                        HStack(spacing: 10) {
                            WorkspaceIconSlot(
                                symbol: "terminal",
                                size: 26,
                                iconSize: 11.5,
                                tint: WorkspaceStyle.inkPrimary,
                                cornerRadius: 7
                            )
                            Button {
                                appModel.navigateToProcess(pid: agent.pid)
                                openRuntimeSection(.activity)
                            } label: {
                                Text(verbatim: agent.name)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(WorkspaceStyle.ink)
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain)
                            .help("Show PID \(agent.pid) in process tree")
                            if let provider = agent.provider {
                                Text(provider.title)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(WorkspaceStyle.mutedInk)
                            }
                            Spacer(minLength: 8)
                            Text(verbatim: "PID \(agent.pid)")
                                .font(.system(size: 11.5, design: .monospaced).monospacedDigit())
                                .foregroundStyle(WorkspaceStyle.subtleInk)
                        }
                        .padding(.vertical, 3)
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
                actionButton(model.github == nil ? "Check status" : "Refresh", "arrow.clockwise") {
                    model.refreshGitHub()
                }
            }

            if let github = model.github {
                VStack(alignment: .leading, spacing: 8) {
                    if !github.deployments.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(github.deployments) { deployment in
                                let rawState = deployment.state ?? "Unknown"
                                HStack(spacing: 10) {
                                    WorkspaceIconSlot(
                                        symbol: "shippingbox",
                                        size: 26,
                                        iconSize: 11.5,
                                        tint: WorkspaceStyle.inkPrimary,
                                        cornerRadius: 7
                                    )
                                    Link(deployment.environment, destination: deployment.browserURL)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(WorkspaceStyle.ink)
                                        .lineLimit(1)
                                    Text(verbatim: deployment.ref)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(WorkspaceStyle.mutedInk)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 8)
                                    Text(verbatim: statusLabel(rawState))
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(statusColor(rawState))
                                        .lineLimit(1)
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }

                    if !github.deploymentDataAvailable {
                        Text("Deployment information is incomplete.")
                            .font(.caption)
                            .foregroundStyle(WorkspaceStyle.caution)
                    }

                    if !github.workflowRuns.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(github.workflowRuns) { run in
                                let rawState = run.conclusion ?? run.state
                                HStack(spacing: 10) {
                                    WorkspaceIconSlot(
                                        symbol: statusSymbol(rawState),
                                        size: 26,
                                        iconSize: 12,
                                        tint: statusColor(rawState),
                                        cornerRadius: 7
                                    )
                                    Link(run.workflow, destination: run.browserURL)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                                        .lineLimit(1)
                                    if let ref = run.ref {
                                        Text(verbatim: ref)
                                            .font(.system(size: 11.5, design: .monospaced))
                                            .foregroundStyle(WorkspaceStyle.subtleInk)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer(minLength: 8)
                                    Text(verbatim: statusLabel(rawState))
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(statusColor(rawState))
                                        .lineLimit(1)
                                    Text(run.updatedAt, format: .dateTime.month(.abbreviated).day())
                                        .font(.system(size: 11.5).monospacedDigit())
                                        .foregroundStyle(WorkspaceStyle.subtleInk)
                                        .frame(minWidth: 48, alignment: .trailing)
                                }
                                .padding(.vertical, 2)
                            }
                        }
                        .padding(.top, github.deployments.isEmpty ? 0 : 4)
                    }

                    if github.workflowRuns.isEmpty && github.deployments.isEmpty {
                        Text("GitHub returned no recent records.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                    }
                }
            } else {
                Text("Read recent workflows and deployments using your local GitHub CLI sign-in.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func commitsCard(_ commits: [OperationsRepositoryCommit]) -> some View {
        card {
            sectionLabel("Recent commits", subtitle: "\(commits.count)")
            VStack(alignment: .leading, spacing: 8) {
                ForEach(commits) { commit in
                    HStack(spacing: 12) {
                        Text(verbatim: commit.shortID)
                            .font(.system(size: 11.5, design: .monospaced).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                            .frame(width: 68, alignment: .leading)
                        Text(verbatim: commit.subject.isEmpty ? "(no subject)" : commit.subject)
                            .font(.system(size: 12.5))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(commit.committedAt, format: .dateTime.month(.abbreviated).day())
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                    .padding(.vertical, 1)
                }
            }
        }
    }

    // MARK: - Helpers

    private func statusLabel(_ value: String) -> String {
        value.replacingOccurrences(of: "_", with: " ").capitalized
    }

    private func statusSymbol(_ raw: String) -> String {
        switch raw.lowercased() {
        case "success", "active", "completed":
            "checkmark.circle"
        case "failure", "failed", "error", "timed_out", "action_required":
            "xmark.circle"
        case "pending", "queued", "in_progress", "waiting", "requested":
            "clock"
        default:
            "circle.dashed"
        }
    }

    private func statusColor(_ raw: String) -> Color {
        switch raw.lowercased() {
        case "success", "active", "completed":
            WorkspaceStyle.positive
        case "failure", "failed", "error", "timed_out", "action_required":
            WorkspaceStyle.negative
        case "pending", "queued", "in_progress", "waiting", "requested":
            WorkspaceStyle.caution
        default:
            WorkspaceStyle.mutedInk
        }
    }

    private func cleanPeriodLabel(_ raw: String?) -> String? {
        guard let raw else { return nil }
        if raw == "Current month · UTC" { return "Current month (UTC)" }
        let parts = WorkspaceStyle.cleanSegments(raw)
        return parts.isEmpty ? raw : parts.joined(separator: ", ")
    }

    private func isCurrentMonthlyExport(_ snapshot: OperationsBillingSnapshot) -> Bool {
        guard snapshot.periodLabel == "Current month · UTC" || snapshot.periodLabel == "Current month (UTC)" else { return false }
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

    private func actionButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .padding(.horizontal, 10)
                .frame(height: 28)
        }
        .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 8))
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
