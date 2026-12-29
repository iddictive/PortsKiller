import AppKit
import SwiftUI

/// Native monochrome template status-bar glyph echoing PortsKiller's connected-port mark.
/// Sized on an 18x18 pt box with transparent optical inset so macOS tints it cleanly
/// across light, dark, and selected menu bar states.
@MainActor
enum MenuBarStatusGlyph {
    static let image: NSImage = makeTemplateGlyph(size: NSSize(width: 17, height: 17))

    static func makeTemplateGlyph(size: NSSize) -> NSImage {
        let img = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            // Crisp rounded terminal container leaving >= 2px optical inset on every edge at @2x.
            let frame = NSRect(x: 2.0, y: 3.25, width: 9.5, height: 10.0)
            let boxPath = NSBezierPath(roundedRect: frame, xRadius: 2.2, yRadius: 2.2)
            boxPath.lineWidth = 1.3
            boxPath.stroke()

            // Minimal `>` chevron inside the terminal frame.
            let chevron = NSBezierPath()
            chevron.move(to: NSPoint(x: 4.5, y: 9.8))
            chevron.line(to: NSPoint(x: 6.75, y: 8.25))
            chevron.line(to: NSPoint(x: 4.5, y: 6.7))
            chevron.lineWidth = 1.3
            chevron.lineCapStyle = .round
            chevron.lineJoinStyle = .round
            chevron.stroke()

            // Subtle baseline dash inside the terminal frame.
            let dash = NSBezierPath()
            dash.move(to: NSPoint(x: 7.45, y: 6.65))
            dash.line(to: NSPoint(x: 9.1, y: 6.65))
            dash.lineWidth = 1.2
            dash.lineCapStyle = .round
            dash.stroke()

            // Crisp branch connector linking the terminal to a live port node.
            let connector = NSBezierPath()
            connector.move(to: NSPoint(x: 11.6, y: 8.25))
            connector.line(to: NSPoint(x: 12.95, y: 8.25))
            connector.lineWidth = 1.2
            connector.lineCapStyle = .round
            connector.stroke()

            let portNode = NSBezierPath(ovalIn: NSRect(x: 12.6, y: 6.9, width: 2.7, height: 2.7))
            portNode.fill()

            return true
        }
        img.isTemplate = true
        return img
    }
}

/// Compact vertical pressure bar rendered inside the menu bar instead of cryptic dots.
struct MenuBarLoadBar: View {
    let level: Double
    let tint: Color

    var body: some View {
        let clamped = min(max(level, 0.08), 1.0)
        ZStack(alignment: .bottom) {
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(0.22))
                .frame(width: 3, height: 12)
            Capsule(style: .continuous)
                .fill(tint)
                .frame(width: 3, height: max(2.2, 12 * clamped))
        }
        .accessibilityHidden(true)
    }
}
