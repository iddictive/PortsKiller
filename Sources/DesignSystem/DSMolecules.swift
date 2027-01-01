import SwiftUI

// MARK: - Design System Molecules & Organisms (Layer 3)
// Composed from DSTokens + DSIntrinsicLayout + DSAtoms.

/// Canonical surface container replacing scattered `.background(surfaceL2, in: RoundedRectangle(...))`.
struct DSSurfaceCard<Content: View>: View {
    enum Surface {
        case card
        case well

        var background: Color {
            switch self {
            case .card: DSTokens.Color.surfaceL2
            case .well: DSTokens.Color.surfaceWell
            }
        }

        var radius: CGFloat {
            switch self {
            case .card: DSTokens.Radius.group
            case .well: DSTokens.Radius.well
            }
        }
    }

    var surface: Surface = .card
    var padding: CGFloat = DSTokens.Space.lg
    var spacing: CGFloat = DSTokens.Space.md + 2
    let content: Content

    init(surface: Surface = .card, padding: CGFloat = DSTokens.Space.lg,
         spacing: CGFloat = DSTokens.Space.md + 2, @ViewBuilder content: () -> Content) {
        self.surface = surface; self.padding = padding; self.spacing = spacing; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            content
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            surface.background,
            in: RoundedRectangle(cornerRadius: surface.radius, style: .continuous)
        )
    }
}

/// Canonical section or card header with optional count badge, subtitle, and trailing slot.
struct DSSectionHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var count: Int? = nil
    var style: DSTextStyle = .cardTitle
    @ViewBuilder var trailing: () -> Trailing

    init(
        _ title: String,
        subtitle: String? = nil,
        count: Int? = nil,
        style: DSTextStyle = .cardTitle,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.count = count
        self.style = style
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .center, spacing: DSTokens.Space.md) {
            Text(title)
                .dsText(style, color: DSTokens.Color.inkPrimary)
                .accessibilityAddTraits(.isHeader)
            if let count {
                DSBadge(text: "\(count)", tone: .neutral, monospaced: true)
            }
            if let subtitle {
                Text(verbatim: subtitle)
                    .dsText(.caption, color: DSTokens.Color.inkTertiary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            Spacer(minLength: DSTokens.Space.xs)
            trailing()
        }
    }
}

/// Canonical status, error, warning, or informational banner.
struct DSBanner: View {
    let message: String
    var tone: DSTone = .caution
    var symbol: String? = nil
    var isLoading: Bool = false
    var identifier: String? = nil

    private var defaultSymbol: String {
        switch tone {
        case .negative: "exclamationmark.triangle"
        case .caution: "exclamationmark.circle"
        case .positive: "checkmark.circle"
        case .neutral, .accent, .port: "info.circle"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: DSTokens.Space.md) {
            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: symbol ?? defaultSymbol)
                    .font(.system(size: DSTokens.Size.iconMD, weight: .semibold))
                    .foregroundStyle(tone.foreground)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
            }
            Text(verbatim: message)
                .dsText(.body, color: tone == .negative ? DSTokens.Color.negative : DSTokens.Color.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DSTokens.Space.lg)
        .padding(.vertical, DSTokens.Space.md + 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            tone.fill,
            in: RoundedRectangle(cornerRadius: DSTokens.Radius.well, style: .continuous)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier ?? "")
    }
}

/// Canonical empty or loading state surface (inline strip or centered canvas stage).
struct DSEmptyState<Actions: View>: View {
    enum LayoutStyle {
        case inline
        case centered
    }

    let title: String
    var detail: String? = nil
    var symbol: String? = nil
    var layout: LayoutStyle = .inline
    @ViewBuilder var actions: () -> Actions

