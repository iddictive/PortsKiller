import SwiftUI

private typealias LocalizerViewState<Value> = SwiftUI.State<Value>

/// Settings card for on-device Apple Neural Engine (NPU) interface and content translation.
struct OWNLanguageSettingsSection: View {
    @ObservedObject private var localizer = OWNLocalizer.shared
    @LocalizerViewState private var showPlayground = false
    @LocalizerViewState private var sampleInput = ""
    @LocalizerViewState private var sampleOutput = ""
    @LocalizerViewState private var sampleMeta = ""
    @LocalizerViewState private var sampleRunning = false

    private var installedOptions: [OWNLanguageOption] {
        localizer.availableLanguages.filter { $0.status == .source || $0.status == .installed }
    }

    private var downloadableOptions: [OWNLanguageOption] {
        localizer.availableLanguages.filter { $0.status == .downloadable }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header + Language Picker
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(L("On-device NPU translation"))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.ink)
                        if localizer.isTranslating || localizer.downloadingLanguageCode != nil {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Circle()
                                .fill(localizer.isNPUAvailableOnOS ? WorkspaceStyle.positive : WorkspaceStyle.caution)
                                .frame(width: 6, height: 6)
                        }
                    }
                    Text(statusSubtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .lineLimit(2)
                }

                Spacer(minLength: 10)

                Menu {
                    ForEach(installedOptions) { option in
                        Button {
                            localizer.selectLanguage(option.code)
                        } label: {
                            HStack {
                                Text(languageMenuTitle(option))
                                if localizer.targetLanguageCode == option.code {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }

                    if !downloadableOptions.isEmpty {
                        Divider()
                        Menu(L("Download language pack…")) {
                            ForEach(downloadableOptions) { option in
                                Button {
                                    localizer.requestLanguagePackDownload(for: option.code)
                                } label: {
                                    Text("\(option.nativeName) (\(option.englishName))")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "globe")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.accentBlue)
                        Text(localizer.currentLanguageOption.nativeName)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.ink)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
                .menuStyle(.borderlessButton)
                .buttonStyle(WorkspaceButton(restingFill: true))
                .fixedSize()
                .accessibilityIdentifier("settings.npu-language-picker")
            }

            if let error = localizer.lastError, !error.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceStyle.caution)
                    Text(error)
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceStyle.caution)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // Toggles (shown cleanly in compact form)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Auto-translate dynamic text"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                    Text(L("Automatically translate task titles, notices and chat outputs on NPU."))
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
                Spacer()
                Toggle("", isOn: $localizer.autoTranslateDynamic)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(localizer.isEnglish)
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("UI terminology glossary"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                    Text(L("Keeps short navigation and button labels natural while NPU translates everything else."))
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
                Spacer()
                Toggle("", isOn: $localizer.useGlossary)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(localizer.isEnglish)
            }

            // Footer controls: live playground toggle + cache controls
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showPlayground.toggle()
                    }
                } label: {
                    Label(L("Quick NPU translate"), systemImage: showPlayground ? "chevron.down" : "sparkles")
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                }
                .buttonStyle(WorkspaceButton(selected: showPlayground, restingFill: true))
                .fixedSize()

                Spacer(minLength: 4)

                if !localizer.isEnglish {
                    Button {
                        localizer.clearCache(retranslate: true)
                    } label: {
                        Label(L("Re-translate UI"), systemImage: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true))
                    .disabled(localizer.isTranslating)
                    .fixedSize()

                    Button {
                        localizer.clearCache(retranslate: false)
                    } label: {
                        Text(L("Clear cache"))
                            .font(.system(size: 11.5, weight: .medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true))
                    .disabled(localizer.cachedEntryCount == 0)
                    .fixedSize()
                }
            }

            // Live NPU Playground
            if showPlayground {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField(L("Type any text to translate on NPU…"), text: $sampleInput)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .foregroundStyle(WorkspaceStyle.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                WorkspaceStyle.surfaceWell,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .onSubmit { runSampleTranslation() }

                        Button {
                            runSampleTranslation()
                        } label: {
                            HStack(spacing: 5) {
                                if sampleRunning {
                                    ProgressView().controlSize(.mini)
                                }
                                Text(L("Translate"))
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(WorkspaceButton(selected: true, restingFill: true))
                        .disabled(sampleRunning || sampleInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .fixedSize()
                    }

                    if !sampleOutput.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(sampleOutput)
                                .font(.system(size: 12.5))
                                .foregroundStyle(WorkspaceStyle.ink)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if !sampleMeta.isEmpty {
                                Text(verbatim: sampleMeta)
                                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                    .foregroundStyle(WorkspaceStyle.subtleInk)
                            }
                        }
                        .padding(10)
                        .background(
                            WorkspaceStyle.surfaceWell,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private var statusSubtitle: String {
        if let downloading = localizer.downloadingLanguageCode {
            return LF("Downloading NPU pack (%@)…", downloading)
        }
        if localizer.isEnglish {
            return "\(localizer.engineBackendDescription) · \(installedOptions.count - 1) \(L("installed"))"
        }
        var parts = [localizer.engineBackendDescription]
        if localizer.cachedEntryCount > 0 {
            parts.append("\(localizer.cachedEntryCount) \(L("cached"))")
        }
        if let ms = localizer.lastBatchDurationMs {
            parts.append("\(ms) ms")
        }
        return parts.joined(separator: "  ·  ")
    }

    private func languageMenuTitle(_ option: OWNLanguageOption) -> String {
        if option.code == "en" { return "English" }
        return "\(option.nativeName) — \(option.englishName)"
    }

    private func runSampleTranslation() {
        let query = sampleInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        sampleRunning = true
        Task { @MainActor in
            do {
                let detected = OWNTranslationMasker.detectLanguageCode(for: query)
                let target: String
                if !localizer.isEnglish && OWNLocalizer.baseCode(detected) != OWNLocalizer.baseCode(localizer.targetLanguageCode) {
                    target = localizer.targetLanguageCode
                } else if OWNLocalizer.baseCode(detected) == "en" {
                    target = "ru"
                } else {
                    target = "en"
                }
                let result = try await localizer.translateOnDemand(query, sourceCode: detected, targetCode: target)
                sampleOutput = result.translatedText
                let timing = result.fromCache ? "cache (0 ms)" : "\(result.durationMs) ms (NPU)"
                sampleMeta = "\(result.detectedSourceCode) → \(result.targetCode), \(timing)"
            } catch {
                sampleOutput = error.localizedDescription
                sampleMeta = ""
            }
            sampleRunning = false
        }
    }
}

/// Compact inline button that translates any arbitrary dynamic text block (task, chat, log) on NPU.
struct OWNInlineTranslateButton: View {
    let sourceText: String
    @Binding var translatedText: String?
    @LocalizerViewState private var busy = false

    var body: some View {
        Button {
            if translatedText != nil {
                translatedText = nil
                return
            }
            guard !busy else { return }
            busy = true
            Task { @MainActor in
                let localizer = OWNLocalizer.shared
                let detected = OWNTranslationMasker.detectLanguageCode(for: sourceText)
                let target: String
                if !localizer.isEnglish && OWNLocalizer.baseCode(detected) != OWNLocalizer.baseCode(localizer.targetLanguageCode) {
                    target = localizer.targetLanguageCode
                } else if OWNLocalizer.baseCode(detected) == "en" {
                    target = "ru"
                } else {
                    target = "en"
                }
                if let result = try? await localizer.translateOnDemand(sourceText, sourceCode: detected, targetCode: target) {
                    translatedText = result.translatedText
                }
                busy = false
            }
        } label: {
            HStack(spacing: 4) {
                if busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: translatedText == nil ? "globe" : "arrow.uturn.backward")
                        .font(.system(size: 10, weight: .medium))
                }
                Text(translatedText == nil ? L("Translate") : L("Original"))
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(translatedText == nil ? WorkspaceStyle.mutedInk : WorkspaceStyle.accentBlue)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
        }
        .buttonStyle(WorkspaceButton(selected: translatedText != nil, restingFill: true, cornerRadius: 6))
        .disabled(busy || sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .help(translatedText == nil ? L("Translate with NPU") : L("Show original"))
    }
}
