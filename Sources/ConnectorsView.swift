import AppKit
import SwiftUI

private typealias ConnectorState<Value> = SwiftUI.State<Value>

enum ConnectorSelection: Equatable {
    case managedGemini
    case setup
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

private enum ConnectorPresentation {
    static func title(_ state: ConnectorProfileState) -> String {
        switch state {
        case .notChecked: "Not checked"
        case .checking: "Checking"
        case .authRequired: "Authorization required"
        case .reachable: "Reachable"
        case .unavailable: "Unavailable"
        case .invalidResponse: "Invalid MCP response"
        }
    }

    static func color(_ state: ConnectorProfileState) -> Color {
        switch state {
        case .notChecked, .checking: WorkspaceStyle.mutedInk
        case .authRequired: WorkspaceStyle.caution
        case .reachable: WorkspaceStyle.positive
        case .unavailable, .invalidResponse: WorkspaceStyle.negative
        }
    }

    static func icon(_ state: ConnectorProfileState) -> String {
        switch state {
        case .notChecked: "questionmark.circle"
        case .checking: "clock"
        case .authRequired: "lock.circle"
        case .reachable: "checkmark.circle.fill"
        case .unavailable: "xmark.circle"
        case .invalidResponse: "exclamationmark.triangle"
        }
    }
}

struct ConnectorsRefreshButton: View {
    @ObservedObject var bridgeModel: GeminiBridgeModel
    @ObservedObject var profilesModel: ConnectorProfilesModel
    let selection: ConnectorSelection

