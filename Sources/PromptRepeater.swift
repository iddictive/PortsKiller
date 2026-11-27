import AppKit
import ApplicationServices
import Carbon
import SwiftUI

@MainActor
final class PromptRepeater: ObservableObject {
    @Published var messages = "Continue working on the current task.\nTake the next unfinished step."
    @Published private(set) var status = "Off"
    @Published private(set) var active = false
    @Published private(set) var nextSend: Date?
    var onChange: (() -> Void)?

    private struct Target {
        let app: NSRunningApplication
        let window: AXUIElement
        let field: AXUIElement
        let windowTitle: String
        let documentURL: URL?
    }

    private var target: Target?
    private var choosing = false
    private var generation = 0
    private var mouseMonitor: Any?
    private var globalEscape: Any?
    private var localEscape: Any?
    private var scheduled: Task<Void, Never>?
    private var pool: [String] = []
    private var last: String?

    var canStart: Bool { !messageLines.isEmpty }
    private var messageLines: [String] {
        Array(Set(messages.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.utf16.count <= 1_000 && !$0.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } }))
    }

    @discardableResult
    func arm() -> Bool {
        stop()
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else {
            status = "Allow PortsKiller in Privacy & Security → Accessibility, then try again."
            return false
        }
        guard CGPreflightListenEventAccess() || CGRequestListenEventAccess() else {
            status = "Allow PortsKiller in Privacy & Security → Input Monitoring for Escape, then try again."
            return false
        }
        guard CGPreflightPostEventAccess() else {
            status = "macOS has not allowed PortsKiller to send keystrokes."
            return false
        }
        pool = messageLines
        guard !pool.isEmpty else { return false }
        globalEscape = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { self?.stop() }
        }
        localEscape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.active, event.keyCode == 53 else { return event }
            self.stop()
            return nil
        }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            guard let self, let point = event.cgEvent?.location else { return }
            self.pick(at: point)
        }
        guard globalEscape != nil, localEscape != nil, mouseMonitor != nil else {
            stop("macOS did not start input monitoring.")
            return false
        }
        active = true
        choosing = true
        status = "Click an empty message field. Escape cancels."
        onChange?()
        // Do not leave a capture armed for an unrelated click minutes later.
        scheduled = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            if self?.choosing == true { self?.stop("Field selection timed out.") }
        }
        return true
    }

    func stop(_ reason: String = "Off") {
        generation &+= 1
        scheduled?.cancel()
        scheduled = nil
        for monitor in [mouseMonitor, globalEscape, localEscape].compactMap({ $0 }) {
            NSEvent.removeMonitor(monitor)
        }
        mouseMonitor = nil
        globalEscape = nil
        localEscape = nil
        choosing = false
        active = false
        target = nil
        nextSend = nil
        pool = []
        last = nil
        status = reason
        onChange?()
    }

    private func pick(at point: CGPoint) {
        guard choosing else { return }
        choosing = false
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        scheduled?.cancel()
        let attempt = generation
        scheduled = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard let self, self.active, self.generation == attempt else { return }
            let system = AXUIElementCreateSystemWide()
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
                  let hit, let target = self.focusedTarget(),
                  self.contains(field: target.field, startingAt: hit), self.text(in: target.field) == "" else {
                self.stop("That field is not an empty, supported text field. Nothing was sent.")
                return
            }
            self.target = target
            self.status = target.app.localizedName ?? "Selected app"
            self.schedule()
        }
    }

    private func schedule() {
        let delay = Int.random(in: 300...1_800)
        nextSend = Date().addingTimeInterval(Double(delay))
        scheduled = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.fire()
        }
    }

    private func fire() {
        guard active, let target else { return }
        guard AXIsProcessTrusted(), CGPreflightListenEventAccess(), CGPreflightPostEventAccess(),
              !IsSecureEventInputEnabled(), !target.app.isTerminated else {
            stop("The target closed, secure input started, or macOS permissions changed.")
            return
        }
        let name = target.app.localizedName ?? "Selected app"
        guard matches(target), text(in: target.field) == "" else {
            status = "Skipped · \(name) was not focused or already had text"
            schedule()
            return
        }
        guard let prompt = (pool.count > 1 ? pool.filter { $0 != last } : pool).randomElement(),
              let keyDown = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: false) else {
            stop("Could not prepare the message.")
            return
        }
        guard AXUIElementSetAttributeValue(target.field, kAXValueAttribute as CFString, prompt as CFString) == .success,
              matches(target), text(in: target.field) == prompt, !IsSecureEventInputEnabled() else {
            stop("Stopped before Return. Check the selected field for an unsent draft.")
            return
        }
        // Send to the selected process only, never to the session-wide keyboard.
        keyDown.flags = []
        keyUp.flags = []
        keyDown.postToPid(target.app.processIdentifier)
        keyUp.postToPid(target.app.processIdentifier)
        last = prompt
        let attempt = generation
        scheduled = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self, self.active, self.generation == attempt else { return }
            guard self.matches(target), self.text(in: target.field) == "" else {
                self.stop("Return did not clear the field, or focus changed. Check the app before restarting.")
                return
            }
            self.status = name
            self.schedule()
        }
    }

    private func matches(_ target: Target) -> Bool {
        guard let current = focusedTarget(), current.app == target.app else { return false }
        return CFEqual(current.window, target.window) && CFEqual(current.field, target.field)
            && current.windowTitle == target.windowTitle && current.documentURL == target.documentURL
    }

    private func focusedTarget() -> Target? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != NSRunningApplication.current.processIdentifier,
              app.activationPolicy == .regular else { return nil }
        let accessibilityApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(accessibilityApp, 0.2)
        guard let field = element(accessibilityApp, kAXFocusedUIElementAttribute),
              let window = element(accessibilityApp, kAXFocusedWindowAttribute),
              let role = attribute(field, kAXRoleAttribute) as? String,
              role == kAXTextFieldRole || role == kAXTextAreaRole,
              !((attribute(field, kAXSubroleAttribute) as? String)?.localizedCaseInsensitiveContains("secure") ?? false),
              (attribute(field, kAXEnabledAttribute) as? Bool) != false else { return nil }
        var writable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(field, kAXValueAttribute as CFString, &writable) == .success,
              writable.boolValue else { return nil }
        guard let title = attribute(window, kAXTitleAttribute) as? String else { return nil }
        return Target(app: app, window: window, field: field, windowTitle: title, documentURL: documentURL(above: field))
    }

    private func documentURL(above field: AXUIElement) -> URL? {
        var candidate: AXUIElement? = field
        for _ in 0..<16 {
            guard let current = candidate else { break }
            if let url = attribute(current, kAXURLAttribute) as? URL { return url }
            candidate = element(current, kAXParentAttribute)
        }
        return nil
    }

    private func contains(field: AXUIElement, startingAt hit: AXUIElement) -> Bool {
        var candidate: AXUIElement? = hit
        for _ in 0..<12 {
            guard let current = candidate else { break }
            if CFEqual(current, field) { return true }
            candidate = element(current, kAXParentAttribute)
        }
        return false
    }

    private func text(in field: AXUIElement) -> String? {
        attribute(field, kAXValueAttribute) as? String
    }

    private func attribute(_ node: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func element(_ node: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(node, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}

struct PromptRepeaterView: View {
    @ObservedObject var repeater: PromptRepeater
    let onPick: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("One message per line").font(.headline)
            TextEditor(text: $repeater.messages)
                .font(.body)
                .padding(5)
                .scrollContentBackground(.hidden)
                .background(WorkspaceStyle.control, in: RoundedRectangle(cornerRadius: WorkspaceStyle.controlRadius))
                .accessibilityLabel("Messages to repeat")
                .disabled(repeater.active)
            Text("Every 5–30 minutes at random. Choose a field where Return sends. Escape stops.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(repeater.status).font(.callout)
                    if let nextSend = repeater.nextSend {
                        Text("Next check at \(nextSend.formatted(date: .omitted, time: .shortened))").font(.caption)
                    }
                }
                Spacer()
                if repeater.active {
                    Button("Stop") { repeater.stop() }.keyboardShortcut(.cancelAction)
                } else {
                    Button("Choose field", action: onPick)
                        .disabled(!repeater.canStart)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(16)
    }
}
