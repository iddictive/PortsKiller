import AppKit
import SwiftUI

private typealias SetupState<Value> = SwiftUI.State<Value>

struct ConnectorSetupView: View {
    var openPermissions: (() -> Void)? = nil
    @StateObject private var model = ConnectorSetupModel()
    @ObservedObject private var bridge = GeminiBridgeModel.shared
    @SetupState private var confirmFunnel = false

    private var state: ConnectorSetupSnapshot { model.snapshot }
    private var localReady: Bool {
        bridge.snapshot.listenerVerified == true && bridge.snapshot.localIdentityVerified
            && bridge.snapshot.localHTTPStatus == 401 && bridge.snapshot.serviceIdentityVerified
    }
    private var publicReady: Bool { bridge.snapshot.state == .healthy && bridge.snapshot.publicURL != nil }
    private var verifiedInstall: Bool { bridge.snapshot.installationPresent }
    private var clientReady: Bool { publicReady && (bridge.snapshot.approvedClientCount ?? 0) > 0 }
    private var completedSteps: Int { [state.tailscaleOnline, localReady, publicReady, clientReady].filter { $0 }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: completedSteps == 4 ? "checkmark.circle.fill" : "arrow.triangle.branch")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(completedSteps == 4 ? WorkspaceStyle.positive : WorkspaceStyle.mutedInk)
                    .accessibilityHidden(true)
                Text(completedSteps == 4 ? "Setup complete" : "Share this Mac")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Text("\(completedSteps)/4")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .accessibilityLabel("\(completedSteps) of 4 steps complete")
                Spacer(minLength: 4)
                Button {
                    Task { await model.refresh(); await bridge.refresh() }
                } label: {
                    Group {
                        if model.isBusy { ProgressView().controlSize(.small) }
                        else { Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .medium)) }
                    }
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .frame(width: 29, height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
                .accessibilityLabel("Check setup")
                .help("Check setup")
                .disabled(model.isBusy)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
            if let operation = model.operation {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(operation).font(.system(size: 12))
                }
                .foregroundStyle(WorkspaceStyle.inkPrimary)
            }
            if let notice = model.notice {
                Text(notice).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            step(number: 1, title: "Tailscale", complete: state.tailscaleOnline) {
                if !state.checked {
                    detail("Checking this Mac…")
                } else if !state.tailscaleInstalled {
                    detail("Install the official client, then return here to sign in.")
                    action("Install Tailscale", symbol: "arrow.up.right.square") {
                        open("https://tailscale.com/download/mac")
                    }
                } else if !state.tailscaleOnline {
                    detail("Sign in to your Tailscale account or create one. Approve this Mac there.")
                    action("Sign in / connect Mac", symbol: "person.crop.circle", disabled: model.isBusy) {
                        Task { await model.connectTailscale() }
                    }
                } else {
                    detail(state.localDevice.map { "\($0) connected to your tailnet" } ?? "This Mac is connected.")
                    action("Manage / add devices", symbol: "desktopcomputer") { open("https://login.tailscale.com/admin/machines") }
                    if !state.devices.isEmpty {
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(state.devices) { device in
                                    HStack(spacing: 7) {
                                        Image(systemName: device.online ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(device.online ? WorkspaceStyle.positive : WorkspaceStyle.subtleInk)
                                            .accessibilityHidden(true)
                                        Text(verbatim: device.name).lineLimit(1).font(.system(size: 11.5))
                                        Spacer(minLength: 4)
                                        Text(device.online ? "Online" : "Offline")
                                            .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
                                    }
                                }
                            }
                            .padding(.top, 5)
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            detail("Install Tailscale and PortsKiller on another Mac to manage its own bridge.")
                        } label: {
                            Text("Devices (\(state.devices.count))")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(WorkspaceStyle.inkPrimary)
                        }
                    }
                }
            }

            step(number: 2, title: "Local Mac MCP bridge", complete: localReady) {
                if localReady {
                    detail("Authorization required on 127.0.0.1:8787.")
                } else if verifiedInstall {
                    detail("The bridge is already installed. Start it before enabling HTTPS.")
                    action("Start bridge", symbol: "play.fill", disabled: !bridge.snapshot.canStart || bridge.isBusy || model.isBusy) {
                        Task { await bridge.start(); await model.refresh() }
                    }
                } else {
                    detail("Installs a private bridge and creates local OAuth credentials. Existing installations stay untouched.")
                    if state.checked && !state.pythonAvailable {
                        action("Install Python 3.10+", symbol: "arrow.up.right.square") { open("https://www.python.org/downloads/macos/") }
                    }
                    if state.checked && !state.bridgeBundleAvailable {
                        detail("The bridge installer is not included in this app build.")
                    }
                    action(state.installFolderExists ? "Retry setup" : "Install bridge", symbol: "arrow.down.to.line",
                           disabled: !state.checked || !state.pythonAvailable || !state.bridgeBundleAvailable || model.isBusy) {
                        Task { await model.installBridge() }
                    }
                    if state.installFolderExists {
                        action("Reveal install folder", symbol: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([model.installFolder])
                        }
                    }
                }
                HStack(spacing: 7) {
                    Image(systemName: state.agyAvailable ? "checkmark.circle" : "info.circle")
                        .foregroundStyle(state.agyAvailable ? WorkspaceStyle.positive : WorkspaceStyle.mutedInk)
                    Text(state.agyAvailable ? "Antigravity CLI detected" : "Antigravity CLI is optional")
                        .font(.system(size: 11.5)).foregroundStyle(WorkspaceStyle.mutedInk)
                    if state.checked && !state.agyAvailable {
                        Button("Get CLI") { open("https://antigravity.google/") }.buttonStyle(.link)
                            .font(.system(size: 11.5))
                    }
                }
            }

            step(number: 3, title: "Public HTTPS", complete: publicReady) {
                if publicReady, let url = bridge.snapshot.publicURL {
                    Text(url.absoluteString)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                        .textSelection(.enabled)
                        .lineLimit(2)
                    action("Copy connector URL", symbol: "doc.on.doc") { copy(url.absoluteString) }
                } else {
                    detail("Tailscale Funnel exposes only this authenticated bridge to the public internet. Other mappings are preserved.")
                    action("Enable HTTPS", symbol: "lock.shield", disabled: !state.tailscaleOnline || !localReady || model.isBusy) {
                        confirmFunnel = true
                    }
                    Button("Tailscale Funnel requirements") { open("https://tailscale.com/kb/1223/funnel") }.buttonStyle(.link)
                        .font(.system(size: 11.5))
                }
            }

            step(number: 4, title: "MCP client authorization", complete: clientReady) {
                if !clientReady {
                    detail("Add the URL in your client and complete OAuth. For custom callbacks, open Permissions.")
                }
                if let url = bridge.snapshot.publicURL, publicReady {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            clientActions(url)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            clientActions(url)
                        }
                    }
                    if let folder = bridge.snapshot.stateFolder {
                        Button {
                            NSWorkspace.shared.open(folder)
                        } label: {
                            Label("Open Storage", systemImage: "folder")
                                .font(.system(size: 11.5, weight: .medium))
                                .padding(.horizontal, 8)
                                .frame(height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
                        .help("Opens the private state folder in Finder. Credentials are not displayed.")
                    }
                    if let count = bridge.snapshot.approvedClientCount, count > 0 {
                        detail("\(count) approved OAuth \(count == 1 ? "client" : "clients")")
                    }
                } else {
                    detail("Verify public HTTPS before connecting an MCP client.")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await model.refresh(); await bridge.refresh() }
        .alert("Expose the bridge to the internet?", isPresented: $confirmFunnel) {
            Button("Cancel", role: .cancel) {}
            Button("Enable HTTPS") { Task { await model.enableFunnel(bridge: bridge.snapshot) } }
        } message: {
            Text("Tailscale Funnel will make this Mac's authenticated MCP endpoint public. The bridge may restart and interrupt in-flight requests. You can still restrict access in bridge settings. Tailscale may require its own admin approval.")
        }
        .accessibilityIdentifier("connectors.setup")
    }

    private func step<Content: View>(number: Int, title: String, complete: Bool, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: complete ? "checkmark.circle.fill" : "\(number).circle")
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(complete ? WorkspaceStyle.positive : WorkspaceStyle.mutedInk)
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .accessibilityAddTraits(.isHeader)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 5)
    }

    @ViewBuilder
    private func clientActions(_ url: URL) -> some View {
        action("Gemini", symbol: "arrow.up.right.square") {
            copy(url.absoluteString)
            open("https://gemini.google.com/customize/connectors")
        }
        .help("Copy URL and open Gemini connectors")
        action("Copy Codex command", symbol: "terminal") {
            ConnectorCommandCopy.copyCodex(url: url, name: "mac-mcp", requiresOAuth: true)
        }
    }

    private func detail(_ title: String) -> some View {
        Text(title).font(.system(size: 12))
            .foregroundStyle(WorkspaceStyle.mutedInk)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func action(_ title: String, symbol: String, disabled: Bool = false, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(disabled ? WorkspaceStyle.disabledInk : WorkspaceStyle.inkPrimary)
            .padding(.horizontal, 9)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceButton(restingFill: true))
        .disabled(disabled)
    }

    private func open(_ url: String) {
        guard let target = URL(string: url) else { return }
        NSWorkspace.shared.open(target)
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}
