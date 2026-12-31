import SwiftUI

private typealias ActivityState<Value> = SwiftUI.State<Value>

/// Multi-agent observability graph and authorized client view for one managed bridge.
/// The parent ConnectorsView owns scrolling (single scroll owner).
struct MCPActivityView: View {
    let serviceRunning: Bool
    let approvedClients: [GeminiBridgeApprovedClient]
    @StateObject private var model: MCPActivityModel
    @ActivityState private var showAllClients = false
    @ActivityState private var showAllRecent = false
    @ActivityState private var selectedRowID: String?
    @ActivityState private var hoveredRowID: String?
    @ActivityState private var expandedCallID: String?

    init(
        serviceRunning: Bool,
        approvedClients: [GeminiBridgeApprovedClient] = [],
        source: URL = MCPActivityStore.canonicalURL
    ) {
        self.serviceRunning = serviceRunning
        self.approvedClients = approvedClients
        _model = StateObject(wrappedValue: MCPActivityModel(source: source))
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date.timeIntervalSince1970
            VStack(alignment: .leading, spacing: 14) {
                switch model.state {
                case .loading:
                    empty(title: "Checking activity", detail: "Waiting for local telemetry.", symbol: "waveform.path")
                    if !approvedClients.isEmpty {
                        authorizedFallback
                    }
                case .unavailable:
                    empty(
                        title: "Activity unavailable",
                        detail: serviceRunning
                            ? "Waiting for the bridge to publish request activity."
                            : "Start the bridge to receive live requests.",
                        symbol: "link.badge.plus"
                    )
                    if !approvedClients.isEmpty {
                        authorizedFallback
                    }
                case .available(let data):
                    activity(data, now: now)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await model.poll() }
        .accessibilityIdentifier("mcp.activity")
    }

    private struct ClientStats {
        var totalCalls = 0
        var errorCount = 0
        var latestTool: String?
        var latestFinishedAt: Double?
    }

    private struct Row: Identifiable {
        let id: String
        let clientID: String
        let name: String
        let isLocal: Bool
        let lastSeen: Double?
        let activeTokenCount: Int?
        let isAuthorized: Bool
        let call: MCPActivityDocument.ActiveCall?
        let stats: ClientStats
    }

    private func computeStats(_ recent: [MCPActivityDocument.FinishedCall]) -> [String: ClientStats] {
        var map: [String: ClientStats] = [:]
        for event in recent.sorted(by: { $0.finishedAt > $1.finishedAt }) {
            var entry = map[event.clientID, default: ClientStats()]
            entry.totalCalls += 1
            if event.outcome == .failure { entry.errorCount += 1 }
            if entry.latestTool == nil {
                entry.latestTool = event.tool
                entry.latestFinishedAt = event.finishedAt
            }
            map[event.clientID] = entry
        }
        return map
    }

    private func buildRows(
        _ data: MCPActivityDocument,
        stats: [String: ClientStats]
    ) -> [Row] {
        let active = serviceRunning ? data.active : []
        let observedByID = Dictionary(uniqueKeysWithValues: data.clients.map { ($0.id, $0) })
        let authorizedByID = Dictionary(uniqueKeysWithValues: approvedClients.map { ($0.id, $0) })

        var result: [Row] = []
        var activeClientIDs = Set<String>()

        for call in active.sorted(by: { $0.startedAt < $1.startedAt }) {
            activeClientIDs.insert(call.clientID)
            let observed = observedByID[call.clientID]
            let auth = authorizedByID[call.clientID]
            result.append(
                Row(
                    id: "call-\(call.id)",
                    clientID: call.clientID,
                    name: observed?.name ?? auth?.name ?? "MCP client",
                    isLocal: observed?.kind == .local,
                    lastSeen: observed?.lastSeen,
                    activeTokenCount: auth?.activeTokenCount,
                    isAuthorized: auth != nil,
                    call: call,
                    stats: stats[call.clientID] ?? ClientStats()
                )
            )
        }

        let idleObserved = data.clients
            .filter { !activeClientIDs.contains($0.id) }
            .sorted { $0.lastSeen > $1.lastSeen }
        var seenClientIDs = activeClientIDs
        for client in idleObserved {
            seenClientIDs.insert(client.id)
            let auth = authorizedByID[client.id]
            result.append(
                Row(
                    id: "client-\(client.id)",
                    clientID: client.id,
                    name: client.name,
                    isLocal: client.kind == .local,
                    lastSeen: client.lastSeen,
                    activeTokenCount: auth?.activeTokenCount,
                    isAuthorized: auth != nil,
                    call: nil,
                    stats: stats[client.id] ?? ClientStats()
                )
            )
        }

        for auth in approvedClients where !seenClientIDs.contains(auth.id) {
            result.append(
                Row(
                    id: "auth-\(auth.id)",
                    clientID: auth.id,
                    name: auth.name,
                    isLocal: false,
                    lastSeen: nil,
                    activeTokenCount: auth.activeTokenCount,
                    isAuthorized: true,
                    call: nil,
                    stats: stats[auth.id] ?? ClientStats()
                )
            )
        }

        return result
    }

    private func activity(_ data: MCPActivityDocument, now: Double) -> some View {
        let stats = computeStats(data.recent)
        let allRows = buildRows(data, stats: stats)
        let defaultClientLimit = 12
        let visibleRows = showAllClients ? allRows : Array(allRows.prefix(defaultClientLimit))
        let running = serviceRunning ? data.active.count : 0
        let recent = data.recent.sorted { $0.finishedAt > $1.finishedAt }
        let errorTotal = recent.filter { $0.outcome == .failure }.count
        let defaultRecentLimit = 20
        let shownRecent = showAllRecent ? recent : Array(recent.prefix(defaultRecentLimit))

        var clientNames = Dictionary(uniqueKeysWithValues: data.clients.map { ($0.id, $0.name) })
        for auth in approvedClients where clientNames[auth.id] == nil {
            clientNames[auth.id] = auth.name
        }

        let selectedRow = selectedRowID.flatMap { id in allRows.first(where: { $0.id == id }) }

        return VStack(alignment: .leading, spacing: 14) {
            summaryStrip(
                authorized: approvedClients.count,
                observed: data.clients.count,
                running: running,
                errors: errorTotal,
                updatedAt: data.updatedAt,
                now: now
            )

            callTimeline(recent, startedAt: data.serverStartedAt, now: now)

            if visibleRows.isEmpty {
                empty(
                    title: serviceRunning ? "Waiting for requests" : "Bridge stopped",
                    detail: "Authorized OAuth agents appear here as soon as they register or call a tool.",
                    symbol: "point.3.connected.trianglepath.dotted"
                )
            } else {
                topology(visibleRows, now: now)

                HStack(spacing: 8) {
                    Text("Click any row to highlight its route and inspect agent controls. Names are client-reported during OAuth registration.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if allRows.count > defaultClientLimit {
                        expandButton(showAllClients ? "Show fewer" : "Show all \(allRows.count)") {
                            showAllClients.toggle()
                        }
                    }
                }
            }

            if let selectedRow {
                clientInspector(selectedRow, now: now)
            }

            if !recent.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Recent Tool Calls")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .accessibilityAddTraits(.isHeader)
                        Text("\(recent.count)")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(WorkspaceStyle.surfaceWell, in: Capsule())
                        Spacer(minLength: 4)
                        if recent.count > defaultRecentLimit {
                            expandButton(showAllRecent ? "Show fewer" : "Show all \(recent.count)") {
                                showAllRecent.toggle()
                            }
                        }
                    }

                    VStack(spacing: 0) {
                        ForEach(Array(shownRecent.enumerated()), id: \.element.id) { index, event in
                            if index > 0 { WorkspaceSeparator() }
                            recentRow(
                                event,
                                client: clientNames[event.clientID] ?? "MCP client",
                                now: now,
                                expanded: expandedCallID == event.id
                            )
                        }
                    }
                    .padding(.horizontal, 12)
                    .background(
                        WorkspaceStyle.surfaceL2,
                        in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
                    )
                }
            }

        }
    }

    /// Retained, finished MCP requests, sampled per 30-second interval. No
    /// fictional heartbeats: before worker launch the bars are unavailable.
    private func callTimeline(_ events: [MCPActivityDocument.FinishedCall], startedAt: Double, now: Double) -> some View {
        let bucketSeconds = 30.0
        let count = 30
        let end = floor(now / bucketSeconds) * bucketSeconds + bucketSeconds
        let beginning = end - bucketSeconds * Double(count)
        let bins = (0..<count).map { index in
            let start = beginning + Double(index) * bucketSeconds
            let stop = start + bucketSeconds
            let matching = events.filter { $0.finishedAt >= start && $0.finishedAt < stop }
            return (success: matching.filter { $0.outcome == .success }.count,
                    failure: matching.filter { $0.outcome == .failure }.count,
                    unknown: matching.filter { $0.outcome == .unknown }.count,
                    available: stop > startedAt)
        }
        let maximum = max(1, bins.map { $0.success + $0.failure + $0.unknown }.max() ?? 0)
        let total = bins.reduce(0) { $0 + $1.success + $1.failure + $1.unknown }
        let errorTotal = bins.reduce(0) { $0 + $1.failure }
        let unknown = bins.reduce(0) { $0 + $1.unknown }
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text("Request activity")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Text("\(total) completed")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                Spacer(minLength: 4)
                Text("Last 15 min · current worker")
                    .font(.system(size: 10.5))
                    .foregroundStyle(WorkspaceStyle.subtleInk)
                    .lineLimit(1)
            }
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(Array(bins.enumerated()), id: \.offset) { _, bin in
                    GeometryReader { proxy in
                        let unit = proxy.size.height / CGFloat(maximum)
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            if bin.unknown > 0 { Rectangle().fill(WorkspaceStyle.mutedInk).frame(height: unit * CGFloat(bin.unknown)) }
                            if bin.failure > 0 { Rectangle().fill(WorkspaceStyle.negative).frame(height: unit * CGFloat(bin.failure)) }
                            if bin.success > 0 { Rectangle().fill(WorkspaceStyle.positive).frame(height: unit * CGFloat(bin.success)) }
                            if bin.success + bin.failure + bin.unknown == 0 {
                                Rectangle().fill(WorkspaceStyle.track.opacity(bin.available ? 0.55 : 0.20)).frame(height: 2)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 2))
                    }
                }
            }
            .frame(height: 42)
            .accessibilityHidden(true)
            HStack(spacing: 9) {
                Text("−15m").foregroundStyle(WorkspaceStyle.subtleInk)
                Spacer()
                Label("\(errorTotal)", systemImage: "exclamationmark.circle").foregroundStyle(errorTotal > 0 ? WorkspaceStyle.negative : WorkspaceStyle.subtleInk)
                if unknown > 0 { Label("\(unknown) unknown", systemImage: "questionmark.circle").foregroundStyle(WorkspaceStyle.mutedInk) }
                Text("Now").foregroundStyle(WorkspaceStyle.subtleInk)
            }
            .font(.system(size: 10, design: .monospaced))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Last 15 minutes: \(total) retained finished requests, \(errorTotal) failed, \(unknown) unknown. Data since current worker start, up to 100 calls.")
        .accessibilityIdentifier("mcp.request-timeline")
    }

    private func summaryStrip(
        authorized: Int,
        observed: Int,
        running: Int,
        errors: Int,
        updatedAt: Double,
        now: Double
    ) -> some View {
        HStack(spacing: 8) {
            statBadge("Authorized", value: "\(authorized)", tint: authorized > 0 ? WorkspaceStyle.positive : WorkspaceStyle.mutedInk)
            statBadge("Observed", value: "\(observed)", tint: WorkspaceStyle.inkPrimary)
            statBadge("Active", value: serviceRunning ? "\(running)" : "Stopped", tint: running > 0 ? WorkspaceStyle.positive : (serviceRunning ? WorkspaceStyle.mutedInk : WorkspaceStyle.caution))
            statBadge("Errors", value: "\(errors)", tint: errors > 0 ? WorkspaceStyle.negative : WorkspaceStyle.mutedInk)
            Spacer(minLength: 4)
            Text("Updated \(Self.elapsed(now - updatedAt)) ago")
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(WorkspaceStyle.subtleInk)
        }
    }

    private func statBadge(_ label: String, value: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(WorkspaceStyle.mutedInk)
            Text(verbatim: value)
                .font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var authorizedFallback: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Authorized OAuth clients")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
            VStack(spacing: 0) {
                ForEach(Array(approvedClients.enumerated()), id: \.element.id) { index, client in
                    if index > 0 { WorkspaceSeparator() }
                    HStack(spacing: 8) {
                        OWNClientMark(name: client.name, size: 24, fallback: Self.clientSymbol(name: client.name, isLocal: false))
                        Text(verbatim: client.name)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                        Text(String(client.id.prefix(8)))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.subtleInk)
                        Spacer(minLength: 4)
                        Text("\(client.activeTokenCount) active \(client.activeTokenCount == 1 ? "token" : "tokens")")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                    }
                    .padding(.vertical, 6)
                }
            }
            .padding(.horizontal, 12)
            .background(
                WorkspaceStyle.surfaceL2,
                in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
            )
        }
    }

    private let rowHeight: CGFloat = 52

    private func topology(_ rows: [Row], now: Double) -> some View {
        let focusedID = hoveredRowID ?? selectedRowID
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                Text("Agent / Client")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Mac Hub")
                    .frame(width: 96, alignment: .center)
                Text("Tool / Resource")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(WorkspaceStyle.subtleInk)
            .padding(.horizontal, 6)
            .accessibilityHidden(true)

            HStack(alignment: .center, spacing: 0) {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        let isSelected = selectedRowID == row.id
                        let isFocused = focusedID == row.id
                        clientNode(row, now: now, selected: isSelected, focused: isFocused, dimmed: focusedID != nil && !isFocused)
                            .frame(height: rowHeight)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                selectedRowID = isSelected ? nil : row.id
                            }
                            .onHover { hovered in
                                if hovered { hoveredRowID = row.id }
                                else if hoveredRowID == row.id { hoveredRowID = nil }
                            }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                bridgeBus(rows, focusedID: focusedID)
                    .frame(width: 96, height: CGFloat(rows.count) * rowHeight)
                    .accessibilityHidden(true)

                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        let isSelected = selectedRowID == row.id
                        let isFocused = focusedID == row.id
                        toolNode(row, now: now, selected: isSelected, focused: isFocused, dimmed: focusedID != nil && !isFocused)
                            .frame(height: rowHeight)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                selectedRowID = isSelected ? nil : row.id
                            }
                            .onHover { hovered in
                                if hovered { hoveredRowID = row.id }
                                else if hoveredRowID == row.id { hoveredRowID = nil }
                            }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
        )
    }

    private func clientNode(_ row: Row, now: Double, selected: Bool, focused: Bool, dimmed: Bool) -> some View {
        let dotColor: Color = row.call != nil ? WorkspaceStyle.positive : (row.stats.errorCount > 0 ? WorkspaceStyle.negative : (row.isAuthorized ? WorkspaceStyle.accentBlue : WorkspaceStyle.track))
        return HStack(spacing: 8) {
            OWNClientMark(name: row.name, isLocal: row.isLocal, size: 27,
                          fallback: Self.clientSymbol(name: row.name, isLocal: row.isLocal),
                          tint: row.call != nil ? WorkspaceStyle.portAccent : WorkspaceStyle.mutedInk)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(verbatim: row.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                        .lineLimit(1)
                        .help(row.name)
                    if row.stats.totalCalls > 0 {
                        Text("\(row.stats.totalCalls)")
                            .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(WorkspaceStyle.surfaceWell, in: Capsule())
                    }
                    if row.stats.errorCount > 0 {
                        Text("\(row.stats.errorCount) err")
                            .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(WorkspaceStyle.negative)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(WorkspaceStyle.negative.opacity(0.14), in: Capsule())
                    }
                }
                if let lastSeen = row.lastSeen {
                    Text("\(row.isLocal ? "Local" : String(row.clientID.prefix(8))) · Seen \(Self.elapsed(now - lastSeen)) ago")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .lineLimit(1)
                } else if row.isAuthorized {
                    Text("\(String(row.clientID.prefix(8))) · Authorized · no calls yet")
                        .font(.system(size: 10.5))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                        .lineLimit(1)
                } else {
                    Text("Unlisted client")
                        .font(.system(size: 10.5))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                }
            }
            Spacer(minLength: 2)
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            selected ? WorkspaceStyle.selected.opacity(0.65) : (focused ? WorkspaceStyle.hovered : Color.clear),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .opacity(dimmed ? 0.52 : 1)
        .accessibilityElement(children: .combine)
    }

    private func toolNode(_ row: Row, now: Double, selected: Bool, focused: Bool, dimmed: Bool) -> some View {
        let dotColor: Color = row.call != nil ? WorkspaceStyle.positive : (row.stats.errorCount > 0 ? WorkspaceStyle.caution : WorkspaceStyle.track)
        return HStack(spacing: 8) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                if let call = row.call {
                    Text(verbatim: call.tool)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(call.tool)
                    Text("Running \(Self.elapsed(now - call.startedAt))")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.positive)
                } else if let lastTool = row.stats.latestTool, let finished = row.stats.latestFinishedAt {
                    Text(verbatim: lastTool)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("Last \(Self.elapsed(now - finished)) ago")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                } else {
                    Text(serviceRunning ? "Idle" : "Offline")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            selected ? WorkspaceStyle.selected.opacity(0.65) : (focused ? WorkspaceStyle.hovered : Color.clear),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .opacity(dimmed ? 0.52 : 1)
        .accessibilityElement(children: .combine)
    }

    private func bridgeBus(_ rows: [Row], focusedID: String?) -> some View {
        let hasActive = rows.contains(where: { $0.call != nil })
        let hasFocusActive = focusedID.flatMap { id in rows.first(where: { $0.id == id })?.call != nil } ?? false
        return ZStack {
            Canvas { context, size in
                let center = size.height / 2
                let hubLeft = size.width / 2 - 17
                let hubRight = size.width / 2 + 17
                for (index, row) in rows.enumerated() {
                    let y = CGFloat(index) * rowHeight + rowHeight / 2
                    let isActive = row.call != nil
                    let isFocused = focusedID == row.id
                    let dimmed = focusedID != nil && !isFocused

                    let color: Color = {
                        if isFocused { return isActive ? WorkspaceStyle.positive : WorkspaceStyle.accentBlue }
                        if isActive { return dimmed ? WorkspaceStyle.positive.opacity(0.28) : WorkspaceStyle.positive }
                        if row.stats.errorCount > 0 && !dimmed { return WorkspaceStyle.negative.opacity(0.45) }
                        return dimmed ? WorkspaceStyle.subtleInk.opacity(0.16) : WorkspaceStyle.subtleInk.opacity(0.38)
                    }()

                    let lineWidth: CGFloat = isFocused ? 2.0 : (isActive ? 1.5 : 1.0)
                    let dash: [CGFloat] = (isActive || isFocused) ? [] : [2, 4]
                    let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: dash)

                    var route = Path()
                    route.move(to: CGPoint(x: 0, y: y))
                    route.addCurve(
                        to: CGPoint(x: hubLeft, y: center),
                        control1: CGPoint(x: hubLeft * 0.78, y: y),
                        control2: CGPoint(x: hubLeft * 0.25, y: center)
                    )
                    route.move(to: CGPoint(x: hubRight, y: center))
                    route.addCurve(
                        to: CGPoint(x: size.width, y: y),
                        control1: CGPoint(x: size.width - hubLeft * 0.25, y: center),
                        control2: CGPoint(x: size.width - hubLeft * 0.78, y: y)
                    )
                    context.stroke(route, with: .color(color), style: style)
                }
            }
            Image(systemName: "server.rack")
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(
                    hasActive || hasFocusActive
                        ? WorkspaceStyle.positive
                        : (focusedID != nil ? WorkspaceStyle.accentBlue : WorkspaceStyle.mutedInk)
                )
                .frame(width: 34, height: 34)
                .background(
                    WorkspaceStyle.surfaceWell,
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            (hasActive ? WorkspaceStyle.positive : WorkspaceStyle.hairline).opacity(hasActive ? 0.55 : 1),
                            lineWidth: 0.75
                        )
                }
        }
    }

    private func clientInspector(_ row: Row, now: Double) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                OWNClientMark(name: row.name, isLocal: row.isLocal, size: 30,
                              fallback: Self.clientSymbol(name: row.name, isLocal: row.isLocal))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: row.name)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.ink)
                        Text(row.isLocal ? "Local" : (row.isAuthorized ? "OAuth" : "Observed"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(WorkspaceStyle.surfaceWell, in: Capsule())
                    }
                    HStack(spacing: 10) {
                        if let tokens = row.activeTokenCount {
                            Text("\(tokens) active \(tokens == 1 ? "token" : "tokens")")
                        }
                        Text("\(row.stats.totalCalls) recent \(row.stats.totalCalls == 1 ? "call" : "calls")")
                        if row.stats.errorCount > 0 {
                            Text("\(row.stats.errorCount) failed")
                                .foregroundStyle(WorkspaceStyle.negative)
                        }
                        if let seen = row.lastSeen {
                            Text("Seen \(Self.elapsed(now - seen)) ago")
                        }
                    }
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                }
                Spacer(minLength: 8)
                Button {
                    selectedRowID = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButton(cornerRadius: 7))
                .accessibilityLabel("Close client details")
            }

            HStack(spacing: 8) {
                plannedActionButton(
                    "Revoke access",
                    symbol: "person.badge.minus",
                    help: "Revoking an individual client requires bridge IPC (planned for Phase 2).",
                    identifier: "mcp.client.revoke"
                )
                plannedActionButton(
                    "Scope permissions",
                    symbol: "slider.horizontal.3",
                    help: "Per-client folder and tool scoping is planned for Phase 2. All agents currently share Permissions.",
                    identifier: "mcp.client.scope"
                )
                plannedActionButton(
                    "Resource lease",
                    symbol: "lock",
                    help: "Resource and GUI lease locking across concurrent agents is planned for Phase 2.",
                    identifier: "mcp.client.lease"
                )
                Spacer(minLength: 0)
            }
        }
        .padding(11)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous)
        )
    }

    private func plannedActionButton(_ title: String, symbol: String, help: String, identifier: String) -> some View {
        Button {
            // Intentionally disabled until Phase 2 bridge IPC ships.
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .medium))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(WorkspaceStyle.disabledInk)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
        .disabled(true)
        .help(help)
        .accessibilityIdentifier(identifier)
    }

    private func recentRow(_ event: MCPActivityDocument.FinishedCall, client: String, now: Double, expanded: Bool) -> some View {
        let presentation: (symbol: String, color: Color, title: String) = {
            switch event.outcome {
            case .success: ("checkmark.circle", WorkspaceStyle.positive, "Succeeded")
            case .failure: ("exclamationmark.circle", WorkspaceStyle.negative, "Failed")
            case .unknown: ("questionmark.circle", WorkspaceStyle.mutedInk, "Unknown outcome")
            }
        }()

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                expandedCallID = expanded ? nil : event.id
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: presentation.symbol)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(presentation.color)
                        .frame(width: 18)
                        .accessibilityLabel(presentation.title)
                        .help(presentation.title)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: event.tool)
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(verbatim: client)
                            .font(.system(size: 10.5))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(Self.duration(event.durationMS))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                    Text("\(Self.elapsed(now - event.finishedAt)) ago")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .frame(minWidth: 54, alignment: .trailing)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.subtleInk)
                        .frame(width: 12)
                }
                .frame(minHeight: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 16) {
                        detailPair("Status", presentation.title, tint: presentation.color)
                        detailPair("Duration", Self.duration(event.durationMS))
                        detailPair("Started", Self.clockTime(event.startedAt))
                        detailPair("Finished", Self.clockTime(event.finishedAt))
                    }
                }
                .padding(.leading, 27)
                .padding(.bottom, 8)
            }
        }
    }

    private func detailPair(_ label: String, _ value: String, tint: Color = WorkspaceStyle.inkPrimary) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(WorkspaceStyle.subtleInk)
            Text(verbatim: value)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced).monospacedDigit())
                .foregroundStyle(tint)
        }
    }

    private func empty(title: String, detail: String, symbol: String) -> some View {
        HStack(spacing: 12) {
            WorkspaceIconSlot(symbol: symbol, size: 32, iconSize: 16)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            WorkspaceStyle.surfaceL2,
            in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius, style: .continuous)
        )
    }

    private func expandButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(WorkspaceStyle.accentBlue)
            .buttonStyle(.plain)
    }

    private static func clientSymbol(name: String, isLocal: Bool) -> String {
        if isLocal { return "desktopcomputer" }
        let lower = name.lowercased()
        if lower.contains("gemini") { return "sparkles" }
        if lower.contains("codex") { return "terminal" }
        return "link"
    }

    private static func elapsed(_ seconds: Double) -> String {
        let count = Int(min(3_153_600_000, max(0, seconds)))
        if count < 60 { return "\(count)s" }
        if count < 3_600 { return "\(count / 60)m" }
        if count < 86_400 { return "\(count / 3_600)h" }
        return "\(count / 86_400)d"
    }

    private static func duration(_ milliseconds: Double) -> String {
        if milliseconds < 1_000 { return "\(Int(milliseconds.rounded())) ms" }
        if milliseconds < 60_000 { return String(format: "%.1f s", milliseconds / 1_000) }
        return elapsed(milliseconds / 1_000)
    }

    private static func clockTime(_ epoch: Double) -> String {
        Date(timeIntervalSince1970: epoch).formatted(date: .omitted, time: .standard)
    }
}
