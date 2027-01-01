import ApplicationServices
import Combine
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import Security

enum GeminiBridgeState: String, Sendable {
    case unknown, notInstalled, stopped, starting, localOnly, healthy, unhealthy
}

struct GeminiBridgeActivity: Equatable, Sendable {
    let tool: String
    let timestamp: Date
    let succeeded: Bool
}

struct GeminiBridgeApprovedClient: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let activeTokenCount: Int
}

enum GeminiBridgeCommandProfile: String, CaseIterable, Identifiable, Codable, Sendable {
    case restricted, workspace, turbo
    var id: Self { self }
}

struct GeminiBridgeCapabilities: Equatable, Codable, Sendable {
    var fileRead = true
    var fileWrite = true
    var trash = true
    var commands = true
    var browser = true

    static let allEnabled = Self()

    private enum CodingKeys: String, CodingKey {
        case fileRead = "file_read"
        case fileWrite = "file_write"
        case trash, commands, browser
    }
}

struct GeminiBridgeConfiguration: Equatable, Codable, Sendable {
    var allowedRoots: [String]
    var commandProfile: GeminiBridgeCommandProfile
    var agyEnabled: Bool
    var oauthRedirectURIs: [String] = []
    var allowNativeLoopbackCallbacks = false
    var allowDeviceAuthorization = false
    var capabilities: GeminiBridgeCapabilities = .allEnabled
    var maxCommandTimeout: Int?
    var maxOutputBytes: Int?
    var maxFileReadBytes: Int?

    init(allowedRoots: [String], commandProfile: GeminiBridgeCommandProfile, agyEnabled: Bool,
         oauthRedirectURIs: [String] = [], allowNativeLoopbackCallbacks: Bool = false, allowDeviceAuthorization: Bool = false, capabilities: GeminiBridgeCapabilities = .allEnabled,
         maxCommandTimeout: Int? = nil, maxOutputBytes: Int? = nil, maxFileReadBytes: Int? = nil) {
        self.allowedRoots = allowedRoots
        self.commandProfile = commandProfile
        self.agyEnabled = agyEnabled
        self.oauthRedirectURIs = oauthRedirectURIs
        self.allowNativeLoopbackCallbacks = allowNativeLoopbackCallbacks
        self.allowDeviceAuthorization = allowDeviceAuthorization
        self.capabilities = capabilities
        self.maxCommandTimeout = maxCommandTimeout
        self.maxOutputBytes = maxOutputBytes
        self.maxFileReadBytes = maxFileReadBytes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        allowedRoots = try container.decode([String].self, forKey: .allowedRoots)
        commandProfile = try container.decode(GeminiBridgeCommandProfile.self, forKey: .commandProfile)
        agyEnabled = try container.decode(Bool.self, forKey: .agyEnabled)
        oauthRedirectURIs = container.contains(.oauthRedirectURIs) ? try container.decode([String].self, forKey: .oauthRedirectURIs) : []
        allowNativeLoopbackCallbacks = container.contains(.allowNativeLoopbackCallbacks) ? try container.decode(Bool.self, forKey: .allowNativeLoopbackCallbacks) : false
        allowDeviceAuthorization = container.contains(.allowDeviceAuthorization) ? try container.decode(Bool.self, forKey: .allowDeviceAuthorization) : false
        capabilities = container.contains(.capabilities) ? try container.decode(GeminiBridgeCapabilities.self, forKey: .capabilities) : .allEnabled
        maxCommandTimeout = container.contains(.maxCommandTimeout) ? try container.decode(Int.self, forKey: .maxCommandTimeout) : nil
        maxOutputBytes = container.contains(.maxOutputBytes) ? try container.decode(Int.self, forKey: .maxOutputBytes) : nil
        maxFileReadBytes = container.contains(.maxFileReadBytes) ? try container.decode(Int.self, forKey: .maxFileReadBytes) : nil
    }

    private enum CodingKeys: String, CodingKey {
        case allowedRoots = "allowed_roots"
        case commandProfile = "command_profile"
        case agyEnabled = "agy_enabled"
        case oauthRedirectURIs = "oauth_redirect_uris"
        case allowNativeLoopbackCallbacks = "allow_native_loopback_callbacks"
        case allowDeviceAuthorization = "allow_device_authorization"
        case capabilities
        case maxCommandTimeout = "max_command_timeout"
        case maxOutputBytes = "max_output_bytes"
        case maxFileReadBytes = "max_file_read_bytes"
    }
}

struct GeminiBridgeSnapshot: Equatable, Sendable {
    let checkedAt: Date?
    let installationPresent: Bool
    let serviceLoaded: Bool
    /// launchd owns the supervisor; pid is the actual Python server if verified.
    let launchPID: Int32?
    let pid: Int32?
    let localHTTPStatus: Int?
    let publicHTTPStatus: Int?
    let discoveryHTTPStatus: Int?
    let publicURL: URL?
    let funnelActive: Bool?
    let approvedClientCount: Int?
    let activeTokenCount: Int?
    let lastActivity: GeminiBridgeActivity?
    // The bridge writes its audit records when calls complete, not when they start.
    let activeCallCount: Int? = nil
    let listenerVerified: Bool?
    let localIdentityVerified: Bool
    let publicIdentityVerified: Bool
    let discoveryVerified: Bool
    let configurationFolder: URL?
    let stateFolder: URL?
    let isCanonicalInstallation: Bool
    let serviceIdentityVerified: Bool
    let accessibilityGranted: Bool
    let screenRecordingGranted: Bool
    let approvedClients: [GeminiBridgeApprovedClient]

