import AppKit
import ApplicationServices
import Carbon
import Foundation

/// Local, explicitly approved fixture backend. No public MCP routing, system-wide lookup,
/// synthetic events, permission prompts, or arbitrary user-provided AX labels/values.
@MainActor
final class OWNNativeAXBackend: OWNAutomationBackend {
    struct Control: Sendable {
        let label: String
        let role: String
        var allowPress = false
        var allowSetText = false
        var safeValues: Set<String> = []
        var allowedText: Set<String> = []
    }

    enum Failure: Error, LocalizedError, Sendable {
        case targetUnavailable, permissionUnavailable, sessionUnavailable, scopeChanged
        case invalidApproval, budgetExceeded, ambiguousControl, staleElement, operationDenied, axFailure
        case axStatus(operation: String, code: Int32)

        var errorDescription: String? {
            switch self {
            case .targetUnavailable: "Approved fixture process is unavailable."
            case .permissionUnavailable: "Accessibility permission is unavailable."
            case .sessionUnavailable: "Console session is unavailable or secure input is active."
            case .scopeChanged: "Approved fixture window changed."
            case .invalidApproval: "Invalid fixture approval."
            case .budgetExceeded: "Accessibility observation exceeded its bounded budget."
            case .ambiguousControl: "Approved control is not unique."
            case .staleElement: "Accessibility observation is stale."
            case .operationDenied: "Operation not approved for this fixture control."
            case .axFailure: "Accessibility operation was unavailable."
            case .axStatus(let operation, let code): "Accessibility \(operation) failed (code \(code))."
            }
        }
    }

    let targetID = UUID().uuidString
    private let worker: Worker

    init(pid: pid_t, expectedBundleID: String, expectedWindowTitle: String,
         approvedControls: [String: Control], allowBackgroundFixture: Bool = false) throws {
        guard pid > 0, pid != getpid(), !expectedBundleID.isEmpty,
              !expectedWindowTitle.isEmpty, !approvedControls.isEmpty,
              approvedControls.count <= 16,
              approvedControls.allSatisfy({ !$0.key.isEmpty && !$0.value.label.isEmpty
                  && (!$0.value.allowSetText || !$0.value.allowedText.isEmpty)
                  && $0.value.allowedText.allSatisfy { $0.utf8.count <= 1024 }
                  && $0.value.safeValues.allSatisfy { $0.utf8.count <= 1024 } }),
              let identity = ProcessIdentityReader.read(pid: pid), identity.ownerUID == getuid(),
              let app = NSRunningApplication(processIdentifier: pid),
              app.bundleIdentifier == expectedBundleID, !app.isTerminated else {
            throw Failure.invalidApproval
        }
        if allowBackgroundFixture {
            // The only background path is the app's own disposable lab, never an arbitrary target.
            guard expectedBundleID == Bundle.main.bundleIdentifier,
                  let executable = Bundle.main.executableURL?.resolvingSymlinksInPath(),
                  app.executableURL?.resolvingSymlinksInPath() == executable,
                  expectedWindowTitle == "OWN Native Automation Fixture",
                  approvedControls.keys.allSatisfy({ ["own.lab.input", "own.lab.commit", "own.lab.reset", "own.lab.output"].contains($0) })
            else { throw Failure.invalidApproval }
        }
        worker = Worker(pid: pid, bundle: expectedBundleID, title: expectedWindowTitle,
                        identity: identity, controls: approvedControls, targetID: targetID, backgroundFixture: allowBackgroundFixture)
    }

    func observe() async throws -> OWNAutomationSnapshot {
        try await worker.observe()
    }

    func perform(_ operation: OWNAutomationOperation, nodeID: String, revision: UInt64) async throws {
        try await worker.perform(operation, nodeID: nodeID, revision: revision)
    }