    init(
        _ title: String,
        detail: String? = nil,
        symbol: String? = nil,
        layout: LayoutStyle = .inline,
        @ViewBuilder actions: @escaping () -> Actions = { EmptyView() }
    ) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.layout = layout
        self.actions = actions
    }

    var body: some View {
        switch layout {
        case .inline:
            HStack(alignment: .center, spacing: DSTokens.Space.lg) {
                if let symbol {
                    WorkspaceIconSlot(symbol: symbol, size: 34, iconSize: 15, cornerRadius: DSTokens.Radius.md)
                }
                VStack(alignment: .leading, spacing: DSTokens.Space.xs - 1) {
                    Text(verbatim: title)
                        .dsText(.cardTitle, color: DSTokens.Color.inkPeak)
                    if let detail {
                        Text(verbatim: detail)
                            .dsText(.callout, color: DSTokens.Color.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                actions()
            }
            .padding(DSTokens.Space.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                DSTokens.Color.surfaceL2,
                in: RoundedRectangle(cornerRadius: DSTokens.Radius.group, style: .continuous)
            )
            .accessibilityElement(children: .combine)

        case .centered:
            VStack(spacing: DSTokens.Space.md + 2) {
                if let symbol {
                    WorkspaceIconSlot(symbol: symbol, size: 40, iconSize: 17, cornerRadius: DSTokens.Radius.well)
                }
                Text(verbatim: title)
                    .dsText(.sectionTitle, color: DSTokens.Color.inkPeak)
                if let detail {
                    Text(verbatim: detail)
                        .dsText(.body, color: DSTokens.Color.inkSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                actions()
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, DSTokens.Space.gutter + DSTokens.Space.lg)
            .padding(.horizontal, DSTokens.Space.xxl)
            .background(
                DSTokens.Color.surfaceL2,
                in: RoundedRectangle(cornerRadius: DSTokens.Radius.group, style: .continuous)
            )
        }
    }
}

/// Canonical KPI metric tile with intrinsic vertical flow and tabular digits.
struct DSMetricTile: View {
    let label: String
    let value: String
    var detail: String? = nil
    var tone: Color = DSTokens.Color.inkPeak
    var compact: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: DSTokens.Space.xs) {
            Text(label)
                .dsText(.captionMedium, color: DSTokens.Color.inkSecondary)
                .lineLimit(1)
            Text(verbatim: value)
                .dsText(compact ? .kpiCompact : .kpi, color: tone)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if let detail {
                Text(verbatim: detail)
                    .dsText(.caption, color: DSTokens.Color.inkTertiary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.top, 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, DSTokens.Space.xs)
        .accessibilityElement(children: .combine)
    }
}

/// Compact key-value telemetry stat pill (replaces ad-hoc summary strip badges).
struct DSStatPill: View {
    let label: String
    let value: String
    var tint: Color = DSTokens.Color.inkPrimary

    var body: some View {
        HStack(spacing: DSTokens.Space.xs + 1) {
            Text(label)
                .dsText(.captionMedium, color: DSTokens.Color.inkSecondary)
            Text(verbatim: value)
                .dsText(.monoSM, color: tint)
        }
        .padding(.horizontal, DSTokens.Space.md + 1)
        .padding(.vertical, DSTokens.Space.xs + 1)
        .background(
            DSTokens.Color.surfaceL2,
            in: RoundedRectangle(cornerRadius: DSTokens.Radius.sm + 1, style: .continuous)
        )
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// Canonical horizontal key-value metadata row.
struct DSKeyValueRow: View {
    let label: String
    let value: String
    var symbol: String? = nil
    var valueTone: Color = DSTokens.Color.inkSecondary
    var monospaced: Bool = false

    var body: some View {
        HStack(spacing: DSTokens.Space.md) {
            if let symbol {
                WorkspaceIconSlot(symbol: symbol, size: 24, iconSize: 12.5, tint: DSTokens.Color.inkSecondary)
            }
            Text(label)
                .dsText(.calloutMedium, color: DSTokens.Color.inkPrimary)
                .lineLimit(1)
            Spacer(minLength: DSTokens.Space.sm)
            Text(verbatim: value)
                .font(monospaced ? DSTextStyle.mono.font : DSTextStyle.captionMedium.font.monospacedDigit())
                .foregroundStyle(valueTone)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.vertical, DSTokens.Space.xs)
        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
    }
}

/// Canonical form field group (label + input + optional helper hint).
struct DSFieldGroup<Content: View>: View {
    let title: String
    var hint: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: DSTokens.Space.sm) {
            Text(title)
                .dsText(.captionMedium, color: DSTokens.Color.inkSecondary)
            content()
            if let hint {
                Text(verbatim: hint)
                    .dsText(.caption, color: DSTokens.Color.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
