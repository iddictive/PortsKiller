import AppKit
import SwiftUI

private typealias SetupState<Value> = SwiftUI.State<Value>

struct ConnectorSetupView: View {
    var openPermissions: (() -> Void)? = nil
    @StateObject private var model = ConnectorSetupModel()
    @ObservedObject private var bridge = GeminiBridgeModel.shared
    @SetupState private var confirmFunnel = false
    @SetupState private var copiedTarget: String?

    private var state: ConnectorSetupSnapshot { model.snapshot }
    private var localReady: Bool {
        bridge.snapshot.listenerVerified == true && bridge.snapshot.localIdentityVerified
            && bridge.snapshot.localHTTPStatus == 401 && bridge.snapshot.serviceIdentityVerified
    }
    private var publicReady: Bool { bridge.snapshot.state == .healthy && bridge.snapshot.publicURL != nil }
    private var verifiedInstall: Bool { bridge.snapshot.installationPresent }
    private var clientReady: Bool { publicReady && (bridge.snapshot.approvedClientCount ?? 0) > 0 }
    private var stepStates: [Bool] { [state.tailscaleOnline, localReady, publicReady, clientReady] }
    private var completedSteps: Int { stepStates.filter { $0 }.count }
    private var activeStep: Int? {
        if !state.tailscaleOnline { return 1 }
        if !localReady { return 2 }
        if !publicReady { return 3 }
        if !clientReady { return 4 }
        return nil
    }

    private var nextStepSummary: String {
        if !state.checked { return "Checking host prerequisites…" }
        guard let activeStep else { return "All 4 steps verified" }
        switch activeStep {
        case 1:
            return state.tailscaleInstalled ? "Next: sign in to Tailscale on this Mac" : "Next: install Tailscale on this Mac"
        case 2:
            return verifiedInstall ? "Next: start the local worker" : "Next: install the local worker"
        case 3:
            return "Next: enable HTTPS via Tailscale Funnel"
        default:
            return "Next: authorize an MCP client"
        }
    }

