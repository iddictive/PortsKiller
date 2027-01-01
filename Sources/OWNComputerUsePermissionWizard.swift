import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import SwiftUI

/// OS authority is intentionally separate from OWN's per-client/window grants.
/// These checks describe the currently running OWN process, never cached consent.
struct OWNComputerUsePermissionState: Equatable, Sendable {
    enum Step: String, CaseIterable, Identifiable, Sendable {
        case accessibility, screenRecording
        var id: String { rawValue }
        var title: String {
            switch self {
            case .accessibility: "Accessibility"
            case .screenRecording: "Screen Recording"
            }
        }
        var purpose: String {
            switch self {
            case .accessibility: "Read and perform approved window controls"
            case .screenRecording: "Observe an approved window when visual input is needed"
            }
        }
        var settingsURL: URL {
            let pane = self == .accessibility ? "Privacy_Accessibility" : "Privacy_ScreenCapture"
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
        }
    }

    let accessibilityGranted: Bool
    let screenRecordingGranted: Bool
    let windowCaptureSupported: Bool
    let requiresScreenRecording: Bool

    var requiredSteps: [Step] {
        requiresScreenRecording ? [.accessibility, .screenRecording] : [.accessibility]
    }
    func granted(_ step: Step) -> Bool {
        switch step {
        case .accessibility: accessibilityGranted
        case .screenRecording: windowCaptureSupported && screenRecordingGranted
        }
    }
    var nextStep: Step? { requiredSteps.first { !granted($0) && ($0 != .screenRecording || windowCaptureSupported) } }
    var completedCount: Int { requiredSteps.filter { granted($0) }.count }
    var allRequiredGranted: Bool { nextStep == nil && (!requiresScreenRecording || windowCaptureSupported) }

    static func read(requiresScreenRecording: Bool) -> Self {
        let supportsCapture: Bool
        if #available(macOS 14.2, *) { supportsCapture = true }
        else { supportsCapture = false }
        return .init(accessibilityGranted: AXIsProcessTrusted(),
                     screenRecordingGranted: CGPreflightScreenCaptureAccess(),
                     windowCaptureSupported: supportsCapture,
                     requiresScreenRecording: requiresScreenRecording)
    }
}

/// One primary action advances the sequence. Polling only reads OS status;
/// native permission prompts are issued exclusively by an explicit button.
@MainActor
final class OWNComputerUsePermissionWizardModel: ObservableObject {
    typealias State = OWNComputerUsePermissionState
    @Published private(set) var state: State
    @Published private(set) var requested: Set<State.Step> = []
    @Published private(set) var notice: String?
    private let requiresScreenRecording: Bool

    init(requiresScreenRecording: Bool = true) {
        self.requiresScreenRecording = requiresScreenRecording
        state = .read(requiresScreenRecording: requiresScreenRecording)
    }

    func refresh() {
        let updated = State.read(requiresScreenRecording: requiresScreenRecording)
        if updated != state {
            state = updated
            notice = nil
        }
    }

    var primaryTitle: String? {
        guard let next = state.nextStep else { return nil }
        if requested.contains(next) { return "Open \(next.title) Settings" }
        if state.completedCount == 0 && requested.isEmpty { return "Set up permissions" }
        return "Continue · \(next.title)"
    }

    /// This cannot enable a permission directly. A native system prompt is
    /// requested once per step per open wizard; subsequent attempts open the
    /// appropriate System Settings pane. The user must grant it there/themselves.
    func advance() {
        refresh()
        guard let next = state.nextStep else { return }
        notice = nil
        if requested.contains(next) { openSettings(for: next); return }
        requested.insert(next)
        switch next {
        case .accessibility:
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        case .screenRecording:
            guard state.windowCaptureSupported else { return }
            _ = CGRequestScreenCaptureAccess()
        }
        refresh()
        if state.nextStep == next {
            notice = "Allow OWN in System Settings. Return here to continue. macOS may require you to reopen OWN before the change is visible."
        }
    }

    func openSettings(for step: State.Step) {
        guard !state.granted(step) else { return }
        if !NSWorkspace.shared.open(step.settingsURL) {
            notice = "Open System Settings → Privacy & Security → \(step.title), then allow OWN."
        }
    }
}

/// Embed once inside the existing Remote Access / Computer Use panel. There
/// is no nested scroll surface or new window. All permission state and actions
/// remain local to the running app; no token, scope or client lease is changed.
struct OWNComputerUsePermissionWizard: View {
    @StateObject private var model: OWNComputerUsePermissionWizardModel

    @MainActor init(requiresScreenRecording: Bool = true) {
        _model = StateObject(wrappedValue: OWNComputerUsePermissionWizardModel(requiresScreenRecording: requiresScreenRecording))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text("Computer Use permissions")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Spacer(minLength: 4)
                Text("\(model.state.completedCount)/\(model.state.requiredSteps.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(model.state.allRequiredGranted ? WorkspaceStyle.positive : WorkspaceStyle.mutedInk)
                    .accessibilityLabel("\(model.state.completedCount) required permissions granted out of \(model.state.requiredSteps.count)")
                Button { model.refresh() } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(WorkspaceButton(restingFill: true, cornerRadius: 7))
                .accessibilityLabel("Check permissions")
                .help("Check permissions")
            }
            VStack(spacing: 0) {
                ForEach(model.state.requiredSteps) { step in
                    if step != model.state.requiredSteps.first { WorkspaceSeparator() }
                    permissionRow(step)
                }
            }
            if model.state.requiresScreenRecording && !model.state.windowCaptureSupported {
                Text("Window capture requires macOS 14.2 or later.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceStyle.caution)
            }
            if let notice = model.notice {
                Text(notice)
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let title = model.primaryTitle {
                Button { model.advance() } label: {
                    Label(title, systemImage: "arrow.right.circle")
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 9).frame(height: 28)
                }
                .buttonStyle(WorkspacePrimaryButton())
                .accessibilityIdentifier("computer-use.permissions.next")
            } else if model.state.allRequiredGranted {
                Label("Required OS permissions granted", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.positive)
            }
            Text("OS permissions do not authorize remote clients. Approve each target separately.")
                .font(.system(size: 11))
                .foregroundStyle(WorkspaceStyle.mutedInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task {
            // The parent mounts this only when its screen is visible. Never
            // request prompts, activate apps or launch settings in this loop.
            model.refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { break }
                model.refresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
        .accessibilityIdentifier("computer-use.permissions")
    }

    private func permissionRow(_ step: OWNComputerUsePermissionState.Step) -> some View {
        let granted = model.state.granted(step)
        return HStack(alignment: .center, spacing: 8) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(granted ? WorkspaceStyle.positive : WorkspaceStyle.mutedInk)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.inkPrimary)
                Text(step.purpose)
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceStyle.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Text(granted ? "Granted" : (step == .screenRecording && !model.state.windowCaptureSupported ? "Unavailable" : (model.state.nextStep == step ? "Required" : "Next")))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(granted ? WorkspaceStyle.positive : WorkspaceStyle.mutedInk)
                .fixedSize()
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("computer-use.permissions.\(step.rawValue)")
    }
}
