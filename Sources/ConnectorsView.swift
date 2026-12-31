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

/// The workspace exposes this Mac to other authorized clients. It never asks
/// the owner to add an unrelated remote MCP endpoint to use their own Mac.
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
    @ConnectorState private var bridgeSection: GeminiBridgeSection = .status

    private var showingSetup: Bool {
        selection == .setup || bridgeModel.snapshot.state == .notInstalled
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            hostToolbar

            if showingSetup {
                ConnectorSetupView()
            } else {
                GeminiBridgeView(model: bridgeModel, section: bridgeSection) {
                    selection = .setup
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("workspace.connectors")
        .onAppear {
            if case .profile = selection { selection = .managedGemini }
        }
    }

    private var hostToolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                hostIdentity.fixedSize()
                Spacer(minLength: 6)
                if !showingSetup { bridgeModes.fixedSize() }
                setupAction
                storageButton
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    hostIdentity
                    Spacer(minLength: 4)
                    setupAction
                    storageButton
                }
                if !showingSetup { bridgeModes.fixedSize() }
            }
        }
    }

    private var hostIdentity: some View {
        HStack(spacing: 8) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("This Mac")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                if let host = Host.current().localizedName, !host.isEmpty {
                    Text(verbatim: host)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 145, alignment: .leading)
                }
            }
        }
        .accessibilityIdentifier("remote-access.host")
    }

    private var bridgeModes: some View {
        WorkspaceSegmentedControl(
            options: GeminiBridgeSection.allCases, selection: $bridgeSection,
            title: \.rawValue, horizontalPadding: 10, height: 24,
            trackColor: WorkspaceStyle.surfaceRail, activeColor: WorkspaceStyle.selected
        )
        .accessibilityIdentifier("gemini-bridge.section")
    }

    @ViewBuilder
    private var setupAction: some View {
        if !showingSetup || bridgeModel.snapshot.installationPresent {
            Button {
                selection = showingSetup ? .managedGemini : .setup
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: showingSetup ? "chevron.left" : "gearshape")
                        .font(.system(size: 11.5, weight: .medium))
                    Text(showingSetup ? "Back" : "Setup")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .padding(.horizontal, 8)
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
            .accessibilityIdentifier("remote-access.setup")
            .help(showingSetup ? "Back to this Mac" : "Configure remote access")
        }
    }

    private var storageButton: some View {
        Button {
            NSWorkspace.shared.open(PortsKillerStorage.appDirectory)
        } label: {
            Image(systemName: "folder")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceButton(restingFill: true))
        .disabled(!FileManager.default.fileExists(atPath: PortsKillerStorage.appDirectory.path))
        .accessibilityLabel("Open Storage")
        .accessibilityIdentifier("connectors.storage")
        .help("Open PortsKiller Storage")
    }
}
