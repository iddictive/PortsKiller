import SwiftUI

// MARK: - Intrinsic Layout Engine (Layer 1)
// Content-driven SwiftUI Layout primitives (macOS 13+).
// Eliminates arbitrary fixed frames, GeometryReader bar hacks, and duplicated ViewThatFits subtrees.

/// Pure-math intrinsic layout helpers so layout invariants can be unit-tested directly.
enum DSIntrinsicMath {
    /// Computes how many equal-width columns fit in `availableWidth` without falling below `minItemWidth`.
    static func autoFitColumns(
        availableWidth: CGFloat,
        minItemWidth: CGFloat,
        spacing: CGFloat,
        itemCount: Int,
        maxColumns: Int? = nil
    ) -> Int {
        guard itemCount > 0 else { return 1 }
        guard availableWidth.isFinite, availableWidth > 0, minItemWidth > 0 else { return 1 }
        let stride = minItemWidth + max(0, spacing)
        let raw = Int(floor((availableWidth + max(0, spacing)) / stride))
        var clamped = max(1, min(raw, itemCount))
        if let maxColumns { clamped = min(clamped, max(1, maxColumns)) }
        return clamped
    }

    /// Computes whether a two-pane intrinsic split fits side-by-side or should stack vertically.
    static func splitFitsHorizontally(
        availableWidth: CGFloat,
        primaryMinWidth: CGFloat,
        secondaryMinWidth: CGFloat,
        spacing: CGFloat
    ) -> Bool {
        guard availableWidth.isFinite else { return true }
        return availableWidth >= primaryMinWidth + secondaryMinWidth + max(0, spacing)
    }

    /// Clamps a bar ratio into [0, 1], returning 0 for non-finite or non-positive values.
    static func clampedRatio(_ value: Double) -> Double {
        guard value.isFinite, value > 0 else { return 0 }
        return min(1, value)
    }
}

/// Intrinsic wrapping flow layout for chips, action strips, and filter pills.
/// Measures each child at its natural intrinsic width and wraps cleanly when the container narrows.
struct DSFlowLayout: Layout {
    var horizontalSpacing: CGFloat = DSTokens.Space.sm
    var verticalSpacing: CGFloat = DSTokens.Space.sm
    var rowAlignment: VerticalAlignment = .center

    struct Row {
        var indices: [Int] = []
        var sizes: [CGSize] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let totalHeight = rows.reduce(CGFloat(0)) { $0 + $1.height }
            + CGFloat(max(0, rows.count - 1)) * verticalSpacing
        let resolvedWidth = proposal.width.map { min($0, max(width, 0)) } ?? width
        return CGSize(width: max(width, resolvedWidth), height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for (offset, index) in row.indices.enumerated() {
                let size = row.sizes[offset]
                let childY: CGFloat
                switch rowAlignment {
                case .top: childY = y
                case .bottom: childY = y + (row.height - size.height)
                default: childY = y + (row.height - size.height) / 2
                }
                subviews[index].place(
                    at: CGPoint(x: x, y: childY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height)
                )
                x += size.width + horizontalSpacing
            }
            y += row.height + verticalSpacing
        }
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for (index, subview) in subviews.enumerated() {
            let intrinsic = subview.sizeThatFits(.unspecified)
            let itemWidth = maxWidth.isFinite ? min(intrinsic.width, maxWidth) : intrinsic.width
            let fitted = itemWidth < intrinsic.width
                ? subview.sizeThatFits(ProposedViewSize(width: itemWidth, height: nil))
                : intrinsic
            let needed = current.indices.isEmpty ? fitted.width : current.width + horizontalSpacing + fitted.width
            if !current.indices.isEmpty && needed > maxWidth {
                rows.append(current)
                current = Row()
            }
            if !current.indices.isEmpty { current.width += horizontalSpacing }
            current.indices.append(index)
            current.sizes.append(fitted)
            current.width += fitted.width
            current.height = max(current.height, fitted.height)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

/// Intrinsic auto-fit grid (CSS `repeat(auto-fit, minmax(minItemWidth, 1fr))` in SwiftUI).
/// Computes column count from available width and equalizes row heights to the tallest sibling.
struct DSIntrinsicGrid: Layout {
    var minItemWidth: CGFloat = 180
    var horizontalSpacing: CGFloat = DSTokens.Space.lg
    var verticalSpacing: CGFloat = DSTokens.Space.lg
    var maxColumns: Int? = nil

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let availableWidth = proposal.width ?? (minItemWidth * CGFloat(min(subviews.count, maxColumns ?? subviews.count))
            + horizontalSpacing * CGFloat(max(0, min(subviews.count, maxColumns ?? subviews.count) - 1)))
        let columns = DSIntrinsicMath.autoFitColumns(
            availableWidth: availableWidth,
            minItemWidth: minItemWidth,
            spacing: horizontalSpacing,
            itemCount: subviews.count,
            maxColumns: maxColumns
        )
        let colWidth = max(1, floor((availableWidth - horizontalSpacing * CGFloat(columns - 1)) / CGFloat(columns)))
        let rowHeights = computeRowHeights(subviews: subviews, columns: columns, colWidth: colWidth)
        let totalHeight = rowHeights.reduce(0, +) + verticalSpacing * CGFloat(max(0, rowHeights.count - 1))
        return CGSize(width: availableWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let columns = DSIntrinsicMath.autoFitColumns(
            availableWidth: bounds.width,
            minItemWidth: minItemWidth,
            spacing: horizontalSpacing,
            itemCount: subviews.count,
            maxColumns: maxColumns
        )
        let colWidth = max(1, (bounds.width - horizontalSpacing * CGFloat(columns - 1)) / CGFloat(columns))
        let rowHeights = computeRowHeights(subviews: subviews, columns: columns, colWidth: colWidth)

        var y = bounds.minY
        for (rowIndex, rowHeight) in rowHeights.enumerated() {
            let start = rowIndex * columns
            let end = min(start + columns, subviews.count)
            for idx in start..<end {
                let col = idx - start
                let x = bounds.minX + CGFloat(col) * (colWidth + horizontalSpacing)
                subviews[idx].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: colWidth, height: rowHeight)
                )
            }
            y += rowHeight + verticalSpacing
        }
    }