    init(
        checkedAt: Date?, installationPresent: Bool, serviceLoaded: Bool,
        launchPID: Int32?, pid: Int32?, localHTTPStatus: Int?,
        publicHTTPStatus: Int?, discoveryHTTPStatus: Int?,
        publicURL: URL?, funnelActive: Bool?,
        approvedClientCount: Int?, activeTokenCount: Int?,
        lastActivity: GeminiBridgeActivity?, listenerVerified: Bool?,
        localIdentityVerified: Bool, publicIdentityVerified: Bool,
        discoveryVerified: Bool, configurationFolder: URL?, stateFolder: URL?,
        isCanonicalInstallation: Bool, serviceIdentityVerified: Bool,
        accessibilityGranted: Bool, screenRecordingGranted: Bool,
        approvedClients: [GeminiBridgeApprovedClient] = []
    ) {
        self.checkedAt = checkedAt
        self.installationPresent = installationPresent
        self.serviceLoaded = serviceLoaded
        self.launchPID = launchPID
        self.pid = pid
        self.localHTTPStatus = localHTTPStatus
        self.publicHTTPStatus = publicHTTPStatus
        self.discoveryHTTPStatus = discoveryHTTPStatus
        self.publicURL = publicURL
        self.funnelActive = funnelActive
        self.approvedClientCount = approvedClientCount
        self.activeTokenCount = activeTokenCount
        self.lastActivity = lastActivity
        self.listenerVerified = listenerVerified
        self.localIdentityVerified = localIdentityVerified
        self.publicIdentityVerified = publicIdentityVerified
        self.discoveryVerified = discoveryVerified
        self.configurationFolder = configurationFolder
        self.stateFolder = stateFolder
        self.isCanonicalInstallation = isCanonicalInstallation
        self.serviceIdentityVerified = serviceIdentityVerified
        self.accessibilityGranted = accessibilityGranted
        self.screenRecordingGranted = screenRecordingGranted
        self.approvedClients = approvedClients
    }

    static let empty = Self(
        checkedAt: nil, installationPresent: false, serviceLoaded: false, launchPID: nil, pid: nil,
        localHTTPStatus: nil, publicHTTPStatus: nil, discoveryHTTPStatus: nil,
        publicURL: nil, funnelActive: nil, approvedClientCount: nil, activeTokenCount: nil,
        lastActivity: nil, listenerVerified: nil, localIdentityVerified: false,
        publicIdentityVerified: false, discoveryVerified: false, configurationFolder: nil, stateFolder: nil, isCanonicalInstallation: false, serviceIdentityVerified: false,
        accessibilityGranted: false, screenRecordingGranted: false
    )

    var state: GeminiBridgeState {
        guard checkedAt != nil else { return .unknown }
        guard installationPresent else { return .notInstalled }
        guard serviceLoaded else { return .stopped }
        guard serviceIdentityVerified else { return .unhealthy }
        guard pid != nil else { return .starting }
        guard listenerVerified == true, localHTTPStatus == 401, localIdentityVerified else {
            return .unhealthy
        }
        guard funnelActive == true else { return .localOnly }
        guard publicHTTPStatus == 401, publicIdentityVerified,
              discoveryHTTPStatus == 200, discoveryVerified else { return .unhealthy }
        return .healthy
    }

    var canStart: Bool { installationPresent && isCanonicalInstallation && (!serviceLoaded || (serviceIdentityVerified && launchPID == nil)) }
    var canStop: Bool { installationPresent && isCanonicalInstallation && serviceLoaded && serviceIdentityVerified }
    var canRestart: Bool { installationPresent && isCanonicalInstallation && serviceLoaded && serviceIdentityVerified }
}

@MainActor
final class GeminiBridgeModel: ObservableObject {
    static let shared = GeminiBridgeModel()
    @Published private(set) var snapshot = GeminiBridgeSnapshot.empty
    @Published private(set) var isBusy = false
    @Published private(set) var isRefreshing = false
    @Published private(set) var notice: String?
    @Published private(set) var configuration: GeminiBridgeConfiguration?

    private let runtime: GeminiBridgeRuntime
    private var revision: UInt64 = 0

    init() { runtime = GeminiBridgeRuntime() }

    func refresh() async {
        guard !isBusy, !isRefreshing else { return }
        isRefreshing = true
        let expected = revision
        defer { isRefreshing = false }
        let updated = await runtime.snapshot()
        let config = await runtime.configuration()
        guard expected == revision, !isBusy else { return }
        snapshot = updated
        configuration = config
    }

    func start() async { await perform(.start) }
    func stop() async { await perform(.stop) }
    func restart() async { await perform(.restart) }

