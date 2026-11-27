import AppKit
import ApplicationServices
import Carbon
import SwiftUI

@MainActor
final class PromptRepeater: ObservableObject {
    @Published var messages = PromptRepeater.defaultMessages
    private static let defaultMessages = """
    Продолжай работу по текущей задаче.
    Возьми следующий незакрытый шаг и сделай его.
    Продолжи с того места, где остановился.
    Доведи начатую правку до рабочего результата.
    Если решение уже понятно, внеси правку.
    Не пересказывай план. Сделай следующий шаг.
    Проверь, что осталось открытым по текущей задаче, и продолжай.
    Закрой ближайший блокер, если это можно сделать без меня.
    Если этот шаг заблокирован, продолжи независимую часть задачи.
    Доработай то, что пока работает только частично.
    Продолжай в текущем объёме, без расширения задачи.
    Если проблема ещё воспроизводится, исправь её у владельца поведения.
    Продолжи в существующем проекте и сохрани чужие правки.
    Возьми ближайшую правку, которую уже можно довести до результата.
    Если работа ещё не закончена, не останавливайся на описании.
    Убери причину сбоя, не подменяй её обходным путём.
    Доведи до состояния, в котором результатом можно пользоваться.
    Если есть уже готовая часть, аккуратно интегрируй её.
    Продолжай по согласованному приоритету.
    Если нашёл причину, переходи к исправлению.
    Заверши текущий кусок, прежде чем брать новый.
    Сделай минимальную правку, которая решает весь сценарий.
    Продолжай по бэклогу с ближайшего готового пункта.
    Если можно продвинуть задачу без дополнительных действий от меня, двигайся дальше.
    Если изменение уже внесено, проверь его там, где им пользуются.
    Продолжай без новых веток и без лишних проверок.
    Если есть параллельная работа, не перетирай её, а возьми следующий независимый шаг.
    Исправь то, что мешает основному действию пользователя.
    Если остался незакрытый крайний случай, добей его.
    Возьми следующий шаг, от которого зависит готовность задачи.
    Если проверка показала сбой, исправь его, а не просто запиши.
    Не закрывай задачу, пока результатом нельзя воспользоваться.
    Продолжай с текущей правки и закончи её в этом же проекте.
    Если всё готово в исходниках, доведи до согласованного места доставки.
    Если задача уже выполнена, не начинай её заново.
    Продолжай работу, пока остаётся конкретный шаг в согласованном объёме.
    """
    @Published private(set) var status = "Off"
    @Published private(set) var active = false
    @Published private(set) var nextSend: Date?
    var onChange: (() -> Void)?

    private struct Target {
        let app: NSRunningApplication
        let window: AXUIElement
        let field: AXUIElement
        let windowTitle: String?
        let documentURL: URL?
    }

