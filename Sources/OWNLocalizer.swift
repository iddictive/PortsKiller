import AppKit
import Combine
import Foundation
import NaturalLanguage
import SwiftUI
#if canImport(Translation)
@preconcurrency import Translation
#endif

// MARK: - Language Catalog & Status

enum OWNLanguagePackStatus: String, Equatable, Sendable {
    case source
    case installed
    case downloadable
    case unsupported
}

struct OWNLanguageOption: Identifiable, Hashable, Sendable {
    let code: String
    let nativeName: String
    let englishName: String
    var status: OWNLanguagePackStatus

    var id: String { code }
}

// MARK: - Token Masking & Source Language Detection

enum OWNTranslationMasker {
    struct MaskedText: Equatable, Sendable {
        let masked: String
        let tokens: [String]
    }

    static let protectedBrandTokens: [String] = [
        "PortsKiller", "LaunchAgent", "Antigravity", "Homebrew", "Keychain",
        "Worktree", "SwiftUI", "macOS", "GitHub", "Claude", "Gemini",
        "Codex", "Gmail", "OAuth", "Kanban", "JSONL", "HTTPS", "HTTP",
        "APFS", "PKCE", "JSON", "OWN", "PID", "CPU", "RAM", "GPU", "NPU",
        "MCP", "CLI", "LSP", "API", "SSH", "URL", "DNS", "TLS", "SSL",
        "DMG", "IPC", "XPC", "GUI", "CoW", "Git", "UI", "UX"
    ]

    private static let patternRegexes: [NSRegularExpression] = {
        let patterns = [
            // Format specifiers (%@, %lld, %1$@, %.1f%%, %d)
            #"%(?:\d+\$)?[-+# 0]*(?:\d+|\*)?(?:\.(?:\d+|\*))?(?:ll|l|h|hh|z|t|j)?[@dDuUxXoOfeEgGcCsSpaAF%]"#,
            // URLs and localhost:port
            #"https?://[^\s,)\]]+"#,
            #"\blocalhost:\d{2,5}\b"#,
            // Standalone ports like :3000
            #"(?<!\w):\d{2,5}\b"#,
            // File paths like ~/.codex or /Applications/OWN.app or package.json
            #"(?:~/|/(?:Applications|Users|Library|System|tmp|var|opt)/)[^\s,)\]]+"#,
            #"\b[A-Za-z0-9_.-]+\.(?:json|swift|py|sh|toml|plist|dmg|app|md|env|log)\b"#,
            // Keyboard shortcuts (⌘1, ⇧⌘K, ⌘,)
            #"[⌘⌥⇧⌃]+[A-Za-z0-9,.\-/]"#
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0, options: []) }
    }()

    /// Computes non-overlapping ranges of technical/brand tokens that must not be mangled by NMT.
    static func protectedRanges(in text: String) -> [Range<String.Index>] {
        guard !text.isEmpty else { return [] }
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        var rawRanges: [NSRange] = []

        for regex in patternRegexes {
            for match in regex.matches(in: text, options: [], range: fullRange) {
                if match.range.length > 0 {
                    rawRanges.append(match.range)
                }
            }
        }

        // Exact word-boundary matches for brand / technical acronyms
        for token in protectedBrandTokens {
            let escaped = NSRegularExpression.escapedPattern(for: token)
            let pattern = #"(?<![A-Za-z0-9_])\#(escaped)(?![A-Za-z0-9_])"#
            if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
                for match in regex.matches(in: text, options: [], range: fullRange) {
                    if match.range.length > 0 {
                        rawRanges.append(match.range)
                    }
                }
            }
        }

        // Sort by start offset, longest first on tie, then merge/deduplicate overlaps.
        rawRanges.sort {
            if $0.location != $1.location { return $0.location < $1.location }
            return $0.length > $1.length
        }

        var merged: [NSRange] = []
        for candidate in rawRanges {
            if let last = merged.last, candidate.location < last.location + last.length {
                continue
            }
            merged.append(candidate)
        }

        return merged.compactMap { Range($0, in: text) }
    }

    /// Replaces protected tokens with sentinel placeholders for NMT backends without native skip attributes.
    static func mask(_ text: String) -> MaskedText {
        let ranges = protectedRanges(in: text)
        guard !ranges.isEmpty else { return MaskedText(masked: text, tokens: []) }
        var result = ""
        var tokens: [String] = []
        var cursor = text.startIndex
        for range in ranges {
            result += text[cursor..<range.lowerBound]
            let token = String(text[range])
            let placeholder = "ZXQ\(tokens.count)QXZ"
            tokens.append(token)
            result += placeholder
            cursor = range.upperBound
        }
        result += text[cursor..<text.endIndex]
        return MaskedText(masked: result, tokens: tokens)
    }

    static func unmask(_ text: String, tokens: [String]) -> String {
        guard !tokens.isEmpty else { return text }
        var output = text
        for (idx, token) in tokens.enumerated() {
            let variants = [
                "ZXQ\(idx)QXZ",
                "zxq\(idx)qxz",
                "Zxq\(idx)qxz",
                "ZXQ \(idx) QXZ"
            ]
            for variant in variants where output.contains(variant) {
                output = output.replacingOccurrences(of: variant, with: token)
            }
        }
        return output
    }

    #if canImport(Translation)
    @available(macOS 26.4, *)
    static func attributedSkippingProtected(_ text: String) -> AttributedString {
        var attributed = AttributedString(text)
        let ranges = protectedRanges(in: text)
        for range in ranges {
            if let attrRange = Range(range, in: attributed) {
                attributed[attrRange].translation.skipsTranslation = true
            }
        }
        return attributed
    }
    #endif

    /// Detects source language reliably even on short Russian/Ukrainian strings where
    /// NLLanguageRecognizer occasionally misclassifies Russian as Kazakh.
    static func detectLanguageCode(for text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "en" }

        let cyrillicCount = trimmed.unicodeScalars.filter { (0x0400...0x04FF).contains($0.value) }.count
        let latinCount = trimmed.unicodeScalars.filter {
            (0x0041...0x005A).contains($0.value) || (0x0061...0x007A).contains($0.value)
        }.count
        let cjkCount = trimmed.unicodeScalars.filter {
            (0x4E00...0x9FFF).contains($0.value) || (0x3040...0x30FF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value)
        }.count

        if cyrillicCount > 0 && cyrillicCount >= latinCount {
            let lower = trimmed.lowercased()
            let ukChars = CharacterSet(charactersIn: "іїєґ")
            if lower.unicodeScalars.contains(where: { ukChars.contains($0) }) {
                return "uk"
            }
            return "ru"
        }

        if cjkCount > 0 {
            let hasKana = trimmed.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) }
            if hasKana { return "ja" }
            let hasHangul = trimmed.unicodeScalars.contains { (0xAC00...0xD7AF).contains($0.value) }
            if hasHangul { return "ko" }
            return "zh-Hans"
        }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 3)
        if let dominant = recognizer.dominantLanguage {
            let raw = dominant.rawValue
            let confidence = hypotheses[dominant] ?? 0
            if raw == "zh-Hans" || raw == "zh-Hant" { return raw }
            let base = raw.split(separator: "-").first.map(String.init) ?? raw
            if base == "en" { return "en" }
            // Short technical Latin-script strings (e.g. "OWN-058 · APFS CoW") are frequently
            // misclassified as da/id/tr by NLLanguageRecognizer; require high confidence + length.
            if !base.isEmpty && base != "und" && latinCount >= 20 && confidence >= 0.80 {
                return base
            }
        }
        return "en"
    }

    /// Returns true if the string has no translatable letters (pure numbers, ports, symbols).
    static func isNonTranslatable(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if !trimmed.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) {
            return true
        }
        // Single pure technical/brand token or file path
        let ranges = protectedRanges(in: trimmed)
        if ranges.count == 1, ranges[0] == trimmed.startIndex..<trimmed.endIndex {
            return true
        }
        return false
    }
}

