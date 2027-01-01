import AppKit
import SwiftUI

private typealias BridgeState<Value> = SwiftUI.State<Value>

// Keep the status semantics consistent between the workspace and status menu.
enum GeminiBridgePresentation {
    static func title(for state: GeminiBridgeState) -> String {
        switch state {
        case .unknown: "Not checked"
        case .notInstalled: "Not configured"
        case .stopped: "Stopped"
        case .starting: "Starting"
        case .localOnly: "Local only"
        case .healthy: "Online"
        case .unhealthy: "Degraded"
        }
    }

    static func color(for state: GeminiBridgeState) -> Color {
        switch state {
        case .unknown, .notInstalled, .stopped: WorkspaceStyle.mutedInk
        case .starting, .localOnly: WorkspaceStyle.caution
        case .healthy: WorkspaceStyle.positive
        case .unhealthy: WorkspaceStyle.negative
        }
    }

    static func symbol(for state: GeminiBridgeState) -> String {
        switch state {
        case .unknown, .notInstalled: "questionmark.circle"
        case .stopped: "stop.circle"
        case .starting: "clock"
        case .localOnly: "exclamationmark.circle"
        case .healthy: "checkmark.circle.fill"
        case .unhealthy: "exclamationmark.triangle"
        }
    }
}

struct GeminiBridgeRefreshButton: View {
    @ObservedObject var model: GeminiBridgeModel

    var body: some View {
        Button {
            Task { await model.refresh() }
        } label: {
            Group {
                if model.isBusy || model.isRefreshing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12.5, weight: .medium))
                }
            }
            .foregroundStyle(WorkspaceStyle.mutedInk)
            .frame(width: 32, height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceButton(restingFill: true))
        .keyboardShortcut("r", modifiers: .command)
        .accessibilityLabel("Check bridge")
        .accessibilityIdentifier("gemini-bridge.refresh")
        .help("Check bridge (⌘R)")
        .disabled(model.isBusy || model.isRefreshing)
    }
}

enum GeminiBridgeSection: String, CaseIterable, Identifiable {
    case status = "Overview"
    case activity = "Clients"
    case computerUse = "Computer Use"
    case settings = "Host settings"
    case setup = "Setup"
    var id: Self { self }
}

struct GeminiBridgeView: View {
    @ObservedObject var model: GeminiBridgeModel
    let section: GeminiBridgeSection
    @Binding var configurationDraft: GeminiBridgeConfiguration?
    @Binding var configurationBaseline: GeminiBridgeConfiguration?
    let onSelectSection: (GeminiBridgeSection) -> Void

    @BridgeState private var showCustom = false
    @BridgeState private var redirectDraft = ""
    @BridgeState private var showClientActivity = false

    private var snapshot: GeminiBridgeSnapshot { model.snapshot }
    private var configurationConflict: Bool { configurationBaseline != model.configuration }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if section == .status {
                overviewContent
            } else if section == .activity {
                OWNDevicePairingView(serviceRunning: snapshot.isCanonicalInstallation && snapshot.serviceLoaded
                    && snapshot.serviceIdentityVerified && snapshot.listenerVerified == true && snapshot.localIdentityVerified,
                    showHostSettings: { onSelectSection(.settings) })
                WorkspaceSeparator()
                OWNClientPermissionsView(serviceRunning: snapshot.isCanonicalInstallation && snapshot.serviceLoaded
                    && snapshot.serviceIdentityVerified && snapshot.pid != nil
                    && snapshot.listenerVerified == true && snapshot.localIdentityVerified, onAccessChanged: { Task { await model.refresh() } })
                DisclosureGroup("Request activity", isExpanded: $showClientActivity) {
                    MCPActivityView(serviceRunning: snapshot.serviceLoaded && snapshot.serviceIdentityVerified && snapshot.pid != nil,
                                    approvedClients: snapshot.approvedClients)
                }
            } else if section == .computerUse {
                OWNComputerUseWorkspace(serviceRunning: snapshot.isCanonicalInstallation && snapshot.serviceLoaded && snapshot.serviceIdentityVerified && snapshot.listenerVerified == true && snapshot.localIdentityVerified)
            } else if section == .settings {
                settingsContent
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("workspace.gemini-bridge")
    }

    // MARK: - Overview

    private var overviewContent: some View {
        VStack(alignment: .leading, spacing: DSTokens.Space.xl) {
            connectionPipeline
            tunnelEndpointCard

            DSIntrinsicSplit(primaryMinWidth: 320, secondaryMinWidth: 230, secondaryWeight: 0.40, spacing: DSTokens.Space.lg + 2) {
                bridgeHealthCard
                quickLinksColumn
            }
        }
    }

    private struct PipelineHop: Identifiable {
        let id: String
        let title: String
        let detail: String
        let subdetail: String
        let symbol: String
        let tint: Color
    }

