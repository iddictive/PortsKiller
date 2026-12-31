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
    case settings = "Permissions"
    var id: Self { self }
}

struct GeminiBridgeView: View {
    @ObservedObject var model: GeminiBridgeModel
    let section: GeminiBridgeSection
    let openSetup: () -> Void
    @BridgeState private var showCustom = false
    @BridgeState private var pendingAction: BridgeControl?
    @BridgeState private var configurationDraft: GeminiBridgeConfiguration?
    @BridgeState private var configurationBaseline: GeminiBridgeConfiguration?
    @BridgeState private var redirectDraft = ""

    private enum BridgeControl: String, Identifiable {
        case start = "Start"
        case stop = "Stop"
        case restart = "Restart"
        case apply = "Apply & Restart"

        var id: Self { self }
        var symbol: String {
            switch self {
            case .start: "play.fill"
            case .stop: "stop.fill"
            case .restart, .apply: "arrow.clockwise"
            }
        }
    }

    private var snapshot: GeminiBridgeSnapshot { model.snapshot }
    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            if section == .status {
                status
                sharing
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 24) {
                        connection.frame(minWidth: 410, maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .leading, spacing: 18) {
                            access
                            utilities
                        }
                        .frame(minWidth: 220, idealWidth: 230, maxWidth: 280, alignment: .leading)
                    }
                    VStack(alignment: .leading, spacing: 18) {
                        connection
                        access
                        utilities
                    }
                }
            } else if section == .activity {
                MCPActivityView(serviceRunning: snapshot.serviceLoaded && snapshot.serviceIdentityVerified && snapshot.pid != nil)
            } else {
                settings
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("workspace.gemini-bridge")
        .onAppear { updateConfiguration(model.configuration) }
        .onChange(of: model.configuration) { updated in updateConfiguration(updated) }
        .alert(
            pendingAction == .apply ? "Apply permissions and restart?" :
                pendingAction == .stop ? "Stop Gemini Bridge?" : "Restart Gemini Bridge?",
            isPresented: Binding(
                get: { pendingAction != nil },
                set: { if !$0 { pendingAction = nil } }
            ),
            presenting: pendingAction
        ) { action in
            Button("Cancel", role: .cancel) { pendingAction = nil }
            Button(action.rawValue, role: .destructive) {
                pendingAction = nil
                perform(action)
            }
        } message: { action in
            if action == .apply {
                Text("The saved permissions take effect after the bridge restarts. Existing OAuth grants are retained. In-flight requests may be interrupted.")
            } else if let count = snapshot.activeCallCount, count > 0 {
                Text("This may interrupt \(count) active \(count == 1 ? "request" : "requests"). Existing OAuth grants are retained.")
            } else {
                Text("In-flight requests cannot be counted and may be interrupted. Existing OAuth grants are retained.")
            }
        }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    statusIdentity.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 4)
                    serviceActions
                }
                VStack(alignment: .leading, spacing: 8) {
                    statusIdentity
                    serviceActions
                }
            }
            if snapshot.installationPresent && !snapshot.isCanonicalInstallation {
                Text("Legacy installation: migrate to PortsKiller Storage to manage it here.")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.caution)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = model.notice, !notice.isEmpty {
                Text(verbatim: notice)
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("gemini-bridge.notice")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
    }

    private var statusIdentity: some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                // A service health glyph, not an app or process list icon.
                // macos-ui-slop: allow-swiftui_missing_app_icons
                Image(systemName: GeminiBridgePresentation.symbol(for: snapshot.state))
                    .font(.system(size: 13.5, weight: .semibold))
                    .accessibilityHidden(true)
                Text(GeminiBridgePresentation.title(for: snapshot.state))
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(GeminiBridgePresentation.color(for: snapshot.state))
            .accessibilityIdentifier("gemini-bridge.status")

            if let pid = snapshot.pid {
                Text("MCP \(pid)")
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(1)
                    .help("Mac MCP server process")
            } else if snapshot.installationPresent {
                Text(snapshot.serviceLoaded ? "Loaded" : "Unloaded")
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(1)
            }
            if let worker = snapshot.launchPID, worker != snapshot.pid {
                Text("Worker \(worker)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(1)
                    .help("PortsKiller background supervisor")
            }
            if let checkedAt = snapshot.checkedAt {
                TimelineView(.periodic(from: checkedAt, by: 5)) { context in
                    let age = Int(max(0, context.date.timeIntervalSince(checkedAt)))
                    Text(age < 60 ? "Checked \(age)s ago" : "Checked \(age / 60)m ago")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(age > 90 ? WorkspaceStyle.caution : WorkspaceStyle.subtleInk)
                        .lineLimit(1)
                        .help("Last completed health check")
                }
            }
        }
    }

    private var serviceActions: some View {
        HStack(spacing: 4) {
            control(.start, available: snapshot.canStart)
            control(.stop, available: snapshot.canStop)
            control(.restart, available: snapshot.canRestart)
        }
        .fixedSize()
    }

    private func control(_ action: BridgeControl, available: Bool) -> some View {
        let disabled = !available || model.isBusy
        return Button {
            if action != .start && snapshot.activeCallCount != 0 {
                pendingAction = action
            } else {
                perform(action)
            }
        } label: {
            Image(systemName: action.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(disabled ? WorkspaceStyle.disabledInk : WorkspaceStyle.inkPrimary)
                .frame(width: 30, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceButton(restingFill: true, destructive: action == .stop, cornerRadius: 7))
        .disabled(disabled)
        .accessibilityLabel(action.rawValue)
        .accessibilityIdentifier("gemini-bridge.\(action.rawValue.lowercased())")
        .help(action.rawValue + " Mac MCP")
    }

    private func perform(_ action: BridgeControl) {
        Task {
            switch action {
            case .start: await model.start()
            case .stop: await model.stop()
            case .restart: await model.restart()
            case .apply: await saveDraft(restart: true)
            }
        }
    }

    private var sharing: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Share this Mac")
            HStack(alignment: .center, spacing: 10) {
                WorkspaceIconSlot(symbol: "globe", size: 28, iconSize: 16, tint: WorkspaceStyle.mutedInk)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Public endpoint")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    if let url = snapshot.publicURL {
                        Text(verbatim: url.absoluteString)
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.ink)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(url.absoluteString)
                            .accessibilityIdentifier("remote-access.public-url")
                    } else {
                        Text("HTTPS not configured")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                    }
                    if snapshot.publicURL != nil {
                        Text(httpLabel(snapshot.publicHTTPStatus, expected: 401, verified: snapshot.publicIdentityVerified))
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(httpTint(snapshot.publicHTTPStatus, expected: 401, verified: snapshot.publicIdentityVerified))
                            .help("Expected HTTP 401 without an OAuth token")
                    }
                }
                Spacer(minLength: 4)
                if let url = snapshot.publicURL {
                    Button {
                        copyURL(url)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "doc.on.doc").font(.system(size: 11, weight: .semibold))
                            Text("Copy URL").font(.system(size: 12, weight: .semibold))
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspacePrimaryButton())
                    .accessibilityIdentifier("gemini-bridge.copy-url")
                } else {
                    Button(action: openSetup) {
                        Text("Set up HTTPS")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspacePrimaryButton())
                    .accessibilityIdentifier("remote-access.setup-https")
                }
            }
            .padding(11)
            .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))

            if let url = snapshot.publicURL {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        sharingActions(url)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        sharingActions(url)
                    }
                }
                if showCustom {
                    Text("Use the copied URL as a remote Streamable HTTP MCP server. Complete the client's OAuth prompt. If it requires a custom redirect, add its exact callback URL in Permissions.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("remote-access.custom-instructions")
                }
            }
        }
    }

    @ViewBuilder
    private func sharingActions(_ url: URL) -> some View {
        sharingButton("Connect Gemini", symbol: "arrow.up.right.square", identifier: "remote-access.connect-gemini") {
            copyURL(url)
            if let target = URL(string: "https://gemini.google.com/customize/connectors") {
                NSWorkspace.shared.open(target)
            }
        }
        .help("Copy this Mac's MCP URL and open Gemini connectors")
        sharingButton("Copy Codex command", symbol: "terminal", identifier: "gemini-bridge.copy-codex") {
            ConnectorCommandCopy.copyCodex(url: url, name: "mac-mcp", requiresOAuth: true)
        }
        .help("Copy Codex MCP add and login commands")
        sharingButton("Custom", symbol: showCustom ? "chevron.up" : "chevron.down", identifier: "remote-access.custom") {
            showCustom.toggle()
        }
        .accessibilityAddTraits(showCustom ? .isSelected : [])
    }

    private func copyURL(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    private func sharingButton(_ label: String, symbol: String, identifier: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11.5, weight: .medium))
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

    private var connection: some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionTitle("Connection")
            VStack(alignment: .leading, spacing: 3) {
                endpointRow("Local MCP", symbol: "desktopcomputer", subtitle: "http://127.0.0.1:8787/mcp", code: snapshot.localHTTPStatus,
                            verified: snapshot.localIdentityVerified && snapshot.listenerVerified == true,
                            copy: snapshot.localIdentityVerified ? URL(string: "http://127.0.0.1:8787/mcp") : nil)
                connectionRow("OAuth discovery", symbol: "lock.shield",
                              value: httpLabel(snapshot.discoveryHTTPStatus, expected: 200, verified: snapshot.discoveryVerified),
                              tint: httpTint(snapshot.discoveryHTTPStatus, expected: 200, verified: snapshot.discoveryVerified))
                connectionRow("Tailscale Funnel", symbol: "point.3.connected.trianglepath.dotted",
                              value: snapshot.funnelActive.map { $0 ? "Active" : "Inactive" } ?? "Unknown",
                              tint: snapshot.funnelActive == true ? WorkspaceStyle.positive : snapshot.funnelActive == false ? WorkspaceStyle.caution : WorkspaceStyle.mutedInk)
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(WorkspaceStyle.inkPrimary)
            .accessibilityAddTraits(.isHeader)
    }

    private func connectionRow(_ name: String, symbol: String, value: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            WorkspaceIconSlot(symbol: symbol, size: 24, iconSize: 13, tint: WorkspaceStyle.mutedInk)
            Text(name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
            Spacer(minLength: 4)
            Text(verbatim: value)
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
            Color.clear.frame(width: 60, height: 1).accessibilityHidden(true)
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 34)
    }

    private func endpointRow(_ name: String, symbol: String, subtitle: String?, code: Int?, verified: Bool, copy: URL? = nil) -> some View {
        HStack(spacing: 8) {
            WorkspaceIconSlot(symbol: symbol, size: 24, iconSize: 14, tint: WorkspaceStyle.mutedInk)
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(subtitle)
                } else {
                    Text("Not configured")
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(httpLabel(code, expected: 401, verified: verified))
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(httpTint(code, expected: 401, verified: verified))
                .lineLimit(1)
                .fixedSize()
                .help(code == 401 && verified ? "Unauthenticated requests rejected by the verified bridge" : "Expected HTTP 401 without an OAuth token")
            HStack(spacing: 4) {
                endpointAction("Copy MCP URL", symbol: "doc.on.doc", available: copy != nil,
                               identifier: name == "Local MCP" ? "gemini-bridge.copy-local-url" : "gemini-bridge.copy-url") {
                    if let copy {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(copy.absoluteString, forType: .string)
                    }
                }
                endpointAction("Copy Codex setup command", symbol: "terminal", available: copy != nil,
                               identifier: name == "Local MCP" ? "gemini-bridge.copy-local-codex" : "gemini-bridge.copy-codex") {
                    if let copy { ConnectorCommandCopy.copyCodex(url: copy, name: "mac-mcp", requiresOAuth: true) }
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(minHeight: 48)
        .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
    }

    private func endpointAction(_ title: String, symbol: String, available: Bool, identifier: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(available ? WorkspaceStyle.inkPrimary : WorkspaceStyle.disabledInk)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
        .disabled(!available)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
        .help(title)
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

    private var access: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Authorization")
            HStack(alignment: .top, spacing: 14) {
                metric("Approved clients", value: snapshot.approvedClientCount.map(String.init) ?? "—")
                metric("Access tokens", value: snapshot.activeTokenCount.map(String.init) ?? "—")
            }
            .padding(.vertical, 4)
            if let last = snapshot.lastActivity {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Latest tool call")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    HStack(spacing: 6) {
                        Image(systemName: last.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(last.succeeded ? WorkspaceStyle.positive : WorkspaceStyle.negative)
                            .accessibilityLabel(last.succeeded ? "Succeeded" : "Failed")
                        Text(verbatim: last.tool)
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(last.tool)
                        Spacer(minLength: 0)
                        Text(last.timestamp, style: .relative)
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                            .lineLimit(1)
                            .help(last.timestamp.formatted(date: .abbreviated, time: .standard))
                    }
                }
                .padding(.vertical, 5)
            } else {
                dataRow("Latest tool call", value: "None recorded")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metric(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .lineLimit(1)
            Text(verbatim: value)
                .font(.system(size: 24, weight: .semibold).monospacedDigit())
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .lineLimit(1)
                .accessibilityLabel(value == "—" ? "Unknown" : value)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dataRow(_ label: String, value: String, tint: Color = WorkspaceStyle.mutedInk) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
            Spacer(minLength: 6)
            Text(verbatim: value)
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(tint)
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func updateConfiguration(_ configuration: GeminiBridgeConfiguration?) {
        // Keep unsaved edits during automatic health polling.
        if configurationDraft == configurationBaseline {
            configurationDraft = configuration
            configurationBaseline = configuration
        }
    }

    private var draftChanged: Bool {
        configurationDraft != configurationBaseline
    }

    private var configurationConflict: Bool {
        configurationBaseline != model.configuration
    }

    @ViewBuilder
    private var settings: some View {
        if let draft = configurationDraft {
            VStack(alignment: .leading, spacing: 18) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 24) {
                        VStack(alignment: .leading, spacing: 18) {
                            rootSettings(draft)
                            oauthSettings(draft)
                        }
                        .frame(minWidth: 330, maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .leading, spacing: 18) {
                            commandSettings(draft)
                            permissionSettings
                            utilities
                        }
                        .frame(minWidth: 300, maxWidth: .infinity, alignment: .leading)
                    }
                    VStack(alignment: .leading, spacing: 18) {
                        rootSettings(draft)
                        commandSettings(draft)
                        oauthSettings(draft)
                        permissionSettings
                        utilities
                    }
                }
                applySettings
            }
        } else {
            Text(model.isBusy ? "Reading settings…" : "Settings unavailable")
                .font(.system(size: 12.5))
                .foregroundStyle(WorkspaceStyle.mutedInk)
            if let notice = model.notice {
                Text(verbatim: notice)
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
            }
        }
    }

    private func rootSettings(_ draft: GeminiBridgeConfiguration) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Allowed folders")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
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
                ForEach(draft.allowedRoots, id: \.self) { root in
                    HStack(spacing: 8) {
                        Image(systemName: "folder")
                            .font(.system(size: 12, weight: .medium))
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
            .padding(.vertical, 2)
            Text("Approved clients can use file tools across these roots. Broad folders include multiple projects; bridge source and docs stay read-only.")
                .font(.system(size: 11.5))
                .foregroundStyle(WorkspaceStyle.mutedInk)
        }
    }

    private func chooseRoot() {
        // This screen is a persistent AppKit workspace window, not the
        // transient status-item popover.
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

    private func commandSettings(_ draft: GeminiBridgeConfiguration) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionTitle("Remote execution")
            WorkspaceSegmentedControl(
                options: GeminiBridgeCommandProfile.allCases,
                selection: Binding(
                    get: { configurationDraft?.commandProfile ?? draft.commandProfile },
                    set: { configurationDraft?.commandProfile = $0 }
                ),
                title: { $0.rawValue.capitalized },
                horizontalPadding: 9,
                height: 24,
                trackColor: WorkspaceStyle.surfaceRail,
                activeColor: WorkspaceStyle.selected
            )
            .fixedSize()
            .accessibilityIdentifier("gemini-bridge.command-profile")
            Text(commandSummary(draft.commandProfile))
                .font(.system(size: 11.5))
                .foregroundStyle(draft.commandProfile == .restricted ? WorkspaceStyle.mutedInk : WorkspaceStyle.caution)
                .fixedSize(horizontal: false, vertical: true)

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
            .padding(.top, 3)
        }
        .padding(.vertical, 4)
        .disabled(model.isBusy || configurationConflict || !snapshot.isCanonicalInstallation)
    }

    private func commandSummary(_ profile: GeminiBridgeCommandProfile) -> String {
        switch profile {
        case .restricted: "Read-only commands; scoped file tools depend on their permissions."
        case .workspace: "Adds constrained create, copy and move commands. No arbitrary shell."
        case .turbo: "Adds bounded stat, SHA-256, sort, unique and diff operations. No arbitrary shell, network, or process control."
        }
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

    private var validLimits: Bool {
        guard let config = configurationDraft else { return false }
        return (config.maxCommandTimeout.map { (1...600).contains($0) } ?? true)
            && (config.maxOutputBytes.map { (1024...1_000_000).contains($0) } ?? true)
            && (config.maxFileReadBytes.map { (1024...10_000_000).contains($0) } ?? true)
    }

    private func oauthSettings(_ draft: GeminiBridgeConfiguration) -> some View {
        let callback = ConnectorProfile.validatedCallback(redirectDraft)
        let isDuplicate = callback.map { draft.oauthRedirectURIs.contains($0) } ?? false
        return VStack(alignment: .leading, spacing: 7) {
            Text("Additional OAuth callbacks")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
            VStack(alignment: .leading, spacing: 7) {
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
                HStack(spacing: 6) {
                    WorkspaceTextField(placeholder: "https://…/callback", text: $redirectDraft,
                                       monospaced: true, height: 30, identifier: "gemini-bridge.callback")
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
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceStyle.caution)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 4)
            .disabled(model.isBusy || configurationConflict)
            Text("Allow only the exact HTTPS or loopback callback of a trusted client. No wildcards; existing Google callbacks remain supported.")
                .font(.system(size: 11.5))
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var permissionSettings: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("macOS permissions")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
            VStack(alignment: .leading, spacing: 0) {
                dataRow("Remote GUI over HTTPS", value: "Disabled")
                dataRow("PortsKiller Accessibility",
                        value: snapshot.accessibilityGranted ? "Granted" : "Not granted",
                        tint: snapshot.accessibilityGranted ? WorkspaceStyle.positive : WorkspaceStyle.mutedInk)
                dataRow("PortsKiller Screen Recording",
                        value: snapshot.screenRecordingGranted ? "Granted" : "Not granted",
                        tint: snapshot.screenRecordingGranted ? WorkspaceStyle.positive : WorkspaceStyle.mutedInk)
            }
            .padding(.vertical, 2)
            Button {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Label("Open Privacy & Security", systemImage: "arrow.up.right.square")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.link)
            .accessibilityIdentifier("remote-access.privacy-settings")
            Text("macOS remembers system permissions separately from MCP authorization. Protected files or the system Trash may require approval for PortsKiller. Remote GUI stays disabled.")
                .font(.system(size: 11.5))
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var applySettings: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !snapshot.isCanonicalInstallation {
                Text("This installation is read-only until it is migrated to PortsKiller Storage.")
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceStyle.caution)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !validLimits {
                Text("A limit is outside its allowed range.")
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceStyle.caution)
            }
            if configurationConflict {
                Text("Settings changed outside this view. Reload before applying.")
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceStyle.caution)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = model.notice, !notice.isEmpty {
                Text(verbatim: notice)
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button {
                    configurationDraft = model.configuration
                    configurationBaseline = model.configuration
                } label: {
                    Text(configurationConflict ? "Reload" : "Revert")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButton(restingFill: true))
                .disabled(!draftChanged && !configurationConflict || model.isBusy)
                Spacer(minLength: 4)
                if draftChanged && !configurationConflict {
                    Text("Unsaved changes")
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
                Button {
                    if snapshot.canRestart {
                        pendingAction = .apply
                    } else {
                        Task { await saveDraft(restart: false) }
                    }
                } label: {
                    Text(snapshot.canRestart ? "Apply & Restart" : "Save settings")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspacePrimaryButton())
                .disabled(!draftChanged || configurationConflict || model.isBusy || snapshot.checkedAt == nil || !validLimits || !snapshot.isCanonicalInstallation)
                .accessibilityIdentifier("gemini-bridge.apply-settings")
            }
        }
    }

    private func saveDraft(restart: Bool) async {
        guard let draft = configurationDraft, !configurationConflict else { return }
        guard await model.saveConfiguration(draft) else { return }
        configurationDraft = model.configuration
        configurationBaseline = model.configuration
        if restart { await model.restart() }
    }

    private var utilities: some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionTitle("Storage")
            folderButton("Bridge state", url: snapshot.stateFolder)
            folderButton("Installation", url: snapshot.configurationFolder)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func folderButton(_ title: String, url: URL?) -> some View {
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
            .foregroundStyle(available ? WorkspaceStyle.mutedInk : WorkspaceStyle.disabledInk)
            .padding(.horizontal, 7)
            .frame(height: 27)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceButton(restingFill: true))
        .disabled(!available)
        .accessibilityLabel("Open \(title.lowercased()) folder")
        .help("Open \(title.lowercased()) folder in Finder")
    }
}
