import AppKit
import SwiftUI

private typealias ConnectorState<Value> = SwiftUI.State<Value>

enum ConnectorSelection: Equatable {
    case managedGemini
    case setup
    // Preserve the internal destination type for existing callers. External
    // endpoint profiles remain stored but are not the remote-access workflow.
    case profile(UUID)
}

enum ConnectorCommandCopy {
    @MainActor
    static func copyCodex(url: URL, name: String, requiresOAuth: Bool) {
        let slug = String(name.lowercased().map { character in
            character.isASCII && (character.isLetter || character.isNumber || character == "-" || character == "_")
                ? character : "-"
        }).trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        let safeName = slug.isEmpty ? "mcp" : String(slug.prefix(64))
        let quotedURL = "'" + url.absoluteString.replacingOccurrences(of: "'", with: "'\\''") + "'"
        var command = "codex mcp add \(safeName) --url \(quotedURL)"
        if requiresOAuth { command += "\ncodex mcp login \(safeName)" }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
    }
}

/// The workspace exposes this Mac as a local-first multi-agent control hub.
/// It never asks the owner to add an unrelated remote MCP endpoint.
struct ConnectorsRefreshButton: View {
    @ObservedObject var bridgeModel: GeminiBridgeModel
    let profilesModel: ConnectorProfilesModel
    let selection: ConnectorSelection

    var body: some View {
        GeminiBridgeRefreshButton(model: bridgeModel)
    }
}

struct ConnectorsView: View {
    @ObservedObject var bridgeModel: GeminiBridgeModel
    // Existing external-profile data is retained, with no write/delete action
    // on this host-sharing surface.
    let profilesModel: ConnectorProfilesModel
    @Binding var selection: ConnectorSelection
    var registeredProjects: [ManualProject] = []

    @ConnectorState private var bridgeSection: GeminiBridgeSection = .status
    @ConnectorState private var pendingAction: BridgeControl?
    @ConnectorState private var configurationDraft: GeminiBridgeConfiguration?
    @ConnectorState private var configurationBaseline: GeminiBridgeConfiguration?

    enum BridgeControl: String, Identifiable {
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

    private var snapshot: GeminiBridgeSnapshot { bridgeModel.snapshot }

    private var draftChanged: Bool {
        configurationDraft != configurationBaseline
    }

    private var configurationConflict: Bool {
        configurationBaseline != bridgeModel.configuration
    }

    private var validLimits: Bool {
        guard let config = configurationDraft else { return false }
        return (config.maxCommandTimeout.map { (1...600).contains($0) } ?? true)
            && (config.maxOutputBytes.map { (1024...1_000_000).contains($0) } ?? true)
            && (config.maxFileReadBytes.map { (1024...10_000_000).contains($0) } ?? true)
    }

    private var showStickyApplyBar: Bool {
        guard bridgeSection == .settings, configurationDraft != nil else { return false }
        return draftChanged || configurationConflict || !validLimits || !snapshot.isCanonicalInstallation
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                bridgeHeader
                bridgeTabs
            }
            .padding(.horizontal, WorkspaceStyle.gutter)
            .padding(.top, 4)
            .padding(.bottom, 12)

            WorkspaceSeparator()

            ScrollView {
                Group {
                    if bridgeSection == .setup {
                        ConnectorSetupView {
                            selectSection(.settings)
                        }
                    } else {
                        GeminiBridgeView(
                            model: bridgeModel,
                            section: bridgeSection,
                            configurationDraft: $configurationDraft,
                            configurationBaseline: $configurationBaseline,
                            onSelectSection: selectSection,
                            registeredProjects: registeredProjects
                        )
                    }
                }
                .padding(.horizontal, WorkspaceStyle.gutter)
                .padding(.top, 14)
                .padding(.bottom, 24)
            }
            .workspaceScrollEdges()

            if showStickyApplyBar {
                stickyApplyBar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityIdentifier("workspace.connectors")
        .onAppear {
            if case .profile = selection { selection = .managedGemini }
            if selection == .setup || snapshot.state == .notInstalled {
                bridgeSection = .setup
            }
            updateConfiguration(bridgeModel.configuration)
        }
        .onChange(of: selection) { updated in
            if updated == .setup && bridgeSection != .setup {
                bridgeSection = .setup
            } else if updated == .managedGemini && bridgeSection == .setup {
                bridgeSection = .status
            }
        }
        .onChange(of: bridgeModel.configuration) { updated in
            updateConfiguration(updated)
        }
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

    private func selectSection(_ section: GeminiBridgeSection) {
        bridgeSection = section
        selection = section == .setup ? .setup : .managedGemini
    }

    private var bridgeHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 12) {
                    hostAndStatus
                    Spacer(minLength: 8)
                    runtimeControls.fixedSize()
                }
                VStack(alignment: .leading, spacing: 8) {
                    hostAndStatus
                    runtimeControls
                }
            }

