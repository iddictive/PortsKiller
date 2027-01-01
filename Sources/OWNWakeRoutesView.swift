import SwiftUI

private typealias RouteState<Value> = SwiftUI.State<Value>

/// Owner-only binding editor inside the existing Wake panel. Account metadata
/// and the authenticated Board observation are the only selectable sources.
/// This view never dispatches, enables a new route, or persists credentials.
@MainActor
struct OWNWakeRoutesView: View {
    @ObservedObject var boardModel: OWNTaskBoardModel
    @ObservedObject var registry: OWNWakeRouteRegistry
    @ObservedObject var profilesModel: OWNWakeProfilesModel
    @ObservedObject var gmailModel: OWNGmailAuthorizationModel
    @RouteState private var draft: Draft?
    @RouteState private var removing: OWNWakeRoute?
    @RouteState private var checking = false
    @RouteState private var notice: String?
    @RouteState private var verification: Task<Void, Never>?
    @RouteState private var verificationGeneration = UUID()

    init(boardModel: OWNTaskBoardModel,
         registry: OWNWakeRouteRegistry = .shared,
         profilesModel: OWNWakeProfilesModel = .shared,
         gmailModel: OWNGmailAuthorizationModel = .shared) {
        self.boardModel = boardModel
        self.registry = registry
        self.profilesModel = profilesModel
        self.gmailModel = gmailModel
    }

    private struct Draft: Equatable {
        var routeID: UUID?
        let identity: OWNTaskBoardIdentity
        var alias: String?
        var profileID: UUID?
        var accountID: String?
        var cooldownSeconds = 300
        var hourlyLimit = 3
        var burst: OWNWakeRoutePolicy.Burst? = nil

        init(identity: OWNTaskBoardIdentity) { self.identity = identity }
        init(identity: OWNTaskBoardIdentity, route: OWNWakeRoute) {
            self.identity = identity
            routeID = route.id
            alias = route.participantAlias
            profileID = route.profileID
            accountID = route.gmailAccountID
            cooldownSeconds = route.policy.cooldownSeconds
            hourlyLimit = route.dispatchPolicy.maxAttemptsPerHour
            burst = route.dispatchPolicy.burst
        }
    }

    private struct BindingCandidate: Equatable {
        let identity: OWNTaskBoardIdentity
        let participant: OWNTaskBoardClient
        let profile: OWNWakeProfile
        let account: OWNGmailAccount
    }

    /// An online, authenticated response is necessary but a legacy Board
    /// without stable identity remains unbindable. Never derive IDs from a name.
    private var liveIdentity: OWNTaskBoardIdentity? {
        guard boardModel.isOnline, boardModel.board?.projectName != nil else { return nil }
        return boardModel.identity
    }

    /// Membership in the saved list alone is insufficient; eligible OAuth
    /// participants must also appear in the current authenticated response.
    private var participants: [OWNTaskBoardClient] {
        guard liveIdentity != nil, let board = boardModel.board else { return [] }
        return boardModel.clients.filter { board.clientAliases.contains($0.alias) }
    }

    private var emailProfiles: [OWNWakeProfile] {
        profilesModel.profiles.filter { $0.provider.usesEmail }
    }

    private func matchingAccounts(_ profile: OWNWakeProfile?) -> [OWNGmailAccount] {
        guard gmailModel.isConfigured, gmailModel.isWritable,
              let profile, profile.provider.usesEmail, let sender = profile.sender else { return [] }
        return gmailModel.accounts.filter {
            $0.email.caseInsensitiveCompare(sender) == .orderedSame
        }
    }