    @discardableResult
    func saveConfiguration(_ value: GeminiBridgeConfiguration) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        revision &+= 1
        notice = nil
        defer { isBusy = false }
        let error = await runtime.saveConfiguration(value)
        if let error {
            notice = error
            return false
        }
        configuration = await runtime.configuration()
        notice = "Settings saved. Restart the bridge to apply them."
        return true
    }

    private func perform(_ action: GeminiBridgeRuntime.Action) async {
        guard !isBusy else { return }
        isBusy = true
        revision &+= 1
        notice = nil
        defer { isBusy = false }
        let message = await runtime.perform(action)
        if message == nil, action != .stop {
            // A successful launchctl command is not proof the HTTP server is ready.
            for _ in 0..<4 {
                snapshot = await runtime.snapshot()
                if snapshot.state == .healthy || snapshot.state == .localOnly { break }
                try? await Task.sleep(for: .milliseconds(650))
                if Task.isCancelled { break }
            }
        } else {
            snapshot = await runtime.snapshot()
        }
        configuration = await runtime.configuration()
        notice = message
        if message == nil {
            if action == .stop {
                notice = snapshot.serviceLoaded ? "The service still appears loaded." : "Stopped until Start or next login."
            } else if snapshot.state == .healthy || snapshot.state == .localOnly {
                notice = nil
            } else {
                notice = "Launch command completed, but the bridge has not passed the health check."
            }
        }
    }
}

/// Read-only observations and exact-label launchd actions for an existing bridge.
/// OAuth data is not migrated, duplicated, logged, or reissued by PortsKiller.
struct GeminiBridgeRuntime: Sendable {
    init() {}
    enum Action: Sendable { case start, stop, restart }
    private static let label = "com.iddictive.gemini-mac-mcp"
    private static let port = 8787
    private static let localOrigin = URL(string: "http://127.0.0.1:8787")!
    private static let allowedTools: Set<String> = [
        "agy_run", "agy_resume", "agy_usage", "agy_conversations",
        "run_isolated_browser", "run_command", "read_file", "write_file", "list_dir",
        "system_status", "take_screenshot", "gui_click", "gui_type", "open_app",
        "batch_commands", "edit_file", "search_files", "move_to_trash",
        "board_list", "board_manage", "board_configure", "board_create", "board_update", "board_assign",
        "board_claim", "board_release", "board_complete", "board_handoff", "board_block", "board_reopen",
        "own_context", "own_catalog", "own_skill_read"
    ]
    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var domain: String { "gui/\(getuid())" }
    private var target: String { domain + "/" + Self.label }
    private var plist: URL {
        home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent(Self.label + ".plist")
    }

    private struct Installation: Sendable {
        let program: String
        let arguments: [String]
        let worker: Bool
        let directory: URL
        let stateFolder: URL
        let isCanonical: Bool
        var settingsURL: URL { stateFolder.appendingPathComponent("runtime_settings.json") }
    }
    private struct Loaded: Sendable {
        let exists: Bool
        let verified: Bool
        let pid: Int32?
    }
    private struct Server: Sendable {
        let pid: Int32
        let listener: Bool
    }
    private struct ProcessObservation: Equatable, Sendable {
        let pid: Int32
        let parentPID: Int32
        let ownerUID: UInt32
        let startSeconds: UInt64
        let startMicroseconds: UInt64
        let executable: String
    }
    private struct Funnel: Sendable {
        let active: Bool?
        let origin: URL?
    }
    private struct HTTP: Sendable {
        let status: Int?
        let verified: Bool
        static let unavailable = Self(status: nil, verified: false)
    }
    private struct OAuthMetadata: Decodable {
        struct Client: Decodable { let approved: Bool?; let client_name: String?; let client_id: String? }
        struct Access: Decodable { let client_id: String?; let exp: Double? }
        let clients: [String: Client]
        let access_tokens: [String: Access]
    }
    private struct AuditMetadata: Decodable {
        let ts: String
        let tool: String
        let ok: Bool
    }

    func snapshot() async -> GeminiBridgeSnapshot {
        // Move local filesystem/subprocess probes off the main actor.
        let local = await Task.detached(priority: .utility) {
            let installation = self.installation()
            let loaded = self.loaded(installation)
            let server = installation.flatMap { self.verifiedServer($0, loaded: loaded) }
            let listener = server?.listener
            let funnel = installation == nil ? Funnel(active: nil, origin: nil) : self.funnel()
            let oauth = installation.map { self.oauthSummary(in: $0.stateFolder, installation: $0.directory) } ?? (nil, nil, [])
            let audit = installation.flatMap { self.lastActivity(in: $0.stateFolder) }
            return (installation, loaded, server, listener, funnel, oauth.0, oauth.1, oauth.2, audit)
        }.value
        let (installation, loaded, server, listener, funnel, approved, active, approvedClients, audit) = local

        async let localHTTP = listener == true ? probeMCP(Self.localOrigin) : HTTP.unavailable
        // Never contact an arbitrary host. The origin comes from Tailscale's
        // exact root Funnel mapping for this bridge's loopback port.
        let publicOrigin = listener == true && funnel.active == true ? funnel.origin : nil
        async let publicHTTP = publicOrigin.map { $0 } == nil
            ? HTTP.unavailable : probeMCP(publicOrigin!)
        async let discovery = publicOrigin.map { $0 } == nil
            ? HTTP.unavailable : probeDiscovery(publicOrigin!)
        let result = await (localHTTP, publicHTTP, discovery)
        return .init(
            checkedAt: Date(), installationPresent: installation != nil,
            serviceLoaded: loaded.exists, launchPID: loaded.pid, pid: server?.pid,
            localHTTPStatus: result.0.status, publicHTTPStatus: result.1.status,
            discoveryHTTPStatus: result.2.status,
            publicURL: funnel.origin?.appendingPathComponent("mcp"), funnelActive: funnel.active,
            approvedClientCount: approved, activeTokenCount: active, lastActivity: audit,
            listenerVerified: listener, localIdentityVerified: result.0.verified,
            publicIdentityVerified: result.1.verified, discoveryVerified: result.2.verified,
            configurationFolder: installation?.directory,
            stateFolder: installation.flatMap { PortsKillerStorage.isPrivateDirectory($0.stateFolder) ? $0.stateFolder : nil },
            isCanonicalInstallation: installation?.isCanonical == true,
            serviceIdentityVerified: loaded.verified,
            accessibilityGranted: AXIsProcessTrusted(),
            screenRecordingGranted: CGPreflightScreenCaptureAccess(),
            approvedClients: approvedClients
        )
    }

