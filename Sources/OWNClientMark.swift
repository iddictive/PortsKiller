import SwiftUI

/// Display mark for a client-reported product name. The mark is deliberately
/// never used for authorization. Only known local app bundles are resolved;
/// no client-supplied path, URL or brand download is accepted.
struct OWNClientMark: View {
    let name: String
    var isLocal = false
    var size: CGFloat = 26
    var fallback: String = "link"
    var tint = WorkspaceStyle.mutedInk

    @MainActor private var bundlePaths: [String] {
        guard !isLocal else { return [] }
        switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "google", "gemini", "google gemini", "gemini mac mcp":
            return ["/Applications/Gemini.app"]
        case "codex", "openai codex", "chatgpt", "openai":
            return ["/Applications/Codex.app", "/Applications/ChatGPT.app"]
        case "antigravity", "google antigravity":
            return ["/Applications/Antigravity.app"]
        case "claude", "claude code", "anthropic":
            return ["/Applications/Claude.app"]
        default:
            return []
        }
    }

    var body: some View {
        Group {
            if let icon = bundlePaths.lazy.compactMap({ ProcessIconResolver.appIcon(executablePath: $0) }).first {
                Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: isLocal ? "desktopcomputer" : fallback)
                    .font(.system(size: size * 0.52, weight: .medium))
                    .foregroundStyle(tint)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