    // AX IPC stays on this serialized worker actor, never the main actor.
    private actor Worker {
        struct Located {
            let element: AXUIElement
            let identifier: String
            let node: OWNAutomationNode
        }
        let pid: pid_t
        let bundle: String
        let title: String
        let identity: ProcessIdentity
        let controls: [String: Control]
        let targetID: String
        let backgroundFixture: Bool
        private var approvedWindow: AXUIElement?
        private var revision: UInt64 = 0
        private var handles: [String: Located] = [:]

        init(pid: pid_t, bundle: String, title: String, identity: ProcessIdentity,
             controls: [String: Control], targetID: String, backgroundFixture: Bool) {
            self.pid = pid; self.bundle = bundle; self.title = title
            self.identity = identity; self.controls = controls; self.targetID = targetID
            self.backgroundFixture = backgroundFixture
        }

        func observe() throws -> OWNAutomationSnapshot {
            handles.removeAll()
            let deadline = ContinuousClock.now + .seconds(1)
            let window = try qualifiedWindow(deadline)
            let found = try readTree(window, deadline: deadline)
            _ = try qualifiedWindow(deadline)
            revision &+= 1
            handles = Dictionary(uniqueKeysWithValues: found.map { ($0.node.id, $0) })
            return OWNAutomationSnapshot(targetID: targetID, revision: revision,
                                         nodes: found.map(\.node))
        }

        func perform(_ operation: OWNAutomationOperation, nodeID: String, revision expected: UInt64) throws {
            guard expected == revision, let old = handles[nodeID], old.node.enabled else { throw Failure.staleElement }
            // Single use authorization: even a failed action must be followed by a fresh observation.
            handles.removeAll()
            let deadline = ContinuousClock.now + .seconds(1)
            let window = try qualifiedWindow(deadline)
            let found = try readTree(window, deadline: deadline)
            guard let current = found.first(where: { $0.identifier == old.identifier }),
                  CFEqual(old.element, current.element), current.node.enabled,
                  let control = controls[current.identifier] else { throw Failure.staleElement }
            guard let ownerWindow = try elementAttribute(current.element, kAXWindowAttribute, deadline),
                  CFEqual(ownerWindow, window), CFEqual(window, try qualifiedWindow(deadline)) else {
                throw Failure.scopeChanged
            }
            try checkBudget(deadline)
            try checkSessionAndProcess()
            // AppKit may animate a button press before replying. Keep probes at 25ms,
            // but reserve a single, bounded action timeout inside the same deadline.
            guard ContinuousClock.now + .milliseconds(250) < deadline else { throw Failure.budgetExceeded }
            let actionTimeout = AXUIElementSetMessagingTimeout(current.element, 0.25)
            guard actionTimeout == .success else { throw Failure.axStatus(operation: "action timeout", code: actionTimeout.rawValue) }
            let status: AXError
            switch operation {
            case .press:
                guard control.allowPress, old.node.actions.contains("press"), current.node.actions.contains("press") else { throw Failure.operationDenied }
                status = AXUIElementPerformAction(current.element, kAXPressAction as CFString)
            case .setText(let text):
                guard control.allowSetText, control.allowedText.contains(text),
                      old.node.actions.contains("setText"), current.node.actions.contains("setText") else { throw Failure.operationDenied }
                status = AXUIElementSetAttributeValue(current.element, kAXValueAttribute as CFString, text as CFString)
            }
            guard status == .success else { throw Failure.axStatus(operation: "action", code: status.rawValue) }
        }

        private func checkBudget(_ deadline: ContinuousClock.Instant) throws {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Failure.budgetExceeded }
        }

        private func checkSessionAndProcess() throws {
            guard AXIsProcessTrusted() else { throw Failure.permissionUnavailable }
            guard !IsSecureEventInputEnabled(), let session = CGSessionCopyCurrentDictionary() as? [String: Any],
                  session["kCGSSessionOnConsoleKey"] as? Bool == true,
                  session["CGSSessionScreenIsLocked"] as? Bool != true else { throw Failure.sessionUnavailable }
            guard ProcessIdentityReader.read(pid: pid) == identity,
                  let app = NSRunningApplication(processIdentifier: pid),
                  !app.isTerminated, app.bundleIdentifier == bundle else { throw Failure.targetUnavailable }
        }