    func perform(_ action: Action) async -> String? {
        await Task.detached(priority: .utility) {
            guard let installation = self.installation() else {
                return "The existing Gemini bridge LaunchAgent could not be verified."
            }
            guard installation.isCanonical else {
                return "The existing bridge is read-only until its storage is migrated to PortsKiller."
            }
            let loaded = self.loaded(installation)
            guard !loaded.exists || loaded.verified else {
                return "A different launchd program uses this label. No action was taken."
            }
            let args: [String]
            switch action {
            case .start:
                if loaded.pid != nil { return nil }
                args = loaded.exists ? ["kickstart", self.target] : ["bootstrap", self.domain, self.plist.path]
            case .stop:
                guard loaded.exists else { return nil }
                // Keep the plist and OAuth storage, and leave shared Tailscale alone.
                args = ["bootout", self.target]
            case .restart:
                guard loaded.exists else { return "The bridge is stopped. Start it first." }
                args = ["kickstart", "-k", self.target]
            }
            let result = Self.run("/bin/launchctl", args, timeout: 5)
            guard result.status == 0 else {
                return "launchd command failed or timed out. No credentials were changed."
            }
            return nil
        }.value
    }

    func configuration() async -> GeminiBridgeConfiguration? {
        await Task.detached(priority: .utility) {
            guard let installation = self.installation() else { return nil }
            if let data = PortsKillerStorage.readPrivateFile(installation.settingsURL, maxBytes: 16 * 1024, requirePrivateParent: true) {
                return try? JSONDecoder().decode(GeminiBridgeConfiguration.self, from: data)
            }
            // Invalid settings are not silently replaced with defaults. On older
            // installations with no settings file, inspect only the three owner-
            // controlled public configuration keys, not credentials.
            guard !PortsKillerStorage.pathExists(installation.settingsURL) else { return nil }
            let dotenv = installation.directory.appendingPathComponent(".env")
            guard let data = PortsKillerStorage.readPrivateFile(dotenv, maxBytes: 64 * 1024) else { return nil }
            func setting(_ key: String) -> String? {
                let prefix = Array((key + "=").utf8)
                for line in data.split(separator: 10) where line.starts(with: prefix) {
                    guard let text = String(data: Data(line.dropFirst(prefix.count)), encoding: .utf8) else { continue }
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    // The installed env writer emits plain or single-quoted values.
                    // Reject interpolation rather than changing dotenv semantics.
                    let value: String
                    if trimmed.count >= 2,
                       let first = trimmed.first, first == "'" || first == "\"",
                       trimmed.last == first {
                        value = String(trimmed.dropFirst().dropLast())
                    } else {
                        value = trimmed
                    }
                    guard !value.contains("$"), !value.contains("\\"), !value.contains("\n") else { return nil }
                    return value
                }
                return nil
            }
            guard let roots = setting("ALLOWED_ROOTS"), !roots.isEmpty else { return nil }
            let values = roots.split(separator: ",").map {
                NSString(string: $0.trimmingCharacters(in: .whitespaces)).expandingTildeInPath
            }
            let agy = ["1", "true", "yes", "on"].contains(setting("AGY_ENABLE_REMOTE")?.lowercased() ?? "")
            let profile = GeminiBridgeCommandProfile(rawValue: setting("COMMAND_PROFILE") ?? "restricted") ?? .restricted
            return GeminiBridgeConfiguration(allowedRoots: values, commandProfile: profile, agyEnabled: agy)
        }.value
    }

