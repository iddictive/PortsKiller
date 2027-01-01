import SwiftUI

private typealias KanbanState<Value> = SwiftUI.State<Value>

/// Presentation-only projection of the authoritative OWN task queue with real Drag & Drop.
struct OWNKanbanLane: Identifiable {
    struct Card: Identifiable {
        let id: String
        let title: String
        let meta: String
        let stage: OWNTaskBoardDocument.TaskRecord.Stage
        let priority: OWNTaskBoardDocument.TaskRecord.Priority
        let projectName: String?
        let providerBadge: String?
        let isRunning: Bool
        let liveStep: String?
        let pendingDependencies: Int
        let sessionCount: Int
        let commentCount: Int
        let hasShadowPatch: Bool
        let canQuickRun: Bool
        let canQuickApprove: Bool
    }

    let id: String
    let stage: OWNTaskBoardDocument.TaskRecord.Stage
    let title: String
    let symbol: String
    let tint: Color
    let cards: [Card]
}

struct OWNKanbanView: View {
    let lanes: [OWNKanbanLane]
    let selectedID: String?
    let canMutate: Bool
    let select: (String) -> Void
    let onMoveCard: (String, OWNTaskBoardDocument.TaskRecord.Stage) -> Void
    let onQuickRun: (String) -> Void
    let onQuickStop: (String) -> Void
    let onQuickApprove: (String) -> Void

    @KanbanState private var viewportWidth: CGFloat = 0
    @KanbanState private var dropTargetStage: OWNTaskBoardDocument.TaskRecord.Stage?

    static let laneSpacing: CGFloat = 10
    static let minimumLaneWidth: CGFloat = 186

    static func laneWidth(viewportWidth: CGFloat, count: Int) -> CGFloat {
        guard count > 0, viewportWidth.isFinite, viewportWidth > 0 else { return minimumLaneWidth }
        let gaps = CGFloat(count - 1) * laneSpacing
        return max(minimumLaneWidth, floor((viewportWidth - gaps) / CGFloat(count)))
    }

    var body: some View {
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
        let isTargeted = dropTargetStage == lane.stage
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: lane.symbol)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(lane.tint)
                    .accessibilityHidden(true)
                Text(lane.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(lane.cards.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(WorkspaceStyle.surfaceWell, in: Capsule())
            }
            .padding(.horizontal, 6)
            .frame(height: 26)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("own-board.kanban-lane." + lane.id)

            LazyVStack(alignment: .leading, spacing: 7) {
                if lane.cards.isEmpty {
                    Text(isTargeted ? "Drop here" : "Empty")
                        .font(.system(size: 11))
                        .foregroundStyle(isTargeted ? WorkspaceStyle.accentBlue : WorkspaceStyle.subtleInk)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(
                                    isTargeted ? WorkspaceStyle.accentBlue.opacity(0.6) : WorkspaceStyle.hairline,
                                    style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                                )
                        )
                } else {
                    ForEach(lane.cards) { card in
                        taskCard(card)
                    }
                }
            }
            .frame(minHeight: 60, alignment: .topLeading)
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(
            isTargeted ? WorkspaceStyle.accentBlue.opacity(0.08) : WorkspaceStyle.surfaceL2.opacity(0.55),
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(isTargeted ? WorkspaceStyle.accentBlue.opacity(0.45) : .clear, lineWidth: 1)
        )
        .dropDestination(for: String.self) { items, _ in
            guard canMutate, let cardID = items.first else { return false }
            onMoveCard(cardID, lane.stage)
            return true
        } isTargeted: { targeted in
            dropTargetStage = targeted ? lane.stage : (dropTargetStage == lane.stage ? nil : dropTargetStage)
        }
    }

    private func taskCard(_ card: OWNKanbanLane.Card) -> some View {
        let selected = selectedID == card.id
        return VStack(alignment: .leading, spacing: 7) {
            // Top row: priority dot + project tag + provider/live state
            HStack(spacing: 6) {
                Circle()
                    .fill(priorityColor(card.priority))
                    .frame(width: 6, height: 6)
                    .help("Priority: \(card.priority.title)")

                if let projectName = card.projectName {
                    Text(verbatim: projectName)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 2)

                if card.isRunning {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        if let badge = card.providerBadge {
                            Text(verbatim: badge)
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(WorkspaceStyle.accentBlue)
                        }
                    }
                } else if let badge = card.providerBadge {
                    Text(verbatim: badge)
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }

            // Title
            Text(verbatim: card.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(WorkspaceStyle.ink)
                .lineLimit(3)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            // Live step or compact status line
            if let liveStep = card.liveStep, !liveStep.isEmpty {
                Text(verbatim: liveStep)
                    .font(.system(size: 10.5))
                    .foregroundStyle(WorkspaceStyle.accentBlue)
                    .lineLimit(2)
                    .truncationMode(.tail)
            } else {
                Text(verbatim: card.meta)
                    .font(.system(size: 10.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(2)
                    .truncationMode(.tail)
            }

            // Bottom telemetry + 1-click primary action
            HStack(spacing: 6) {
                if card.pendingDependencies > 0 {
                    Label("\(card.pendingDependencies)", systemImage: "lock")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.caution)
                        .help("Waiting on \(card.pendingDependencies) unfinished \(card.pendingDependencies == 1 ? "dependency" : "dependencies")")
                }
                if card.sessionCount > 0 {
                    Label("\(card.sessionCount)", systemImage: "bubble.left.and.text.bubble.right")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                        .help("\(card.sessionCount) linked provider \(card.sessionCount == 1 ? "session" : "sessions")")
                }
                if card.commentCount > 0 {
                    Label("\(card.commentCount)", systemImage: "bubble.left")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                }
                if card.hasShadowPatch {
                    Image(systemName: "doc.badge.gearshape")
                        .font(.system(size: 10))
                        .foregroundStyle(WorkspaceStyle.positive)
                        .help("APFS CoW shadow patch ready to apply")
                }

                Spacer(minLength: 2)

                if card.isRunning {
                    Button {
                        onQuickStop(card.id)
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.negative)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true, destructive: true, cornerRadius: 5))
                    .help("Stop running session")
                } else if card.canQuickApprove && canMutate {
                    Button {
                        onQuickApprove(card.id)
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(WorkspaceStyle.positive)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 5))
                    .help("Approve and mark Done")
                } else if card.canQuickRun && canMutate {
                    Button {
                        onQuickRun(card.id)
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.accentBlue)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 5))
                    .help("Run with local agent")
                }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            selected ? WorkspaceStyle.selected : WorkspaceStyle.surfaceWell,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(selected ? WorkspaceStyle.accentBlue.opacity(0.6) : WorkspaceStyle.hairline, lineWidth: selected ? 1.2 : 0.5)
        )
        .contentShape(Rectangle())
        .onTapGesture { select(card.id) }
        .draggable(card.id)
        .help(card.title)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(card.title), \(card.meta)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("own-board.kanban-card." + card.id)
    }

    private func priorityColor(_ priority: OWNTaskBoardDocument.TaskRecord.Priority) -> Color {
        switch priority {
        case .urgent: WorkspaceStyle.negative
        case .high: WorkspaceStyle.caution
        case .normal: WorkspaceStyle.accentBlue.opacity(0.75)
        case .low: WorkspaceStyle.subtleInk
        }
    }
}
