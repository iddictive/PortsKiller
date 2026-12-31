import ApplicationServices
import Combine
import CoreGraphics
import Darwin
import Foundation

enum GeminiBridgeState: String, Sendable {
    case unknown, notInstalled, stopped, starting, localOnly, healthy, unhealthy
}

struct GeminiBridgeActivity: Equatable, Sendable {
    let tool: String
    let timestamp: Date
    let succeeded: Bool
}

enum GeminiBridgeCommandProfile: String, CaseIterable, Identifiable, Codable, Sendable {
    case restricted, workspace
    var id: Self { self }
}

struct GeminiBridgeConfiguration: Equatable, Codable, Sendable {
    var allowedRoots: [String]
    var commandProfile: GeminiBridgeCommandProfile
    var agyEnabled: Bool
    var oauthRedirectURIs: [String] = []

    init(allowedRoots: [String], commandProfile: GeminiBridgeCommandProfile, agyEnabled: Bool, oauthRedirectURIs: [String] = []) {
        self.allowedRoots = allowedRoots
        self.commandProfile = commandProfile
        self.agyEnabled = agyEnabled
        self.oauthRedirectURIs = oauthRedirectURIs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        allowedRoots = try container.decode([String].self, forKey: .allowedRoots)
        commandProfile = try container.decode(GeminiBridgeCommandProfile.self, forKey: .commandProfile)
        agyEnabled = try container.decode(Bool.self, forKey: .agyEnabled)
        oauthRedirectURIs = try container.decodeIfPresent([String].self, forKey: .oauthRedirectURIs) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case allowedRoots = "allowed_roots"
        case commandProfile = "command_profile"
        case agyEnabled = "agy_enabled"
        case oauthRedirectURIs = "oauth_redirect_uris"
    }
}

struct GeminiBridgeSnapshot: Equatable, Sendable {
    let checkedAt: Date?
    let installationPresent: Bool
    let serviceLoaded: Bool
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
    let serviceIdentityVerified: Bool
    let accessibilityGranted: Bool
    let screenRecordingGranted: Bool

    static let empty = Self(
        checkedAt: nil, installationPresent: false, serviceLoaded: false, pid: nil,
        localHTTPStatus: nil, publicHTTPStatus: nil, discoveryHTTPStatus: nil,
        publicURL: nil, funnelActive: nil, approvedClientCount: nil, activeTokenCount: nil,
        lastActivity: nil, listenerVerified: nil, localIdentityVerified: false,
        publicIdentityVerified: false, discoveryVerified: false, configurationFolder: nil, serviceIdentityVerified: false,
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

    var canStart: Bool { installationPresent && (!serviceLoaded || (serviceIdentityVerified && pid == nil)) }
    var canStop: Bool { installationPresent && serviceLoaded && serviceIdentityVerified }
    var canRestart: Bool { installationPresent && serviceLoaded && serviceIdentityVerified }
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
private struct GeminiBridgeRuntime: Sendable {
    enum Action: Sendable { case start, stop, restart }
    private static let label = "com.iddictive.gemini-mac-mcp"
    private static let port = 8787
    private static let localOrigin = URL(string: "http://127.0.0.1:8787")!
    private static let allowedTools: Set<String> = [
        "agy_run", "agy_resume", "agy_usage", "agy_conversations",
        "run_isolated_browser", "run_command", "read_file", "write_file", "list_dir",
        "system_status", "take_screenshot", "gui_click", "gui_type", "open_app",
        "batch_commands", "edit_file", "search_files", "move_to_trash"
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
        let directory: URL
    }
    private struct Loaded: Sendable {
        let exists: Bool
        let verified: Bool
        let pid: Int32?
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
            let listener = loaded.pid.map { self.hasExactLoopbackListener(pid: $0) }
            let funnel = installation == nil ? Funnel(active: nil, origin: nil) : self.funnel()
            let oauth = installation == nil ? (nil, nil) : self.oauthCounts()
            let audit = installation == nil ? nil : self.lastActivity()
            return (installation, loaded, listener, funnel, oauth.0, oauth.1, audit)
        }.value
        let (installation, loaded, listener, funnel, approved, active, audit) = local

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
            serviceLoaded: loaded.exists, pid: loaded.pid,
            localHTTPStatus: result.0.status, publicHTTPStatus: result.1.status,
            discoveryHTTPStatus: result.2.status,
            publicURL: funnel.origin?.appendingPathComponent("mcp"), funnelActive: funnel.active,
            approvedClientCount: approved, activeTokenCount: active, lastActivity: audit,
            listenerVerified: listener, localIdentityVerified: result.0.verified,
            publicIdentityVerified: result.1.verified, discoveryVerified: result.2.verified,
            configurationFolder: installation?.directory,
            serviceIdentityVerified: loaded.verified,
            accessibilityGranted: AXIsProcessTrusted(),
            screenRecordingGranted: CGPreflightScreenCaptureAccess()
        )
    }