    private var pipelineHops: [PipelineHop] {
        let clientsValue: String = {
            guard let count = snapshot.approvedClientCount else { return "—" }
            return "\(count) approved"
        }()
        let activeSub: String = {
            if let active = snapshot.activeCallCount { return "\(active) in flight" }
            if let tokens = snapshot.activeTokenCount { return "\(tokens) active tokens · live N/A" }
            return "In-flight count N/A"
        }()
        let clientsTint: Color = (snapshot.approvedClientCount ?? 0) > 0 ? WorkspaceStyle.positive : WorkspaceStyle.mutedInk

        let funnelDetail: String = {
            if snapshot.funnelActive == true {
                return snapshot.publicHTTPStatus == 401 && snapshot.publicIdentityVerified
                    ? "HTTPS 401"
                    : (snapshot.publicHTTPStatus.map { "HTTP \($0)" } ?? "Active")
            }
            if snapshot.funnelActive == false { return "Inactive" }
            return "Unknown"
        }()
        let funnelSub: String = snapshot.publicURL == nil ? "Not configured" : (snapshot.publicIdentityVerified ? "Verified" : "Unverified")
        let funnelTint: Color = {
            if snapshot.funnelActive == true && snapshot.publicIdentityVerified && snapshot.publicHTTPStatus == 401 {
                return WorkspaceStyle.positive
            }
            if snapshot.funnelActive == false { return WorkspaceStyle.caution }
            return snapshot.publicHTTPStatus == nil ? WorkspaceStyle.mutedInk : WorkspaceStyle.negative
        }()

        let workerDetail: String = {
            if let pid = snapshot.pid { return "MCP \(pid)" }
            if snapshot.serviceLoaded { return snapshot.serviceIdentityVerified ? "Starting" : "Unverified" }
            return snapshot.installationPresent ? "Stopped" : "Missing"
        }()
        let workerSub: String = {
            if let launch = snapshot.launchPID, launch != snapshot.pid { return "Worker \(launch)" }
            return snapshot.isCanonicalInstallation ? "OWN worker" : (snapshot.installationPresent ? "Legacy install" : "Not installed")
        }()
        let workerTint: Color = {
            if snapshot.pid != nil && snapshot.serviceIdentityVerified { return WorkspaceStyle.positive }
            if snapshot.serviceLoaded && !snapshot.serviceIdentityVerified { return WorkspaceStyle.negative }
            if snapshot.serviceLoaded { return WorkspaceStyle.caution }
            return WorkspaceStyle.mutedInk
        }()

        let toolsDetail: String = {
            guard let code = snapshot.localHTTPStatus else { return "Unreachable" }
            if code == 401 && snapshot.localIdentityVerified && snapshot.listenerVerified == true {
                return "127.0.0.1:8787"
            }
            return "HTTP \(code)"
        }()
        let toolsSub: String = {
            if snapshot.discoveryVerified && snapshot.discoveryHTTPStatus == 200 {
                return "OAuth 200 · Ready"
            }
            if snapshot.localIdentityVerified && snapshot.listenerVerified == true {
                return "Local protected"
            }
            return "Awaiting check"
        }()
        let toolsTint: Color = {
            if snapshot.listenerVerified == true && snapshot.localHTTPStatus == 401 && snapshot.localIdentityVerified {
                return WorkspaceStyle.positive
            }
            if snapshot.localHTTPStatus != nil { return WorkspaceStyle.caution }
            return WorkspaceStyle.mutedInk
        }()

        return [
            PipelineHop(id: "clients", title: "Clients", detail: clientsValue, subdetail: activeSub, symbol: "person.2", tint: clientsTint),
            PipelineHop(id: "funnel", title: "Tailscale Funnel", detail: funnelDetail, subdetail: funnelSub, symbol: "globe", tint: funnelTint),
            PipelineHop(id: "worker", title: "OWN Worker", detail: workerDetail, subdetail: workerSub, symbol: "cpu", tint: workerTint),
            PipelineHop(id: "tools", title: "Tools", detail: toolsDetail, subdetail: toolsSub, symbol: "wrench.and.screwdriver", tint: toolsTint)
        ]
    }

