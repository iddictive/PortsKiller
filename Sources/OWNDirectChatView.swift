import SwiftUI

private typealias ChatViewState<Value> = SwiftUI.State<Value>

/// 2080 Universal Multi-Provider Giga-Chat Workspace (`⌘2`):
/// Chat directly inside OWN with Codex, Antigravity, DeepSeek (Reasoner/Coder),
/// OpenAI, Gemini API, Ollama, or any OpenAI-compatible endpoint.
/// Switch providers mid-thread and promote any chat to a Kanban task in 1 click.
struct OWNDirectChatView: View {
    @ObservedObject var chat: OWNUniversalChatEngine = .shared
    @ObservedObject var orchestrator: OWNOrchestrator = .shared
    @ObservedObject var boardModel: OWNTaskBoardModel = .shared
    @ObservedObject var discovery: OWNProjectDiscoveryModel = .shared
    @ObservedObject private var localizer = OWNLocalizer.shared
    let onOpenTask: (String) -> Void

    @ChatViewState private var draft = ""
    @ChatViewState private var showAPIKeysSheet = false
    @ChatViewState private var promoting = false
    @ChatViewState private var expandedReasoningIDs: Set<UUID> = []
    @ChatViewState private var translatedMessages: [UUID: String] = [:]

    private var activeThread: OWNChatThread? { chat.selectedThread }

    var body: some View {
        HStack(spacing: 0) {
            threadSidebar
            WorkspaceSeparator()
                .frame(width: 1)
                .frame(maxHeight: .infinity)
            conversationPane
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showAPIKeysSheet) {
            OWNProviderKeysSheet(chat: chat)
        }
        .accessibilityIdentifier("own-direct-chat")
    }

    // MARK: - Left Thread Rail

