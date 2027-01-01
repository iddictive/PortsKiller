import AppKit
import Carbon
import CoreGraphics
import SwiftUI
import UniformTypeIdentifiers

private typealias TargetState<Value> = SwiftUI.State<Value>

/// A local owner selection of a real window, not a capability grant or a
/// portable device discovery claim. No pixel capture or input occurs here.
/// Keep this record in memory only; revalidate it when issuing a scoped grant.
struct OWNComputerUseWindowTarget: Identifiable, Equatable, Sendable {
    let windowID: CGWindowID
    let pid: pid_t
    let bundleID: String
    let executable: URL
    let processIdentity: ProcessIdentity
    let applicationName: String
    let title: String

    var id: CGWindowID { windowID }

    /// An OS window number alone is reusable. Bind it to process birth,
    /// executable, bundle and exact title; moving the same window is fine.
    func identifiesSameWindow(as other: Self) -> Bool {
        windowID == other.windowID && pid == other.pid && bundleID == other.bundleID
            && executable == other.executable && processIdentity == other.processIdentity
            && title == other.title
    }

    /// Re-read the exact selected window and current OS/session permissions.
    /// Existing capture/AX grants must independently verify their own scope.
    @MainActor func validated() -> Self? {
        guard OWNComputerUseWindowInventory.accessStatus() == .ready,
              let current = OWNComputerUseWindowInventory.readExact(windowID),
              identifiesSameWindow(as: current) else { return nil }
        return current
    }
}

@MainActor
private enum OWNComputerUseWindowInventory {
    enum AccessStatus: Equatable { case ready, permissionMissing, sessionUnavailable }

    static func accessStatus() -> AccessStatus {
        // Preflight only. Never ask for permissions while listing windows.
        guard CGPreflightScreenCaptureAccess() else { return .permissionMissing }
        guard !IsSecureEventInputEnabled(),
              let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session["kCGSSessionOnConsoleKey"] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true else { return .sessionUnavailable }
        return .ready
    }

    static func readOnScreen() -> [OWNComputerUseWindowTarget]? {
        guard accessStatus() == .ready,
              let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        var seen = Set<CGWindowID>()
        // Bound the visible inventory, keep WindowServer order (front to back).
        // Never retain unrelated raw dictionaries or expose them to an agent.
        return Array(rows.prefix(512).lazy.compactMap(record)
            .filter { seen.insert($0.windowID).inserted }.prefix(128))
    }

    static func readExact(_ id: CGWindowID) -> OWNComputerUseWindowTarget? {
        guard accessStatus() == .ready,
              let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              rows.count == 1, let row = rows.first,
              let current = record(row), current.windowID == id else { return nil }
        return current
    }