    private var connectionPipeline: some View {
        let hops = pipelineHops
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("Connection Pipeline")
                Spacer(minLength: 4)
                Text("Live hop status")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    ForEach(Array(hops.enumerated()), id: \.element.id) { index, hop in
                        pipelineNode(hop)
                        if index < hops.count - 1 {
                            pipelineArrow(tint: hops[index + 1].tint)
                        }
                    }
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(hops) { hop in
                        pipelineNode(hop)
                    }
                }
            }
        }
        .padding(12)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
        )
    }

    private func pipelineNode(_ hop: PipelineHop) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: hop.symbol)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(hop.tint)
                    .accessibilityHidden(true)
                Text(hop.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Circle()
                    .fill(hop.tint)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
            }

            Text(verbatim: hop.detail)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(WorkspaceStyle.ink)
                .lineLimit(1)
                .truncationMode(.middle)

            Text(verbatim: hop.subdetail)
                .font(.system(size: 10.5))
                .foregroundStyle(WorkspaceStyle.subtleInk)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            WorkspaceStyle.surfaceWell,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous)
        )
    }

    private func pipelineArrow(tint: Color) -> some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(tint == WorkspaceStyle.mutedInk ? WorkspaceStyle.subtleInk.opacity(0.45) : tint.opacity(0.7))
            .frame(width: 12)
            .accessibilityHidden(true)
    }

    private var tunnelEndpointCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Tunnel Endpoint")
            HStack(alignment: .center, spacing: 10) {
                WorkspaceIconSlot(symbol: "globe", size: 30, iconSize: 15, tint: snapshot.publicIdentityVerified ? WorkspaceStyle.positive : WorkspaceStyle.mutedInk)
                VStack(alignment: .leading, spacing: 4) {
                    if let url = snapshot.publicURL {
                        Text(verbatim: url.absoluteString)
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(url.absoluteString)
                            .accessibilityIdentifier("remote-access.public-url")
                        Text(httpLabel(snapshot.publicHTTPStatus, expected: 401, verified: snapshot.publicIdentityVerified))
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(httpTint(snapshot.publicHTTPStatus, expected: 401, verified: snapshot.publicIdentityVerified))
                            .help("Expected HTTP 401 without an OAuth token")
                    } else {
                        Text("HTTPS not configured")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                        Text("Enable Tailscale Funnel in Setup to connect remote AI agents.")
                            .font(.system(size: 11))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                    }
                }
                Spacer(minLength: 6)
                if let url = snapshot.publicURL {
                    Button {
                        copyURL(url)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "doc.on.doc").font(.system(size: 11, weight: .semibold))
                            Text("Copy URL").font(.system(size: 12, weight: .semibold))
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspacePrimaryButton())
                    .accessibilityIdentifier("gemini-bridge.copy-url")
                } else {
                    Button {
                        onSelectSection(.setup)
                    } label: {
                        Text("Set up HTTPS")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspacePrimaryButton())
                    .accessibilityIdentifier("remote-access.setup-https")
                }
            }

            if let url = snapshot.publicURL {
                DSFlowLayout(horizontalSpacing: DSTokens.Space.sm, verticalSpacing: DSTokens.Space.sm) {
                    sharingActions(url)
                }
                if showCustom {
                    Text("Use the copied URL as a remote Streamable HTTP MCP server for Gemini, Codex, Antigravity, or other clients. Complete the client's OAuth prompt. If it requires a custom redirect, add its exact callback URL in Host settings.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("remote-access.custom-instructions")
                }
            }
        }
        .padding(12)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
        )
    }

    @ViewBuilder
    private func sharingActions(_ url: URL) -> some View {
        sharingButton("Connect Gemini", symbol: "arrow.up.right.square", clientName: "Gemini", identifier: "remote-access.connect-gemini") {
            copyURL(url)
            if let target = URL(string: "https://gemini.google.com/customize/connectors") {
                NSWorkspace.shared.open(target)
            }
        }
        .help("Copy this Mac's MCP URL and open Gemini connectors")
        sharingButton("Connect ChatGPT", symbol: "arrow.up.right.square", clientName: "ChatGPT", identifier: "remote-access.connect-chatgpt") {
            copyURL(url)
            if let target = URL(string: "https://chatgpt.com/plugins") { NSWorkspace.shared.open(target) }
        }
        .help("Copy this Mac's URL and open ChatGPT Plugins. Add a custom MCP server and authorize in the client.")
        sharingButton("Copy Codex command", symbol: "terminal", clientName: "Codex", identifier: "gemini-bridge.copy-codex") {
            ConnectorCommandCopy.copyCodex(url: url, name: "mac-mcp", requiresOAuth: true)
        }
        .help("Copy Codex MCP add and login commands")
        sharingButton("Custom", symbol: showCustom ? "chevron.up" : "chevron.down", identifier: "remote-access.custom") {
            showCustom.toggle()
        }
        .accessibilityAddTraits(showCustom ? .isSelected : [])
    }

    private var bridgeHealthCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Active Bridge Health")
            VStack(alignment: .leading, spacing: 4) {
                endpointRow(
                    "Local MCP",
                    symbol: "desktopcomputer",
                    subtitle: "http://127.0.0.1:8787/mcp",
                    code: snapshot.localHTTPStatus,
                    verified: snapshot.localIdentityVerified && snapshot.listenerVerified == true,
                    copy: snapshot.localIdentityVerified ? URL(string: "http://127.0.0.1:8787/mcp") : nil
                )
                WorkspaceSeparator()
                connectionRow(
                    "OAuth discovery",
                    symbol: "lock.shield",
                    value: httpLabel(snapshot.discoveryHTTPStatus, expected: 200, verified: snapshot.discoveryVerified),
                    tint: httpTint(snapshot.discoveryHTTPStatus, expected: 200, verified: snapshot.discoveryVerified)
                )
                WorkspaceSeparator()
                connectionRow(
                    "Tailscale Funnel",
                    symbol: "point.3.connected.trianglepath.dotted",
                    value: snapshot.funnelActive.map { $0 ? "Active" : "Inactive" } ?? "Unknown",
                    tint: snapshot.funnelActive == true ? WorkspaceStyle.positive : snapshot.funnelActive == false ? WorkspaceStyle.caution : WorkspaceStyle.mutedInk
                )
            }
        }
        .padding(12)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
        )
    }

    private var quickLinksColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            quickJumpCard(
                title: "Clients",
                symbol: "person.2",
                primary: snapshot.approvedClientCount.map { "\($0) approved OAuth \($0 == 1 ? "agent" : "agents")" } ?? "Authorization unavailable",
                secondary: latestActivitySummary,
                actionLabel: "Manage clients"
            ) {
                onSelectSection(.activity)
            }

            quickJumpCard(
                title: "Host settings",
                symbol: "shield.lefthalf.filled",
                primary: model.configuration.map { "Profile: \($0.commandProfile.rawValue.capitalized) · Multi-tool" } ?? "Profile unavailable",
                secondary: model.configuration.map { "\($0.allowedRoots.count) allowed \($0.allowedRoots.count == 1 ? "folder" : "folders") · \($0.oauthRedirectURIs.count) callbacks" } ?? "Read-only",
                actionLabel: "Configure host"
            ) {
                onSelectSection(.settings)
            }
        }
    }

    private var latestActivitySummary: String {
        guard let last = snapshot.lastActivity else { return "No recent tool calls recorded" }
        let outcome = last.succeeded ? "ok" : "failed"
        return "Last: \(last.tool) (\(outcome))"
    }

    private func quickJumpCard(
        title: String,
        symbol: String,
        primary: String,
        secondary: String,
        actionLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)
                    Spacer(minLength: 4)
                    HStack(spacing: 3) {
                        Text(actionLabel)
                            .font(.system(size: 11, weight: .medium))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundStyle(WorkspaceStyle.accentBlue)
                }

                Text(verbatim: primary)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .lineLimit(1)

                Text(verbatim: secondary)
                    .font(.system(size: 10.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous))
        }
        .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: WorkspaceStyle.groupRadius))
    }

    // MARK: - Shared Helpers

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .dsText(.calloutSemibold, color: DSTokens.Color.inkPrimary)
            .accessibilityAddTraits(.isHeader)
    }

    private func statusBadge(_ text: String, tint: Color) -> some View {
        DSBadge(text: text, customTint: tint)
    }

    private func copyURL(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    private func sharingButton(_ label: String, symbol: String, clientName: String? = nil, identifier: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 6) {
                if let clientName {
                    OWNClientMark(name: clientName, size: 18, fallback: symbol)
                } else {
                    Image(systemName: symbol).font(.system(size: 11.5, weight: .medium))
                }
                Text(label).font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(WorkspaceStyle.inkPrimary)
            .padding(.horizontal, 9)
            .frame(height: 28)
            .contentShape(Rectangle())
            .fixedSize()
        }
        .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
        .accessibilityIdentifier(identifier)
    }

    private func connectionRow(_ name: String, symbol: String, value: String, tint: Color) -> some View {
        DSKeyValueRow(label: name, value: value, symbol: symbol, valueTone: tint)
            .padding(.horizontal, DSTokens.Space.sm)
    }

    private func endpointRow(_ name: String, symbol: String, subtitle: String, code: Int?, verified: Bool, copy: URL? = nil) -> some View {
        HStack(spacing: 8) {
            WorkspaceIconSlot(symbol: symbol, size: 24, iconSize: 13, tint: WorkspaceStyle.mutedInk)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Text(verbatim: subtitle)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(subtitle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(httpLabel(code, expected: 401, verified: verified))
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(httpTint(code, expected: 401, verified: verified))
                .lineLimit(1)
                .fixedSize()
                .help(code == 401 && verified ? "Unauthenticated requests rejected by the verified bridge" : "Expected HTTP 401 without an OAuth token")

            HStack(spacing: 4) {
                endpointAction("Copy MCP URL", symbol: "doc.on.doc", available: copy != nil, identifier: "gemini-bridge.copy-local-url") {
                    if let copy { copyURL(copy) }
                }
                endpointAction("Copy Codex setup command", symbol: "terminal", available: copy != nil, identifier: "gemini-bridge.copy-local-codex") {
                    if let copy { ConnectorCommandCopy.copyCodex(url: copy, name: "mac-mcp", requiresOAuth: true) }
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .frame(minHeight: 44)
    }

    private func endpointAction(_ title: String, symbol: String, available: Bool, identifier: String, perform: @escaping () -> Void) -> some View {
        DSIconButton(title: title, symbol: symbol, size: DSTokens.Size.controlSM, iconSize: DSTokens.Size.iconSM, tint: DSTokens.Color.inkPrimary, disabled: !available, identifier: identifier, action: perform)
    }

    private func httpLabel(_ code: Int?, expected: Int, verified: Bool) -> String {
        guard let code else { return snapshot.checkedAt == nil ? "Not checked" : "No response" }
        if code == expected && !verified { return "\(code) Unverified" }
        if code == 401 && expected == 401 { return "401 Protected" }
        return "HTTP \(code)"
    }

    private func httpTint(_ code: Int?, expected: Int, verified: Bool) -> Color {
        guard let code else { return snapshot.checkedAt == nil ? WorkspaceStyle.mutedInk : WorkspaceStyle.caution }
        guard code == expected else { return WorkspaceStyle.negative }
        return verified ? WorkspaceStyle.positive : WorkspaceStyle.caution
    }

    private func dataRow(_ label: String, value: String, tint: Color = DSTokens.Color.inkSecondary) -> some View {
        DSKeyValueRow(label: label, value: value, valueTone: tint)
    }

    // MARK: - Permissions

    @ViewBuilder
    private var settingsContent: some View {
        if let draft = configurationDraft {
            VStack(alignment: .leading, spacing: DSTokens.Space.lg + 2) {
                executionProfileCard(draft)

                DSIntrinsicSplit(primaryMinWidth: 320, secondaryMinWidth: 280, secondaryWeight: 0.46, spacing: DSTokens.Space.lg + 2) {
                    VStack(alignment: .leading, spacing: DSTokens.Space.lg + 2) {
                        allowedFoldersCard(draft)
                        oauthCallbacksCard(draft)
                    }
                    VStack(alignment: .leading, spacing: DSTokens.Space.lg + 2) {
                        capabilitiesCard(draft)
                        macOSPermissionsCard
                        storageCard
                    }
                }
                DisclosureGroup("Native GUI diagnostics") { OWNNativeGUIApprovalView().padding(.vertical, DSTokens.Space.md) }
                    .accessibilityIdentifier("remote-access.native-gui-lab")
            }
        } else {
            Text(model.isBusy ? "Reading settings…" : "Settings unavailable")
                .font(.system(size: 12.5))
                .foregroundStyle(WorkspaceStyle.mutedInk)
        }
    }

    private func executionProfileCard(_ draft: GeminiBridgeConfiguration) -> some View {
        let selectedProfile = configurationDraft?.commandProfile ?? draft.commandProfile
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("Execution Profile")
                Spacer(minLength: 4)
                Text(selectedProfile == .restricted ? "Restricted commands" : "Elevated commands")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(selectedProfile == .restricted ? WorkspaceStyle.positive : WorkspaceStyle.caution)
            }

            DSIntrinsicGrid(minItemWidth: 165, horizontalSpacing: DSTokens.Space.md, verticalSpacing: DSTokens.Space.md) {
                ForEach(GeminiBridgeCommandProfile.allCases) { profile in
                    profileOption(profile, selected: selectedProfile == profile)
                }
            }
            .accessibilityIdentifier("gemini-bridge.command-profile")

            DisclosureGroup {
                VStack(alignment: .leading, spacing: 6) {
                    limitRow("Timeout (seconds)", keyPath: \.maxCommandTimeout, range: 1...600)
                    limitRow("Max output (bytes)", keyPath: \.maxOutputBytes, range: 1024...1_000_000)
                    limitRow("Max file read (bytes)", keyPath: \.maxFileReadBytes, range: 1024...10_000_000)
                    Text("Blank inherits the bridge environment default.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
                .padding(.top, 7)
            } label: {
                Text("Limits")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
            }
        }
        .padding(12)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
        )
        .disabled(model.isBusy || configurationConflict || !snapshot.isCanonicalInstallation)
    }

    private var gatewayModeCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                sectionTitle("Gateway Mode")
                Spacer(minLength: 4)
                Text("Tool exposure strategy")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    gatewayOption(
                        title: "Multi-tool MCP",
                        badge: "Live",
                        badgeTint: WorkspaceStyle.positive,
                        summary: "Exposes separate MCP tools (files, commands, browser, agy). Active today.",
                        selected: true,
                        disabled: false
                    )
                    gatewayOption(
                        title: "Single-tool / Code Mode",
                        badge: "Planned",
                        badgeTint: WorkspaceStyle.mutedInk,
                        summary: "One approved gateway tool instead of approving 14 separate MCP tools. Backend not yet wired.",
                        selected: false,
                        disabled: true
                    )
                }
                VStack(spacing: 8) {
                    gatewayOption(
                        title: "Multi-tool MCP",
                        badge: "Live",
                        badgeTint: WorkspaceStyle.positive,
                        summary: "Exposes separate MCP tools (files, commands, browser, agy). Active today.",
                        selected: true,
                        disabled: false
                    )
                    gatewayOption(
                        title: "Single-tool / Code Mode",
                        badge: "Planned",
                        badgeTint: WorkspaceStyle.mutedInk,
                        summary: "One approved gateway tool instead of approving 14 separate MCP tools. Backend not yet wired.",
                        selected: false,
                        disabled: true
                    )
                }
            }
            .accessibilityIdentifier("gemini-bridge.gateway-mode")
        }
        .padding(12)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
        )
    }

    private func gatewayOption(
        title: String,
        badge: String,
        badgeTint: Color,
        summary: String,
        selected: Bool,
        disabled: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(selected ? WorkspaceStyle.positive : WorkspaceStyle.track)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(disabled ? WorkspaceStyle.mutedInk : WorkspaceStyle.ink)
                Spacer(minLength: 4)
                statusBadge(badge, tint: badgeTint)
            }
            Text(summary)
                .font(.system(size: 10.5))
                .foregroundStyle(disabled ? WorkspaceStyle.subtleInk : WorkspaceStyle.mutedInk)
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            selected ? WorkspaceStyle.selected.opacity(0.7) : WorkspaceStyle.surfaceWell.opacity(0.75),
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous)
        )
        .opacity(disabled ? 0.72 : 1)
        .help(disabled ? "Planned for Phase 2. The current bridge exposes individual MCP tools." : "Currently active gateway mode.")
    }

    private func profileOption(_ profile: GeminiBridgeCommandProfile, selected: Bool) -> some View {
        Button {
            configurationDraft?.commandProfile = profile
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(selected ? (profile == .restricted ? WorkspaceStyle.positive : WorkspaceStyle.caution) : WorkspaceStyle.track)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text(profile.rawValue.capitalized)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(selected ? WorkspaceStyle.ink : WorkspaceStyle.inkPrimary)
                    Spacer(minLength: 0)
                }
                Text(commandSummary(profile))
                    .font(.system(size: 10.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
        }
        .buttonStyle(WorkspaceButton(selected: selected, restingFill: true, cornerRadius: WorkspaceStyle.wellRadius))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func commandSummary(_ profile: GeminiBridgeCommandProfile) -> String {
        switch profile {
        case .restricted: "Read-only commands. File tools follow capability toggles."
        case .workspace: "Adds constrained create, copy, and move. No arbitrary shell."
        case .turbo: "Adds bounded stat, SHA-256, sort, uniq, and diff. No shell or network."
        }
    }

    private func allowedFoldersCard(_ draft: GeminiBridgeConfiguration) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("Allowed Folders")
                Text("\(draft.allowedRoots.count)")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(WorkspaceStyle.surfaceWell, in: Capsule())
                Spacer(minLength: 4)
                Button {
                    chooseRoot()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
                .disabled(model.isBusy || configurationConflict)
                .accessibilityLabel("Add allowed folder")
                .accessibilityIdentifier("gemini-bridge.add-root")
                .help("Add allowed folder")
            }

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(draft.allowedRoots.enumerated()), id: \.element) { index, root in
                    if index > 0 { WorkspaceSeparator() }
                    HStack(spacing: 8) {
                        Image(systemName: "folder")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                        Text(verbatim: root)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(root)
                        Spacer(minLength: 0)
                        Button {
                            configurationDraft?.allowedRoots.removeAll { $0 == root }
                        } label: {
                            Image(systemName: "minus.circle")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(draft.allowedRoots.count > 1 ? WorkspaceStyle.mutedInk : WorkspaceStyle.disabledInk)
                                .frame(width: 26, height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(WorkspaceButton(destructive: true, cornerRadius: 7))
                        .disabled(model.isBusy || configurationConflict || draft.allowedRoots.count <= 1)
                        .accessibilityLabel("Remove \(root)")
                        .help("Remove allowed folder")
                    }
                    .padding(.vertical, 3)
                }
            }
            Text("Host limit. Each new client needs its own exact folder grant.")
                .font(.system(size: 11))
                .foregroundStyle(WorkspaceStyle.mutedInk)
        }
        .padding(12)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
        )
    }

    private func chooseRoot() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Allow folders"
        panel.beginSheetModal(for: window) { result in
            guard result == .OK else { return }
            let paths = panel.urls.map { $0.standardizedFileURL.path }
            Task { @MainActor in
                guard var draft = configurationDraft else { return }
                for path in paths where !draft.allowedRoots.contains(path) {
                    draft.allowedRoots.append(path)
                }
                configurationDraft = draft
            }
        }
    }

    private func oauthCallbacksCard(_ draft: GeminiBridgeConfiguration) -> some View {
        let callback = ConnectorProfile.validatedCallback(redirectDraft)
        let isDuplicate = callback.map { draft.oauthRedirectURIs.contains($0) } ?? false
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("OAuth Callbacks")
                Text("\(draft.oauthRedirectURIs.count)")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(WorkspaceStyle.surfaceWell, in: Capsule())
                Spacer(minLength: 4)
            }

            Toggle(isOn: Binding(
                get: { configurationDraft?.allowNativeLoopbackCallbacks ?? false },
                set: { configurationDraft?.allowNativeLoopbackCallbacks = $0 }
            )) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Native desktop OAuth")
                        .font(.system(size: 12, weight: .medium))
                    Text("Allows only loopback callbacks used by Codex desktop. New clients still need individual permissions.")
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityIdentifier("gemini-bridge.native-oauth-callbacks")
            Toggle(isOn: Binding(
                get: { configurationDraft?.allowDeviceAuthorization ?? false },
                set: { configurationDraft?.allowDeviceAuthorization = $0 }
            )) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Cloud device pairing").font(.system(size: 12, weight: .medium))
                    Text("Pair an independent client by code; every new client needs local owner approval and separate access grants.")
                        .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk).fixedSize(horizontal: false, vertical: true)
                }
            }.toggleStyle(.switch).controlSize(.small)
                .accessibilityIdentifier("gemini-bridge.device-oauth")
            WorkspaceSeparator()
            VStack(alignment: .leading, spacing: 6) {
                ForEach(draft.oauthRedirectURIs, id: \.self) { uri in
                    HStack(spacing: 8) {
                        Text(verbatim: uri)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(uri)
                        Spacer(minLength: 0)
                        Button {
                            configurationDraft?.oauthRedirectURIs.removeAll { $0 == uri }
                        } label: {
                            Image(systemName: "minus.circle")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                                .frame(width: 26, height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(WorkspaceButton(destructive: true, cornerRadius: 7))
                        .accessibilityLabel("Remove OAuth callback")
                    }
                }
                let chatGPTCallback = "https://chatgpt.com/connector_platform_oauth_redirect"
                if !draft.oauthRedirectURIs.contains(chatGPTCallback) {
                    Button {
                        guard let uri = ConnectorProfile.validatedCallback(chatGPTCallback),
                              !(configurationDraft?.oauthRedirectURIs.contains(uri) ?? true) else { return }
                        configurationDraft?.oauthRedirectURIs.append(uri)
                    } label: {
                        HStack(spacing: 6) {
                            OWNClientMark(name: "ChatGPT", size: 18, fallback: "link")
                            Text("Add ChatGPT stable callback")
                                .font(.system(size: 11.5, weight: .medium))
                            Spacer(minLength: 5)
                            Image(systemName: "plus").font(.system(size: 11, weight: .medium))
                        }
                        .padding(.horizontal, 9).frame(height: 29).contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
                    .help("Drafts the official exact RFC 9207 callback. Review and Apply & Restart to save.")
                    .accessibilityIdentifier("gemini-bridge.chatgpt-callback")
                }
                HStack(spacing: 6) {
                    WorkspaceTextField(
                        placeholder: "https://…/callback",
                        text: $redirectDraft,
                        monospaced: true,
                        height: 30,
                        identifier: "gemini-bridge.callback"
                    )
                    Button {
                        guard let uri = callback, !isDuplicate else { return }
                        configurationDraft?.oauthRedirectURIs.append(uri)
                        redirectDraft = ""
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
                    .accessibilityLabel("Add exact OAuth callback")
                    .accessibilityIdentifier("gemini-bridge.add-callback")
                    .disabled(callback == nil || isDuplicate)
                }
                if !redirectDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (callback == nil || isDuplicate) {
                    Text(isDuplicate ? "Callback already added." : "Use an exact HTTPS callback, or loopback HTTP with an explicit port and path.")
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceStyle.caution)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(model.isBusy || configurationConflict)

            Text("No wildcards. Existing Google callbacks remain supported. Use the exact callback shown by a client if it differs.")
                .font(.system(size: 11))
                .foregroundStyle(WorkspaceStyle.mutedInk)
        }
        .padding(12)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
        )
    }

    private func capabilitiesCard(_ draft: GeminiBridgeConfiguration) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Host capability limits")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], alignment: .leading, spacing: 9) {
                capabilityToggle("Read files", keyPath: \.fileRead, draft: draft)
                capabilityToggle("Write files", keyPath: \.fileWrite, draft: draft)
                capabilityToggle("Trash", keyPath: \.trash, draft: draft)
                capabilityToggle("Commands", keyPath: \.commands, draft: draft)
                capabilityToggle("Browser", keyPath: \.browser, draft: draft)
                Toggle("Antigravity CLI", isOn: Binding(
                    get: { configurationDraft?.agyEnabled ?? draft.agyEnabled },
                    set: { configurationDraft?.agyEnabled = $0 }
                ))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!agyRequirements(draft))
                .accessibilityIdentifier("gemini-bridge.agy-enabled")
                .help("Requires Commands, Read files and Write files. Official CLI runs in a concrete allowed project directory.")
            }
            if draft.agyEnabled && !agyRequirements(draft) {
                Text("Antigravity CLI is blocked by the selected tool permissions.")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.caution)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
        )
        .disabled(model.isBusy || configurationConflict || !snapshot.isCanonicalInstallation)
    }

    private func agyRequirements(_ draft: GeminiBridgeConfiguration) -> Bool {
        draft.capabilities.commands && draft.capabilities.fileRead && draft.capabilities.fileWrite
    }

    private func capabilityToggle(_ title: String, keyPath: WritableKeyPath<GeminiBridgeCapabilities, Bool>, draft: GeminiBridgeConfiguration) -> some View {
        Toggle(title, isOn: Binding(
            get: { configurationDraft?.capabilities[keyPath: keyPath] ?? draft.capabilities[keyPath: keyPath] },
            set: { configurationDraft?.capabilities[keyPath: keyPath] = $0 }
        ))
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(WorkspaceStyle.inkPrimary)
        .toggleStyle(.switch)
        .controlSize(.small)
        .accessibilityIdentifier("gemini-bridge.capability.\(title.lowercased().replacingOccurrences(of: " ", with: "-"))")
    }

    private func limitRow(_ label: String, keyPath: WritableKeyPath<GeminiBridgeConfiguration, Int?>, range: ClosedRange<Int>) -> some View {
        let value = configurationDraft?[keyPath: keyPath] ?? nil
        return HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(value.map { range.contains($0) } == false ? WorkspaceStyle.caution : WorkspaceStyle.inkPrimary)
                .lineLimit(1)
            Spacer(minLength: 4)
            WorkspaceTextField(placeholder: "Default", text: Binding(
                get: { (configurationDraft?[keyPath: keyPath] ?? nil).map(String.init) ?? "" },
                set: { raw in
                    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if text.isEmpty { configurationDraft?[keyPath: keyPath] = nil }
                    else if text.allSatisfy(\.isNumber), let number = Int(text) { configurationDraft?[keyPath: keyPath] = number }
                }
            ), monospaced: true, height: 28)
            .frame(width: 100)
            .help("Allowed range: \(range.lowerBound)–\(range.upperBound)")
        }
    }

    private var macOSPermissionsCard: some View {
        Button { onSelectSection(.computerUse) } label: {
            HStack(spacing: 8) {
                WorkspaceIconSlot(symbol: "desktopcomputer", size: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Computer Use").font(.system(size: 13, weight: .semibold)).foregroundStyle(WorkspaceStyle.inkPrimary)
                    Text("Choose window, manage macOS permissions").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
            }.padding(8)
        }.buttonStyle(WorkspaceButton(restingFill: true))
        .accessibilityIdentifier("remote-access.computer-use")
    }

    /// Single consolidated Storage surface for the entire Remote Access tab.
    private var storageCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionTitle("Storage")
            folderButton("OWN Storage", url: PortsKillerStorage.appDirectory, identifier: "connectors.storage")
            folderButton("Bridge state", url: snapshot.stateFolder, identifier: "gemini-bridge.storage-state")
            folderButton("Installation", url: snapshot.configurationFolder, identifier: "gemini-bridge.storage-install")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
        )
    }

    private func folderButton(_ title: String, url: URL?, identifier: String) -> some View {
        let available = url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        return Button {
            if let url { NSWorkspace.shared.open(url) }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "folder")
                    .font(.system(size: 12, weight: .medium))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(available ? WorkspaceStyle.inkPrimary : WorkspaceStyle.disabledInk)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
        .disabled(!available)
        .accessibilityLabel("Open \(title.lowercased()) folder")
        .accessibilityIdentifier(identifier)
        .help("Open \(title.lowercased()) folder in Finder")
    }
}


