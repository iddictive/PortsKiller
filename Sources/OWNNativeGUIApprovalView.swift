import AppKit
import ApplicationServices
import Combine
import SwiftUI

/// This screen owns only a disposable copy of OWN's AppKit lab. It never
/// enumerates user apps or requests TCC permissions. The target and controls
/// shown here come from scoped, real AX observation of that specific child.
@MainActor
final class OWNNativeGUIApprovalModel: ObservableObject {
    struct Control: Identifiable, Equatable {
        let id: String
        let role: String
        let label: String
        let actions: [String]
        let enabled: Bool
    }
    enum Status: Equatable {
        case empty, preparing, ready, active, ended, blocked(String)
        var title: String {
            switch self {
            case .empty: "Not selected"
            case .preparing: "Preparing fixture"
            case .ready: "Awaiting owner approval"
            case .active: "Lease active"
            case .ended: "Lease ended. Grant again"
            case .blocked(let reason): reason
            }
        }
    }

    @Published private(set) var status: Status = .empty
    @Published private(set) var controls: [Control] = []
    @Published private(set) var fixturePID: pid_t?
    @Published private(set) var leaseSeconds = 0
    @Published private(set) var observed: [OWNAutomationNode] = []
    @Published private(set) var result: String?
    @Published private(set) var busy = false
    @Published var selectedIDs: Set<String> = []
    @Published var allowPress = false
    @Published var allowSetText = false
    @Published var ttlSeconds = 15

    let fixtureTitle = OWNAutomationLabFixture.title
    private let broker: OWNNativeGUIBroker
    private var process: Process?
    private var identity: ProcessIdentity?
    private var ownLease: OWNNativeGUILease?
    private var generation = UUID()
    private var countdown: Task<Void, Never>?

    init(broker: OWNNativeGUIBroker = .shared) { self.broker = broker }

    var canGrant: Bool {
        !busy && ownLease == nil && process?.isRunning == true
            && !selectedIDs.isEmpty && !selectedControls.isEmpty
    }
    var canProof: Bool {
        canGrant && allowPress && allowSetText
            && selectedIDs.isSuperset(of: [OWNAutomationLabFixture.inputID, OWNAutomationLabFixture.commitID,
                                           OWNAutomationLabFixture.outputID])
            && selectedControls[OWNAutomationLabFixture.inputID]?.allowSetText == true
            && selectedControls[OWNAutomationLabFixture.commitID]?.allowPress == true
    }
    var hasLease: Bool { ownLease != nil }
    var canPress: Bool {
        controls.contains { selectedIDs.contains($0.id) && $0.enabled && $0.actions.contains("press") }
    }
    var canSetText: Bool {
        controls.contains { selectedIDs.contains($0.id) && $0.enabled && $0.actions.contains("setText") }
    }
    var accessibilityAvailable: Bool { AXIsProcessTrusted() }

    private static var fixtureControls: [String: OWNNativeAXBackend.Control] {
        [
            OWNAutomationLabFixture.inputID: .init(label: "Input", role: "AXTextField", allowSetText: true,
                safeValues: ["", OWNAutomationLabFixture.text], allowedText: [OWNAutomationLabFixture.text]),
            OWNAutomationLabFixture.commitID: .init(label: "Commit", role: "AXButton", allowPress: true),
            OWNAutomationLabFixture.resetID: .init(label: "Reset", role: "AXButton", allowPress: true),
            OWNAutomationLabFixture.outputID: .init(label: "Output", role: "AXStaticText",
                safeValues: ["", OWNAutomationLabFixture.committed, "Committed: "])
        ]
    }

    // Inventory metadata only: no AXValue reads, even on our own lab.
    static var inventoryApproval: [String: OWNNativeAXBackend.Control] {
        fixtureControls.mapValues { control in
            var scoped = control
            scoped.safeValues = []
            return scoped
        }
    }

    static func inventory(from snapshot: OWNAutomationSnapshot) throws -> [Control] {
        var ids = Set<String>()
        let approved = fixtureControls
        var result: [Control] = []
        for node in snapshot.nodes {
            guard node.safeValue == nil,
                  let match = approved.first(where: { $0.value.label == node.label && $0.value.role == node.role }),
                  ids.insert(match.key).inserted,
                  Set(node.actions).isSubset(of: ["press", "setText"]),
                  node.actions.count == Set(node.actions).count,
                  !node.actions.contains("press") || match.value.allowPress,
                  !node.actions.contains("setText") || match.value.allowSetText else {
                throw OWNNativeGUIBrokerFailure.invalidObservation
            }
            result.append(.init(id: match.key, role: node.role, label: node.label, actions: node.actions, enabled: node.enabled))
        }
        guard !result.isEmpty else { throw OWNNativeGUIBrokerFailure.invalidObservation }
        return result.sorted { $0.id < $1.id }
    }

