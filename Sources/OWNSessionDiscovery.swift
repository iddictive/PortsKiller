import Combine
import Foundation

// MARK: - Live External Session Discovery (Codex ~/.codex/sessions + Antigravity agy conversations)

struct OWNExternalSession: Identifiable, Equatable, Sendable {
    let id: String // "<provider>:<externalSessionID>"
    let provider: OWNLocalProvider
    let externalSessionID: String
    let title: String
    let projectName: String?
    let cwd: String?
    let status: String // "running" | "idle"
    let updatedAt: Date
    let sizeLabel: String?
    let previewText: String?
}

@MainActor
final class OWNSessionDiscoveryModel: ObservableObject {
    static let shared = OWNSessionDiscoveryModel()

    @Published private(set) var sessions: [OWNExternalSession] = []
    @Published private(set) var isScanning = false
    @Published private(set) var lastScanAt: Date?

    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }

        let discovered = await Task.detached(priority: .utility) {
            var all: [OWNExternalSession] = []
            all += Self.scanCodexSessions(limit: 24)
            all += Self.scanAntigravityConversations(limit: 24)
            return all.sorted { $0.updatedAt > $1.updatedAt }
        }.value

        sessions = discovered
        lastScanAt = Date()
    }

    /// Returns the board task ID if this external session is already bound to a Kanban task.
    func linkedTaskID(for session: OWNExternalSession, in board: OWNTaskBoardDocument?) -> String? {
        guard let board else { return nil }
        return board.tasks.first(where: { task in
            task.sessions.contains(where: {
                $0.provider == session.provider.rawValue && $0.externalSessionID == session.externalSessionID
            })
        })?.id
    }

    /// Attaches an existing Codex or Antigravity conversation to an existing Board task (`Task ≠ Chat`).
    func attach(_ session: OWNExternalSession, to taskID: String, boardModel: OWNTaskBoardModel) async -> Bool {
        let summary = OWNProviderRuntime.sanitizeSummary(session.previewText ?? session.title, limit: 550)
        return await boardModel.upsertSession(
            taskID: taskID,
            provider: session.provider.rawValue,
            externalSessionID: session.externalSessionID,
            state: session.status == "running" ? "running" : "idle",
            summary: summary
        )
    }

    /// Promotes an unlinked Codex or Antigravity chat into a first-class Kanban task on the Board.
    func promoteToTask(_ session: OWNExternalSession, boardModel: OWNTaskBoardModel) async -> String? {
        guard let board = boardModel.board else { return nil }
        // Match registered checkout by cwd if available
        let checkoutID: String? = session.cwd.flatMap { cwd in
            let norm = URL(fileURLWithPath: cwd).standardizedFileURL.resolvingSymlinksInPath().path
            return board.registry.checkouts.first(where: { _, ch in
                let chNorm = URL(fileURLWithPath: ch.root).standardizedFileURL.resolvingSymlinksInPath().path
                return norm == chNorm || norm.hasPrefix(chNorm + "/")
            })?.key
        }
        let beforeIDs = Set(board.tasks.map(\.id))
        let cleanTitle = OWNProviderRuntime.sanitizeSummary(session.title, limit: 150)
        let cleanDetail = OWNProviderRuntime.sanitizeSummary(
            session.previewText ?? "Promoted from \(session.provider.title) session \(String(session.externalSessionID.prefix(12))).",
            limit: 1000
        )
        guard await boardModel.create(
            title: cleanTitle.isEmpty ? "\(session.provider.title) session" : cleanTitle,
            detail: cleanDetail,
            priority: .normal,
            targetProvider: session.provider.rawValue,
            checkoutID: checkoutID
        ) else { return nil }

        guard let created = boardModel.board?.tasks.first(where: { !beforeIDs.contains($0.id) }) else {
            return nil
        }
        _ = await attach(session, to: created.id, boardModel: boardModel)
        return created.id
    }

    // MARK: - Codex JSONL Reader (Bounded Header + Tail, Never Loads Multi-MB Files)

    nonisolated static func scanCodexSessions(limit: Int) -> [OWNExternalSession] {
        let fm = FileManager.default
        let root = fm.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions", isDirectory: true)
        guard fm.fileExists(atPath: root.path) else { return [] }

        var candidates: [(url: URL, mtime: Date, size: UInt64)] = []
        if let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator {
                guard fileURL.pathExtension == "jsonl",
                      let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                      values.isRegularFile == true else { continue }
                let mtime = values.contentModificationDate ?? .distantPast
                let size = UInt64(values.fileSize ?? 0)
                candidates.append((fileURL, mtime, size))
            }
        }

        let recent = candidates.sorted { $0.mtime > $1.mtime }.prefix(limit)
        var results: [OWNExternalSession] = []
        for entry in recent {
            if let parsed = parseCodexRollout(url: entry.url, mtime: entry.mtime, size: entry.size) {
                results.append(parsed)
            }
        }
        return results
    }

    nonisolated static func parseCodexRollout(url: URL, mtime: Date, size: UInt64) -> OWNExternalSession? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        // Read bounded header (up to 16 KB) for session_meta and first user prompt
        let headerData = (try? handle.read(upToCount: 16_384)) ?? Data()
        let headerText = String(decoding: headerData, as: UTF8.self)

        var sessionID: String?
        var cwd: String?
        var firstPrompt: String?

        for line in headerText.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = obj["type"] as? String,
                  let payload = obj["payload"] as? [String: Any] else { continue }

            if type == "session_meta" {
                sessionID = (payload["id"] as? String) ?? (payload["session_id"] as? String)
                cwd = payload["cwd"] as? String
            } else if type == "response_item", (payload["role"] as? String) == "user", firstPrompt == nil {
                if let text = extractCodexContentText(payload["content"]) {
                    let cleaned = stripNoiseWrappers(text)
                    if !cleaned.isEmpty { firstPrompt = cleaned }
                }
            }
        }

        // Fallback session ID from filename suffix (`rollout-...-<uuid>.jsonl`)
        if sessionID == nil {
            let base = url.deletingPathExtension().lastPathComponent
            if base.count >= 36 {
                sessionID = String(base.suffix(36))
            }
        }
        guard let sid = sessionID, !sid.isEmpty else { return nil }

        // Read bounded tail (up to 24 KB) for latest snippet
        var latestSnippet: String?
        if size > 16_384 {
            let seekOffset = size > 24_576 ? size - 24_576 : 0
            try? handle.seek(toOffset: seekOffset)
            let tailData = (try? handle.read(upToCount: 24_576)) ?? Data()
            let tailText = String(decoding: tailData, as: UTF8.self)
            for line in tailText.split(separator: "\n").reversed() {
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let payload = obj["payload"] as? [String: Any],
                      let text = extractCodexContentText(payload["content"]) else { continue }
                let cleaned = stripNoiseWrappers(text)
                if !cleaned.isEmpty {
                    latestSnippet = cleaned
                    break
                }
            }
        }

        let projectName = cwd.map { URL(fileURLWithPath: $0).lastPathComponent }
        let isFresh = Date().timeIntervalSince(mtime) < 120
        let title = firstPrompt.map { String($0.prefix(96)) }
            ?? projectName.map { "Codex session in \($0)" }
            ?? "Codex session \(String(sid.prefix(8)))"

        return OWNExternalSession(
            id: "codex:\(sid)",
            provider: .codex,
            externalSessionID: sid,
            title: title,
            projectName: projectName,
            cwd: cwd,
            status: isFresh ? "running" : "idle",
            updatedAt: mtime,
            sizeLabel: ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file),
            previewText: latestSnippet ?? firstPrompt
        )
    }

    nonisolated private static func extractCodexContentText(_ raw: Any?) -> String? {
        if let str = raw as? String { return str }
        guard let blocks = raw as? [[String: Any]] else { return nil }
        for block in blocks {
            if let text = block["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }
        }
        return nil
    }

    nonisolated private static func stripNoiseWrappers(_ raw: String) -> String {
        let lines = raw.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        for line in lines where !line.isEmpty {
            if line.hasPrefix("<") && line.hasSuffix(">") { continue }
            if line.hasPrefix("# AGENTS.md") || line.hasPrefix("You are ") { continue }
            return String(line.prefix(240))
        }
        return ""
    }

    // MARK: - Antigravity CLI Conversation Scanner (`agy conversations list`)

    nonisolated static func scanAntigravityConversations(limit: Int) -> [OWNExternalSession] {
        guard let agy = OWNProviderRuntime.resolveExecutable(for: .antigravity) else { return [] }
        let res = Shell.run(agy, ["conversations", "list"])
        guard res.status == 0 else { return [] }
        return parseAgyConversationsOutput(res.output, limit: limit)
    }

    nonisolated static func parseAgyConversationsOutput(_ output: String, limit: Int) -> [OWNExternalSession] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"

        var results: [OWNExternalSession] = []
        let pattern = #"^([0-9a-f-]{36})\s+([0-9.]+\s+[KMG]?B)\s+(\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2})\s+(\S+)\s+(.*)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        for rawLine in output.split(separator: "\n") {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            let range = NSRange(line.startIndex..., in: line)
            guard let match = regex.firstMatch(in: line, range: range), match.numberOfRanges == 6 else { continue }
            func capture(_ idx: Int) -> String {
                guard let r = Range(match.range(at: idx), in: line) else { return "" }
                return String(line[r]).trimmingCharacters(in: .whitespaces)
            }
            let id = capture(1)
            let sizeLabel = capture(2)
            let modifiedStr = capture(3)
            let status = capture(4).lowercased()
            let title = capture(5)
            let date = formatter.date(from: modifiedStr) ?? Date()

            results.append(OWNExternalSession(
                id: "antigravity:\(id)",
                provider: .antigravity,
                externalSessionID: id,
                title: title.isEmpty || title == "(untitled)" ? "Antigravity \(String(id.prefix(8)))" : title,
                projectName: nil,
                cwd: nil,
                status: status == "running" ? "running" : "idle",
                updatedAt: date,
                sizeLabel: sizeLabel,
                previewText: title
            ))
            if results.count >= limit { break }
        }
        return results
    }
}