    func saveConfiguration(_ config: GeminiBridgeConfiguration) async -> String? {
        await Task.detached(priority: .utility) {
            guard let installation = self.installation() else { return "The existing bridge installation could not be verified." }
            guard installation.isCanonical else { return "Migrate the existing bridge to PortsKiller before editing its settings." }
            guard !config.allowedRoots.isEmpty, config.allowedRoots.count <= 32 else {
                return "Select between 1 and 32 workspace folders."
            }
            var normalized: [String] = []
            let realHome = self.home.standardizedFileURL.resolvingSymlinksInPath()
            let forbidden = [".gemini-remote", ".ssh", ".config", "Library", ".gemini", ".antigravity", ".local", ".aws", ".gnupg", ".Trash"].map {
                realHome.appendingPathComponent($0).resolvingSymlinksInPath().path
            }
            for raw in config.allowedRoots {
                guard raw.hasPrefix("/"), !raw.contains(","), !raw.contains("\n"), !raw.contains("\r"),
                      !raw.contains("\0"), raw.utf8.count <= 4096 else { return "Choose existing absolute folders without commas or line breaks." }
                let url = URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL
                let resolved = url.resolvingSymlinksInPath()
                var isDir: ObjCBool = false
                guard url.path == resolved.path,
                      FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue else {
                    return "A selected workspace is missing, not a directory, or uses a symbolic link."
                }
                let path = resolved.path
                func overlaps(_ other: String) -> Bool {
                    path == other || path.hasPrefix(other + "/") || other.hasPrefix(path + "/")
                }
                guard path != "/", path != realHome.path, !realHome.path.hasPrefix(path + "/"),
                      !forbidden.contains(where: overlaps),
                      path != installation.directory.path,
                      !path.hasPrefix(installation.directory.path + "/") else {
                    return "A selected workspace overlaps protected credentials, private state, or the bridge itself."
                }
                if !normalized.contains(path) { normalized.append(path) }
            }
            guard config.oauthRedirectURIs.count <= 32 else {
                return "Select no more than 32 exact OAuth callback URLs."
            }
            var callbacks: [String] = []
            for input in config.oauthRedirectURIs {
                guard let callback = ConnectorProfile.validatedCallback(input) else {
                    return "Enter exact HTTPS callback URLs, or HTTP on loopback with an explicit port and path. No wildcards, credentials, queries or fragments."
                }
                if !callbacks.contains(callback) { callbacks.append(callback) }
            }
            guard config.maxCommandTimeout.map({ (1...600).contains($0) }) ?? true,
                  config.maxOutputBytes.map({ (1_024...1_000_000).contains($0) }) ?? true,
                  config.maxFileReadBytes.map({ (1_024...10_000_000).contains($0) }) ?? true else {
                return "Limits must be within the bridge's supported timeout and byte budgets."
            }
            var valid = config
            valid.allowedRoots = normalized
            valid.oauthRedirectURIs = callbacks
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            guard let data = try? encoder.encode(valid), data.count <= 16 * 1024 else {
                return "The settings exceed the bridge's 16 KiB configuration budget."
            }
            guard PortsKillerStorage.atomicPrivateWrite(data, to: installation.settingsURL),
                  PortsKillerStorage.readPrivateFile(installation.settingsURL, maxBytes: 16 * 1024, requirePrivateParent: true) == data else {
                return "Could not securely save the bridge settings. Existing settings were preserved."
            }
            return nil
        }.value
    }

    private func installation() -> Installation? {
        // Only recognize the known install, not arbitrary launch commands or
        // a path typed by a remote client. Do not read the bridge's .env.
        guard let data = PortsKillerStorage.readPrivateFile(plist, maxBytes: 64 * 1024),
              let object = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let p = object as? [String: Any], p["Label"] as? String == Self.label,
              let cwd = p["WorkingDirectory"] as? String, cwd.hasPrefix("/"),
              let args = p["ProgramArguments"] as? [String], args.count == 2 else { return nil }
        let directory = URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let realHome = home.standardizedFileURL.resolvingSymlinksInPath().path
        let envFile = directory.appendingPathComponent(".env")
        let canonical = directory.path == PortsKillerStorage.bridgeDirectory.standardizedFileURL.path
        let worker = args[1] == "--run-mcp-worker"
        guard directory.path.hasPrefix(realHome + "/"),
              directory.lastPathComponent == "gemini-mac-mcp",
              FileManager.default.fileExists(atPath: envFile.path) else { return nil }
        if worker {
            let daemon = URL(fileURLWithPath: args[0]).deletingLastPathComponent().appendingPathComponent("own-daemon")
            guard canonical, Self.verifiedWorkerExecutable(args[0]),
                  FileManager.default.isExecutableFile(atPath: daemon.path) else { return nil }
        } else {
            let python = directory.appendingPathComponent(".venv/bin/python")
            let server = directory.appendingPathComponent("server.py")
            guard FileManager.default.isExecutableFile(atPath: python.path),
                  FileManager.default.fileExists(atPath: server.path),
                  args == [python.path, server.path] else { return nil }
        }
        let state = canonical ? PortsKillerStorage.macMCPStateDirectory : PortsKillerStorage.legacyMacMCPStateDirectory
        return .init(program: args[0], arguments: args, worker: worker, directory: directory, stateFolder: state, isCanonical: canonical)
    }