    private var selectedControls: [String: OWNNativeAXBackend.Control] {
        Self.approvedSelection(inventory: controls, selectedIDs: selectedIDs,
                               press: allowPress, setText: allowSetText)
    }

    static func approvedSelection(inventory: [Control], selectedIDs: Set<String>,
                                  press: Bool, setText: Bool) -> [String: OWNNativeAXBackend.Control] {
        var result: [String: OWNNativeAXBackend.Control] = [:]
        for item in inventory where selectedIDs.contains(item.id) {
            guard var control = fixtureControls[item.id], control.role == item.role, control.label == item.label else { continue }
            control.allowPress = press && item.enabled && item.actions.contains("press") && control.allowPress
            control.allowSetText = setText && item.enabled && item.actions.contains("setText") && control.allowSetText
            if !control.allowSetText { control.allowedText = [] }
            result[item.id] = control
        }
        return result
    }

    func prepareFixture() async {
        guard !busy, process == nil else { return }
        resetControls()
        do { try OWNNativeGUISystemGate().check() }
        catch { status = .blocked(Self.safeMessage(error)); return }
        guard let executable = Bundle.main.executableURL, let bundle = Bundle.main.bundleIdentifier else {
            status = .blocked("A bundled OWN app is required.")
            return
        }
        busy = true
        status = .preparing
        let ticket = UUID()
        generation = ticket
        defer { if generation == ticket { busy = false } }
        let child = Process()
        child.executableURL = executable
        child.arguments = ["--native-automation-fixture"]
        child.terminationHandler = { [weak self] exited in
            let exitedID = ObjectIdentifier(exited)
            Task { @MainActor [weak self] in
                guard let self, let current = self.process, ObjectIdentifier(current) == exitedID else { return }
                self.fixtureDidExit()
            }
        }
        do { try child.run() } catch {
            status = .blocked("Could not launch the disposable fixture.")
            return
        }
        process = child
        identity = ProcessIdentityReader.read(pid: child.processIdentifier)
        fixturePID = child.processIdentifier
        let deadline = ContinuousClock.now + .seconds(5)
        var failure: Error = OWNNativeGUIBrokerFailure.targetUnavailable
        while generation == ticket, child.isRunning, ContinuousClock.now < deadline, !Task.isCancelled {
            do {
                try OWNNativeGUISystemGate().check()
                if identity == nil { identity = ProcessIdentityReader.read(pid: child.processIdentifier) }
                guard let identity, ProcessIdentityReader.read(pid: child.processIdentifier) == identity else {
                    throw OWNNativeGUIBrokerFailure.targetUnavailable
                }
                let backend = try OWNNativeAXBackend(pid: child.processIdentifier, expectedBundleID: bundle,
                    expectedWindowTitle: fixtureTitle, approvedControls: Self.inventoryApproval,
                    allowBackgroundFixture: true)
                let found = try await Self.inventory(from: backend.observe())
                guard generation == ticket, !Task.isCancelled else { return }
                controls = found
                status = .ready
                return
            } catch {
                failure = error
                if error as? OWNNativeGUIBrokerFailure == .permissionUnavailable
                    || error as? OWNNativeGUIBrokerFailure == .sessionUnavailable { break }
                do { try await Task.sleep(for: .milliseconds(50)) } catch { break }
            }
        }
        if generation == ticket {
            closeProcess()
            status = .blocked(Self.safeMessage(failure))
        }
    }

    func chooseAll(_ choose: Bool) {
        guard !busy, ownLease == nil else { return }
        selectedIDs = choose ? Set(controls.map(\.id)) : []
        if !canPress { allowPress = false }
        if !canSetText { allowSetText = false }
    }

    func choose(_ id: String, selected: Bool) {
        guard !busy, ownLease == nil, controls.contains(where: { $0.id == id }) else { return }
        if selected { selectedIDs.insert(id) } else { selectedIDs.remove(id) }
        if !canPress { allowPress = false }
        if !canSetText { allowSetText = false }
    }

    /// The button grants and observes in one explicit owner action. A second
    /// physical click after approval intentionally invalidates the HID lease.
    func grantAndInspect() async { await grantAndRun(proof: false) }
    func grantAndProof() async { await grantAndRun(proof: true) }

