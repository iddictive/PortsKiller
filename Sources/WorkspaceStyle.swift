import AppKit
import SwiftUI

private typealias WorkspaceState<Value> = SwiftUI.State<Value>

enum WorkspaceStyle {
    // True translucent native macOS vibrancy surfaces (zero muddy opaque grey slabs or nested boxes-in-boxes).
    // Reserve opaque fallbacks strictly for Accessibility Reduce Transparency / Increased Contrast.
    static let surfaceL0 = adaptiveGray(dark: 0.067, light: 0.961)
    static let surfaceRail = adaptiveRGBA(dark: (0.0, 0.0, 0.0, 0.26), light: (0.0, 0.0, 0.0, 0.045))
    static let surfaceL2 = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.045), light: (0.0, 0.0, 0.0, 0.035))
    static let surfaceWell = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.055), light: (0.0, 0.0, 0.0, 0.045))
    static let surfaceInput = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.065), light: (0.0, 0.0, 0.0, 0.055))
    static let surfacePopover = adaptiveRGBA(dark: (0.055, 0.055, 0.062, 0.42), light: (0.98, 0.98, 0.99, 0.56))

    static let ink = adaptiveGray(dark: 0.960, light: 0.078)              // peak
    static let inkPrimary = adaptiveGray(dark: 0.865, light: 0.149)       // primary
    static let mutedInk = adaptiveGray(dark: 0.595, light: 0.380)         // secondary
    static let subtleInk = adaptiveGray(dark: 0.435, light: 0.540)        // tertiary
    static let disabledInk = adaptiveGray(dark: 0.295, light: 0.720)      // disabled

    // Restrained semantic colors — strictly for real status, heat thresholds, and live ports.
    static let positive = adaptive(dark: (0.204, 0.827, 0.600), light: (0.082, 0.502, 0.239))
    static let portAccent = adaptive(dark: (0.290, 0.865, 0.710), light: (0.060, 0.510, 0.380))
    static let caution = adaptive(dark: (0.935, 0.675, 0.275), light: (0.725, 0.340, 0.035))
    static let negative = adaptive(dark: (0.955, 0.405, 0.355), light: (0.785, 0.155, 0.155))
    static let accentBlue = adaptive(dark: (0.390, 0.695, 0.985), light: (0.110, 0.420, 0.820))
    static let accentViolet = adaptive(dark: (0.695, 0.545, 0.980), light: (0.430, 0.260, 0.780))

    // Let native NSVisualEffectView (.hudWindow) vibrancy shine through smoked obsidian glass.
    static func canvas(solid: Bool) -> Color {
        solid ? surfaceL0 : adaptiveRGBA(dark: (0.035, 0.035, 0.042, 0.54), light: (0.97, 0.97, 0.98, 0.70))
    }

    static func memoryHeatColor(megabytes: Double) -> Color {
        if megabytes >= 2048 { return negative }
        if megabytes >= 500 { return caution }
        return inkPrimary
    }

    static func cpuHeatColor(percent: Double) -> Color {
        if percent >= 80 { return negative }
        if percent >= 25 { return caution }
        return inkPrimary
    }

    static let hairline = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.065), light: (0.0, 0.0, 0.0, 0.070))
    static let group = surfaceL2
    static let control = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.075), light: (0.0, 0.0, 0.0, 0.060))
    static let selectionEdge = Color.primary.opacity(0.16)
    static let selected = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.120), light: (0.0, 0.0, 0.0, 0.095))
    static let selectedHovered = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.160), light: (0.0, 0.0, 0.0, 0.125))
    static let hovered = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.065), light: (0.0, 0.0, 0.0, 0.045))
    static let rowHovered = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.065), light: (0.0, 0.0, 0.0, 0.045))
    static let controlHovered = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.125), light: (0.0, 0.0, 0.0, 0.095))
    static let pressed = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.175), light: (0.0, 0.0, 0.0, 0.140))
    static let track = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.075), light: (0.0, 0.0, 0.0, 0.080))
    static let barFill = adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.340), light: (0.0, 0.0, 0.0, 0.350))

    static let gutter: CGFloat = 24
    static let controlRadius: CGFloat = 9
    static let wellRadius: CGFloat = 10
    static let groupRadius: CGFloat = 14

    static func cleanSegments(_ raw: String) -> [String] {
        raw.components(separatedBy: "·")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func adaptive(
        dark: (CGFloat, CGFloat, CGFloat),
        light: (CGFloat, CGFloat, CGFloat)
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let rgb = isDark ? dark : light
            return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
        })
    }

    static func adaptiveRGBA(
        dark: (CGFloat, CGFloat, CGFloat, CGFloat),
        light: (CGFloat, CGFloat, CGFloat, CGFloat)
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let rgba = isDark ? dark : light
            return NSColor(srgbRed: rgba.0, green: rgba.1, blue: rgba.2, alpha: rgba.3)
        })
    }

    private static func adaptiveGray(dark: CGFloat, light: CGFloat) -> Color {
        adaptive(dark: (dark, dark, dark), light: (light, light, light))
    }
}

