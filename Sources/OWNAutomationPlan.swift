import Foundation

/// An opaque, snapshot-local handle to a node. Values are omitted unless an
/// owner-selected backend explicitly classifies that field as safe to expose.
struct OWNAutomationNode: Equatable, Sendable {
    let id: String
    let role: String
    let label: String
    let enabled: Bool
    let actions: [String]
    var safeValue: String? = nil
}

struct OWNAutomationSnapshot: Equatable, Sendable {
    let targetID: String
    let revision: UInt64
    let nodes: [OWNAutomationNode]
}

enum OWNAutomationOperation: Equatable, Sendable {
    case press
    case setText(String)

    var requiredAction: String {
        switch self {
        case .press: "press"
        case .setText: "setText"
        }
    }
}

/// The owner chooses a scoped backend before running a plan; a plan cannot
/// switch targets, launch apps, execute code, or grant itself permissions.
/// Implementations must bound each backend call, revalidate target identity
/// and node/revision immediately before mutation, and never retry uncertain writes.
@MainActor
protocol OWNAutomationBackend: AnyObject {
    var targetID: String { get }
    func observe() async throws -> OWNAutomationSnapshot
    func perform(_ operation: OWNAutomationOperation, nodeID: String, revision: UInt64) async throws
}

struct OWNAutomationSelector: Equatable, Sendable {
    var id: String? = nil
    var role: String? = nil
    var label: String? = nil

    fileprivate var valid: Bool {
        let parts = [id, role, label].compactMap { $0 }
        return (id != nil || (role != nil && label != nil))
            && parts.allSatisfy { !$0.isEmpty && $0.utf8.count <= 1_024 }
    }

    fileprivate func matches(_ node: OWNAutomationNode) -> Bool {
        (id == nil || id == node.id)
            && (role == nil || role == node.role)
            && (label == nil || label == node.label)
    }
}

enum OWNAutomationStep: Equatable, Sendable {
    case press(OWNAutomationSelector)
    case setText(OWNAutomationSelector, String)
    case waitFor(OWNAutomationSelector)
    case assertExists(OWNAutomationSelector)
    case assertValue(OWNAutomationSelector, String)

    fileprivate var selector: OWNAutomationSelector {
        switch self {
        case .press(let selector), .setText(let selector, _),
             .waitFor(let selector), .assertExists(let selector),
             .assertValue(let selector, _): selector
        }
    }

    fileprivate var valid: Bool {
        guard selector.valid else { return false }
        switch self {
        case .setText(_, let text), .assertValue(_, let text):
            return text.utf8.count <= 4_096
        default: return true
        }
    }
}

enum OWNAutomationPlanError: Error, Equatable {
    case invalidPlan
    case invalidTarget
    case targetChanged
    case planInProgress
    case invalidSnapshot
    case staleSnapshot
    case missingNode(step: Int)
    case ambiguousNode(step: Int)
    case disabledNode(step: Int)
    case unsupportedAction(step: Int)
    case unsafeValue(step: Int)
    case assertionFailed(step: Int)
    case timedOut
}

/// No screenshot, raw text, secrets, or node labels are included in the report.
struct OWNAutomationReport: Equatable, Sendable {
    let completedSteps: Int
    let observationCount: Int
    let performedActions: Int
    let finalRevision: UInt64
    let elapsedMilliseconds: Double
}

@MainActor
enum OWNAutomationPlanRunner {
    static let maximumSteps = 20
    static let maximumTimeout: Duration = .seconds(30)
    // The main actor can re-enter when a plan is waiting; prevent a second plan
    // from mutating the same owner-selected target while the first is suspended.
    private static var activeTargets = Set<String>()

    static func run(
        _ steps: [OWNAutomationStep],
        using backend: any OWNAutomationBackend,
        timeout: Duration = .seconds(5)
    ) async throws -> OWNAutomationReport {
        guard !steps.isEmpty, steps.count <= maximumSteps,
              timeout > .zero, timeout <= maximumTimeout,
              steps.allSatisfy(\.valid) else {
            throw OWNAutomationPlanError.invalidPlan
        }

        let target = backend.targetID
        guard !target.isEmpty else { throw OWNAutomationPlanError.invalidTarget }
        guard activeTargets.insert(target).inserted else { throw OWNAutomationPlanError.planInProgress }
        defer { activeTargets.remove(target) }

        let clock = ContinuousClock()
        let start = clock.now
        let deadline = start.advanced(by: timeout)
        var previous: OWNAutomationSnapshot?
        var observations = 0
        var actions = 0

        func checkBoundary() throws {
            try Task.checkCancellation()
            guard clock.now < deadline else { throw OWNAutomationPlanError.timedOut }
            guard backend.targetID == target else { throw OWNAutomationPlanError.targetChanged }
        }

        func observe() async throws -> OWNAutomationSnapshot {
            try checkBoundary()
            let snapshot = try await backend.observe()
            try checkBoundary()
            guard snapshot.targetID == target else { throw OWNAutomationPlanError.targetChanged }
            guard snapshot.nodes.count <= 10_000,
                  snapshot.nodes.allSatisfy({ !$0.id.isEmpty }),
                  Set(snapshot.nodes.map(\.id)).count == snapshot.nodes.count else {
                throw OWNAutomationPlanError.invalidSnapshot
            }
            if let previous {
                guard snapshot.revision >= previous.revision,
                      snapshot.revision != previous.revision || snapshot == previous else {
                    throw OWNAutomationPlanError.staleSnapshot
                }
            }
            previous = snapshot
            observations += 1
            return snapshot
        }

        for (offset, step) in steps.enumerated() {
            let index = offset + 1
            var snapshot = try await observe()
            var match: OWNAutomationNode?
            while true {
                let matches = snapshot.nodes.filter { step.selector.matches($0) }
                guard matches.count <= 1 else { throw OWNAutomationPlanError.ambiguousNode(step: index) }
                if let node = matches.first {
                    match = node
                    break
                }
                guard case .waitFor = step else { throw OWNAutomationPlanError.missingNode(step: index) }
                // Poll only an observational condition, never repeat a mutation.
                try await clock.sleep(until: min(deadline, clock.now.advanced(by: .milliseconds(25))))
                snapshot = try await observe()
            }
            guard let node = match else { throw OWNAutomationPlanError.missingNode(step: index) }
            let operation: OWNAutomationOperation
            switch step {
            case .waitFor, .assertExists:
                continue
            case .assertValue(_, let expected):
                guard let value = node.safeValue else { throw OWNAutomationPlanError.unsafeValue(step: index) }
                guard value == expected else { throw OWNAutomationPlanError.assertionFailed(step: index) }
                continue
            case .press:
                operation = .press
            case .setText(_, let value):
                guard node.safeValue != nil else { throw OWNAutomationPlanError.unsafeValue(step: index) }
                operation = .setText(value)
            }
            guard node.enabled else { throw OWNAutomationPlanError.disabledNode(step: index) }
            guard node.actions.contains(operation.requiredAction) else {
                throw OWNAutomationPlanError.unsupportedAction(step: index)
            }
            try checkBoundary()
            try await backend.perform(operation, nodeID: node.id, revision: snapshot.revision)
            actions += 1
            try checkBoundary()
        }

        let final = try await observe()
        let elapsed = start.duration(to: clock.now).components
        return OWNAutomationReport(
            completedSteps: steps.count,
            observationCount: observations,
            performedActions: actions,
            finalRevision: final.revision,
            elapsedMilliseconds: Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
        )
    }
}