/// One local owner target + required OS permission surface. A selection is not
/// remote authorization. Observation is one-shot, explicit, in memory only.
private struct OWNComputerUseWorkspace: View {
    let serviceRunning: Bool
    @StateObject private var board = OWNTaskBoardModel()
    @BridgeState private var target: OWNComputerUseWindowTarget?
    @BridgeState private var preview: NSImage?
    @BridgeState private var previewConsent = false
    @BridgeState private var busy = false
    @BridgeState private var notice: String?
    @BridgeState private var showDiagnostics = false
    @BridgeState private var previewGeneration = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DSIntrinsicSplit(primaryMinWidth: 280, secondaryMinWidth: 260, secondaryWeight: 0.43, spacing: 12) {
                OWNComputerUseTargetView(verifiedDeviceID: board.identity?.deviceID) { selection in
                    target = selection; preview = nil; notice = nil; previewGeneration = UUID()
                }
                VStack(alignment: .leading, spacing: 12) {
                    OWNComputerUsePermissionWizard()
                    WorkspaceSeparator()
                    Text("Selected window").font(.system(size: 13, weight: .semibold)).foregroundStyle(WorkspaceStyle.inkPrimary)
                    if let target {
                        Text(verbatim: target.title).font(.system(size: 12)).lineLimit(2)
                        Button { previewConsent = true } label: {
                            Label(busy ? "Capturing…" : "Focus and preview", systemImage: "eye")
                        }.buttonStyle(WorkspaceButton(restingFill: true)).disabled(busy)
                    } else {
                        Text("Select an eligible window to preview it.").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
                    }
                    if let notice { Text(notice).font(.system(size: 11)).foregroundStyle(WorkspaceStyle.caution).fixedSize(horizontal: false, vertical: true) }
                    if let preview { Image(nsImage: preview).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: .infinity).accessibilityLabel("Local selected window preview") }
                    WorkspaceSeparator()
                    Text("Remote input is not enabled. Local target selection and OS permissions alone cannot grant a client control.").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk).fixedSize(horizontal: false, vertical: true)
                    DisclosureGroup("Native input diagnostics", isExpanded: $showDiagnostics) { OWNNativeGUIApprovalView() }
                }
            }
        }
        .task(id: serviceRunning) { await board.poll(serviceRunning: serviceRunning) }
        .onDisappear { preview = nil; previewGeneration = UUID(); target = nil }
        .alert("Preview selected window?", isPresented: $previewConsent, presenting: target) { selected in
            Button("Cancel", role: .cancel) {}
            Button("Preview") { Task { await capture(selected) } }
        } message: { selected in
            Text("Focus \(selected.applicationName), then capture only the selected non-sensitive window once. The preview stays in this app and is not sent to agents.")
        }
        .accessibilityIdentifier("own.computer-use.workspace")
    }

    @MainActor private func capture(_ selected: OWNComputerUseWindowTarget) async {
        guard !busy, target?.identifiesSameWindow(as: selected) == true, selected.validated() != nil,
              let app = NSRunningApplication(processIdentifier: selected.pid) else { notice = "Window no longer matches the selected target."; return }
        busy = true; notice = nil; preview = nil
        let generation = previewGeneration
        defer { busy = false }
        guard app.activate(options: [.activateIgnoringOtherApps]) else { notice = "Could not focus the selected application."; return }
        do {
            try await Task.sleep(for: .milliseconds(250))
            guard generation == previewGeneration, selected.validated() != nil else { return }
            let approved = try OWNNativeWindowCapture(ownerSelectedPID: selected.pid, expectedBundleID: selected.bundleID,
                expectedWindowID: selected.windowID, expectedWindowTitle: selected.title, ownerConfirmedNonSensitiveWindow: true)
            let image = try await approved.capture()
            guard generation == previewGeneration, target?.identifiesSameWindow(as: selected) == true else { return }
            guard let decoded = NSImage(data: image.png) else { notice = "Preview could not be decoded."; return }
            preview = decoded
            NSApp.activate(ignoringOtherApps: true)
        } catch {
            guard generation == previewGeneration else { return }
            notice = (error as? OWNNativeWindowCapture.Failure)?.errorDescription ?? "Preview unavailable. Select the window and try again."
        }
    }
}