struct WorkspaceRail: ViewModifier {
    func body(content: Content) -> some View {
        // Translucent sidebar rail with ultra-subtle hairline edge separating from main glass canvas.
        content
            .background(WorkspaceStyle.surfaceRail)
            .overlay(alignment: .trailing) {
                Rectangle()
                    .fill(WorkspaceStyle.hairline)
                    .frame(width: 0.5)
                    .allowsHitTesting(false)
            }
    }
}

struct WorkspaceSeparator: View {
    var body: some View {
        Rectangle()
            .fill(WorkspaceStyle.hairline)
            .frame(height: 0.5)
            .accessibilityHidden(true)
    }
}

struct WorkspaceIconSlot: View {
    let symbol: String
    var size: CGFloat = 26
    var iconSize: CGFloat = 14
    var tint: Color = WorkspaceStyle.mutedInk
    var background: Color = .clear
    var cornerRadius: CGFloat = 7

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: iconSize, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(background, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct WorkspaceInlineMeta: View {
    let parts: [String]
    var spacing: CGFloat = 10
    var font: Font = .system(size: 12)
    var color: Color = WorkspaceStyle.mutedInk

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                let isPort = part.hasPrefix(":") && part.dropFirst().allSatisfy(\.isNumber)
                Text(verbatim: part)
                    .font(isPort ? .system(size: 11.5, weight: .medium, design: .monospaced).monospacedDigit() : font)
                    .foregroundStyle(isPort ? WorkspaceStyle.portAccent : (index == 0 ? color : WorkspaceStyle.subtleInk))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .font(font)
    }
}

struct WorkspaceSortHeaderButton: View {
    let title: String
    let active: Bool
    let ascending: Bool
    var alignment: Alignment = .trailing
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if alignment == .trailing { Spacer(minLength: 0) }
                Text(title)
                if active {
                    Image(systemName: ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                }
                if alignment == .leading { Spacer(minLength: 0) }
            }
            .foregroundStyle(active ? WorkspaceStyle.inkPrimary : WorkspaceStyle.subtleInk)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityValue(active ? (ascending ? "Ascending" : "Descending") : "Not sorted")
        .help("Sort by \(title)")
    }
}

