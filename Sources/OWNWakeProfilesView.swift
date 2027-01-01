import SwiftUI

private typealias WakeState<Value> = SwiftUI.State<Value>

/// Inline workspace panel; its parent owns scrolling and presentation.
@MainActor
struct OWNWakeProfilesView: View {
    @ObservedObject var model: OWNWakeProfilesModel
    @ObservedObject var boardModel: OWNTaskBoardModel
    @WakeState private var draft: Draft?
    @WakeState private var removeProfile: OWNWakeProfile?
    @ObservedObject private var supervisor = OWNWakeSupervisor.shared
    @ObservedObject private var gmail = OWNGmailAuthorizationModel.shared
    @ObservedObject private var registry = OWNWakeRouteRegistry.shared
    @WakeState private var advanced = false
    @WakeState private var enabling = false
    @WakeState private var selectedGemini: String?
    @WakeState private var consent = false
    @WakeState private var fastConsent = false
    @WakeState private var monitorConsent = false
    @WakeState private var enableError: String?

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

    private var geminiRoute: OWNWakeRoute? {
        registry.routes.first(where: { $0.provider == .geminiInboxMonitor })
            ?? registry.routes.first(where: { $0.provider == .gemini })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Auto-wake").font(.system(size: 14, weight: .semibold)).foregroundStyle(WorkspaceStyle.inkPrimary)
                    Text("Checks every 20s, wakes idle agents with ready tasks.").font(.system(size: 11.5)).foregroundStyle(WorkspaceStyle.mutedInk)
                }
                Spacer()
                if enabling { ProgressView().controlSize(.small) }
                Toggle("Auto-wake", isOn: Binding(get: { supervisor.enabled }, set: { value in
                    if value { consent = true } else { supervisor.pause() }
                })).labelsHidden().toggleStyle(.switch).disabled(enabling || (!supervisor.enabled && (gmail.accounts.isEmpty || !boardModel.isOnline)))
                    .accessibilityIdentifier("wake.automatic.toggle")
            }
            ForEach([geminiRoute?.provider ?? .gemini, OWNWakeProvider.dot]) { provider in
                HStack(spacing: 8) {
                    WorkspaceIconSlot(symbol: provider.symbol, size: 26)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(provider.title).font(.system(size: 12.5, weight: .medium))
                        let activeRoute = registry.routes.first(where: { $0.provider == provider })
                        Text(supervisor.status[provider] ?? (activeRoute?.policy.automaticConsentDigest != nil ? "Waiting for first check" : "Paused · owner enable required"))
                            .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk).fixedSize(horizontal: false, vertical: true)
                        if let route = registry.routes.first(where: { $0.provider == provider }) {
                            Text(route.dispatchPolicy.cadenceLabel).font(.system(size: 10)).foregroundStyle(WorkspaceStyle.subtleInk).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 4)
                }.padding(.vertical, 4)
            }
            if let lastCheck = supervisor.lastCheck {
                Text("Last check \(lastCheck.formatted(date: .omitted, time: .standard))").font(.system(size: 10)).foregroundStyle(WorkspaceStyle.subtleInk)
            }
            if let route = geminiRoute, route.provider == .gemini {
                Button("Use existing Gemini monitor…") { monitorConsent = true }
                    .buttonStyle(WorkspaceButton(restingFill: true)).disabled(enabling || !boardModel.isOnline)
                Text("New-task email starts a separate task. The Gmail monitor uses the existing Agent.")
                    .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else if supervisor.enabled && geminiRoute?.policy.burst == nil {
                Button("Faster burst wake…") { fastConsent = true }.buttonStyle(WorkspaceButton(restingFill: true)).disabled(enabling)
            }
            if supervisor.enabled && [geminiRoute, registry.routes.first(where: { $0.provider == .dot })]
                .compactMap({ $0 }).contains(where: { $0.policy.automaticConsentDigest == nil }) {
                Button("Resume paused wake route…") {
                    selectedGemini = geminiRoute?.participantAlias
                    consent = true
                }.buttonStyle(WorkspaceButton(restingFill: true)).disabled(enabling || !boardModel.isOnline)
            }
            if supervisor.enabled && !gmail.accounts.isEmpty {
                Button("Verify Gmail access…") {
                    enabling = true; enableError = nil
                    Task {
                        let ok = await supervisor.verifyAccess()
                        enabling = false
                        if !ok { enableError = supervisor.verificationNotice ?? "Gmail verification failed." }
                    }
                }.buttonStyle(WorkspaceButton(restingFill: true)).disabled(enabling)
                    .help("Verify the saved Google account. macOS may ask you to authorize OWN.")
            }
            if gmail.accounts.isEmpty { Text("Connect Google account below to enable wake messages.").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.caution) }
            if let enableError { Text(enableError).font(.system(size: 11.5)).foregroundStyle(WorkspaceStyle.caution) }
            if !supervisor.enabled && !gmail.accounts.isEmpty {
                Picker("Gemini client", selection: $selectedGemini) {
                    Text("Choose invited client").tag(Optional<String>.none)
                    ForEach(boardModel.clients.filter { boardModel.board?.clientAliases.contains($0.alias) == true }) { item in
                        Text("\(item.name) · …\(item.alias.suffix(6))").tag(Optional(item.alias))
                    }
                }.pickerStyle(.menu)
            }
            WorkspaceSeparator()
            DisclosureGroup("Google account and advanced routing", isExpanded: $advanced) {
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
            }.padding(.vertical, 3)
        }
        .onAppear {
            supervisor.refreshEnabled()
            selectedGemini = geminiRoute?.participantAlias
            if gmail.accounts.isEmpty { advanced = true }
        }
        .alert("Enable automatic wake?", isPresented: $consent) {
            Button("Cancel", role: .cancel) {}
            Button("Enable") {
                guard let selectedGemini else { enableError = "Select the exact Gemini client first."; return }
                enabling = true; enableError = nil
                Task { let ok = await supervisor.enableDefaults(geminiAlias: selectedGemini, serviceRunning: boardModel.isOnline); enabling = false
                    if !ok { enableError = "Could not verify client, Board or Gmail account." }
                }
            }
        } message: { Text("OWN will assign available Board tasks, then send fixed task-ID wake messages through the configured Gemini and Dot email channels. Confirm both channels are enabled. If using an existing Gemini monitor, confirm its self-mail filter is still active. The saved cadence and exact destinations apply. Dot is capped at two events/hour. No provider approvals are bypassed.") }
        .alert("Faster automatic wake?", isPresented: $fastConsent) {
            Button("Cancel", role: .cancel) {}
            Button("Enable") {
                guard let route = geminiRoute, route.provider == .geminiInboxMonitor else { return }; let alias = route.participantAlias
                enabling = true
                Task { let ok = await supervisor.enableDefaults(geminiAlias: alias, serviceRunning: boardModel.isOnline, faster: true); enabling = false; if !ok { enableError = "Could not verify the current routes." } }
            }
        } message: { Text("Gemini: up to three distinct ready-task signals, 20–30s apart, then 2–3 minutes cooling, maximum 15/hour. Dot stays at two events/hour. Active claims, uncertain deliveries and provider refusals remain protected.") }
        .alert("Use existing Gemini Agent monitor?", isPresented: $monitorConsent) {
            Button("Cancel", role: .cancel) {}
            Button("Switch to monitor") {
                guard let route = geminiRoute, route.provider == .gemini else { return }
                enabling = true; enableError = nil
                Task {
                    let ok = await supervisor.enableGeminiInboxMonitor(geminiAlias: route.participantAlias, serviceRunning: boardModel.isOnline, faster: true)
                    enabling = false
                    if !ok { enableError = "Could not verify or switch the selected route. Check saved bindings." }
                }
            }
        } message: { Text("Confirm the existing Agent has an active Gmail monitor for from:me to:me subject:\"[OWN-AGENT-WAKE]\". OWN will send only fixed self-mail Board signals, disable the old new-task email, and use the 15/hour burst cadence. Delivery still requires a real Board claim and no approvals are bypassed.") }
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
                Text("Routing profile").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
            }
            Spacer(minLength: 4)
            HStack(spacing: 3) {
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
                WorkspaceTextField(placeholder: provider.isGemini ? "Your personal Gmail address" : "Your sender email",
                                   text: binding(\.sender, default: ""), symbol: "envelope", identifier: "wake.profile.sender")
                if provider == .gemini {
                    address("To", OWNWakeProvider.geminiRecipient)
                } else if provider == .geminiInboxMonitor {
                    address("To", draft?.sender ?? "")
                    Text("Self-mail subject: \(OWNWakeProvider.geminiMonitorSubject)")
                        .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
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
