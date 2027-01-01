import AppKit
import SwiftUI

private typealias FedState<Value> = SwiftUI.State<Value>

// MARK: - Cross-Provider MCP & Skills Federation Model

struct OWNFederatedMCPServer: Identifiable, Equatable, Sendable {
    var id: String { "\(source):\(name)" }
    let name: String
    let source: String // "codex" | "antigravity" | "antigravity-plugin"
    let transport: String
    let enabled: Bool
}

struct OWNFederatedSkill: Identifiable, Equatable, Sendable {
    var id: String { slug }
    let slug: String
    let name: String
    let description: String
}

@MainActor
final class OWNFederationModel: ObservableObject {
    static let shared = OWNFederationModel()

    @Published private(set) var mcpServers: [OWNFederatedMCPServer] = []
    @Published private(set) var skills: [OWNFederatedSkill] = []
    @Published private(set) var isCodexBridged = false
    @Published private(set) var isAntigravityBridged = false
    @Published private(set) var isScanning = false
    @Published private(set) var lastActionMessage: String?

    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }

        let result = await Task.detached(priority: .utility) {
            let servers = Self.scanMCPServers()
            let skillList = Self.scanSkills()
            let codexBridged = servers.contains { $0.source == "codex" && ($0.name.lowercased() == "own" || $0.name.lowercased().contains("portskiller")) }
            let agyBridged = servers.contains { ($0.source == "antigravity" || $0.source == "antigravity-plugin") && ($0.name.lowercased() == "own" || $0.name.lowercased().contains("portskiller")) }
            return (servers, skillList, codexBridged, agyBridged)
        }.value

        mcpServers = result.0
        skills = result.1
        isCodexBridged = result.2
        isAntigravityBridged = result.3
    }

    /// 1-click auto-bridge: registers OWN's local Mega-MCP directly in Codex CLI (`codex mcp add own`).
    func installBridgeIntoCodex() async {
        guard let codex = OWNProviderRuntime.resolveExecutable(for: .codex) else {
            lastActionMessage = "Codex CLI not found on this Mac."
            return
        }
        let res = await Task.detached(priority: .userInitiated) {
            Shell.run(codex, [
                "mcp", "add", "own",
                "--url", "http://127.0.0.1:8787/mcp",
                "--bearer-token-env-var", "OWN_MCP_TOKEN"
            ])
        }.value
        if res.status == 0 {
            lastActionMessage = "OWN Mega-MCP bridged into Codex CLI."
            await scan()
        } else {
            lastActionMessage = "Codex bridge setup returned status \(res.status)."
        }
    }

    /// Copies universal MCP JSON config usable in Antigravity, Claude Desktop, Cursor, or any MCP client.
    func copyUniversalMCPConfig(publicURL: URL?) {
        let endpoint = publicURL?.absoluteString ?? "http://127.0.0.1:8787/mcp"
        let json = """
        {
          "mcpServers": {
            "own": {
              "url": "\(endpoint)"
            }
          }
        }
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(json, forType: .string)
        lastActionMessage = "Copied universal OWN MCP JSON config (\(endpoint))."
    }

    /// Copies a 1-paragraph universal prompt + MCP instructions for any Web AI (Gemini, ChatGPT, Claude, DeepSeek).
    func copyUniversalWebPrompt(publicURL: URL?) {
        let endpoint = publicURL?.absoluteString ?? "http://127.0.0.1:8787/mcp"
        let text = """
        Connect to my OWN Meta-Harness MCP at \(endpoint).
        Start by calling `own_context` (single call for ready tasks, active sessions, and handoff state) and `own_catalog` (shared Codex + Antigravity MCP servers and skills). Claim tasks via `board_manage`, read any skill via `own_skill_read`, and hand off completed work cleanly.
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        lastActionMessage = "Copied Universal Web AI bridge prompt (Gemini, ChatGPT, Claude, DeepSeek)."
    }

    // MARK: - Local Read-Only Scanners

    nonisolated private static func scanMCPServers() -> [OWNFederatedMCPServer] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var list: [OWNFederatedMCPServer] = []
        var seen = Set<String>()

        // 1. Codex config.toml
        let codexConfig = home.appendingPathComponent(".codex/config.toml")
        if let text = try? String(contentsOf: codexConfig, encoding: .utf8) {
            var currentName: String?
            var currentTransport = "stdio"
            var currentEnabled = true
            func flush() {
                guard let name = currentName else { return }
                let key = "codex:\(name)"
                if seen.insert(key).inserted {
                    list.append(OWNFederatedMCPServer(name: name, source: "codex", transport: currentTransport, enabled: currentEnabled))
                }
                currentName = nil
                currentTransport = "stdio"
                currentEnabled = true
            }
            for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("[mcp_servers.") && line.hasSuffix("]") {
                    flush()
                    let inner = String(line.dropFirst("[mcp_servers.".count).dropLast())
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                    if !inner.contains(".") {
                        currentName = inner
                    }
                } else if line.hasPrefix("[") {
                    flush()
                } else if currentName != nil {
                    if line.hasPrefix("url ") || line.hasPrefix("url=") { currentTransport = "http" }
                    if line.hasPrefix("enabled") && line.lowercased().contains("false") { currentEnabled = false }
                }
            }
            flush()
        }

        // 2. Antigravity MCP config & plugin MCPs
        let agyConfig = home.appendingPathComponent(".gemini/antigravity/mcp_config.json")
        if let data = fm.contents(atPath: agyConfig.path),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let map = obj["mcpServers"] as? [String: Any] {
            for (name, spec) in map.sorted(by: { $0.key < $1.key }) {
                let dict = spec as? [String: Any]
                let transport = (dict?["serverUrl"] != nil || dict?["url"] != nil) ? "http" : "stdio"
                let enabled = (dict?["disabled"] as? Bool) != true
                let key = "antigravity:\(name)"
                if seen.insert(key).inserted {
                    list.append(OWNFederatedMCPServer(name: name, source: "antigravity", transport: transport, enabled: enabled))
                }
            }
        }
        let agyPluginsMCP = home.appendingPathComponent(".gemini/antigravity/mcp")
        if let dirs = try? fm.contentsOfDirectory(atPath: agyPluginsMCP.path) {
            for name in dirs.sorted() where !name.hasPrefix(".") {
                let key = "antigravity-plugin:\(name)"
                if seen.insert(key).inserted {
                    list.append(OWNFederatedMCPServer(name: name, source: "antigravity-plugin", transport: "mcp", enabled: true))
                }
            }
        }

        return list
    }

    nonisolated private static func scanSkills() -> [OWNFederatedSkill] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let roots = [
            home.appendingPathComponent(".ai-core/skills"),
            home.appendingPathComponent(".gemini/config/plugins/ai-core/skills"),
        ]
        var seen = Set<String>()
        var results: [OWNFederatedSkill] = []
        for root in roots {
            guard let entries = try? fm.contentsOfDirectory(atPath: root.path) else { continue }
            for slug in entries.sorted() where !slug.hasPrefix(".") && seen.insert(slug).inserted {
                let skillFile = root.appendingPathComponent(slug).appendingPathComponent("SKILL.md")
                guard let data = fm.contents(atPath: skillFile.path),
                      let head = String(data: data.prefix(2048), encoding: .utf8) else { continue }
                let (name, desc) = parseSkillFrontmatter(head)
                results.append(OWNFederatedSkill(
                    slug: slug,
                    name: name ?? slug,
                    description: desc ?? ""
                ))
            }
        }
        return results
    }

    nonisolated private static func parseSkillFrontmatter(_ head: String) -> (String?, String?) {
        guard head.hasPrefix("---") else { return (nil, nil) }
        let parts = head.components(separatedBy: "---")
        guard parts.count >= 3 else { return (nil, nil) }
        var name: String?
        var desc: String?
        for line in parts[1].split(separator: "\n") {
            let s = line.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("name:") {
                name = String(s.dropFirst(5)).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            } else if s.hasPrefix("description:") {
                desc = String(s.dropFirst(12)).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            }
        }
        return (name, desc)
    }
}