        private func qualifiedWindow(_ deadline: ContinuousClock.Instant) throws -> AXUIElement {
            try checkBudget(deadline)
            try checkSessionAndProcess()
            let app = AXUIElementCreateApplication(pid)
            try configure(app)
            let window: AXUIElement
            if backgroundFixture {
                try checkBudget(deadline)
                var count = 0
                guard AXUIElementGetAttributeValueCount(app, kAXWindowsAttribute as CFString, &count) == .success,
                      (1...4).contains(count) else { throw Failure.scopeChanged }
                try checkBudget(deadline)
                var values: CFArray?
                guard AXUIElementCopyAttributeValues(app, kAXWindowsAttribute as CFString, 0, count, &values) == .success,
                      let windows = values as? [AXUIElement], windows.count == count else { throw Failure.scopeChanged }
                var matches: [AXUIElement] = []
                for candidate in windows {
                    try configure(candidate)
                    if try attribute(candidate, kAXTitleAttribute, deadline) as? String == title {
                        matches.append(candidate)
                    }
                }
                guard matches.count == 1, let selected = matches.first else { throw Failure.scopeChanged }
                window = selected
            } else {
                guard let focused = try elementAttribute(app, kAXFocusedWindowAttribute, deadline) else {
                    throw Failure.scopeChanged
                }
                window = focused
            }
            try configure(window)
            guard try attribute(window, kAXRoleAttribute, deadline) as? String == kAXWindowRole,
                  try attribute(window, kAXTitleAttribute, deadline) as? String == title,
                  (try attribute(window, kAXMinimizedAttribute, deadline) as? Bool) != true else {
                throw Failure.scopeChanged
            }
            if let approvedWindow, !CFEqual(approvedWindow, window) { throw Failure.scopeChanged }
            approvedWindow = window
            return window
        }

        private func configure(_ element: AXUIElement) throws {
            var owner: pid_t = 0
            guard AXUIElementGetPid(element, &owner) == .success, owner == pid else {
                throw Failure.scopeChanged
            }
            guard AXUIElementSetMessagingTimeout(element, 0.025) == .success else { throw Failure.axFailure }
        }

        private func attribute(_ element: AXUIElement, _ key: String, _ deadline: ContinuousClock.Instant) throws -> CFTypeRef? {
            try checkBudget(deadline)
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(element, key as CFString, &value)
            if status == .attributeUnsupported || status == .noValue { return nil }
            guard status == .success else { throw Failure.axStatus(operation: "attribute", code: status.rawValue) }
            return value
        }

