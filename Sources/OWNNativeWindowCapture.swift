import AppKit
import Carbon
import CoreGraphics
import ImageIO
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers

/// A one-shot visual observation, not a desktop recorder. Only a trusted
/// local owner UI may construct an approval; this type is not an MCP tool.
/// No filesystem, display capture, cursor, child-window or audio capability.
@MainActor
final class OWNNativeWindowCapture {
    enum Failure: Error, Equatable, LocalizedError, Sendable {
        case invalidApproval, unsupportedOS, permissionUnavailable, sessionUnavailable
        case targetUnavailable, targetChanged, windowUnavailable, windowChanged
        case backgroundDenied, protectedWindow, expired, alreadyUsed
        case invalidGeometry, invalidCrop, captureFailed, timedOut, encodedBudgetExceeded

        var errorDescription: String? {
            switch self {
            case .invalidApproval: "Local approval is missing or invalid."
            case .unsupportedOS: "Scoped window capture requires macOS 14.2 or later."
            case .permissionUnavailable: "Screen Recording is unavailable."
            case .sessionUnavailable: "Console session is locked, unavailable or secure input is active."
            case .targetUnavailable, .targetChanged: "Approved application is unavailable or has changed."
            case .windowUnavailable, .windowChanged: "Approved window is unavailable or has changed."
            case .backgroundDenied: "The approved application is not foreground."
            case .protectedWindow: "Protected window capture is not allowed."
            case .expired: "Visual approval expired."
            case .alreadyUsed: "Visual approval has already been consumed."
            case .invalidGeometry: "Window size exceeds supported bounds."
            case .invalidCrop: "Crop is outside the approved image."
            case .captureFailed: "Window capture was unavailable."
            case .timedOut: "Window capture exceeded its time budget."
            case .encodedBudgetExceeded: "Encoded image exceeded its byte budget."
            }
        }
    }

    /// Fractional top-left coordinates relative to the *window*, not the
    /// desktop. ScreenCaptureKit captures the approved full window; crop
    /// occurs in memory and only this region is returned to the local caller.
    struct Crop: Equatable, Sendable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        fileprivate var isValid: Bool {
            [x, y, width, height].allSatisfy(\.isFinite)
                && x >= 0 && y >= 0 && width > 0 && height > 0
                && x + width <= 1 && y + height <= 1
        }

