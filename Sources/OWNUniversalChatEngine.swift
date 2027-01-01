import Combine
import Foundation
import Security

// MARK: - Universal Multi-Provider Chat Engine (Codex + Antigravity + DeepSeek + OpenAI + Gemini + Ollama/Custom)

enum OWNChatProviderKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case codexCLI = "codex_cli"
    case antigravityCLI = "antigravity_cli"
    case deepseek = "deepseek"
    case openai = "openai"
    case geminiAPI = "gemini_api"
    case ollama = "ollama"
    case customOpenAI = "custom_openai"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .codexCLI: "Codex"
        case .antigravityCLI: "Antigravity"
        case .deepseek: "DeepSeek"
        case .openai: "OpenAI"
        case .geminiAPI: "Gemini API"
        case .ollama: "Ollama Local"
        case .customOpenAI: "Custom API"
        }
    }

    var shortBadge: String {
        switch self {
        case .codexCLI: "CDX"
        case .antigravityCLI: "AGY"
        case .deepseek: "DSK"
        case .openai: "OAI"
        case .geminiAPI: "GEM"
        case .ollama: "OLL"
        case .customOpenAI: "API"
        }
    }

    var symbol: String {
        switch self {
        case .codexCLI: "terminal.fill"
        case .antigravityCLI: "sparkles"
        case .deepseek: "cpu.fill"
        case .openai: "bolt.horizontal.circle.fill"
        case .geminiAPI: "diamond.fill"
        case .ollama: "laptopcomputer"
        case .customOpenAI: "network"
        }
    }

    var isLocalCLI: Bool {
        self == .codexCLI || self == .antigravityCLI
    }

    var requiresAPIKey: Bool {
        switch self {
        case .codexCLI, .antigravityCLI, .ollama: false
        case .deepseek, .openai, .geminiAPI, .customOpenAI: true
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .codexCLI, .antigravityCLI: ""
        case .deepseek: "https://api.deepseek.com/v1/chat/completions"
        case .openai: "https://api.openai.com/v1/chat/completions"
        case .geminiAPI: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
        case .ollama: "http://127.0.0.1:11434/v1/chat/completions"
        case .customOpenAI: "https://openrouter.ai/api/v1/chat/completions"
        }
    }

    var defaultModels: [String] {
        switch self {
        case .codexCLI: ["codex-cli"]
        case .antigravityCLI: ["agy-cli"]
        case .deepseek: ["deepseek-chat", "deepseek-reasoner"]
        case .openai: ["gpt-4.1", "gpt-5", "o3"]
        case .geminiAPI: ["gemini-2.5-pro", "gemini-2.5-flash"]
        case .ollama: ["qwen2.5-coder:32b", "deepseek-r1:14b", "llama3.3"]
        case .customOpenAI: ["deepseek/deepseek-r1", "anthropic/claude-sonnet-4"]
        }
    }
}

struct OWNChatEndpointConfig: Codable, Equatable, Sendable {
    var baseURL: String
    var model: String
}

struct OWNChatMessage: Identifiable, Codable, Equatable, Sendable {
    enum Role: String, Codable, Sendable {
        case user, assistant, system
    }
    let id: UUID
    let role: Role
    let provider: OWNChatProviderKind
    let modelLabel: String
    var content: String
    var reasoning: String?
    let createdAt: Date
    var isStreaming: Bool

    init(
        id: UUID = UUID(),
        role: Role,
        provider: OWNChatProviderKind,
        modelLabel: String,
        content: String,
        reasoning: String? = nil,
        createdAt: Date = Date(),
        isStreaming: Bool = false
    ) {
        self.id = id
        self.role = role
        self.provider = provider
        self.modelLabel = modelLabel
        self.content = content
        self.reasoning = reasoning
        self.createdAt = createdAt
        self.isStreaming = isStreaming
    }
}

struct OWNChatThread: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var title: String
    var provider: OWNChatProviderKind
    var modelName: String
    var projectRoot: String?
    var linkedTaskID: String?
    var externalSessionID: String?
    var messages: [OWNChatMessage]
    var updatedAt: Date
}

// MARK: - Keychain Vault for Provider API Keys (Zero Plaintext Disk Writes)

enum OWNProviderKeychain {
    private static let service = "com.md.PortsKiller.own-chat-keys"

    static func save(apiKey: String, for provider: OWNChatProviderKind) -> Bool {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    }