// MARK: - Core Short-Label UI Glossary

enum OWNTranslationGlossary {
    /// Curated overrides for ultra-short 1–3 word macOS developer-tool labels where
    /// sentence-level NMT frequently produces awkward literal translations (e.g. "Board" -> "Комплект").
    static let russian: [String: String] = [
        // Navigation & Destinations
        "Board": "Доска",
        "OWN Board": "Доска OWN",
        "Open Board": "Открыть доску",
        "Backlog": "Бэклог",
        "All tasks": "Все задачи",
        "System & Cloud": "Система и облако",
        "Add Task": "Добавить задачу",
        "Split Goal": "Разбить цель",
        "Giga-Chat": "Гига-чат",
        "Sessions": "Сессии",
        "Sessions & Runs": "Сессии и запуски",
        "Federation": "Федерация",
        "Projects": "Проекты",
        "Agents": "Агенты",
        "Dev": "Серверы",
        "Dev Servers": "Dev-серверы",
        "Ports": "Порты",
        "Activity": "Активность",
        "Workspace": "Среда",
        "Spending": "Расходы",
        "Cloud & Bridge": "Облако и мост",
        "Settings": "Настройки",
        "Settings…": "Настройки…",
        "Tools": "Инструменты",
        "System": "Система",
        "Apps": "Приложения",
        "Processes": "Процессы",

        // Menu & Window chrome
        "Open OWN": "Открыть OWN",
        "Quit OWN": "Выйти из OWN",
        "Repeat Prompts": "Повтор промптов",
        "Repeat Prompts…": "Повтор промптов…",
        "Open Repeat Prompts": "Открыть повтор промптов",
        "Window": "Окно",
        "Minimize": "Свернуть",
        "Zoom": "Растянуть",
        "Language": "Язык",

        // Actions & Controls
        "Add Project": "Добавить проект",
        "Add project": "Добавить проект",
        "Cancel": "Отмена",
        "Done": "Готово",
        "Close": "Закрыть",
        "Save": "Сохранить",
        "Delete": "Удалить",
        "Remove": "Удалить",
        "Stop": "Остановить",
        "Start": "Запустить",
        "Restart": "Перезапустить",
        "Refresh": "Обновить",
        "Retry": "Повторить",
        "Copy": "Скопировать",
        "Open": "Открыть",
        "Inspect": "Инспектор",
        "Details": "Детали",
        "Interrupt": "Прервать",
        "Interrupt this command?": "Прервать эту команду?",
        "Resume auto-scan": "Возобновить автоскан",
        "Pause auto-scan": "Пауза автоскана",
        "Tree": "Дерево",
        "Flat": "Список",
        "Reading…": "Чтение…",
        "Checking…": "Проверка…",
        "Not yet scanned": "Ещё не сканировано",
        "Scan unavailable": "Скан недоступен",
        "Scanned %@ ago": "Скан %@ назад",
        "Offline": "Офлайн",
        "Online": "Онлайн",
        "Live": "В работе",
        "Local Meta-Harness Online": "Локальный мета-харнесс онлайн",

        // Settings
        "Launch at login": "Запуск при входе",
        "Start OWN in the menu bar after macOS login.": "Запускать OWN в строке меню после входа в macOS.",
        "Menu bar metric": "Метрика в строке меню",
        "Live system readout beside the status icon.": "Показатель системы рядом со значком в трее.",
        "Application data": "Данные приложения",
        "Saved projects, connector settings and private runtime storage": "Сохранённые проекты, настройки коннекторов и локальное хранилище",
        "Codex session recovery": "Восстановление сессий Codex",
        "Software updates": "Обновления ПО",
        "Check for updates": "Проверить обновления",
        "Automatically check for updates": "Автоматически проверять обновления",
        "Automatically download updates": "Автоматически скачивать обновления",
        "Saved projects": "Сохранённые проекты",
        "On-device NPU translation": "NPU-перевод на устройстве",
        "Interface language": "Язык интерфейса",
        "Auto-translate dynamic text": "Автоперевод динамического текста",
        "UI terminology glossary": "Глоссарий UI-терминов",
        "Quick NPU translate": "Быстрый NPU-перевод",
        "Translate": "Перевести",
        "Re-translate UI": "Перевести заново",
        "Clear cache": "Очистить кэш",
        "Installed": "Установлен",
        "installed": "установлено",
        "cached": "в кэше",
        "Download": "Скачать",
        "Original": "Оригинал",
        "Translate with NPU": "Перевести на NPU",
        "Show original": "Показать оригинал",
        "Needs your decision": "Требует решения",
        "Auto-Verify": "Автопроверка",
        "Awaiting your review": "Ждёт проверки",
        "Kanban": "Канбан",
        "List": "Список",
        "Codex CLI Bridge": "Мост Codex CLI",
        "Bridge Codex": "Подключить Codex",
        "Re-sync Codex": "Обновить Codex",
        "Antigravity & Local IDEs": "Antigravity и локальные IDE",
        "Web & Cloud AI Agents": "Веб и облачные AI-агенты",
        "Copy Prompt": "Скопировать промпт",
        "Copy MCP JSON": "Скопировать MCP JSON",
        "Cloud Setup": "Настройка облака",
        "Track in OWN": "Добавить в OWN",

        // Board stages & Task labels
        "Inbox": "Входящие",
        "Queued": "В очереди",
        "Running": "Выполняется",
        "In Progress": "В работе",
        "Review": "Проверка",
        "Needs You": "Ждёт вас",
        "Blocked": "Заблокировано",
        "Completed": "Завершено",
        "Failed": "Ошибка",
        "New Task": "Новая задача",
        "All Projects": "Все проекты"
    ]

