import ApplicationServices
import Carbon
import Foundation

/// Owner-selected local capability grant. A wire plan cannot create a lease,
/// choose an app, change target identity, or request a new permission.
struct OWNNativeGUICapabilities: OptionSet, Sendable {
    let rawValue: UInt8
    static let observe = Self(rawValue: 1 << 0)
    static let press = Self(rawValue: 1 << 1)
    static let setText = Self(rawValue: 1 << 2)
    static let all: Self = [.observe, .press, .setText]
}

struct OWNNativeGUILease: Sendable {
    let id: UUID
    let capabilities: OWNNativeGUICapabilities
    let expiresAt: ContinuousClock.Instant
}

enum OWNNativeGUIBrokerFailure: Error, Equatable, LocalizedError, Sendable {
    case invalidGrant, permissionUnavailable, sessionUnavailable, targetUnavailable
    case leaseUnavailable, leaseExpired, busy, userIntervened, interrupted
    case invalidPlan, capabilityDenied, invalidObservation, operationFailed

    var errorDescription: String? {
        switch self {
        case .invalidGrant: "The owner-selected target or capabilities are invalid."
        case .permissionUnavailable: "Accessibility permission is unavailable."
        case .sessionUnavailable: "The console session is unavailable or secure input is active."
        case .targetUnavailable: "The approved target is unavailable."
        case .leaseUnavailable: "The owner-selected lease is unavailable."
        case .leaseExpired: "The owner-selected lease expired."
        case .busy: "Another native GUI operation is in progress."
        case .userIntervened: "Physical user input interrupted native GUI automation."
        case .interrupted: "Native GUI automation was interrupted."
        case .invalidPlan: "The automation plan is invalid."
        case .capabilityDenied: "The requested operation is outside the owner's grant."
        case .invalidObservation: "The observed control scope changed or exceeded its limits."
        case .operationFailed: "The scoped operation failed. Re-observe before any new attempt."
        }
    }
}

@MainActor
protocol OWNNativeGUISessionGate {
    func check() throws
    func physicalActivityStamp() -> [UInt32]
}

/// No event tap, permission prompts, focus changes or idle polling.
@MainActor
struct OWNNativeGUISystemGate: OWNNativeGUISessionGate {
    func check() throws {
        guard AXIsProcessTrusted() else { throw OWNNativeGUIBrokerFailure.permissionUnavailable }
        guard !IsSecureEventInputEnabled(), let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session["kCGSSessionOnConsoleKey"] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true else {
            throw OWNNativeGUIBrokerFailure.sessionUnavailable
        }
    }
    func physicalActivityStamp() -> [UInt32] {
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp,
                                  .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
                                  .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel]
        return types.map { CGEventSource.counterForEventType(.hidSystemState, eventType: $0) }
    }
}

/// Local-only v1 broker. The owner creates the sole target lease by approving
/// an exact PID/bundle/window/control schema. Plan JSON is intentionally
/// target-free and has no way to grant itself a lease. All native calls stay
/// scoped to OWNNativeAXBackend; no screen coordinates, AppleScript or raw input.
/// A cancellation cannot undo a native operation already in progress.
@MainActor
final class OWNNativeGUIBroker {
    struct Approval {
        let pid: pid_t
        let bundleID: String
        let windowTitle: String
        let controls: [String: OWNNativeAXBackend.Control]
        let capabilities: OWNNativeGUICapabilities
        let ttl: Duration
        var allowBackgroundFixture = false
    }

    private struct Grant {
        let lease: OWNNativeGUILease
        let backend: any OWNAutomationBackend
        let controls: [String: OWNNativeAXBackend.Control]
        let activityStamp: [UInt32]
    }
    private struct Operation {
        let id: UUID
        let cancel: () -> Void
    }

    static let shared = OWNNativeGUIBroker()
    private static var exclusiveSlot: UUID?
    static let maximumLease: Duration = .seconds(60)
    static let maximumObservationNodes = 16
    static let maximumObservationBytes = 64 * 1024

