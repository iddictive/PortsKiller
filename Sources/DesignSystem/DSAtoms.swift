import SwiftUI

private typealias DSState<Value> = SwiftUI.State<Value>

// MARK: - Design System Atoms (Layer 2)
// Smallest indivisible UI building blocks bound strictly to DSTokens.

/// Canonical 6pt status indicator dot.
struct DSStatusDot: View {
    let color: Color
    var size: CGFloat = DSTokens.Size.dot

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Canonical pill badge for status labels, counts, and semantic tags.
struct DSBadge: View {
    let text: String
    var tone: DSTone = .neutral
    var customTint: Color? = nil
    var symbol: String? = nil
    var showDot: Bool = false
    var monospaced: Bool = false

    private var fg: Color { customTint ?? tone.foreground }
    private var bg: Color {
        if let customTint { return customTint.opacity(0.14) }
        return tone.fill
    }

    var body: some View {
        HStack(spacing: DSTokens.Space.xs) {
            if showDot {
                DSStatusDot(color: fg)
            } else if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: DSTokens.Size.iconXS, weight: .semibold))
                    .foregroundStyle(fg)
                    .accessibilityHidden(true)
            }
            Text(verbatim: text)
                .font(monospaced ? DSTextStyle.monoSM.font : DSTextStyle.micro.font)
                .foregroundStyle(fg)
                .lineLimit(1)
        }
        .padding(.horizontal, showDot ? DSTokens.Space.md : DSTokens.Space.sm)
        .padding(.vertical, showDot ? 3 : DSTokens.Space.xxs)
        .background(bg, in: Capsule())
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// Canonical icon-only button with strict sizing and hover/destructive states.
struct DSIconButton: View {
    let title: String
    let symbol: String
    var size: CGFloat = DSTokens.Size.controlSM
    var iconSize: CGFloat = DSTokens.Size.iconMD
    var restingFill: Bool = true
    var selected: Bool = false
    var destructive: Bool = false
    var tint: Color? = nil
    var cornerRadius: CGFloat = DSTokens.Radius.sm
    var disabled: Bool = false
    var identifier: String? = nil
    var helpText: String? = nil
    let action: () -> Void

    @DSState private var hovered = false

    private var resolvedTint: Color {
        if disabled { return DSTokens.Color.inkDisabled }
        if destructive && hovered { return DSTokens.Color.negative }
        if let tint { return tint }
        if selected || hovered { return DSTokens.Color.inkPeak }
        return DSTokens.Color.inkSecondary
    }

    var body: some View {
        Button(role: destructive ? .destructive : nil, action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(resolvedTint)
                .frame(width: size, height: size)
                .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceButton(selected: selected, restingFill: restingFill, destructive: destructive, cornerRadius: cornerRadius))
        .onHover { hovered = $0 }
        .disabled(disabled)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier ?? "")
        .help(helpText ?? title)
    }
}

/// Canonical labeled action button replacing scattered local button helpers.
struct DSActionButton: View {
    enum Variant {
        case primary
        case secondary
        case ghost
        case destructive
    }

    enum Size {
        case compact
        case regular

        var height: CGFloat {
            switch self {
            case .compact: DSTokens.Size.controlSM
            case .regular: DSTokens.Size.controlMD
            }
        }

        var horizontalPadding: CGFloat {
            switch self {
            case .compact: DSTokens.Space.md + 2
            case .regular: DSTokens.Space.lg
            }
        }

        var cornerRadius: CGFloat {
            switch self {
            case .compact: DSTokens.Radius.sm
            case .regular: DSTokens.Radius.md
            }
        }
    }

    let title: String
    var symbol: String? = nil
    var variant: Variant = .secondary
    var size: Size = .compact
    var selected: Bool = false
    var disabled: Bool = false
    var identifier: String? = nil
    var helpText: String? = nil
    let action: () -> Void

    @ViewBuilder
    var body: some View {
        switch variant {
        case .primary:
            Button(action: action) {
                labelContent(weight: .semibold, foreground: nil)
            }
            .buttonStyle(WorkspacePrimaryButton(cornerRadius: size.cornerRadius))
            .disabled(disabled)
            .accessibilityIdentifier(identifier ?? "")
            .help(helpText ?? title)
        case .secondary:
            Button(action: action) {
                labelContent(weight: .medium, foreground: disabled ? DSTokens.Color.inkDisabled : DSTokens.Color.inkPrimary)
            }
            .buttonStyle(WorkspaceButton(selected: selected, restingFill: true, cornerRadius: size.cornerRadius))
            .disabled(disabled)
            .accessibilityIdentifier(identifier ?? "")
            .help(helpText ?? title)
        case .ghost:
            Button(action: action) {
                labelContent(weight: .medium, foreground: disabled ? DSTokens.Color.inkDisabled : DSTokens.Color.inkSecondary)
            }
            .buttonStyle(WorkspaceButton(selected: selected, restingFill: false, cornerRadius: size.cornerRadius))
            .disabled(disabled)
            .accessibilityIdentifier(identifier ?? "")
            .help(helpText ?? title)
        case .destructive:
            Button(role: .destructive, action: action) {
                labelContent(weight: .medium, foreground: disabled ? DSTokens.Color.inkDisabled : DSTokens.Color.negative)
            }
            .buttonStyle(WorkspaceButton(selected: selected, restingFill: true, destructive: true, cornerRadius: size.cornerRadius))
            .disabled(disabled)
            .accessibilityIdentifier(identifier ?? "")
            .help(helpText ?? title)
        }
    }

    private func labelContent(weight: Font.Weight, foreground: Color?) -> some View {
        HStack(spacing: DSTokens.Space.xs + 1) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: DSTokens.Size.iconSM, weight: weight))
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.system(size: 12, weight: weight))
                .lineLimit(1)
        }
        .foregroundStyle(foreground ?? DSTokens.Color.inkPeak)
        .padding(.horizontal, size.horizontalPadding)
        .frame(height: size.height)
        .contentShape(Rectangle())
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// Canonical toggleable filter chip for category and project filtering.
struct DSFilterChip: View {
    let title: String
    let active: Bool
    var dotColor: Color? = nil
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: DSTokens.Space.xs + 1) {
                if let dotColor {
                    DSStatusDot(color: dotColor)
                }
                Text(title)
                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? DSTokens.Color.inkPeak : DSTokens.Color.inkSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, DSTokens.Space.md + 2)
            .frame(height: DSTokens.Size.controlXS)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceButton(selected: active, restingFill: !active, cornerRadius: DSTokens.Radius.sm))
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
