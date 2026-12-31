import SwiftUI

private typealias KanbanState<Value> = SwiftUI.State<Value>

/// Presentation-only projection of the authoritative OWN task queue.
/// All selection, task actions and mutations remain in OWNTaskBoardView.
struct OWNKanbanLane: Identifiable {
    struct Card: Identifiable {
        let id: String
        let title: String
        let meta: String
        let commentCount: Int
    }

    let id: String
    let title: String
    let symbol: String
    let tint: Color
    let cards: [Card]
}

struct OWNKanbanView: View {
    let lanes: [OWNKanbanLane]
    let selectedID: String?
    let select: (String) -> Void
    @KanbanState private var viewportWidth: CGFloat = 0

    static let laneSpacing: CGFloat = 10
    static let minimumLaneWidth: CGFloat = 152

    /// All lanes fill wider workspaces; the minimum width preserves readable
    /// cards and makes the board horizontally scrollable on small windows.
    static func laneWidth(viewportWidth: CGFloat, count: Int) -> CGFloat {
        guard count > 0, viewportWidth.isFinite, viewportWidth > 0 else { return minimumLaneWidth }
        let gaps = CGFloat(count - 1) * laneSpacing
        return max(minimumLaneWidth, floor((viewportWidth - gaps) / CGFloat(count)))
    }

    var body: some View {
        // Orthogonal scroll only. The enclosing OWN workspace remains the
        // single vertical scroll owner; lanes never scroll independently.
        ScrollView(.horizontal, showsIndicators: true) {
            HStack(alignment: .top, spacing: Self.laneSpacing) {
                ForEach(lanes) { lane in
                    column(lane)
                        .frame(width: Self.laneWidth(viewportWidth: viewportWidth, count: lanes.count), alignment: .topLeading)
                }
            }
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            viewportWidth = max(0, width)
        }
        .accessibilityIdentifier("own-board.kanban")
    }

    private func column(_ lane: OWNKanbanLane) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: lane.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(lane.tint)
                    .accessibilityHidden(true)
                Text(lane.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .lineLimit(1)
                Spacer(minLength: 3)
                Text("\(lane.cards.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.subtleInk)
            }
            .padding(.horizontal, 4)
            .frame(height: 24)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("own-board.kanban-lane." + lane.id)

            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(lane.cards) { card in
                    taskCard(card)
                }
            }
            .frame(minHeight: 36, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func taskCard(_ card: OWNKanbanLane.Card) -> some View {
        let selected = selectedID == card.id
        return Button {
            select(card.id)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: card.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .lineLimit(3)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(verbatim: card.meta)
                    .font(.system(size: 10.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if card.commentCount > 0 {
                    Label("\(card.commentCount)", systemImage: "bubble.left")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                        .accessibilityHidden(true)
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceButton(selected: selected, restingFill: true, cornerRadius: 8))
        .help(card.title)
        .accessibilityLabel("\(card.title), \(card.meta), \(card.commentCount) comments")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("own-board.kanban-card." + card.id)
    }
}