    private var grant: Grant?
    private var active: Operation?
    private var grantInProgress: UUID?
    private var interruptGeneration = UUID()
    private var interruption: OWNNativeGUIBrokerFailure?
    private let gate: any OWNNativeGUISessionGate
    private let makeBackend: @MainActor (Approval) throws -> any OWNAutomationBackend

    init() {
        gate = OWNNativeGUISystemGate()
        makeBackend = Self.nativeBackend
    }

    /// Internal fixture seam. Production callers use init() and the exact
    /// native backend; no wire route can inject a backend or gate.
    init(fixtureGate: any OWNNativeGUISessionGate,
         fixtureBackend: @escaping @MainActor (Approval) throws -> any OWNAutomationBackend) {
        gate = fixtureGate
        makeBackend = fixtureBackend
    }

    var selectedLease: OWNNativeGUILease? {
        guard let grant, ContinuousClock.now < grant.lease.expiresAt,
              (try? gate.check()) != nil, gate.physicalActivityStamp() == grant.activityStamp else { return nil }
        return grant.lease
    }

    func grantOwnerSelectedApp(pid: pid_t, expectedBundleID: String, expectedWindowTitle: String,
                               approvedControls: [String: OWNNativeAXBackend.Control],
                               capabilities: OWNNativeGUICapabilities,
                               ttl: Duration = .seconds(30),
                               allowBackgroundFixture: Bool = false) async throws -> OWNNativeGUILease {
        try await grantOwnerSelectedApp(Approval(pid: pid, bundleID: expectedBundleID, windowTitle: expectedWindowTitle,
            controls: approvedControls, capabilities: capabilities, ttl: ttl, allowBackgroundFixture: allowBackgroundFixture))
    }

    func grantOwnerSelectedApp(_ approval: Approval) async throws -> OWNNativeGUILease {
        guard active == nil, grantInProgress == nil, Self.exclusiveSlot == nil else {
            throw OWNNativeGUIBrokerFailure.busy
        }
        guard Self.valid(approval) else { throw OWNNativeGUIBrokerFailure.invalidGrant }
        grant = nil // New owner selection supersedes the previous target even if it fails.
        try gate.check()
        let selection = UUID()
        grantInProgress = selection
        Self.exclusiveSlot = selection
        let generation = interruptGeneration
        defer {
            if grantInProgress == selection { grantInProgress = nil }
            if Self.exclusiveSlot == selection { Self.exclusiveSlot = nil }
        }
        let stamp = gate.physicalActivityStamp()
        let lease = OWNNativeGUILease(id: UUID(), capabilities: approval.capabilities,
                                     expiresAt: ContinuousClock.now + approval.ttl)
        let backend: any OWNAutomationBackend
        do { backend = try makeBackend(approval) }
        catch { throw Self.failure(error) }
        let guarded = ScopeBackend(backend: backend, controls: approval.controls,
                                   capabilities: approval.capabilities) { [self] in
            try Task.checkCancellation()
            guard interruptGeneration == generation, grantInProgress == selection else {
                throw OWNNativeGUIBrokerFailure.interrupted
            }
            try gate.check()
            guard ContinuousClock.now < lease.expiresAt else { throw OWNNativeGUIBrokerFailure.leaseExpired }
            guard gate.physicalActivityStamp() == stamp else { throw OWNNativeGUIBrokerFailure.userIntervened }
        }
        let initial: OWNAutomationSnapshot
        do { initial = try await guarded.observe() }
        catch { throw Self.failure(error) }
        guard !initial.nodes.isEmpty else { throw OWNNativeGUIBrokerFailure.invalidObservation }
        grant = Grant(lease: lease, backend: backend, controls: approval.controls, activityStamp: stamp)
        return lease
    }

    /// An explicit owner action invalidates the lease; future client operations
    /// need a fresh owner grant. Does not force-quit or manipulate another app.
    func revoke() {
        grant = nil
        interrupt()
    }

    /// Stop current operation cooperatively and revoke owner authorization.
    /// Already-dispatched AX actions may finish; no automatic retry.
    func interrupt() {
        grant = nil
        interruptGeneration = UUID()
        if active != nil { interruption = .interrupted; active?.cancel() }
    }