    private func grantAndRun(proof: Bool) async {
        guard canGrant, !proof || canProof else { return }
        guard let child = process, let identity, ProcessIdentityReader.read(pid: child.processIdentifier) == identity,
              let bundle = Bundle.main.bundleIdentifier else {
            status = .blocked("The selected fixture is no longer available.")
            closeProcess()
            resetControls()
            return
        }
        let chosen = selectedControls
        var capabilities: OWNNativeGUICapabilities = [.observe]
        if chosen.values.contains(where: \.allowPress) { capabilities.insert(.press) }
        if chosen.values.contains(where: \.allowSetText) { capabilities.insert(.setText) }
        busy = true
        observed = []
        result = nil
        let ticket = UUID()
        generation = ticket
        defer { if generation == ticket { busy = false } }
        do {
            let lease = try await broker.grantOwnerSelectedApp(pid: child.processIdentifier, expectedBundleID: bundle,
                expectedWindowTitle: fixtureTitle, approvedControls: chosen, capabilities: capabilities,
                ttl: .seconds(min(60, max(5, ttlSeconds))), allowBackgroundFixture: true)
            guard generation == ticket, !Task.isCancelled else {
                if broker.selectedLease?.id == lease.id { broker.revoke() }
                return
            }
            ownLease = lease
            status = .active
            leaseSeconds = min(60, max(5, ttlSeconds))
            startCountdown(lease)
            if proof {
                let report = try await broker.execute(planJSON: Self.proofPlan, leaseID: lease.id)
                let snapshot = try await broker.observe(leaseID: lease.id)
                guard generation == ticket, !Task.isCancelled else { return }
                guard snapshot.nodes.first(where: { $0.label == "Output" })?.safeValue == OWNAutomationLabFixture.committed else {
                    throw OWNNativeGUIBrokerFailure.operationFailed
                }
                observed = snapshot.nodes
                result = "\(report.completedSteps) steps, \(report.performedActions) native actions, \(Int(report.elapsedMilliseconds.rounded())) ms"
            } else {
                let snapshot = try await broker.observe(leaseID: lease.id)
                guard generation == ticket, !Task.isCancelled else { return }
                observed = snapshot.nodes
                result = "\(snapshot.nodes.count) approved controls observed"
            }
        } catch {
            guard generation == ticket else { return }
            clearLease(revoke: true)
            status = .blocked(Self.safeMessage(error))
        }
    }

    static let proofPlan = Data(#"{"version":1,"timeout_ms":3000,"steps":[{"op":"setText","selector":{"role":"AXTextField","label":"Input"},"text":"fixture text"},{"op":"press","selector":{"role":"AXButton","label":"Commit"}},{"op":"assertValue","selector":{"role":"AXStaticText","label":"Output"},"value":"Committed: fixture text"}]}"#.utf8)

    private func startCountdown(_ lease: OWNNativeGUILease) {
        countdown?.cancel()
        countdown = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.ownLease?.id == lease.id else { return }
                let remaining = ContinuousClock.now.duration(to: lease.expiresAt).components
                guard remaining.seconds >= 0, self.broker.selectedLease?.id == lease.id else {
                    self.clearLease(revoke: false)
                    self.status = .ended
                    return
                }
                self.leaseSeconds = Int(remaining.seconds) + (remaining.attoseconds > 0 ? 1 : 0)
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
        }
    }

    /// Explicit owner stop: current operation is cancelled, grant revoked.
    func interrupt() {
        if status == .preparing { closeFixture(); return }
        generation = UUID()
        if ownLease != nil || busy { broker.interrupt() }
        clearLease(revoke: false)
        busy = false
        status = process?.isRunning == true ? .ended : .empty
    }

    func closeFixture() {
        generation = UUID()
        if ownLease != nil || (busy && status != .preparing) { broker.interrupt() }
        clearLease(revoke: false)
        closeProcess()
        resetControls()
        busy = false
        status = .empty
    }

    private func fixtureDidExit() {
        generation = UUID()
        if ownLease != nil || (busy && status != .preparing) { broker.interrupt() }
        clearLease(revoke: false)
        process = nil
        identity = nil
        fixturePID = nil
        resetControls()
        busy = false
        status = .blocked("The disposable fixture closed. Select it again.")
    }

    private func clearLease(revoke: Bool) {
        if revoke, let lease = ownLease, broker.selectedLease?.id == lease.id { broker.revoke() }
        ownLease = nil
        countdown?.cancel()
        countdown = nil
        leaseSeconds = 0
    }

    private func closeProcess() {
        if let child = process, child.isRunning, let identity,
           ProcessIdentityReader.read(pid: child.processIdentifier) == identity {
            child.terminate() // Only the direct disposable child with its pinned process start identity.
        }
        process = nil
        identity = nil
        fixturePID = nil
    }

    private func resetControls() {
        controls = []; observed = []; selectedIDs = []
        allowPress = false; allowSetText = false; result = nil
    }
    private static func safeMessage(_ error: Error) -> String {
        if let failure = error as? OWNNativeGUIBrokerFailure { return failure.localizedDescription }
        if let failure = error as? OWNNativeAXBackend.Failure { return failure.localizedDescription }
        return "Fixture operation could not complete."
    }
}