    private static func record(_ row: [String: Any]) -> OWNComputerUseWindowTarget? {
        guard let number = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value, number != 0,
              let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid > 0, pid != getpid(),
              (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
              (row[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue == true,
              let sharing = (row[kCGWindowSharingState as String] as? NSNumber)?.uint32Value, [1, 2].contains(sharing),
              let title = row[kCGWindowName as String] as? String, !title.isEmpty, title.utf8.count <= 1_024,
              !title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              let bounds = row[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
              [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite),
              frame.width > 0, frame.height > 0,
              let identity = ProcessIdentityReader.read(pid: pid), identity.ownerUID == getuid(),
              let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              let bundle = app.bundleIdentifier, !bundle.isEmpty, bundle.utf8.count <= 256,
              !OWNComputerUseTargetModel.protectedBundle(bundle),
              let executable = app.executableURL?.resolvingSymlinksInPath()
        else { return nil }
        return .init(windowID: number, pid: pid, bundleID: bundle, executable: executable,
                     processIdentity: identity, applicationName: app.localizedName ?? bundle, title: title)
    }
}

@MainActor
final class OWNComputerUseTargetModel: ObservableObject {
    @Published private(set) var windows: [OWNComputerUseWindowTarget] = []
    @Published private(set) var selected: OWNComputerUseWindowTarget?
    @Published private(set) var message = "Refresh to choose an open window."
    @Published private(set) var screenPermissionMissing = false
    @Published private(set) var hostAvailable = false
    private var dragTargets: [UUID: OWNComputerUseWindowTarget] = [:]
    private var lastAccess: OWNComputerUseWindowInventory.AccessStatus?

    /// The exact same conservative system-target exclusions as the scoped
    /// capture adapter, plus the current app and known credential dialogs.
    nonisolated static func protectedBundle(_ value: String) -> Bool {
        let bundle = value.lowercased()
        return ["com.apple.loginwindow", "com.apple.securityagent", "com.apple.keychainaccess",
                "com.apple.passwords", "com.apple.systempreferences", "com.apple.systemsettings",
                "com.apple.coreservices.uiagent", "com.apple.notificationcenterui"].contains(bundle)
    }

    func refresh() {
        dragTargets.removeAll()
        let status = OWNComputerUseWindowInventory.accessStatus()
        lastAccess = status
        hostAvailable = status == .ready
        screenPermissionMissing = status == .permissionMissing
        guard status == .ready else {
            windows = []
            selected = nil
            message = status == .permissionMissing ? "Screen Recording required. Open the permissions setup."
                : "Local session is unavailable or secure input is active."
            return
        }
        guard let observed = OWNComputerUseWindowInventory.readOnScreen() else {
            windows = []
            selected = nil
            hostAvailable = false
            message = "Window inventory unavailable. Refresh to retry."
            return
        }
        windows = observed
        if let previous = selected {
            selected = observed.first { previous.identifiesSameWindow(as: $0) }?.validated()
            if selected == nil { message = "Selected window changed or closed. Choose again."; return }
        }
        message = selected != nil ? "Selected, no access granted" : (observed.isEmpty ? "No eligible visible windows." : "Choose or drag an open window.")
    }

    func select(_ target: OWNComputerUseWindowTarget) {
        guard windows.contains(where: { $0.identifiesSameWindow(as: target) }), let current = target.validated() else {
            selected = nil
            message = "Window changed or closed. Refresh to choose again."
            return
        }
        selected = current
        message = "Selected, no access granted"
    }

    func clear() {
        selected = nil
        message = windows.isEmpty ? "Refresh to choose an open window." : "Choose or drag an open window."
    }

    /// The row drag carries only a random, in-process token. No window title,
    /// PID, file, credential or externally transferable target capability.
    func provider(for target: OWNComputerUseWindowTarget) -> NSItemProvider {
        let provider = NSItemProvider()
        guard windows.contains(where: { $0.identifiesSameWindow(as: target) }) else { return provider }
        let token = UUID()
        // A bounded map prevents drag tokens from accumulating indefinitely.
        if dragTargets.count >= 128 { dragTargets.removeAll() }
        dragTargets[token] = target
        let data = Data(token.uuidString.utf8)
        provider.registerDataRepresentation(forTypeIdentifier: OWNComputerUseTargetView.dragType.identifier,
                                            visibility: .ownProcess) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }

    func acceptDrop(_ data: Data) {
        guard data.count == 36, let raw = String(data: data, encoding: .utf8), let token = UUID(uuidString: raw),
              let target = dragTargets.removeValue(forKey: token) else { return }
        select(target)
    }

    /// Call on the currently visible surface and before any later real grant.
    /// No background inventory polling or permission prompting.
    func revalidate() {
        let status = OWNComputerUseWindowInventory.accessStatus()
        if lastAccess != status { refresh(); return }
        guard let previous = selected else { return }
        if previous.validated() == nil {
            selected = nil
            message = "Selected window changed or closed. Choose again."
        }
    }
}

/// Local target chooser alongside the existing permission wizard and the
/// explicit capability/lease approval surface. Direct selection is equivalent
/// to dragging a verified row into the target slot. No arbitrary window drag
/// from another application is inferred from untrusted pasteboard data.
@MainActor
struct OWNComputerUseTargetView: View {
    nonisolated static let dragType = UTType(exportedAs: "com.md.portskiller.window-target", conformingTo: .data)
    let verifiedDeviceID: UUID?
    var onSelection: (OWNComputerUseWindowTarget?) -> Void
    @StateObject private var model: OWNComputerUseTargetModel
    @TargetState private var dropTargeted = false

    init(verifiedDeviceID: UUID? = nil, model: OWNComputerUseTargetModel = .init(),
         onSelection: @escaping (OWNComputerUseWindowTarget?) -> Void = { _ in }) {
        self.verifiedDeviceID = verifiedDeviceID
        self.onSelection = onSelection
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                WorkspaceIconSlot(symbol: "desktopcomputer", size: 30, iconSize: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text("This Mac").font(.system(size: 13, weight: .semibold)).foregroundStyle(WorkspaceStyle.ink)
                    Text(verifiedDeviceID != nil ? "Verified Board device (local windows only)" : "Local host, no remote devices configured")
                        .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button(action: model.refresh) {
                    Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .medium)).frame(width: 28, height: 28)
                }
                .buttonStyle(WorkspaceButton(restingFill: true))
                .help("Refresh available windows")
                .accessibilityLabel("Refresh available windows")
            }
            targetSlot
            Text(model.message).font(.system(size: 11)).foregroundStyle(model.hostAvailable ? WorkspaceStyle.mutedInk : WorkspaceStyle.caution)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("own.computer-use.target-status")
            if !model.windows.isEmpty && model.hostAvailable {
                HStack {
                    Text("Open windows").font(.system(size: 12, weight: .semibold)).foregroundStyle(WorkspaceStyle.inkPrimary)
                    Spacer()
                    Text("\(model.windows.count)").font(.system(size: 11, design: .monospaced)).foregroundStyle(WorkspaceStyle.subtleInk)
                }
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(model.windows) { window in
                        windowRow(window)
                    }
                }
            }
        }
        .task {
            model.refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                model.revalidate()
            }
        }
        .onChange(of: model.selected) { selection in onSelection(selection) }
    }

    private var targetSlot: some View {
        HStack(spacing: 8) {
            WorkspaceIconSlot(symbol: model.selected == nil ? "macwindow" : "checkmark.circle.fill", size: 31,
                              iconSize: 17, tint: model.selected == nil ? WorkspaceStyle.mutedInk : WorkspaceStyle.positive)
            VStack(alignment: .leading, spacing: 3) {
                if let selected = model.selected {
                    Text(verbatim: selected.title).font(.system(size: 12, weight: .medium)).foregroundStyle(WorkspaceStyle.inkPrimary).lineLimit(2)
                    Text(verbatim: selected.applicationName).font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk).lineLimit(1)
                } else {
                    Text("Window target").font(.system(size: 12, weight: .medium)).foregroundStyle(WorkspaceStyle.inkPrimary)
                    Text("Click a window below or drag it here").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if model.selected != nil {
                Button(action: model.clear) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .medium)).frame(width: 27, height: 27)
                }.buttonStyle(WorkspaceButton())
                    .help("Clear window target")
                    .accessibilityLabel("Clear window target")
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(dropTargeted ? WorkspaceStyle.selected : WorkspaceStyle.surfaceWell,
                    in: RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: WorkspaceStyle.wellRadius, style: .continuous)
            .strokeBorder(dropTargeted ? WorkspaceStyle.accentBlue : WorkspaceStyle.hairline,
                          style: StrokeStyle(lineWidth: 1, dash: model.selected == nil ? [4, 4] : [])))
        .contentShape(Rectangle())
        .onDrop(of: [Self.dragType], isTargeted: $dropTargeted) { providers in
            guard model.hostAvailable, providers.count == 1, let provider = providers.first,
                  provider.hasItemConformingToTypeIdentifier(Self.dragType.identifier) else { return false }
            provider.loadDataRepresentation(forTypeIdentifier: Self.dragType.identifier) { data, _ in
                guard let data else { return }
                Task { @MainActor in model.acceptDrop(data) }
            }
            return true
        }
        .accessibilityIdentifier("own.computer-use.target-drop")
    }

    private func windowRow(_ window: OWNComputerUseWindowTarget) -> some View {
        let selected = model.selected?.identifiesSameWindow(as: window) == true
        return Button { model.select(window) } label: {
            HStack(spacing: 8) {
                WorkspaceIconSlot(symbol: "macwindow", size: 26, iconSize: 13)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: window.title).font(.system(size: 12, weight: .medium)).foregroundStyle(WorkspaceStyle.inkPrimary).lineLimit(1)
                    Text(verbatim: window.applicationName).font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: selected ? "checkmark" : "line.3.horizontal")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(selected ? WorkspaceStyle.positive : WorkspaceStyle.subtleInk)
                    .frame(width: 26)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 5).padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceButton(selected: selected))
        .onDrag { model.provider(for: window) }
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityHint("Select this window, or drag it into the target slot. No access is granted.")
    }
}