    private var funnelMissingPrerequisites: String? {
        var missing: [String] = []
        if !state.tailscaleOnline { missing.append("Tailscale online") }
        if !localReady { missing.append("local worker running") }
        return missing.isEmpty ? nil : "Requires \(missing.joined(separator: " and "))."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 9) {
                    Image(systemName: completedSteps == 4 ? "checkmark.circle.fill" : "arrow.triangle.branch")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(completedSteps == 4 ? WorkspaceStyle.positive : WorkspaceStyle.inkPrimary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(completedSteps == 4 ? "Setup complete" : "Share this Mac")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(WorkspaceStyle.ink)
                                .lineLimit(1)
                            Text("\(completedSteps)/4")
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(completedSteps == 4 ? WorkspaceStyle.positive : WorkspaceStyle.mutedInk)
                                .accessibilityLabel("\(completedSteps) of 4 steps complete")
                        }
                        Text(nextStepSummary)
                            .font(.system(size: 11.5))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Button {
                        Task { await model.refresh(); await bridge.refresh() }
                    } label: {
                        Group {
                            if model.isBusy || bridge.isBusy { ProgressView().controlSize(.small) }
                            else { Image(systemName: "arrow.clockwise").font(.system(size: 11.5, weight: .medium)) }
                        }
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
                    .accessibilityLabel("Check setup")
                    .help("Check setup")
                    .disabled(model.isBusy)
                }
                HStack(spacing: 4) {
                    ForEach(0..<4, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(stepStates[index] ? WorkspaceStyle.positive : (activeStep == index + 1 ? WorkspaceStyle.inkPrimary.opacity(0.42) : WorkspaceStyle.track))
                            .frame(height: 3)
                    }
                }
                .accessibilityHidden(true)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous)
                    .strokeBorder(WorkspaceStyle.hairline, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            if let operation = model.operation {
                statusBanner(text: operation, loading: true)
            }
            if let notice = model.notice {
                statusBanner(text: notice, loading: false)
            }

            VStack(spacing: 0) {

            step(number: 1, title: "Tailscale", complete: state.tailscaleOnline, isActive: activeStep == 1,
                 statusLabel: state.tailscaleOnline ? "Online" : (!state.checked ? "Checking" : (state.tailscaleInstalled ? "Sign in" : "Missing"))) {
                if !state.checked {
                    detail("Checking this Mac…")
                } else if !state.tailscaleInstalled {
                    detail("Install the official client, then return here to sign in.")
                    action("Install Tailscale", symbol: "arrow.up.right.square", primary: activeStep == 1) {
                        open("https://tailscale.com/download/mac")
                    }
                } else if !state.tailscaleOnline {
                    detail("Sign in to your tailnet and approve this Mac.")
                    action("Sign in / connect Mac", symbol: "person.crop.circle", primary: activeStep == 1, disabled: model.isBusy) {
                        Task { await model.connectTailscale() }
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            detail(state.localDevice.map { "\($0) connected to tailnet." } ?? "This Mac is connected.")
                            Spacer(minLength: 4)
                            action("Manage devices", symbol: "desktopcomputer") { open("https://login.tailscale.com/admin/machines") }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            detail(state.localDevice.map { "\($0) connected to tailnet." } ?? "This Mac is connected.")
                            action("Manage devices", symbol: "desktopcomputer") { open("https://login.tailscale.com/admin/machines") }
                        }
                    }
                    if !state.devices.isEmpty {
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 5) {
                                ForEach(state.devices) { device in
                                    HStack(spacing: 7) {
                                        Image(systemName: device.online ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 10))
                                            .foregroundStyle(device.online ? WorkspaceStyle.positive : WorkspaceStyle.subtleInk)
                                            .accessibilityHidden(true)
                                        Text(verbatim: device.name).lineLimit(1).font(.system(size: 11.5))
                                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                                        Spacer(minLength: 4)
                                        Text(device.online ? "Online" : "Offline")
                                            .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
                                    }
                                }
                            }
                            .padding(.top, 5)
                            detail("Install Tailscale and PortsKiller on another Mac to host its own worker.")
                        } label: {
                            Text("Devices (\(state.devices.count))")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(WorkspaceStyle.inkPrimary)
                        }
                    }
                }
            }

            WorkspaceSeparator()

            step(number: 2, title: "Local worker", complete: localReady, isActive: activeStep == 2,
                 statusLabel: localReady ? "Ready" : (verifiedInstall ? "Stopped" : (state.checked ? "Install" : "Checking"))) {
                if localReady {
                    detail("Listening on 127.0.0.1:8787 · authorization required.")
                } else if verifiedInstall {
                    let canStart = bridge.snapshot.canStart && !bridge.isBusy && !model.isBusy
                    detail("Installed on this Mac. Start the worker before enabling HTTPS.")
                    action("Start worker", symbol: "play.fill", primary: activeStep == 2 && canStart, disabled: !canStart) {
                        Task { await bridge.start(); await model.refresh() }
                    }
                    if !bridge.snapshot.canStart && !bridge.isBusy {
                        hint("Start is currently unavailable; refresh or check Permissions.")
                    }
                } else {
                    let canInstall = state.checked && state.pythonAvailable && state.bridgeBundleAvailable && !model.isBusy
                    detail("Installs a private local worker and OAuth credentials. Existing installs stay untouched.")
                    if state.checked && !state.pythonAvailable {
                        hint("Python 3.10+ is required before installing.")
                    }
                    if state.checked && !state.bridgeBundleAvailable {
                        hint("The bridge installer is not included in this app build.")
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { localWorkerInstallActions(canInstall: canInstall) }
                        VStack(alignment: .leading, spacing: 6) { localWorkerInstallActions(canInstall: canInstall) }
                    }
                }
                HStack(spacing: 6) {
                    Image(systemName: state.agyAvailable ? "checkmark.circle" : "info.circle")
                        .font(.system(size: 10.5))
                        .foregroundStyle(state.agyAvailable ? WorkspaceStyle.positive : WorkspaceStyle.subtleInk)
                        .accessibilityHidden(true)
                    Text(state.agyAvailable ? "Antigravity CLI detected" : "Antigravity CLI is optional")
                        .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
                    if state.checked && !state.agyAvailable {
                        Button("Get CLI") { open("https://antigravity.google/") }.buttonStyle(.link)
                            .font(.system(size: 11))
                    }
                }
            }

            WorkspaceSeparator()

            step(number: 3, title: "Tailscale Funnel", complete: publicReady, isActive: activeStep == 3,
                 statusLabel: publicReady ? "Live" : ((state.tailscaleOnline && localReady) ? "Ready" : "Waiting")) {
                if publicReady, let url = bridge.snapshot.publicURL {
                    Text(url.absoluteString)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    action(copiedTarget == "url" ? "Copied URL" : "Copy connector URL",
                           symbol: copiedTarget == "url" ? "checkmark" : "doc.on.doc") {
                        copy(url.absoluteString, tag: "url")
                    }
                } else {
                    let canEnable = state.tailscaleOnline && localReady && !model.isBusy
                    detail("Exposes only this authenticated worker over HTTPS. Other Tailscale mappings stay untouched.")
                    if let missing = funnelMissingPrerequisites {
                        hint(missing)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            action("Enable HTTPS", symbol: "lock.shield", primary: activeStep == 3 && canEnable, disabled: !canEnable) { confirmFunnel = true }
                            Button("Funnel requirements") { open("https://tailscale.com/kb/1223/funnel") }.buttonStyle(.link).font(.system(size: 11))
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            action("Enable HTTPS", symbol: "lock.shield", primary: activeStep == 3 && canEnable, disabled: !canEnable) { confirmFunnel = true }
                            Button("Funnel requirements") { open("https://tailscale.com/kb/1223/funnel") }.buttonStyle(.link).font(.system(size: 11))
                        }
                    }
                }
            }

            WorkspaceSeparator()

            step(number: 4, title: "Connect client", complete: clientReady, isActive: activeStep == 4,
                 statusLabel: clientReady ? "Connected" : (publicReady ? "Action" : "Waiting")) {
                if let url = bridge.snapshot.publicURL, publicReady {
                    if let count = bridge.snapshot.approvedClientCount, count > 0 {
                        detail("\(count) approved OAuth \(count == 1 ? "client" : "clients") connected.")
                    } else {
                        detail("Add the URL in your client and complete OAuth.")
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { clientActions(url) }
                        VStack(alignment: .leading, spacing: 6) { clientActions(url) }
                    }
                    if let openPermissions {
                        Button("Configure callbacks & access in Permissions →", action: openPermissions)
                            .buttonStyle(.link).font(.system(size: 11, weight: .medium))
                    }
                } else {
                    hint("Enable Tailscale Funnel first to verify a public HTTPS URL.")
                    if let openPermissions {
                        Button("Review Permissions →", action: openPermissions)
                            .buttonStyle(.link).font(.system(size: 11, weight: .medium))
                    }
                }
            }
            }
            .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
                    .strokeBorder(WorkspaceStyle.hairline, lineWidth: 0.5)
                    .allowsHitTesting(false)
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

    private func step<Content: View>(
        number: Int,
        title: String,
        complete: Bool,
        isActive: Bool,
        statusLabel: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: complete ? "checkmark.circle.fill" : "\(number).circle\(isActive ? ".fill" : "")")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(
                    complete ? WorkspaceStyle.positive :
                        (isActive ? WorkspaceStyle.ink : WorkspaceStyle.subtleInk)
                )
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(complete || isActive ? WorkspaceStyle.ink : WorkspaceStyle.mutedInk)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 4)
                    Text(statusLabel)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(
                            complete ? WorkspaceStyle.positive :
                                (isActive ? WorkspaceStyle.inkPrimary : WorkspaceStyle.subtleInk)
                        )
                        .fixedSize()
                }
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func statusBanner(text: String, loading: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if loading { ProgressView().controlSize(.small) }
            else {
                Image(systemName: "info.circle")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
            }
            Text(text).font(.system(size: 11.5))
                .foregroundStyle(loading ? WorkspaceStyle.inkPrimary : WorkspaceStyle.mutedInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous))
    }

    @ViewBuilder
    private func localWorkerInstallActions(canInstall: Bool) -> some View {
        action(state.installFolderExists ? "Retry setup" : "Install worker", symbol: "arrow.down.to.line",
               primary: activeStep == 2 && canInstall, disabled: !canInstall) {
            Task { await model.installBridge() }
        }
        if state.checked && !state.pythonAvailable {
            action("Install Python 3.10+", symbol: "arrow.up.right.square") { open("https://www.python.org/downloads/macos/") }
        }
        if state.installFolderExists {
            action("Reveal folder", symbol: "folder") { NSWorkspace.shared.activateFileViewerSelecting([model.installFolder]) }
        }
    }

    @ViewBuilder
    private func clientActions(_ url: URL) -> some View {
        action(copiedTarget == "gemini" ? "URL copied · Gemini" : "Gemini",
               symbol: copiedTarget == "gemini" ? "checkmark" : "arrow.up.right.square", primary: activeStep == 4) {
            copy(url.absoluteString, tag: "gemini")
            open("https://gemini.google.com/customize/connectors")
        }
        .help("Copy URL and open Gemini connectors")
        action(copiedTarget == "chatgpt" ? "URL copied · ChatGPT" : "ChatGPT / Dot",
               symbol: copiedTarget == "chatgpt" ? "checkmark" : "arrow.up.right.square") {
            copy(url.absoluteString, tag: "chatgpt")
            open("https://chatgpt.com/plugins")
        }
        .help("Copy URL and open ChatGPT Plugins; add its exact OAuth callback under Permissions.")
        action(copiedTarget == "codex" ? "Command copied" : "Copy Codex command",
               symbol: copiedTarget == "codex" ? "checkmark" : "terminal") {
            ConnectorCommandCopy.copyCodex(url: url, name: "mac-mcp", requiresOAuth: true)
            flashCopied("codex")
        }
    }

    private func detail(_ title: String) -> some View {
        Text(title).font(.system(size: 11.5))
            .foregroundStyle(WorkspaceStyle.mutedInk)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func hint(_ title: String) -> some View {
        Text(title).font(.system(size: 11))
            .foregroundStyle(WorkspaceStyle.subtleInk)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func action(_ title: String, symbol: String, primary: Bool = false, disabled: Bool = false, perform: @escaping () -> Void) -> some View {
        let label = HStack(spacing: 5.5) {
            Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold))
            Text(title).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
        }
        .padding(.horizontal, 9)
        .frame(height: 27)
        .contentShape(Rectangle())

        if primary && !disabled {
            Button(action: perform) { label }
                .buttonStyle(WorkspacePrimaryButton(cornerRadius: 7))
                .disabled(disabled)
        } else {
            Button(action: perform) {
                label.foregroundStyle(disabled ? WorkspaceStyle.disabledInk : WorkspaceStyle.inkPrimary)
            }
            .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
            .disabled(disabled)
        }
    }

    private func open(_ url: String) {
        guard let target = URL(string: url) else { return }
        NSWorkspace.shared.open(target)
    }

    private func copy(_ string: String, tag: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        flashCopied(tag)
    }

    private func flashCopied(_ tag: String) {
        copiedTarget = tag
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if copiedTarget == tag { copiedTarget = nil }
        }
    }
}