/// Inline workspace control. The owning workspace supplies the scroll view.
/// No external app picker, arbitrary command box, or connected-client route.
@MainActor
struct OWNNativeGUIApprovalView: View {
    @StateObject private var model: OWNNativeGUIApprovalModel
    init(model: OWNNativeGUIApprovalModel = OWNNativeGUIApprovalModel()) {
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                WorkspaceIconSlot(symbol: "macwindow")
                VStack(alignment: .leading, spacing: 3) {
                    Text("Native GUI: test fixture")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.inkPrimary)
                    Text(model.status.title)
                        .font(.system(size: 11))
                        .foregroundStyle(model.status == .active ? WorkspaceStyle.positive : WorkspaceStyle.mutedInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if model.fixturePID == nil {
                    Button {
                        Task { await model.prepareFixture() }
                    } label: {
                        Label("Select fixture", systemImage: "plus.rectangle.on.rectangle")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 8).frame(height: 28)
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true))
                    .disabled(model.busy)
                } else {
                    Button { model.closeFixture() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceButton())
                    .help("Close disposable fixture and revoke access")
                    .accessibilityLabel("Close fixture")
                }
            }
            if !model.accessibilityAvailable && model.fixturePID == nil {
                Text("Accessibility permission is required. Enable it in System Settings to test.")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.caution)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let pid = model.fixturePID {
                Text("\(model.fixtureTitle), PID \(pid)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .lineLimit(1)
                if !model.controls.isEmpty { approval }
            }
            if let result = model.result {
                WorkspaceSeparator()
                Text(result)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                ForEach(model.observed, id: \.id) { node in
                    HStack(spacing: 10) {
                        Text(node.label).font(.system(size: 12))
                        Spacer(minLength: 4)
                        Text(node.safeValue ?? (node.enabled ? "Available" : "Unavailable"))
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(1)
                    }
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                }
            }
        }
        .onDisappear { model.closeFixture() }
    }

    private var approval: some View {
        VStack(alignment: .leading, spacing: 8) {
            WorkspaceSeparator()
            HStack {
                Text("Approved controls")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Spacer(minLength: 0)
                Button(model.selectedIDs.count == model.controls.count ? "Clear" : "Select all") {
                    model.chooseAll(model.selectedIDs.count != model.controls.count)
                }
                .buttonStyle(.borderless)
                .disabled(model.busy || model.hasLease)
            }
            ForEach(model.controls) { control in
                Toggle(isOn: Binding(get: { model.selectedIDs.contains(control.id) },
                                     set: { model.choose(control.id, selected: $0) })) {
                    HStack(spacing: 6) {
                        Text(control.label)
                            .font(.system(size: 12, weight: .medium))
                        Spacer(minLength: 6)
                        Text(control.role)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(WorkspaceStyle.mutedInk)
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(model.busy || model.hasLease)
            }
            HStack(spacing: 10) {
                Toggle("Observe", isOn: .constant(true))
                    .toggleStyle(.checkbox)
                    .disabled(true)
                Toggle("Press", isOn: $model.allowPress)
                    .toggleStyle(.checkbox)
                    .disabled(model.busy || model.hasLease || !model.canPress)
                Toggle("Set text", isOn: $model.allowSetText)
                    .toggleStyle(.checkbox)
                    .disabled(model.busy || model.hasLease || !model.canSetText)
                Spacer(minLength: 0)
                Picker("Lease", selection: $model.ttlSeconds) {
                    Text("5 s").tag(5)
                    Text("15 s").tag(15)
                    Text("30 s").tag(30)
                    Text("60 s").tag(60)
                }
                .pickerStyle(.menu)
                .fixedSize()
                .disabled(model.busy || model.hasLease)
            }
            .font(.system(size: 11))
            if model.hasLease {
                HStack(spacing: 8) {
                    Text("\(model.leaseSeconds)s remaining")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(WorkspaceStyle.positive)
                    Spacer(minLength: 0)
                    Button("Revoke") { model.interrupt() }
                        .buttonStyle(WorkspaceButton(destructive: true))
                }
            } else if model.busy {
                HStack {
                    ProgressView().controlSize(.small)
                    Spacer()
                    Button("Interrupt") { model.interrupt() }
                        .buttonStyle(.borderless)
                }
            } else {
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    Button {
                        Task { await model.grantAndInspect() }
                    } label: {
                        Text("Grant & inspect")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 10).frame(height: 28)
                    }
                    .buttonStyle(WorkspaceButton(restingFill: true))
                    .disabled(!model.canGrant)
                    Button {
                        Task { await model.grantAndProof() }
                    } label: {
                        Text("Grant & run proof")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 10).frame(height: 28)
                    }
                    .buttonStyle(WorkspacePrimaryButton())
                    .disabled(!model.canProof)
                    .help("Sets the fixture input, presses Commit, and verifies its output.")
                }
            }
            Text("Physical keyboard or pointer activity revokes the lease. No other app is accessible.")
                .font(.system(size: 11))
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