    func observe(leaseID: UUID) async throws -> OWNAutomationSnapshot {
        try await run(leaseID: leaseID, maximum: .seconds(2)) { backend in
            try await backend.observe()
        }
    }

    /// No target identifier is accepted in plan bytes: registry selection
    /// derives solely from the owner-created lease. The report contains counts,
    /// revision and elapsed time, not arbitrary app content.
    func execute(planJSON: Data, leaseID: UUID) async throws -> OWNAutomationReport {
        let plan: OWNAutomationWirePlan
        do { plan = try OWNAutomationPlanWire.decode(planJSON) }
        catch { throw OWNNativeGUIBrokerFailure.invalidPlan }
        guard let current = grant, current.lease.id == leaseID else { throw OWNNativeGUIBrokerFailure.leaseUnavailable }
        for step in plan.steps {
            let selector: OWNAutomationSelector
            switch step {
            case .press(let value), .setText(let value, _), .waitFor(let value),
                 .assertExists(let value), .assertValue(let value, _):
                selector = value
            }
            // Native AX refs are snapshot-local, not reusable cross-request
            // handles. V1 plans address stable owner-approved role+label only.
            guard selector.id == nil, let role = selector.role, let label = selector.label,
                  let control = current.controls.values.first(where: { $0.role == role && $0.label == label }) else {
                throw OWNNativeGUIBrokerFailure.capabilityDenied
            }
            switch step {
            case .press:
                guard current.lease.capabilities.contains(.press), control.allowPress else {
                    throw OWNNativeGUIBrokerFailure.capabilityDenied
                }
            case .setText(_, let text):
                guard current.lease.capabilities.contains(.setText), control.allowSetText, control.allowedText.contains(text) else {
                    throw OWNNativeGUIBrokerFailure.capabilityDenied
                }
            case .assertValue(_, let value):
                guard control.safeValues.contains(value) else { throw OWNNativeGUIBrokerFailure.capabilityDenied }
            default: break
            }
        }
        return try await run(leaseID: leaseID, maximum: plan.timeout) { backend in
            try await OWNAutomationPlanRunner.run(plan.steps, using: backend, timeout: plan.timeout)
        }
    }

