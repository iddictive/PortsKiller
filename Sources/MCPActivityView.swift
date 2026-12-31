import SwiftUI

private typealias ActivityState<Value> = SwiftUI.State<Value>

/// Live request topology for one managed bridge. The workspace owns scrolling.
struct MCPActivityView: View {
    let serviceRunning: Bool
    @StateObject private var model: MCPActivityModel
    @ActivityState private var showAllClients = false
    @ActivityState private var showAllRecent = false

    init(serviceRunning: Bool, source: URL = MCPActivityStore.canonicalURL) {
        self.serviceRunning = serviceRunning
        _model = StateObject(wrappedValue: MCPActivityModel(source: source))
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date.timeIntervalSince1970
            VStack(alignment: .leading, spacing: 20) {
                switch model.state {
                case .loading:
                    empty(title: "Checking activity", detail: "Waiting for local telemetry.", symbol: "waveform.path")
                case .unavailable:
                    empty(title: "Activity unavailable",
                          detail: serviceRunning ? "Waiting for the bridge to publish request activity." : "Start the bridge to receive live requests.",
                          symbol: "link.badge.plus")
                case .available(let data):
                    activity(data, now: now)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await model.poll() }
        .accessibilityIdentifier("mcp.activity")
    }

    private struct Row: Identifiable {
        let id: String
        let client: MCPActivityDocument.Client?
        let call: MCPActivityDocument.ActiveCall?
        var name: String { client?.name ?? "MCP client" }
    }

    private func rows(_ data: MCPActivityDocument) -> [Row] {
        let active = serviceRunning ? data.active : []
        let clients = Dictionary(uniqueKeysWithValues: data.clients.map { ($0.id, $0) })
        let liveRows = active.sorted { $0.startedAt < $1.startedAt }.map {
            Row(id: "call-" + $0.id, client: clients[$0.clientID], call: $0)
        }
        let activeClients = Set(active.map(\.clientID))
        let idleRows = data.clients.filter { !activeClients.contains($0.id) }
            .sorted { $0.lastSeen > $1.lastSeen }.map { Row(id: "client-" + $0.id, client: $0, call: nil) }
        return liveRows + idleRows
    }

    private func activity(_ data: MCPActivityDocument, now: Double) -> some View {
        let allRows = rows(data)
        let visibleRows = showAllClients ? allRows : Array(allRows.prefix(5))
        let running = serviceRunning ? data.active.count : 0
        let recent = data.recent.sorted { $0.finishedAt > $1.finishedAt }
        let shownRecent = showAllRecent ? recent : Array(recent.prefix(8))
        let clientNames = Dictionary(uniqueKeysWithValues: data.clients.map { ($0.id, $0.name) })
        return VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center, spacing: 10) {
                Label("Request activity", systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Spacer(minLength: 4)
                statusText(serviceRunning ? (running == 0 ? "Idle" : "\(running) running") : "Bridge stopped",
                           active: running > 0)
                Text("\(data.clients.count) observed")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(WorkspaceStyle.mutedInk)
            }

            if visibleRows.isEmpty {
                empty(title: serviceRunning ? "Waiting for requests" : "Bridge stopped",
                      detail: "Authorized OAuth clients appear here after their first request.",
                      symbol: "point.3.connected.trianglepath.dotted")
            } else {
                topology(visibleRows, now: now)
                HStack(spacing: 8) {
                    Text("Names reported by clients")
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .help("Names are supplied during OAuth registration, not verified product identities. Observed requests are not persistent connections.")
                    Spacer(minLength: 4)
                    Text("Updated \(Self.elapsed(now - data.updatedAt)) ago")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                    if allRows.count > 5 {
                        expandButton(showAllClients ? "Show fewer" : "Show \(allRows.count - 5) more") {
                            showAllClients.toggle()
                        }
                    }
                }
            }

            if !recent.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("Recent requests")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.inkPrimary)
                        Spacer(minLength: 4)
                        if recent.count > 8 {
                            expandButton(showAllRecent ? "Show fewer" : "Show all \(recent.count)") {
                                showAllRecent.toggle()
                            }
                        }
                    }
                    VStack(spacing: 0) {
                        ForEach(Array(shownRecent.enumerated()), id: \.element.id) { index, event in
                            if index > 0 { WorkspaceSeparator() }
                            recentRow(event, client: clientNames[event.clientID] ?? "MCP client", now: now)
                        }
                    }
                    .padding(.horizontal, 12)
                    .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius))
                }
            }
        }
    }

    private let rowHeight: CGFloat = 48

    private func topology(_ rows: [Row], now: Double) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 0) {
                Text("Client")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Mac MCP")
                    .frame(width: 82)
                Text("Tool")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(WorkspaceStyle.mutedInk)
            .accessibilityHidden(true)

            HStack(alignment: .center, spacing: 0) {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        clientNode(row, now: now).frame(height: rowHeight)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                bridgeBus(rows)
                    .frame(width: 82, height: CGFloat(rows.count) * rowHeight)
                    .accessibilityHidden(true)

                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        toolNode(row, now: now).frame(height: rowHeight)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius))
    }

    private func clientNode(_ row: Row, now: Double) -> some View {
        HStack(spacing: 7) {
            WorkspaceIconSlot(symbol: Self.clientSymbol(row.client),
                              size: 27, iconSize: 14,
                              tint: row.call != nil ? WorkspaceStyle.portAccent : WorkspaceStyle.mutedInk)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: row.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .lineLimit(1)
                    .help(row.name)
                if let client = row.client {
                    Text("Seen \(Self.elapsed(now - client.lastSeen)) ago")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .lineLimit(1)
                } else {
                    Text("Unlisted client")
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                }
            }
            Spacer(minLength: 2)
            Circle()
                .fill(row.call != nil ? WorkspaceStyle.positive : WorkspaceStyle.track)
                .frame(width: 5, height: 5)
                .accessibilityHidden(true)
        }
        .padding(.trailing, 2)
        .accessibilityElement(children: .combine)
    }

    private func toolNode(_ row: Row, now: Double) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(row.call != nil ? WorkspaceStyle.positive : WorkspaceStyle.track)
                .frame(width: 5, height: 5)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if let call = row.call {
                    Text(verbatim: call.tool)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(call.tool)
                    Text("Running \(Self.elapsed(now - call.startedAt))")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.positive)
                } else {
                    Text(serviceRunning ? "No active call" : "Offline")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.mutedInk)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 2)
        .accessibilityElement(children: .combine)
    }

    /// Single shared bridge node, one route per actual request/client. Paint-only
    /// curves express activity; a solid connection is never used for idle history.
    private func bridgeBus(_ rows: [Row]) -> some View {
        ZStack {
            Canvas { context, size in
                let center = size.height / 2
                let hubLeft = size.width / 2 - 15
                let hubRight = size.width / 2 + 15
                for (index, row) in rows.enumerated() {
                    let y = CGFloat(index) * rowHeight + rowHeight / 2
                    let isActive = row.call != nil
                    let color = isActive ? WorkspaceStyle.positive : WorkspaceStyle.subtleInk.opacity(0.42)
                    let style = StrokeStyle(lineWidth: isActive ? 1.5 : 1,
                                            lineCap: .round, dash: isActive ? [] : [2, 4])
                    var route = Path()
                    route.move(to: CGPoint(x: 0, y: y))
                    route.addCurve(to: CGPoint(x: hubLeft, y: center),
                                   control1: CGPoint(x: hubLeft * 0.8, y: y),
                                   control2: CGPoint(x: hubLeft * 0.25, y: center))
                    route.move(to: CGPoint(x: hubRight, y: center))
                    route.addCurve(to: CGPoint(x: size.width, y: y),
                                   control1: CGPoint(x: size.width - hubLeft * 0.25, y: center),
                                   control2: CGPoint(x: size.width - hubLeft * 0.8, y: y))
                    context.stroke(route, with: .color(color), style: style)
                }
            }
            Image(systemName: "server.rack")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(rows.contains(where: { $0.call != nil }) ? WorkspaceStyle.positive : WorkspaceStyle.mutedInk)
                .frame(width: 30, height: 30)
                .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func recentRow(_ event: MCPActivityDocument.FinishedCall, client: String, now: Double) -> some View {
        let presentation: (symbol: String, color: Color, title: String) = {
            switch event.outcome {
            case .success: ("checkmark.circle", WorkspaceStyle.positive, "Succeeded")
            case .failure: ("exclamationmark.circle", WorkspaceStyle.negative, "Failed")
            case .unknown: ("questionmark.circle", WorkspaceStyle.mutedInk, "Unknown outcome")
            }
        }()
        return HStack(spacing: 9) {
            Image(systemName: presentation.symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(presentation.color)
                .frame(width: 19)
                .accessibilityLabel(presentation.title)
                .help(presentation.title)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: event.tool)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: client)
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(Self.duration(event.durationMS))
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(WorkspaceStyle.inkPrimary)
            Text("\(Self.elapsed(now - event.finishedAt)) ago")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .frame(minWidth: 55, alignment: .trailing)
        }
        .frame(minHeight: 38)
        .accessibilityElement(children: .combine)
    }

    private func statusText(_ text: String, active: Bool) -> some View {
        HStack(spacing: 5) {
            Circle().fill(active ? WorkspaceStyle.positive : WorkspaceStyle.subtleInk)
                .frame(width: 6, height: 6).accessibilityHidden(true)
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(active ? WorkspaceStyle.positive : WorkspaceStyle.mutedInk)
        }
    }

    private func empty(title: String, detail: String, symbol: String) -> some View {
        HStack(spacing: 12) {
            WorkspaceIconSlot(symbol: symbol, size: 34, iconSize: 18)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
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
        .background(WorkspaceStyle.surfaceL2, in: RoundedRectangle(cornerRadius: WorkspaceStyle.groupRadius))
    }

    private func expandButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(WorkspaceStyle.accentBlue)
            .buttonStyle(.plain)
    }

    private static func clientSymbol(_ client: MCPActivityDocument.Client?) -> String {
        if client?.kind == .local { return "desktopcomputer" }
        let name = client?.name.lowercased() ?? ""
        if name.contains("gemini") { return "sparkles" }
        if name.contains("codex") { return "terminal" }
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
}