    static func lookup(_ source: String, languageCode: String) -> String? {
        if languageCode == "ru" {
            return russian[source]
        }
        return nil
    }
}

// MARK: - Persistent Disk Cache

struct OWNTranslationDiskCache: Codable {
    var schemaVersion: Int = 1
    var languageCode: String
    var entries: [String: String]
}

// MARK: - Single-Owner On-Device NPU Localizer

@MainActor
final class OWNLocalizer: ObservableObject {
    static let shared = OWNLocalizer()

    static let targetLanguageDefaultsKey = "own.localizer.targetLanguage"
    static let useGlossaryDefaultsKey = "own.localizer.useGlossary"
    static let autoTranslateDynamicDefaultsKey = "own.localizer.autoTranslateDynamic"

    @Published var targetLanguageCode: String {
        didSet {
            guard targetLanguageCode != oldValue else { return }
            defaults.set(targetLanguageCode, forKey: Self.targetLanguageDefaultsKey)
            handleLanguageChange(to: targetLanguageCode)
        }
    }

    @Published var useGlossary: Bool {
        didSet {
            guard useGlossary != oldValue else { return }
            defaults.set(useGlossary, forKey: Self.useGlossaryDefaultsKey)
            bumpRevision()
        }
    }

    @Published var autoTranslateDynamic: Bool {
        didSet {
            guard autoTranslateDynamic != oldValue else { return }
            defaults.set(autoTranslateDynamic, forKey: Self.autoTranslateDynamicDefaultsKey)
            bumpRevision()
        }
    }