    private func loaded(_ installation: Installation?) -> Loaded {
        guard let installation else { return Loaded(exists: false, verified: false, pid: nil) }
        let result = Self.run("/bin/launchctl", ["list", Self.label], timeout: 2)
        guard result.status == 0 else {
            // A timeout is not permission to bootstrap a second service.
            return Loaded(exists: result.status == nil, verified: false, pid: nil)
        }
        guard let text = String(data: result.output, encoding: .utf8) else {
            return Loaded(exists: true, verified: false, pid: nil)
        }
        func field(_ key: String) -> String? {
            let line = text.split(separator: "\n").first {
                $0.trimmingCharacters(in: .whitespaces).hasPrefix("\"\(key)\" = ")
            }
            guard let line, let eq = line.firstIndex(of: "=") else { return nil }
            return line[line.index(after: eq)...].trimmingCharacters(in: CharacterSet(charactersIn: " \";\t"))
        }
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let actualArgs: [String]?
        if let start = lines.firstIndex(of: "\"ProgramArguments\" = ("),
           let end = lines.indices.dropFirst(start + 1).first(where: { lines[$0] == ");" }) {
            actualArgs = Array(lines[(start + 1)..<end])
        } else {
            actualArgs = nil
        }
        let expectedArgs = installation.arguments
            .map { "\"\($0)\";" }
        let verified = field("Label") == Self.label && field("Program") == installation.program
            && actualArgs == expectedArgs
        let pid = verified ? field("PID").flatMap(Int32.init).flatMap { $0 > 1 ? $0 : nil } : nil
        return Loaded(exists: true, verified: verified, pid: pid)
    }

