import AppKit
import SwiftUI

private typealias WorkspaceState<Value> = SwiftUI.State<Value>

enum WorkspaceStyle {
    // Pure achromatic neutral obsidian/charcoal darkroom & porcelain lightroom (R == G == B).
    static let surfaceL0 = adaptiveGray(dark: 0.067, light: 0.961)        // #111111 / #F5F5F5
    static let surfaceRail = adaptiveGray(dark: 0.047, light: 0.925)      // #0C0C0C / #ECECEC
    static let surfaceL2 = adaptiveGray(dark: 0.098, light: 1.000)        // #191919 / #FFFFFF
    static let surfaceWell = adaptiveGray(dark: 0.071, light: 0.953)      // #121212 / #F3F3F3 (L-1 inside L2)
    static let surfaceInput = adaptiveGray(dark: 0.106, light: 0.918)     // #1B1B1B / #EAEAEA (input on L0)
    static let surfacePopover = adaptiveGray(dark: 0.078, light: 0.965)   // #141414 / #F6F6F6

    static let ink = adaptiveGray(dark: 0.949, light: 0.078)              // #F2F2F2 / #141414 (peak)
    static let inkPrimary = adaptiveGray(dark: 0.847, light: 0.149)       // #D8D8D8 / #262626
    static let mutedInk = adaptiveGray(dark: 0.565, light: 0.380)         // #909090 / #616161
    static let subtleInk = adaptiveGray(dark: 0.400, light: 0.540)        // #666666 / #8A8A8A
    static let disabledInk = adaptiveGray(dark: 0.255, light: 0.720)      // #414141 / #B8B8B8

    // Restrained semantic colors — strictly for real status or metric thresholds.
    static let positive = adaptive(dark: (0.204, 0.827, 0.600), light: (0.082, 0.502, 0.239))
    static let caution = adaptive(dark: (0.898, 0.643, 0.271), light: (0.706, 0.325, 0.035))
    static let negative = adaptive(dark: (0.941, 0.392, 0.345), light: (0.776, 0.157, 0.157))

    // The real backdrop comes from the AppKit window, not a simulated gradient.
    // Reserve opaque paint for Accessibility's transparency/contrast settings.
    static func canvas(solid: Bool) -> Color { solid ? surfaceL0 : surfaceL0.opacity(0.86) }

    static let hairline = Color.primary.opacity(0.06)
    static let group = surfaceL2
    static let control = adaptiveGray(dark: 0.133, light: 0.902)          // #222222 / #E6E6E6
    static let selectionEdge = Color.primary.opacity(0.16)
    static let selected = adaptiveGray(dark: 0.141, light: 0.886)         // #242424 / #E2E2E2
    static let selectedHovered = adaptiveGray(dark: 0.169, light: 0.847)  // #2B2B2B / #D8D8D8
    static let hovered = adaptiveGray(dark: 0.122, light: 0.937)          // #1F1F1F / #EFEFEF
    static let rowHovered = adaptiveGray(dark: 0.129, light: 0.965)       // #212121 / #F6F6F6
    static let controlHovered = adaptiveGray(dark: 0.169, light: 0.863)   // #2B2B2B / #DCDCDC
    static let pressed = adaptiveGray(dark: 0.192, light: 0.824)          // #313131 / #D2D2D2
    static let track = adaptiveGray(dark: 0.071, light: 0.910)            // #121212 / #E8E8E8
    static let barFill = adaptiveGray(dark: 0.340, light: 0.360)          // #575757 / #5C5C5C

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

    private static func adaptiveGray(dark: CGFloat, light: CGFloat) -> Color {
        adaptive(dark: (dark, dark, dark), light: (light, light, light))
    }
}

struct WorkspaceRail: ViewModifier {
    func body(content: Content) -> some View {
        // Distinct tonal rail with zero vertical border line.
        content.background(WorkspaceStyle.surfaceRail)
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
    var size: CGFloat = 30
    var iconSize: CGFloat = 13
    var tint: Color = WorkspaceStyle.mutedInk
    var background: Color = WorkspaceStyle.surfaceWell
    var cornerRadius: CGFloat = 8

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
                Text(verbatim: part)
                    .foregroundStyle(index == 0 ? color : WorkspaceStyle.subtleInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .font(font)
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
                    .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor).opacity(0.65), lineWidth: 1)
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
