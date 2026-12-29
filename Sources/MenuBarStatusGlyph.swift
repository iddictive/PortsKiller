import AppKit
import SwiftUI

/// Minimal monochrome template status-bar glyph: a clean rounded terminal prompt (`>_`)
/// with balanced transparent inset and zero hanging dots or decorative clutter.
@MainActor
enum MenuBarStatusGlyph {
    static let image: NSImage = makeTemplateGlyph(size: NSSize(width: 17, height: 17))

    static func makeTemplateGlyph(size: NSSize) -> NSImage {
        let img = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setStroke()

            // Optically balanced rounded squircle leaving >= 2px transparent inset on every edge at @2x.
            let frame = NSRect(x: 2.0, y: 2.75, width: 13.0, height: 11.5)
            let box = NSBezierPath(roundedRect: frame, xRadius: 3.0, yRadius: 3.0)
            box.lineWidth = 1.4
            box.stroke()

            // Clean `>` prompt chevron
            let chevron = NSBezierPath()
            chevron.move(to: NSPoint(x: 5.0, y: 10.4))
            chevron.line(to: NSPoint(x: 7.75, y: 8.5))
            chevron.line(to: NSPoint(x: 5.0, y: 6.6))
            chevron.lineWidth = 1.45
            chevron.lineCapStyle = .round
            chevron.lineJoinStyle = .round
            chevron.stroke()

            // Crisp horizontal underscore bar
            let dash = NSBezierPath()
            dash.move(to: NSPoint(x: 8.9, y: 6.6))
            dash.line(to: NSPoint(x: 11.75, y: 6.6))
            dash.lineWidth = 1.4
            dash.lineCapStyle = .round
            dash.stroke()

            return true
        }
        img.isTemplate = true
        return img
    }
}
