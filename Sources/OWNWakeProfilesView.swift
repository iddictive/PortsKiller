import SwiftUI

private typealias WakeState<Value> = SwiftUI.State<Value>

/// Inline workspace panel; its parent owns scrolling and presentation.
@MainActor
struct OWNWakeProfilesView: View {
    @ObservedObject var model: OWNWakeProfilesModel
    @ObservedObject var boardModel: OWNTaskBoardModel
    @WakeState private var draft: Draft?
    @WakeState private var removeProfile: OWNWakeProfile?

    init(boardModel: OWNTaskBoardModel, model: OWNWakeProfilesModel = .shared) {
        self.boardModel = boardModel
        self.model = model
    }

    private struct Draft {
        var id: UUID?
        var name = ""
        var provider: OWNWakeProvider = .gemini
        var sender = ""
        var recipient = ""

        init() {}
        init(_ value: OWNWakeProfile) {
            id = value.id; name = value.name; provider = value.provider
            sender = value.sender ?? ""; recipient = value.recipient ?? ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            OWNGmailAccountsView()
            WorkspaceSeparator()
            HStack {
                Text("Wake profiles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Spacer(minLength: 4)
                Button {
                    draft = Draft()
                } label: {
                    Label("Add profile", systemImage: "plus")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                }
                .buttonStyle(WorkspaceButton(restingFill: true))
                .disabled(!model.isWritable || draft != nil)
            }
            if model.profiles.isEmpty && draft == nil {
                Text("No wake profiles")
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .padding(.vertical, 7)
            }
            ForEach(model.profiles) { profile in
                row(profile)
                if draft?.id == profile.id, draft != nil { editor }
                WorkspaceSeparator()
            }
            if let draft, draft.id == nil {
                editor
            }
            if let notice = model.notice {
                Text(notice)
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceStyle.caution)
                    .fixedSize(horizontal: false, vertical: true)
            }
            WorkspaceSeparator()
            OWNWakeRoutesView(boardModel: boardModel, profilesModel: model)
        }
        .confirmationDialog(
            "Remove wake profile?",
            isPresented: Binding(get: { removeProfile != nil }, set: { if !$0 { removeProfile = nil } }),
            titleVisibility: .visible,
            presenting: removeProfile
        ) { profile in
            Button("Remove profile", role: .destructive) {
                _ = model.remove(id: profile.id)
                removeProfile = nil
            }
            Button("Cancel", role: .cancel) { removeProfile = nil }
        } message: { _ in
            Text("Only the saved routing settings will be removed. No account or agent access will change.")
        }
    }

    private func row(_ profile: OWNWakeProfile) -> some View {
        HStack(alignment: .top, spacing: 8) {
            WorkspaceIconSlot(symbol: profile.provider.symbol, size: 26)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(verbatim: profile.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                        .lineLimit(1)
                    Text(profile.provider.title)
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .lineLimit(1)
                }
                if let sender = profile.sender, let recipient = profile.recipient {
                    address("From", sender)
                    address("To", recipient)
                }
                Text(profile.status)
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.caution)
            }
            Spacer(minLength: 4)
            HStack(spacing: 3) {
                Toggle("Enable", isOn: .constant(profile.isEnabled))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .disabled(true)
                    .help("Enable requires an independently verified transport.")
                Button {} label: {
                    Image(systemName: "paperplane")
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(WorkspaceButton())
                .disabled(!profile.canTest)
                .help("Test delivery requires verified transport.")
                .accessibilityLabel("Test delivery")
                Button { draft = Draft(profile) } label: {
                    Image(systemName: "pencil")
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(WorkspaceButton())
                .disabled(!model.isWritable || draft != nil)
                .help("Edit profile")
                .accessibilityLabel("Edit profile")
                Button { removeProfile = profile } label: {
                    Image(systemName: "trash")
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(WorkspaceButton(destructive: true))
                .disabled(!model.isWritable || draft != nil)
                .help("Remove profile")
                .accessibilityLabel("Remove profile")
            }
            .font(.system(size: 12))
            .foregroundStyle(WorkspaceStyle.mutedInk)
        }
        .padding(.vertical, 6)
    }

    private func address(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .frame(width: 31, alignment: .leading)
            Text(verbatim: value)
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.system(size: 11))
        .accessibilityElement(children: .combine)
        .help(value)
    }

    private func binding<T>(_ keyPath: WritableKeyPath<Draft, T>, default fallback: T) -> Binding<T> {
        Binding(get: { draft?[keyPath: keyPath] ?? fallback },
                set: { value in draft?[keyPath: keyPath] = value })
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Provider", selection: Binding(
                get: { draft?.provider ?? .gemini },
                set: { provider in
                    guard draft?.provider != provider else { return }
                    draft?.provider = provider; draft?.sender = ""; draft?.recipient = ""
                }
            )) {
                ForEach(OWNWakeProvider.allCases) { provider in
                    Text(provider.title).tag(provider)
                }
            }
            .pickerStyle(.menu)
            WorkspaceTextField(placeholder: "Profile name", text: binding(\.name, default: ""), identifier: "wake.profile.name")
            if let provider = draft?.provider, provider.usesEmail {
                WorkspaceTextField(placeholder: provider == .gemini ? "Your personal Gmail address" : "Your sender email",
                                   text: binding(\.sender, default: ""), symbol: "envelope", identifier: "wake.profile.sender")
                if provider == .gemini {
                    address("To", OWNWakeProvider.geminiRecipient)
                } else {
                    WorkspaceTextField(placeholder: "Your Dotmail recipient", text: binding(\.recipient, default: ""),
                                       symbol: "envelope", identifier: "wake.profile.recipient")
                }
                Text("Save routing only. Sender verification and delivery require transport setup.")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Save a profile for later setup. This route cannot run yet.")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            }
            HStack {
                Spacer(minLength: 0)
                Button("Cancel") { draft = nil }
                    .buttonStyle(.borderless)
                Button {
                    guard let draft else { return }
                    let email = draft.provider.usesEmail
                    let sent = model.save(id: draft.id, name: draft.name, provider: draft.provider,
                                          sender: email ? draft.sender : "",
                                          recipient: draft.provider == .dot ? draft.recipient : "")
                    if sent { self.draft = nil }
                } label: {
                    Text("Save")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 14)
                        .frame(height: 28)
                }
                .buttonStyle(WorkspacePrimaryButton())
                .disabled(!model.isWritable)
            }
        }
        .padding(10)
        .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius))
    }
}
