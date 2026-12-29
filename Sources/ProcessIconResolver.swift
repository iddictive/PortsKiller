import AppKit
import Darwin
import SwiftUI

/// Cached resolver for real macOS `.app` bundle icons and crisp semantic fallbacks.
@MainActor
enum ProcessIconResolver {
    private static let cache: NSCache<NSString, NSImage> = {
        let store = NSCache<NSString, NSImage>()
        store.countLimit = 128
        return store
    }()

    /// Resolves the real macOS application icon for a process executable path,
    /// walking out of nested Helper `.app` bundles to the outermost `.app`.
    static func appIcon(executablePath: String?, pid: Int32? = nil, provider: AgentActivity.Provider? = nil, fallbackName: String? = nil) -> NSImage? {
        if let path = executablePath, let bundle = enclosingAppBundlePath(for: path) {
            return cachedIcon(forFile: bundle)
        }
        if let pid, let running = NSRunningApplication(processIdentifier: pid),
           running.bundleURL?.pathExtension.lowercased() == "app",
           let icon = running.icon {
            return icon
        }
        if let pid, let path = liveExecutablePath(for: pid), let bundle = enclosingAppBundlePath(for: path) {
            return cachedIcon(forFile: bundle)
        }
        if let provider, let bundle = bundlePath(for: provider) {
            return cachedIcon(forFile: bundle)
        }
        if let name = fallbackName, let bundle = wellKnownAppBundle(matching: name) {
            return cachedIcon(forFile: bundle)
        }
        return nil
    }

    static func enclosingAppBundlePath(for path: String) -> String? {
        guard path.contains(".app/") || path.hasSuffix(".app") else { return nil }
        var components = path.split(separator: "/", omittingEmptySubsequences: false)
        // Prefer the outermost `.app` so Helper bundles inside Contents/Frameworks resolve to the parent app icon.
        if let firstAppIndex = components.firstIndex(where: { $0.lowercased().hasSuffix(".app") }) {
            let prefix = components[...firstAppIndex].joined(separator: "/")
            let resolved = prefix.hasPrefix("/") ? prefix : "/" + prefix
            if FileManager.default.fileExists(atPath: resolved) {
                return resolved
            }
        }
        while !components.isEmpty {
            let candidate = components.joined(separator: "/")
            if candidate.lowercased().hasSuffix(".app"), FileManager.default.fileExists(atPath: candidate) {
                return candidate
            }
            components.removeLast()
        }
        return nil
    }

    private static func bundlePath(for provider: AgentActivity.Provider) -> String? {
        let candidates: [String]
        switch provider {
        case .antigravity, .antigravityDesktop:
            candidates = ["/Applications/Antigravity.app"]
        case .codex:
            candidates = ["/Applications/Codex.app", "/Applications/ChatGPT.app"]
        case .claudeCode, .claudeDesktop:
            candidates = ["/Applications/Claude.app"]
        }
        return candidates.first(where: FileManager.default.fileExists(atPath:))
    }

    private static func wellKnownAppBundle(matching name: String) -> String? {
        let lower = name.lowercased()
        let candidates: [String]
        if lower.contains("antigravity") {
            candidates = ["/Applications/Antigravity.app"]
        } else if lower.contains("webkit") || lower.contains("safari") {
            candidates = ["/Applications/Safari.app", "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"]
        } else if lower.contains("finder") {
            candidates = ["/System/Library/CoreServices/Finder.app"]
        } else if lower.contains("chrome") {
            candidates = ["/Applications/Google Chrome.app"]
        } else if lower.contains("cursor") {
            candidates = ["/Applications/Cursor.app"]
        } else if lower.contains("claude") {
            candidates = ["/Applications/Claude.app"]
        } else if lower.contains("codex") || lower.contains("chatgpt") {
            candidates = ["/Applications/Codex.app", "/Applications/ChatGPT.app"]
        } else if lower.contains("simulator") || lower.contains("xcode") {
            candidates = ["/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app", "/Applications/Xcode.app"]
        } else if lower.contains("docker") {
            candidates = ["/Applications/Docker.app"]
        } else if lower.contains("telegram") {
            candidates = ["/Applications/Telegram.app"]
        } else if lower.contains("slack") {
            candidates = ["/Applications/Slack.app"]
        } else if lower.contains("whisperkiller") {
            candidates = ["/Applications/WhisperKiller.app"]
        } else if lower.contains("portskiller") {
            candidates = ["/Applications/PortsKiller.app"]
        } else {
            return nil
        }
        return candidates.first(where: FileManager.default.fileExists(atPath:))
    }

    private static func cachedIcon(forFile path: String) -> NSImage? {
        let key = path as NSString
        if let existing = cache.object(forKey: key) { return existing }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 64, height: 64)
        cache.setObject(icon, forKey: key)
        return icon
    }

    private static func liveExecutablePath(for pid: Int32) -> String? {
        guard pid > 1 else { return nil }
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let size = UInt32(buffer.count)
        let count = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, size) }
        guard count > 0 else { return nil }
        return String(decoding: buffer.prefix(while: { $0 != 0 }), as: UTF8.self)
    }

    static func semanticFallback(for label: String, defaultSymbol: String) -> (symbol: String, tint: Color) {
        let lower = label.lowercased()
        if lower.contains("next") {
            return ("bolt.horizontal.circle.fill", WorkspaceStyle.ink)
        }
        if lower.contains("vite") {
            return ("bolt.fill", WorkspaceStyle.caution)
        }
        if lower.contains("node") || lower.contains(".mjs") || lower.contains(".js") || lower.contains(".ts") {
            return ("hexagon.fill", WorkspaceStyle.positive)
        }
        if lower.contains("python") || lower.contains(".py") {
            return ("chevron.left.forwardslash.chevron.right", WorkspaceStyle.accentBlue)
        }
        if lower.contains("swift") || lower.contains("xcode") || lower.contains("clang") {
            return ("hammer.fill", WorkspaceStyle.caution)
        }
        if lower.contains("postgres") || lower.contains("redis") || lower.contains("mysql") || lower.contains("mongo") {
            return ("cylinder.split.1x2.fill", WorkspaceStyle.accentBlue)
        }
        if lower.contains("git") {
            return ("arrow.triangle.branch", WorkspaceStyle.caution)
        }
        if lower.contains("mcp") || lower.contains("hook") {
            return ("puzzlepiece.extension.fill", WorkspaceStyle.accentViolet)
        }
        return (defaultSymbol, WorkspaceStyle.mutedInk)
    }
}

/// Renders a real macOS app icon when available, or a crisp borderless semantic glyph — zero muddy grey square box.
struct ProcessIconView: View {
    let icon: NSImage?
    let fallbackSymbol: String
    var fallbackTint: Color = WorkspaceStyle.mutedInk
    var size: CGFloat = 24

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: size, height: size)
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.62, weight: .medium))
                    .foregroundStyle(fallbackTint)
                    .frame(width: size, height: size)
            }
        }
        .accessibilityHidden(true)
    }
}
