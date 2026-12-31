import AppKit
import SwiftUI

private typealias SetupState<Value> = SwiftUI.State<Value>

struct ConnectorSetupView: View {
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

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Connect a Mac")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                    Text("Tailscale → local bridge → your MCP client")
                        .font(.system(size: 12))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
                Spacer(minLength: 8)
                action("Check", symbol: "arrow.clockwise", disabled: model.isBusy) {
                    Task { await model.refresh(); await bridge.refresh() }
                }
            }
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
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(state.devices) { device in
                                HStack(spacing: 7) {
                                    Circle().fill(device.online ? WorkspaceStyle.positive : WorkspaceStyle.subtleInk)
                                        .frame(width: 6, height: 6)
                                    Text(verbatim: device.name).lineLimit(1).font(.system(size: 11.5))
                                    Spacer(minLength: 4)
                                    Text(device.online ? "Online" : "Offline")
                                        .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
                                }
                            }
                        }
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                        .padding(.vertical, 4)
                        detail("Install Tailscale and PortsKiller on another Mac to manage its own bridge.")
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
                    detail("Installs a private, per-user bridge and creates local OAuth credentials. Existing installations are not overwritten.")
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

            step(number: 4, title: "Connect your MCP client", complete: publicReady && (bridge.snapshot.approvedClientCount ?? 0) > 0) {
                detail("Add the copied MCP URL in your client and complete its OAuth prompt. Set exact redirect URLs in bridge Settings for clients that require their own callbacks.")
                if let url = bridge.snapshot.publicURL, publicReady {
                    action("Copy URL & open Gemini", symbol: "arrow.up.right.square") {
                        copy(url.absoluteString)
                        open("https://gemini.google.com/customize/connectors")
                    }
                    action("Copy Codex command", symbol: "terminal") {
                        ConnectorCommandCopy.copyCodex(url: url, name: "mac-mcp", requiresOAuth: true)
                    }
                    if let folder = bridge.snapshot.configurationFolder {
                        Button("Reveal local credential file") {
                            NSWorkspace.shared.activateFileViewerSelecting([folder.appendingPathComponent(".env")])
                        }
                        .font(.system(size: 11.5))
                        .buttonStyle(.link)
                        .help("Opens Finder. The app never displays or copies the owner credential.")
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
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: complete ? "checkmark.circle.fill" : "\(number).circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(complete ? WorkspaceStyle.positive : WorkspaceStyle.mutedInk)
                    .accessibilityHidden(true)
                Text(title).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Spacer(minLength: 3)
            }
            content()
                .padding(.leading, 23)
            Rectangle().fill(WorkspaceStyle.hairline).frame(height: 1)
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
            .padding(.horizontal, 11)
            .frame(height: 30)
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
