import AppKit
import SwiftUI

// MARK: - Canonical Design System Tokens (Layer 0: Foundations)
// Single source of truth for color, typography, spacing, corner radii, and control metrics.
// WorkspaceStyle delegates to DSTokens so the entire app shares one atomic scale.

enum DSTone: Equatable {
    case neutral
    case accent
    case positive
    case caution
    case negative
    case port

    var foreground: Color {
        switch self {
        case .neutral: DSTokens.Color.inkSecondary
        case .accent: DSTokens.Color.accentBlue
        case .positive: DSTokens.Color.positive
        case .caution: DSTokens.Color.caution
        case .negative: DSTokens.Color.negative
        case .port: DSTokens.Color.portAccent
        }
    }

    var fill: Color {
        switch self {
        case .neutral: DSTokens.Color.surfaceWell
        case .accent: DSTokens.Color.accentBlue.opacity(0.14)
        case .positive: DSTokens.Color.positive.opacity(0.14)
        case .caution: DSTokens.Color.caution.opacity(0.12)
        case .negative: DSTokens.Color.negative.opacity(0.12)
        case .port: DSTokens.Color.portAccent.opacity(0.14)
        }
    }
}

enum DSTextStyle {
    case pageTitle
    case sectionTitle
    case cardTitle
    case body
    case bodyMedium
    case callout
    case calloutMedium
    case calloutSemibold
    case caption
    case captionMedium
    case captionSemibold
    case micro
    case mono
    case monoSM
    case monoEmphasis
    case kpi
    case kpiCompact

    var font: Font {
        switch self {
        case .pageTitle: .system(size: 18, weight: .semibold)
        case .sectionTitle: .system(size: 14, weight: .semibold)
        case .cardTitle: .system(size: 13, weight: .semibold)
        case .body: .system(size: 12.5, weight: .regular)
        case .bodyMedium: .system(size: 12.5, weight: .medium)
        case .callout: .system(size: 12, weight: .regular)
        case .calloutMedium: .system(size: 12, weight: .medium)
        case .calloutSemibold: .system(size: 12, weight: .semibold)
        case .caption: .system(size: 11, weight: .regular)
        case .captionMedium: .system(size: 11, weight: .medium)
        case .captionSemibold: .system(size: 11, weight: .semibold)
        case .micro: .system(size: 10, weight: .semibold)
        case .mono: .system(size: 11.5, weight: .regular, design: .monospaced).monospacedDigit()
        case .monoSM: .system(size: 11, weight: .medium, design: .monospaced).monospacedDigit()
        case .monoEmphasis: .system(size: 12.5, weight: .semibold, design: .monospaced).monospacedDigit()
        case .kpi: .system(size: 22, weight: .semibold).monospacedDigit()
        case .kpiCompact: .system(size: 16, weight: .semibold).monospacedDigit()
        }
    }

    var tracking: CGFloat {
        switch self {
        case .pageTitle: -0.25
        case .kpi: -0.35
        default: 0
        }
    }

    var defaultColor: SwiftUI.Color {
        switch self {
        case .pageTitle, .sectionTitle, .cardTitle, .kpi, .kpiCompact:
            DSTokens.Color.inkPeak
        case .body, .bodyMedium, .callout, .calloutMedium, .calloutSemibold, .mono, .monoEmphasis:
            DSTokens.Color.inkPrimary
        case .caption, .captionMedium, .captionSemibold, .monoSM:
            DSTokens.Color.inkSecondary
        case .micro:
            DSTokens.Color.inkTertiary
        }
    }
}