    @Published private(set) var revision: Int = 0
    @Published private(set) var availableLanguages: [OWNLanguageOption] = OWNLocalizer.defaultLanguageOptions()
    @Published private(set) var isTranslating: Bool = false
    @Published private(set) var lastBatchDurationMs: Int?
    @Published private(set) var lastTranslatedCount: Int = 0
    @Published private(set) var lastError: String?
    @Published private(set) var downloadingLanguageCode: String?

    #if canImport(Translation)
    @Published var downloadConfiguration: Any?
    #endif

    private let defaults: UserDefaults
    private let cacheDirectory: URL
    private var cachesByLanguage: [String: [String: String]] = [:]
    private var pendingKeys: Set<String> = []
    private var inFlightKeys: Set<String> = []
    private var flushTask: Task<Void, Never>?
    private var activeBatchTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var pendingDownloadCompletions: [CheckedContinuation<Void, Never>] = []

    /// Test/override seam: allows unit tests or custom engines to substitute the NPU batch backend.
    var customBatchTranslator: ((_ texts: [String], _ sourceCode: String, _ targetCode: String) async throws -> [String: String])?

    init(
        defaults: UserDefaults = .standard,
        cacheDirectory: URL = PortsKillerStorage.appDirectory.appendingPathComponent("Translations", isDirectory: true)
    ) {
        self.defaults = defaults
        self.cacheDirectory = cacheDirectory
        let savedLang = defaults.string(forKey: Self.targetLanguageDefaultsKey) ?? "en"
        self.targetLanguageCode = savedLang
        self.useGlossary = defaults.object(forKey: Self.useGlossaryDefaultsKey) as? Bool ?? true
        self.autoTranslateDynamic = defaults.object(forKey: Self.autoTranslateDynamicDefaultsKey) as? Bool ?? true

        if savedLang != "en" {
            cachesByLanguage[savedLang] = loadCacheFromDisk(languageCode: savedLang)
        }
        Task { [weak self] in
            await self?.refreshLanguageAvailability()
        }
    }

    var isEnglish: Bool {
        targetLanguageCode == "en"
    }

    var currentLanguageOption: OWNLanguageOption {
        availableLanguages.first(where: { $0.code == targetLanguageCode })
            ?? OWNLanguageOption(code: targetLanguageCode, nativeName: displayNativeName(for: targetLanguageCode), englishName: displayEnglishName(for: targetLanguageCode), status: isEnglish ? .source : .installed)
    }

    var cachedEntryCount: Int {
        cachesByLanguage[targetLanguageCode]?.count ?? 0
    }

