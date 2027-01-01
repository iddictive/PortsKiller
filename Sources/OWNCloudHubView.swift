import AppKit
import SwiftUI

private typealias CloudHubState<Value> = SwiftUI.State<Value>

/// Unified, quiet secondary surface for Cloud Agents & Local MCP Bridge (`Tools → Cloud & Bridge`).
/// Consolidates Bridge status, OAuth clients, Board invitations, Auto-Wake, Pairing, and Computer Use
/// into one clean screen instead of four scattered views.
struct OWNCloudHubView: View {
    @ObservedObject var bridgeModel: GeminiBridgeModel
    @ObservedObject var boardModel: OWNTaskBoardModel
    @ObservedObject private var wakeSupervisor = OWNWakeSupervisor.shared
    @ObservedObject private var wakeRoutes = OWNWakeRouteRegistry.shared
    @ObservedObject private var localizer = OWNLocalizer.shared

    @CloudHubState private var showConnect = false
    @CloudHubState private var showWake = false
    @CloudHubState private var showComputerUse = false
    @CloudHubState private var showAdvancedBridge = false
    @CloudHubState private var copiedURL = false
    @CloudHubState private var configDraft: GeminiBridgeConfiguration?
    @CloudHubState private var configBaseline: GeminiBridgeConfiguration?