    static func load(for provider: OWNChatProviderKind) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty else {
            return nil
        }
        return key
    }

    static func hasKey(for provider: OWNChatProviderKind) -> Bool {
        load(for: provider) != nil
    }

    static func delete(for provider: OWNChatProviderKind) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - SSE Stream Parser (OpenAI / DeepSeek Reasoner / Gemini OpenAI-compat / Ollama)

struct OWNSSEChunk: Equatable, Sendable {
    let contentDelta: String?
    let reasoningDelta: String?
    let done: Bool
}

enum OWNSSEParser {
    nonisolated static func parseLine(_ rawLine: String) -> OWNSSEChunk? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:") else { return nil }
        let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" {
            return OWNSSEChunk(contentDelta: nil, reasoningDelta: nil, done: true)
        }
        guard let data = payload.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let first = choices.first else {
            return nil
        }
        let delta = (first["delta"] as? [String: Any]) ?? (first["message"] as? [String: Any]) ?? [:]
        let content = delta["content"] as? String
        let reasoning = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String)
        if content == nil && reasoning == nil { return nil }
        return OWNSSEChunk(contentDelta: content, reasoningDelta: reasoning, done: false)
    }
}

// MARK: - Universal Chat Store & Streaming Engine

@MainActor
final class OWNUniversalChatEngine: ObservableObject {
    static let shared = OWNUniversalChatEngine()

    @Published private(set) var threads: [OWNChatThread] = []
    @Published var selectedThreadID: UUID?
    @Published private(set) var streamingThreadIDs: Set<UUID> = []
    @Published private(set) var endpointConfigs: [OWNChatProviderKind: OWNChatEndpointConfig] = [:]
    @Published private(set) var configuredKeyProviders: Set<OWNChatProviderKind> = []
    @Published private(set) var lastError: String?

    private var activeTasks: [UUID: Task<Void, Never>] = [:]
    private var activeProcesses: [UUID: Process] = [:]

    private static let threadsFileURL: URL = {
        let dir = PortsKillerStorage.appDirectory.appendingPathComponent("own-chat", isDirectory: true)
        return dir.appendingPathComponent("threads.json")
    }()

    private static let configDefaultsKey = "OWN.universalChat.endpointConfigs"

    init() {
        loadConfigs()
        refreshKeyStatus()
        loadThreads()
        if threads.isEmpty {
            let initial = createThread(provider: .codexCLI, title: "New Session")
            selectedThreadID = initial.id
        } else {
            selectedThreadID = threads.first?.id
        }
    }

    var selectedThread: OWNChatThread? {
        threads.first(where: { $0.id == selectedThreadID })
    }

    func config(for provider: OWNChatProviderKind) -> OWNChatEndpointConfig {
        endpointConfigs[provider] ?? OWNChatEndpointConfig(
            baseURL: provider.defaultBaseURL,
            model: provider.defaultModels.first ?? ""
        )
    }