    func perform(_ action: Action) async -> String? {
        await Task.detached(priority: .utility) {
            guard let installation = self.installation() else {
                return "The existing Gemini bridge LaunchAgent could not be verified."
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

    private var settingsURL: URL {
        home.appendingPathComponent(".gemini-remote/runtime_settings.json")
    }

    func configuration() async -> GeminiBridgeConfiguration? {
        await Task.detached(priority: .utility) {
            guard let installation = self.installation() else { return nil }
            if let data = Self.privateFile(self.settingsURL, maxBytes: 64 * 1024) {
                return try? JSONDecoder().decode(GeminiBridgeConfiguration.self, from: data)
            }
            // Invalid settings are not silently replaced with defaults. On older
            // installations with no settings file, inspect only the three owner-
            // controlled public configuration keys, not credentials.
            guard !FileManager.default.fileExists(atPath: self.settingsURL.path) else { return nil }
            let dotenv = installation.directory.appendingPathComponent(".env")
            guard let data = Self.privateFile(dotenv, maxBytes: 64 * 1024) else { return nil }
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
            var valid = config
            valid.allowedRoots = normalized
            valid.oauthRedirectURIs = callbacks
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            guard let data = try? encoder.encode(valid), data.count <= 16 * 1024 else {
                return "The settings exceed the bridge's 16 KiB configuration budget."
            }
            guard Self.atomicPrivateWrite(data, to: self.settingsURL) else {
                return "Could not securely save the bridge settings. Existing settings were preserved."
            }
            return nil
        }.value
    }

    private static func atomicPrivateWrite(_ data: Data, to url: URL) -> Bool {
        let parent = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parent >= 0 else { return false }
        defer { close(parent) }
        var directoryInfo = stat()
        guard fstat(parent, &directoryInfo) == 0, directoryInfo.st_uid == getuid(),
              directoryInfo.st_mode & 0o077 == 0 else { return false }
        // Refuse to replace a nonregular, linked or differently owned settings file.
        var old = stat()
        let oldStatus = fstatat(parent, url.lastPathComponent, &old, AT_SYMLINK_NOFOLLOW)
        if oldStatus == 0 {
            guard old.st_mode & S_IFMT == S_IFREG, old.st_uid == getuid(),
                  old.st_mode & 0o077 == 0, old.st_nlink == 1 else { return false }
        } else if errno != ENOENT { return false }
        let temporary = ".runtime-settings-\(UUID().uuidString).tmp"
        let fd = openat(parent, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { return false }
        defer { close(fd); unlinkat(parent, temporary, 0) }
        guard fchmod(fd, S_IRUSR | S_IWUSR) == 0 else { return false }
        let written = data.withUnsafeBytes { bytes -> Bool in
            guard let base = bytes.baseAddress else { return false }
            var offset = 0
            while offset < bytes.count {
                let n = write(fd, base.advanced(by: offset), bytes.count - offset)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return false }
                offset += n
            }
            return fsync(fd) == 0
        }
        guard written,
              renameat(parent, temporary, parent, url.lastPathComponent) == 0 else { return false }
        _ = fsync(parent)
        return true
    }

    private func installation() -> Installation? {
        // Only recognize the known install, not arbitrary launch commands or
        // a path typed by a remote client. Do not read the bridge's .env.
        guard let data = Self.privateFile(plist, maxBytes: 64 * 1024),
              let object = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let p = object as? [String: Any], p["Label"] as? String == Self.label,
              let cwd = p["WorkingDirectory"] as? String, cwd.hasPrefix("/"),
              let args = p["ProgramArguments"] as? [String], args.count == 2 else { return nil }
        let directory = URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let realHome = home.standardizedFileURL.resolvingSymlinksInPath().path
        guard directory.path.hasPrefix(realHome + "/"),
              directory.lastPathComponent == "gemini-mac-mcp",
              args[0] == directory.appendingPathComponent(".venv/bin/python").path,
              args[1] == directory.appendingPathComponent("server.py").path,
              FileManager.default.isExecutableFile(atPath: args[0]),
              FileManager.default.fileExists(atPath: args[1]) else { return nil }
        return .init(program: args[0], directory: directory)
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
        let expectedArgs = [installation.program, installation.directory.appendingPathComponent("server.py").path]
            .map { "\"\($0)\";" }
        let verified = field("Label") == Self.label && field("Program") == installation.program
            && actualArgs == expectedArgs
        let pid = verified ? field("PID").flatMap(Int32.init).flatMap { $0 > 1 ? $0 : nil } : nil
        return Loaded(exists: true, verified: verified, pid: pid)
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

    private func oauthCounts() -> (Int?, Int?) {
        guard let data = Self.privateFile(home.appendingPathComponent(".gemini-remote/oauth_state.json"), maxBytes: 2 * 1024 * 1024),
              let state = try? JSONDecoder().decode(OAuthMetadata.self, from: data) else { return (nil, nil) }
        let approved = Set(state.clients.compactMap { key, value -> String? in
            guard value.approved == true, value.client_name != "Local bridge smoke",
                  value.client_name != "HTTPS bridge smoke" else { return nil }
            return value.client_id ?? key
        })
        let now = Date().timeIntervalSince1970
        let active = state.access_tokens.values.filter {
            guard let id = $0.client_id, let exp = $0.exp else { return false }
            return approved.contains(id) && exp > now
        }.count
        return (approved.count, active)
    }

    private func lastActivity() -> GeminiBridgeActivity? {
        guard let data = Self.privateFile(home.appendingPathComponent(".gemini-remote/audit.jsonl"), maxBytes: 64 * 1024, tail: true) else { return nil }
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

    /// Read only owner-controlled regular files, no links, no public copies.
    /// Decoder DTOs only retain non-secret counts and audit fields.
    private static func privateFile(_ url: URL, maxBytes: Int, tail: Bool = false) -> Data? {
        let parent = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parent >= 0 else { return nil }
        defer { close(parent) }
        let fd = openat(parent, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0, info.st_nlink == 1, info.st_size >= 0 else { return nil }
        guard tail || info.st_size <= maxBytes else { return nil }
        if tail && info.st_size > maxBytes {
            guard lseek(fd, info.st_size - off_t(maxBytes), SEEK_SET) >= 0 else { return nil }
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < maxBytes {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, min($0.count, maxBytes - data.count)) }
            if count == 0 { break }
            if count < 0 { if errno == EINTR { continue }; return nil }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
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