    private var snapshot: GeminiBridgeSnapshot { bridgeModel.snapshot }
    private var board: OWNTaskBoardDocument? { boardModel.board }
    private var serviceRunning: Bool {
        snapshot.isCanonicalInstallation && snapshot.serviceLoaded
            && snapshot.serviceIdentityVerified && snapshot.pid != nil
            && snapshot.listenerVerified == true && snapshot.localIdentityVerified
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            hostStatusCard
            cloudAgentsCard

            DisclosureGroup(L("Pair or connect cloud agent"), isExpanded: $showConnect) {
                VStack(alignment: .leading, spacing: 12) {
                    OWNDevicePairingView(serviceRunning: serviceRunning) {
                        showAdvancedBridge = true
                    }
                    WorkspaceSeparator()
                    ConnectorSetupView { showConnect = false }
                }
                .padding(.top, 10)
            }
            .modifier(CloudDisclosureStyle())

            DisclosureGroup(L("Auto-wake & Gmail routing"), isExpanded: $showWake) {
                OWNWakeProfilesView(boardModel: boardModel)
                    .padding(.top, 10)
            }
            .modifier(CloudDisclosureStyle())

            DisclosureGroup(L("Computer Use & OS permissions"), isExpanded: $showComputerUse) {
                VStack(alignment: .leading, spacing: 12) {
                    OWNComputerUsePermissionWizard()
                    WorkspaceSeparator()
                    OWNComputerUseTargetView(verifiedDeviceID: boardModel.identity?.deviceID) { _ in }
                }
                .padding(.top, 10)
            }
            .modifier(CloudDisclosureStyle())

            DisclosureGroup(L("Bridge settings & raw activity"), isExpanded: $showAdvancedBridge) {
                VStack(alignment: .leading, spacing: 12) {
                    OWNClientPermissionsView(serviceRunning: serviceRunning) {
                        Task { await boardModel.refresh(serviceRunning: serviceRunning) }
                    }
                    WorkspaceSeparator()
                    GeminiBridgeView(
                        model: bridgeModel,
                        section: .settings,
                        configurationDraft: $configDraft,
                        configurationBaseline: $configBaseline,
                        onSelectSection: { _ in }
                    )
                }
                .padding(.top, 10)
            }
            .modifier(CloudDisclosureStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task {
            await bridgeModel.refresh()
            configDraft = bridgeModel.configuration
            configBaseline = bridgeModel.configuration
        }
        .accessibilityIdentifier("own-cloud-hub")
    }

    // MARK: - Single-Row Host Status

    private var hostStatusCard: some View {
        let color = GeminiBridgePresentation.color(for: snapshot.state)
        let statusTitle = GeminiBridgePresentation.title(for: snapshot.state)
        return HStack(spacing: 12) {
            WorkspaceIconSlot(symbol: "antenna.radiowaves.left.and.right", size: 34, iconSize: 15, tint: color)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(L("Local MCP Host"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)
                    Text(L(statusTitle))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(color)
                }
                Text(snapshot.publicURL?.absoluteString ?? "http://127.0.0.1:8787/mcp")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let url = snapshot.publicURL?.absoluteString {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url, forType: .string)
                    copiedURL = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copiedURL = false
                    }
                } label: {
                    Label(copiedURL ? "Copied" : "Copy URL", systemImage: copiedURL ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 9)
                        .frame(height: 28)
                }
                .buttonStyle(WorkspaceButton(restingFill: true))
            }
            Button {
                Task { await bridgeModel.restart() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(WorkspaceButton(restingFill: true))
            .disabled(!snapshot.canRestart)
            .help("Restart local bridge")
        }
        .padding(12)
        .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous))
    }

    // MARK: - Unified Cloud Agents Table

    private var cloudAgentsCard: some View {
        let clients = boardModel.clients.filter {
            $0.name != "Local bridge smoke" && $0.name != "HTTPS bridge smoke"
        }
        let invited = Set(board?.clientAliases ?? [])
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Connected Cloud Agents")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)
                Text("\(clients.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                Spacer()
                if let board {
                    Toggle("Board sharing", isOn: Binding(
                        get: { board.enabled },
                        set: { enabled in
                            let project = board.projectName ?? "OWN"
                            Task { _ = await boardModel.configure(project: project, enabled: enabled) }
                        }
                    ))
                    .toggleStyle(.switch)
                    .font(.system(size: 11.5))
                    .disabled(!boardModel.canMutate || board.clientAliases.isEmpty)
                }
                Toggle("Auto-wake", isOn: Binding(
                    get: { wakeSupervisor.enabled },
                    set: { value in
                        if !value { wakeSupervisor.pause() } else { showWake = true }
                    }
                ))
                .toggleStyle(.switch)
                .font(.system(size: 11.5))
            }

            if clients.isEmpty {
                DSEmptyState(
                    "No cloud agents connected",
                    detail: "Cloud agents are optional. Expand \"Pair or connect cloud agent\" below to authorize Gemini, Dot, or any MCP client.",
                    symbol: "cloud",
                    layout: .inline
                )
            } else {
                VStack(spacing: 6) {
                    ForEach(clients) { client in
                        let isInvited = invited.contains(client.alias)
                        let route = wakeRoutes.routes.first(where: { $0.participantAlias == client.alias })
                        let seen = boardModel.activity?.clients.first(where: { $0.id == client.alias })?.lastSeen
                        HStack(spacing: 10) {
                            OWNClientMark(name: client.name, size: 24, fallback: "cloud")
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(verbatim: client.name)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(WorkspaceStyle.ink)
                                    Text(String(client.alias.prefix(8)))
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(WorkspaceStyle.subtleInk)
                                }
                                HStack(spacing: 8) {
                                    Text(isInvited ? "Board access" : "OAuth only")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(isInvited ? WorkspaceStyle.positive : WorkspaceStyle.mutedInk)
                                    if let route {
                                        Text("Wake: \(route.provider.title)")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(WorkspaceStyle.accentBlue)
                                    }
                                    if let seen {
                                        Text("Seen \(Date(timeIntervalSince1970: seen), style: .relative)")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(WorkspaceStyle.subtleInk)
                                    }
                                }
                            }
                            Spacer(minLength: 8)
                            Button(isInvited ? "Remove from board" : "Invite to board") {
                                Task {
                                    if isInvited {
                                        _ = await boardModel.removeInvite(alias: client.alias)
                                    } else {
                                        _ = await boardModel.invite(alias: client.alias)
                                    }
                                }
                            }
                            .buttonStyle(WorkspaceButton(restingFill: true, destructive: isInvited))
                            .disabled(!boardModel.canMutate)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous))
                    }
                }
            }
        }
        .padding(12)
        .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous))
    }
}

private struct CloudDisclosureStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(WorkspaceStyle.inkPrimary)
            .padding(12)
            .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
    }
}