    func updateConfig(for provider: OWNChatProviderKind, baseURL: String, model: String) {
        endpointConfigs[provider] = OWNChatEndpointConfig(
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            model: model.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        saveConfigs()
    }

    func saveAPIKey(_ key: String, for provider: OWNChatProviderKind) -> Bool {
        let ok = OWNProviderKeychain.save(apiKey: key, for: provider)
        refreshKeyStatus()
        return ok
    }

    func removeAPIKey(for provider: OWNChatProviderKind) {
        OWNProviderKeychain.delete(for: provider)
        refreshKeyStatus()
    }

    func refreshKeyStatus() {
        var found = Set<OWNChatProviderKind>()
        for p in OWNChatProviderKind.allCases where p.requiresAPIKey {
            if OWNProviderKeychain.hasKey(for: p) { found.insert(p) }
        }
        configuredKeyProviders = found
    }

    func isProviderReady(_ provider: OWNChatProviderKind, orchestrator: OWNOrchestrator = .shared) -> Bool {
        switch provider {
        case .codexCLI: return orchestrator.isAvailable(.codex)
        case .antigravityCLI: return orchestrator.isAvailable(.antigravity)
        case .ollama: return true
        case .deepseek, .openai, .geminiAPI, .customOpenAI: return configuredKeyProviders.contains(provider)
        }
    }

    @discardableResult
    func createThread(
        provider: OWNChatProviderKind = .codexCLI,
        title: String = "New Session",
        projectRoot: String? = nil,
        linkedTaskID: String? = nil
    ) -> OWNChatThread {
        let cfg = config(for: provider)
        let thread = OWNChatThread(
            id: UUID(),
            title: title,
            provider: provider,
            modelName: cfg.model,
            projectRoot: projectRoot,
            linkedTaskID: linkedTaskID,
            externalSessionID: nil,
            messages: [],
            updatedAt: Date()
        )
        threads.insert(thread, at: 0)
        selectedThreadID = thread.id
        saveThreads()
        return thread
    }

    func deleteThread(id: UUID) {
        stopStreaming(threadID: id)
        threads.removeAll { $0.id == id }
        if selectedThreadID == id {
            selectedThreadID = threads.first?.id
        }
        saveThreads()
    }

    func switchProvider(for threadID: UUID, to provider: OWNChatProviderKind, modelName: String? = nil) {
        guard let idx = threads.firstIndex(where: { $0.id == threadID }) else { return }
        threads[idx].provider = provider
        threads[idx].modelName = modelName ?? config(for: provider).model
        if threads[idx].provider != provider {
            threads[idx].externalSessionID = nil
        }
        saveThreads()
    }

    func bindProject(for threadID: UUID, rootPath: String?) {
        guard let idx = threads.firstIndex(where: { $0.id == threadID }) else { return }
        threads[idx].projectRoot = rootPath
        saveThreads()
    }

    func stopStreaming(threadID: UUID) {
        if let proc = activeProcesses[threadID], proc.isRunning {
            proc.terminate()
        }
        activeTasks[threadID]?.cancel()
        activeTasks.removeValue(forKey: threadID)
        activeProcesses.removeValue(forKey: threadID)
        streamingThreadIDs.remove(threadID)
        if let idx = threads.firstIndex(where: { $0.id == threadID }),
           let lastIdx = threads[idx].messages.indices.last {
            threads[idx].messages[lastIdx].isStreaming = false
        }
        saveThreads()
    }

    /// Sends a user message in `threadID` and streams the live response from ANY provider
    /// (Codex CLI, Antigravity CLI, DeepSeek Reasoner/Coder, OpenAI, Gemini API, Ollama, Custom).
    func sendMessage(in threadID: UUID, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !streamingThreadIDs.contains(threadID),
              let idx = threads.firstIndex(where: { $0.id == threadID }) else { return }

        lastError = nil
        let provider = threads[idx].provider
        let modelName = threads[idx].modelName.isEmpty ? config(for: provider).model : threads[idx].modelName

        if threads[idx].messages.isEmpty || threads[idx].title == "New Session" {
            threads[idx].title = String(trimmed.prefix(56))
        }

        let userMsg = OWNChatMessage(role: .user, provider: provider, modelLabel: "You", content: trimmed)
        let assistantID = UUID()
        let assistantMsg = OWNChatMessage(
            id: assistantID,
            role: .assistant,
            provider: provider,
            modelLabel: provider.isLocalCLI ? provider.title : modelName,
            content: "",
            reasoning: nil,
            isStreaming: true
        )
        threads[idx].messages.append(userMsg)
        threads[idx].messages.append(assistantMsg)
        threads[idx].updatedAt = Date()
        streamingThreadIDs.insert(threadID)
        saveThreads()

        let historySnapshot = Array(threads[idx].messages.dropLast())
        let workingDir = threads[idx].projectRoot ?? FileManager.default.temporaryDirectory.path
        let resumeID = threads[idx].externalSessionID

        let task = Task { [weak self] in
            guard let self else { return }
            if provider.isLocalCLI {
                await self.streamLocalCLI(
                    threadID: threadID,
                    assistantID: assistantID,
                    provider: provider == .codexCLI ? .codex : .antigravity,
                    workingDir: workingDir,
                    prompt: Self.buildPromptWithHistory(historySnapshot, latest: trimmed, hasResume: resumeID != nil),
                    resumeSessionID: resumeID
                )
            } else {
                await self.streamOpenAICompatible(
                    threadID: threadID,
                    assistantID: assistantID,
                    provider: provider,
                    modelName: modelName,
                    history: historySnapshot
                )
            }
            self.streamingThreadIDs.remove(threadID)
            self.activeTasks.removeValue(forKey: threadID)
            self.activeProcesses.removeValue(forKey: threadID)
            self.finishAssistantMessage(threadID: threadID, assistantID: assistantID)
            self.saveThreads()
        }
        activeTasks[threadID] = task
    }

    /// Promotes the current multi-provider chat thread into a Kanban task on OWN's Board (`Task != Chat`).
    func promoteThreadToTask(threadID: UUID, boardModel: OWNTaskBoardModel) async -> String? {
        guard let idx = threads.firstIndex(where: { $0.id == threadID }),
              let board = boardModel.board else { return nil }
        let thread = threads[idx]
        let beforeIDs = Set(board.tasks.map(\.id))
        let lastAssistant = thread.messages.last(where: { $0.role == .assistant })?.content ?? ""
        let detail = OWNProviderRuntime.sanitizeSummary(lastAssistant.isEmpty ? thread.title : lastAssistant, limit: 1000)
        let targetProv: String
        switch thread.provider {
        case .codexCLI: targetProv = "codex"
        case .antigravityCLI: targetProv = "antigravity"
        default: targetProv = "auto"
        }
        guard await boardModel.create(
            title: OWNProviderRuntime.sanitizeSummary(thread.title, limit: 150),
            detail: detail,
            priority: .normal,
            targetProvider: targetProv
        ) else { return nil }

        guard let created = boardModel.board?.tasks.first(where: { !beforeIDs.contains($0.id) }) else {
            return nil
        }
        threads[idx].linkedTaskID = created.id
        if let root = thread.projectRoot {
            OWNProjectDiscoveryModel.shared.bindTask(created.id, toLocalRepo: root)
        }
        if let ext = thread.externalSessionID {
            _ = await boardModel.upsertSession(
                taskID: created.id,
                provider: thread.provider == .codexCLI ? "codex" : "antigravity",
                externalSessionID: ext,
                state: "idle",
                summary: OWNProviderRuntime.sanitizeSummary(lastAssistant, limit: 500)
            )
        }
        saveThreads()
        return created.id
    }

    // MARK: - Local CLI Streaming

    private func streamLocalCLI(
        threadID: UUID,
        assistantID: UUID,
        provider: OWNLocalProvider,
        workingDir: String,
        prompt: String,
        resumeSessionID: String?
    ) async {
        let result = await OWNProviderRuntime.executeSession(
            provider: provider,
            workingDirectory: workingDir,
            prompt: prompt,
            resumeSessionID: resumeSessionID,
            onProcessStarted: { [weak self] proc in
                Task { @MainActor [weak self] in
                    self?.activeProcesses[threadID] = proc
                }
            },
            onUpdate: { [weak self] update in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let sid = update.externalSessionID,
                       let tIdx = self.threads.firstIndex(where: { $0.id == threadID }) {
                        self.threads[tIdx].externalSessionID = sid
                    }
                    if let ev = update.event {
                        if ev.kind == .thinking, let d = ev.detail {
                            self.appendAssistantDelta(threadID: threadID, assistantID: assistantID, content: nil, reasoning: d + "\n")
                        } else if ev.kind == .message, let d = ev.detail {
                            let sep = self.currentAssistantContent(threadID: threadID, assistantID: assistantID).isEmpty ? "" : "\n\n"
                            self.appendAssistantDelta(threadID: threadID, assistantID: assistantID, content: sep + d, reasoning: nil)
                        } else if ev.kind == .command || ev.kind == .fileEdit {
                            self.appendAssistantDelta(threadID: threadID, assistantID: assistantID, content: nil, reasoning: "[\(ev.kind.rawValue)] \(ev.title)\n")
                        }
                    }
                }
            }
        )

        if let sid = result.externalSessionID,
           let tIdx = threads.firstIndex(where: { $0.id == threadID }) {
            threads[tIdx].externalSessionID = sid
        }
        if currentAssistantContent(threadID: threadID, assistantID: assistantID).isEmpty {
            setAssistantContent(threadID: threadID, assistantID: assistantID, content: result.summary)
        }
    }