        private func elementAttribute(_ element: AXUIElement, _ key: String, _ deadline: ContinuousClock.Instant) throws -> AXUIElement? {
            guard let value = try attribute(element, key, deadline), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! AXUIElement)
        }

        private func batch(_ element: AXUIElement, _ keys: [String],
                           _ deadline: ContinuousClock.Instant) throws -> [Any] {
            try checkBudget(deadline)
            var values: CFArray?
            let status = AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &values)
            guard status == .success else { throw Failure.axStatus(operation: "batch", code: status.rawValue) }
            guard let array = values as? [Any], array.count == keys.count else { throw Failure.axFailure }
            // Per-attribute timeout/invalid-element errors are not equivalent to absent optional attributes.
            for case let value as NSObject in array {
                let raw = value as CFTypeRef
                if CFGetTypeID(raw) == AXValueGetTypeID() {
                    let ax = raw as! AXValue
                    if AXValueGetType(ax) == .axError {
                        var error = AXError.success
                        guard AXValueGetValue(ax, .axError, &error) else { throw Failure.axFailure }
                        guard error == .attributeUnsupported || error == .noValue || error == .success else {
                            throw Failure.axStatus(operation: "batch field", code: error.rawValue)
                        }
                    }
                }
            }
            return array
        }

        private func readTree(_ root: AXUIElement, deadline: ContinuousClock.Instant) throws -> [Located] {
            var queue: [(AXUIElement, Int)] = [(root, 0)]
            var visited: [AXUIElement] = []
            var seen = Set<String>()
            var found: [Located] = []
            var index = 0
            while index < queue.count {
                try checkBudget(deadline)
                guard queue.count <= 96 else { throw Failure.budgetExceeded }
                let (node, depth) = queue[index]
                index += 1
                if visited.contains(where: { CFEqual($0, node) }) { continue }
                visited.append(node)
                try configure(node)
                let fields = try batch(node, [kAXRoleAttribute, kAXSubroleAttribute,
                                              kAXIdentifierAttribute, kAXEnabledAttribute], deadline)
                guard let role = fields[0] as? String else { throw Failure.axFailure }
                let subrole = fields[1] as? String ?? ""
                guard !role.localizedCaseInsensitiveContains("secure"),
                      !subrole.localizedCaseInsensitiveContains("secure"),
                      !role.localizedCaseInsensitiveContains("password"),
                      !subrole.localizedCaseInsensitiveContains("password") else { continue }
                if let identifier = fields[2] as? String, let control = controls[identifier] {
                    guard seen.insert(identifier).inserted, role == control.role else { throw Failure.ambiguousControl }
                    let enabled = fields[3] as? Bool == true
                    var actions: [String] = []
                    if enabled && control.allowPress {
                        try checkBudget(deadline)
                        var supported: CFArray?
                        let result = AXUIElementCopyActionNames(node, &supported)
                        guard result == .success else { throw Failure.axStatus(operation: "action names", code: result.rawValue) }
                        if (supported as? [String])?.contains(kAXPressAction) == true { actions.append("press") }
                    }
                    if enabled && control.allowSetText && role == kAXTextFieldRole {
                        try checkBudget(deadline)
                        var writable = DarwinBoolean(false)
                        let result = AXUIElementIsAttributeSettable(node, kAXValueAttribute as CFString, &writable)
                        guard result == .success else { throw Failure.axStatus(operation: "settable", code: result.rawValue) }
                        if writable.boolValue { actions.append("setText") }
                    }
                    var safeValue: String?
                    if !control.safeValues.isEmpty,
                       let value = try attribute(node, kAXValueAttribute, deadline) as? String,
                       control.safeValues.contains(value) {
                        safeValue = value
                    }
                    found.append(Located(element: node, identifier: identifier,
                        node: OWNAutomationNode(id: UUID().uuidString, role: role, label: control.label,
                                               enabled: enabled, actions: actions, safeValue: safeValue)))
                }
                // Bounded array retrieval avoids materialising huge accessibility child collections.
                try checkBudget(deadline)
                var count = 0
                let status = AXUIElementGetAttributeValueCount(node, kAXChildrenAttribute as CFString, &count)
                if status == .attributeUnsupported || status == .noValue { continue }
                guard status == .success else { throw Failure.axStatus(operation: "children count", code: status.rawValue) }
                guard count >= 0 else { throw Failure.axFailure }
                if count == 0 { continue }
                guard depth < 8, count <= 64, count <= 96 - queue.count else { throw Failure.budgetExceeded }
                try checkBudget(deadline)
                var children: CFArray?
                let result = AXUIElementCopyAttributeValues(node, kAXChildrenAttribute as CFString, 0, count, &children)
                guard result == .success else { throw Failure.axStatus(operation: "children", code: result.rawValue) }
                guard let elements = children as? [AXUIElement], elements.count == count else { throw Failure.axFailure }
                queue.append(contentsOf: elements.map { ($0, depth + 1) })
            }
            return found
        }
    }
}