            if snapshot.installationPresent && !snapshot.isCanonicalInstallation {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.caution)
                    Text("Legacy installation: migrate to OWN Storage to manage it here.")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.caution)
                }
            }

            if let notice = bridgeModel.notice, !notice.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    Text(verbatim: notice)
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("gemini-bridge.notice")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
        )
    }

    private var hostAndStatus: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .accessibilityHidden(true)

                Text("This Mac")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)

                if let host = Host.current().localizedName, !host.isEmpty {
                    Text(verbatim: host)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 160, alignment: .leading)
                }

                statusPill
            }
            .accessibilityIdentifier("remote-access.host")

            runtimeMetadata
        }
    }

    private var statusPill: some View {
        let color = GeminiBridgePresentation.color(for: snapshot.state)
        return HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(GeminiBridgePresentation.title(for: snapshot.state))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.12), in: Capsule())
        .accessibilityIdentifier("gemini-bridge.status")
    }

    private var runtimeMetadata: some View {
        HStack(spacing: 10) {
            Text("Multi-agent hub")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(WorkspaceStyle.subtleInk)

            if let pid = snapshot.pid {
                Text("MCP \(pid)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .help("Mac MCP server process")
            } else if snapshot.installationPresent {
                Text(snapshot.serviceLoaded ? "Loaded" : "Unloaded")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            }

            if let worker = snapshot.launchPID, worker != snapshot.pid {
                Text("Worker \(worker)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .help("OWN background supervisor")
            }

            if let checkedAt = snapshot.checkedAt {
                TimelineView(.periodic(from: checkedAt, by: 5)) { context in
                    let age = Int(max(0, context.date.timeIntervalSince(checkedAt)))
                    Text(age < 60 ? "Checked \(age)s ago" : "Checked \(age / 60)m ago")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(age > 90 ? WorkspaceStyle.caution : WorkspaceStyle.subtleInk)
                        .lineLimit(1)
                        .help("Last completed health check")
                }
            }
        }
        .padding(.leading, 22)
    }

    private var runtimeControls: some View {
        HStack(spacing: 6) {
            controlButton(.start, available: snapshot.canStart)
            controlButton(.restart, available: snapshot.canRestart)
            controlButton(.stop, available: snapshot.canStop)
        }
    }

    private func controlButton(_ action: BridgeControl, available: Bool) -> some View {
        let disabled = !available || bridgeModel.isBusy
        let isStop = action == .stop
        return Button {
            if action != .start && snapshot.activeCallCount != 0 {
                pendingAction = action
            } else {
                perform(action)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: action.symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(action.rawValue)
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(
                disabled
                    ? WorkspaceStyle.disabledInk
                    : (isStop ? WorkspaceStyle.negative : WorkspaceStyle.inkPrimary)
            )
            .padding(.horizontal, 10)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceButton(restingFill: true, destructive: isStop, cornerRadius: 7))
        .disabled(disabled)
        .accessibilityLabel(action.rawValue)
        .accessibilityIdentifier("gemini-bridge.\(action.rawValue.lowercased())")
        .help(action.rawValue + " Mac MCP")
    }

    private var bridgeTabs: some View {
        WorkspaceSegmentedControl(
            options: GeminiBridgeSection.allCases,
            selection: Binding(
                get: { bridgeSection },
                set: { selectSection($0) }
            ),
            title: \.rawValue,
            horizontalPadding: 14,
            height: 26,
            trackColor: WorkspaceStyle.surfaceRail,
            activeColor: WorkspaceStyle.selected,
            expand: true
        )
        .accessibilityIdentifier("gemini-bridge.section")
    }

    private var stickyApplyBar: some View {
        VStack(spacing: 0) {
            WorkspaceSeparator()
            HStack(spacing: 10) {
                if !snapshot.isCanonicalInstallation {
                    barStatus("Legacy installation is read-only until migrated.", color: WorkspaceStyle.caution)
                } else if configurationConflict {
                    barStatus("Settings changed outside this view. Reload before applying.", color: WorkspaceStyle.caution)
                } else if !validLimits {
                    barStatus("A limit value is outside its allowed range.", color: WorkspaceStyle.caution)
                } else if draftChanged {
                    barStatus("Unsaved permission changes", color: WorkspaceStyle.caution)
                }

                Spacer(minLength: 8)

                Button {
                    configurationDraft = bridgeModel.configuration
                    configurationBaseline = bridgeModel.configuration
                } label: {
                    Text(configurationConflict ? "Reload" : "Revert")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButton(restingFill: true))
                .disabled((!draftChanged && !configurationConflict) || bridgeModel.isBusy)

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
                .disabled(
                    !draftChanged
                    || configurationConflict
                    || bridgeModel.isBusy
                    || snapshot.checkedAt == nil
                    || !validLimits
                    || !snapshot.isCanonicalInstallation
                )
                .accessibilityIdentifier("gemini-bridge.apply-settings")
            }
            .padding(.horizontal, WorkspaceStyle.gutter)
            .padding(.vertical, 10)
            .background(WorkspaceStyle.surfaceRail)
        }
    }

    private func barStatus(_ message: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(message)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(color)
                .lineLimit(1)
        }
    }

    private func updateConfiguration(_ configuration: GeminiBridgeConfiguration?) {
        // Keep unsaved edits during automatic health polling.
        if configurationDraft == configurationBaseline {
            configurationDraft = configuration
            configurationBaseline = configuration
        }
    }

    private func perform(_ action: BridgeControl) {
        Task {
            switch action {
            case .start: await bridgeModel.start()
            case .stop: await bridgeModel.stop()
            case .restart: await bridgeModel.restart()
            case .apply: await saveDraft(restart: true)
            }
        }
    }

    private func saveDraft(restart: Bool) async {
        guard let draft = configurationDraft, !configurationConflict else { return }
        guard await bridgeModel.saveConfiguration(draft) else { return }
        configurationDraft = bridgeModel.configuration
        configurationBaseline = bridgeModel.configuration
        if restart { await bridgeModel.restart() }
    }
}