struct WorkspaceSegmentedControl<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var horizontalPadding: CGFloat = 12
    var height: CGFloat = 28
    var trackColor: Color = WorkspaceStyle.surfaceRail
    var activeColor: Color = WorkspaceStyle.selected
    var expand: Bool = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let active = selection == option
                Button {
                    selection = option
                } label: {
                    Text(title(option))
                        .font(.system(size: 12, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? WorkspaceStyle.ink : WorkspaceStyle.mutedInk)
                        .lineLimit(1)
                        .padding(.horizontal, horizontalPadding)
                        .frame(maxWidth: expand ? .infinity : nil)
                        .frame(height: height)
                        .background(
                            active ? activeColor : Color.clear,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(3)
        .background(trackColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct WorkspaceButton: ButtonStyle {
    var selected = false
    var restingFill = false
    var destructive = false
    var cornerRadius: CGFloat = WorkspaceStyle.controlRadius

    func makeBody(configuration: Configuration) -> some View {
        Content(
            label: configuration.label,
            selected: selected,
            pressed: configuration.isPressed,
            restingFill: restingFill,
            destructive: destructive,
            cornerRadius: cornerRadius
        )
    }

    private struct Content<Label: View>: View {
        let label: Label
        let selected: Bool
        let pressed: Bool
        let restingFill: Bool
        let destructive: Bool
        let cornerRadius: CGFloat
        @Environment(\.isEnabled) private var enabled
        @Environment(\.colorSchemeContrast) private var contrast
        @WorkspaceState private var hovered = false

        var body: some View {
            label
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .background(fill, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay {
                    if selected && contrast == .increased {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(WorkspaceStyle.mutedInk, lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
                .onHover { hovered = $0 }
        }

        private var fill: Color {
            guard enabled else { return .clear }
            if destructive && (hovered || pressed) {
                return WorkspaceStyle.negative.opacity(pressed ? 0.24 : 0.16)
            }
            if pressed { return WorkspaceStyle.pressed }
            if selected { return hovered ? WorkspaceStyle.selectedHovered : WorkspaceStyle.selected }
            if restingFill { return hovered ? WorkspaceStyle.controlHovered : WorkspaceStyle.control }
            if hovered { return WorkspaceStyle.hovered }
            return .clear
        }
    }
}

/// High-contrast primary action button for modals and setup flows (replaces raw AppKit blue buttons).
struct WorkspacePrimaryButton: ButtonStyle {
    var cornerRadius: CGFloat = WorkspaceStyle.controlRadius

    private static let primaryInk = WorkspaceStyle.adaptive(dark: (0.06, 0.06, 0.07), light: (0.98, 0.98, 0.99))
    private static let primaryFill = WorkspaceStyle.adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.88), light: (0.10, 0.10, 0.12, 0.92))
    private static let primaryHover = WorkspaceStyle.adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.96), light: (0.10, 0.10, 0.12, 0.98))
    private static let primaryPressed = WorkspaceStyle.adaptiveRGBA(dark: (1.0, 1.0, 1.0, 0.76), light: (0.10, 0.10, 0.12, 0.80))

    func makeBody(configuration: Configuration) -> some View {
        PrimaryContent(label: configuration.label, pressed: configuration.isPressed, cornerRadius: cornerRadius)
    }

    private struct PrimaryContent<Label: View>: View {
        let label: Label
        let pressed: Bool
        let cornerRadius: CGFloat
        @Environment(\.isEnabled) private var enabled
        @WorkspaceState private var hovered = false

        var body: some View {
            label
                .foregroundStyle(enabled ? WorkspacePrimaryButton.primaryInk : WorkspaceStyle.subtleInk)
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .background(fill, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .onHover { hovered = $0 }
        }

        private var fill: Color {
            guard enabled else { return WorkspaceStyle.control }
            if pressed { return WorkspacePrimaryButton.primaryPressed }
            if hovered { return WorkspacePrimaryButton.primaryHover }
            return WorkspacePrimaryButton.primaryFill
        }
    }
}

/// Recessed translucent text input matching PortsKiller's glass surface system (zero raw AppKit roundedBorder chrome).
struct WorkspaceTextField: View {
    let placeholder: String
    @Binding var text: String
    var symbol: String? = nil
    var monospaced: Bool = false
    var height: CGFloat = 32
    var identifier: String? = nil
    @FocusState private var focused: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 7) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(focused ? WorkspaceStyle.inkPrimary : WorkspaceStyle.subtleInk)
                    .frame(width: 14)
                    .accessibilityHidden(true)
            }
            TextField(placeholder, text: $text, prompt: Text(""))
                .textFieldStyle(.plain)
                .font(monospaced ? .system(size: 12, design: .monospaced) : .system(size: 12.5))
                .foregroundStyle(WorkspaceStyle.ink)
                .focused($focused)
                .overlay(alignment: .leading) {
                    if text.isEmpty {
                        Text(verbatim: placeholder)
                            .font(monospaced ? .system(size: 12, design: .monospaced) : .system(size: 12.5))
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                            .lineLimit(1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityIdentifier(identifier ?? "")
        }
        .padding(.horizontal, 10)
        .frame(height: height)
        .background(
            WorkspaceStyle.surfaceInput,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous)
        )
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous)
                    .strokeBorder(
                        contrast == .increased ? Color(nsColor: .keyboardFocusIndicatorColor) : Color.primary.opacity(0.22),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Recessed translucent secure API key field matching PortsKiller's glass surface system.
struct WorkspaceSecureField: View {
    let placeholder: String
    @Binding var text: String
    var symbol: String? = "key"
    var height: CGFloat = 32
    @FocusState private var focused: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 7) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(focused ? WorkspaceStyle.inkPrimary : WorkspaceStyle.subtleInk)
                    .frame(width: 14)
                    .accessibilityHidden(true)
            }
            SecureField(placeholder, text: $text, prompt: Text(""))
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(WorkspaceStyle.ink)
                .focused($focused)
                .overlay(alignment: .leading) {
                    if text.isEmpty {
                        Text(verbatim: placeholder)
                            .font(.system(size: 12))
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                            .lineLimit(1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        }
        .padding(.horizontal, 10)
        .frame(height: height)
        .background(
            WorkspaceStyle.surfaceInput,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous)
        )
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous)
                    .strokeBorder(
                        contrast == .increased ? Color(nsColor: .keyboardFocusIndicatorColor) : Color.primary.opacity(0.22),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
        }
    }
}

/// One stable search control on both the workspace canvas and the quick popover.
struct WorkspaceFilterField: View {
    @Binding var query: String
    let focus: FocusState<Bool>.Binding
    let prompt: String
    let label: String
    let identifier: String
    let height: CGFloat
    var clearsOnEscape = false
    var fillColor: Color = WorkspaceStyle.surfaceInput
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(focus.wrappedValue ? WorkspaceStyle.inkPrimary : WorkspaceStyle.subtleInk)
                .frame(width: 14)
                .accessibilityHidden(true)
            if clearsOnEscape {
                input.onExitCommand {
                    if query.isEmpty { focus.wrappedValue = false } else { query = "" }
                }
            } else {
                input
            }
            if !query.isEmpty {
                Button {
                    query = ""
                    focus.wrappedValue = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .frame(width: 18, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Clear filter")
            }
        }
        .font(.system(size: 12.5))
        .foregroundStyle(WorkspaceStyle.ink)
        .padding(.horizontal, 10)
        .frame(height: height)
        .background(fillColor, in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous))
        .overlay {
            if focus.wrappedValue {
                RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius, style: .continuous)
                    .strokeBorder(
                        contrast == .increased
                            ? Color(nsColor: .keyboardFocusIndicatorColor)
                            : Color.primary.opacity(0.20),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
        }
        .background(SearchClickAway(editing: focus.wrappedValue))
    }

    private var input: some View {
        TextField(label, text: $query, prompt: Text(""))
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundStyle(WorkspaceStyle.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                if query.isEmpty {
                    Text(verbatim: prompt)
                        .font(.system(size: 12.5))
                        .foregroundStyle(contrast == .increased ? WorkspaceStyle.inkPrimary : WorkspaceStyle.mutedInk)
                        .lineLimit(1)
                        .padding(.leading, 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .focused(focus)
            .accessibilityLabel(label)
            .accessibilityHint(Text(verbatim: prompt))
            .accessibilityIdentifier(identifier)
    }
}

// Observe, never intercept: outside clicks end editing before the same event
// goes to its original button, row, scroll area, or native window drag region.
private struct SearchClickAway: NSViewRepresentable {
    let editing: Bool
    func makeNSView(context: Context) -> Observer { Observer() }
    func updateNSView(_ view: Observer, context: Context) { view.editing = editing }
    static func dismantleNSView(_ view: Observer, coordinator: ()) { view.editing = false }

    final class Observer: NSView {
        var editing = false { didSet { syncMonitor() } }
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncMonitor()
        }
        private func syncMonitor() {
            guard editing, window != nil else {
                if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
                return
            }
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      !self.bounds.contains(self.convert(event.locationInWindow, from: nil)),
                      let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { return event }
                window.makeFirstResponder(nil)
                return event
            }
        }
    }
}

extension View {
    @ViewBuilder func workspaceScrollEdges() -> some View {
        // This scroll view is already bounded by the fixed header and footer.
        // Don't also fade the first and last rows under a native toolbar mask.
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            self.scrollEdgeEffectHidden(true, for: .vertical)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