    /// Recognize only the signed current app bundle or the standard installed
    /// PortsKiller application. A path supplied by a remote client or arbitrary
    /// helper is not an eligible launchd worker.
    static func verifiedWorkerExecutable(_ path: String) -> Bool {
        let standard = URL(fileURLWithPath: "/Applications/PortsKiller.app", isDirectory: true)
        let candidates = [standard, Bundle.main.bundleURL]
        for candidate in candidates {
            guard candidate.pathExtension == "app",
                  let bundle = Bundle(url: candidate), bundle.bundleIdentifier == "com.md.PortsKiller",
                  let executable = bundle.executableURL?.standardizedFileURL,
                  executable.path == path, executable.resolvingSymlinksInPath().path == path,
                  FileManager.default.isExecutableFile(atPath: path) else { continue }
            var code: SecStaticCode?
            var requirement: SecRequirement?
            guard SecStaticCodeCreateWithPath(candidate as CFURL, SecCSFlags(), &code) == errSecSuccess,
                  let code,
                  SecRequirementCreateWithString("identifier \"com.md.PortsKiller\"" as CFString, SecCSFlags(), &requirement) == errSecSuccess,
                  let requirement,
                  SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: UInt32(kSecCSStrictValidate)), requirement) == errSecSuccess else { continue }
            return true
        }
        return false
    }

    /// Used by the setup wizard as well as status polling: no parallel launchctl
    /// parser or trusting a reachable port owned by a foreign local process.
    func verifiesRunningListener(in folder: URL) -> Bool {
        guard let installed = installation(),
              installed.directory.path == folder.standardizedFileURL.resolvingSymlinksInPath().path else { return false }
        let job = loaded(installed)
        return verifiedServer(installed, loaded: job)?.listener == true
    }

    private static func processObservation(_ pid: Int32) -> ProcessObservation? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == getuid() else { return nil }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        guard count > 0 else { return nil }
        let path = String(decoding: buffer.prefix(while: { $0 != 0 }), as: UTF8.self)
        guard path.hasPrefix("/") else { return nil }
        return ProcessObservation(
            pid: pid, parentPID: Int32(info.pbi_ppid), ownerUID: info.pbi_uid,
            startSeconds: UInt64(info.pbi_start_tvsec), startMicroseconds: UInt64(info.pbi_start_tvusec),
            executable: URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        )
    }

    private func verifiedPythonProcess(_ pid: Int32, installation: Installation,
                                       parent: Int32?) -> ProcessObservation? {
        guard let observation = Self.processObservation(pid),
              parent.map({ observation.parentPID == $0 }) ?? true else { return nil }
        let venv = installation.directory.appendingPathComponent(".venv/bin/python")
        let resolved = venv.resolvingSymlinksInPath()
        var executablePaths = [resolved.path]
        // Framework Python's bin/python executable execs the Python.app binary
        // at the matching framework version. Trust only that exact counterpart,
        // never a process whose name merely contains "python".
        if resolved.deletingLastPathComponent().lastPathComponent == "bin" {
            let framework = resolved.deletingLastPathComponent().deletingLastPathComponent()
            let packaged = framework.appendingPathComponent("Resources/Python.app/Contents/MacOS/Python")
            if FileManager.default.isExecutableFile(atPath: packaged.path) {
                executablePaths.append(packaged.resolvingSymlinksInPath().path)
            }
        }
        guard executablePaths.contains(observation.executable) else { return nil }
        let args = Self.run("/bin/ps", ["-ww", "-p", String(pid), "-o", "args="], timeout: 2)
        guard args.status == 0,
              let value = String(data: args.output, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        let serverPath = installation.directory.appendingPathComponent("server.py").path
        let expected = Set([venv.path, observation.executable, resolved.path].map { $0 + " " + serverPath })
        guard expected.contains(value), Self.processObservation(pid) == observation else { return nil }
        return observation
    }

    private func verifiedNativeDaemonProcess(_ pid: Int32, installation: Installation,
                                             parent: Int32?) -> ProcessObservation? {
        guard let observation = Self.processObservation(pid),
              parent.map({ observation.parentPID == $0 }) ?? true else { return nil }
        let daemon = URL(fileURLWithPath: installation.program)
            .deletingLastPathComponent()
            .appendingPathComponent("own-daemon")
            .resolvingSymlinksInPath()
        guard observation.executable == daemon.path,
              Self.processObservation(pid) == observation else { return nil }
        return observation
    }

    private func verifiedServer(_ installation: Installation, loaded: Loaded) -> Server? {
        guard loaded.verified, let launchPID = loaded.pid,
              let launch = Self.processObservation(launchPID) else { return nil }
        if !installation.worker {
            guard let server = verifiedPythonProcess(launchPID, installation: installation, parent: nil),
                  server == launch else { return nil }
            let listener = hasExactLoopbackListener(pid: server.pid)
            guard Self.processObservation(server.pid) == server else { return nil }
            return Server(pid: server.pid, listener: listener)
        }
        let workerExecutable = URL(fileURLWithPath: installation.program).resolvingSymlinksInPath().path
        guard launch.executable == workerExecutable else { return nil }
        let direct = Self.run("/usr/bin/pgrep", ["-P", String(launchPID)], timeout: 2)
        guard direct.status == 0, let output = String(data: direct.output, encoding: .utf8) else { return nil }
        let pids = output.split(whereSeparator: { $0.isWhitespace }).compactMap { Int32($0) }
        guard !pids.isEmpty, pids.count <= 32 else { return nil }
        let candidates = Set(pids).compactMap {
            verifiedNativeDaemonProcess($0, installation: installation, parent: launchPID)
                ?? verifiedPythonProcess($0, installation: installation, parent: launchPID)
        }
        guard candidates.count == 1, let server = candidates.first else { return nil }
        let listener = hasExactLoopbackListener(pid: server.pid)
        guard Self.processObservation(server.pid) == server, Self.processObservation(launchPID) == launch else { return nil }
        return Server(pid: server.pid, listener: listener)
    }

    private func hasExactLoopbackListener(pid: Int32) -> Bool {
        let result = Self.run("/usr/sbin/lsof", ["-nP", "-a", "-p", String(pid), "-iTCP:\(Self.port)", "-sTCP:LISTEN", "-Fn"], timeout: 2)
        guard result.status == 0,
              let text = String(data: result.output, encoding: .utf8) else { return false }
        let names = text.split(separator: "\n").filter { $0.hasPrefix("n") }
        return !names.isEmpty && names.allSatisfy { $0 == "n127.0.0.1:\(Self.port)" }
    }

    private func funnel() -> Funnel {
        let binaries = ["/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale",
                        "/Applications/Tailscale.app/Contents/MacOS/Tailscale"]
        guard let binary = binaries.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return Funnel(active: nil, origin: nil)
        }
        let result = Self.run(binary, ["funnel", "status", "--json"], timeout: 3)
        guard result.status == 0,
              let json = try? JSONSerialization.jsonObject(with: result.output) as? [String: Any] else {
            return Funnel(active: nil, origin: nil)
        }
        let web = json["Web"] as? [String: [String: Any]] ?? [:]
        let allow = json["AllowFunnel"] as? [String: Bool] ?? [:]
        for authority in web.keys.sorted() {
            guard let components = URLComponents(string: "https://" + authority),
                  components.port == 443,
                  let host = components.host, host.lowercased().hasSuffix(".ts.net"),
                  host.range(of: #"^[a-zA-Z0-9.-]+$"#, options: .regularExpression) != nil,
                  components.user == nil, components.password == nil,
                  components.path.isEmpty, components.query == nil, components.fragment == nil,
                  authority.lowercased() == host.lowercased() + ":443",
                  let handlers = web[authority]?["Handlers"] as? [String: [String: Any]],
                  let proxy = handlers["/"]?["Proxy"] as? String,
                  proxy == Self.localOrigin.absoluteString,
                  let origin = URL(string: "https://" + host) else { continue }
            return Funnel(active: allow[authority] == true, origin: origin)
        }
        return Funnel(active: false, origin: nil)
    }

    private func oauthSummary(in stateFolder: URL, installation: URL) -> (Int?, Int?, [GeminiBridgeApprovedClient]) {
        guard let data = PortsKillerStorage.readPrivateFile(stateFolder.appendingPathComponent("oauth_state.json"), maxBytes: 2 * 1024 * 1024, requirePrivateParent: true),
              let state = try? JSONDecoder().decode(OAuthMetadata.self, from: data) else { return (nil, nil, []) }
        var approvedNames: [String: String] = [:]
        for (key, value) in state.clients {
            guard value.approved == true, value.client_name != "Local bridge smoke",
                  value.client_name != "HTTPS bridge smoke" else { continue }
            let id = value.client_id ?? key
            let rawName = value.client_name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            approvedNames[id] = rawName.isEmpty ? "OAuth client" : rawName
        }
        let now = Date().timeIntervalSince1970
        var tokenCounts: [String: Int] = [:]
        var active = 0
        for token in state.access_tokens.values {
            guard let id = token.client_id, let exp = token.exp,
                  approvedNames[id] != nil, exp > now else { continue }
            tokenCounts[id, default: 0] += 1
            active += 1
        }
        // OAuth records use raw registration IDs, while activity publishes a
        // keyed opaque alias. Join on that same alias rather than the display
        // name; a self-reported "Google" is not a distinct connected agent.
        guard let token = OWNLocalBridgeAuth.loadStaticToken(from: installation.appendingPathComponent(".env")) else {
            return (approvedNames.count, active, [])
        }
        let key = SymmetricKey(data: Data(token.utf8))
        let clients = approvedNames.map { id, name in
            let message = Data(("bridge-activity/1/oauth/" + id).utf8)
            let alias = HMAC<SHA256>.authenticationCode(for: message, using: key)
                .prefix(12).map { String(format: "%02x", $0) }.joined()
            let label = Self.safeOAuthLabel(name, forbidden: [id, token])
            return GeminiBridgeApprovedClient(id: alias, name: label, activeTokenCount: tokenCounts[id] ?? 0)
        }
        .sorted { lhs, rhs in
            if lhs.activeTokenCount != rhs.activeTokenCount { return lhs.activeTokenCount > rhs.activeTokenCount }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        return (approvedNames.count, active, clients)
    }

    private static func safeOAuthLabel(_ value: String, forbidden: [String]) -> String {
        let label = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !label.isEmpty, label.count <= 60,
              label.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || " ._-+()".unicodeScalars.contains($0) }),
              label.range(of: #"(?i)\b(?:password|secret|credential|bearer|token|api[ _-]?key)\b"#, options: .regularExpression) == nil,
              label.range(of: #"[A-Za-z0-9_-]{24,}"#, options: .regularExpression) == nil,
              !forbidden.contains(where: { !$0.isEmpty && label.contains($0) }) else { return "Custom MCP client" }
        return label
    }

    private func lastActivity(in stateFolder: URL) -> GeminiBridgeActivity? {
        guard let data = PortsKillerStorage.readPrivateFile(stateFolder.appendingPathComponent("audit.jsonl"), maxBytes: 64 * 1024, tail: true, requirePrivateParent: true) else { return nil }
        let decoder = JSONDecoder()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        for line in data.split(separator: 10).reversed() {
            guard let record = try? decoder.decode(AuditMetadata.self, from: Data(line)),
                  Self.allowedTools.contains(record.tool),
                  let timestamp = iso.date(from: record.ts) ?? plain.date(from: record.ts) else { continue }
            return GeminiBridgeActivity(tool: record.tool, timestamp: timestamp, succeeded: record.ok)
        }
        return nil
    }

    private func probeMCP(_ origin: URL) async -> HTTP {
        var request = URLRequest(url: origin.appendingPathComponent("mcp"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return await Self.probe(request, discoveryOrigin: nil)
    }
    private func probeDiscovery(_ origin: URL) async -> HTTP {
        let url = origin.appendingPathComponent(".well-known/oauth-authorization-server")
        return await Self.probe(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4), discoveryOrigin: origin)
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func probe(_ request: URLRequest, discoveryOrigin: URL?) async -> HTTP {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 6
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        // No stored login, bearer, cookies, redirects or authentication challenge
        // credentials are sent to the bridge by this passive observation.
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { return .unavailable }
            if let discoveryOrigin {
                guard http.statusCode == 200 else { return HTTP(status: http.statusCode, verified: false) }
                var data = Data()
                for try await byte in bytes {
                    guard data.count < 16 * 1024 else { return HTTP(status: 200, verified: false) }
                    data.append(byte)
                }
                let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                let verified = json?["issuer"] as? String == discoveryOrigin.absoluteString
                    && (json?["code_challenge_methods_supported"] as? [String])?.contains("S256") == true
                    && json?["registration_endpoint"] as? String == discoveryOrigin.appendingPathComponent("register").absoluteString
                return HTTP(status: http.statusCode, verified: verified)
            }
            let challenge = http.value(forHTTPHeaderField: "WWW-Authenticate") ?? ""
            return HTTP(status: http.statusCode,
                        verified: http.statusCode == 401 && challenge.hasPrefix("Bearer realm=\"gemini-mac-mcp\""))
        } catch { return .unavailable }
    }

    private struct CommandResult: Sendable { let output: Data; let status: Int32? }

    /// The runtime has fixed executables/argument shapes, no shell, no prompt,
    /// no command stderr in UI and no indefinite subprocess work on the main thread.
    private static func run(_ executable: String, _ args: [String], timeout: TimeInterval) -> CommandResult {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.environment = [
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "en_US.UTF-8"
        ]
        do { try process.run() } catch { return .init(output: Data(), status: nil) }
        try? pipe.fileHandleForWriting.close()
        let fd = pipe.fileHandleForReading.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
            process.terminate()
            return .init(output: Data(), status: nil)
        }
        defer { try? pipe.fileHandleForReading.close() }
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        func drain() {
            // Bound work per poll even if a command floods stdout.
            for _ in 0..<64 {
                let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                guard n > 0 else { break }
                if output.count < 128 * 1024 {
                    output.append(contentsOf: buffer.prefix(min(n, 128 * 1024 - output.count)))
                }
            }
        }
        while process.isRunning, ProcessInfo.processInfo.systemUptime < deadline {
            drain()
            Thread.sleep(forTimeInterval: 0.025)
        }
        guard !process.isRunning else {
            process.terminate()
            let grace = ProcessInfo.processInfo.systemUptime + 0.25
            while process.isRunning, ProcessInfo.processInfo.systemUptime < grace {
                drain()
                Thread.sleep(forTimeInterval: 0.025)
            }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            return .init(output: Data(), status: nil)
        }
        drain()
        return .init(output: output, status: process.terminationStatus)
    }
}