    private func currentAssistantContent(threadID: UUID, assistantID: UUID) -> String {
        guard let t = threads.first(where: { $0.id == threadID }),
              let m = t.messages.first(where: { $0.id == assistantID }) else { return "" }
        return m.content
    }

    // MARK: - OpenAI-Compatible SSE Streaming (DeepSeek, OpenAI, Gemini API, Ollama, Custom)

    private func streamOpenAICompatible(
        threadID: UUID,
        assistantID: UUID,
        provider: OWNChatProviderKind,
        modelName: String,
        history: [OWNChatMessage]
    ) async {
        let cfg = config(for: provider)
        guard let url = URL(string: cfg.baseURL), ["https", "http"].contains(url.scheme?.lowercased() ?? "") else {
            setAssistantContent(threadID: threadID, assistantID: assistantID, content: "Invalid endpoint URL for \(provider.title). Configure it in API Keys.")
            return
        }
        let apiKey = provider.requiresAPIKey ? OWNProviderKeychain.load(for: provider) : nil
        if provider.requiresAPIKey && (apiKey == nil || apiKey?.isEmpty == true) {
            setAssistantContent(threadID: threadID, assistantID: assistantID, content: "No API key configured for \(provider.title). Click API Keys above to add one securely in macOS Keychain.")
            return
        }

        let wireMessages: [[String: String]] = history.suffix(24).map { msg in
            ["role": msg.role.rawValue, "content": msg.content]
        }
        let bodyObj: [String: Any] = [
            "model": modelName,
            "messages": wireMessages,
            "stream": true,
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyObj) else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let apiKey {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        do {
            let (bytes, response) = try await session.bytes(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                var errBody = Data()
                for try await b in bytes {
                    errBody.append(b)
                    if errBody.count >= 2048 { break }
                }
                let errStr = String(data: errBody, encoding: .utf8) ?? "HTTP \(http.statusCode)"
                setAssistantContent(threadID: threadID, assistantID: assistantID, content: "\(provider.title) error (\(http.statusCode)): \(OWNProviderRuntime.sanitizeSummary(errStr, limit: 320))")
                return
            }

            var lineBuf = Data()
            for try await byte in bytes {
                if Task.isCancelled { break }
                if byte == 0x0A {
                    if let line = String(data: lineBuf, encoding: .utf8),
                       let chunk = OWNSSEParser.parseLine(line) {
                        if chunk.done { break }
                        appendAssistantDelta(
                            threadID: threadID,
                            assistantID: assistantID,
                            content: chunk.contentDelta,
                            reasoning: chunk.reasoningDelta
                        )
                    }
                    lineBuf.removeAll(keepingCapacity: true)
                } else {
                    lineBuf.append(byte)
                }
            }
        } catch {
            if !Task.isCancelled {
                setAssistantContent(threadID: threadID, assistantID: assistantID, content: "Connection error (\(provider.title)): \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Helpers & Persistence

    private static func buildPromptWithHistory(_ history: [OWNChatMessage], latest: String, hasResume: Bool) -> String {
        if hasResume || history.count <= 1 { return latest }
        let prior = history.dropLast().suffix(6).map { msg in
            "\(msg.role == .user ? "User" : msg.modelLabel): \(msg.content.prefix(600))"
        }.joined(separator: "\n")
        return "Previous context from this OWN thread:\n\(prior)\n\nLatest user message:\n\(latest)"
    }

    private func appendAssistantDelta(threadID: UUID, assistantID: UUID, content: String?, reasoning: String?) {
        guard let tIdx = threads.firstIndex(where: { $0.id == threadID }),
              let mIdx = threads[tIdx].messages.firstIndex(where: { $0.id == assistantID }) else { return }
        if let content {
            threads[tIdx].messages[mIdx].content += content
        }
        if let reasoning {
            threads[tIdx].messages[mIdx].reasoning = (threads[tIdx].messages[mIdx].reasoning ?? "") + reasoning
        }
    }

    private func setAssistantContent(threadID: UUID, assistantID: UUID, content: String) {
        guard let tIdx = threads.firstIndex(where: { $0.id == threadID }),
              let mIdx = threads[tIdx].messages.firstIndex(where: { $0.id == assistantID }) else { return }
        threads[tIdx].messages[mIdx].content = content
    }

    private func finishAssistantMessage(threadID: UUID, assistantID: UUID) {
        guard let tIdx = threads.firstIndex(where: { $0.id == threadID }),
              let mIdx = threads[tIdx].messages.firstIndex(where: { $0.id == assistantID }) else { return }
        threads[tIdx].messages[mIdx].isStreaming = false
        threads[tIdx].updatedAt = Date()
    }

    private func loadConfigs() {
        guard let data = UserDefaults.standard.data(forKey: Self.configDefaultsKey),
              let decoded = try? JSONDecoder().decode([String: OWNChatEndpointConfig].self, from: data) else { return }
        var map: [OWNChatProviderKind: OWNChatEndpointConfig] = [:]
        for (k, v) in decoded {
            if let kind = OWNChatProviderKind(rawValue: k) { map[kind] = v }
        }
        endpointConfigs = map
    }

    private func saveConfigs() {
        let raw = Dictionary(uniqueKeysWithValues: endpointConfigs.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(raw) {
            UserDefaults.standard.set(data, forKey: Self.configDefaultsKey)
        }
    }

    private func loadThreads() {
        guard let data = try? Data(contentsOf: Self.threadsFileURL),
              let decoded = try? JSONDecoder().decode([OWNChatThread].self, from: data) else { return }
        threads = decoded.map { t in
            var copy = t
            for i in copy.messages.indices { copy.messages[i].isStreaming = false }
            return copy
        }
    }

    private func saveThreads() {
        let url = Self.threadsFileURL
        let snapshot = Array(threads.prefix(40))
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}