    private var threadSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(L("Chats"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.ink)
                Spacer()
                Button {
                    _ = chat.createThread(provider: activeThread?.provider ?? .codexCLI)
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 6))
                .help(L("New chat"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)

            WorkspaceSeparator()

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(chat.threads) { thread in
                        let selected = chat.selectedThreadID == thread.id
                        let streaming = chat.streamingThreadIDs.contains(thread.id)
                        HStack(spacing: 7) {
                            Text(thread.provider.shortBadge)
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(providerAccent(thread.provider))
                                .frame(width: 28, height: 20)
                                .background(providerAccent(thread.provider).opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: thread.title)
                                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? WorkspaceStyle.ink : WorkspaceStyle.inkPrimary)
                                    .lineLimit(1)
                                Text(streaming ? L("Streaming…") : thread.modelName)
                                    .font(.system(size: 10))
                                    .foregroundStyle(streaming ? WorkspaceStyle.accentBlue : WorkspaceStyle.subtleInk)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 2)
                            if chat.threads.count > 1 {
                                Button {
                                    chat.deleteThread(id: thread.id)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9))
                                        .foregroundStyle(WorkspaceStyle.subtleInk)
                                }
                                .buttonStyle(.plain)
                                .opacity(selected ? 0.9 : 0.0)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .background(selected ? WorkspaceStyle.selected : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .contentShape(Rectangle())
                        .onTapGesture { chat.selectedThreadID = thread.id }
                    }
                }
                .padding(8)
            }
            .workspaceScrollEdges()
        }
        .frame(width: 214)
        .background(WorkspaceStyle.surfaceRail.opacity(0.55))
    }

    // MARK: - Main Conversation Pane

    private var conversationPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let thread = activeThread {
                chatHeader(thread)
                WorkspaceSeparator()

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            if thread.messages.isEmpty {
                                emptyChatHero(thread)
                            } else {
                                ForEach(thread.messages) { msg in
                                    messageBubble(msg)
                                        .id(msg.id)
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .workspaceScrollEdges()
                    .onChange(of: thread.messages.count) { _ in
                        if let lastID = thread.messages.last?.id {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }

                WorkspaceSeparator()
                composerBar(thread)
            } else {
                DSEmptyState(L("No chat selected"), detail: L("Create a new thread to start chatting with any provider."), symbol: "bubble.left.and.bubble.right", layout: .centered)
                    .padding(24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func chatHeader(_ thread: OWNChatThread) -> some View {
        HStack(spacing: 10) {
            // Provider Switcher (Mid-Thread Provider Handoff!)
            Menu {
                ForEach(OWNChatProviderKind.allCases) { kind in
                    let ready = chat.isProviderReady(kind, orchestrator: orchestrator)
                    Button {
                        chat.switchProvider(for: thread.id, to: kind)
                    } label: {
                        Label("\(kind.title)\(ready ? "" : " (Setup)")", systemImage: kind.symbol)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: thread.provider.symbol)
                        .foregroundStyle(providerAccent(thread.provider))
                    Text(thread.provider.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            // Model Switcher for API providers
            if !thread.provider.isLocalCLI {
                Menu {
                    ForEach(thread.provider.defaultModels, id: \.self) { m in
                        Button(m) {
                            chat.switchProvider(for: thread.id, to: thread.provider, modelName: m)
                        }
                    }
                } label: {
                    Text(thread.modelName)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            // Repo Context Picker
            Menu {
                Button(L("No repo folder")) { chat.bindProject(for: thread.id, rootPath: nil) }
                if !discovery.suggestions.isEmpty {
                    Divider()
                    ForEach(discovery.suggestions.prefix(20)) { repo in
                        Button(repo.name) { chat.bindProject(for: thread.id, rootPath: repo.rootPath) }
                    }
                }
            } label: {
                Label(
                    thread.projectRoot.map { URL(fileURLWithPath: $0).lastPathComponent } ?? L("Attach repo"),
                    systemImage: "folder"
                )
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Spacer(minLength: 6)

            Button {
                showAPIKeysSheet = true
            } label: {
                Label(L("API Keys"), systemImage: "key.fill")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 9)
                    .frame(height: 27)
            }
            .buttonStyle(WorkspaceButton(restingFill: true))

            if let linkedID = thread.linkedTaskID {
                Button {
                    onOpenTask(linkedID)
                } label: {
                    Label(L("Open Task"), systemImage: "rectangle.3.group")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 9)
                        .frame(height: 27)
                }
                .buttonStyle(WorkspaceButton(restingFill: true))
            } else if !thread.messages.isEmpty {
                Button {
                    promoting = true
                    Task {
                        if let taskID = await chat.promoteThreadToTask(threadID: thread.id, boardModel: boardModel) {
                            onOpenTask(taskID)
                        }
                        promoting = false
                    }
                } label: {
                    Label(L(promoting ? "Sending…" : "Send to Board"), systemImage: "arrow.up.right.square")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 9)
                        .frame(height: 27)
                }
                .buttonStyle(WorkspacePrimaryButton())
                .disabled(promoting || !boardModel.canMutate)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func emptyChatHero(_ thread: OWNChatThread) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                WorkspaceIconSlot(symbol: thread.provider.symbol, size: 38, iconSize: 18, tint: providerAccent(thread.provider), background: providerAccent(thread.provider).opacity(0.14), cornerRadius: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(LF("Direct chat with %@", thread.provider.title))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)
                    Text(L("Switch between Codex, Antigravity, DeepSeek, OpenAI, Gemini, or Ollama in the same thread."))
                        .font(.system(size: 12))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
            }

            // Quick Provider Pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(OWNChatProviderKind.allCases) { kind in
                        let selected = thread.provider == kind
                        let ready = chat.isProviderReady(kind, orchestrator: orchestrator)
                        Button {
                            chat.switchProvider(for: thread.id, to: kind)
                            if !ready && kind.requiresAPIKey { showAPIKeysSheet = true }
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(ready ? WorkspaceStyle.positive : WorkspaceStyle.caution)
                                    .frame(width: 6, height: 6)
                                Text(kind.title)
                                    .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                        }
                        .buttonStyle(WorkspaceButton(selected: selected, restingFill: true, cornerRadius: 8))
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(WorkspaceStyle.hairline, lineWidth: 0.5)
        )
    }

    private func messageBubble(_ msg: OWNChatMessage) -> some View {
        let isUser = msg.role == .user
        let showReasoning = expandedReasoningIDs.contains(msg.id)
        let manualTranslation = Binding<String?>(
            get: { translatedMessages[msg.id] },
            set: { translatedMessages[msg.id] = $0 }
        )
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(isUser ? L("You") : msg.modelLabel)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isUser ? WorkspaceStyle.accentBlue : providerAccent(msg.provider))
                if msg.isStreaming {
                    ProgressView().controlSize(.mini)
                }
                Spacer()
                if !msg.isStreaming && !msg.content.isEmpty {
                    OWNInlineTranslateButton(sourceText: msg.content, translatedText: manualTranslation)
                }
                Text(msg.createdAt, format: .dateTime.hour().minute())
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
            }

            if let reasoning = msg.reasoning, !reasoning.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        if showReasoning { expandedReasoningIDs.remove(msg.id) }
                        else { expandedReasoningIDs.insert(msg.id) }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: showReasoning ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                            Text(L("Reasoning & tool trace"))
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(WorkspaceStyle.accentViolet)
                    }
                    .buttonStyle(.plain)

                    if showReasoning {
                        Text(verbatim: reasoning)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(WorkspaceStyle.surfaceRail.opacity(0.7), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
            }

            if !msg.content.isEmpty {
                let displayedContent = translatedMessages[msg.id] ?? (!isUser ? LD(msg.content) : msg.content)
                Text(verbatim: displayedContent)
                    .font(.system(size: 12.5))
                    .foregroundStyle(WorkspaceStyle.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else if msg.isStreaming {
                Text(L("Thinking…"))
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isUser ? WorkspaceStyle.accentBlue.opacity(0.10) : WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isUser ? WorkspaceStyle.accentBlue.opacity(0.22) : WorkspaceStyle.hairline, lineWidth: 0.5)
        )
    }

    private func composerBar(_ thread: OWNChatThread) -> some View {
        let isStreaming = chat.streamingThreadIDs.contains(thread.id)
        return HStack(alignment: .bottom, spacing: 8) {
            TextField(LF("Message %@ (%@)…", thread.provider.title, thread.modelName), text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(WorkspaceStyle.ink)
                .lineLimit(1...6)
                .padding(10)
                .background(WorkspaceStyle.surfaceInput, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(WorkspaceStyle.hairline, lineWidth: 0.6)
                )

            if isStreaming {
                Button {
                    chat.stopStreaming(threadID: thread.id)
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                }
                .buttonStyle(WorkspaceButton(restingFill: true, destructive: true))
            } else {
                Button {
                    let text = draft
                    draft = ""
                    chat.sendMessage(in: thread.id, text: text)
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(WorkspacePrimaryButton())
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(WorkspaceStyle.surfaceRail.opacity(0.72))
    }

    private func providerAccent(_ kind: OWNChatProviderKind) -> Color {
        switch kind {
        case .codexCLI: WorkspaceStyle.accentBlue
        case .antigravityCLI: WorkspaceStyle.accentViolet
        case .deepseek: WorkspaceStyle.portAccent
        case .openai: WorkspaceStyle.positive
        case .geminiAPI: WorkspaceStyle.caution
        case .ollama, .customOpenAI: WorkspaceStyle.inkPrimary
        }
    }
}

// MARK: - Secure macOS Keychain Provider Keys & Endpoints Sheet

private struct OWNProviderKeysSheet: View {
    @ObservedObject var chat: OWNUniversalChatEngine
    @Environment(\.dismiss) private var dismiss
    @ChatViewState private var selected: OWNChatProviderKind = .deepseek
    @ChatViewState private var apiKeyInput = ""
    @ChatViewState private var baseURLInput = ""
    @ChatViewState private var modelInput = ""
    @ChatViewState private var statusMessage: String?

    private let apiProviders: [OWNChatProviderKind] = [.deepseek, .openai, .geminiAPI, .ollama, .customOpenAI]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Direct Provider API Keys & Endpoints")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 26, height: 26)
                }
                .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 6))
                .keyboardShortcut(.cancelAction)
            }

            Text("Keys are stored exclusively in your macOS Keychain. Codex and Antigravity use your existing CLI login automatically.")
                .font(.system(size: 11.5))
                .foregroundStyle(WorkspaceStyle.mutedInk)

            WorkspaceSegmentedControl(
                options: apiProviders,
                selection: $selected,
                title: \.title,
                horizontalPadding: 9,
                height: 26,
                trackColor: WorkspaceStyle.surfaceRail,
                activeColor: WorkspaceStyle.selected,
                expand: true
            )
            .onChange(of: selected) { loadFields(for: $0) }

            VStack(alignment: .leading, spacing: 10) {
                DSFieldGroup(title: "Endpoint URL") {
                    WorkspaceTextField(placeholder: selected.defaultBaseURL, text: $baseURLInput, symbol: "link")
                }
                DSFieldGroup(title: "Default Model") {
                    WorkspaceTextField(placeholder: selected.defaultModels.first ?? "model-id", text: $modelInput, symbol: "cpu")
                }
                if selected.requiresAPIKey {
                    let hasSaved = chat.configuredKeyProviders.contains(selected)
                    DSFieldGroup(title: hasSaved ? "API Key (Saved in Keychain — enter new to replace)" : "API Key") {
                        SecureField("sk-…", text: $apiKeyInput)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12, design: .monospaced))
                            .padding(8)
                            .background(WorkspaceStyle.surfaceInput, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }

            if let statusMessage {
                Text(verbatim: statusMessage)
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceStyle.positive)
            }

            HStack {
                if selected.requiresAPIKey && chat.configuredKeyProviders.contains(selected) {
                    Button("Remove Key") {
                        chat.removeAPIKey(for: selected)
                        statusMessage = "Removed \(selected.title) key from Keychain."
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true, destructive: true))
                }
                Spacer()
                Button("Save") {
                    chat.updateConfig(for: selected, baseURL: baseURLInput, model: modelInput)
                    if selected.requiresAPIKey && !apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        _ = chat.saveAPIKey(apiKeyInput, for: selected)
                        apiKeyInput = ""
                    }
                    statusMessage = "Saved \(selected.title) configuration."
                }
                .buttonStyle(WorkspacePrimaryButton())
            }
        }
        .padding(18)
        .frame(width: 520)
        .foregroundStyle(WorkspaceStyle.ink)
        .onAppear { loadFields(for: selected) }
    }

    private func loadFields(for provider: OWNChatProviderKind) {
        let cfg = chat.config(for: provider)
        baseURLInput = cfg.baseURL
        modelInput = cfg.model
        apiKeyInput = ""
        statusMessage = nil
    }
}
