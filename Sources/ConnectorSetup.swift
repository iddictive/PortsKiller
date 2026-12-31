import AppKit
import Combine
import Darwin
import Foundation

struct ConnectorSetupDevice: Identifiable, Sendable {
    var id: String { name }
    let name: String
    let online: Bool
}

struct ConnectorSetupSnapshot: Sendable {
    var tailscaleInstalled = false
    var tailscaleOnline = false
    var localDevice: String?
    var devices: [ConnectorSetupDevice] = []
    var pythonAvailable = false
    var agyAvailable = false
    var bridgeBundleAvailable = false
    var installFolderExists = false
    var checked = false
}

@MainActor
final class ConnectorSetupModel: ObservableObject {
    @Published private(set) var snapshot = ConnectorSetupSnapshot()
    @Published private(set) var operation: String?
    @Published private(set) var notice: String?
    private let service = ConnectorSetupRuntime()

    var isBusy: Bool { operation != nil }
    private var checking = false
    var installFolder: URL { service.installFolder }
    var stateFolder: URL { service.stateFolder }

    func refresh() async {
        guard !checking, !isBusy else { return }
        checking = true
        let result = await service.snapshot()
        checking = false
        guard !isBusy else { return }
        snapshot = result
    }

    func connectTailscale() async {
        guard !isBusy else { return }
        operation = "Connecting to Tailscale…"
        notice = nil
        let result = await service.beginLogin()
        if let url = result.url {
            NSWorkspace.shared.open(url)
        } else if result.openApp {
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "io.tailscale.ipn.macsys")
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "io.tailscale.ipn.macos")
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "io.tailscale.ipn.mac") {
                NSWorkspace.shared.openApplication(at: app, configuration: .init(), completionHandler: nil)
            } else {
                NSWorkspace.shared.open(URL(string: "https://tailscale.com/download/mac")!)
            }
        }
        notice = result.message
        operation = nil
        await refresh()
    }

    func installBridge() async {
        guard !isBusy else { return }
        operation = "Installing local bridge…"
        notice = nil
        notice = await service.install()
        operation = nil
        await GeminiBridgeModel.shared.refresh()
        await refresh()
    }

    func enableFunnel(bridge: GeminiBridgeSnapshot) async {
        guard !isBusy, bridge.serviceIdentityVerified, bridge.listenerVerified == true,
              bridge.localIdentityVerified, bridge.localHTTPStatus == 401,
              let folder = bridge.configurationFolder else { return }
        operation = "Preparing public HTTPS…"
        notice = nil
        notice = await service.enableFunnel(verifiedFolder: folder)
        operation = nil
        await GeminiBridgeModel.shared.refresh()
        await refresh()
    }
}

private struct ConnectorSetupRuntime: Sendable {
    static let label = "com.iddictive.gemini-mac-mcp"
    static let localOrigin = "http://127.0.0.1:8787"
    static let files = [".env.example", "bridge_paths.py", "bridge_activity.py", "own_board.py", "server.py", "oauth_proxy.py", "browser_helper.py",
                        "scoped_edit_helper.py", "requirements.txt", "setup.sh", "install-launchagent.sh", "test_server.py", "test_bridge_activity.py", "test_own_board.py", "start.sh", "README.md"]
    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var resourceFolder: URL? { Bundle.main.resourceURL?.appendingPathComponent("GeminiBridge", isDirectory: true) }
    var installFolder: URL { PortsKillerStorage.bridgeDirectory }
    var stateFolder: URL { PortsKillerStorage.macMCPStateDirectory }
    private var legacyStateFolder: URL { PortsKillerStorage.legacyMacMCPStateDirectory }
    private var plist: URL { home.appendingPathComponent("Library/LaunchAgents/\(Self.label).plist") }
    private var target: String { "gui/\(getuid())/\(Self.label)" }
    private var tailscale: String? {
        ["/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale",
         "/Applications/Tailscale.app/Contents/MacOS/Tailscale"]
            .first(where: FileManager.default.isExecutableFile(atPath:))
    }