    private func computeRowHeights(subviews: Subviews, columns: Int, colWidth: CGFloat) -> [CGFloat] {
        var heights: [CGFloat] = []
        var index = 0
        while index < subviews.count {
            let end = min(index + columns, subviews.count)
            var maxH: CGFloat = 0
            for i in index..<end {
                let h = subviews[i].sizeThatFits(ProposedViewSize(width: colWidth, height: nil)).height
                maxH = max(maxH, h)
            }
            heights.append(maxH)
            index = end
        }
        return heights
    }
}

/// Intrinsic two-pane split layout: renders side-by-side when both panes meet their minimum widths,
/// and stacks vertically with zero duplicate view subtrees when the container narrows.
struct DSIntrinsicSplit: Layout {
    var primaryMinWidth: CGFloat = 300
    var secondaryMinWidth: CGFloat = 220
    var secondaryWeight: CGFloat = 0.42
    var spacing: CGFloat = DSTokens.Space.lg

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let width = proposal.width ?? (primaryMinWidth + secondaryMinWidth + spacing)
        if subviews.count == 1 {
            let h = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            return CGSize(width: width, height: h)
        }
        let horizontal = DSIntrinsicMath.splitFitsHorizontally(
            availableWidth: width,
            primaryMinWidth: primaryMinWidth,
            secondaryMinWidth: secondaryMinWidth,
            spacing: spacing
        )
        if horizontal {
            let (w0, w1) = paneWidths(totalWidth: width)
            let h0 = subviews[0].sizeThatFits(ProposedViewSize(width: w0, height: nil)).height
            let h1 = subviews[1].sizeThatFits(ProposedViewSize(width: w1, height: nil)).height
            return CGSize(width: width, height: max(h0, h1))
        } else {
            let h0 = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            let h1 = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            return CGSize(width: width, height: h0 + spacing + h1)
        }
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        if subviews.count == 1 {
            subviews[0].place(
                at: bounds.origin,
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
            )
            return
        }
        let horizontal = DSIntrinsicMath.splitFitsHorizontally(
            availableWidth: bounds.width,
            primaryMinWidth: primaryMinWidth,
            secondaryMinWidth: secondaryMinWidth,
            spacing: spacing
        )
        if horizontal {
            let (w0, w1) = paneWidths(totalWidth: bounds.width)
            subviews[0].place(
                at: bounds.origin,
                anchor: .topLeading,
                proposal: ProposedViewSize(width: w0, height: bounds.height)
            )
            subviews[1].place(
                at: CGPoint(x: bounds.minX + w0 + spacing, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: w1, height: bounds.height)
            )
        } else {
            let h0 = subviews[0].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
            let h1 = subviews[1].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
            subviews[0].place(
                at: bounds.origin,
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: h0)
            )
            subviews[1].place(
                at: CGPoint(x: bounds.minX, y: bounds.minY + h0 + spacing),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: h1)
            )
        }
    }

    private func paneWidths(totalWidth: CGFloat) -> (CGFloat, CGFloat) {
        let usable = max(1, totalWidth - spacing)
        let idealSecondary = usable * min(max(secondaryWeight, 0.2), 0.6)
        let w1 = max(secondaryMinWidth, min(usable - primaryMinWidth, idealSecondary))
        let w0 = max(primaryMinWidth, usable - w1)
        return (w0, w1)
    }
}

/// Pure intrinsic horizontal meter bar rendered via Canvas — zero GeometryReader layout-pass jitter.
struct DSMeterBar: View {
    let fraction: Double
    var tint: Color = DSTokens.Color.barFill
    var track: Color = DSTokens.Color.track
    var height: CGFloat = DSTokens.Size.barHeight
    var minVisibleWidth: CGFloat = 3

    var body: some View {
        let ratio = DSIntrinsicMath.clampedRatio(fraction)
        Canvas { context, size in
            let radius = size.height / 2
            let trackRect = CGRect(origin: .zero, size: size)
            context.fill(Path(roundedRect: trackRect, cornerRadius: radius), with: .color(track))
            if ratio > 0.005 {
                let fillWidth = min(size.width, max(minVisibleWidth, size.width * ratio))
                let fillRect = CGRect(x: 0, y: 0, width: fillWidth, height: size.height)
                context.fill(Path(roundedRect: fillRect, cornerRadius: radius), with: .color(tint))
            }
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }
}
