import SwiftUI
import UniformTypeIdentifiers

private typealias GmailState<Value> = SwiftUI.State<Value>

/// Owner-only account consent and metadata; not an email sending surface.
@MainActor
struct OWNGmailAccountsView: View {
    @ObservedObject var model: OWNGmailAuthorizationModel
    @GmailState private var importing = false
    @GmailState private var pasteImport = false
    @GmailState private var pastedClient = ""
    @GmailState private var disconnecting: OWNGmailAccount?
    @GmailState private var notice: String?

    init(model: OWNGmailAuthorizationModel = .shared) { self.model = model }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Google accounts")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Spacer(minLength: 4)
                Button { importing = true } label: {
                    Label("Import Desktop client", systemImage: "square.and.arrow.down")
                        .font(.system(size: 12, weight: .medium)).padding(.horizontal, 8).frame(height: 28)
                }
                .buttonStyle(WorkspaceButton(restingFill: true))
                .disabled(model.isBusy || !model.isWritable)
                Button("Paste JSON…") { pasteImport = true }
                    .buttonStyle(WorkspaceButton(restingFill: true))
                    .disabled(model.isBusy || !model.isWritable)
                    .accessibilityIdentifier("wake.gmail.paste-json")
                if model.isBusy {
                    Button("Cancel") { model.cancel() }
                        .buttonStyle(.borderless)
                } else {
                    Button { connect(nil) } label: {
                        Label("Connect", systemImage: "plus")
                            .font(.system(size: 12, weight: .medium)).padding(.horizontal, 8).frame(height: 28)
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true))
                    .disabled(!model.isConfigured || !model.isWritable)
                }
            }
            Text(model.isConfigured ? "Desktop OAuth client configured · Grant checked on use" : "Import a Google Cloud OAuth Desktop client JSON to connect.")
                .font(.system(size: 11))
                .foregroundStyle(model.isConfigured ? WorkspaceStyle.mutedInk : WorkspaceStyle.caution)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(model.accounts) { account in
                HStack(spacing: 8) {
                    WorkspaceIconSlot(symbol: "person.crop.circle")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: account.email)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                        Text("Previously verified · Send only")
                            .font(.system(size: 11))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                    }
                    Spacer(minLength: 4)
                    Button { connect(account.id) } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 28, height: 26)
                    }
                    .buttonStyle(WorkspaceButton())
                    .help("Reconnect account")
                    .accessibilityLabel("Reconnect account")
                    .disabled(model.isBusy || !model.isWritable)
                    Button { disconnecting = account } label: {
                        Image(systemName: "person.crop.circle.badge.minus").frame(width: 28, height: 26)
                    }
                    .buttonStyle(WorkspaceButton(destructive: true))
                    .help("Disconnect account locally")
                    .accessibilityLabel("Disconnect account locally")
                    .disabled(model.isBusy || !model.isWritable)
                }.padding(.vertical, 4)
                WorkspaceSeparator()
            }
            if let message = notice ?? model.notice {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.caution)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .sheet(isPresented: $pasteImport, onDismiss: { pastedClient = "" }) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Desktop OAuth client").font(.system(size: 15, weight: .semibold))
                Text("Paste the JSON exported from your Google Cloud Desktop OAuth client. OWN stores the client secret in Keychain, not the Board or project files.")
                    .font(.system(size: 12)).foregroundStyle(WorkspaceStyle.mutedInk).fixedSize(horizontal: false, vertical: true)
                WorkspaceSecureField(placeholder: "Desktop client JSON", text: $pastedClient, height: 34)
                    .accessibilityIdentifier("wake.gmail.client-json")
                HStack { Spacer(); Button("Cancel") { pastedClient = ""; pasteImport = false }.buttonStyle(WorkspaceButton()).keyboardShortcut(.cancelAction)
                    Button("Import") {
                        defer { pastedClient = "" }
                        do { try model.importDesktopClient(Data(pastedClient.utf8)); notice = nil; pasteImport = false }
                        catch let failure as OWNGmailAuthFailure { notice = failure.localizedDescription }
                        catch { notice = "Could not import the Desktop client JSON." }
                    }.buttonStyle(WorkspacePrimaryButton()).disabled(pastedClient.isEmpty || pastedClient.utf8.count > 65536)
                }
                if let notice { Text(notice).font(.system(size: 11)).foregroundStyle(WorkspaceStyle.caution) }
            }.padding(18).frame(width: 440)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let file = try result.get()
                let accessed = file.startAccessingSecurityScopedResource()
                defer { if accessed { file.stopAccessingSecurityScopedResource() } }
                let metadata = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard metadata.isRegularFile == true, let size = metadata.fileSize, size <= 65536 else {
                    throw OWNGmailAuthFailure.invalidClient
                }
                let input = try FileHandle(forReadingFrom: file)
                defer { try? input.close() }
                guard let bytes = try input.read(upToCount: 65537), bytes.count <= 65536 else {
                    throw OWNGmailAuthFailure.invalidClient
                }
                try model.importDesktopClient(bytes)
                notice = nil
            } catch let failure as OWNGmailAuthFailure { notice = failure.localizedDescription }
            catch { notice = "Could not import the Desktop client JSON." }
        }
        .confirmationDialog("Disconnect account from OWN?",
                            isPresented: Binding(get: { disconnecting != nil }, set: { if !$0 { disconnecting = nil } }),
                            titleVisibility: .visible, presenting: disconnecting) { account in
            Button("Disconnect", role: .destructive) {
                do { try model.disconnect(accountID: account.id); notice = nil }
                catch { notice = "Could not remove the local account credential." }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("OWN will remove its local refresh credential. To revoke Google's grant for the cloud project, use your Google Account security settings.")
        }
    }

    private func connect(_ account: String?) {
        notice = nil
        Task {
            do { try await model.connect(reconnectAccountID: account) }
            catch let failure as OWNGmailAuthFailure { notice = failure.localizedDescription }
            catch { notice = "Google authorization could not complete." }
        }
    }
}
