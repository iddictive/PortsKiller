import AppKit
import Combine
import SwiftUI

@MainActor
final class UtilityWindows: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    let model = AppModel()
    private let promptRepeater = PromptRepeater()
    private var promptWindow: NSWindow?
    private let showAgentsAtLaunch: Bool
    private let showBridgeAtLaunch: Bool
    private let bridgeModel = GeminiBridgeModel.shared
    private var bridgeStatusSubscription: AnyCancellable?
    private var bridgePollTask: Task<Void, Never>?
    private var statusItem: NSStatusItem?
    private var statusView: StatusLabel?
    private var quickAppsPopover: NSPopover?
    private var quickAppsFocus: QuickAppsFocus?
    private var quickAppsKeyMonitor: Any?
    private weak var quickAppsPreviousWindow: NSWindow?
    private var quickAppsPreviousApplication: NSRunningApplication?
    private var restoreFocusAfterQuickApps = false
    private var closingQuickApps = false
    private var quickAppsHandoff: (() -> Void)?
    private weak var lastUsedWindow: NSWindow?
    private var trackingWindowChooser = false
    private var subscription: AnyCancellable?
    private var languageSubscription: AnyCancellable?
    private var promptStatusSubscription: AnyCancellable?
    private var mainWindow: NSWindow?
    private var projectWindow: NSWindow?

    init(showAgentsAtLaunch: Bool = false, showBridgeAtLaunch: Bool = false) {
        self.showAgentsAtLaunch = showAgentsAtLaunch
        self.showBridgeAtLaunch = showBridgeAtLaunch
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        promptRepeater.onChange = { [weak self] in self?.updateStatus() }
        promptStatusSubscription = promptRepeater.$status.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateStatus() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(promptSessionChanged(_:)), name: name, object: nil)
        }
        bridgeStatusSubscription = bridgeModel.$snapshot.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateStatus() }
        }
        bridgePollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.bridgeModel.refresh()
                if let state = self?.bridgeModel.snapshot {
                    await OWNWakeSupervisor.shared.tick(serviceRunning: state.isCanonicalInstallation && state.serviceLoaded && state.serviceIdentityVerified && state.listenerVerified == true && state.localIdentityVerified)
                }
                try? await Task.sleep(for: .seconds(20))
            }
        }
        updateStatus()
        rebuildMainMenu()
        subscription = model.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.updateStatus() }
        }
        languageSubscription = OWNLocalizer.shared.$revision.sink { [weak self] _ in
            DispatchQueue.main.async { self?.refreshLocalizedChrome() }
        }
        if showBridgeAtLaunch {
            model.navigate(to: .geminiBridge)
            showProcesses()
        } else if showAgentsAtLaunch {
            model.navigate(to: .agents)
            showProcesses()
        }
    }

    private func updateStatus() {
        guard let button = statusItem?.button else { return }
        let root = MenuBarIcon(
            resources: model.systemResources,
            metric: model.menuBarMetric,
            hasWarning: model.unknownProcessCount > 0,
            recovery: model.sessionRecoverySnapshot,
            repeatingPrompts: promptRepeater.active,
            anomalyCount: model.graphSnapshot.anomalyCount,
            activePortCount: model.graphSnapshot.allPortsCount,
            hasCriticalAnomaly: model.graphSnapshot.hasCriticalAnomaly,
            bridgeStatus: bridgeMenuStatus
        )
        let label = statusView ?? StatusLabel(rootView: root)
        label.rootView = root
        if statusView == nil { button.addSubview(label); statusView = label }
        let contentWidth = ceil(label.fittingSize.width)
        let width = max(NSStatusBar.system.thickness, contentWidth + 10)
        statusItem?.length = width
        label.frame = NSRect(x: (width - contentWidth) / 2, y: 0, width: contentWidth, height: button.bounds.height)
        var summary = ["OWN"]
        if let cpu = model.systemResources.cpuPercent {
            summary.append(String(format: "CPU %.0f%%", cpu))
        }
        summary.append(String(format: "RAM %.0f%%", model.systemResources.memoryPercent))
        if let swap = model.systemResources.swap, swap.isActive {
            let used = ByteCountFormatter.string(fromByteCount: Int64(clamping: swap.usedBytes), countStyle: .memory)
            summary.append("Swap \(used)")
        }
        if model.graphSnapshot.allPortsCount > 0 {
            summary.append("\(model.graphSnapshot.allPortsCount) ports")
        }
        if model.graphSnapshot.anomalyCount > 0 {
            summary.append("\(model.graphSnapshot.anomalyCount) signals")
        }
        if let bridgeMenuStatus { summary.append(bridgeMenuStatus.label) }
        button.toolTip = promptRepeater.active
            ? "OWN — \(promptRepeater.status) — Escape to stop"
            : summary.joined(separator: "  ·  ")
    }

    private var bridgeMenuStatus: BridgeMenuStatus? { bridgeModel.menuStatus }

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        let wantsContextMenu = event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)
        if wantsContextMenu {
            if quickAppsPopover?.isShown == true {
                dismissQuickApps(restoreFocus: false)
            }
            showStatusContextMenu()
        } else {
            showQuickApps()
        }
    }

    private func rebuildMainMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        let prompts = appMenu.addItem(withTitle: L("Repeat Prompts…"), action: #selector(showPromptRepeater), keyEquivalent: "")
        prompts.target = self
        appMenu.addItem(withTitle: L("Quit OWN"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        let windowItem = NSMenuItem(title: L("Window"), action: nil, keyEquivalent: "")
        let windowMenu = NSMenu(title: L("Window"))
        windowMenu.addItem(withTitle: L("Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: L("Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: L("Open Board"), action: #selector(showBoard), keyEquivalent: "").target = self
        windowMenu.addItem(withTitle: L("Open Repeat Prompts"), action: #selector(showPromptRepeater), keyEquivalent: "").target = self
        windowItem.submenu = windowMenu
        menu.addItem(windowItem)
        NSApp.mainMenu = menu
        NSApp.windowsMenu = windowMenu
    }

    private func refreshLocalizedChrome() {
        rebuildMainMenu()
        projectWindow?.title = L("Add Project")
        promptWindow?.title = L("Repeat Prompts")
        updateStatus()
    }

    private func showStatusContextMenu() {
        guard !trackingWindowChooser, let button = statusItem?.button else { return }
        trackingWindowChooser = true
        defer { trackingWindowChooser = false }
        let menu = NSMenu()
        menu.appearance = NSAppearance(named: .darkAqua)

        let openItem = menu.addItem(withTitle: L("Open OWN"), action: #selector(showProcessesFromStatusMenu), keyEquivalent: "")
        openItem.target = self
        menu.addItem(.separator())

        let routes: [(String, Selector, String)] = [
            (L("Board"), #selector(showProcessesFromStatusMenu), "1"),
            (L("Giga-Chat"), #selector(openChatFromStatusMenu), "2"),
            (L("Sessions"), #selector(openRunsFromStatusMenu), "3"),
            (L("Federation"), #selector(openFederationFromStatusMenu), "4"),
            (L("Projects"), #selector(openProjectsFromStatusMenu), "5"),
            (L("Cloud & Bridge"), #selector(openBridgeFromStatusMenu), "6"),
        ]
        for (title, selector, key) in routes {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: key)
            item.target = self
        }

        menu.addItem(.separator())
        let languageItem = NSMenuItem(title: "\(L("Language")): \(OWNLocalizer.shared.currentLanguageOption.nativeName)", action: nil, keyEquivalent: "")
        let languageMenu = NSMenu(title: L("Language"))
        let installedLanguages = OWNLocalizer.shared.availableLanguages.filter { $0.status == .source || $0.status == .installed }
        for option in installedLanguages {
            let item = languageMenu.addItem(withTitle: option.nativeName, action: #selector(selectLanguageFromStatusMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.code
            item.state = option.code == OWNLocalizer.shared.targetLanguageCode ? .on : .off
        }
        languageMenu.addItem(.separator())
        let moreLanguages = languageMenu.addItem(withTitle: L("Settings…"), action: #selector(openSettingsFromStatusMenu), keyEquivalent: "")
        moreLanguages.target = self
        languageItem.submenu = languageMenu
        menu.addItem(languageItem)

        let promptsItem = menu.addItem(withTitle: L("Repeat Prompts…"), action: #selector(showPromptsFromStatusMenu), keyEquivalent: "")
        promptsItem.target = self
        let settingsItem = menu.addItem(withTitle: L("Settings…"), action: #selector(openSettingsFromStatusMenu), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Quit OWN"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let y = button.isFlipped ? button.bounds.maxY : button.bounds.minY
        menu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: y), in: button)
    }

    @objc private func selectLanguageFromStatusMenu(_ sender: NSMenuItem) {
        guard let code = sender.representedObject as? String else { return }
        OWNLocalizer.shared.selectLanguage(code)
    }

    private func openDestinationFromStatusMenu(_ destination: WorkspaceDestination) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.model.navigate(to: destination)
            self.revealProcesses(fromStatusItem: true)
        }
    }

    @objc private func openChatFromStatusMenu() { openDestinationFromStatusMenu(.chat) }
    @objc private func openFederationFromStatusMenu() { openDestinationFromStatusMenu(.federation) }
    @objc private func openProjectsFromStatusMenu() { openDestinationFromStatusMenu(.projects) }
    @objc private func openRunsFromStatusMenu() { openDestinationFromStatusMenu(.runs) }
    @objc private func openAgentsFromStatusMenu() { openDestinationFromStatusMenu(.agents) }
    @objc private func openDevFromStatusMenu() { openDestinationFromStatusMenu(.dev) }
    @objc private func openPortsFromStatusMenu() { openDestinationFromStatusMenu(.ports) }
    @objc private func openActivityFromStatusMenu() { openDestinationFromStatusMenu(.activity) }
    @objc private func openOperationsFromStatusMenu() { openDestinationFromStatusMenu(.operations) }
    @objc private func openSpendingFromStatusMenu() { openDestinationFromStatusMenu(.spending) }
    @objc private func openBridgeFromStatusMenu() { openDestinationFromStatusMenu(.geminiBridge) }
    @objc private func openSettingsFromStatusMenu() { openDestinationFromStatusMenu(.settings) }

    @objc private func showProcessesFromStatusMenu() { openDestinationFromStatusMenu(.board) }

    @objc private func showPromptsFromStatusMenu() {
        DispatchQueue.main.async { [weak self] in self?.revealPromptRepeater(fromStatusItem: true) }
    }

    private func showQuickApps() {
        guard let button = statusItem?.button, button.window?.isVisible == true else { return }
        if let quickAppsPopover, quickAppsPopover.isShown || closingQuickApps {
            dismissQuickApps(restoreFocus: true)
            return
        }
        let previousApp = NSWorkspace.shared.frontmostApplication
        quickAppsPreviousApplication = previousApp?.processIdentifier != NSRunningApplication.current.processIdentifier
            ? previousApp : nil
        quickAppsPreviousWindow = quickAppsPreviousApplication == nil ? NSApp.keyWindow : nil
        restoreFocusAfterQuickApps = false
        closingQuickApps = false
        quickAppsHandoff = nil

        let panel = NSPopover()
        let focus = QuickAppsFocus()
        let visibleHeight = button.window?.screen?.visibleFrame.height
        let maxBodyHeight = min(QuickAppsView.maxBodyHeight, max(52, (visibleHeight ?? 700) - QuickAppsView.maxChromeHeight))
        panel.delegate = self
        panel.behavior = .transient
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let host = NSHostingController(rootView: QuickAppsView(
            model: model,
            focusRequest: focus,
            maximumBodyHeight: maxBodyHeight,
            onSizeChange: { [weak self, weak panel] size in
                guard let self, let panel else { return }
                self.updateQuickAppsSize(panel, to: size)
            },
            onOpenWorkspace: { [weak self] in self?.showProcesses() },
            onOpenPrompts: { [weak self] in self?.showPromptRepeater() },
            onOpenBridge: { [weak self] in
                guard let self else { return }
                self.model.navigate(to: .geminiBridge)
                self.showProcesses()
            },
            onClose: { [weak self] in self?.dismissQuickApps(restoreFocus: true) }
        ))
        // The SwiftUI view owns its intrinsic size; AppKit owns screen placement.
        host.sizingOptions = []
        panel.contentViewController = host
        let size = host.sizeThatFits(in: NSSize(width: QuickAppsView.width, height: maxBodyHeight + QuickAppsView.maxChromeHeight))
        panel.contentSize = NSSize(width: QuickAppsView.width, height: ceil(size.height))

        quickAppsPopover = panel
        quickAppsFocus = focus
        NSApp.activate(ignoringOtherApps: true)
        panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        panel.contentViewController?.view.window?.makeKey()
        if panel.isShown {
            installQuickAppsKeyboardMonitor()
        } else {
            clearQuickAppsState()
        }
    }

    private func updateQuickAppsSize(_ panel: NSPopover, to size: NSSize) {
        guard quickAppsPopover === panel, panel.isShown, !closingQuickApps,
              size.width > 0, size.height > 0, panel.contentSize != size else { return }
        // Keep the native entrance/exit transition, not a second animation for
        // every keystroke or when an app exits from the list.
        let animated = panel.animates
        panel.animates = false
        panel.contentSize = size
        panel.animates = animated
    }

    private func installQuickAppsKeyboardMonitor() {
        quickAppsKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.quickAppsPopover, panel.isShown,
                  let window = panel.contentViewController?.view.window, event.window === window else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if event.keyCode == 53 && modifiers.isEmpty { // Escape
                // First Escape belongs to an active IME candidate composition.
                if let editor = window.firstResponder as? NSTextView, editor.hasMarkedText() { return event }
                self.dismissQuickApps(restoreFocus: true)
                return nil
            }
            if modifiers == .command && event.charactersIgnoringModifiers?.lowercased() == "f" {
                self.quickAppsFocus?.focusSearch()
                return nil
            }
            return event
        }
    }

    private func dismissQuickApps(restoreFocus: Bool) {
        guard let panel = quickAppsPopover, panel.isShown else { return }
        if closingQuickApps {
            if !restoreFocus { restoreFocusAfterQuickApps = false }
            return
        }
        restoreFocusAfterQuickApps = restoreFocus
        closingQuickApps = true
        panel.performClose(nil)
    }

    func popoverDidShow(_ notification: Notification) {
        guard let panel = notification.object as? NSPopover, panel === quickAppsPopover, !closingQuickApps else { return }
        panel.contentViewController?.view.window?.makeKey()
        quickAppsFocus?.focusSearch()
    }

    func popoverDidClose(_ notification: Notification) {
        guard let panel = notification.object as? NSPopover, panel === quickAppsPopover else { return }
        let shouldRestore = restoreFocusAfterQuickApps
        let previousWindow = quickAppsPreviousWindow
        let previousApplication = quickAppsPreviousApplication
        let handoff = quickAppsHandoff
        clearQuickAppsState()
        if let handoff { handoff(); return }
        guard shouldRestore, NSApp.isActive else { return }
        if let previousWindow, previousWindow.isVisible, !previousWindow.isMiniaturized {
            previousWindow.makeKey()
        } else if let previousApplication, !previousApplication.isTerminated {
            _ = previousApplication.activate(options: [])
        }
    }

    private func clearQuickAppsState() {
        if let monitor = quickAppsKeyMonitor { NSEvent.removeMonitor(monitor) }
        quickAppsKeyMonitor = nil
        quickAppsPopover = nil
        quickAppsFocus = nil
        quickAppsPreviousWindow = nil
        quickAppsPreviousApplication = nil
        restoreFocusAfterQuickApps = false
        closingQuickApps = false
        quickAppsHandoff = nil
    }

    private func afterQuickAppsClose(_ action: @escaping () -> Void) {
        guard let panel = quickAppsPopover, panel.isShown || closingQuickApps else {
            action()
            return
        }
        quickAppsHandoff = action
        dismissQuickApps(restoreFocus: false)
        restoreFocusAfterQuickApps = false
    }

    @objc private func showBoard() {
        model.navigate(to: .board)
        showProcesses()
    }

    @objc private func showProcesses() {
        afterQuickAppsClose { [weak self] in self?.revealProcesses() }
    }

    private func revealProcesses(fromStatusItem: Bool = false) {
        if let mainWindow {
            reveal(mainWindow, fromStatusItem: fromStatusItem)
            return
        }
        let content = MenuContentView(addProjectAction: { [weak self] process in self?.showProject(process) })
            .environmentObject(model)
        let window = makeWindow("OWN", role: .processes, frameName: "PortsKiller.PortsKiller", content: content)
        mainWindow = window
        reveal(window, fromStatusItem: fromStatusItem)
        // A fresh workspace opens for viewing, not editing. Native Tab and
        // explicit shortcuts still focus real controls; reopening keeps focus.
        window.makeFirstResponder(nil)
    }

    private func showProject(_ process: DevProcess? = nil) {
        if let projectWindow, projectWindow.isVisible {
            reveal(projectWindow)
            return
        }
        let content = AddProjectView(process: process) { [weak self] in self?.projectWindow?.close() }
            .environmentObject(model)
        projectWindow = makeWindow("Add Project", role: .project, content: content)
        reveal(projectWindow!)
    }

    @objc private func promptSessionChanged(_ notification: Notification) {
        switch notification.name {
        case NSWorkspace.willSleepNotification: promptRepeater.setSuspended(.systemSleep, true)
        case NSWorkspace.didWakeNotification: promptRepeater.setSuspended(.systemSleep, false)
        case NSWorkspace.screensDidSleepNotification: promptRepeater.setSuspended(.screenSleep, true)
        case NSWorkspace.screensDidWakeNotification: promptRepeater.setSuspended(.screenSleep, false)
        case NSWorkspace.sessionDidResignActiveNotification: promptRepeater.setSuspended(.inactiveSession, true)
        case NSWorkspace.sessionDidBecomeActiveNotification: promptRepeater.setSuspended(.inactiveSession, false)
        default: break
        }
    }

    @objc private func showPromptRepeater() {
        afterQuickAppsClose { [weak self] in self?.revealPromptRepeater() }
    }

    private func revealPromptRepeater(fromStatusItem: Bool = false) {
        if let promptWindow {
            reveal(promptWindow, fromStatusItem: fromStatusItem)
            return
        }
        let window = makeWindow("Repeat Prompts", role: .prompts, content: PromptRepeaterView(repeater: promptRepeater) { [weak self] in
            if self?.promptRepeater.arm() == true { self?.promptWindow?.close() }
        })
        promptWindow = window
        reveal(window, fromStatusItem: fromStatusItem)
    }

    private func makeWindow<Content: View>(_ title: String, role: UtilityPanelSize, frameName: String? = nil, content: Content) -> NSWindow {
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        let defaultSize: CGSize = {
            guard let visible = NSScreen.main?.visibleFrame else { return role.initialSize }
            let content = NSWindow.contentRect(forFrameRect: visible.insetBy(dx: 12, dy: 12), styleMask: style).size
            return CGSize(width: min(role.initialSize.width, max(role.minimumSize.width, content.width)),
                          height: min(role.initialSize.height, max(role.minimumSize.height, content.height)))
        }()
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: defaultSize),
                              styleMask: style,
                              backing: .buffered, defer: false)
        window.title = title
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.delegate = self
        let host = NSHostingView(rootView: content)
        if role == .processes {
            // Keep AppKit's controls, title (for accessibility) and drag behavior.
            // Only the rail reserves space for the controls, not the whole window.
            window.styleMask.insert(.fullSizeContentView)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.titleVisibility = .hidden
            window.titlebarSeparatorStyle = .none
            window.titlebarAppearsTransparent = true
            let material = NSVisualEffectView(frame: NSRect(origin: .zero, size: defaultSize))
            material.blendingMode = .behindWindow
            material.material = .underWindowBackground
            material.state = .active
            window.contentView = material
            let veil = MaterialVeilHost(rootView: WindowMaterialVeil())
            veil.frame = material.bounds
            veil.autoresizingMask = [.width, .height]
            material.addSubview(veil)
            material.addSubview(host)
            host.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                host.topAnchor.constraint(equalTo: material.topAnchor),
                host.leadingAnchor.constraint(equalTo: material.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: material.trailingAnchor),
                host.bottomAnchor.constraint(equalTo: material.bottomAnchor),
            ])
        } else {
            window.contentView = host
        }
        window.contentMinSize = role.minimumSize
        window.setContentSize(defaultSize)
        window.center()
        let savedFrame = frameName ?? "PortsKiller.\(title)"
        window.setFrameAutosaveName(savedFrame)
        window.setFrameUsingName(savedFrame)
        return window
    }

    private var managedWindows: [NSWindow] {
        [mainWindow, projectWindow, promptWindow].compactMap { $0 }
    }

    private func preferredWindow() -> NSWindow? {
        let available = managedWindows.filter { $0.isVisible || $0.isMiniaturized }
        if let lastUsedWindow, available.contains(where: { $0 === lastUsedWindow }) { return lastUsedWindow }
        return NSApp.orderedWindows.first { candidate in available.contains { $0 === candidate } }
            ?? available.first
    }

    private func reveal(_ window: NSWindow, fromStatusItem: Bool = false) {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        lastUsedWindow = window
        if fromStatusItem && !NSApp.isActive {
            // System reopening supplies AppKit's cooperative activation
            // context for a deliberate click while another app is in front.
            // The reopen delegate retains the same window, not Activity.
            window.makeKeyAndOrderFront(nil)
            let request = NSWorkspace.OpenConfiguration()
            request.activates = true
            request.createsNewApplicationInstance = false
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: request)
            return
        }
        if !NSApp.isActive {
            if #available(macOS 14.0, *) { NSApp.activate() }
            else { NSApp.activate(ignoringOtherApps: true) }
        }
        window.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let window = preferredWindow() {
            afterQuickAppsClose { [weak self, weak window] in
                if let window { self?.reveal(window) }
            }
        } else {
            showBoard()
        }
        return false
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              managedWindows.contains(where: { $0 === window }) else { return }
        lastUsedWindow = window
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow else { return }
        let remaining = managedWindows.filter {
            $0 !== closing && ($0.isVisible || $0.isMiniaturized)
        }
        if closing === lastUsedWindow {
            lastUsedWindow = NSApp.orderedWindows.first { candidate in remaining.contains { $0 === candidate } }
                ?? remaining.first
        }
        if remaining.isEmpty { NSApp.setActivationPolicy(.accessory) }
    }

}

private final class StatusLabel: NSHostingView<MenuBarIcon> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct WindowMaterialVeil: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        WorkspaceStyle.canvas(solid: reduceTransparency || contrast == .increased)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

private final class MaterialVeilHost: NSHostingView<WindowMaterialVeil> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