        func pixelRect(imageWidth: Int, imageHeight: Int) throws -> CGRect {
            guard isValid, imageWidth > 0, imageHeight > 0 else { throw Failure.invalidCrop }
            let left = floor(x * Double(imageWidth))
            let top = floor(y * Double(imageHeight))
            let right = min(Double(imageWidth), ceil((x + width) * Double(imageWidth)))
            let bottom = min(Double(imageHeight), ceil((y + height) * Double(imageHeight)))
            guard right > left, bottom > top else { throw Failure.invalidCrop }
            return CGRect(x: left, y: top, width: right - left, height: bottom - top)
        }
    }

    struct Image: Sendable {
        let png: Data
        let width: Int
        let height: Int
    }

    struct Gate: Sendable {
        let permissionGranted: Bool
        let consoleUsable: Bool
        let secureInput: Bool
        let targetUnchanged: Bool
        let windowUnchanged: Bool
        let windowShareable: Bool
        let foreground: Bool
        let backgroundFixture: Bool

        func validate() throws {
            guard permissionGranted else { throw Failure.permissionUnavailable }
            guard consoleUsable, !secureInput else { throw Failure.sessionUnavailable }
            guard targetUnchanged else { throw Failure.targetChanged }
            guard windowUnchanged else { throw Failure.windowChanged }
            guard windowShareable else { throw Failure.protectedWindow }
            guard foreground || backgroundFixture else { throw Failure.backgroundDenied }
        }
    }

    static let maximumDimension = 2_048
    static let maximumPNGBytes = 4 * 1024 * 1024
    private static let maximumSourceDimension = 16_384.0
    private let pid: pid_t
    private let bundleID: String
    private let executable: URL
    private let windowID: CGWindowID
    private let title: String
    private let processIdentity: ProcessIdentity
    private let frame: CGRect
    private let crop: Crop?
    private let backgroundFixture: Bool
    private let deadline: ContinuousClock.Instant
    private var consumed = false

    /// Called only after a trusted on-device owner selected this exact window
    /// and confirmed its current content is nonsensitive. Capturing is denied
    /// when it is no longer foreground. This is not a claim that the OS can
    /// classify private content; the owner must approve the exact observation.
    init(ownerSelectedPID: pid_t, expectedBundleID: String, expectedWindowID: CGWindowID,
         expectedWindowTitle: String, ownerConfirmedNonSensitiveWindow: Bool,
         crop: Crop? = nil, allowBackgroundFixture: Bool = false) throws {
        guard #available(macOS 14.2, *) else { throw Failure.unsupportedOS }
        guard ownerConfirmedNonSensitiveWindow, ownerSelectedPID > 0, expectedWindowID != 0,
              !expectedBundleID.isEmpty, expectedBundleID.utf8.count <= 256,
              !expectedWindowTitle.isEmpty, expectedWindowTitle.utf8.count <= 1_024,
              crop?.isValid ?? true else { throw Failure.invalidApproval }
        try Self.checkPermissionAndSession()
        guard let identity = ProcessIdentityReader.read(pid: ownerSelectedPID), identity.ownerUID == getuid(),
              let app = NSRunningApplication(processIdentifier: ownerSelectedPID), !app.isTerminated,
              app.bundleIdentifier == expectedBundleID,
              let executable = app.executableURL?.resolvingSymlinksInPath() else { throw Failure.targetUnavailable }
        if allowBackgroundFixture {
            // Background automation is limited to the app's own known fixture,
            // never an arbitrary owner-selected app.
            guard ownerSelectedPID != getpid(), expectedBundleID == Bundle.main.bundleIdentifier,
                  executable == Bundle.main.executableURL?.resolvingSymlinksInPath(),
                  expectedWindowTitle == "OWN Native Automation Fixture" else { throw Failure.invalidApproval }
        }
        guard !Self.deniedSystemTarget(expectedBundleID) else { throw Failure.protectedWindow }
        let window = try Self.windowRecord(id: expectedWindowID, pid: ownerSelectedPID, title: expectedWindowTitle)
        try Gate(permissionGranted: true, consoleUsable: true, secureInput: false,
                 targetUnchanged: true, windowUnchanged: true, windowShareable: window.shareable,
                 foreground: NSWorkspace.shared.frontmostApplication?.processIdentifier == ownerSelectedPID && window.onScreen,
                 backgroundFixture: allowBackgroundFixture).validate()
        guard Self.validFrame(window.frame) else { throw Failure.invalidGeometry }
        pid = ownerSelectedPID
        bundleID = expectedBundleID
        self.executable = executable
        windowID = expectedWindowID
        title = expectedWindowTitle
        processIdentity = identity
        frame = window.frame
        self.crop = crop
        backgroundFixture = allowBackgroundFixture
        deadline = ContinuousClock.now + .seconds(15)
    }

    /// Return exactly one bounded PNG to the local caller, never to disk. Even
    /// an unsuccessful/timeout request consumes the grant; no retries.
    func capture() async throws -> Image {
        guard !consumed else { throw Failure.alreadyUsed }
        consumed = true
        guard #available(macOS 14.2, *) else { throw Failure.unsupportedOS }
        try validateCurrent()
        let content: SCShareableContent = try await Self.bounded { complete in
            SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: !self.backgroundFixture) { content, _ in
                if let content { complete(.success(content)) }
                else { complete(.failure(.captureFailed)) }
            }
        }
        try validateCurrent()
        // ShareableContent is metadata only; never return or inspect titles
        // for unrelated windows. The filter captures only this exact window.
        let exact = content.windows.filter {
            $0.windowID == windowID && $0.owningApplication?.processID == pid
                && $0.owningApplication?.bundleIdentifier == bundleID && $0.title == title
        }
        guard exact.count == 1, let window = exact.first, window.windowLayer == 0
        else { throw Failure.windowUnavailable }
        // CGWindow's global frame is the stability guard before and after
        // capture. SCK's content rect is the capture geometry; the two APIs
        // need not report equal coordinates (especially offscreen windows).
        guard Self.validFrame(window.frame) else { throw Failure.invalidGeometry }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let contentRect = filter.contentRect
        guard Self.validFrame(contentRect) else { throw Failure.invalidGeometry }
        let dimensions = try Self.outputDimensions(width: Double(contentRect.width), height: Double(contentRect.height),
                                                 pixelScale: Double(filter.pointPixelScale))
        let config = SCStreamConfiguration()
        config.width = dimensions.width
        config.height = dimensions.height
        config.preservesAspectRatio = true
        config.showsCursor = false
        config.capturesAudio = false
        config.includeChildWindows = false
        config.ignoreShadowsSingleWindow = true
        config.ignoreGlobalClipSingleWindow = backgroundFixture
        try validateCurrent()
        let raw: CGImage = try await Self.bounded { complete in
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, _ in
                if let image { complete(.success(image)) }
                else { complete(.failure(.captureFailed)) }
            }
        }
        try validateCurrent()
        guard raw.width == dimensions.width, raw.height == dimensions.height else { throw Failure.invalidGeometry }
        let result = try Self.encode(raw, crop: crop)
        try validateCurrent()
        return result
    }

    private func validateCurrent() throws {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw Failure.expired }
        try Self.checkPermissionAndSession()
        guard ProcessIdentityReader.read(pid: pid) == processIdentity,
              let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              app.bundleIdentifier == bundleID,
              app.executableURL?.resolvingSymlinksInPath() == executable
        else { throw Failure.targetChanged }
        let current = try Self.windowRecord(id: windowID, pid: pid, title: title)
        try Gate(permissionGranted: true, consoleUsable: true, secureInput: false, targetUnchanged: true,
                 windowUnchanged: current.frame == frame, windowShareable: current.shareable,
                 foreground: NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && current.onScreen,
                 backgroundFixture: backgroundFixture).validate()
    }

    private struct WindowRecord {
        let frame: CGRect
        let shareable: Bool
        let onScreen: Bool
    }

    private static func windowRecord(id: CGWindowID, pid: pid_t, title: String) throws -> WindowRecord {
        // The CG query is scoped to a single ID, not a desktop inventory.
        guard let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              rows.count == 1, let row = rows.first,
              (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id,
              (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
              (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
              row[kCGWindowName as String] as? String == title,
              let bounds = row[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
        else { throw Failure.windowUnavailable }
        let sharing = (row[kCGWindowSharingState as String] as? NSNumber)?.uint32Value
        let onScreen = (row[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue == true
        return WindowRecord(frame: frame, shareable: sharing == 1 || sharing == 2, onScreen: onScreen)
    }

    private static func checkPermissionAndSession() throws {
        guard CGPreflightScreenCaptureAccess() else { throw Failure.permissionUnavailable }
        guard !IsSecureEventInputEnabled(),
              let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session["kCGSSessionOnConsoleKey"] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true else { throw Failure.sessionUnavailable }
    }

    private static func deniedSystemTarget(_ bundle: String) -> Bool {
        let value = bundle.lowercased()
        // The local approval flow is not a way to inspect login/credential
        // or system permission dialogs; this conservative denylist augments
        // the explicit nonsensitive-content approval, never substitutes it.
        return [
            "com.apple.loginwindow", "com.apple.securityagent", "com.apple.keychainaccess",
            "com.apple.passwords", "com.apple.systempreferences", "com.apple.systemsettings",
            "com.apple.CoreServices.UIAgent".lowercased(), "com.apple.notificationcenterui"
        ].contains(value)
    }

    private static func validFrame(_ frame: CGRect) -> Bool {
        [frame.origin.x, frame.origin.y, frame.width, frame.height].allSatisfy(\.isFinite)
            && frame.width > 0 && frame.height > 0
            && frame.width <= maximumSourceDimension && frame.height <= maximumSourceDimension
    }

    static func outputDimensions(width: Double, height: Double, pixelScale: Double) throws -> (width: Int, height: Int) {
        guard width.isFinite, height.isFinite, pixelScale.isFinite,
              width > 0, height > 0, width <= maximumSourceDimension, height <= maximumSourceDimension,
              (0.5...4).contains(pixelScale) else { throw Failure.invalidGeometry }
        let scale = min(pixelScale, Double(maximumDimension) / max(width, height))
        return (max(1, Int(floor(width * scale))), max(1, Int(floor(height * scale))))
    }

    static func encode(_ raw: CGImage, crop: Crop?) throws -> Image {
        guard raw.width > 0, raw.height > 0, raw.width <= maximumDimension, raw.height <= maximumDimension
        else { throw Failure.invalidGeometry }
        let pixels: CGImage
        if let crop {
            let rect = try crop.pixelRect(imageWidth: raw.width, imageHeight: raw.height)
            guard let cropped = raw.cropping(to: rect) else { throw Failure.invalidCrop }
            pixels = cropped
        } else { pixels = raw }
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil)
        else { throw Failure.captureFailed }
        CGImageDestinationAddImage(destination, pixels, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure.captureFailed }
        guard buffer.length > 0, buffer.length <= maximumPNGBytes else { throw Failure.encodedBudgetExceeded }
        return Image(png: buffer as Data, width: pixels.width, height: pixels.height)
    }

    /// A non-blocking one-shot timeout. A late OS callback after timeout is
    /// discarded and never published. Underlying SCK single-frame capture is
    /// not a continuous SCStream and no retry is performed.
    private final class Completion<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?
        init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }
        func finish(_ result: Result<T, Failure>) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            switch result {
            case .success(let value): pending?.resume(returning: value)
            case .failure(let error): pending?.resume(throwing: error)
            }
        }
    }

    private static func bounded<T: Sendable>(
        operation: (@escaping @Sendable (Result<T, Failure>) -> Void) -> Void
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let completion = Completion(continuation)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
                completion.finish(.failure(.timedOut))
            }
            operation { completion.finish($0) }
        }
    }
}