// MARK: - 2080 Mega-Proxy Federation Center View (`⌘3`)

struct OWNFederationHubView: View {
    @ObservedObject var federation: OWNFederationModel = .shared
    @ObservedObject var bridgeModel: GeminiBridgeModel = .shared
    @ObservedObject var boardModel: OWNTaskBoardModel = .shared
    @ObservedObject private var localizer = OWNLocalizer.shared
    var onOpenCloudSettings: (() -> Void)? = nil

    @FedState private var skillQuery = ""
    @FedState private var installingCodex = false

    private var filteredSkills: [OWNFederatedSkill] {
        let q = skillQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return federation.skills }
        return federation.skills.filter {
            $0.name.localizedStandardContains(q) || $0.description.localizedStandardContains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            if let msg = federation.lastActionMessage {
                DSBanner(message: LD(msg), tone: .positive, symbol: "checkmark.circle.fill")
            }
            autoBridgeGrid
            mcpServersSection
            skillsLibrarySection
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task {
            await federation.scan()
        }
        .accessibilityIdentifier("own-federation-hub")
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(L("Mega-Proxy & Federation"))
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)
                    DSStatPill(label: "Daemon", value: "Rust", tint: WorkspaceStyle.positive)
                }
                Text(L("One brain across Codex, Antigravity, Gemini, ChatGPT, Claude, and DeepSeek with shared MCP tools and skills."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            }
            Spacer()
            Button {
                Task { await federation.scan() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(WorkspaceButton(restingFill: true))
            .disabled(federation.isScanning)
            .help(L("Rescan MCP servers and skills"))
        }
    }

    private var autoBridgeGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 420), spacing: 10)], spacing: 10) {
            // Card 1: Codex CLI Auto-Bridge
            bridgeCard(
                title: L("Codex CLI Bridge"),
                status: L(federation.isCodexBridged ? "Bridged" : "Ready to connect"),
                statusColor: federation.isCodexBridged ? WorkspaceStyle.positive : WorkspaceStyle.accentBlue,
                symbol: "terminal.fill",
                detail: L("Exposes OWN Kanban, own_context, and shared Antigravity skills directly inside Codex.")
            ) {
                Button {
                    installingCodex = true
                    Task {
                        await federation.installBridgeIntoCodex()
                        installingCodex = false
                    }
                } label: {
                    Text(L(installingCodex ? "Bridging…" : (federation.isCodexBridged ? "Re-sync Codex" : "Bridge Codex")))
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(height: 27)
                }
                .buttonStyle(WorkspacePrimaryButton())
                .disabled(installingCodex)
            }

            // Card 2: Antigravity / Cursor / Claude Code Universal JSON
            bridgeCard(
                title: L("Antigravity & Local IDEs"),
                status: L(federation.isAntigravityBridged ? "Bridged" : "1-click JSON"),
                statusColor: federation.isAntigravityBridged ? WorkspaceStyle.positive : WorkspaceStyle.accentViolet,
                symbol: "sparkles",
                detail: L("Shares Codex MCP inventory, Board tasks, and local skills over fast loopback MCP.")
            ) {
                Button {
                    federation.copyUniversalMCPConfig(publicURL: nil)
                } label: {
                    Label(L("Copy MCP JSON"), systemImage: "doc.on.doc")
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(height: 27)
                }
                .buttonStyle(WorkspaceButton(restingFill: true))
            }

            // Card 3: Any Web / Cloud Chat (Gemini, ChatGPT, Claude Web, DeepSeek)
            bridgeCard(
                title: L("Web & Cloud AI Agents"),
                status: L(bridgeModel.snapshot.publicURL != nil ? "HTTPS Live" : "Local Only"),
                statusColor: bridgeModel.snapshot.publicURL != nil ? WorkspaceStyle.positive : WorkspaceStyle.caution,
                symbol: "globe",
                detail: L("Connect Gemini Web, ChatGPT, Claude, or DeepSeek to work on your tasks and skills.")
            ) {
                HStack(spacing: 8) {
                    Button {
                        federation.copyUniversalWebPrompt(publicURL: bridgeModel.snapshot.publicURL)
                    } label: {
                        Label(L("Copy Prompt"), systemImage: "doc.on.doc")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 10)
                            .frame(height: 27)
                    }
                    .buttonStyle(WorkspacePrimaryButton())
                    if let onOpenCloudSettings {
                        Button(L("Cloud Setup")) { onOpenCloudSettings() }
                            .buttonStyle(WorkspaceButton(restingFill: true))
                    }
                }
            }
        }
    }

    private func bridgeCard<Action: View>(
        title: String,
        status: String,
        statusColor: Color,
        symbol: String,
        detail: String,
        @ViewBuilder action: () -> Action
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                WorkspaceIconSlot(symbol: symbol, size: 28, iconSize: 13, tint: statusColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.ink)
                    Text(status)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(statusColor)
                }
                Spacer()
            }
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            action()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
                .strokeBorder(WorkspaceStyle.hairline, lineWidth: 0.5)
        )
    }

    private var mcpServersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Federated MCP Servers")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Text("\(federation.mcpServers.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                Spacer()
                Text("Exposed via own_catalog to all connected agents")
                    .font(.system(size: 10.5))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
            }
            if federation.mcpServers.isEmpty {
                DSEmptyState(
                    "No external MCP servers detected",
                    detail: "Configured Codex and Antigravity MCP servers appear here automatically.",
                    symbol: "puzzlepiece.extension",
                    layout: .inline
                )
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 300), spacing: 8)], spacing: 8) {
                    ForEach(federation.mcpServers) { server in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(server.enabled ? WorkspaceStyle.positive : WorkspaceStyle.subtleInk)
                                .frame(width: 6, height: 6)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: server.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(WorkspaceStyle.ink)
                                    .lineLimit(1)
                                Text("\(server.source) (\(server.transport))")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(WorkspaceStyle.subtleInk)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
        }
    }

    private var skillsLibrarySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Unified Skills Brain")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Text("\(filteredSkills.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                Spacer()
                WorkspaceTextField(placeholder: "Filter skills…", text: $skillQuery, symbol: "magnifyingglass")
                    .frame(width: 190)
            }

            if filteredSkills.isEmpty {
                Text("No matching skills found.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 240, maximum: 380), spacing: 8)], spacing: 8) {
                    ForEach(filteredSkills.prefix(30)) { skill in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: skill.name)
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(WorkspaceStyle.ink)
                                .lineLimit(1)
                            if !skill.description.isEmpty {
                                Text(verbatim: skill.description)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(WorkspaceStyle.mutedInk)
                                    .lineLimit(2)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
        }
    }
}