    private var python: String? {
        ["/opt/homebrew/bin/python3.14", "/opt/homebrew/bin/python3.13", "/opt/homebrew/bin/python3.12",
         "/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
            .first { path in
                FileManager.default.isExecutableFile(atPath: path)
                    && Self.run(path, ["-c", "import sys; assert sys.version_info >= (3,10)"], timeout: 3).status == 0
            }
    }

    private var agy: String? {
        [home.appendingPathComponent(".local/bin/agy").path, "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
            .first(where: FileManager.default.isExecutableFile(atPath:))
    }

    private struct TailStatus: Decodable {
        struct Device: Decodable {
            let hostName: String?
            let dnsName: String?
            let online: Bool?
            enum CodingKeys: String, CodingKey {
                case hostName = "HostName", dnsName = "DNSName", online = "Online"
            }
        }
        let backendState: String?
        let selfDevice: Device?
        let peers: [String: Device]?
        let authURL: String?
        enum CodingKeys: String, CodingKey {
            case backendState = "BackendState", selfDevice = "Self", peers = "Peer", authURL = "AuthURL"
        }

        var online: Bool { backendState == "Running" }
        var deviceDNS: String? {
            guard let raw = selfDevice?.dnsName?.lowercased() else { return nil }
            let hostname = raw.last == "." ? String(raw.dropLast()) : raw
            guard hostname.hasSuffix(".ts.net"),
                  hostname.range(of: #"^[a-z0-9][a-z0-9.-]{1,250}[a-z0-9]$"#, options: .regularExpression) != nil,
                  !hostname.contains("..") else { return nil }
            return hostname
        }

        var loginURL: URL? {
            guard let authURL, let c = URLComponents(string: authURL), c.scheme == "https",
                  c.host == "login.tailscale.com", c.port == nil, c.user == nil, c.password == nil,
                  c.path.hasPrefix("/a/"), c.fragment == nil else { return nil }
            return c.url
        }
    }

    // Only retain the host name/online state for visible devices. Never log
    // tailscale's raw node, network, profile, authentication or key material.
    private func tailStatus(_ path: String) -> TailStatus? {
        let r = Self.run(path, ["status", "--json"], timeout: 5, maximumBytes: 2_097_152)
        return try? JSONDecoder().decode(TailStatus.self, from: r.data)
    }

    func snapshot() async -> ConnectorSetupSnapshot {
        await Task.detached(priority: .utility) {
            let binary = self.tailscale
            let status = binary.flatMap(self.tailStatus)
            var peerStates: [String: Bool] = [:]
            for peer in (status?.peers ?? [:]).values {
                guard let name = peer.hostName, !name.isEmpty, name.count <= 100,
                      name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { continue }
                peerStates[name] = (peerStates[name] ?? false) || peer.online == true
            }
            return ConnectorSetupSnapshot(
                tailscaleInstalled: binary != nil,
                tailscaleOnline: status?.online == true,
                localDevice: status?.selfDevice?.hostName,
                devices: peerStates.keys.sorted().prefix(30).map { .init(name: $0, online: peerStates[$0] == true) },
                pythonAvailable: self.python != nil,
                agyAvailable: self.agy != nil,
                bridgeBundleAvailable: self.resourceFolder.map { folder in Self.files.allSatisfy { name in
                    Self.regularResource(folder.appendingPathComponent(name))
                } } ?? false,
                installFolderExists: FileManager.default.fileExists(atPath: self.installFolder.path),
                checked: true
            )
        }.value
    }

    struct LoginResult: Sendable { let url: URL?; let openApp: Bool; let message: String? }
    func beginLogin() async -> LoginResult {
        await Task.detached(priority: .utility) {
            guard let binary = self.tailscale else {
                return LoginResult(url: nil, openApp: true, message: "Install Tailscale, then sign in to your tailnet.")
            }
            if self.tailStatus(binary)?.online == true { return .init(url: nil, openApp: false, message: "Tailscale is connected.") }
            if let url = self.tailStatus(binary)?.loginURL {
                return .init(url: url, openApp: false, message: "Complete sign-in in your browser, then check again.")
            }
            // Only after an explicit click, bring up the existing client; no
            // reset, force-reauth, authentication key or account automation.
            if binary.hasPrefix("/Applications/") {
                return .init(url: nil, openApp: true, message: "Complete sign-in in Tailscale, then check again.")
            }
            _ = Self.run(binary, ["up", "--timeout=5s"], timeout: 8, capture: false)
            if let status = self.tailStatus(binary) {
                if status.online { return .init(url: nil, openApp: false, message: "Tailscale is connected.") }
                if let url = status.loginURL {
                    return .init(url: url, openApp: false, message: "Complete sign-in in your browser, then check again.")
                }
            }
            return .init(url: nil, openApp: true, message: "Start the Tailscale client and complete its sign-in or macOS approval.")
        }.value
    }

    func install() async -> String {
        let result = await Task.detached(priority: .utility) { self.prepareInstall() }.value
        guard result == nil else { return result! }
        for _ in 0..<10 {
            if await Self.localAuthRequired() { return "Local bridge installed. Enable HTTPS to connect your MCP client." }
            try? await Task.sleep(for: .seconds(1))
        }
        return "The LaunchAgent was installed, but local authorization could not be verified. Check bridge status."
    }

    private static func regularResource(_ file: URL) -> Bool {
        var info = stat()
        return lstat(file.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && info.st_size <= 2_097_152
    }

    private func prepareInstall() -> String? {
        let fm = FileManager.default
        // Do not install over ANY existing label, plist, state, or a different
        // user-managed checkout. Provision in per-user Application Support.
        var info = stat()
        guard lstat(plist.path, &info) != 0, errno == ENOENT,
              Self.run("/bin/launchctl", ["print", target], timeout: 3).status == 113 else {
            return "An existing or unverified bridge LaunchAgent was found. Manage it in Status instead."
        }
        let listener = Self.run("/usr/sbin/lsof", ["-nP", "-iTCP:8787", "-sTCP:LISTEN", "-t"], timeout: 3)
        guard listener.status == 1, listener.data.isEmpty else {
            return "Port 8787 is occupied or could not be verified. No installation was performed."
        }
        guard let resourceFolder, Self.files.allSatisfy({ Self.regularResource(resourceFolder.appendingPathComponent($0)) }) else {
            return "The bridge installer is not included in this build."
        }
        guard let python else { return "Install Python 3.10 or newer before continuing." }
        let folder = installFolder.standardizedFileURL
        let marker = folder.appendingPathComponent(".portskiller-install")
        let state = stateFolder.standardizedFileURL
        // A previous install may own grants and audit state even when its agent
        // is no longer loaded. Never hide or replace legacy state during setup.
        guard lstat(legacyStateFolder.path, &info) != 0, errno == ENOENT else {
            return "Legacy bridge state was found. Migrate or verify that installation before creating a new one."
        }
        let existing = lstat(folder.path, &info) == 0
        do {
            if existing {
                guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), info.st_mode & 0o077 == 0,
                      folder.resolvingSymlinksInPath().path == folder.path,
                      Self.regularResource(marker),
                      Self.files.allSatisfy({ name in
                          let local = folder.appendingPathComponent(name)
                          return Self.regularResource(local)
                              && fm.contentsEqual(atPath: local.path, andPath: resourceFolder.appendingPathComponent(name).path)
                      }) else { return "The target folder already exists and is not a known partial PortsKiller installation." }
            } else {
                guard lstat(state.path, &info) != 0, errno == ENOENT else {
                    return "Existing bridge state was found. Reuse or inspect it instead of creating a new installation."
                }
                let parent = folder.deletingLastPathComponent()
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                guard parent.resolvingSymlinksInPath().path == parent.path else {
                    return "The install folder uses a symbolic link."
                }
                try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                for name in Self.files {
                    let dest = folder.appendingPathComponent(name)
                    try fm.copyItem(at: resourceFolder.appendingPathComponent(name), to: dest)
                    try fm.setAttributes([.posixPermissions: name.hasSuffix(".sh") ? 0o700 : 0o600], ofItemAtPath: dest.path)
                }
                try Data("PortsKiller bridge setup\n".utf8).write(to: marker, options: .withoutOverwriting)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marker.path)
            }
            // A partial setup may have created private state. Reuse only a
            // real user-owned 0700 directory, never a linked or untrusted path.
            if lstat(state.path, &info) == 0 {
                guard PortsKillerStorage.isPrivateDirectory(state) else {
                    return "The PortsKiller bridge state directory is not private or uses a symbolic link."
                }
            } else if errno != ENOENT {
                return "The PortsKiller state directory could not be verified."
            }
            // Never follow symlinks to existing user credentials or Python env.
            for url in [folder.appendingPathComponent(".venv"), folder.appendingPathComponent(".env")] {
                if lstat(url.path, &info) == 0 {
                    guard info.st_uid == getuid(), info.st_mode & S_IFMT != S_IFLNK else {
                        return "A setup path is not user-owned or is a symbolic link."
                    }
                }
            }
            if let env = folder.appendingPathComponent(".env") as URL?, lstat(env.path, &info) == 0,
               (info.st_mode & S_IFMT != S_IFREG || info.st_nlink != 1 || info.st_mode & 0o077 != 0) {
                return "An existing credential file has unsafe permissions or links."
            }
            // setup.sh generates local owner credentials only if none exist.
            // Suppress all installer output (including dependencies' output).
            let setup = Self.run("/bin/bash", [folder.appendingPathComponent("setup.sh").path], timeout: 900,
                                 capture: false, extraEnvironment: ["PYTHON_BIN": python])
            guard setup.status == 0 else { return "Bridge dependency installation failed or timed out. Check Python/network, then retry." }
            // The bundled regression suite runs in a temporary workspace with
            // synthetic auth and isolated loopback ports; no live service.
            let tests = Self.run(folder.appendingPathComponent(".venv/bin/python").path,
                                 [folder.appendingPathComponent("test_server.py").path], timeout: 120, capture: false)
            guard tests.status == 0 else { return "Bridge self-tests failed. The local service was not started." }
            let telemetryTests = Self.run(folder.appendingPathComponent(".venv/bin/python").path,
                                          [folder.appendingPathComponent("test_bridge_activity.py").path], timeout: 120, capture: false)
            guard telemetryTests.status == 0 else { return "Bridge activity self-tests failed. The local service was not started." }
            let boardTests = Self.run(folder.appendingPathComponent(".venv/bin/python").path,
                                      [folder.appendingPathComponent("test_own_board.py").path], timeout: 120, capture: false)
            guard boardTests.status == 0 else { return "Board self-tests failed. The local service was not started." }
            guard lstat(plist.path, &info) != 0, errno == ENOENT,
                  Self.run("/bin/launchctl", ["print", target], timeout: 3).status == 113 else {
                return "A bridge service appeared during setup. It was not overwritten."
            }
            guard let appExecutable = Bundle.main.executableURL?.standardizedFileURL,
                  Bundle.main.bundleURL.pathExtension == "app",
                  appExecutable.path.hasPrefix(Bundle.main.bundleURL.standardizedFileURL.path + "/Contents/MacOS/"),
                  fm.isExecutableFile(atPath: appExecutable.path),
                  GeminiBridgeRuntime.verifiedWorkerExecutable(appExecutable.path) else {
                return "Open the installed PortsKiller application before installing the background worker."
            }
            let launcher = Self.run("/bin/bash", [folder.appendingPathComponent("install-launchagent.sh").path],
                                    timeout: 20, capture: false,
                                    extraEnvironment: ["PORTSKILLER_APP_EXECUTABLE": appExecutable.path])
            guard launcher.status == 0 else { return "Dependency setup succeeded, but LaunchAgent installation failed." }
            return nil
        } catch { return "Could not securely install bridge files. No credentials were displayed." }
    }

    private struct FunnelConfig: Decodable {
        struct Site: Decodable {
            struct Handler: Decodable {
                let proxy: String?
                enum CodingKeys: String, CodingKey { case proxy = "Proxy" }
            }
            let handlers: [String: Handler]?
            enum CodingKeys: String, CodingKey { case handlers = "Handlers" }
        }
        struct TCP: Decodable {
            let https: Bool?
            enum CodingKeys: String, CodingKey { case https = "HTTPS" }
        }
        let web: [String: Site]?
        let tcp: [String: TCP]?
        let allowFunnel: [String: Bool]?
        enum CodingKeys: String, CodingKey { case web = "Web", tcp = "TCP", allowFunnel = "AllowFunnel" }

        func permitsNewMapping(for host: String) -> Bool {
            let expected = host + ":443"
            let web443 = (web ?? [:]).filter { $0.key.hasSuffix(":443") }
            if web443.isEmpty { return tcp?["443"] == nil && allowFunnel?[expected] != true }
            guard web443.count == 1, let site = web443[expected],
                  let handlers = site.handlers, handlers.count == 1,
                  handlers["/"]?.proxy == ConnectorSetupRuntime.localOrigin,
                  tcp?["443"]?.https == true else { return false }
            return true
        }

        func publicMapping(for host: String) -> Bool {
            permitsNewMapping(for: host) && web?[host + ":443"]?.handlers?["/"]?.proxy == ConnectorSetupRuntime.localOrigin
                && allowFunnel?[host + ":443"] == true
        }
    }

    private func config(_ binary: String, command: String) -> FunnelConfig? {
        let r = Self.run(binary, [command, "status", "--json"], timeout: 5, maximumBytes: 262_144)
        guard r.status == 0 else { return nil }
        if r.data == Data("null\n".utf8) || r.data == Data("null".utf8) {
            return FunnelConfig(web: nil, tcp: nil, allowFunnel: nil)
        }
        return try? JSONDecoder().decode(FunnelConfig.self, from: r.data)
    }

    func enableFunnel(verifiedFolder folder: URL) async -> String {
        let preparation = await Task.detached(priority: .utility) { () -> (String?, String?, Bool, String?) in
            guard let binary = self.tailscale, let status = self.tailStatus(binary), status.online,
                  let host = status.deviceDNS else {
                return (nil, nil, false, "Connect Tailscale and enable MagicDNS before continuing.")
            }
            guard let serve = self.config(binary, command: "serve"),
                  let funnel = self.config(binary, command: "funnel"),
                  serve.permitsNewMapping(for: host), funnel.permitsNewMapping(for: host) else {
                return (nil, nil, false, "HTTPS port 443 already has another Tailscale mapping, or its settings could not be verified. Nothing was changed.")
            }
            guard self.verifyInstallation(folder) else {
                return (nil, nil, false, "The bridge installation or running LaunchAgent could not be verified.")
            }
            guard let changed = Self.configureOrigin(folder: folder, host: host) else {
                return (nil, nil, false, "The bridge's public-origin settings could not be safely updated. No new Funnel was opened.")
            }
            if changed {
                guard Self.run("/bin/launchctl", ["kickstart", "-k", self.target], timeout: 10, capture: false).status == 0 else {
                    return (nil, nil, false, "Origin settings saved, but the bridge could not restart. No new Funnel was opened.")
                }
            }
            return (binary, host, funnel.publicMapping(for: host), nil)
        }.value
        if let error = preparation.3 { return error }
        guard let binary = preparation.0, let host = preparation.1 else { return "Tailscale configuration could not be verified." }

        var authorized = false
        for _ in 0..<10 {
            if await Self.localAuthRequired() { authorized = true; break }
            try? await Task.sleep(for: .seconds(1))
        }
        guard authorized else { return "Local authorization failed after restart. No new Funnel was opened." }

        let exposed = await Task.detached(priority: .utility) {
            // Re-read before mutation so another application's mapping is not
            // overwritten. --yes only confirms the command the owner approved;
            // the tailnet admin may still need to grant Funnel permission.
            guard let serve = self.config(binary, command: "serve"),
                  let funnel = self.config(binary, command: "funnel"),
                  serve.permitsNewMapping(for: host), funnel.permitsNewMapping(for: host),
                  self.verifyInstallation(folder) else { return false }
            if !funnel.publicMapping(for: host) {
                guard Self.run(binary, ["funnel", "--bg", "--yes", "8787"], timeout: 20,
                               capture: false).status == 0 else { return false }
            }
            return self.config(binary, command: "funnel")?.publicMapping(for: host) == true
        }.value
        guard exposed else { return "Funnel was not verified. Check Tailscale admin permission for HTTPS/Funnel on this device, then retry." }
        return "Public HTTPS mapping verified. Check bridge status for the OAuth endpoint before connecting an MCP client."
    }

    private func verifyInstallation(_ folder: URL) -> Bool {
        GeminiBridgeRuntime().verifiesRunningListener(in: folder)
    }

    /// Rewrite only the public-base and allowed-hosts lines without interpreting
    /// or displaying any other dotenv bytes. Do not create a backup.
    private static func configureOrigin(folder: URL, host: String) -> Bool? {
        let parent = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parent >= 0 else { return nil }
        defer { close(parent) }
        let fd = openat(parent, ".env", O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, info.st_mode & 0o077 == 0, info.st_size <= 65_536 else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0 && errno == EINTR { continue }
            if n < 0 { return nil }
            if n == 0 { break }
            data.append(contentsOf: buffer.prefix(n))
            if data.count > 65_536 { return nil }
        }
        let keys = ["PUBLIC_BASE_URL", "MCP_ALLOWED_HOSTS"]
        var counts = [0,0]
        var output = Data()
        for (index, line) in data.split(separator: 10, omittingEmptySubsequences: false).enumerated() {
            if index > 0 { output.append(10) }
            guard let keyIndex = keys.firstIndex(where: { line.starts(with: Array(($0 + "=").utf8)) }) else {
                output.append(contentsOf: line); continue
            }
            let key = keys[keyIndex]
            counts[keyIndex] += 1
            guard let text = String(data: Data(line.dropFirst(key.utf8.count + 1)), encoding: .utf8) else { return nil }
            let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " \r\t\"'"))
            if keyIndex == 0 {
                guard trimmed == Self.localOrigin || trimmed == "https://\(host)" else { return nil }
                output.append(Data("PUBLIC_BASE_URL=https://\(host)".utf8))
            } else {
                var hosts = trimmed.split(separator: ",").map(String.init)
                let validated = hosts.allSatisfy { $0.range(of: #"^[a-zA-Z0-9.:-]+$"#, options: .regularExpression) != nil }
                guard validated else { return nil }
                if !hosts.contains(host) { hosts.append(host) }
                if !hosts.contains("127.0.0.1:8787") { hosts.append("127.0.0.1:8787") }
                if !hosts.contains("localhost:8787") { hosts.append("localhost:8787") }
                output.append(Data("MCP_ALLOWED_HOSTS=\(hosts.joined(separator: ","))".utf8))
            }
        }
        guard counts == [1, 1] else { return nil }
        if data == output { return false }
        let temp = ".ports-origin-\(UUID().uuidString)"
        let out = openat(parent, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard out >= 0 else { return nil }
        defer { close(out); unlinkat(parent, temp, 0) }
        guard fchmod(out, 0o600) == 0 else { return nil }
        let written = output.withUnsafeBytes { bytes -> Bool in
            guard let base = bytes.baseAddress else { return false }
            var offset = 0
            while offset < bytes.count {
                let n = write(out, base.advanced(by: offset), bytes.count - offset)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return false }
                offset += n
            }
            return fsync(out) == 0
        }
        var current = stat()
        guard written, fstatat(parent, ".env", &current, AT_SYMLINK_NOFOLLOW) == 0,
              current.st_ino == info.st_ino, current.st_dev == info.st_dev,
              current.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
              current.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec,
              renameat(parent, temp, parent, ".env") == 0 else { return nil }
        _ = fsync(parent)
        return true
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func localAuthRequired() async -> Bool {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 3
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: URL(string: localOrigin + "/mcp")!)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let (_, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse else { return false }
        return http.statusCode == 401
            && (http.value(forHTTPHeaderField: "WWW-Authenticate") ?? "").hasPrefix("Bearer realm=\"gemini-mac-mcp\"")
    }

    private struct CommandResult: Sendable { let data: Data; let status: Int32? }

    private static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval,
                            maximumBytes: Int = 65_536, capture: Bool = true,
                            extraEnvironment: [String: String] = [:]) -> CommandResult {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = capture ? pipe : FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        process.environment = ["HOME": home, "USER": NSUserName(), "LANG": "en_US.UTF-8",
                               "PATH": home + "/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"]
            .merging(extraEnvironment) { _, new in new }
        do { try process.run() } catch { return .init(data: Data(), status: nil) }
        try? pipe.fileHandleForWriting.close()
        let fd = pipe.fileHandleForReading.fileDescriptor
        defer { try? pipe.fileHandleForReading.close() }
        let flags = fcntl(fd, F_GETFL)
        if capture && (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0) {
            process.terminate()
            return .init(data: Data(), status: nil)
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var output = Data()
        var exceeded = false
        var bytes = [UInt8](repeating: 0, count: 4096)
        func drain() {
            guard capture else { return }
            for _ in 0..<64 {
                let n = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                guard n > 0 else { break }
                if output.count + n > maximumBytes { exceeded = true; continue }
                output.append(contentsOf: bytes.prefix(n))
            }
        }
        while process.isRunning, ProcessInfo.processInfo.systemUptime < deadline, !exceeded {
            drain()
            Thread.sleep(forTimeInterval: 0.04)
        }
        if process.isRunning {
            // Foundation normally launches subprocesses in a separate process
            // group. Signal only a verified own group; otherwise only the child.
            let pid = process.processIdentifier
            if getpgid(pid) == pid { _ = kill(-pid, SIGTERM) } else { process.terminate() }
            Thread.sleep(forTimeInterval: 0.25)
            if process.isRunning {
                if getpgid(pid) == pid { _ = kill(-pid, SIGKILL) } else { _ = kill(pid, SIGKILL) }
            }
            return .init(data: Data(), status: nil)
        }
        drain()
        return exceeded ? .init(data: Data(), status: nil) : .init(data: output, status: process.terminationStatus)
    }
}
