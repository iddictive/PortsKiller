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

struct GeminiBridgeView: View {
    @ObservedObject var model: GeminiBridgeModel
    @BridgeState private var pendingAction: BridgeControl?
    @BridgeState private var section: Section = .status
    @BridgeState private var configurationDraft: GeminiBridgeConfiguration?
    @BridgeState private var configurationBaseline: GeminiBridgeConfiguration?
    @BridgeState private var redirectDraft = ""

    private enum Section: String, CaseIterable, Identifiable {
        case status = "Status"
        case settings = "Settings"
        var id: Self { self }
    }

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
    private var logsFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini-remote", isDirectory: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            WorkspaceSegmentedControl(
                options: Section.allCases,
                selection: $section,
                title: \.rawValue,
                horizontalPadding: 12,
                height: 26,
                trackColor: WorkspaceStyle.surfaceRail,
                activeColor: WorkspaceStyle.selected
            )
            .accessibilityIdentifier("gemini-bridge.section")

            if section == .status {
                status
                connection
                access
                utilities
            } else {
                settings
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("workspace.gemini-bridge")
        .onAppear { updateConfiguration(model.configuration) }
        .onChange(of: model.configuration) { updated in updateConfiguration(updated) }
        .alert(
            pendingAction == .apply ? "Apply settings and restart?" :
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
                Text("The saved settings take effect after the bridge restarts. Existing OAuth grants are retained. In-flight requests may be interrupted.")
            } else if let count = snapshot.activeCallCount, count > 0 {
                Text("This may interrupt \(count) active \(count == 1 ? "request" : "requests"). Existing OAuth grants are retained.")
            } else {
                Text("In-flight requests cannot be counted and may be interrupted. Existing OAuth grants are retained.")
            }
        }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        // A service health symbol, not a macOS app/process list icon.
                        // macos-ui-slop: allow-swiftui_missing_app_icons
                        Image(systemName: GeminiBridgePresentation.symbol(for: snapshot.state))
                            .font(.system(size: 19, weight: .medium))
                            .accessibilityHidden(true)
                        Text(GeminiBridgePresentation.title(for: snapshot.state))
                            .font(.system(size: 22, weight: .semibold))
                    }
                    .foregroundStyle(GeminiBridgePresentation.color(for: snapshot.state))
                    .accessibilityIdentifier("gemini-bridge.status")

                    if let pid = snapshot.pid {
                        Text("launchd  PID \(pid)")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                    } else if snapshot.installationPresent {
                        Text(snapshot.serviceLoaded ? "LaunchAgent loaded" : "LaunchAgent unloaded")
                            .font(.system(size: 12))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                    }
                }
                Spacer(minLength: 0)
                if let checkedAt = snapshot.checkedAt {
                    TimelineView(.periodic(from: checkedAt, by: 5)) { context in
                        let age = Int(max(0, context.date.timeIntervalSince(checkedAt)))
                        Text(age < 60 ? "Checked \(age)s ago" : "Checked \(age / 60)m ago")
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(age > 90 ? WorkspaceStyle.caution : WorkspaceStyle.subtleInk)
                            .help("Last completed health check")
                    }
                }
            }

            HStack(spacing: 7) {
                control(.start, available: snapshot.canStart)
                control(.stop, available: snapshot.canStop)
                control(.restart, available: snapshot.canRestart)
            }
            if let notice = model.notice, !notice.isEmpty {
                Text(verbatim: notice)
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("gemini-bridge.notice")
            }
        }
    }

    private func control(_ action: BridgeControl, available: Bool) -> some View {
        let disabled = !available || model.isBusy
        return Button {
            // The bridge audit only records completed work. Do not assume there
            // are no in-flight calls when the count is unknown.
            if action != .start && snapshot.activeCallCount != 0 {
                pendingAction = action
            } else {
                perform(action)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: action.symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(action.rawValue)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(disabled ? WorkspaceStyle.disabledInk : WorkspaceStyle.inkPrimary)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceButton(restingFill: true, destructive: action == .stop))
        .disabled(disabled)
        .accessibilityIdentifier("gemini-bridge.\(action.rawValue.lowercased())")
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

    private var connection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Connection")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .padding(.bottom, 7)
            VStack(alignment: .leading, spacing: 0) {
                endpointRow("Local MCP", subtitle: "http://127.0.0.1:8787/mcp", code: snapshot.localHTTPStatus,
                            verified: snapshot.localIdentityVerified && snapshot.listenerVerified == true,
                            copy: snapshot.localIdentityVerified ? URL(string: "http://127.0.0.1:8787/mcp") : nil)
                endpointRow("Public MCP", subtitle: snapshot.publicURL?.absoluteString, code: snapshot.publicHTTPStatus,
                            verified: snapshot.publicIdentityVerified, copy: snapshot.publicURL)
                dataRow("OAuth discovery", value: httpLabel(snapshot.discoveryHTTPStatus, expected: 200, verified: snapshot.discoveryVerified),
                        tint: httpTint(snapshot.discoveryHTTPStatus, expected: 200, verified: snapshot.discoveryVerified))
                dataRow("Tailscale Funnel",
                        value: snapshot.funnelActive.map { $0 ? "Active" : "Inactive" } ?? "Unknown",
                        tint: snapshot.funnelActive == true ? WorkspaceStyle.positive : snapshot.funnelActive == false ? WorkspaceStyle.caution : WorkspaceStyle.mutedInk)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 3)
            .background(WorkspaceStyle.group, in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous))
        }
    }

    private func endpointRow(_ name: String, subtitle: String?, code: Int?, verified: Bool, copy: URL? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Text(name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Spacer(minLength: 4)
                Text(httpLabel(code, expected: 401, verified: verified))
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(httpTint(code, expected: 401, verified: verified))
                    .help(code == 401 && verified ? "Unauthenticated requests rejected by the verified bridge" : "Expected HTTP 401 without an OAuth token")
            }
            if let subtitle {
                HStack(spacing: 6) {
                    Text(verbatim: subtitle)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(subtitle)
                    Spacer(minLength: 0)
                    if let copy {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(copy.absoluteString, forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(WorkspaceStyle.inkPrimary)
                                .frame(width: 26, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
                        .accessibilityLabel("Copy MCP URL")
                        .accessibilityIdentifier(name == "Local MCP" ? "gemini-bridge.copy-local-url" : "gemini-bridge.copy-url")
                        .help("Copy MCP URL")

                        Button {
                            ConnectorCommandCopy.copyCodex(url: copy, name: "mac-mcp", requiresOAuth: true)
                        } label: {
                            Image(systemName: "terminal")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(WorkspaceStyle.inkPrimary)
                                .frame(width: 26, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
                        .accessibilityLabel("Copy Codex setup command")
                        .accessibilityIdentifier(name == "Local MCP" ? "gemini-bridge.copy-local-codex" : "gemini-bridge.copy-codex")
                        .help("Copy Codex MCP add and login commands. OAuth callback must be permitted.")
                    }
                }
            }
        }
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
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
        VStack(alignment: .leading, spacing: 7) {
            Text("Authorization")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
            VStack(alignment: .leading, spacing: 0) {
                dataRow("Approved clients", value: snapshot.approvedClientCount.map(String.init) ?? "Unknown")
                dataRow("Active access tokens", value: snapshot.activeTokenCount.map(String.init) ?? "Unknown")
                if let last = snapshot.lastActivity {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Last tool call")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(WorkspaceStyle.inkPrimary)
                            Text(verbatim: last.tool)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(WorkspaceStyle.mutedInk)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(last.succeeded ? "Succeeded" : "Failed")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(last.succeeded ? WorkspaceStyle.positive : WorkspaceStyle.negative)
                            Text(last.timestamp, style: .relative)
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(WorkspaceStyle.subtleInk)
                                .help(last.timestamp.formatted(date: .abbreviated, time: .standard))
                        }
                    }
                    .padding(.vertical, 9)
                } else {
                    dataRow("Last tool call", value: "None recorded")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 3)
            .background(WorkspaceStyle.group, in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous))
        }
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
        .padding(.vertical, 9)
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
                rootSettings(draft)
                commandSettings(draft)
                oauthSettings(draft)
                permissionSettings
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
                    .padding(.vertical, 6)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 3)
            .background(WorkspaceStyle.group, in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous))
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
        VStack(alignment: .leading, spacing: 7) {
            Text("Remote execution")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("Command profile")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                    Spacer(minLength: 4)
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
                }
                Text(draft.commandProfile == .workspace
                     ? "Adds constrained create, copy and move commands. No arbitrary shell or network access."
                     : "Read-only command allowlist. Scoped file tools can still write.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(draft.commandProfile == .workspace ? WorkspaceStyle.caution : WorkspaceStyle.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Text("Antigravity CLI")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                    Spacer(minLength: 4)
                    Toggle("Antigravity CLI", isOn: Binding(
                        get: { configurationDraft?.agyEnabled ?? draft.agyEnabled },
                        set: { configurationDraft?.agyEnabled = $0 }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityIdentifier("gemini-bridge.agy-enabled")
                    .help("Official Antigravity CLI runs in a concrete allowed project directory")
                }
            }
            .padding(12)
            .background(WorkspaceStyle.group, in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous))
            .disabled(model.isBusy || configurationConflict)
        }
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
            .padding(12)
            .background(WorkspaceStyle.group, in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous))
            .disabled(model.isBusy || configurationConflict)
            Text("Allow only the exact HTTPS or loopback callback of a trusted client. No wildcards; existing Google callbacks remain supported.")
                .font(.system(size: 11.5))
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var permissionSettings: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("GUI permissions")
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
            .padding(.horizontal, 12)
            .padding(.vertical, 3)
            .background(WorkspaceStyle.group, in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous))
        }
    }

    private var applySettings: some View {
        VStack(alignment: .leading, spacing: 8) {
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
                .disabled(!draftChanged || configurationConflict || model.isBusy || snapshot.checkedAt == nil)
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
        HStack(spacing: 8) {
            folderButton("Configuration", url: snapshot.configurationFolder)
            folderButton("Logs", url: logsFolder)
            Spacer(minLength: 0)
        }
    }

    private func folderButton(_ title: String, url: URL?) -> some View {
        let available = url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        return Button {
            if let url { NSWorkspace.shared.open(url) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "folder")
                    .font(.system(size: 11.5, weight: .medium))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(available ? WorkspaceStyle.mutedInk : WorkspaceStyle.disabledInk)
            .padding(.horizontal, 10)
            .frame(height: 29)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceButton(restingFill: true))
        .disabled(!available)
        .accessibilityLabel("Open \(title.lowercased()) folder")
        .help("Open \(title.lowercased()) folder in Finder")
    }
}