    var body: some View {
        switch selection {
        case .managedGemini, .setup:
            GeminiBridgeRefreshButton(model: bridgeModel)
        case .profile(let id):
            let checking = profilesModel.observations[id]?.state == .checking
            Button {
                Task { await profilesModel.check(id: id) }
            } label: {
                Group {
                    if checking {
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
            .accessibilityLabel("Check connector")
            .accessibilityIdentifier("connectors.refresh")
            .help("Check connector (⌘R)")
            .disabled(checking || !profilesModel.profiles.contains { $0.id == id })
        }
    }
}

struct ConnectorsView: View {
    @ObservedObject var bridgeModel: GeminiBridgeModel
    @ObservedObject var profilesModel: ConnectorProfilesModel
    @Binding var selection: ConnectorSelection
    @ConnectorState private var editor: EditorRequest?
    @ConnectorState private var removing: ConnectorProfile?

    private struct EditorRequest: Identifiable {
        let id = UUID()
        let profile: ConnectorProfile?
    }

    private var selectedProfile: ConnectorProfile? {
        guard case .profile(let id) = selection else { return nil }
        return profilesModel.profiles.first { $0.id == id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            selector
            if let profile = selectedProfile {
                profileDetails(profile)
            } else if selection == .setup || bridgeModel.snapshot.state == .notInstalled {
                ConnectorSetupView()
            } else {
                GeminiBridgeView(model: bridgeModel)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("workspace.connectors")
        .onChange(of: profilesModel.profiles) { profiles in
            if case .profile(let id) = selection, !profiles.contains(where: { $0.id == id }) {
                selection = .managedGemini
            }
        }
        .sheet(item: $editor) { request in
            ConnectorEditorView(profile: request.profile, model: profilesModel) { saved in
                selection = .profile(saved)
                editor = nil
            } onCancel: {
                editor = nil
            }
        }
        .alert("Remove connector?", isPresented: Binding(
            get: { removing != nil },
            set: { if !$0 { removing = nil } }
        ), presenting: removing) { profile in
            Button("Cancel", role: .cancel) { removing = nil }
            Button("Remove", role: .destructive) {
                profilesModel.remove(id: profile.id)
                if selection == .profile(profile.id), !profilesModel.profiles.contains(where: { $0.id == profile.id }) {
                    selection = .managedGemini
                }
                removing = nil
            }
        } message: { profile in
            Text("Remove \\(profile.name) from PortsKiller? The remote service and its authorization are unchanged.")
        }
    }

    private var selector: some View {
        HStack(spacing: 8) {
            Menu {
                Button {
                    selection = .managedGemini
                } label: {
                    if selection == .managedGemini {
                        Label("Mac MCP", systemImage: "checkmark")
                    } else {
                        Text("Mac MCP")
                    }
                }
                Button {
                    selection = .setup
                } label: {
                    if selection == .setup {
                        Label("Set up Mac MCP…", systemImage: "checkmark")
                    } else {
                        Text("Set up Mac MCP…")
                    }
                }
                if !profilesModel.profiles.isEmpty { Divider() }
                ForEach(profilesModel.profiles) { profile in
                    Button {
                        selection = .profile(profile.id)
                    } label: {
                        if selection == .profile(profile.id) {
                            Label(profile.name, systemImage: "checkmark")
                        } else {
                            Text(verbatim: profile.name)
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: selectedProfile == nil ? "link" : "network")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    Text(verbatim: selectedProfile?.name ?? (selection == .setup ? "Mac MCP setup" : "Mac MCP"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(WorkspaceStyle.surfaceInput, in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous))
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .accessibilityLabel("Select connector")
            .accessibilityValue(selectedProfile?.name ?? (selection == .setup ? "Mac MCP setup" : "Mac MCP"))
            .accessibilityIdentifier("connectors.selector")

            Button {
                editor = EditorRequest(profile: nil)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(WorkspaceButton(restingFill: true))
            .accessibilityLabel("Add connector")
            .accessibilityIdentifier("connectors.add")
            .help("Add MCP connector")
        }
    }

    private func profileDetails(_ profile: ConnectorProfile) -> some View {
        let observation = profilesModel.observations[profile.id] ?? .notChecked
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: ConnectorPresentation.icon(observation.state))
                        .font(.system(size: 19, weight: .medium))
                        .accessibilityHidden(true)
                    Text(ConnectorPresentation.title(observation.state))
                        .font(.system(size: 20, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(ConnectorPresentation.color(observation.state))
                .accessibilityIdentifier("connectors.profile-status")
                Spacer(minLength: 4)
                if let checkedAt = observation.checkedAt {
                    TimelineView(.periodic(from: checkedAt, by: 10)) { context in
                        let age = Int(max(0, context.date.timeIntervalSince(checkedAt)))
                        Text(age < 60 ? "Checked \\(age)s ago" : "Checked \\(age / 60)m ago")
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("MCP endpoint")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                        Text(verbatim: profile.url.absoluteString)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(profile.url.absoluteString)
                    }
                    Spacer(minLength: 0)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(profile.url.absoluteString, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .frame(width: 28, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
                    .accessibilityLabel("Copy MCP URL")
                    .accessibilityIdentifier("connectors.copy-url")
                    .help("Copy MCP URL")

                    Button {
                        ConnectorCommandCopy.copyCodex(
                            url: profile.url,
                            name: profile.name,
                            requiresOAuth: observation.state == .authRequired
                        )
                    } label: {
                        Image(systemName: "terminal")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .frame(width: 28, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
                    .accessibilityLabel("Copy Codex setup command")
                    .accessibilityIdentifier("connectors.copy-codex")
                    .help("Copy codex mcp add command; login if authorization is required")
                }
                .padding(.vertical, 9)

                if let code = observation.httpStatus {
                    detailRow("HTTP response", value: String(code))
                }
                if let verified = observation.oauthDiscoveryVerified {
                    detailRow("OAuth discovery", value: verified ? "Verified" : "Unverified")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 3)
            .background(WorkspaceStyle.group, in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous))

            if observation.state == .authRequired {
                Text("The endpoint requires authorization. PortsKiller has not signed in or obtained access.")
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else if observation.state == .reachable {
                Text("The MCP endpoint answered without authentication. No credentials are saved.")
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                profileButton("Check", symbol: "arrow.clockwise", disabled: observation.state == .checking) {
                    Task { await profilesModel.check(id: profile.id) }
                }
                profileButton("Edit", symbol: "pencil") {
                    editor = EditorRequest(profile: profile)
                }
                Spacer(minLength: 0)
                profileButton("Remove", symbol: "trash", destructive: true) {
                    removing = profile
                }
            }
            if let notice = profilesModel.notice, !notice.isEmpty {
                Text(verbatim: notice)
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("connectors.profile-detail")
    }

    private func detailRow(_ name: String, value: String) -> some View {
        HStack(spacing: 10) {
            Text(name)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
            Spacer(minLength: 4)
            Text(verbatim: value)
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(WorkspaceStyle.mutedInk)
        }
        .padding(.vertical, 9)
    }

    private func profileButton(_ title: String, symbol: String, disabled: Bool = false, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .medium))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(disabled ? WorkspaceStyle.disabledInk : WorkspaceStyle.inkPrimary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceButton(restingFill: true, destructive: destructive))
        .disabled(disabled)
        .accessibilityIdentifier("connectors.\(title.lowercased())")
    }
}

private struct ConnectorEditorView: View {
    let profile: ConnectorProfile?
    @ObservedObject var model: ConnectorProfilesModel
    let onSave: (UUID) -> Void
    let onCancel: () -> Void
    @ConnectorState private var name: String
    @ConnectorState private var endpoint: String
    @ConnectorState private var error: String?

    init(profile: ConnectorProfile?, model: ConnectorProfilesModel, onSave: @escaping (UUID) -> Void, onCancel: @escaping () -> Void) {
        self.profile = profile
        self.model = model
        self.onSave = onSave
        self.onCancel = onCancel
        _name = ConnectorState(initialValue: profile?.name ?? "")
        _endpoint = ConnectorState(initialValue: profile?.url.absoluteString ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(profile == nil ? "Add MCP connector" : "Edit MCP connector")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.ink)
            WorkspaceTextField(placeholder: "Connector name", text: $name, height: 34, identifier: "connectors.editor-name")
            WorkspaceTextField(placeholder: "https://example.com/mcp", text: $endpoint, monospaced: true, height: 34, identifier: "connectors.editor-url")
            Text("HTTPS or local loopback HTTP. Do not include credentials or access tokens in the URL.")
                .font(.system(size: 11.5))
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .fixedSize(horizontal: false, vertical: true)
            if let error {
                Text(verbatim: error)
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceStyle.negative)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer()
                Button(action: onCancel) {
                    Text("Cancel")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButton(restingFill: true))
                .keyboardShortcut(.cancelAction)
                Button {
                    save()
                } label: {
                    Text("Save")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspacePrimaryButton())
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("connectors.editor-save")
            }
        }
        .padding(20)
        .frame(width: 390)
    }

    private func save() {
        if let profile {
            if model.update(id: profile.id, name: name, url: endpoint) {
                onSave(profile.id)
                return
            }
        } else if model.add(name: name, url: endpoint), let saved = model.profiles.last {
            onSave(saved.id)
            return
        }
        error = model.notice ?? "Could not save the connector."
    }
}