enum DSTokens {
    // MARK: - Spacing Scale (4pt base grid)
    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let sm: CGFloat = 6
        static let md: CGFloat = 8
        static let lg: CGFloat = 12
        static let xl: CGFloat = 16
        static let xxl: CGFloat = 20
        static let gutter: CGFloat = 24
    }

    // MARK: - Corner Radius Scale (4 strict tiers)
    enum Radius {
        static let xs: CGFloat = 5
        static let sm: CGFloat = 7
        static let md: CGFloat = 9
        static let lg: CGFloat = 12
        static let well: CGFloat = 10
        static let group: CGFloat = 14
    }

    // MARK: - Control & Icon Metrics
    enum Size {
        static let controlXS: CGFloat = 24
        static let controlSM: CGFloat = 28
        static let controlMD: CGFloat = 30
        static let controlLG: CGFloat = 34
        static let iconXS: CGFloat = 10
        static let iconSM: CGFloat = 11.5
        static let iconMD: CGFloat = 13
        static let iconLG: CGFloat = 16
        static let dot: CGFloat = 6
        static let hairline: CGFloat = 0.5
        static let barHeight: CGFloat = 4
        static let denseRowMinHeight: CGFloat = 34
        static let rowMinHeight: CGFloat = 42
        static let tallRowMinHeight: CGFloat = 52
    }

    // MARK: - Color Tokens
    enum Color {
        // Rich obsidian-graphite native macOS surfaces with subtle ~10% frosted depth
        // (eliminates muddy wallpaper bleed while preserving native vibrancy).
        static let surfaceL0 = adaptive(dark: (0.075, 0.078, 0.092), light: (0.960, 0.965, 0.975))
        static let surfaceRail = adaptiveRGBA(dark: (0.052, 0.055, 0.068, 0.84), light: (0.925, 0.932, 0.948, 0.88))
        static let surfaceL2 = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.048), light: (0.0, 0.0, 0.0, 0.038))
        static let surfaceWell = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.078), light: (0.0, 0.0, 0.0, 0.052))
        static let surfaceInput = adaptiveRGBA(dark: (0.035, 0.038, 0.048, 0.78), light: (1.0, 1.0, 1.0, 0.82))
        static let surfacePopover = adaptiveRGBA(dark: (0.075, 0.078, 0.092, 0.90), light: (0.97, 0.975, 0.985, 0.92))

        // Ink hierarchy (crisp 4-step dark luminance scale)
        static let inkPeak = adaptiveGray(dark: 0.975, light: 0.070)
        static let inkPrimary = adaptiveGray(dark: 0.895, light: 0.145)
        static let inkSecondary = adaptiveGray(dark: 0.635, light: 0.380)
        static let inkTertiary = adaptiveGray(dark: 0.465, light: 0.540)
        static let inkDisabled = adaptiveGray(dark: 0.320, light: 0.720)

        // Semantic status colors
        static let positive = adaptive(dark: (0.204, 0.845, 0.615), light: (0.082, 0.502, 0.239))
        static let portAccent = adaptive(dark: (0.290, 0.865, 0.710), light: (0.060, 0.510, 0.380))
        static let caution = adaptive(dark: (0.955, 0.695, 0.265), light: (0.725, 0.340, 0.035))
        static let negative = adaptive(dark: (0.965, 0.415, 0.375), light: (0.785, 0.155, 0.155))
        static let accentBlue = adaptive(dark: (0.410, 0.715, 0.995), light: (0.110, 0.420, 0.820))
        static let accentViolet = adaptive(dark: (0.715, 0.565, 0.990), light: (0.430, 0.260, 0.780))

        // Interactive & chrome
        static let hairline = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.095), light: (0.0, 0.0, 0.0, 0.085))
        static let control = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.090), light: (0.0, 0.0, 0.0, 0.065))
        static let controlHovered = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.145), light: (0.0, 0.0, 0.0, 0.105))
        static let hovered = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.075), light: (0.0, 0.0, 0.0, 0.050))
        static let rowHovered = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.075), light: (0.0, 0.0, 0.0, 0.050))
        static let selected = adaptiveRGBA(dark: (0.410, 0.715, 0.995, 0.16), light: (0.110, 0.420, 0.820, 0.12))
        static let selectedHovered = adaptiveRGBA(dark: (0.410, 0.715, 0.995, 0.22), light: (0.110, 0.420, 0.820, 0.16))
        static let pressed = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.190), light: (0.0, 0.0, 0.0, 0.140))
        static let selectionEdge = SwiftUI.Color.primary.opacity(0.18)
        static let track = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.085), light: (0.0, 0.0, 0.0, 0.080))
        static let barFill = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.360), light: (0.0, 0.0, 0.0, 0.350))

        static func canvas(solid: Bool) -> SwiftUI.Color {
            solid ? surfaceL0 : adaptiveRGBA(dark: (0.075, 0.078, 0.092, 0.89), light: (0.960, 0.965, 0.975, 0.94))
        }

        static func memoryHeat(megabytes: Double) -> SwiftUI.Color {
            if megabytes >= 2048 { return negative }
            if megabytes >= 500 { return caution }
            return inkPrimary
        }

        static func cpuHeat(percent: Double) -> SwiftUI.Color {
            if percent >= 80 { return negative }
            if percent >= 25 { return caution }
            return inkPrimary
        }

        static func adaptive(
            dark: (CGFloat, CGFloat, CGFloat),
            light: (CGFloat, CGFloat, CGFloat)
        ) -> SwiftUI.Color {
            SwiftUI.Color(nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let rgb = isDark ? dark : light
                return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
            })
        }

        static func adaptiveRGBA(
            dark: (CGFloat, CGFloat, CGFloat, CGFloat),
            light: (CGFloat, CGFloat, CGFloat, CGFloat)
        ) -> SwiftUI.Color {
            SwiftUI.Color(nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let rgba = isDark ? dark : light
                return NSColor(srgbRed: rgba.0, green: rgba.1, blue: rgba.2, alpha: rgba.3)
            })
        }

        private static func adaptiveGray(dark: CGFloat, light: CGFloat) -> SwiftUI.Color {
            adaptive(dark: (dark, dark, dark), light: (light, light, light))
        }
    }
}

extension View {
    /// Apply a canonical semantic typography token and optional color override.
    func dsText(_ style: DSTextStyle, color: Color? = nil) -> some View {
        self
            .font(style.font)
            .tracking(style.tracking)
            .foregroundStyle(color ?? style.defaultColor)
    }
}