    private func run<T: Sendable>(leaseID: UUID, maximum: Duration,
        body: @escaping @MainActor (ScopeBackend) async throws -> T) async throws -> T {
        guard active == nil, grantInProgress == nil, Self.exclusiveSlot == nil else {
            throw OWNNativeGUIBrokerFailure.busy
        }
        guard let current = grant, current.lease.id == leaseID else { throw OWNNativeGUIBrokerFailure.leaseUnavailable }
        guard ContinuousClock.now < current.lease.expiresAt else { grant = nil; throw OWNNativeGUIBrokerFailure.leaseExpired }
        do { try gate.check() } catch { grant = nil; throw Self.failure(error) }
        let stamp = current.activityStamp
        guard gate.physicalActivityStamp() == stamp else {
            grant = nil
            throw OWNNativeGUIBrokerFailure.userIntervened
        }
        let start = ContinuousClock.now
        let deadline = min(current.lease.expiresAt, start + maximum)
        let id = UUID()
        Self.exclusiveSlot = id
        let generation = interruptGeneration
        interruption = nil
        let boundary: @MainActor () throws -> Void = { [self] in
            if let interruption { throw interruption }
            try Task.checkCancellation()
            guard active?.id == id, interruptGeneration == generation,
                  grant?.lease.id == leaseID else { throw OWNNativeGUIBrokerFailure.interrupted }
            guard ContinuousClock.now < current.lease.expiresAt else { throw OWNNativeGUIBrokerFailure.leaseExpired }
            guard ContinuousClock.now < deadline else { throw OWNNativeGUIBrokerFailure.operationFailed }
            try gate.check()
            guard gate.physicalActivityStamp() == stamp else { throw OWNNativeGUIBrokerFailure.userIntervened }
        }
        let backend = ScopeBackend(backend: current.backend, controls: current.controls,
                                   capabilities: current.lease.capabilities, boundary: boundary)
        let task = Task { @MainActor in
            try boundary()
            let result = try await body(backend)
            try boundary()
            return result
        }
        active = Operation(id: id, cancel: { task.cancel() })

        // Only while an operation is active. The monitor catches physical user
        // input/lock/permission changes while AX IPC is awaiting a response.
        let monitor = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                guard let self, self.active?.id == id else { return }
                do { try boundary() } catch {
                    self.interruption = Self.failure(error)
                    if self.interruption == .userIntervened || self.interruption == .sessionUnavailable
                        || self.interruption == .permissionUnavailable || self.interruption == .leaseExpired {
                        self.grant = nil
                    }
                    task.cancel()
                    return
                }
            }
        }
        defer {
            monitor.cancel()
            if active?.id == id { active = nil }
            if Self.exclusiveSlot == id { Self.exclusiveSlot = nil }
            interruption = nil
        }
        do {
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch {
            let failure = interruption ?? Self.failure(error)
            if failure == .userIntervened || failure == .sessionUnavailable || failure == .permissionUnavailable
                || failure == .leaseExpired || failure == .targetUnavailable || failure == .invalidObservation {
                grant = nil
            }
            throw failure
        }
    }

    private static func nativeBackend(_ approval: Approval) throws -> any OWNAutomationBackend {
        try OWNNativeAXBackend(pid: approval.pid, expectedBundleID: approval.bundleID,
            expectedWindowTitle: approval.windowTitle, approvedControls: approval.controls,
            allowBackgroundFixture: approval.allowBackgroundFixture)
    }

    private static func valid(_ approval: Approval) -> Bool {
        guard approval.pid > 0, !approval.bundleID.isEmpty, approval.bundleID.utf8.count <= 256,
              !approval.windowTitle.isEmpty, approval.windowTitle.utf8.count <= 1024,
              approval.ttl > .zero, approval.ttl <= maximumLease,
              approval.capabilities.contains(.observe), approval.capabilities.subtracting(.all).isEmpty,
              !approval.controls.isEmpty, approval.controls.count <= maximumObservationNodes else { return false }
        var descriptors = Set<String>()
        for (id, control) in approval.controls {
            guard !id.isEmpty, id.utf8.count <= 256, !control.role.isEmpty, control.role.utf8.count <= 128,
                  !control.label.isEmpty, control.label.utf8.count <= 512,
                  !unsafe(control.role), !unsafe(control.label),
                  descriptors.insert(control.role + "\u{0}" + control.label).inserted,
                  control.safeValues.count <= 16, control.allowedText.count <= 16,
                  control.safeValues.allSatisfy({ $0.utf8.count <= 1024 }),
                  control.allowedText.allSatisfy({ $0.utf8.count <= 1024 }),
                  !control.allowSetText || (!control.allowedText.isEmpty && !control.safeValues.isEmpty),
                  !control.allowSetText || control.role == "AXTextField" else { return false }
        }
        return true
    }

    private static func unsafe(_ text: String) -> Bool {
        text.localizedCaseInsensitiveContains("secure") || text.localizedCaseInsensitiveContains("password")
    }

    private static func failure(_ error: Error) -> OWNNativeGUIBrokerFailure {
        if let known = error as? OWNNativeGUIBrokerFailure { return known }
        if error is CancellationError { return .interrupted }
        if let ax = error as? OWNNativeAXBackend.Failure {
            switch ax {
            case .permissionUnavailable: return .permissionUnavailable
            case .sessionUnavailable: return .sessionUnavailable
            case .targetUnavailable, .scopeChanged, .invalidApproval: return .targetUnavailable
            case .operationDenied: return .capabilityDenied
            default: return .operationFailed
            }
        }
        return .operationFailed
    }

    /// Adds owner-capability filtering and fresh-boundary checks around the
    /// native backend. Even an inconsistent backend response is not returned.
    @MainActor
    private final class ScopeBackend: OWNAutomationBackend {
        let targetID: String
        let backend: any OWNAutomationBackend
        let controls: [String: OWNNativeAXBackend.Control]
        let capabilities: OWNNativeGUICapabilities
        let boundary: @MainActor () throws -> Void
        private var last: OWNAutomationSnapshot?

        init(backend: any OWNAutomationBackend, controls: [String: OWNNativeAXBackend.Control],
             capabilities: OWNNativeGUICapabilities, boundary: @escaping @MainActor () throws -> Void) {
            self.backend = backend; self.targetID = backend.targetID; self.controls = controls
            self.capabilities = capabilities; self.boundary = boundary
        }

        private func controlFor(_ node: OWNAutomationNode) -> OWNNativeAXBackend.Control? {
            controls.values.first(where: { $0.role == node.role && $0.label == node.label })
        }

        func observe() async throws -> OWNAutomationSnapshot {
            try boundary()
            let snapshot = try await backend.observe()
            try boundary()
            guard !targetID.isEmpty, targetID.utf8.count <= 256, backend.targetID == targetID,
                  snapshot.targetID == targetID, snapshot.nodes.count <= OWNNativeGUIBroker.maximumObservationNodes,
                  Set(snapshot.nodes.map(\.id)).count == snapshot.nodes.count else {
                throw OWNNativeGUIBrokerFailure.invalidObservation
            }
            var bytes = targetID.utf8.count
            var nodes: [OWNAutomationNode] = []
            var descriptors = Set<String>()
            for node in snapshot.nodes {
                guard let control = controlFor(node),
                      descriptors.insert(node.role + "\u{0}" + node.label).inserted,
                      !node.id.isEmpty, node.id.utf8.count <= 256,
                      !OWNNativeGUIBroker.unsafe(node.role), !OWNNativeGUIBroker.unsafe(node.label),
                      Set(node.actions).count == node.actions.count,
                      Set(node.actions).isSubset(of: ["press", "setText"]),
                      node.safeValue.map({ control.safeValues.contains($0) }) ?? true else {
                    throw OWNNativeGUIBrokerFailure.invalidObservation
                }
                let actions = node.actions.filter {
                    $0 == "press" ? capabilities.contains(.press) && control.allowPress
                    : capabilities.contains(.setText) && control.allowSetText
                }
                bytes += node.id.utf8.count + node.role.utf8.count + node.label.utf8.count
                    + (node.safeValue?.utf8.count ?? 0) + actions.reduce(0) { $0 + $1.utf8.count } + 128
                guard bytes <= OWNNativeGUIBroker.maximumObservationBytes else { throw OWNNativeGUIBrokerFailure.invalidObservation }
                nodes.append(.init(id: node.id, role: node.role, label: node.label, enabled: node.enabled,
                                   actions: actions, safeValue: node.safeValue))
            }
            let sanitized = OWNAutomationSnapshot(targetID: targetID, revision: snapshot.revision, nodes: nodes)
            if let last {
                guard sanitized.revision >= last.revision,
                      sanitized.revision != last.revision || sanitized == last else {
                    throw OWNNativeGUIBrokerFailure.invalidObservation
                }
            }
            last = sanitized
            return sanitized
        }

        func perform(_ operation: OWNAutomationOperation, nodeID: String, revision: UInt64) async throws {
            try boundary()
            guard backend.targetID == targetID, let last, last.revision == revision,
                  let node = last.nodes.first(where: { $0.id == nodeID }),
                  node.enabled, node.actions.contains(operation.requiredAction),
                  let control = controlFor(node) else { throw OWNNativeGUIBrokerFailure.capabilityDenied }
            self.last = nil
            switch operation {
            case .press:
                guard capabilities.contains(.press), control.allowPress else { throw OWNNativeGUIBrokerFailure.capabilityDenied }
            case .setText(let text):
                guard capabilities.contains(.setText), control.allowSetText,
                      control.allowedText.contains(text), node.safeValue != nil else {
                    throw OWNNativeGUIBrokerFailure.capabilityDenied
                }
            }
            try boundary()
            try await backend.perform(operation, nodeID: nodeID, revision: revision)
            try boundary()
        }
    }
}