    private var target: Target?
    enum Suspension: Hashable { case systemSleep, screenSleep, inactiveSession }
    private var suspensions = Set<Suspension>()
    private var choosing = false
    private var generation = 0
    private var mouseMonitor: Any?
    private var globalEscape: Any?
    private var localEscape: Any?
    private var scheduled: Task<Void, Never>?
    private var captureTimeout: Task<Void, Never>?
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
        captureTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            if self?.choosing == true { self?.stop("Field selection timed out.") }
        }
        return true
    }

    func stop(_ reason: String = "Off") {
        generation &+= 1
        scheduled?.cancel()
        scheduled = nil
        captureTimeout?.cancel()
        captureTimeout = nil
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
        scheduled?.cancel()
        let attempt = generation
        scheduled = Task { [weak self] in
            // Browser accessibility can settle a few run loops after mouse-up.
            for _ in 0..<4 {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                guard let self, self.choosing, self.generation == attempt else { return }
                guard let target = self.targetAtClick(point) else { continue }
                guard self.text(in: target.field) == "" else {
                    self.status = "Empty the field and click it again. Escape cancels."
                    return
                }
                self.choosing = false
                self.captureTimeout?.cancel()
                self.captureTimeout = nil
                if let monitor = self.mouseMonitor { NSEvent.removeMonitor(monitor) }
                self.mouseMonitor = nil
                self.target = target
                self.status = target.app.localizedName ?? "Selected app"
                self.schedule()
                return
            }
            self?.status = "No editable field found. Click inside the message box again."
        }
    }

    private func targetAtClick(_ point: CGPoint) -> Target? {
        guard let context = frontContext() else { return nil }
        let system = AXUIElementCreateSystemWide()
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) != .success {
            hit = nil
        }
        if let hit, pid(of: hit) != context.app.processIdentifier { return nil }
        let focus = focusedElement(in: context.ax, pid: context.app.processIdentifier)
        if let focus, isTextField(focus),
           (hit.map { contains(field: focus, startingAt: $0) } == true || frame(of: focus)?.contains(point) == true) {
            return target(context, field: focus)
        }
        // WebKit/Electron can report the web area as app focus while the actual
        // composer underneath reports AXFocused. Walk only the clicked branch.
        var candidate = hit
        for _ in 0..<12 {
            guard let current = candidate else { break }
            if isTextField(current), attribute(current, kAXFocusedAttribute) as? Bool == true,
               let focus, contains(field: focus, startingAt: current) {
                return target(context, field: current)
            }
            candidate = element(current, kAXParentAttribute)
        }
        return nil
    }

    func setSuspended(_ reason: Suspension, _ suspended: Bool) {
        let wasPaused = !suspensions.isEmpty
        if suspended { suspensions.insert(reason) } else { suspensions.remove(reason) }
        guard active, wasPaused != !suspensions.isEmpty else { return }
        if !suspensions.isEmpty {
            guard target != nil else {
                stop("Field selection ended when the session became inactive.")
                return
            }
            generation &+= 1
            scheduled?.cancel()
            scheduled = nil
            nextSend = nil
            status = "Paused · Mac or display asleep"
        } else {
            status = "Waiting for the original field"
            schedule()
        }
    }

    private func waitForUnlockedSession() {
        generation &+= 1
        scheduled?.cancel()
        scheduled = nil
        nextSend = nil
        status = "Paused · Waiting for an unlocked session"
        schedule()
    }

    private var inputSessionAvailable: Bool {
        guard suspensions.isEmpty, !IsSecureEventInputEnabled(),
              let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session["kCGSSessionOnConsoleKey"] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true else { return false }
        return true
    }

    private func schedule() {
        guard suspensions.isEmpty else { return }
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
              !target.app.isTerminated else {
            stop("The target closed or macOS permissions changed.")
            return
        }
        guard inputSessionAvailable else {
            waitForUnlockedSession()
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
        let mode: TextInsertion
        if isWritable(target.field, kAXValueAttribute) {
            mode = .value
        } else if isWritable(target.field, kAXSelectedTextAttribute) {
            mode = .selection
        } else {
            mode = .keyboard
        }
        let attempt = generation
        scheduled = Task { [weak self] in
            var written = ""
            var remainder = prompt[...]
            while !remainder.isEmpty {
                guard !Task.isCancelled, let self, self.active, self.generation == attempt else { return }
                guard self.inputSessionAvailable else { self.waitForUnlockedSession(); return }
                guard self.canContinueTyping(target, expecting: written) else {
                    self.stop("The field changed. Nothing was sent.")
                    return
                }
                let chunk = String(remainder.prefix(4))
                remainder = remainder.dropFirst(chunk.count)
                let expected = written + chunk
                guard self.insert(chunk, fullText: expected, mode: mode, at: target) else {
                    self.stop("The app rejected the text. No Return was sent.")
                    return
                }
                written = expected
                do { try await Task.sleep(for: .milliseconds(130)) } catch { return }
            }
            guard !Task.isCancelled, let self, self.active, self.generation == attempt else { return }
            guard self.inputSessionAvailable else { self.waitForUnlockedSession(); return }
            guard self.canContinueTyping(target, expecting: prompt) else {
                self.stop("Stopped before Return. Check the selected field for an unsent draft.")
                return
            }
            self.submit(prompt, name: name, target: target, keyDown: keyDown, keyUp: keyUp)
        }
    }

    private enum TextInsertion { case value, selection, keyboard }

    private func canContinueTyping(_ target: Target, expecting text: String) -> Bool {
        inputSessionAvailable && CGPreflightListenEventAccess() && CGPreflightPostEventAccess()
            && matches(target) && self.text(in: target.field) == text
    }

    private func insert(_ chunk: String, fullText: String, mode: TextInsertion, at target: Target) -> Bool {
        switch mode {
        case .value:
            return AXUIElementSetAttributeValue(target.field, kAXValueAttribute as CFString, fullText as CFString) == .success
        case .selection:
            return AXUIElementSetAttributeValue(target.field, kAXSelectedTextAttribute as CFString, chunk as CFString) == .success
        case .keyboard:
            guard let insert = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                  let end = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else { return false }
            let units = Array(chunk.utf16)
            units.withUnsafeBufferPointer {
                insert.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress)
                end.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress)
            }
            insert.flags = []
            end.flags = []
            insert.postToPid(target.app.processIdentifier)
            end.postToPid(target.app.processIdentifier)
            return true
        }
    }

    private func submit(_ prompt: String, name: String, target: Target, keyDown: CGEvent, keyUp: CGEvent) {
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
            guard self.inputSessionAvailable else { self.waitForUnlockedSession(); return }
            guard self.matches(target), self.text(in: target.field) == "" else {
                self.stop("Return did not clear the field, or focus changed. Check the app before restarting.")
                return
            }
            self.status = name
            self.schedule()
        }
    }

    private typealias Context = (app: NSRunningApplication, ax: AXUIElement, window: AXUIElement)

    private func matches(_ target: Target) -> Bool {
        guard let context = frontContext(), context.app == target.app, CFEqual(context.window, target.window),
              isTextField(target.field), let focus = focusedElement(in: context.ax, pid: context.app.processIdentifier) else { return false }
        let rootedFocus = CFEqual(focus, target.field)
            || (attribute(target.field, kAXFocusedAttribute) as? Bool == true && contains(field: focus, startingAt: target.field))
        return rootedFocus && (attribute(context.window, kAXTitleAttribute) as? String) == target.windowTitle
            && documentURL(above: target.field) == target.documentURL
    }

    private func frontContext() -> Context? {
        guard inputSessionAvailable, let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != NSRunningApplication.current.processIdentifier,
              app.activationPolicy == .regular else { return nil }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.2)
        guard let window = element(ax, kAXFocusedWindowAttribute) else { return nil }
        return (app, ax, window)
    }

    private func focusedElement(in app: AXUIElement, pid applicationPID: pid_t) -> AXUIElement? {
        if let systemFocus = element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute),
           pid(of: systemFocus) == applicationPID, isTextField(systemFocus) { return systemFocus }
        return element(app, kAXFocusedUIElementAttribute)
    }

    private func target(_ context: Context, field: AXUIElement) -> Target? {
        guard pid(of: field) == context.app.processIdentifier else { return nil }
        return Target(app: context.app, window: context.window, field: field,
                      windowTitle: attribute(context.window, kAXTitleAttribute) as? String,
                      documentURL: documentURL(above: field))
    }

    private func isTextField(_ field: AXUIElement) -> Bool {
        guard let role = attribute(field, kAXRoleAttribute) as? String, role == kAXTextFieldRole || role == kAXTextAreaRole,
              !((attribute(field, kAXSubroleAttribute) as? String)?.localizedCaseInsensitiveContains("secure") ?? false),
              (attribute(field, kAXEnabledAttribute) as? Bool) != false else { return false }
        return true
    }

    private func isWritable(_ field: AXUIElement, _ name: String) -> Bool {
        var writable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(field, name as CFString, &writable) == .success && writable.boolValue
    }

    private func pid(of field: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(field, &pid) == .success ? pid : nil
    }

    private func frame(of field: AXUIElement) -> CGRect? {
        guard let position = attribute(field, kAXPositionAttribute), let size = attribute(field, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return nil }
        return CGRect(origin: origin, size: dimensions)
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
        let value = attribute(field, kAXValueAttribute)
        if let text = value as? String { return text }
        if let text = value as? NSAttributedString { return text.string }
        return (attribute(field, kAXNumberOfCharactersAttribute) as? Int) == 0 ? "" : nil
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