    private var canAdd: Bool {
        liveIdentity != nil && !participants.isEmpty && !emailProfiles.isEmpty
            && registry.isWritable && gmailModel.isConfigured && gmailModel.isWritable
            && !checking && draft == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Text("Device routes")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Spacer(minLength: 4)
                Button {
                    guard let identity = liveIdentity else { return }
                    notice = nil
                    draft = Draft(identity: identity)
                } label: {
                    Label("Add route", systemImage: "plus")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 8).frame(height: 28)
                }
                .buttonStyle(WorkspaceButton(restingFill: true))
                .disabled(!canAdd)
                .accessibilityIdentifier("wake.routes.add")
            }
            hostStatus
            if registry.routes.isEmpty && draft == nil {
                Text("No device routes")
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .padding(.vertical, 5)
            }
            ForEach(registry.routes) { route in
                routeRow(route)
                if draft?.routeID == route.id { editor }
                WorkspaceSeparator()
            }
            if let draft, draft.routeID == nil { editor }
            if let message = notice ?? registry.notice {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.caution)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .confirmationDialog(
            "Remove device route?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible, presenting: removing
        ) { route in
            Button("Remove route", role: .destructive) {
                _ = registry.remove(id: route.id)
                removing = nil
            }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: { _ in
            Text("Only this binding will be removed. The Google account, wake profile and Board participant stay connected.")
        }
        .onDisappear { cancelVerification() }
    }

    @ViewBuilder private var hostStatus: some View {
        if let identity = liveIdentity {
            HStack(spacing: 5) {
                Image(systemName: "desktopcomputer")
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                Text(verbatim: "This Mac · \(short(identity.deviceID))")
                    .lineLimit(1)
                Text("·")
                Text(verbatim: boardModel.board?.projectName ?? "Board")
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.system(size: 11))
            .foregroundStyle(WorkspaceStyle.mutedInk)
            if participants.isEmpty {
                statusText("Invite a connected Board participant first.")
            } else if emailProfiles.isEmpty {
                statusText("Add an email wake profile first.")
            } else if !gmailModel.isConfigured || !gmailModel.isWritable {
                statusText("Connect a Google account above.")
            }
        } else {
            statusText("Verified device and Board identity unavailable.")
        }
    }

    private func short(_ id: UUID) -> String { String(id.uuidString.prefix(8)).lowercased() }

    private func statusText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(WorkspaceStyle.caution)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func sameBoard(_ route: OWNWakeRoute) -> Bool {
        guard let identity = liveIdentity else { return false }
        return route.deviceID == identity.deviceID && route.boardID == identity.boardID
    }

    /// A stored OAuth account is previously verified metadata, not a live
    /// credential. No route is shown as delivering or ready to dispatch.
    private func routeStatus(_ route: OWNWakeRoute) -> String {
        guard let identity = liveIdentity else { return "Board verification unavailable" }
        guard identity.deviceID == route.deviceID, identity.boardID == route.boardID else {
            return "Different device or Board"
        }
        guard (route.provider == .dot && route.participantAlias == "owner") || participants.contains(where: { $0.alias == route.participantAlias }) else {
            return "Participant unavailable or removed"
        }
        guard let profile = profilesModel.profiles.first(where: { $0.id == route.profileID }),
              profile.provider == route.provider else {
            return "Wake profile missing or changed"
        }
        guard profile.provider.usesEmail else { return "Provider unavailable" }
        guard let account = gmailModel.accounts.first(where: { $0.id == route.gmailAccountID }),
              gmailModel.isConfigured, gmailModel.isWritable else {
            return "Google account disconnected or unknown"
        }
        guard profile.sender?.caseInsensitiveCompare(account.email) == .orderedSame else {
            return "Sender account does not match profile"
        }
        guard boardModel.board?.enabled == true else { return "Board sharing is off" }
        if route.provider == .dot { return "Recipient and delivery unverified" }
        if route.provider == .geminiInboxMonitor { return "Self-mail monitor · delivery unverified" }
        return "Delivery unverified"
    }

    private func routeRow(_ route: OWNWakeRoute) -> some View {
        let profile = profilesModel.profiles.first { $0.id == route.profileID }
        let account = gmailModel.accounts.first { $0.id == route.gmailAccountID }
        let participant = sameBoard(route)
            ? (route.provider == .dot && route.participantAlias == "owner" ? "Dot owner queue" : participants.first(where: { $0.alias == route.participantAlias })?.name)
            : nil
        return HStack(alignment: .top, spacing: 8) {
            WorkspaceIconSlot(symbol: route.provider.symbol, size: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: "\(profile?.name ?? route.provider.title) · \(participant ?? "Client \(route.participantAlias.prefix(8))")")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .lineLimit(1)
                if let account {
                    Text(verbatim: account.email)
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .lineLimit(1).truncationMode(.middle)
                }
                Text(verbatim: "Device \(short(route.deviceID)) · Board \(short(route.boardID))")
                    .font(.system(size: 10))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(1)
                Text(verbatim: "\(route.policy.ownerOptIn ? "Consent saved" : "Disabled") · \(routeStatus(route)) · \(route.dispatchPolicy.cadenceLabel)")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.caution)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            HStack(spacing: 3) {
                Button {
                    _ = registry.setOwnerOptIn(id: route.id, enabled: false)
                } label: {
                    Image(systemName: "pause.circle").frame(width: 26, height: 26)
                }
                .buttonStyle(WorkspaceButton())
                .disabled(!registry.isWritable || checking || !route.policy.ownerOptIn)
                .accessibilityLabel("Disable route")
                .help(route.policy.ownerOptIn ? "Disable route" : "Route is disabled")
                Button {
                    guard let identity = liveIdentity, sameBoard(route) else { return }
                    notice = nil
                    draft = Draft(identity: identity, route: route)
                } label: {
                    Image(systemName: "pencil").frame(width: 26, height: 26)
                }
                .buttonStyle(WorkspaceButton())
                .disabled(!registry.isWritable || !sameBoard(route) || draft != nil || checking)
                .accessibilityLabel("Edit route")
                .help("Edit route")
                Button { removing = route } label: {
                    Image(systemName: "trash").frame(width: 26, height: 26)
                }
                .buttonStyle(WorkspaceButton(destructive: true))
                .disabled(!registry.isWritable || checking || draft != nil)
                .accessibilityLabel("Remove route")
                .help("Remove route")
            }
            .font(.system(size: 12))
            .foregroundStyle(WorkspaceStyle.mutedInk)
        }
        .padding(.vertical, 4)
    }

    private func binding<T>(_ keyPath: WritableKeyPath<Draft,T>, fallback: T) -> Binding<T> {
        .init(get: { draft?[keyPath: keyPath] ?? fallback },
              set: { value in draft?[keyPath: keyPath] = value })
    }

    private var editor: some View {
        let profile = emailProfiles.first { $0.id == draft?.profileID }
        let accounts = matchingAccounts(profile)
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Participant", selection: binding(\.alias, fallback: nil)) {
                Text("Select participant").tag(Optional<String>.none)
                ForEach(participants) { participant in
                    Text(verbatim: "\(participant.name) [\(participant.alias.prefix(8))]")
                        .tag(Optional(participant.alias))
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("wake.route.participant")
            Picker("Profile", selection: Binding<UUID?>(
                get: { draft?.profileID },
                set: { id in
                    guard draft?.profileID != id else { return }
                    draft?.profileID = id
                    draft?.accountID = nil
                    if let selected = emailProfiles.first(where: { $0.id == id }) {
                        if selected.provider != .geminiInboxMonitor { draft?.burst = nil }
                        draft?.hourlyLimit = selected.provider == .dot ? 2 : 3
                    }
                }
            )) {
                Text("Select profile").tag(Optional<UUID>.none)
                ForEach(emailProfiles) { item in Text(verbatim: item.name).tag(Optional(item.id)) }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("wake.route.profile")
            Picker("Sender account", selection: binding(\.accountID, fallback: nil)) {
                Text("Select account").tag(Optional<String>.none)
                ForEach(accounts) { account in Text(verbatim: account.email).tag(Optional(account.id)) }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("wake.route.sender")
            if profile != nil, accounts.isEmpty { statusText("Connect the profile's exact sender account.") }
            if profile?.provider == .geminiInboxMonitor {
                Toggle("Burst pacing · 20–30s / 2–3m cooling", isOn: Binding(
                    get: { draft?.burst != nil }, set: { enabled in
                        draft?.burst = enabled ? .init() : nil
                        draft?.hourlyLimit = enabled ? 15 : min(draft?.hourlyLimit ?? 3, 12)
                    })).font(.system(size: 11))
                if draft?.burst != nil {
                    Stepper(value: Binding(get: { draft?.burst?.size ?? 3 }, set: { draft?.burst?.size = $0 }), in: 1...3) {
                        Text("\(draft?.burst?.size ?? 3) wakes per burst").font(.system(size: 11))
                    }
                }
            }
            HStack(spacing: 10) {
                if draft?.burst == nil {
                    Stepper(value: binding(\.cooldownSeconds, fallback: 300), in: 60...3600, step: 60) {
                        Text(verbatim: "\(draft?.cooldownSeconds ?? 300)s cooldown")
                            .font(.system(size: 11))
                    }
                }
                Stepper(value: binding(\.hourlyLimit, fallback: 3), in: 1...(profile?.provider == .dot ? 2 : (draft?.burst == nil ? 12 : 15))) {
                    Text(verbatim: "\(draft?.hourlyLimit ?? 3)/hour")
                        .font(.system(size: 11))
                }
            }
            if let profile {
                Text(profile.provider == .dot
                     ? "Recipient and delivery need verification. Saved routes remain disabled."
                     : "Google account is checked on save. No email will be sent.")
                    .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if checking { ProgressView().controlSize(.small) }
                Button("Cancel") {
                    cancelVerification(); draft = nil
                }
                .buttonStyle(.borderless)
                Button { verifyAndSave() } label: {
                    Text("Verify & save")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12).frame(height: 28)
                }
                .buttonStyle(WorkspacePrimaryButton())
                .disabled(checking || !registry.isWritable || draft.flatMap(candidate) == nil)
                .accessibilityIdentifier("wake.route.save")
            }
        }
        .padding(10)
        .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius))
    }

    private func candidate(_ draft: Draft) -> BindingCandidate? {
        guard let identity = liveIdentity, identity == draft.identity,
              let alias = draft.alias, let participant = participants.first(where: { $0.alias == alias }),
              let profileID = draft.profileID, let profile = emailProfiles.first(where: { $0.id == profileID }),
              let accountID = draft.accountID, let account = matchingAccounts(profile).first(where: { $0.id == accountID }),
              let recipient = profile.recipient,
              !gmailModel.isBusy, (60...3600).contains(draft.cooldownSeconds),
              (1...(profile.provider == .dot ? 2 : (draft.burst == nil ? 12 : 15))).contains(draft.hourlyLimit),
              draft.burst?.isValid ?? true,
              draft.burst == nil || profile.provider == .geminiInboxMonitor else { return nil }
        if let routeID = draft.routeID, let existing = registry.routes.first(where: { $0.id == routeID }), existing.provider != profile.provider { return nil }
        if profile.provider == .gemini {
            guard recipient == OWNWakeProvider.geminiRecipient,
                  account.email.lowercased().hasSuffix("@gmail.com") else { return nil }
        } else if profile.provider == .geminiInboxMonitor {
            guard recipient.caseInsensitiveCompare(account.email) == .orderedSame,
                  account.email.lowercased().hasSuffix("@gmail.com") else { return nil }
        } else if profile.provider == .dot {
            guard recipient.caseInsensitiveCompare(account.email) != .orderedSame else { return nil }
        } else { return nil }
        return .init(identity: identity, participant: participant, profile: profile, account: account)
    }

    private func cancelVerification() {
        verificationGeneration = UUID()
        verification?.cancel()
        verification = nil
        checking = false
    }

    private func verifyAndSave() {
        guard !checking, let selected = draft, let binding = candidate(selected) else { return }
        notice = nil; checking = true
        let generation = UUID()
        verificationGeneration = generation
        verification = Task { @MainActor in
            defer {
                if generation == verificationGeneration {
                    checking = false
                    verification = nil
                }
            }
            do {
                // This is an explicit owner account check, not a send. Never
                // store, display, log or pass the returned access token.
                let credential = try await gmailModel.credential(accountID: binding.account.id, allowInteraction: true)
                try Task.checkCancellation()
                guard generation == verificationGeneration else { return }
                guard draft == selected, candidate(selected) == binding,
                      credential.accountID == binding.account.id,
                      credential.email.caseInsensitiveCompare(binding.account.email) == .orderedSame else {
                    notice = "The selected binding changed. Check the route and retry."
                    return
                }
                let existing = selected.routeID.flatMap { id in registry.routes.first(where: { $0.id == id }) }
                guard selected.routeID == nil || existing != nil else {
                    notice = "The saved route was removed. Add a new route."
                    return
                }
                let route = OWNWakeRoute(
                    id: selected.routeID ?? UUID(), deviceID: binding.identity.deviceID,
                    boardID: binding.identity.boardID, participantAlias: binding.participant.alias,
                    profileID: binding.profile.id, provider: binding.profile.provider,
                    gmailAccountID: binding.account.id,
                    policy: .init(ownerOptIn: false, cooldownSeconds: selected.cooldownSeconds,
                                  maxAttemptsPerHour: selected.hourlyLimit, burst: selected.burst)
                )
                if registry.save(route) {
                    draft = nil
                    notice = "Account checked. Route saved disabled."
                }
            } catch is CancellationError {
                return
            } catch let failure as OWNGmailAuthFailure {
                if generation == verificationGeneration { notice = failure.localizedDescription }
            } catch {
                if generation == verificationGeneration { notice = "The selected Google account could not be verified." }
            }
        }
    }
}