    var engineBackendDescription: String {
        #if canImport(Translation)
        if #available(macOS 26.0, *) {
            return "Apple Neural Engine · Translation"
        } else if #available(macOS 15.0, *) {
            return "Apple Neural Engine · Translation (macOS 15)"
        }
        #endif
        return "macOS 15+ required for NPU Translation"
    }

    var isNPUAvailableOnOS: Bool {
        #if canImport(Translation)
        if #available(macOS 15.0, *) { return true }
        #endif
        return false
    }

    // MARK: - Synchronous View Translation Lookup

    /// Primary synchronous UI translation lookup. Never blocks the main thread:
    /// returns glossary/cached value immediately or queues a debounced NPU batch.
    func t(_ source: String) -> String {
        guard !isEnglish, !source.isEmpty else { return source }
        if OWNTranslationMasker.isNonTranslatable(source) { return source }

        if useGlossary, let override = OWNTranslationGlossary.lookup(source, languageCode: targetLanguageCode) {
            return override
        }

        if let cached = cachesByLanguage[targetLanguageCode]?[source] {
            return cached
        }

        enqueueForBatchTranslation(source)
        return source
    }

    /// Translates a format template (protecting %@, %lld, %d, etc.) and applies arguments.
    func format(_ template: String, _ args: [CVarArg]) -> String {
        let translatedTemplate = t(template)
        guard !args.isEmpty else { return translatedTemplate }
        return String(format: translatedTemplate, locale: Locale(identifier: targetLanguageCode), arguments: args)
    }

    /// Synchronous lookup for dynamic user/agent text (respects autoTranslateDynamic).
    func dynamic(_ text: String, force: Bool = false) -> String {
        guard !isEnglish, !text.isEmpty else { return text }
        guard force || autoTranslateDynamic else { return text }
        if OWNTranslationMasker.isNonTranslatable(text) { return text }
        let detected = OWNTranslationMasker.detectLanguageCode(for: text)
        if Self.baseCode(detected) == Self.baseCode(targetLanguageCode) {
            return text
        }
        let cacheKey = Self.dynamicCacheKey(sourceCode: detected, text: text)
        if let cached = cachesByLanguage[targetLanguageCode]?[cacheKey] {
            return cached
        }
        enqueueForBatchTranslation(text, sourceOverride: detected, cacheKey: cacheKey)
        return text
    }

    // MARK: - Direct Async On-Demand NPU Translation (Live Sandbox & Inline Buttons)

    struct LiveTranslationResult: Sendable {
        let translatedText: String
        let detectedSourceCode: String
        let targetCode: String
        let durationMs: Int
        let fromCache: Bool
    }

    func translateOnDemand(_ text: String, sourceCode: String? = nil, targetCode: String? = nil) async throws -> LiveTranslationResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = targetCode ?? (isEnglish ? "ru" : targetLanguageCode)
        let source = sourceCode ?? OWNTranslationMasker.detectLanguageCode(for: trimmed)

        guard !trimmed.isEmpty else {
            return LiveTranslationResult(translatedText: text, detectedSourceCode: source, targetCode: target, durationMs: 0, fromCache: true)
        }
        if Self.baseCode(source) == Self.baseCode(target) {
            return LiveTranslationResult(translatedText: text, detectedSourceCode: source, targetCode: target, durationMs: 0, fromCache: true)
        }

        let cacheKey = source == "en" ? trimmed : Self.dynamicCacheKey(sourceCode: source, text: trimmed)
        if let existing = cachesByLanguage[target]?[cacheKey] {
            return LiveTranslationResult(translatedText: existing, detectedSourceCode: source, targetCode: target, durationMs: 0, fromCache: true)
        }

        let start = ContinuousClock.now
        let translatedMap = try await executeBatchOnNPU(texts: [trimmed], sourceCode: source, targetCode: target)
        let elapsed = ContinuousClock.now - start
        let ms = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)

        let translated = translatedMap[trimmed] ?? trimmed
        var langCache = cachesByLanguage[target] ?? loadCacheFromDisk(languageCode: target)
        langCache[cacheKey] = translated
        cachesByLanguage[target] = langCache
        scheduleSaveToDisk(languageCode: target)

        lastBatchDurationMs = ms
        lastTranslatedCount = 1
        lastError = nil

        return LiveTranslationResult(translatedText: translated, detectedSourceCode: source, targetCode: target, durationMs: ms, fromCache: false)
    }

    // MARK: - Language Selection, Pack Availability & Cache Control

    func selectLanguage(_ code: String) {
        if code == "en" {
            targetLanguageCode = "en"
            return
        }
        if let option = availableLanguages.first(where: { $0.code == code }), option.status == .downloadable {
            requestLanguagePackDownload(for: code)
            return
        }
        targetLanguageCode = code
    }

    func requestLanguagePackDownload(for code: String) {
        guard code != "en" else { return }
        #if canImport(Translation)
        if #available(macOS 26.4, *) {
            downloadingLanguageCode = code
            lastError = nil
            downloadConfiguration = TranslationSession.Configuration(
                source: Locale.Language(identifier: "en"),
                target: Locale.Language(identifier: code),
                preferredStrategy: .highFidelity
            )
            return
        } else if #available(macOS 15.0, *) {
            downloadingLanguageCode = code
            lastError = nil
            downloadConfiguration = TranslationSession.Configuration(
                source: Locale.Language(identifier: "en"),
                target: Locale.Language(identifier: code)
            )
            return
        }
        #endif
        lastError = "macOS 15+ is required for on-device NPU language packs."
    }

    #if canImport(Translation)
    @available(macOS 15.0, *)
    func handleDownloadSession(_ session: TranslationSession) async {
        let requestedCode = downloadingLanguageCode ?? targetLanguageCode
        do {
            try await session.prepareTranslation()
            await refreshLanguageAvailability()
            downloadingLanguageCode = nil
            downloadConfiguration = nil
            lastError = nil
            if requestedCode != "en" {
                targetLanguageCode = requestedCode
                flushPendingNow()
            }
        } catch {
            downloadingLanguageCode = nil
            downloadConfiguration = nil
            lastError = error.localizedDescription
        }
    }
    #endif

    func refreshLanguageAvailability() async {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            let availability: LanguageAvailability
            if #available(macOS 26.4, *) {
                availability = LanguageAvailability(preferredStrategy: .highFidelity)
            } else {
                availability = LanguageAvailability()
            }
            let supported = await availability.supportedLanguages
            let canonicalCodes = Self.deduplicatedCanonicalCodes(from: supported)
            let en = Locale.Language(identifier: "en")
            var options: [OWNLanguageOption] = [
                OWNLanguageOption(code: "en", nativeName: "English", englishName: "English", status: .source)
            ]

            for code in canonicalCodes where code != "en" {
                let status = await availability.status(from: en, to: Locale.Language(identifier: code))
                let mapped: OWNLanguagePackStatus
                switch status {
                case .installed: mapped = .installed
                case .supported: mapped = .downloadable
                case .unsupported: mapped = .unsupported
                @unknown default: mapped = .unsupported
                }
                guard mapped != .unsupported else { continue }
                options.append(OWNLanguageOption(
                    code: code,
                    nativeName: displayNativeName(for: code),
                    englishName: displayEnglishName(for: code),
                    status: mapped
                ))
            }

            options.sort { lhs, rhs in
                if lhs.code == "en" { return true }
                if rhs.code == "en" { return false }
                if lhs.status != rhs.status {
                    return lhs.status == .installed
                }
                if lhs.code == "ru" { return true }
                if rhs.code == "ru" { return false }
                return lhs.englishName.localizedCaseInsensitiveCompare(rhs.englishName) == .orderedAscending
            }
            availableLanguages = options
            return
        }
        #endif
        availableLanguages = Self.defaultLanguageOptions()
    }

    func clearCache(for languageCode: String? = nil, retranslate: Bool = false) {
        let code = languageCode ?? targetLanguageCode
        cachesByLanguage[code] = [:]
        pendingKeys.removeAll()
        inFlightKeys.removeAll()
        let fileURL = cacheFileURL(for: code)
        try? FileManager.default.removeItem(at: fileURL)
        lastError = nil
        if retranslate && !isEnglish {
            bumpRevision()
        } else {
            bumpRevision()
        }
    }

    // MARK: - Internal Batch Pipeline

    private struct PendingRequest: Hashable {
        let sourceCode: String
        let text: String
        let cacheKey: String
    }

    private var pendingRequests: Set<PendingRequest> = []

    private func handleLanguageChange(to code: String) {
        flushTask?.cancel()
        pendingRequests.removeAll()
        pendingKeys.removeAll()
        inFlightKeys.removeAll()
        lastError = nil

        if code != "en", cachesByLanguage[code] == nil {
            cachesByLanguage[code] = loadCacheFromDisk(languageCode: code)
        }
        bumpRevision()
    }

    private func bumpRevision() {
        revision &+= 1
        NotificationCenter.default.post(name: .ownLanguageDidChange, object: self)
    }

    private func enqueueForBatchTranslation(_ text: String, sourceOverride: String? = nil, cacheKey: String? = nil) {
        let src = sourceOverride ?? "en"
        let key = cacheKey ?? text
        guard !inFlightKeys.contains(key), !pendingKeys.contains(key) else { return }

        pendingKeys.insert(key)
        let req = PendingRequest(sourceCode: src, text: text, cacheKey: key)
        pendingRequests.insert(req)

        // Defer task creation off the synchronous SwiftUI body pass.
        if flushTask == nil && activeBatchTask == nil {
            flushTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { return }
                self?.flushTask = nil
                self?.launchBatchTaskIfNeeded()
            }
        }
    }

    private func launchBatchTaskIfNeeded() {
        guard activeBatchTask == nil, !pendingRequests.isEmpty else { return }
        activeBatchTask = Task { @MainActor [weak self] in
            defer { self?.activeBatchTask = nil }
            await self?.flushPendingBatch()
        }
    }

    func flushPendingNow() {
        flushTask?.cancel()
        flushTask = nil
        launchBatchTaskIfNeeded()
    }

    func flushPendingAndWait() async {
        flushTask?.cancel()
        flushTask = nil
        while activeBatchTask != nil || !pendingRequests.isEmpty {
            if let active = activeBatchTask {
                await active.value
            } else if !pendingRequests.isEmpty {
                launchBatchTaskIfNeeded()
                if let active = activeBatchTask {
                    await active.value
                }
            }
        }
        if let save = saveTask {
            await save.value
        }
    }

    private func flushPendingBatch() async {
        guard !isEnglish else {
            pendingRequests.removeAll()
            pendingKeys.removeAll()
            return
        }

        let batch = Array(pendingRequests)
        guard !batch.isEmpty else { return }
        pendingRequests.removeAll()

        let activeTarget = targetLanguageCode
        for item in batch {
            pendingKeys.remove(item.cacheKey)
            inFlightKeys.insert(item.cacheKey)
        }

        isTranslating = true
        let start = ContinuousClock.now
        var translatedTotal = 0
        var batchError: String?

        // Group requests by source language so each NPU session uses a single valid pair.
        let grouped = Dictionary(grouping: batch, by: \.sourceCode)
        for (sourceCode, items) in grouped {
            guard Self.baseCode(sourceCode) != Self.baseCode(activeTarget) else { continue }
            let uniqueTexts = Array(Set(items.map(\.text)))
            do {
                let translatedMap = try await executeBatchOnNPU(
                    texts: uniqueTexts,
                    sourceCode: sourceCode,
                    targetCode: activeTarget
                )
                guard targetLanguageCode == activeTarget else { break }
                var langCache = cachesByLanguage[activeTarget] ?? [:]
                for item in items {
                    if let translated = translatedMap[item.text], !translated.isEmpty {
                        langCache[item.cacheKey] = translated
                        translatedTotal += 1
                    }
                }
                cachesByLanguage[activeTarget] = langCache
            } catch {
                batchError = error.localizedDescription
            }
        }

        for item in batch {
            inFlightKeys.remove(item.cacheKey)
        }

        let elapsed = ContinuousClock.now - start
        let ms = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)

        isTranslating = false
        if translatedTotal > 0 {
            lastBatchDurationMs = ms
            lastTranslatedCount = translatedTotal
            lastError = nil
            scheduleSaveToDisk(languageCode: activeTarget)
            bumpRevision()
        } else if let batchError {
            lastError = batchError
        }

        // If new keys arrived while this batch was running, flush them next.
        if !pendingRequests.isEmpty && flushTask == nil {
            flushTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(40))
                guard !Task.isCancelled else { return }
                self?.flushTask = nil
                self?.launchBatchTaskIfNeeded()
            }
        }
    }

    #if canImport(Translation)
    @available(macOS 26.0, *)
    nonisolated private static func runInstalledBatch(texts: [String], sourceCode: String, targetCode: String) async throws -> (status: OWNLanguagePackStatus, translations: [String: String]) {
        let sourceLang = Locale.Language(identifier: sourceCode)
        let targetLang = Locale.Language(identifier: targetCode)
        let session: TranslationSession
        if #available(macOS 26.4, *) {
            session = TranslationSession(installedSource: sourceLang, target: targetLang, preferredStrategy: .highFidelity)
        } else {
            session = TranslationSession(installedSource: sourceLang, target: targetLang)
        }
        var result: [String: String] = [:]

        do {
            // Chunk into batches of 40 so NPU memory & latency stay snappy.
            let chunkSize = 40
            var idx = 0
            while idx < texts.count {
                let end = min(idx + chunkSize, texts.count)
                let slice = Array(texts[idx..<end])
                if #available(macOS 26.4, *) {
                    let requests = slice.enumerated().map { offset, text in
                        TranslationSession.Request(
                            sourceText: OWNTranslationMasker.attributedSkippingProtected(text),
                            clientIdentifier: "\(offset)"
                        )
                    }
                    let responses = try await session.translations(from: requests)
                    for response in responses {
                        if let idStr = response.clientIdentifier, let offset = Int(idStr), offset < slice.count {
                            result[slice[offset]] = response.targetText
                        } else {
                            result[response.sourceText] = response.targetText
                        }
                    }
                } else {
                    let maskedItems = slice.map { OWNTranslationMasker.mask($0) }
                    let requests = maskedItems.enumerated().map { offset, item in
                        TranslationSession.Request(sourceText: item.masked, clientIdentifier: "\(offset)")
                    }
                    let responses = try await session.translations(from: requests)
                    for response in responses {
                        if let idStr = response.clientIdentifier, let offset = Int(idStr), offset < slice.count {
                            result[slice[offset]] = OWNTranslationMasker.unmask(response.targetText, tokens: maskedItems[offset].tokens)
                        }
                    }
                }
                idx = end
            }
            return (.installed, result)
        } catch {
            let availability: LanguageAvailability
            if #available(macOS 26.4, *) {
                availability = LanguageAvailability(preferredStrategy: .highFidelity)
            } else {
                availability = LanguageAvailability()
            }
            let status = await availability.status(from: sourceLang, to: targetLang)
            if status == .supported {
                return (.downloadable, [:])
            }
            if status == .unsupported {
                return (.unsupported, [:])
            }
            throw error
        }
    }
    #endif

    private func executeBatchOnNPU(texts: [String], sourceCode: String, targetCode: String) async throws -> [String: String] {
        if let customBatchTranslator {
            return try await customBatchTranslator(texts, sourceCode, targetCode)
        }

        #if canImport(Translation)
        if #available(macOS 26.0, *) {
            let outcome = try await Self.runInstalledBatch(texts: texts, sourceCode: sourceCode, targetCode: targetCode)
            switch outcome.status {
            case .installed:
                return outcome.translations
            case .downloadable:
                if sourceCode == "en" {
                    requestLanguagePackDownload(for: targetCode)
                    throw NSError(
                        domain: "OWNLocalizer",
                        code: 1001,
                        userInfo: [NSLocalizedDescriptionKey: "Language pack '\(sourceCode) → \(targetCode)' is not downloaded yet. Confirm the macOS download prompt."]
                    )
                }
                return [:]
            case .unsupported, .source:
                if sourceCode == "en" {
                    throw NSError(
                        domain: "OWNLocalizer",
                        code: 1002,
                        userInfo: [NSLocalizedDescriptionKey: "Language pair \(sourceCode) → \(targetCode) is unsupported on this Mac."]
                    )
                }
                return [:]
            }
        }
        #endif

        throw NSError(
            domain: "OWNLocalizer",
            code: 1003,
            userInfo: [NSLocalizedDescriptionKey: "On-device NPU Translation requires macOS 15+ (direct session macOS 26+)."]
        )
    }

    // MARK: - Disk Persistence

    private func cacheFileURL(for languageCode: String) -> URL {
        let safeCode = languageCode.replacingOccurrences(of: "/", with: "_")
        return cacheDirectory.appendingPathComponent("\(safeCode).json")
    }

    private func loadCacheFromDisk(languageCode: String) -> [String: String] {
        let url = cacheFileURL(for: languageCode)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(OWNTranslationDiskCache.self, from: data),
              decoded.schemaVersion == 1 else {
            return [:]
        }
        return decoded.entries
    }

    private func scheduleSaveToDisk(languageCode: String) {
        let entries = cachesByLanguage[languageCode] ?? [:]
        let directory = cacheDirectory
        let fileURL = cacheFileURL(for: languageCode)
        saveTask?.cancel()
        saveTask = Task.detached(priority: .utility) {
            guard !Task.isCancelled else { return }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let payload = OWNTranslationDiskCache(schemaVersion: 1, languageCode: languageCode, entries: entries)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            if let data = try? encoder.encode(payload) {
                try? data.write(to: fileURL, options: .atomic)
            }
        }
    }

    // MARK: - Helpers

    static func dynamicCacheKey(sourceCode: String, text: String) -> String {
        "__dyn:\(sourceCode):\(text)"
    }

    static func baseCode(_ code: String) -> String {
        if code.hasPrefix("zh-Hans") || code == "zh" { return "zh-Hans" }
        if code.hasPrefix("zh-Hant") || code == "zh-TW" || code == "zh-HK" { return "zh-Hant" }
        return code.split(separator: "-").first.map(String.init) ?? code
    }

    #if canImport(Translation)
    private static func deduplicatedCanonicalCodes(from languages: [Locale.Language]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for lang in languages {
            let id = lang.minimalIdentifier
            let canonical: String
            if id == "zh" || id.hasPrefix("zh-Hans") {
                canonical = "zh-Hans"
            } else if id == "zh-TW" || id == "zh-HK" || id.hasPrefix("zh-Hant") {
                canonical = "zh-Hant"
            } else {
                canonical = id.split(separator: "-").first.map(String.init) ?? id
            }
            if seen.insert(canonical).inserted {
                result.append(canonical)
            }
        }
        return result
    }
    #endif

    private func displayNativeName(for code: String) -> String {
        let locale = Locale(identifier: code)
        if let localized = locale.localizedString(forIdentifier: code) {
            return localized.prefix(1).uppercased(with: locale) + localized.dropFirst()
        }
        return code.uppercased()
    }

    private func displayEnglishName(for code: String) -> String {
        let en = Locale(identifier: "en")
        return en.localizedString(forIdentifier: code) ?? code.uppercased()
    }

    private static func defaultLanguageOptions() -> [OWNLanguageOption] {
        [
            OWNLanguageOption(code: "en", nativeName: "English", englishName: "English", status: .source),
            OWNLanguageOption(code: "ru", nativeName: "Русский", englishName: "Russian", status: .installed),
            OWNLanguageOption(code: "uk", nativeName: "Українська", englishName: "Ukrainian", status: .downloadable),
            OWNLanguageOption(code: "es", nativeName: "Español", englishName: "Spanish", status: .downloadable),
            OWNLanguageOption(code: "de", nativeName: "Deutsch", englishName: "German", status: .downloadable),
            OWNLanguageOption(code: "fr", nativeName: "Français", englishName: "French", status: .downloadable),
            OWNLanguageOption(code: "ja", nativeName: "日本語", englishName: "Japanese", status: .downloadable),
            OWNLanguageOption(code: "zh-Hans", nativeName: "简体中文", englishName: "Chinese (Simplified)", status: .downloadable),
        ]
    }
}

extension Notification.Name {
    static let ownLanguageDidChange = Notification.Name("com.md.PortsKiller.ownLanguageDidChange")
}

// MARK: - Ergonomic Global Translation Helpers

@MainActor
@inline(__always)
func L(_ text: String) -> String {
    OWNLocalizer.shared.t(text)
}

@MainActor
@inline(__always)
func LF(_ template: String, _ args: CVarArg...) -> String {
    OWNLocalizer.shared.format(template, args)
}

@MainActor
@inline(__always)
func LD(_ dynamicText: String, force: Bool = false) -> String {
    OWNLocalizer.shared.dynamic(dynamicText, force: force)
}

// MARK: - SwiftUI On-Demand Pack Download Host

struct OWNTranslationDownloadHost: ViewModifier {
    @ObservedObject var localizer: OWNLocalizer

    func body(content: Content) -> some View {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            content.translationTask(localizer.downloadConfiguration as? TranslationSession.Configuration) { session in
                await localizer.handleDownloadSession(session)
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}
